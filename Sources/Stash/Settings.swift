import SwiftUI
import AVFoundation
import ServiceManagement
import StashEditor
import StashUI
import StashTranslation

enum Page: Int, CaseIterable {
    case general, capture, clipboard, translate, shortcuts, privacy, cloud, about
    var title: String {
        switch self {
        case .general: L("General", "通用")
        case .capture: L("Capture", "截图")
        case .clipboard: L("Clipboard", "剪贴板")
        case .translate: L("Translate", "翻译")
        case .shortcuts: L("Shortcuts", "快捷键")
        case .privacy: L("Privacy", "隐私")
        case .cloud: L("Cloud", "云")
        case .about: L("About", "关于")
        }
    }
    var icon: String {
        ["gearshape", "viewfinder", "doc.on.clipboard", "character.bubble", "keyboard", "shield", "icloud", "info.circle"][rawValue]
    }
}

/// Bundle identifiers in the ignore list, one per line, in order and without repeats.
enum IgnoredApps {
    static func identifiers(_ list: String) -> [String] {
        var seen = Set<String>()
        return list.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    static func removing(_ id: String, from list: String) -> String {
        identifiers(list).filter { $0.lowercased() != id.lowercased() }.joined(separator: "\n")
    }

    static func adding(_ id: String, to list: String) -> String {
        let current = identifiers(list)
        guard !current.contains(where: { $0.lowercased() == id.lowercased() }) else { return list }
        return (current + [id]).joined(separator: "\n")
    }
}

private struct IgnoredAppRow: View {
    let id: String
    let remove: () -> Void
    @MainActor private static var cache: [String: (name: String, icon: NSImage)?] = [:]

    @MainActor private static func resolve(_ id: String) -> (name: String, icon: NSImage)? {
        if let cached = cache[id] { return cached }
        let found = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { url in
            (name: FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""),
             icon: NSWorkspace.shared.icon(forFile: url.path))
        }
        cache[id] = found
        return found
    }

