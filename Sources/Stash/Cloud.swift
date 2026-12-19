import SwiftUI
import StashSync
import StashShare

extension History {
    private func media(_ item: Entry) -> Set<String> {
        if item.kind.isPicture {
            return item.edited ? ["original.png", "thumb.png", "layers.json", "rendered.png"] : ["original.png", "thumb.png"]
        }
        if item.kind == .recording { return ["clip.mp4", "thumb.png"] }
        return item.kind == .rich ? ["content.rtf"] : []
    }

    private func validAsset(_ file: URL) -> Bool {
        guard file.isFileURL,
              let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let bytes = attributes[.size] as? NSNumber else { return false }
        return bytes.int64Value > 0
    }

    func snapshot() throws -> [SyncItem] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var result = try boards().map { SyncItem(id: $0.id, kind: .board, data: try encoder.encode($0)) }
        for item in try list(limit: -1) where item.kind != .file {
            try Task.checkCancellation()
            // Skipping an entire entry would propagate a deletion. Sending it
            // without its original would make the receiving Mac reject the page.
            let names = media(item)
            var incomplete: StorageError {
                StorageError(L("Sync paused. Restore the missing or damaged attachment and retry.",
                               "同步已暂停。请恢复缺失或损坏的附件后重试。") + " " + item.id.uuidString)
            }
            guard !item.edited || item.kind.isPicture else { throw incomplete }
            if !names.isEmpty {
                let attrs = try? FileManager.default.attributesOfItem(atPath: directory(item.id).path)
                guard attrs?[.type] as? FileAttributeType == .typeDirectory else { throw incomplete }
            }
            var assets = [String: URL]()
            for name in names {
                let file = url(item, name)
                if validAsset(file) { assets[name] = file }
                else if name != "thumb.png" { throw incomplete }
            }
            // Encode membership in a stable order across launches and machines.
            var data = try encoder.encode(item)
            if item.boards.count > 1, var fields = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
                fields["boards"] = item.boards.map(\.uuidString).sorted()
                data = try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
            }
            result.append(SyncItem(id: item.id, kind: .entry, data: data, files: assets))
        }
        return result
    }

    func accept(_ change: SyncChange) throws {
        let invalid = StorageError(L("Incomplete cloud item. Local data is unchanged.", "云端条目不完整，已保留本机数据。"))
        switch change {
        case .remove(.board, let id): try removeBoard(id)
        case .remove(.entry, let id):
            if try item(id)?.kind != .file { try delete([id]) }
        case .put(let remote):
            if remote.kind == .board {
                let board = try JSONDecoder().decode(Board.self, from: remote.data)
                guard board.id == remote.id, board.color >= 0, remote.files.isEmpty else { throw invalid }
                try save(board)
                return
            }
            let incoming = try JSONDecoder().decode(Entry.self, from: remote.data)
            let existing = try item(remote.id)
            guard incoming.id == remote.id, incoming.kind != .file, existing == nil || existing?.kind == incoming.kind,
                  !incoming.edited || incoming.kind.isPicture,
                  Set(remote.files.keys).isSubset(of: media(incoming)),
                  media(incoming).subtracting(["thumb.png"]).isSubset(of: Set(remote.files.keys)) else { throw invalid }
            if remote.files.isEmpty {
                if existing == nil { try insert(incoming, deduplicate: false) }
                else { try update(incoming) }
                return
            }
            try importMedia(incoming) { destination in
                let downloads = root.appendingPathComponent("Sync/downloads", isDirectory: true).standardizedFileURL
                for (name, url) in remote.files {
                    try Task.checkCancellation()
                    guard validAsset(url) else { throw invalid }
                    let target = destination.appendingPathComponent(name)
                    // Official downloads are immutable, verified temporary files on our own
                    // volume. Link them in constant time even for multi-gigabyte recordings.
                    if url.deletingLastPathComponent().standardizedFileURL == downloads {
                        try FileManager.default.linkItem(at: url, to: target)
                    } else {
                        try FileManager.default.copyItem(at: url, to: target)
                    }
                }
            }
        }
    }
}

