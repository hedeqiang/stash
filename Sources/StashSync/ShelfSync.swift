import Foundation
import CryptoKit

public enum SyncKind: String, Codable, Sendable { case entry, board }

public struct SyncItem: Sendable {
    public let id: UUID
    public let kind: SyncKind
    public let data: Data
    public let files: [String: URL]

    public init(id: UUID, kind: SyncKind, data: Data, files: [String: URL] = [:]) {
        self.id = id
        self.kind = kind
        self.data = data
        self.files = files
    }

    var key: SyncKey { SyncKey(kind: kind, id: id) }

    // Only stat managed assets on routine polls. Don't re-read every recording each time.
    func fingerprint() throws -> Data {
        var hash = SHA256()
        hash.update(data: data)
        for name in files.keys.sorted() {
            guard let url = files[name] else { throw SyncError.invalid }
            let stats = try AssetPack.attributes(url, name: name)
            hash.update(data: Data("\u{0}\(name):\(stats.size):\(stats.modified)".utf8))
        }
        return Data(hash.finalize())
    }
}

public enum SyncChange: Sendable {
    case put(SyncItem)
    case remove(SyncKind, UUID)
}

struct SyncKey: Hashable, Sendable {
    let kind: SyncKind
    let id: UUID
    var name: String { kind.rawValue + "." + id.uuidString }

    init(kind: SyncKind, id: UUID) {
        self.kind = kind
        self.id = id
    }

    init(name: String) throws {
        let parts = name.split(separator: ".", maxSplits: 1)
        guard parts.count == 2, let type = SyncKind(rawValue: String(parts[0])),
              let uuid = UUID(uuidString: String(parts[1])) else { throw SyncError.invalid }
        self.init(kind: type, id: uuid)
    }
}

enum SyncError: LocalizedError {
    case entitlement, account, accountChanged, invalid, staleCursor, conflict, busy, lostZone

    var errorDescription: String? {
        let zh = Locale.preferredLanguages.first?.hasPrefix("zh") == true
        switch self {
        case .entitlement:
            return zh ? "当前版本未签署 iCloud 权限，请使用启用 CloudKit 的签名版本。" :
                "This build lacks the iCloud entitlement. Use a signed build with CloudKit enabled."
        case .account:
            return zh ? "iCloud 不可用，请检查系统设置中的 Apple 账户。" :
                "iCloud is unavailable. Check your Apple Account in System Settings."
        case .accountChanged:
            return zh ? "iCloud 账户已更改，为避免跨账户上传，已停止同步。" :
                "iCloud account changed. Stopped sync to avoid uploading to a different account."
        case .invalid:
            return zh ? "同步数据不完整，未覆盖本机内容。" : "Invalid or incomplete sync data."
        case .staleCursor:
            return zh ? "请重试以刷新云端更改。" : "Retry to refresh cloud changes."
        case .conflict:
            return zh ? "其他设备同时更新，请重试。" : "Another device updated the same item. Retry sync."
        case .busy:
            return zh ? "正在同步。" : "A sync is already in progress."
        case .lostZone:
            return zh ? "云端数据区已移除，同步已停止。" : "The private cloud zone was removed. Sync stopped."
        }
    }
}

/// The service stores content-free deletion markers, never the removed payload or assets.
/// A revision is an opaque optimistic lock. The in-memory test service need not import CloudKit.
struct RemoteChange: Sendable {
    let key: SyncKey
    let revision: Data
    let item: SyncItem?
}

struct ChangePage: Sendable {
    let cursor: Data
    let changes: [RemoteChange]
    let more: Bool
}

struct PendingWrite: Sendable {
    let key: SyncKey
    let expected: Data?
    let item: SyncItem?
    let fingerprint: Data?
}

protocol SyncService: Sendable {
    func connect(previousAccount: String?) async throws -> String
    func currentAccount() async throws -> String
    func changes(after cursor: Data?, known: [String: Data], staging: URL) async throws -> ChangePage
    func save(_ batch: [PendingWrite], staging: URL) async throws -> [String: Data]
}