    var body: some View {
        let app = Self.resolve(id)
        HStack(spacing: 10) {
            Group {
                if let icon = app?.icon { Image(nsImage: icon).resizable().grayscale(1) }
                else { Image(systemName: "app.dashed").font(.system(size: 18)).foregroundStyle(Ink.muted) }
            }.frame(width: 24, height: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(app?.name ?? id).lineLimit(1)
                if app != nil {
                    Text(id).font(Ink.metaFont).foregroundStyle(Ink.muted).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer()
            Symbol("minus.circle", L("Remove \(app?.name ?? id)", "移除 \(app?.name ?? id)"), remove)
        }.accessibilityElement(children: .contain)
    }
}

/// The copyright line on About. License texts ship in the app bundle (LICENSE, ServiceIcons/LICENSE).
enum AboutText {
    static var copyright: String {
        Bundle.main.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String
            ?? "© 2026 hedeqiang and Stash contributors · MIT"
    }
}

enum Preferences {
    static let defaultAppearance = "dark"

    static let defaults = UserDefaults.standard
    static var ignored: Set<String> {
        let list = defaults.string(forKey: "ignored") ?? ClipboardValue.defaultIgnored.joined(separator: "\n")
        return Set(list.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
    }
    static var days: Int { defaults.object(forKey: "retention") as? Int ?? 30 }
    static var folder: URL { URL(fileURLWithPath: defaults.string(forKey: "folder") ?? NSHomeDirectory() + "/Pictures/Stash") }
    static var format: ImageFormat { ImageFormat(rawValue: defaults.string(forKey: "format") ?? "") ?? .png }
    static func storage(at root: URL) async -> String {
        let size = await Task.detached { () -> Int64 in
            let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey])
            var total: Int64 = 0
            while let url = files?.nextObject() as? URL { total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
            return total
        }.value
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }
    static func appearance(_ style: String) {
        switch style {
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        default: NSApp.appearance = nil
        }
    }
}

enum AppPermission: CaseIterable, Identifiable {
    case screen, accessibility, microphone, camera
    var id: Self { self }
    var title: String {
        switch self {
        case .screen: L("Screen & System Audio Recording", "屏幕与系统录音")
        case .accessibility: L("Accessibility", "辅助功能")
        case .microphone: L("Microphone", "麦克风")
        case .camera: L("Camera", "摄像头")
        }
    }
    var detail: String {
        switch self {
        case .screen: L("For captures, recordings and grabbing text.", "用于截图、录屏和屏幕取字。")
        case .accessibility: L("For pasting back and reading selected text.", "用于粘贴回原应用和读取选中文字。")
        case .microphone: L("For your voice in recordings.", "用于录屏时录入声音。")
        case .camera: L("For the camera in recordings.", "用于录屏时的摄像头画面。")
        }
    }
    var icon: String {
        switch self {
        case .screen: "viewfinder"
        case .accessibility: "accessibility"
        case .microphone: "mic"
        case .camera: "video"
        }
    }
    var supportsAppDrop: Bool { self == .screen || self == .accessibility }
    var settingsURL: URL {
        let pane = switch self {
        case .screen: "ScreenCapture"
        case .accessibility: "Accessibility"
        case .microphone: "Microphone"
        case .camera: "Camera"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + pane)!
    }
    var media: AVMediaType? {
        switch self {
        case .camera: .video
        case .microphone: .audio
        default: nil
        }
    }

    @MainActor
    func openSettings(granted: Bool, prompt: () -> Void = {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }, openURL: (URL) -> Bool = { NSWorkspace.shared.open($0) }) -> Bool {
        // Opening the pane alone doesn't register Stash in the Accessibility list.
        if self == .accessibility && !granted { prompt() }
        return openURL(settingsURL)
    }
}

@MainActor
final class PermissionState: ObservableObject {
    @Published private(set) var allowed = Set<AppPermission>()
    @Published private(set) var requested = Set<AppPermission>()
    @Published var failedToOpen = false
    private enum Outcome { case accepted, rejected, stillOff }
    @Published private var feedback: [AppPermission: Outcome] = [:]
    private var remainingChecks: [AppPermission: Int] = [:]
    private var guiding: AppPermission?
    let appURL: URL?
    private let live: Bool
    private var panel: FloatingPanel?
    private var refresh: Task<Void, Never>?
    /// The guide closes on its own after this, or once the user leaves System Settings.
    static let guideLifetime: TimeInterval = 20
    private var guideDeadline: Date?
    private var visitedSettings = false
    private var activation: NSObjectProtocol?
    private static let screenRequestedKey = "permission.screen.requested"

    init() {
        live = true
        appURL = Self.appLocation(Bundle.main)
    }

    init(preview: URL?, allowed: Set<AppPermission> = [], requested: Set<AppPermission> = []) {
        live = false
        appURL = preview
        self.allowed = allowed
        self.requested = requested
    }

    static func appLocation(_ bundle: Bundle) -> URL? {
        let url = bundle.bundleURL.standardizedFileURL
        guard bundle.bundleIdentifier == "com.hedeqiang.stash",
              url.isFileURL, url.pathExtension.lowercased() == "app",
              let binary = bundle.executableURL, FileManager.default.isExecutableFile(atPath: binary.path) else { return nil }
        return url
    }

    var grants: [String: Bool] {
        ["screen": allowed.contains(.screen), "accessibility": allowed.contains(.accessibility),
         "microphone": allowed.contains(.microphone), "camera": allowed.contains(.camera)]
    }

    func check() {
        guard live else { return }
        var grants = Set<AppPermission>()
        if CGPreflightScreenCaptureAccess() { grants.insert(.screen) }
        if AXIsProcessTrusted() { grants.insert(.accessibility) }
        for kind in [AppPermission.microphone, .camera] {
            if let device = kind.media {
                let status = AVCaptureDevice.authorizationStatus(for: device)
                if status == .authorized { grants.insert(kind) }
                if status != .notDetermined, !requested.contains(kind) { requested.insert(kind) }
            }
        }
        if UserDefaults.standard.bool(forKey: Self.screenRequestedKey), !requested.contains(.screen) { requested.insert(.screen) }
        if grants != allowed { allowed = grants }
        for kind in grants where remainingChecks[kind] != nil { stopWatching(kind) }
    }

    /// macOS often applies a new Screen Recording grant only after the app relaunches.
    var mayNeedRelaunch: Bool { live && requested.contains(.screen) && !allowed.contains(.screen) }

    /// Start a new copy, then quit this one, as long as nothing unsaved blocks quitting.
    static func relaunch() {
        if let app = NSApp.delegate as? App, !app.canEndSession(forUpdate: false) { return }
        let options = NSWorkspace.OpenConfiguration()
        options.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: options) { _, error in
            Task { @MainActor in
                if error == nil { NSApp.terminate(nil) }
                else { NSSound.beep() }
            }
        }
    }

    func finishedDrop(_ kind: AppPermission, accepted: Bool) {
        guard kind.supportsAppDrop else { return }
        check()
        guard !allowed.contains(kind) else { return }
        feedback[kind] = accepted ? .accepted : .rejected
        // A drop from the settings row can leave its feedback hidden behind macOS.
        if live, guiding != kind { showGuide(kind, on: FloatingPanel.screen) }
        extendGuide()
        watch(kind)
    }

    func recheck(_ kind: AppPermission) {
        check()
        guard kind.supportsAppDrop, !allowed.contains(kind) else { return }
        feedback[kind] = .stillOff
        extendGuide()
        watch(kind)
    }

    func dropFeedback(_ kind: AppPermission) -> String? {
        guard let outcome = feedback[kind], !allowed.contains(kind) else { return nil }
        if outcome == .stillOff {
            return L("Still off. Turn on Stash, then reopen it if macOS asks.",
                     "仍未开启。打开 Stash 的开关，系统提示时重新打开应用。")
        }
        if outcome == .accepted {
            return L("Added. Now turn on Stash in the list.",
                     "已添加，请打开列表中 Stash 的开关。")
        }
        return L("Not added. Use + to add Stash from Applications.",
                 "未能添加，请点 ＋ 从「应用程序」添加 Stash。")
    }

    func request(_ kind: AppPermission) {
        guard live else { return }
        if let media = kind.media {
            guard AVCaptureDevice.authorizationStatus(for: media) == .notDetermined else { open(kind); return }
            Task { [weak self] in
                _ = await AVCaptureDevice.requestAccess(for: media)
                self?.check()
            }
            return
        }
        if kind == .screen {
            // The first request shows the system prompt. Opening System Settings in the
            // same click would cover it, so only open the pane on a later request.
            guard UserDefaults.standard.bool(forKey: Self.screenRequestedKey) else {
                UserDefaults.standard.set(true, forKey: Self.screenRequestedKey)
                if !CGRequestScreenCaptureAccess() { requested.insert(.screen) }
                check()
                return
            }
            if !CGRequestScreenCaptureAccess() { open(kind) }
        } else {
            check()
            if !allowed.contains(kind) { requested.insert(kind); open(kind) }
        }
        check()
    }

    func open(_ kind: AppPermission) {
        guard live else { return }
        closeGuide()
        check()
        let screen = FloatingPanel.screen
        failedToOpen = !kind.openSettings(granted: allowed.contains(kind))
        guard !failedToOpen, kind.supportsAppDrop, !allowed.contains(kind) else { return }
        showGuide(kind, on: screen)
        watch(kind)
    }

    private func showGuide(_ kind: AppPermission, on screen: CGRect) {
        guard let appURL else { return }
        closeGuide()
        let guide = PermissionGuide(kind: kind, appURL: appURL,
                                    request: { [weak self] in self?.request(kind) },
                                    close: { [weak self] in self?.dismiss() }, state: self)
        let helper = FloatingPanel(guide, size: PermissionGuide.size, interactive: false)
        helper.setFrameOrigin(NSPoint(x: screen.minX + 16, y: screen.midY - PermissionGuide.size.height / 2))
        helper.isMovableByWindowBackground = true
        helper.title = kind.title
        helper.orderFrontRegardless()
        panel = helper
        guiding = kind
        extendGuide()
        visitedSettings = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.systemSettings
        activation = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let identifier = app?.bundleIdentifier
            MainActor.assumeIsolated { self?.activated(identifier) }
        }
    }

