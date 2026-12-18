import AppKit
import AVFoundation
import ScreenCaptureKit

/// The only path that asks for device access starts at the user's Record/Select button.
/// Preflight and denial recovery must never bring up a prompt of their own.
struct CaptureAuthorization {
    let status: (CapturePermission) -> AVAuthorizationStatus
    let request: (AVMediaType) async -> Bool

    static let system = CaptureAuthorization(status: { permission in
        switch permission {
        case .screen: CGPreflightScreenCaptureAccess() ? .authorized : .denied
        case .accessibility: AXIsProcessTrusted() ? .authorized : .denied
        case .microphone: AVCaptureDevice.authorizationStatus(for: .audio)
        case .camera: AVCaptureDevice.authorizationStatus(for: .video)
        }
    }, request: { await AVCaptureDevice.requestAccess(for: $0) })

    @MainActor
    func authorize(_ options: RecordingOptions, allowRequests: Bool) async throws {
        var required: [CapturePermission] = [.screen]
        if options.shortcuts { required.append(.accessibility) }
        if options.microphone { required.append(.microphone) }
        if options.camera { required.append(.camera) }
        for permission in required {
            try Task.checkCancellation()
            switch status(permission) {
            case .authorized: continue
            case .notDetermined where allowRequests && (permission == .microphone || permission == .camera):
                let allowed = await request(permission == .microphone ? .audio : .video)
                try Task.checkCancellation()
                if !allowed { throw permission }
            default: throw permission
            }
        }
    }
}

/// AVCaptureSession.startRunning is synchronous; device setup must not block the menu bar.
private actor CameraFeed {
    private let session = AVCaptureSession()

    func start(_ encoder: MovieEncoder) throws {
        if !session.inputs.isEmpty {
            session.startRunning()
            return
        }
        guard let device = AVCaptureDevice.default(for: .video) else {
            throw CaptureFailure("No camera found.", "未找到摄像头。")
        }
        let input: AVCaptureDeviceInput
        do { input = try AVCaptureDeviceInput(device: device) }
        catch let error as AVError where error.code == .applicationIsNotAuthorizedToUseDevice {
            throw CapturePermission.camera
        }
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.setSampleBufferDelegate(encoder, queue: encoder.queue)
        guard session.canAddInput(input), session.canAddOutput(output) else {
            throw CaptureFailure("Cannot start the camera.", "无法启动摄像头。")
        }
        if session.canSetSessionPreset(.vga640x480) { session.sessionPreset = .vga640x480 }
        session.addInput(input)
        session.addOutput(output)
        session.startRunning()
    }

    func stop() {
        if session.isRunning { session.stopRunning() }
    }
}

@MainActor
final class LiveRecording {
    private let encoder: MovieEncoder
    private let stream: SCStream
    private var options: RecordingOptions
    private let configuration: SCStreamConfiguration
    var dimensions: CGSize { .init(width: configuration.width, height: configuration.height) }
    private let camera: CameraFeed?
    private var monitor: Any?
    private var started = false
    private var cancelled = false

    init(source: CaptureSource, content: SCShareableContent, options: RecordingOptions,
         failure: @escaping (Error) -> Void) async throws {
        self.options = options
        camera = options.camera ? CameraFeed() : nil
        let apps = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = source.filter(excluding: apps)
        let config = source.configuration(filter, cursor: options.cursor)
        guard config.width >= 32 && config.height >= 32 else {
            throw CaptureFailure("Select an area at least 32 × 32 pixels.", "请选择至少 32 × 32 像素的区域。")
        }
        // Keep the frame inside H.264's 4K envelope and align both dimensions for chroma subsampling.
        let ratio = min(1.0, 4096.0 / Double(max(config.width, config.height)), 2304.0 / Double(min(config.width, config.height)))
        config.width = max(2, Int(Double(config.width) * ratio) / 2 * 2)
        config.height = max(2, Int(Double(config.height) * ratio) / 2 * 2)
        config.minimumFrameInterval = CMTime(value: 1, timescale: Int32(options.fps))
        config.queueDepth = 5
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showMouseClicks = options.clicks
        config.capturesAudio = options.systemAudio
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 2
        config.captureMicrophone = options.microphone
        configuration = config
        encoder = try await MovieEncoder.prepare(size: .init(width: config.width, height: config.height),
                                                 options: options, failure: failure)
        stream = SCStream(filter: filter, configuration: config, delegate: encoder)
        do {
            try Task.checkCancellation()
            try stream.addStreamOutput(encoder, type: .screen, sampleHandlerQueue: encoder.queue)
            if options.systemAudio { try stream.addStreamOutput(encoder, type: .audio, sampleHandlerQueue: encoder.queue) }
            if options.microphone { try stream.addStreamOutput(encoder, type: .microphone, sampleHandlerQueue: encoder.queue) }
        } catch {
            encoder.cancel()
            throw error
        }
    }