extension SyncService {
    func checkAccount(_ expected: String) async throws {
        try Task.checkCancellation()
        guard try await currentAccount() == expected else { throw SyncError.accountChanged }
        try Task.checkCancellation()
    }
}

private struct Checkpoint: Codable, Sendable {
    struct Tracked: Codable, Sendable {
        // Nil only while the first upload is unacknowledged. If a server committed
        // that upload but the response was lost, a subsequent local delete must
        // beat the remote copy, just like a delete of any acknowledged item.
        let revision: Data?
        let fingerprint: Data?
    }
    var account: String
    var cursor: Data?
    var tracked: [String: Tracked] = [:]
}

public actor ShelfSync {
    public typealias Snapshot = @MainActor () throws -> [SyncItem]
    public typealias Apply = @MainActor (SyncChange) throws -> Void

    private let service: any SyncService
    private let directory: URL
    private let manager = FileManager.default
    private var running = false
    private var file: URL { directory.appendingPathComponent("checkpoint.plist") }

    public init(directory: URL, containerIdentifier: String) {
        self.directory = directory
        self.service = PrivateCloud(containerIdentifier: containerIdentifier)
    }

    init(directory: URL, service: any SyncService) {
        self.service = service
        self.directory = directory
    }

    /// The iCloud account changed or its zone was removed. Sync stays off until the
    /// user explicitly resets this Mac's checkpoint for the account now signed in.
    public static func requiresReset(_ error: Error) -> Bool {
        guard let error = error as? SyncError else { return false }
        return error == .accountChanged || error == .lostZone
    }

    /// Forget what this Mac synced before. The next sync treats the signed-in account
    /// as new: it uploads local items and adds cloud items, deleting nothing on either side.
    public func reset() throws {
        guard !running else { throw SyncError.busy }
        if manager.fileExists(atPath: file.path) { try manager.removeItem(at: file) }
    }

    /// Snapshot must include the entire local replica. Copy staged downloads synchronously
    /// before returning from apply. On failure the page is replayed, so puts must be upserts.
    @discardableResult
    public func synchronize(snapshot: @escaping Snapshot, apply: @escaping Apply) async throws -> Int {
        guard !running else { throw SyncError.busy }
        running = true
        defer { running = false }
        var checkpoint: Checkpoint?
        if manager.fileExists(atPath: file.path) {
            checkpoint = try PropertyListDecoder().decode(Checkpoint.self, from: Data(contentsOf: file))
        }
        let user = try await service.connect(previousAccount: checkpoint?.account)
        guard checkpoint == nil || checkpoint?.account == user else { throw SyncError.accountChanged }
        var state = checkpoint ?? Checkpoint(account: user)
        try makeDirectory(directory)
        try persist(state)
        var count = 0
        for attempt in 0...2 {
            do {
                repeat {
                    try Task.checkCancellation()
                    let work = directory.appendingPathComponent("downloads")
                    try reset(work)
                    defer { try? manager.removeItem(at: work) }
                    let page = try await service.changes(after: state.cursor,
                                                          known: state.tracked.compactMapValues(\.revision),
                                                          staging: work)
                    try await service.checkAccount(user)
                    if !page.changes.isEmpty {
                        let current = state
                        let result = try await MainActor.run {
                            try Self.merge(page, state: current, snapshot: snapshot, apply: apply)
                        }
                        state = result.0
                        count += result.1
                    }
                    state.cursor = page.cursor
                    try persist(state)
                    if !page.more { break }
                } while true

                let pending = try pendingWrites(await snapshot(), state: state)
                var index = 0
                while index < pending.count {
                    try Task.checkCancellation()
                    let work = directory.appendingPathComponent("uploads")
                    try reset(work)
                    defer { try? manager.removeItem(at: work) }
                    var batch = [PendingWrite]()
                    repeat {
                        let next = pending[index]
                        if !batch.isEmpty && next.item?.files.isEmpty == false { break }
                        batch.append(next)
                        index += 1
                        if next.item?.files.isEmpty == false { break }
                    } while index < pending.count && batch.count < 80
                    try await service.checkAccount(user)
                    var hasNewItems = false
                    for write in batch where state.tracked[write.key.name] == nil {
                        state.tracked[write.key.name] = .init(revision: nil, fingerprint: write.fingerprint)
                        hasNewItems = true
                    }
                    if hasNewItems { try persist(state) }
                    let versions = try await service.save(batch, staging: work)
                    try await service.checkAccount(user)
                    for write in batch {
                        guard let revision = versions[write.key.name] else { throw SyncError.invalid }
                        state.tracked[write.key.name] = .init(revision: revision, fingerprint: write.fingerprint)
                    }
                    count += batch.count
                    try persist(state)
                }
                return count
            } catch SyncError.staleCursor where attempt == 0 {
                state.cursor = nil
            } catch SyncError.conflict where attempt < 2 {
                // Re-fetch changes. Private records use compare-and-swap, never blind overwrite.
                continue
            }
        }
        throw SyncError.conflict
    }

    private static func keyed(_ items: [SyncItem]) throws -> [String: SyncItem] {
        var byKey = [String: SyncItem]()
        for item in items {
            if byKey.updateValue(item, forKey: item.key.name) != nil { throw SyncError.invalid }
        }
        return byKey
    }

    @MainActor private static func merge(_ page: ChangePage, state: Checkpoint,
                                         snapshot: Snapshot, apply: Apply) throws -> (Checkpoint, Int) {
        var next = state
        let local = try keyed(snapshot())
        var changed = [RemoteChange]()
        // First committed edit wins a concurrent edit. Delete beats update in either direction,
        // including when a Mac returns after the incremental token expired.
        for remote in page.changes {
            let name = remote.key.name
            let previous = state.tracked[name]
            if previous?.revision == remote.revision { continue }
            if let item = remote.item {
                if local[name] == nil, let digest = previous?.fingerprint {
                    // Local deletion pending. Keep the new revision as its compare-and-swap base.
                    next.tracked[name] = .init(revision: remote.revision, fingerprint: digest)
                    continue
                }
                guard item.key == remote.key else { throw SyncError.invalid }
                try apply(.put(item))
            } else if local[name] != nil {
                try apply(.remove(remote.key.kind, remote.key.id))
            }
            changed.append(remote)
        }
        let after = try keyed(snapshot())
        for remote in changed {
            let name = remote.key.name
            guard (after[name] == nil) == (remote.item == nil) else { throw SyncError.invalid }
            next.tracked[name] = .init(revision: remote.revision, fingerprint: try after[name]?.fingerprint())
        }
        return (next, changed.count)
    }

    private func pendingWrites(_ items: [SyncItem], state: Checkpoint) throws -> [PendingWrite] {
        let local = try Self.keyed(items)
        var writes = [PendingWrite]()
        for (name, item) in local {
            let digest = try item.fingerprint()
            let previous = state.tracked[name]
            if previous?.revision == nil || previous?.fingerprint != digest {
                writes.append(PendingWrite(key: item.key, expected: previous?.revision, item: item, fingerprint: digest))
            }
        }
        for (name, previous) in state.tracked where previous.fingerprint != nil && local[name] == nil {
            writes.append(PendingWrite(key: try SyncKey(name: name), expected: previous.revision, item: nil, fingerprint: nil))
        }
        return writes.sorted { $0.key.name < $1.key.name }
    }

    private func persist(_ state: Checkpoint) throws {
        let data = try PropertyListEncoder().encode(state)
        try data.write(to: file, options: .atomic)
    }

    private func makeDirectory(_ url: URL) throws {
        try manager.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    private func reset(_ url: URL) throws {
        if manager.fileExists(atPath: url.path) { try manager.removeItem(at: url) }
        try makeDirectory(url)
    }
}