    private static let systemSettings = "com.apple.systempreferences"

    /// Close the guide once the user has been to System Settings and moved on.
    /// Finder and Stash stay allowed: the guide offers dragging the app from either.
    func activated(_ identifier: String?) {
        guard guiding != nil else { return }
        if identifier == Self.systemSettings { visitedSettings = true; return }
        guard visitedSettings, identifier != "com.apple.finder", identifier != Bundle.main.bundleIdentifier else { return }
        closeGuide()
    }

    private func extendGuide() { if guiding != nil { guideDeadline = Date().addingTimeInterval(Self.guideLifetime) } }

    // One timer checks both rows. A drag or a retry gets its own full three
    // minutes, even if the floating guide was about to time out.
    private func watch(_ kind: AppPermission) {
        if let guiding, guiding != kind { closeGuide() }
        remainingChecks[kind] = 180
        guard live, refresh == nil else { return }
        refresh = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                self.pollPermissions()
            }
        }
    }

    func pollPermissions() {
        check()
        if let guideDeadline, Date() >= guideDeadline { closeGuide() }
        for (kind, remaining) in remainingChecks {
            if remaining <= 1 { stopWatching(kind) }
            else { remainingChecks[kind] = remaining - 1 }
        }
    }

    private func stopWatching(_ kind: AppPermission) {
        remainingChecks[kind] = nil
        feedback[kind] = nil
        if guiding == kind { closeGuide() }
        if remainingChecks.isEmpty {
            refresh?.cancel()
            refresh = nil
        }
    }

    private func closeGuide() {
        guiding = nil
        guideDeadline = nil
        visitedSettings = false
        if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
        activation = nil
        panel?.orderOut(nil)
        panel = nil
    }

    func dismiss() {
        refresh?.cancel()
        refresh = nil
        remainingChecks.removeAll()
        feedback.removeAll()
        closeGuide()
    }
}

// Export a Finder-compatible file URL for the running bundle. A successful drop
// does not imply authorization. Only macOS permission checks update the status.
@MainActor
final class PermissionDragSource: NSView, NSDraggingSource {
    var url: URL?
    var completed: (Bool) -> Void = { _ in }
    private var start: NSPoint?
    override var acceptsFirstResponder: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { start = event.locationInWindow }
    override func mouseUp(with event: NSEvent) { start = nil }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

    static func icon(for url: URL) -> NSImage {
        // Use the running bundle's artwork even while Finder caches an older installation.
        NSImage(contentsOf: url.appendingPathComponent("Contents/Resources/Stash.icns"))
            ?? NSWorkspace.shared.icon(forFile: url.path)
    }

