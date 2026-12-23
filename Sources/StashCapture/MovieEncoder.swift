import AVFoundation
import CoreImage
import QuartzCore
import ScreenCaptureKit

struct RecordingOptions: Equatable {
    var mode: CaptureMode = .region
    var fps = 30
    var cursor = true
    var clicks = true
    var shortcuts = false
    var microphone = false
    var systemAudio = false
    var camera = false
}

extension RecordingOptions {
    static let defaultsKey = "recordingOptions"
    private static let switches: [(String, WritableKeyPath<RecordingOptions, Bool>)] = [
        ("cursor", \.cursor), ("clicks", \.clicks), ("shortcuts", \.shortcuts),
        ("microphone", \.microphone), ("systemAudio", \.systemAudio), ("camera", \.camera)
    ]

    /// Restores the last choices. Unknown or missing values keep their defaults.
    init(defaults: UserDefaults) {
        self.init()
        guard let stored = defaults.dictionary(forKey: Self.defaultsKey) else { return }
        if let raw = stored["mode"] as? String, let mode = CaptureMode(rawValue: raw),
           [.region, .window, .display].contains(mode) { self.mode = mode }
        if let fps = stored["fps"] as? Int, [30, 60].contains(fps) { self.fps = fps }
        for (key, path) in Self.switches {
            if let value = stored[key] as? Bool { self[keyPath: path] = value }
        }
    }

    func save(to defaults: UserDefaults) {
        var stored: [String: Any] = ["mode": mode.rawValue, "fps": fps]
        for (key, path) in Self.switches { stored[key] = self[keyPath: path] }
        defaults.set(stored, forKey: Self.defaultsKey)
    }
}

/// Only aggregate counts and relative times leave the encoder. An unchanged screen may
/// produce no samples, so the requested FPS is never a denominator for input loss.
struct RecordingQuality: Sendable {
    enum Result {
        case written(composited: Bool)
        case invalidTime, writerBusy, failed
    }

    struct Frames: Sendable {
        private(set) var written = 0
        private(set) var composited = 0
        private(set) var invalidTime = 0
        private(set) var writerBusy = 0
        private(set) var failed = 0
        var rejected: Int { invalidTime + writerBusy + failed }
        var received: Int { written + rejected }

        mutating func record(_ result: Result) {
            switch result {
            case .written(let composited):
                written += 1
                if composited { self.composited += 1 }
            case .invalidTime: invalidTime += 1
            case .writerBusy: writerBusy += 1
            case .failed: failed += 1
            }
        }
    }

    var screen = Frames()
    var refresh = Frames()
    var preparation: Double = 0
    var firstFrameWait: Double?
    var longestInputGap: Double?
    var longestDelivery: Double?
    var longestProcessing: Double = 0
    var outputFrames: Int { screen.written + refresh.written }
    var compositedFrames: Int { screen.composited + refresh.composited }
    var inputLoss: Double? {
        guard screen.received > 0 else { return nil }
        return Double(screen.rejected) / Double(screen.received)
    }
}

struct RecordedMovie: Sendable {
    let file: URL
    let quality: RecordingQuality
    var warning: String?
}

/// One host-time timeline for screen, system audio, and microphone. Every input skips the same pause.
struct RecordingClock {
    private var epoch: CMTime?
    private var pause: CMTime?
    private var resumedAt: CMTime?
    private var excluded = CMTime.zero

    var isPaused: Bool { pause != nil }

    // Capture callbacks can lag behind a pause/resume command on the encoder queue.
    // A sample has to belong to the active interval, even before the first frame.
    func accepts(_ time: CMTime) -> Bool {
        !isPaused && time.isNumeric && (resumedAt.map { time >= $0 } ?? true)
    }

    mutating func begin(at time: CMTime) {
        if epoch == nil && accepts(time) { epoch = time }
    }

    mutating func setPaused(_ stopped: Bool, at time: CMTime) {
        if stopped {
            if pause == nil { pause = time }
        } else if let pause {
            guard time.isNumeric, time >= pause else { return }
            if epoch != nil { excluded = excluded + (time - pause) }
            resumedAt = time
            self.pause = nil
        }
    }

