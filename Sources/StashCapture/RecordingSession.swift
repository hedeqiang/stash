import AVKit
import ScreenCaptureKit
import SwiftUI

enum RecordingControl: CaseIterable {
    case microphone, sound, camera, shortcuts, clicks

    var option: WritableKeyPath<RecordingOptions, Bool> {
        switch self {
        case .microphone: \.microphone
        case .sound: \.systemAudio
        case .camera: \.camera
        case .shortcuts: \.shortcuts
        case .clicks: \.clicks
        }
    }
}

@MainActor
final class RecordingSession: ObservableObject {
    /// A source chosen in the capture overlay, recorded without selecting it again.
    struct Preselection {
        let source: CaptureSource
        let content: SCShareableContent
        var delay = 0
    }

    var completion: (URL?) -> Void = { _ in }
    var saveVideo: (@MainActor (URL) async throws -> Void)?
    var error: (String) -> Void = { _ in }
    var permissionDenied: (CapturePermission) -> Void = { _ in }
    var onPrivacySettings: ((Bool) -> Void)?
    /// The global Record shortcut, which also stops a live take.
    var stopShortcut: String?
    private let defaults: UserDefaults?
    @Published private(set) var preselected: Preselection?
    private var lastSource: Preselection?
    /// A file export succeeded, so closing the preview loses nothing.
    @Published private(set) var exported = false
    @Published var options = RecordingOptions() {
        didSet {
            if let defaults { options.save(to: defaults) }
            // The Accessibility note appears only with Show shortcuts on, so fit the setup panel again.
            if options.shortcuts != oldValue.shortcuts, stage == .setup {
                Task { @MainActor [weak self] in self?.panel.refit() }
            }
            guard let permission else { return }
            switch permission {
            case .microphone where !options.microphone, .camera where !options.camera,
                 .accessibility where !options.shortcuts:
                self.permission = nil
                warning = nil
            default: break
            }
        }
    }
    @Published var paused = false
    @Published var busy = false
    @Published var warning: String?
    @Published private(set) var permission: CapturePermission? {
        didSet { permissionCheck?.cancel(); permissionCheck = nil }
    }
    private var permissionCheck: Task<Void, Never>?
    @Published private(set) var changing: RecordingControl?
    private var initialOptions: RecordingOptions?
    private var indicator: RecordingIndicator?
    private var session: LiveRecording?
    private var interrupted = false
    private var picker: CapturePicker?
    private var panel = CapturePanel()
    /// Only the live control bar and countdown cover every app. Setup floats; the preview is a normal window.
    private enum Stage { case setup, live, preview }
    private var stage = Stage.setup
    /// The last file written by Save as…, revealed only on request.
    @Published private(set) var savedFile: URL?
    /// The running export's completed fraction, or nil when no export is running.
    @Published private(set) var progress: Double?
    private var job: Task<Void, Never>?
    private var began = 0.0
    private var accrued = 0.0
    private var original: URL?
    private(set) var player: AVPlayer?
    var hasUnsavedMovie: Bool { session != nil || (original != nil && !exported) }
    /// Capturing right now, or paused mid-take, rather than in setup, countdown or preview.
    var isLive: Bool { session != nil && !busy && initialOptions != nil }

