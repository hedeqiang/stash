import AppKit
import SwiftUI
import StashUI

@MainActor
public final class ShareController {
    public var onCopy: (String) -> Void = { _ in }
    /// Opens Settings → Cloud. When set, the "not configured" alert offers a button for it.
    public var onOpenSettings: (() -> Void)?
    public var settingsView: some View { ShareSettings(store: preferences, draft: preferences.saved) }

    private let preferences = SharePreferences()
    private var transfer: Task<Void, Never>?
    private var progress: NSPanel?

    public init() {}

    /// Pass the flattened image or exported video, never the annotation document.
    public func share(file: URL) {
        guard transfer == nil else {
            NSApp.activate(ignoringOtherApps: true)
            progress?.makeKeyAndOrderFront(nil)
            return
        }
        let destination = preferences.saved
        guard destination.enabled else {
            let open = onOpenSettings
            if message(shareText("Enable sharing in Settings → Cloud and configure a private bucket.",
                                 "请在设置 → 云中开启分享并配置私有存储桶。"),
                       action: open == nil ? nil : shareText("Open Settings", "打开设置")) { open?() }
            return
        }
        let ext = file.pathExtension.lowercased()
        guard let approved = try? ShareFile(file) else {
            message(ShareFailure.invalidFile.localizedDescription)
            return
        }
        let size = ByteCountFormatter.string(fromByteCount: approved.bytes, countStyle: .file)
        let alert = NSAlert()
        alert.messageText = shareText("Upload \(file.lastPathComponent) (\(size))?", "上传 \(file.lastPathComponent)（\(size)）？")
        var lines = [destination.endpoint + "/" + destination.bucket]
        if !destination.worker.isEmpty { lines.append(destination.worker) }
        lines.append(shareText("Anyone with this link can download the file. Expiration stops access through this link. It does not delete the object.",
                               "持有链接的人可以下载文件。到期后链接失效，文件仍保存在存储桶中。"))
        alert.informativeText = lines.joined(separator: "\n\n")
        let duration = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 250, height: 26))
        duration.setAccessibilityLabel(shareText("Link expires in", "链接有效期"))
        duration.addItems(withTitles: [
            shareText("15 minutes", "15 分钟"), shareText("1 hour", "1 小时"),
            shareText("24 hours", "24 小时"), shareText("7 days", "7 天")
        ])
        duration.selectItem(at: 1)
        alert.accessoryView = duration
        alert.addButton(withTitle: shareText("Upload and copy link", "上传并复制链接"))
        alert.addButton(withTitle: shareText("Cancel", "取消"))
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn, preferences.saved == destination else { return }
        let seconds = [900, 3600, 86400, 604800][duration.indexOfSelectedItem]

        beginProgress()
        transfer = Task {
            defer { progress?.close(); progress = nil; transfer = nil }
            do {
                try Task.checkCancellation()
                let share = try S3Share(configuration: destination, keys: preferences.keys(), extension: ext, duration: seconds)
                let link = try await share.send(file: approved)
                try Task.checkCancellation()
                onCopy(link.absoluteString)
            } catch {
                if !Task.isCancelled { message(((error as? ShareFailure) ?? .transfer).localizedDescription) }
            }
        }
    }

    private func beginProgress() {
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: ShareProgress.size), styleMask: [.titled],
                            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        let view = ShareProgress { [weak self] in self?.transfer?.cancel() }
        panel.contentView = NSHostingView(rootView: view.stashLocale(in: panel) {
            shareText("Sharing with a private bucket", "正在分享至私有存储桶")
        })
        panel.center()
        progress = panel
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    /// Returns true when the optional action button was chosen.
    @discardableResult
    private func message(_ description: String, action: String? = nil) -> Bool {
        let alert = NSAlert()
        alert.messageText = shareText("Share link", "分享链接")
        alert.informativeText = description
        if let action {
            alert.addButton(withTitle: action)
            alert.addButton(withTitle: shareText("Cancel", "取消"))
        }
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn && action != nil
    }
}

struct ShareProgress: View {
    static let size = CGSize(width: 345, height: 88)
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 16) {
            ProgressView().controlSize(.small)
            Text(shareText("Uploading…", "正在上传…"))
            Spacer()
            Button(shareText("Cancel", "取消"), action: cancel)
        }
        .font(StashTheme.bodyFont).foregroundStyle(StashTheme.text)
        .padding(18).frame(width: Self.size.width, height: Self.size.height)
        .background(StashTheme.base).tint(StashTheme.accent)
    }
}