    func position(_ time: CMTime) -> CMTime? {
        let current = pause ?? time
        guard let epoch, current.isNumeric, isPaused || accepts(current) else { return nil }
        let result = current - epoch - excluded
        return result >= .zero ? result : nil
    }
}

/// All mutable encoder state is confined to queue. No encoded samples or old camera frames are retained.
final class MovieEncoder: NSObject, SCStreamOutput, SCStreamDelegate, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "Stash.MovieEncoder", qos: .userInitiated)
    let file: URL
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let pixels: AVAssetWriterInputPixelBufferAdaptor
    private let audio: [SCStreamOutputType: AVAssetWriterInput]
    private let context: CIContext
    private let interval: CMTime
    private let failure: (Error) -> Void
    private var timeline = RecordingClock()
    private var overlays = VideoOverlays()
    private var lastFrame: CVPixelBuffer?
    private var previous: CMTime?
    private var lastScreenActivity: CMTime?
    private var lastInputPosition: CMTime?
    private var requestedAt: CMTime?
    private var quality = RecordingQuality()
    // A recording keeps writing while other apps are active. Limit the latency
    // request to live capture and respect the Mac's normal idle sleep settings.
    private final class RecordingActivity {
        private let token = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
            reason: "Real-time screen recording")
        deinit { ProcessInfo.processInfo.endActivity(token) }
    }
    private var activity: RecordingActivity?
    private var stopped = false {
        didSet { if stopped { activity = nil } }
    }
    private var finishing = false
    private var interruption: Error?
    private var timer: DispatchSourceTimer?

    /// AVAssetWriter.startWriting may synchronously initialize the codec for hundreds
    /// of milliseconds. Keep that work off the recording controls' main actor.
    static func prepare(size: CGSize, options: RecordingOptions, failure: @escaping (Error) -> Void) async throws -> MovieEncoder {
        try Task.checkCancellation()
        let encoder = try await Task.detached(priority: .userInitiated) {
            try MovieEncoder(size: size, options: options, failure: failure)
        }.value
        if Task.isCancelled {
            encoder.cancel()
            throw CancellationError()
        }
        return encoder
    }

    init(size: CGSize, options: RecordingOptions, failure: @escaping (Error) -> Void) throws {
        let setup = CACurrentMediaTime()
        context = CIContext(options: [.cacheIntermediates: false])
        self.failure = failure
        file = FileManager.default.temporaryDirectory.appendingPathComponent("Stash-\(UUID().uuidString).mp4")
        interval = CMTime(value: 1, timescale: Int32(options.fps))
        let writer = try AVAssetWriter(outputURL: file, fileType: .mp4)
        self.writer = writer
        let width = Int(size.width), height = Int(size.height)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoExpectedSourceFrameRateKey: options.fps,
                AVVideoMaxKeyFrameIntervalKey: options.fps * 2,
                AVVideoAverageBitRateKey: min(50_000_000, max(600_000, width * height * options.fps / 8))
            ]
        ]
        video = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        video.expectsMediaDataInRealTime = true
        pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ])
        guard writer.canAdd(video) else { throw Self.encodingError }
        writer.add(video)
        var inputs = [SCStreamOutputType: AVAssetWriterInput]()
        for (kind, enabled) in [(SCStreamOutputType.audio, options.systemAudio), (.microphone, options.microphone)] where enabled {
            let track = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000,
                AVNumberOfChannelsKey: kind == .audio ? 2 : 1, AVEncoderBitRateKey: 128000
            ])
            track.expectsMediaDataInRealTime = true
            guard writer.canAdd(track) else { throw Self.encodingError }
            writer.add(track)
            inputs[kind] = track
        }
        audio = inputs
        super.init()
        guard writer.startWriting() else { throw writer.error ?? Self.encodingError }
        writer.startSession(atSourceTime: .zero)
        activity = RecordingActivity()
        quality.preparation = CACurrentMediaTime() - setup
        if options.camera || options.shortcuts {
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: 1 / Double(options.fps))
            timer.setEventHandler { [weak self] in self?.refreshOverlays() }
            timer.resume()
            self.timer = timer
        }
    }

    static let encodingError = CaptureFailure("Unable to encode recording. Try a smaller area.", "无法编码录屏，请缩小范围后重试。")

    func willStartStream(at time: CMTime = CMClockGetTime(CMClockGetHostTimeClock())) {
        queue.async { self.requestedAt = time }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) { interrupt(error) }

    /// A stopped capture stream can leave a perfectly healthy writer. Freeze
    /// the timeline at interruption, even if the UI is busy when notified.
    func interrupt(_ error: Error, at time: CMTime = CMClockGetTime(CMClockGetHostTimeClock())) {
        queue.async {
            guard !self.stopped else { return }
            self.timeline.setPaused(true, at: time)
            self.fail(error)
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !stopped, !timeline.isPaused, sample.isValid, sample.dataReadiness == .ready else { return }
        let timestamp = sample.presentationTimeStamp
        if type == .screen {
            guard let frame = sample.imageBuffer,
                  let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                    as? [[SCStreamFrameInfo: Any]], let raw = attachments.first?[.status] as? Int,
                  SCFrameStatus(rawValue: raw) == .complete else { return }
            acceptScreen(frame, at: timestamp, receivedAt: CMClockGetTime(CMClockGetHostTimeClock()))
        } else {
            acceptAudio(sample, of: type)
        }
    }

    func acceptAudio(_ sample: CMSampleBuffer, of type: SCStreamOutputType) {
        let timestamp = sample.presentationTimeStamp
        guard !stopped, !timeline.isPaused, let track = audio[type], track.isReadyForMoreMediaData,
              let position = timeline.position(timestamp) else { return }
        do {
            var timing = try sample.sampleTimingInfos()
            let adjusted = position - timestamp
            for index in timing.indices {
                timing[index].presentationTimeStamp = timing[index].presentationTimeStamp + adjusted
                if timing[index].decodeTimeStamp.isNumeric {
                    timing[index].decodeTimeStamp = timing[index].decodeTimeStamp + adjusted
                }
            }
            let copy = try CMSampleBuffer(copying: sample, withNewTiming: timing)
            if !track.append(copy) { fail(writer.error ?? Self.encodingError) }
        } catch { fail(error) }
    }

    func acceptScreen(_ frame: CVPixelBuffer, at timestamp: CMTime, receivedAt arrival: CMTime? = nil) {
        guard !timeline.isPaused, !stopped else { return }
        guard timestamp.isNumeric else { quality.screen.record(.invalidTime); return }
        guard timeline.accepts(timestamp) else { return }
        if let arrival, arrival.isNumeric {
            if let requestedAt, quality.firstFrameWait == nil, arrival >= requestedAt {
                quality.firstFrameWait = (arrival - requestedAt).seconds
            }
            if arrival >= timestamp {
                quality.longestDelivery = max(quality.longestDelivery ?? 0, (arrival - timestamp).seconds)
            }
        }
        timeline.begin(at: timestamp)
        guard let position = timeline.position(timestamp), lastInputPosition.map({ position > $0 }) ?? true else {
            quality.screen.record(.invalidTime)
            return
        }
        if let lastInputPosition {
            quality.longestInputGap = max(quality.longestInputGap ?? 0, (position - lastInputPosition).seconds)
        }
        lastInputPosition = position
        let delivered = arrival.flatMap { $0.isNumeric && $0 >= timestamp ? $0 : nil }
        lastScreenActivity = delivered ?? timestamp
        lastFrame = frame
        // A camera or shortcut update may already occupy the capture timestamp.
        // This screen sample passed the independent source-order check above.
        // Show it at delivery rather than dropping it or rewriting earlier video.
        let presentation: CMTime
        if let previous, position <= previous, let delivered {
            presentation = delivered
        } else {
            presentation = timestamp
        }
        let result = draw(at: presentation)
        quality.screen.record(result)
    }

    func refreshOverlays(at now: CMTime = CMClockGetTime(CMClockGetHostTimeClock())) {
        // ScreenCaptureKit delivers complete frames after their presentation
        // timestamps. Wait for two quiet frame intervals before refreshing a still.
        guard !timeline.isPaused, !stopped, let lastScreenActivity, now - lastScreenActivity > interval + interval,
              overlays.hasBadge || overlays.camera != nil else { return }
        let result = draw(at: now)
        quality.refresh.record(result)
    }

    private func draw(at timestamp: CMTime) -> RecordingQuality.Result {
        let started = CACurrentMediaTime()
        defer { quality.longestProcessing = max(quality.longestProcessing, CACurrentMediaTime() - started) }
        guard let frame = lastFrame, let time = timeline.position(timestamp),
              previous.map({ time > $0 }) ?? true else { return .invalidTime }
        guard video.isReadyForMoreMediaData else {
            if writer.status == .failed { fail(writer.error ?? Self.encodingError) }
            return .writerBusy
        }
        var output = frame
        if let image = overlays.render(frame: frame, at: timestamp) {
            var target: CVPixelBuffer?
            guard let pool = pixels.pixelBufferPool,
                  CVPixelBufferPoolCreatePixelBuffer(nil, pool, &target) == kCVReturnSuccess, let target else { return .failed }
            context.render(image, to: target)
            output = target
        }
        guard pixels.append(output, withPresentationTime: time) else {
            fail(writer.error ?? Self.encodingError)
            return .failed
        }
        previous = time
        return .written(composited: output !== frame)
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard sampleBuffer.isValid, sampleBuffer.dataReadiness == .ready, let image = sampleBuffer.imageBuffer else { return }
        acceptCamera(image, at: sampleBuffer.presentationTimeStamp)
    }

    func acceptCamera(_ image: CVPixelBuffer, at timestamp: CMTime) {
        guard !stopped, timeline.accepts(timestamp) else { return }
        overlays.camera = image
    }

    func setPaused(_ paused: Bool, at time: CMTime = CMClockGetTime(CMClockGetHostTimeClock())) {
        queue.async {
            guard !self.stopped, self.timeline.isPaused != paused else { return }
            self.timeline.setPaused(paused, at: time)
            guard self.timeline.isPaused == paused else { return }
            self.activity = paused ? nil : RecordingActivity()
            if paused { self.overlays = VideoOverlays() }
        }
    }

    func showShortcut(_ label: String, at time: CMTime = CMClockGetTime(CMClockGetHostTimeClock())) {
        queue.async {
            guard !self.stopped, self.timeline.accepts(time) else { return }
            self.overlays.shortcut(label, at: time)
        }
    }

    func clearOverlay(camera: Bool) {
        queue.async {
            guard !self.stopped, !self.timeline.isPaused else { return }
            if camera { self.overlays.camera = nil } else { self.overlays.clearBadge() }
            // A static desktop may not deliver another screen frame to clear the overlay.
            if self.lastFrame != nil {
                let result = self.draw(at: CMClockGetTime(CMClockGetHostTimeClock()))
                self.quality.refresh.record(result)
            }
        }
    }

    private func fail(_ error: Error) {
        guard !stopped else { return }
        stopped = true
        interruption = error
        timer?.cancel()
        failure(error)
    }

    func cancel() {
        queue.async {
            self.timer?.cancel()
            self.stopped = true
            if self.writer.status == .writing { self.writer.cancelWriting() }
            try? FileManager.default.removeItem(at: self.file)
        }
    }

    func finish(at timestamp: CMTime = CMClockGetTime(CMClockGetHostTimeClock())) async throws -> RecordedMovie {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                // AVAssetWriter can still report .writing after finishWriting
                // has been called. A second endSession would raise an exception.
                guard !self.finishing else {
                    continuation.resume(throwing: Self.encodingError)
                    return
                }
                self.finishing = true
                self.stopped = true
                self.timer?.cancel()
                guard let previous = self.previous, self.writer.status == .writing else {
                    continuation.resume(throwing: self.writer.error ?? self.interruption ?? Self.encodingError)
                    return
                }
                let end = max(self.timeline.position(timestamp) ?? previous, previous + self.interval)
                self.writer.endSession(atSourceTime: end)
                self.video.markAsFinished()
                for track in self.audio.values { track.markAsFinished() }
                let result = RecordedMovie(file: self.file, quality: self.quality,
                                           warning: self.interruption?.localizedDescription)
                self.writer.finishWriting {
                    if self.writer.status == .completed { continuation.resume(returning: result) }
                    else { continuation.resume(throwing: self.writer.error ?? Self.encodingError) }
                }
            }
        }
    }
}