    // Give AppKit the file object itself, so it can vend the native file
    // representations and access metadata to another process.
    static func item(for url: URL) -> NSURL? {
        guard url.isFileURL, let bundle = Bundle(url: url),
              let app = PermissionState.appLocation(bundle) else { return nil }
        return app as NSURL
    }

    override func mouseDragged(with event: NSEvent) {
        let point = event.locationInWindow
        guard let start, hypot(point.x - start.x, point.y - start.y) >= 4 else { return }
        self.start = nil
        guard let url, let item = Self.item(for: url) else { completed(false); return }
        let center = convert(point, from: nil)
        let dragging = NSDraggingItem(pasteboardWriter: item)
        dragging.setDraggingFrame(NSRect(x: center.x - 26, y: center.y - 26, width: 52, height: 52),
                                  contents: Self.icon(for: url))
        beginDraggingSession(with: [dragging], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        [.copy, .link, .generic]
    }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        completed(!operation.isEmpty)
    }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }
}

private struct PermissionDragArea: NSViewRepresentable {
    let appURL: URL
    let completed: (Bool) -> Void
    func makeNSView(context: Context) -> PermissionDragSource { PermissionDragSource() }
    func updateNSView(_ view: PermissionDragSource, context: Context) {
        view.url = appURL
        view.completed = completed
    }
}

struct AppDragChip: View {
    let url: URL
    let completed: (Bool) -> Void
    @Local private var hovered = false
    var body: some View {
        HStack(spacing: 7) {
            Image(nsImage: PermissionDragSource.icon(for: url)).resizable().frame(width: 23, height: 23)
            Text(url.lastPathComponent).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.middle)
            Image(systemName: "hand.draw").font(.system(size: 13)).foregroundStyle(Ink.accent)
        }.padding(.horizontal, 9).frame(minWidth: 128, maxWidth: 175).frame(height: 36)
            .background(Ink.accent.opacity(hovered ? 0.19 : 0.07), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Ink.accent.opacity(hovered ? 1 : 0.65),
                     style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
            .overlay(PermissionDragArea(appURL: url, completed: completed))
            .onHover { hovered = $0 }
            .help(L("Drag this app to the permission list", "将此应用拖进权限列表") + "\n" + url.path)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L("Drag Stash to the permission list", "将 Stash 拖入权限列表"))
            .accessibilityAction(named: L("Show in Finder", "在访达中显示")) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
    }
}

struct PermissionGuide: View {
    static let size = CGSize(width: 330, height: 252)
    let kind: AppPermission
    let appURL: URL
    let request: () -> Void
    let close: () -> Void
    @ObservedObject var state = PermissionState(preview: nil)
    var body: some View {
        let feedback = state.dropFeedback(kind)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: kind.icon).foregroundStyle(Ink.accent)
                Text(kind.title).font(Ink.headingFont).lineLimit(2)
                Spacer(minLength: 0)
                Symbol("xmark", L("Close", "关闭"), close)
            }
            Text(feedback ?? L("Turn on Stash in the list. If it’s missing, drag it in.",
                               "打开列表中 Stash 的开关；没有的话把它拖进去。"))
                .font(Ink.bodyFont).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(feedback == nil ? Ink.text : Ink.accent)
            HStack(spacing: 9) {
                AppDragChip(url: appURL) { state.finishedDrop(kind, accepted: $0) }
                Image(systemName: "arrow.right").foregroundStyle(Ink.accent)
            }.frame(maxWidth: .infinity)
            Spacer(minLength: 0)
            HStack {
                if kind == .screen {
                    Button(L("Relaunch Stash", "重新启动 Stash")) { PermissionState.relaunch() }
                        .buttonStyle(.plain).foregroundStyle(Ink.accent)
                        .help(L("Already turned on? macOS applies Screen Recording after Stash relaunches.",
                                "已打开开关？macOS 需要重新启动 Stash 才能生效。"))
                } else {
                    Button(L("Check again", "重新检查")) { state.recheck(kind) }
                        .buttonStyle(.plain).foregroundStyle(Ink.accent)
                }
                Spacer(minLength: 2)
                Button(L("Show in Finder", "在访达中显示")) {
                    NSWorkspace.shared.activateFileViewerSelecting([appURL])
                }.buttonStyle(.plain).foregroundStyle(Ink.accent)
            }.font(Ink.detailFont).foregroundStyle(Ink.muted)
            Button(action: request) {
                Text(L("Request access…", "请求系统授权…")).frame(maxWidth: .infinity)
            }.buttonStyle(Primary())
        }.padding(16).frame(width: Self.size.width, height: Self.size.height)
            .foregroundStyle(Ink.text).background(Ink.base)
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Ink.line))
    }
}

