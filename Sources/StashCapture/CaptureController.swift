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

    var symbol: String {
        switch self {
        case .region: "viewfinder"
        case .window: "macwindow"
        case .display: "display"
        case .text: "textformat"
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

@MainActor
public final class CaptureController {
    public var onImage: (CGImage) -> Void = { _ in }
    public var onVideo: (URL) -> Void = { _ in }
    public var onText: (String) -> Void = { _ in }
    public var onTranslation: (String) -> Void = { _ in }
    public var onError: (String) -> Void = { _ in }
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
    private var recognitionFeedback: Task<Void, Error>?

    public init() {}

    public func cancel() {
        job?.cancel()
        job = nil
        picker?.dismiss()
        picker = nil
        countdown?.orderOut(nil)
        countdown = nil
        recognitionFeedback?.cancel()
        recognitionFeedback = nil
        scrolling?.cancel()
        scrolling = nil
        recording?.close()
        recording = nil
    }

    public func start(_ mode: CaptureMode) {
        // An accidental capture hotkey must never discard an active recording or unexported movie.
        if let recording {
            recording.bringForward()
            return
        }
        cancel()
        guard CGPreflightScreenCaptureAccess() else {
            onError(local("Allow screen recording for Stash in System Settings → Privacy & Security, then reopen Stash.",
                          "请在系统设置 → 隐私与安全性中允许 Stash 录制屏幕，然后重新打开 Stash。"))
            return
        }
        if mode == .record {
            let session = RecordingSession()
            recording = session
            session.error = { [weak self] issue in self?.onError(issue) }
            session.completion = { [weak self] file in
                guard let self else { return }
                self.cancel()
                if let file { self.onVideo(file) }
            }
            session.configure()
            return
        }
        run {
            try await self.wait(seconds: self.delay)
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            try Task.checkCancellation()
            if mode == .display {
                guard let display = content.displays.first(where: { $0.displayID == NSScreen.atMouse?.displayID }) else {
                    throw CaptureSource.missingScreen
                }
                let image = try await CaptureSource(display: display).snapshot(cursor: self.includesCursor)
                try Task.checkCancellation()
                self.deliver(image)
            } else {
                try await self.select(mode, content: content)
            }
        }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        job = Task {
            do {
                try await action()
            } catch {
                guard !Task.isCancelled else { return }
                cancel()
                onError(error.localizedDescription)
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

    private func select(_ mode: CaptureMode, content: SCShareableContent) async throws {
        let picker = CapturePicker(mode: mode, cursor: includesCursor, shadow: includesShadow)
        picker.shortcutLabel = shortcutLabel
        self.picker = picker
        picker.cancel = { [weak self] in self?.cancel() }
        picker.record = { [weak self] in self?.start(.record) }
        picker.confirm = { [weak self] choice in
            guard let self else { return }
            self.picker?.dismiss()
            self.picker = nil
            self.run { try await self.capture(choice, content: content) }
        }
        try await picker.present(content: content)
    }

    private func capture(_ choice: CaptureChoice, content: SCShareableContent) async throws {
        try await wait(seconds: choice.delay)
        if choice.mode == .scroll {
            let session = ScrollCapture()
            scrolling = session
            session.completion = { [weak self] image in
                self?.cancel()
                if let image { self?.deliver(image) }
            }
            session.error = { [weak self] message in self?.onError(message) }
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
