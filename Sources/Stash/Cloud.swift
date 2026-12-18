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

    func snapshot() throws -> [SyncItem] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var result = try boards().map { SyncItem(id: $0.id, kind: .board, data: try encoder.encode($0)) }
        for item in try list(limit: -1) where item.kind != .file {
            var assets = [String: URL]()
            for name in media(item) {
                let file = url(item, name)
                if FileManager.default.fileExists(atPath: file.path) { assets[name] = file }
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
            let manager = FileManager.default
            let stage = root.appendingPathComponent(".receive-" + UUID().uuidString)
            let previous = stage.appendingPathComponent("old")
            let next = stage.appendingPathComponent("next")
            let dest = directory(incoming.id)
            try manager.createDirectory(at: next, withIntermediateDirectories: true)
            defer { if !manager.fileExists(atPath: previous.path) { try? manager.removeItem(at: stage) } }
            for (name, url) in remote.files {
                let meta = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard meta.isRegularFile == true, meta.isSymbolicLink != true else { throw invalid }
                try manager.copyItem(at: url, to: next.appendingPathComponent(name))
            }
            if manager.fileExists(atPath: dest.path) { try manager.moveItem(at: dest, to: previous) }
            do {
                if !remote.files.isEmpty { try manager.moveItem(at: next, to: dest) }
                if existing == nil { try insert(incoming, deduplicate: false) }
                else { try update(incoming) }
            } catch {
                if manager.fileExists(atPath: dest.path) { try manager.removeItem(at: dest) }
                if manager.fileExists(atPath: previous.path) { try manager.moveItem(at: previous, to: dest) }
                throw error
            }
            if manager.fileExists(atPath: previous.path) { try manager.removeItem(at: previous) }
        }
    }
}

@MainActor
final class CloudLink: ObservableObject {
    @Published var feedback = ""
    @Published var active = false
    @Published private(set) var enabled = false
    let share = ShareController()
    private var job: Task<Void, Never>?
    private var timer: Timer?
    private var sync: ShelfSync?
    private var model: Browser?

    func configure(_ model: Browser) {
        self.model = model
        sync = ShelfSync(directory: model.store.root.appendingPathComponent("Sync"), containerIdentifier: "iCloud.com.hedeqiang.stash")
        if UserDefaults.standard.bool(forKey: "syncEnabled") { enable(true) }
    }

    func enable(_ value: Bool) {
        guard sync != nil else { feedback = L("Unavailable in demo mode", "演示模式下不可用"); return }
        timer?.invalidate()
        timer = nil
        enabled = value
        UserDefaults.standard.set(value, forKey: "syncEnabled")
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
            defer { active = false; model.reload() }
            do {
                let count = try await sync.synchronize(snapshot: { try model.store.snapshot() }, apply: { change in
                    try Task.checkCancellation()
                    try model.store.accept(change)
                })
                guard !Task.isCancelled else { return }
                feedback = L("Up to date", "已同步") + " · \(count) · " + Date().formatted(date: .omitted, time: .shortened)
            } catch { if !Task.isCancelled { feedback = error.localizedDescription } }
        }
    }
}

struct CloudView: View {
    @ObservedObject var link: CloudLink
    @Local var confirm = false
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Toggle(L("Sync with iCloud", "使用 iCloud 同步"), isOn: Binding(get: { link.enabled }, set: { value in
                    if value { confirm = true } else { link.enable(false) }
                })).toggleStyle(.switch).font(.headline)
                Text(L("Your private iCloud database can sync history, original images, annotations, videos and pinboards every five minutes. Local file references are excluded. Deletions also sync.", "每五分钟通过私有 iCloud 数据库同步历史、原图、标注、视频和固定板。跳过本地文件引用，删除操作也会同步。"))
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button(L("Sync now", "立即同步")) { link.run() }.disabled(!link.enabled || link.active)
                    Text(link.feedback).font(.caption).textSelection(.enabled)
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
    }
}