struct PermissionRow: View {
    @ObservedObject var state: PermissionState
    let kind: AppPermission
    var granted: Bool { state.allowed.contains(kind) }
    private var detail: String {
        guard granted else { return state.dropFeedback(kind) ?? kind.detail }
        switch kind {
        case .screen, .accessibility, .microphone, .camera: return kind.detail
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: kind.icon).font(.system(size: 16)).foregroundStyle(Ink.accent)
                    .frame(width: 30, height: 30).background(Ink.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 4) {
                    Text(kind.title).font(Ink.bodyFont.weight(.semibold))
                    Text(detail).font(Ink.detailFont).lineSpacing(2).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 2)
                if granted {
                    Label(L("Allowed", "已允许"), systemImage: "checkmark.circle.fill").foregroundStyle(Ink.success)
                } else if !kind.supportsAppDrop && state.requested.contains(kind) {
                    Button(L("Open Settings", "打开设置")) { state.open(kind) }
                } else {
                    Button(L("Allow…", "允许…")) { state.request(kind) }
                }
            }
            // The drag helper only helps once System Settings is open; before that, Allow… is enough.
            if !granted && kind.supportsAppDrop && state.requested.contains(kind) {
                HStack(spacing: 10) {
                    Button(L("Open System Settings", "打开系统设置")) { state.open(kind) }
                        .buttonStyle(.plain).foregroundStyle(Ink.accent)
                    if kind == .screen && state.mayNeedRelaunch {
                        Button(L("Relaunch Stash", "重新启动 Stash")) { PermissionState.relaunch() }
                            .buttonStyle(.plain).foregroundStyle(Ink.accent)
                            .help(L("Already turned on? macOS applies Screen Recording after Stash relaunches.",
                                    "已打开开关？macOS 需要重新启动 Stash 才能生效。"))
                    }
                    if let url = state.appURL {
                        Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(Ink.muted)
                        Text(L("Drag to list", "拖入列表")).foregroundStyle(Ink.muted)
                        AppDragChip(url: url) { state.finishedDrop(kind, accepted: $0) }
                    }
                }.font(Ink.detailFont).padding(.leading, 42)
            }
        }.padding(.vertical, 9)
    }
}

struct Welcome: View {
    @ObservedObject var permissions = PermissionState()
    var shortcuts: Shortcuts? = nil
    @Local var stage = 0
    /// "Keep history off" still walks through the permission steps.
    @Local var keepHistory = true
    let done: (Bool) -> Void
    private var heading: String {
        switch stage {
        case 0: L("Clipboard history on this Mac", "在这台 Mac 上保留剪贴板历史")
        case 1: L("Capture your screen", "截取屏幕内容")
        default: L("Paste without switching apps", "直接粘贴回原应用")
        }
    }

    private var progress: some View {
        HStack(spacing: 5) {
            ForEach(0..<3, id: \.self) { index in
                Capsule().fill(index <= stage ? Ink.accent : Ink.line).frame(width: 22, height: 4)
            }
            Text("\(stage + 1) / 3").monospacedDigit().foregroundStyle(Ink.muted)
                .font(.system(size: 12, weight: .medium)).padding(.leading, 4)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("Step \(stage + 1) of 3", "第 \(stage + 1) 步，共 3 步"))
    }

    private var history: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("What you copy stays on this Mac for 30 days. Pause anytime from the menu bar.",
                   "复制的内容保留 30 天，只存在本机。可随时从菜单栏暂停。"))
                .font(Ink.bodyFont).lineSpacing(4)
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "lock.shield").font(.system(size: 16)).foregroundStyle(Ink.accent)
                Text(L("Password managers’ copies are skipped. Other sensitive text may still be saved.",
                       "会跳过密码管理器标记的内容，其他敏感文字仍可能被记录。"))
                    .font(Ink.bodyFont).lineSpacing(4).foregroundStyle(Ink.muted)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
                .background(Ink.card, in: RoundedRectangle(cornerRadius: 11))
        }.fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 11) {
                StashBadge(size: 40)
                Text("Stash").font(.system(size: 24, weight: .bold))
                Spacer()
                progress
            }.padding(.bottom, 7)
            Text(heading).font(Ink.titleFont).accessibilityAddTraits(.isHeader)
            if stage == 0 {
                history
            } else {
                PermissionRow(state: permissions, kind: stage == 1 ? .screen : .accessibility)
                    .padding(.horizontal, 15).padding(.vertical, 6)
                    .background(Ink.card, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Ink.line))
                if stage == 1, let shortcuts { CaptureShortcutSuggestion(shortcuts: shortcuts) }
            }
            Spacer(minLength: 0)
            HStack(spacing: 12) {
                Button {
                    if stage == 0 { keepHistory = false; stage = 1 } else { stage -= 1 }
                } label: {
                    Text(stage == 0 ? L("Keep history off", "暂不记录") : L("Back", "上一步"))
                        .font(Ink.controlFont)
                        .padding(.horizontal, 13).frame(height: 32)
                        .background(Ink.hover, in: RoundedRectangle(cornerRadius: 7))
                }.buttonStyle(HoverButton())
                Spacer(minLength: 0)
                Button(stage == 0 ? L("Enable history", "启用历史") : stage == 1 ? L("Continue", "继续") : L("Open Shelf", "打开 Shelf")) {
                    if stage == 0 { keepHistory = true }
                    if stage == 2 { done(keepHistory) } else { stage += 1 }
                }.buttonStyle(Primary(height: 32))
            }
        }.padding(30).frame(width: 570, height: 382)
            .background(Ink.base).foregroundStyle(Ink.text)
            .alert(L("Open Privacy & Security in System Settings", "请在系统设置中打开隐私与安全"),
                   isPresented: $permissions.failedToOpen) { Button(L("OK", "好")) {} }
            .onAppear { permissions.check() }
            .onDisappear { permissions.dismiss() }
            .onChange(of: stage) { permissions.dismiss() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in permissions.check() }
    }
}

