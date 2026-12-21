import SwiftUI
import ScreenCaptureKit
import Vision

public enum CaptureMode: String, CaseIterable {
    case region, window, display, text, translate, scroll, record

    var label: String {
        switch self {
        case .region: local("Area", "区域")
        case .window: local("Window", "窗口")
        case .display: local("Screen", "全屏")
        case .text: local("Grab text", "屏幕取字")
        case .translate: local("Translate", "截图翻译")
        case .scroll: local("Scrolling capture", "滚动截图")
        case .record: local("Record", "录屏")
        }
    }

    /// The toolbar caption, short enough that the bar keeps one width for every mode.
    var shortLabel: String {
        switch self {
        case .scroll: local("Scrolling", "滚动截图")
        case .text: local("Grab text", "取字")
        case .translate: local("Translate", "翻译")
        default: label
        }
    }

    var symbol: String {
        switch self {
        case .region: "viewfinder"
        case .window: "macwindow"
        case .display: "display"
        case .text: "text.viewfinder"
        case .translate: "character.bubble"
        case .scroll: "arrow.up.and.down.square"
        case .record: "record.circle"
        }
    }
}

func local(_ english: String, _ chinese: String) -> String {
    Locale.preferredLanguages.first?.hasPrefix("zh") == true ? chinese : english
}

struct CaptureFailure: LocalizedError {
    var errorDescription: String?

    init(_ english: String, _ chinese: String) {
        errorDescription = local(english, chinese)
    }
}

enum CapturePermission: String, LocalizedError, CaseIterable {
    case screen = "ScreenCapture"
    case accessibility = "Accessibility"
    case microphone = "Microphone"
    case camera = "Camera"

    var title: String {
        switch self {
        case .screen: local("Screen Recording", "屏幕录制")
        case .accessibility: local("Accessibility", "辅助功能")
        case .microphone: local("Microphone", "麦克风")
        case .camera: local("Camera", "摄像头")
        }
    }

    var errorDescription: String? {
        switch self {
        case .screen:
            local("Allow Stash to capture your screen in System Settings → Privacy & Security → Screen & System Audio Recording. Quit and reopen Stash after granting access.",
                  "请在「系统设置 → 隐私与安全性 → 屏幕与系统录音」中允许 Stash 录制屏幕。授权后请退出并重新打开 Stash。")
        case .accessibility:
            local("Allow Stash in Accessibility or turn off Show shortcuts to record without shortcut badges.",
                  "请在「辅助功能」中允许 Stash，或关闭「显示快捷键」后继续录制。")
        case .microphone:
            local("Allow Stash to use the microphone or turn off Microphone to record without it.",
                  "请允许 Stash 使用麦克风，或关闭「麦克风」后继续录制。")
        case .camera:
            local("Allow Stash to use the camera or turn off Camera overlay to record without it.",
                  "请允许 Stash 使用摄像头，或关闭「摄像头画中画」后继续录制。")
        }
    }

    var settingsLabel: String { local("Open \(title) Settings…", "打开「\(title)」设置…") }

    @MainActor
    func showGuide(_ handler: ((Bool) -> Void)?) -> Bool {
        guard let handler, self == .screen || self == .accessibility else { return false }
        handler(self == .screen)
        return true
    }

    @MainActor
    func openSettings(using open: (URL) -> Bool = { NSWorkspace.shared.open($0) }) -> Bool {
        let root = "x-apple.systempreferences:com.apple.preference.security"
        for path in [root + "?Privacy_" + rawValue, root] {
            if let url = URL(string: path), open(url) { return true }
        }
        return false
    }

    static func denied(by error: Error) -> Self? {
        if let permission = error as? Self { return permission }
        let issue = error as NSError
        if issue.domain == SCStreamError.errorDomain && issue.code == SCStreamError.Code.userDeclined.rawValue {
            return .screen
        }
        return nil
    }
}

@MainActor
public final class CaptureController {
    public var onImage: (CGImage) -> Void = { _ in }
    public var onVideo: (URL) -> Void = { _ in }
    /// When set, this replaces onVideo. Import the borrowed file before returning.
    /// Its lifetime ends when this call returns or throws. A throw keeps the preview open.
    public var saveVideo: (@MainActor (URL) async throws -> Void)?
    public var onText: (String) -> Void = { _ in }
    public var onTranslation: (String) -> Void = { _ in }
    public var onError: (String) -> Void = { _ in }
    /// Show the host's permission guide. True means screen recording, false means accessibility.
    public var onPrivacySettings: ((Bool) -> Void)?
    public var shortcutLabel: (CaptureMode) -> String? = { _ in nil }

    public var delay = 0
    public var includesCursor = false
    public var includesShadow = true
    public var playsSound = true