    func start() async throws {
        // A permission may have changed during selection or countdown.
        try await CaptureAuthorization.system.authorize(options, allowRequests: false)
        try await camera?.start(encoder)
        try Task.checkCancellation()
        encoder.willStartStream()
        try await stream.startCapture()
        started = true
        if cancelled || Task.isCancelled {
            try? await stream.stopCapture()
            started = false
            throw CancellationError()
        }
        if options.shortcuts { beginShortcutMonitor() }
    }

    private func beginShortcutMonitor() {
        monitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak encoder] event in
            guard !event.isARepeat, !event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
                  let key = event.charactersIgnoringModifiers,
                  let label = VideoOverlays.shortcutLabel(key, modifiers: event.modifierFlags) else { return }
            encoder?.showShortcut(label)
        }
    }

    private func endShortcutMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// The bar can mute or resume only the sources included at setup. It never
    /// requests a device, adds a track, or prompts for new permissions mid-take.
    func change(_ control: RecordingControl, enabled: Bool) async throws {
        guard started, !cancelled else { throw CancellationError() }
        if enabled {
            var check = RecordingOptions()
            check[keyPath: control.option] = true
            try await CaptureAuthorization.system.authorize(check, allowRequests: false)
        }
        switch control {
        case .camera:
            if enabled { try await camera?.start(encoder) }
            else {
                await camera?.stop()
                encoder.clearOverlay(camera: true)
            }
        case .shortcuts:
            if enabled { beginShortcutMonitor() }
            else {
                endShortcutMonitor()
                encoder.clearOverlay(camera: false)
            }
        case .microphone, .sound, .clicks:
            let key: ReferenceWritableKeyPath<SCStreamConfiguration, Bool>
            switch control {
            case .microphone: key = \.captureMicrophone
            case .sound: key = \.capturesAudio
            default: key = \.showMouseClicks
            }
            let previous = configuration[keyPath: key]
            configuration[keyPath: key] = enabled
            do { try await stream.updateConfiguration(configuration) }
            catch {
                configuration[keyPath: key] = previous
                throw error
            }
        }
        options[keyPath: control.option] = enabled
    }

    func pause(_ paused: Bool) {
        encoder.setPaused(paused)
        if paused { endShortcutMonitor() } else if options.shortcuts { beginShortcutMonitor() }
    }

    func finish() async throws -> RecordedMovie {
        endShortcutMonitor()
        let end = CMClockGetTime(CMClockGetHostTimeClock())
        await camera?.stop()
        do { try await stream.stopCapture() }
        catch {
            // The user can stop capture in macOS, or the selected window can
            // disappear. Stop accepting input, then finalize the frames we own.
            encoder.interrupt(error, at: end)
        }
        started = false
        return try await encoder.finish(at: end)
    }

    func cancel() {
        cancelled = true
        endShortcutMonitor()
        encoder.cancel()
        let shouldStop = started
        started = false
        Task { [camera, stream] in
            if shouldStop { try? await stream.stopCapture() }
            await camera?.stop()
        }
    }
}