@MainActor
final class SettingsSession: NSObject, ObservableObject, NSWindowDelegate {
    @Published private(set) var page: Page
    var hasServiceEdits = false
    private let confirmDiscard: () -> Bool

    init(page: Page, confirmDiscard: @escaping () -> Bool) {
        self.page = page
        self.confirmDiscard = confirmDiscard
    }

    func select(_ destination: Page) {
        guard destination != page, canLeave() else { return }
        hasServiceEdits = false
        page = destination
    }

    func canLeave() -> Bool { !hasServiceEdits || confirmDiscard() }
    func windowShouldClose(_ sender: NSWindow) -> Bool { canLeave() }
    func windowWillClose(_ notification: Notification) {
        // Release the secure editor and cancel pending requests when the window closes.
        guard let window = notification.object as? NSWindow else { return }
        window.delegate = nil
        window.contentView = nil
    }
}

/// Keep standard controls and Section semantics without the variable insets
/// and width cap that macOS adds to a grouped Form.
struct SettingsForm<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                ForEach(sections: content) { section in
                    VStack(alignment: .leading, spacing: 8) {
                        if !section.header.isEmpty {
                            section.header.font(Ink.headingFont).accessibilityAddTraits(.isHeader)
                        }
                        VStack(spacing: 0) {
                            ForEach(section.content) { row in
                                row.padding(.vertical, 6)
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                if row.id != section.content.last?.id { Ink.line.frame(height: 1) }
                            }
                        }
                        .padding(.horizontal, 16)
                        .background(Ink.card, in: RoundedRectangle(cornerRadius: Ink.cardRadius))
                        if !section.footer.isEmpty {
                            section.footer.font(Ink.detailFont).foregroundStyle(Ink.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .padding(.horizontal, 32).padding(.bottom, 24)
        }
        .font(Ink.bodyFont).foregroundStyle(Ink.text).toggleStyle(StashSwitch())
        .labeledContentStyle(SettingsRow())
    }
}

private struct SettingsRow: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 16) {
            configuration.label
            Spacer(minLength: 0)
            HStack(spacing: 8) { configuration.content }
                .labelsHidden()
        }
    }
}