    private var job: Task<Void, Never>?
    private var picker: CapturePicker?
    private var scrolling: ScrollCapture?
    private var recording: RecordingSession?
    private var countdown: CapturePanel?
    private var permissionPanel: CapturePanel?
    private var recognitionFeedback: Task<Void, Error>?
    private let authorization: CaptureAuthorization

    public init() { authorization = .system }
    init(authorization: CaptureAuthorization) { self.authorization = authorization }

    /// True while any capture interface is on screen: picker, countdown, permission prompt,
    /// scrolling capture or recording. Hosts use this to defer unrelated windows.
    public var isBusy: Bool {
        picker != nil || countdown != nil || permissionPanel != nil || scrolling != nil || recording != nil
    }

    /// Setup and countdown can be cancelled safely. Captured frames need a decision.
    public func revealUnsavedCapture() -> Bool {
        if let recording, recording.hasUnsavedMovie {
            recording.bringForward()
            return true
        }
        if let scrolling, scrolling.height > 0 {
            scrolling.bringForward()
            return true
        }
        return false
    }

    public func cancel() {
        job?.cancel()
        job = nil
        picker?.dismiss()
        picker = nil
        countdown?.orderOut(nil)
        countdown = nil
        permissionPanel?.orderOut(nil)
        permissionPanel?.contentView = nil
        permissionPanel = nil
        recognitionFeedback?.cancel()
        recognitionFeedback = nil
        scrolling?.cancel()
        scrolling = nil
        recording?.close()
        recording = nil
    }

    public func start(_ mode: CaptureMode) {
        // An accidental capture hotkey must never discard an active recording or unexported movie.
        // The Record shortcut itself stops a live take, like the Stop button.
        if let recording {
            if mode == .record && recording.isLive { recording.stop(); return }
            if recording.isLive || recording.busy || recording.hasUnsavedMovie {
                recording.bringForward()
                return
            }
            // Setup, or a preview already saved, loses nothing: the Record shortcut closes it
            // and any other capture shortcut closes it and goes ahead.
            cancel()
            if mode == .record { return }
        }
        if let scrolling, scrolling.height > 0 {
            // The Scrolling capture shortcut again means Done.
            if mode == .scroll { scrolling.finish() } else { scrolling.bringForward() }
            return
        }
        cancel()
        guard authorization.status(.screen) == .authorized else {
            showPermission(.screen)
            return
        }
        if mode == .record {
            startRecording(preselected: nil)
            return
        }
        run {
            if mode == .display {
                // Full screen skips the overlay, so only this mode waits before it starts.
                // Every other mode shows the delay in the toolbar and waits after selection.
                try await self.wait(seconds: self.delay)
                let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                try Task.checkCancellation()
                guard let display = content.displays.first(where: { $0.displayID == NSScreen.atMouse?.displayID }) else {
                    throw CaptureSource.missingScreen
                }
                let image = try await CaptureSource(display: display).snapshot(cursor: self.includesCursor)
                try Task.checkCancellation()
                self.deliver(image)
            } else {
                try await self.select(mode)
            }
        }
    }

    private func startRecording(preselected: RecordingSession.Preselection?) {
        let session = RecordingSession(defaults: .standard)
        recording = session
        session.saveVideo = saveVideo
        session.onPrivacySettings = onPrivacySettings
        session.stopShortcut = shortcutLabel(.record)
        session.error = { [weak self] issue in self?.onError(issue) }
        session.permissionDenied = { [weak self] in self?.showPermission($0, canRequest: false) }
        session.completion = { [weak self, weak session] file in
            guard let self, let session, self.recording === session else { return }
            self.cancel()
            if let file { self.onVideo(file) }
        }
        session.configure(preselected: preselected)
    }