@MainActor
final class CloudLink: ObservableObject {
    @Published var feedback = ""
    @Published var active = false
    @Published private(set) var enabled = false
    /// Sync stopped because the account changed or its cloud zone was removed.
    @Published private(set) var needsReset = false
    let share = ShareController()
    private static let containerIdentifier = "iCloud.com.hedeqiang.stash"
    private let defaults: UserDefaults
    let supportsSync: Bool
    private var job: Task<Void, Never>?
    private var timer: Timer?
    private var sync: ShelfSync?
    private var models = [Browser]()
    private var model: Browser? { models.first }
    private var preparation: Task<Void, Error>?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        supportsSync = ShelfSync.supportsCloudKit(containerIdentifier: Self.containerIdentifier)
    }

    var unavailableMessage: String {
        L("This build doesn’t have iCloud access. History stays on this Mac. You can still set up link sharing below.",
          "当前版本没有 iCloud 权限，历史记录仅保存在此 Mac 上。你仍可在下方配置链接分享。")
    }

    /// Every browser reloads after a sync. They share one store.
    func configure(_ model: Browser, _ others: Browser...) {
        guard self.model == nil else { return }
        models = [model] + others
        let directory = model.store.root.appendingPathComponent("Sync", isDirectory: true)
        // A terminated process can leave upload chunks or downloaded originals, even
        // when sync is later disabled. A new transfer must not race this cleanup.
        preparation = Task.detached(priority: .utility) { try Self.removeStaleTransfers(in: directory) }
        guard supportsSync else { return }
        sync = ShelfSync(directory: directory, containerIdentifier: Self.containerIdentifier)
        if defaults.bool(forKey: "syncEnabled") { enable(true) }
    }

    nonisolated static func removeStaleTransfers(in directory: URL) throws {
        let files = FileManager.default
        guard files.fileExists(atPath: directory.path) else { return }
        guard try files.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory else {
            throw CocoaError(.fileWriteFileExists)
        }
        var failure: Error?
        for name in ["downloads", "uploads"] {
            let stage = directory.appendingPathComponent(name)
            guard files.fileExists(atPath: stage.path) else { continue }
            do { try files.removeItem(at: stage) }
            catch { failure = error }
        }
        if let failure { throw failure }
    }

    func enable(_ value: Bool) {
        guard supportsSync else { feedback = unavailableMessage; return }
        guard sync != nil else { feedback = L("Sync is unavailable", "同步不可用"); return }
        timer?.invalidate()
        timer = nil
        enabled = value
        defaults.set(value, forKey: "syncEnabled")
        if value {
            run()
            timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.run() }
            }
            timer?.tolerance = 20
        } else {
            job?.cancel()
            feedback = ""
        }
    }

    func run() {
        guard enabled, !active, let sync, let model else { return }
        active = true
        feedback = L("Syncing…", "同步中…")
        job = Task {
            defer { active = false; for browser in models { browser.reload() } }
            do {
                try await preparation?.value
                try Task.checkCancellation()
                let count = try await sync.synchronize(snapshot: { try model.store.snapshot() }, apply: { change in
                    try Task.checkCancellation()
                    try model.store.accept(change)
                })
                guard !Task.isCancelled else { return }
                let changes = count == 1 ? L("1 change", "1 项更改") : L("\(count) changes", "\(count) 项更改")
                feedback = L("Up to date", "已同步") + " · " + changes + " · " + Date().formatted(date: .omitted, time: .shortened)
            } catch {
                guard !Task.isCancelled else { return }
                if ShelfSync.requiresReset(error) { stopForReset() }
                feedback = error.localizedDescription
            }
        }
    }

    /// Turn sync off without cancelling the job that reported the error.
    private func stopForReset() {
        timer?.invalidate()
        timer = nil
        enabled = false
        needsReset = true
        defaults.set(false, forKey: "syncEnabled")
    }

    /// Start over with the account now signed in, after the user confirmed it.
    func resetAndEnable() {
        guard let sync, !active else { return }
        Task {
            do {
                try await sync.reset()
                needsReset = false
                enable(true)
            } catch { feedback = error.localizedDescription }
        }
    }
}

struct CloudView: View {
    @ObservedObject var link: CloudLink
    @Local var confirm = false
    @Local var confirmReset = false
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Toggle(L("Sync with iCloud", "使用 iCloud 同步"), isOn: Binding(get: { link.enabled }, set: { value in
                    if value { if link.needsReset { confirmReset = true } else { confirm = true } } else { link.enable(false) }
                })).toggleStyle(.switch).font(.headline).disabled(!link.supportsSync)
                if link.supportsSync {
                    Text(L("Your private iCloud database can sync history, original images, annotations, videos and pinboards every five minutes. Local file references are excluded. Deletions also sync.", "每五分钟通过私有 iCloud 数据库同步历史、原图、标注、视频和固定板。跳过本地文件引用，删除操作也会同步。"))
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button(L("Sync now", "立即同步")) { link.run() }.disabled(!link.enabled || link.active)
                        Text(link.feedback).font(.caption).textSelection(.enabled)
                    }
                    if link.needsReset {
                        Button(L("Reset sync for this account…", "为此账户重置同步…")) { confirmReset = true }
                            .disabled(link.active)
                    }
                } else {
                    Label(link.unavailableMessage, systemImage: "icloud.slash")
                        .foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
                }
                Divider()
                link.share.settingsView
            }.padding(24)
        }.alert(L("Sync this Mac’s history?", "同步这台 Mac 上的历史？"), isPresented: $confirm) {
            Button(L("Enable sync", "启用同步")) { link.enable(true) }
            Button(L("Cancel", "取消"), role: .cancel) {}
        } message: {
            Text(L("Original screenshots, including content underneath redactions, will be uploaded to your private iCloud account. Turning sync off leaves existing cloud data in place.", "原始截图也会上传到你的私有 iCloud 账户，包含打码前的内容。停用同步后，已有云端数据仍会保留。"))
        }
        .alert(L("Reset sync for the signed-in iCloud account?", "为当前登录的 iCloud 账户重置同步？"), isPresented: $confirmReset) {
            Button(L("Reset and sync", "重置并同步")) { link.resetAndEnable() }
            Button(L("Cancel", "取消"), role: .cancel) {}
        } message: {
            Text(L("Stash forgets what this Mac synced before. Its history, including original screenshots under redactions, uploads to the account signed in now, and items already in that account are added here. Nothing is deleted.",
                   "Stash 会忘记这台 Mac 之前的同步记录。本机历史（包含打码前的原始截图）将上传到当前登录的账户，该账户中已有的条目也会添加到本机。不会删除任何内容。"))
        }
    }
}