struct SettingsView: View {
    @ObservedObject var session: SettingsSession
    private var page: Page { session.page }
    var cloud = CloudLink()
    let shortcuts: Shortcuts
    let translation: TranslationController
    let store: History
    let cleanup: (Bool) -> Void
    let notify: (String) -> Void
    @ObservedObject var permissions = PermissionState()
    @AppStorage("appearance") var appearance = Preferences.defaultAppearance
    @AppStorage("shelfTop") var top = false
    @AppStorage("afterCapture") var afterCapture = "copy"
    @AppStorage("cursor") var cursor = false
    @AppStorage("shadow") var shadow = true
    @AppStorage("sound") var sound = true
    @AppStorage("delay") var delay = 0
    @AppStorage("format") var format = "png"
    @AppStorage("retina") var retina = true
    @AppStorage("folder") var folder = Preferences.folder.path
    @AppStorage("retention") var days = 30
    @AppStorage("ignored") var ignored = ClipboardValue.defaultIgnored.joined(separator: "\n")
    @AppStorage("onDemand") var onDemand = false
    @AppStorage("ignoreVerificationCodes") var ignoreVerificationCodes = false
    @Local var launch = SMAppService.mainApp.status
    @Local var diskUsage = ""
    /// A shorter retention waiting for confirmation, with the number of items it deletes now.
    @Local var shorterRetention: (days: Int, count: Int)?
    private var sidebar: some View {
        VStack(spacing: 4) {
            ForEach(Page.allCases, id: \.self) { tab in
                let active = page == tab
                Button { session.select(tab) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: tab.icon).frame(width: 18)
                        Text(tab.title).lineLimit(1)
                        Spacer(minLength: 0)
                        if active { Image(systemName: "checkmark").font(Ink.metaFont) }
                    }
                    .font(Ink.controlFont)
                    .foregroundStyle(active ? Ink.accent : Ink.text)
                    .padding(.horizontal, 10).frame(height: 32)
                    .background(active ? Ink.selected : .clear, in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }.buttonStyle(HoverButton()).stashSelection(active)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.top, 52)
        .frame(width: 184).background(Ink.canvas)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Ink.line.frame(width: 1)
            VStack(alignment: .leading, spacing: 0) {
                Text(page.title).font(Ink.titleFont).foregroundStyle(Ink.text)
                    .padding(.horizontal, 32).frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                Group {
                    switch page {
                    case .translate: translation.settingsView { session.hasServiceEdits = $0 }
                    case .cloud: CloudView(link: cloud)
                    case .shortcuts: ShortcutSettings(shortcuts: shortcuts)
                    default: SettingsForm { form }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }.frame(maxWidth: 924)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }.frame(minWidth: 790, minHeight: 560).tint(Ink.accent)
            .background(Ink.base)
            .onChange(of: page) { permissions.dismiss(); if page == .privacy { permissions.check() } }
            .alert(L("Open Privacy & Security in System Settings", "请在系统设置中打开隐私与安全"),
                   isPresented: $permissions.failedToOpen) { Button(L("OK", "好")) {} }
            .alert(L("Delete older items now?", "现在删除较早的条目？"), isPresented: Binding(
                get: { shorterRetention != nil }, set: { if !$0 { shorterRetention = nil } })) {
                Button(L("Cancel", "取消"), role: .cancel) { shorterRetention = nil }
                Button(L("Delete", "删除"), role: .destructive) {
                    guard let pending = shorterRetention else { return }
                    shorterRetention = nil
                    days = pending.days
                    cleanup(false)
                }
            } message: {
                let count = shorterRetention?.count ?? 0
                Text(L("\(count) items are older than the new limit and will be deleted with their local media. Pinboard items and favorites are kept.",
                       "有 \(count) 个条目超过新的保留期限，将连同本地媒体一起删除。固定板中的条目和收藏会保留。"))
            }
            .onAppear { permissions.check() }
            .onDisappear { permissions.dismiss() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                permissions.check()
                launch = SMAppService.mainApp.status
            }
    }

    /// Shortening retention deletes items right away, so confirm when it would delete any.
    private var retention: Binding<Int> {
        Binding(get: { days }, set: { next in
            guard next != days else { return }
            let shorter = next > 0 && (days == 0 || next < days)
            let count = shorter ? (try? store.expiredCount(before: Date().addingTimeInterval(-86400 * Double(next)))) ?? 0 : 0
            if count > 0 { shorterRetention = (next, count) } else { days = next }
        })
    }

    private var launchAtLogin: some View {
        Toggle(L("Launch at login", "登录时启动"), isOn: Binding(
            get: { launch == .enabled || launch == .requiresApproval }, set: { enable in
            Task {
                do {
                    if enable { try SMAppService.mainApp.register() }
                    else { try await SMAppService.mainApp.unregister() }
                } catch { notify(error.localizedDescription) }
                launch = SMAppService.mainApp.status
            }
        }))
    }

    @ViewBuilder var form: some View {
        switch page {
        case .general:
            Section {
                launchAtLogin
                if launch == .requiresApproval {
                    HStack {
                        Text(L("macOS needs your approval in System Settings → General → Login Items before Stash can open at login.",
                               "需要在系统设置 → 通用 → 登录项中允许 Stash，才能在登录时启动。"))
                            .font(Ink.detailFont).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button(L("Open Login Items…", "打开登录项…")) { SMAppService.openSystemSettingsLoginItems() }
                    }
                }
                Picker(L("Interface language", "界面语言"), selection: Binding(
                    get: { InterfaceLanguage.current },
                    set: { language in
                        InterfaceLanguage.current = language
                        (NSApp.delegate as? App)?.refreshInterfaceLanguage()
                    }
                )) {
                    Text(L("System", "跟随系统")).tag(InterfaceLanguage.system)
                    Text("简体中文").tag(InterfaceLanguage.simplifiedChinese)
                    Text("English").tag(InterfaceLanguage.english)
                }.pickerStyle(.segmented)
                Picker(L("Appearance", "外观"), selection: $appearance) {
                    Text(L("System", "跟随系统")).tag("auto")
                    Text(L("Light", "浅色")).tag("light")
                    Text(L("Dark", "深色")).tag("dark")
                }.pickerStyle(.segmented).onChange(of: appearance) { _, v in Preferences.appearance(v) }
                Picker(L("Shelf position", "Shelf 位置"), selection: $top) {
                    Text(L("Bottom", "底部")).tag(false)
                    Text(L("Top", "顶部")).tag(true)
                }.pickerStyle(.segmented)
            }
            // Version and links live on About; General only holds how updates are checked.
            Section(L("Updates", "更新")) {
                UpdateSettingsRows()
            }
        case .about:
            Section {
                HStack(spacing: 14) {
                    StashBadge(size: 52)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Stash").font(Ink.titleFont)
                        Text(L("Version \(UpdateVersion.display)", "版本 \(UpdateVersion.display)"))
                            .foregroundStyle(Ink.muted).textSelection(.enabled)
                        Text(AboutText.copyright).font(Ink.detailFont).foregroundStyle(Ink.muted)
                    }
                }.padding(.vertical, 4).accessibilityElement(children: .combine)
                Link(destination: URL(string: "https://github.com/hedeqiang/stash")!) {
                    Label(L("Source code", "源代码"), systemImage: "chevron.left.forwardslash.chevron.right")
                }.foregroundStyle(Ink.link)
                Link(destination: URL(string: "https://github.com/hedeqiang/stash/issues/new/choose")!) {
                    Label(L("Report a problem", "反馈问题"), systemImage: "bubble.left")
                }.foregroundStyle(Ink.link)
            }
        case .capture:
            Section {
                Picker(L("After capture", "截图后"), selection: $afterCapture) {
                    Text(L("Copy & show actions", "复制并显示快捷面板")).tag("copy")
                    Text(L("Show actions", "仅显示快捷面板")).tag("panel")
                    Text(L("Save to folder", "保存到文件夹")).tag("save")
                    Text(Action.edit.label).tag("edit")
                    Text(Action.pin.label).tag("pin")
                }
                Picker(L("Delay", "延时"), selection: $delay) {
                    ForEach([0, 3, 5, 10], id: \.self) { Text(L("\($0) s", "\($0) 秒")).tag($0) }
                }
                Toggle(L("Include cursor", "包含光标"), isOn: $cursor)
                Toggle(L("Window shadow", "窗口阴影"), isOn: $shadow)
                Toggle(L("Play shutter sound", "播放截图音效"), isOn: $sound)
            }
            Section {
                Picker(L("Save as", "保存格式"), selection: $format) {
                    ForEach(ImageFormat.allCases, id: \.rawValue) { Text($0.rawValue.uppercased()).tag($0.rawValue) }
                }.pickerStyle(.segmented)
                Toggle(L("Retain 2× resolution", "保留 2× 分辨率"), isOn: $retina)
                LabeledContent(L("Save location", "保存位置")) {
                    Text((folder as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                        .help(folder)
                    Button(L("Choose…", "选择…")) {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
                        if panel.runModal() == .OK, let url = panel.url { folder = url.path }
                    }
                }
            }
        case .clipboard:
            Section {
                Toggle(L("Only read clipboard when opening Shelf", "仅在打开 Shelf 时读取剪贴板"), isOn: $onDemand)
                Picker(L("Keep history", "历史保留期限"), selection: retention) {
                    Text(L("7 days", "7 天")).tag(7)
                    Text(L("30 days", "30 天")).tag(30)
                    Text(L("1 year", "1 年")).tag(365)
                    Text(L("Forever", "永久")).tag(0)
                }.pickerStyle(.segmented)
            } footer: {
                Text(L("Pinboards and favorites are always kept.", "固定板和收藏不会被清理。"))
                    .font(Ink.detailFont).foregroundStyle(Ink.muted)
            }
            WebPreviewSettings(previews: store.linkPreviews)
            Section {
                LabeledContent(L("Local storage", "本地占用")) {
                    Text(diskUsage)
                    Button(L("Show in Finder", "在访达中显示")) { NSWorkspace.shared.open(store.root) }
                }
                LabeledContent(L("Clean up", "清理")) {
                    Button(L("Remove expired", "清理过期条目")) { cleanup(false) }
                    Button(L("Clear unpinned…", "清空未固定…"), role: .destructive) { cleanup(true) }
                }
            }.task {
                diskUsage = await Preferences.storage(at: store.root)
            }
        case .privacy:
            Section(L("Permissions", "系统权限")) {
                ForEach(AppPermission.allCases) { kind in PermissionRow(state: permissions, kind: kind) }
            }
            Section {
                Toggle(L("Ignore likely verification codes", "忽略疑似验证码"), isOn: $ignoreVerificationCodes)
            } header: {
                Text(L("Clipboard history", "剪贴板历史"))
            } footer: {
                Text(L("Skip 4–8 digit numbers and short messages with a verification code. This can also skip years and order numbers. You can still paste normally.",
                       "跳过单独复制的 4–8 位数字和含验证码的短消息。年份、订单号也可能被跳过。仍可正常粘贴。"))
            }
            DiagnosticsView()
            Section {
                ForEach(IgnoredApps.identifiers(ignored), id: \.self) { id in
                    IgnoredAppRow(id: id) { ignored = IgnoredApps.removing(id, from: ignored) }
                }
                Button(L("Add app…", "添加应用…")) {
                    let panel = NSOpenPanel()
                    panel.directoryURL = URL(fileURLWithPath: "/Applications")
                    panel.allowedContentTypes = [.applicationBundle]
                    if panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier {
                        ignored = IgnoredApps.adding(id, to: ignored)
                    }
                }
                DisclosureGroup(L("Edit bundle identifiers", "编辑 App 标识符")) {
                    TextEditor(text: $ignored).font(Ink.codeFont).frame(minHeight: 105)
                        .accessibilityLabel(L("Ignored bundle identifiers, one per line", "忽略的 App 标识符，每行一个"))
                }
            } header: {
                Text(L("Ignored apps", "忽略的应用"))
            } footer: {
                Text(L("Not recorded, and selected text there isn’t read.", "这些应用的复制不记录，选中文字也不读取。"))
                    .font(Ink.detailFont).foregroundStyle(Ink.muted)
            }
        default: EmptyView()
        }
    }
}