    private func showPermission(_ permission: CapturePermission, canRequest: Bool = true) {
        if permission == .screen, permission.showGuide(onPrivacySettings) { return }
        let panel = CapturePanel()
        permissionPanel = panel
        panel.escape = { [weak self] in self?.cancel() }
        let screen = NSScreen.atMouse
        let bounds = screen?.visibleFrame ?? .zero
        panel.show(at: .init(x: bounds.midX, y: bounds.midY + 95), screen: screen, key: true) {
            VStack(alignment: .leading, spacing: 14) {
                Label(permission.title, systemImage: "lock.shield").font(.headline)
                Text(permission.localizedDescription).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button(local("Cancel", "取消")) { [weak self] in self?.cancel() }
                        .buttonStyle(CaptureActionButton()).keyboardShortcut(.cancelAction)
                    Spacer()
                    if permission == .screen && canRequest {
                        Button(local("Request Access…", "请求授权…")) { [weak self] in
                            self?.cancel()
                            if !CGRequestScreenCaptureAccess() { self?.showPermission(.screen, canRequest: false) }
                        }.buttonStyle(CaptureActionButton())
                    }
                    Button(local("System Settings…", "系统设置…")) { [weak self] in
                        self?.cancel()
                        if permission.showGuide(self?.onPrivacySettings) { return }
                        if !permission.openSettings() { self?.onError(permission.localizedDescription) }
                    }.buttonStyle(CaptureActionButton(primary: true)).accessibilityLabel(permission.settingsLabel)
                }
            }.padding(14).frame(width: 452)
        }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        job = Task {
            do {
                try Task.checkCancellation()
                try await action()
            } catch {
                guard !Task.isCancelled else { return }
                cancel()
                if let permission = CapturePermission.denied(by: error) { showPermission(permission, canRequest: false) }
                else { onError(error.localizedDescription) }
            }
        }
    }

    private func wait(seconds: Int) async throws {
        guard seconds > 0 else { return }
        let panel = CapturePanel()
        countdown = panel
        for remaining in (1...min(seconds, 10)).reversed() {
            panel.showCountdown(remaining) { [weak self] in self?.cancel() }
            try await Task.sleep(for: .seconds(1))
        }
        panel.orderOut(nil)
        countdown = nil
        try await Task.sleep(for: .milliseconds(60))
    }

    private func select(_ mode: CaptureMode) async throws {
        let picker = CapturePicker(mode: mode, cursor: includesCursor, shadow: includesShadow)
        picker.shortcutLabel = shortcutLabel
        picker.delay = CapturePicker.delays.contains(delay) ? delay : 0
        self.picker = picker
        picker.cancel = { [weak self] in self?.cancel() }
        picker.record = { [weak self, weak picker] in
            // Keep the area, window or display chosen so far instead of asking again.
            let chosen = picker.flatMap { picker in
                picker.currentSource().flatMap { source in
                    picker.content.map { RecordingSession.Preselection(source: source, content: $0, delay: picker.delay) }
                }
            }
            guard let self else { return }
            self.cancel()
            guard self.authorization.status(.screen) == .authorized else {
                self.showPermission(.screen)
                return
            }
            self.startRecording(preselected: chosen)
        }
        try await picker.present { [weak self, weak picker] choice, content in
            guard let self, let picker, self.picker === picker else { return }
            self.picker?.dismiss()
            self.picker = nil
            self.run { try await self.capture(choice, content: content) }
        }
    }

    private func capture(_ choice: CaptureChoice, content: SCShareableContent) async throws {
        try await wait(seconds: choice.delay)
        if choice.mode == .scroll {
            let session = ScrollCapture()
            scrolling = session
            session.doneShortcut = shortcutLabel(.scroll)
            session.completion = { [weak self] image in
                self?.cancel()
                if let image { self?.deliver(image) }
            }
            try await session.start(choice.source, content: content)
            return
        }
        let image: CGImage
        if let frozen = choice.frozen {
            image = frozen
        } else {
            image = try await choice.source.snapshot(cursor: choice.cursor, shadow: choice.shadow)
        }
        try Task.checkCancellation()
        if choice.mode == .text || choice.mode == .translate {
            recognitionFeedback = Task { [self] in
                try await Task.sleep(for: .milliseconds(600))
                let panel = CapturePanel()
                countdown = panel
                let screen = NSScreen.atMouse
                let frame = screen?.visibleFrame ?? .zero
                panel.escape = { [weak self] in self?.cancel() }
                panel.show(at: .init(x: frame.midX, y: frame.maxY - 24), screen: screen, key: true) {
                    HStack(spacing: 12) {
                        ProgressView().controlSize(.small)
                        Text(local("Reading text on device. First use may take a few minutes.",
                                   "正在本机识别文字，首次启动可能需要几分钟。"))
                        Button(local("Cancel", "取消")) { [weak self] in self?.cancel() }
                            .keyboardShortcut(.cancelAction)
                    }
                }
            }
            defer {
                if !Task.isCancelled {
                    recognitionFeedback?.cancel()
                    recognitionFeedback = nil
                    countdown?.orderOut(nil)
                    countdown = nil
                }
            }
            let text = try await Self.recognize(image)
            try Task.checkCancellation()
            guard !text.isEmpty else {
                throw CaptureFailure("No text found. Try a larger area.", "没有识别出文字，请扩大选区后重试。")
            }
            if choice.mode == .translate { onTranslation(text) } else { onText(text) }
        } else {
            deliver(image)
        }
    }

    private func deliver(_ image: CGImage) {
        if playsSound { NSSound(named: "Tink")?.play() }
        onImage(image)
    }

    public nonisolated static func recognize(_ image: CGImage) async throws -> String {
        try await recognizer.read(image)
    }

    private nonisolated static let recognizer = TextRecognition()
}

/// Serialize model initialization and inference. Launching many Vision requests during the
/// system's first on-device model compilation otherwise ties up the cooperative thread pool.
private actor TextRecognition {
    func read(_ image: CGImage) throws -> String {
        try Task.checkCancellation()
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        request.automaticallyDetectsLanguage = true
        request.usesLanguageCorrection = true
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        try Task.checkCancellation()
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