    /// Pass `defaults` to remember the recording options between sessions.
    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        if let defaults { options = RecordingOptions(defaults: defaults) }
    }

    var elapsed: String {
        let seconds = Int(accrued + (paused || began == 0 ? 0 : ProcessInfo.processInfo.systemUptime - began))
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    func configure(preselected: Preselection? = nil) {
        if let preselected { self.preselected = preselected }
        arrange(.setup)
        panel.isMovableByWindowBackground = true
        panel.escape = { [weak self] in self?.completion(nil) }
        panel.show(at: center, screen: self.preselected?.source.screen ?? NSScreen.atMouse, key: true) {
            RecordingSetup(session: self)
        }
    }

    private func arrange(_ next: Stage) {
        stage = next
        // Swap to a panel of the right kind. AppKit does not reliably apply a changed nonactivating style.
        let document = next == .preview
        if panel.styleMask.contains(.nonactivatingPanel) == document {
            panel.orderOut(nil)
            panel.contentView = nil
            panel = CapturePanel(document: document)
        }
        switch next {
        case .setup:
            panel.level = .floating
            panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        case .live:
            panel.level = .screenSaver
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        case .preview:
            panel.level = .normal
        }
    }

    /// Esc in the source picker returns to setup with the same choices.
    private func returnToSetup() {
        picker?.dismiss()
        picker = nil
        busy = false
        configure()
    }

    /// Return to choosing a source in the picker.
    func clearPreselection() {
        guard !busy, preselected != nil else { return }
        preselected = nil
        configure()
    }

    var preselectionLabel: String? {
        guard let source = preselected?.source else { return nil }
        if let window = source.window {
            let name = CaptureOverlay.name(title: window.title, app: window.owningApplication?.applicationName)
            return local("Window", "窗口") + (name.isEmpty ? "" : " · " + name)
        }
        guard let area = source.selection else { return local("Screen", "全屏") }
        return local("Area", "区域") + " · \(Int(area.width.rounded())) × \(Int(area.height.rounded())) pt"
    }

    private var center: NSPoint {
        let frame = NSScreen.atMouse?.visibleFrame ?? .zero
        return .init(x: frame.midX, y: frame.midY + 150)
    }

    func bringForward() {
        if panel.isVisible {
            recheckPermission()
            arrange(stage)
            if stage == .preview { NSApp.activate(ignoringOtherApps: true) }
            panel.makeKeyAndOrderFront(nil)
        }
    }

    // Read only the reason for the visible warning. A grant never starts
    // recording, changes the selected devices or prompts for another one.
    func recheckPermission(using access: CaptureAuthorization = .system) {
        guard let permission, access.status(permission) == .authorized else { return }
        self.permission = nil
        if warning == permission.localizedDescription { warning = nil }
    }

    func openPermissionSettings() {
        guard let permission else { return }
        // Keep the user's recording choices without covering the System Settings window.
        panel.level = .normal
        panel.orderBack(nil)
        guard permission.showGuide(onPrivacySettings) || permission.openSettings() else {
            bringForward()
            error(permission.localizedDescription)
            return
        }
        // The nonactivating panel may never receive a foreground notification.
        permissionCheck?.cancel()
        permissionCheck = Task { [weak self] in
            for _ in 0..<180 {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard !Task.isCancelled, let self, self.permission == permission else { return }
                self.recheckPermission()
            }
        }
    }

    func selectSource() {
        guard !busy else { return }
        busy = true
        warning = nil
        permission = nil
        panel.orderOut(nil)
        job = Task { [self] in
            do {
                try await CaptureAuthorization.system.authorize(options, allowRequests: true)
                try Task.checkCancellation()
                panel.contentView = nil
                if let preselected {
                    begin(preselected.source, content: preselected.content, delay: preselected.delay)
                } else if options.mode == .display {
                    let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                    try Task.checkCancellation()
                    guard let display = content.displays.first(where: { $0.displayID == NSScreen.atMouse?.displayID }) else {
                        throw CaptureSource.missingScreen
                    }
                    begin(CaptureSource(display: display), content: content)
                } else {
                    let picker = CapturePicker(mode: options.mode, cursor: options.cursor, shadow: false,
                                               freezeCursor: false)
                    picker.modes = [.region, .window, .display]
                    picker.forRecording = true
                    picker.cancel = { [weak self] in self?.returnToSetup() }
                    self.picker = picker
                    try await picker.present { [weak self, weak picker] choice, content in
                        guard let self, let picker, self.picker === picker else { return }
                        self.picker?.dismiss()
                        self.picker = nil
                        self.options.cursor = choice.cursor
                        self.begin(choice.source, content: content, delay: choice.delay)
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                picker?.dismiss()
                picker = nil
                setupFailed(error)
                configure()
            }
        }
    }

    func setupFailed(_ issue: Error) {
        busy = false
        permission = CapturePermission.denied(by: issue)
        warning = permission?.localizedDescription ?? issue.localizedDescription
    }

    private func begin(_ source: CaptureSource, content: SCShareableContent, delay: Int = 0) {
        lastSource = Preselection(source: source, content: content)
        job = Task { [self] in
            do {
                arrange(.live)
                if delay > 0 {
                    for remaining in (1...delay).reversed() {
                        panel.showCountdown(remaining) { [weak self] in self?.completion(nil) }
                        try await Task.sleep(for: .seconds(1))
                    }
                    panel.orderOut(nil)
                }
                let live = try await LiveRecording(source: source, content: content, options: options) { [weak self] _ in
                    Task { @MainActor in self?.captureInterrupted() }
                }
                if Task.isCancelled { live.cancel(); return }
                session = live
                try await live.start()
                try Task.checkCancellation()
                began = ProcessInfo.processInfo.systemUptime
                busy = false
                initialOptions = options
                panel.escape = nil
                if interrupted { stop(); return }
                indicator = RecordingIndicator(source: source, pixels: live.dimensions, fps: options.fps)
                let anchor = source.controlPosition
                panel.show(at: .init(x: anchor.x, y: anchor.y - 30), screen: source.screen, bar: true,
                           around: source.screenArea) {
                    RecordingControls(session: self)
                }
            } catch {
                if !Task.isCancelled { failed(error) }
            }
        }
    }

    func togglePause() {
        guard !busy, changing == nil, let session else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if paused { began = now } else { accrued += now - began }
        paused.toggle()
        session.pause(paused)
        indicator?.paused = paused
    }

    func supports(_ control: RecordingControl) -> Bool {
        control == .clicks || (initialOptions ?? options)[keyPath: control.option]
    }

    func toggle(_ control: RecordingControl) {
        guard !busy, !paused, changing == nil, supports(control), let session else { return }
        let enabled = !options[keyPath: control.option]
        changing = control
        Task {
            defer { changing = nil }
            do {
                try await session.change(control, enabled: enabled)
                if self.session === session { options[keyPath: control.option] = enabled }
            } catch {
                if self.session === session, !busy { self.error(error.localizedDescription) }
            }
        }
    }

    private func captureInterrupted() {
        guard session != nil else { return }
        // The delegate can fire while startCapture is returning, or when a
        // manual stop is already finalizing the same writer.
        interrupted = true
        if !busy { stop() }
    }

    func stop() {
        guard !busy, let session else { return }
        if !paused {
            session.pause(true)
            accrued += ProcessInfo.processInfo.systemUptime - began
            paused = true
        }
        indicator?.dismiss()
        indicator = nil
        busy = true
        job = Task { [self] in
            do {
                let recording = try await session.finish()
                self.session = nil
                if Task.isCancelled {
                    try? FileManager.default.removeItem(at: recording.file)
                    return
                }
                let movie = try await preparePreview(recording)
                try Task.checkCancellation()
                busy = false
                player = AVPlayer(url: recording.file)
                // An ordinary window: other apps can cover it, and it takes keys once clicked.
                arrange(.preview)
                NSApp.activate(ignoringOtherApps: true)
                // Trim handles are dragged, so only the header moves the window.
                panel.isMovableByWindowBackground = false
                panel.escape = nil
                let screen = NSScreen.atMouse
                let visible = screen?.visibleFrame ?? .zero
                let size = RecordingPreview.size(in: visible)
                // The anchor is the top center of the panel.
                panel.show(at: .init(x: visible.midX, y: visible.midY + size.height / 2 + 10), screen: screen,
                           key: true, bar: true) {
                    RecordingPreview(session: self, movie: movie, quality: recording.quality, size: size)
                }
            } catch {
                guard !Task.isCancelled else { return }
                guard original != nil else { failed(error); return }
                // The writer finalized the file, but AVAsset could not inspect
                // it. Let the user save the original instead of deleting it.
                busy = false
                warning = error.localizedDescription
                arrange(.preview)
                NSApp.activate(ignoringOtherApps: true)
                panel.show(at: center, screen: NSScreen.atMouse, key: true) {
                    RecordingRecovery(session: self)
                }
            }
        }
    }

    func preparePreview(_ recording: RecordedMovie) async throws -> MovieExporter {
        original = recording.file
        if let issue = recording.warning {
            warning = local("Recording stopped early. Save the captured part.", "录制提前中断，可保存已录制的部分。") + " " + issue
        }
        return try await MovieExporter(file: recording.file)
    }

    private func chooseDestination(_ format: MovieExporter.Format) -> URL? {
        let save = NSSavePanel()
        save.allowedContentTypes = [format == .gif ? .gif : .mpeg4Movie]
        save.nameFieldStringValue = "Stash \(Int(Date().timeIntervalSince1970)).\(format.rawValue.lowercased())"
        // The preview is a normal window, so the modal save panel appears above it.
        NSApp.activate(ignoringOtherApps: true)
        let response = save.runModal()
        panel.makeKeyAndOrderFront(nil)
        return response == .OK ? save.url : nil
    }

    func saveOriginal() {
        guard !busy, let original, let destination = chooseDestination(.mp4) else { return }
        busy = true
        job = Task {
            do {
                try await MovieExporter.install(original, at: destination, keepSource: true)
                completion(nil)
                NSWorkspace.shared.activateFileViewerSelecting([destination])
            } catch {
                busy = false
                if !Task.isCancelled { warning = error.localizedDescription }
            }
        }
    }

    /// The Shelf only stores MP4 movies, so `format` applies to file exports.
    @discardableResult
    func export(movie: MovieExporter, range: ClosedRange<Double>, format: MovieExporter.Format,
                options: ExportOptions = .init(), toShelf: Bool) -> Task<Void, Never>? {
        guard !busy else { return nil }
        player?.pause()
        let format = toShelf ? .mp4 : format
        let destination = toShelf ? nil : chooseDestination(format)
        guard toShelf || destination != nil else { return nil }
        busy = true
        warning = nil
        progress = 0
        job = Task { [self] in
            defer { progress = nil }
            do {
                let url = try await movie.export(format, start: range.lowerBound, end: range.upperBound,
                                                 options: options, directory: destination?.deletingLastPathComponent()) {
                    [weak self] value in
                    Task { @MainActor in
                        guard let self, let current = self.progress else { return }
                        self.progress = max(current, min(1, value))
                    }
                }
                if let destination {
                    defer { try? FileManager.default.removeItem(at: url) }
                    try await MovieExporter.install(url, at: destination, keepSource: false)
                    busy = false
                    exported = true
                    // Finder would open behind the preview, so the saved note offers Show in Finder instead.
                    savedFile = destination
                } else if let saveVideo {
                    defer { try? FileManager.default.removeItem(at: url) }
                    try Task.checkCancellation()
                    try await saveVideo(url)
                    completion(nil)
                } else {
                    completion(url)
                }
            } catch {
                busy = false
                if !Task.isCancelled {
                    warning = local("Couldn’t save. Retry or export to another location.",
                                    "保存失败，请重试或导出到其他位置。") + " " + error.localizedDescription
                }
            }
        }
        return job
    }

    func cancelExport() { job?.cancel() }

    func showSavedFile() {
        guard let savedFile else { return }
        NSWorkspace.shared.activateFileViewerSelecting([savedFile])
    }

    /// Close the preview. Without a saved copy this discards the movie, so the view confirms first.
    func finishPreview() {
        guard !busy else { return }
        completion(nil)
    }

    /// Discard this take and return to setup with the same source selected.
    func recordAgain() {
        guard !busy, session == nil else { return }
        job?.cancel()
        job = nil
        player?.pause()
        player = nil
        if let original { try? FileManager.default.removeItem(at: original) }
        original = nil
        exported = false
        savedFile = nil
        paused = false
        accrued = 0
        began = 0
        interrupted = false
        initialOptions = nil
        warning = nil
        permission = nil
        panel.orderOut(nil)
        panel.contentView = nil
        configure(preselected: lastSource)
    }

    private func failed(_ issue: Error) {
        completion(nil)
        if let permission = CapturePermission.denied(by: issue) { permissionDenied(permission) }
        else { error(issue.localizedDescription) }
    }

    func close() {
        permissionCheck?.cancel()
        job?.cancel()
        job = nil
        picker?.dismiss()
        picker = nil
        indicator?.dismiss()
        indicator = nil
        panel.orderOut(nil)
        panel.contentView = nil
        session?.cancel()
        session = nil
        player?.pause()
        player = nil
        if let original { try? FileManager.default.removeItem(at: original) }
        original = nil
    }
}
