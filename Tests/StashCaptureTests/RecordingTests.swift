import AppKit
import AVFoundation
import ScreenCaptureKit
import SwiftUI
import Testing
@testable import StashCapture

struct RecordingTests {
    @Test func previewClockRoundsBeforeSplittingMinutesAndSeconds() {
        #expect(PreviewStyle.clock(7.963) == "0:08")
        #expect(PreviewStyle.clock(7.963, fraction: true) == "0:08.0")
        #expect(PreviewStyle.clock(59.96, fraction: true) == "1:00.0")
        #expect(PreviewStyle.clock(0.48, fraction: true) == "0:00.5")
        #expect(PreviewStyle.clock(-0.01) == "0:00")
    }

    /// STASH_RECORDING_STRESS=1 [STASH_RECORDING_SECONDS=60] Scripts/test.sh --filter sustainedRecording
    /// This measures the real-time writer with synthetic pixels, without a display or audio device.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["STASH_RECORDING_STRESS"] == "1"))
    func sustainedRecording() async throws {
        let value = ProcessInfo.processInfo.environment["STASH_RECORDING_SECONDS"] ?? "60"
        let seconds = try #require(Int(value))
        try #require((1...3600).contains(seconds))
        let fps = 30
        let expected = seconds * fps
        let size = CGSize(width: 1920, height: 1080)
        let clock = ContinuousClock()
        let setup = clock.now
        let encoder = try await MovieEncoder.prepare(size: size, options: RecordingOptions(fps: fps)) { error in
            Issue.record("Unexpected encoder failure: \(error)")
        }
        defer { try? FileManager.default.removeItem(at: encoder.file) }
        let attributes: [String: Any] = [
            kCVPixelBufferWidthKey as String: Int(size.width),
            kCVPixelBufferHeightKey as String: Int(size.height),
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        var created: CVPixelBufferPool?
        let status = CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &created)
        try #require(status == kCVReturnSuccess)
        let pool = try #require(created)
        // Match LiveRecording's queueDepth, so the producer never waits for the writer.
        let slots = DispatchSemaphore(value: 5)
        let producer = DispatchQueue(label: "Stash.TestChart", qos: .userInitiated)
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: producer)
        let start = clock.now
        var submitted = 0
        var full = 0
        var firstSubmission: Duration?
        var maxWakeDelay = Duration.zero
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            var index = 0
            timer.setEventHandler {
                let deadline = start + .nanoseconds(Int64(index) * 1_000_000_000 / Int64(fps))
                maxWakeDelay = max(maxWakeDelay, deadline.duration(to: clock.now))
                // Coalesced ticks represent missed frames. Never submit a burst to catch up.
                index += max(0, Int(timer.data) - 1)
                guard index < expected else {
                    timer.cancel()
                    done.resume()
                    return
                }
                do {
                    try autoreleasepool {
                        let frame = try movingChart(pool, index: index)
                        let timestamp = CMTime(value: Int64(index), timescale: Int32(fps))
                        guard slots.wait(timeout: .now()) == .success else { full += 1; return }
                        if firstSubmission == nil { firstSubmission = setup.duration(to: clock.now) }
                        let write = DispatchWorkItem {
                            encoder.acceptScreen(frame, at: timestamp)
                            slots.signal()
                        }
                        encoder.queue.async(execute: write)
                        submitted += 1
                    }
                    index += 1
                } catch {
                    timer.cancel()
                    done.resume(throwing: error)
                }
            }
            timer.schedule(deadline: .now(), repeating: .nanoseconds(1_000_000_000 / fps), leeway: .nanoseconds(0))
            timer.resume()
        }
        let elapsed = start.duration(to: clock.now)
        let recording = try await encoder.finish(at: .init(value: Int64(seconds), timescale: 1))
        let url = recording.file
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try #require(tracks.first)
        let duration = try await asset.load(.duration).seconds
        let dimensions = try await track.load(.naturalSize)
        let encoded = try videoSampleCount(asset, track: track)
        let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        let loss = Double(expected - encoded) / Double(expected)
        let first = try #require(firstSubmission)
        print("Setup \(setup.duration(to: start)), first frame from setup \(first), worst wake delay \(maxWakeDelay)")
        print("1920×1080 @ \(fps) fps, elapsed \(elapsed), MP4 \(duration) s, \(bytes) bytes; "
              + "expected \(expected), submitted \(submitted), encoded \(encoded), "
              + "late \(expected - submitted - full), queue full \(full), "
              + "encoder drops \(submitted - encoded), total loss \(loss * 100)%")
        #expect(dimensions == size)
        #expect(abs(duration - Double(seconds)) <= 1.0 / Double(fps))
        #expect(encoded > 0 && encoded <= submitted)
        #expect(recording.quality.screen.received == submitted)
        #expect(recording.quality.screen.rejected == submitted - encoded)
        #expect(recording.quality.outputFrames == encoded)
        #expect(loss < 0.01)
    }

    private func videoSampleCount(_ asset: AVAsset, track: AVAssetTrack) throws -> Int {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        reader.add(output)
        try #require(reader.startReading())
        var encoded = 0
        while let sample = output.copyNextSampleBuffer() {
            encoded += sample.numSamples
        }
        try #require(reader.status == .completed)
        return encoded
    }

    @Test func recordingQualityMatchesVideoAndSeparatesOverlayRefreshes() async throws {
        let encoder = try await MovieEncoder.prepare(size: .init(width: 320, height: 180), options: .init()) {
            Issue.record("Quality test failed: \($0)")
        }
        defer { try? FileManager.default.removeItem(at: encoder.file) }
        let image = try pixelBuffer(red: true)
        func time(_ ms: Int64) -> CMTime { CMTime(value: ms, timescale: 1000) }
        encoder.willStartStream(at: time(10_000))
        encoder.queue.sync {
            encoder.acceptScreen(image, at: time(10_100), receivedAt: time(10_125))
            encoder.acceptScreen(image, at: time(10_100)) // Duplicate.
            encoder.acceptScreen(image, at: time(10_090)) // Out of order.
            encoder.acceptScreen(image, at: .invalid)
        }
        // Use a deterministic shortcut tick on a static screen, without a camera or a running timer.
        encoder.showShortcut("⌘ C", at: time(10_200))
        try await Task.sleep(for: .milliseconds(50))
        encoder.queue.sync {
            encoder.refreshOverlays(at: time(10_300))
            encoder.refreshOverlays(at: time(10_300)) // Rejected refresh must not affect screen loss.
        }
        try await Task.sleep(for: .milliseconds(50))
        encoder.queue.sync {
            encoder.acceptScreen(image, at: time(10_400), receivedAt: time(10_450))
        }
        encoder.setPaused(true, at: time(10_500))
        encoder.queue.sync { encoder.acceptScreen(image, at: time(10_600)) }
        let recording = try await encoder.finish(at: time(10_700))
        let quality = recording.quality
        #expect(quality.screen.received == 5)
        #expect(quality.screen.written == 2)
        #expect(quality.screen.invalidTime == 3)
        #expect(quality.inputLoss == 0.6)
        #expect(quality.refresh.written == 1)
        #expect(quality.refresh.invalidTime == 1)
        #expect(quality.compositedFrames == 2)
        #expect(quality.outputFrames == 3)
        #expect(quality.firstFrameWait == 0.125)
        #expect(quality.longestInputGap == 0.3)
        #expect(quality.longestDelivery == 0.05)
        #expect(quality.preparation > 0)
        #expect(quality.longestProcessing > 0)
        let asset = AVURLAsset(url: recording.file)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try #require(tracks.first)
        #expect(try videoSampleCount(asset, track: track) == quality.outputFrames)
    }

    @Test func writerBackpressureCountsOnlyAgainstItsOwnSource() {
        var quality = RecordingQuality()
        #expect(quality.inputLoss == nil)
        quality.screen.record(.written(composited: false))
        quality.screen.record(.writerBusy)
        quality.screen.record(.failed)
        quality.refresh.record(.writerBusy)
        #expect(quality.screen.writerBusy == 1)
        #expect(quality.screen.failed == 1)
        #expect(quality.inputLoss == 2.0 / 3.0)
        #expect(quality.outputFrames == 1)
    }

    private func movingChart(_ pool: CVPixelBufferPool, index: Int) throws -> CVPixelBuffer {
        var created: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &created) == kCVReturnSuccess, let pixel = created,
              CVPixelBufferLockBaseAddress(pixel, []) == kCVReturnSuccess else { throw MovieEncoder.encodingError }
        defer { CVPixelBufferUnlockBaseAddress(pixel, []) }
        let format = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let data = CVPixelBufferGetBaseAddress(pixel),
              let canvas = CGContext(data: data, width: 1920, height: 1080, bitsPerComponent: 8,
                                     bytesPerRow: CVPixelBufferGetBytesPerRow(pixel),
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: format)
        else { throw MovieEncoder.encodingError }
        canvas.setFillColor(gray: 0.12, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: 1920, height: 1080))
        for bar in 0..<44 {
            let height = 515 + sin(Double(index) / 15 + Double(bar) / 6) * 425
            canvas.setFillColor(red: 0.8, green: Double(bar) / 60, blue: 0.25, alpha: 1)
            canvas.fill(CGRect(x: 80 + bar * 40, y: 48, width: 32, height: Int(height)))
        }
        return pixel
    }

    @Test func delayedSamplesCannotCrossResume() async throws {
        func t(_ ms: Int64) -> CMTime { CMTime(value: ms, timescale: 1000) }
        let encoder = try await MovieEncoder.prepare(size: .init(width: 320, height: 180),
                                                       options: .init(microphone: true, systemAudio: true)) {
            Issue.record("Pause test failed: \($0)")
        }
        defer { try? FileManager.default.removeItem(at: encoder.file) }
        let normal = try pixelBuffer(red: false)
        let hidden = try pixelBuffer(red: true)
        let system = try audio(channels: 2, at: t(3900))
        let mic = try audio(channels: 1, at: t(3900))
        encoder.queue.sync { encoder.acceptScreen(normal, at: t(1000)) }
        encoder.setPaused(true, at: t(2000))
        encoder.setPaused(false, at: t(4000))
        // Delivered after resuming, but all these samples were captured during the pause.
        encoder.showShortcut("⌘ S", at: t(3950))
        encoder.queue.sync {
            encoder.acceptAudio(system, of: .audio)
            encoder.acceptAudio(mic, of: .microphone)
            encoder.acceptCamera(hidden, at: t(3980))
            encoder.acceptCamera(hidden, at: .invalid)
            encoder.acceptScreen(hidden, at: t(3970), receivedAt: t(4010))
            encoder.acceptScreen(normal, at: t(4100), receivedAt: t(4110))
        }
        let movie = try await encoder.finish(at: t(4300))
        #expect(movie.quality.screen.written == 2)
        #expect(movie.quality.compositedFrames == 0)
        #expect(movie.quality.longestDelivery == 0.01)
        let asset = AVURLAsset(url: movie.file)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try #require(tracks.first)
        #expect(try videoSampleCount(asset, track: track) == 2)
        for track in try await asset.loadTracks(withMediaType: .audio) {
            #expect(try await track.load(.timeRange).duration == .zero)
        }
    }

    @Test func resumeBeforeFirstFrameDoesNotSetEpochFromPausedSamples() {
        func t(_ seconds: Int64) -> CMTime { CMTime(value: seconds, timescale: 1) }
        var clock = RecordingClock()
        clock.setPaused(true, at: t(2))
        clock.setPaused(false, at: t(4))
        clock.begin(at: t(3))
        #expect(clock.position(t(3)) == nil)
        clock.begin(at: t(4))
        #expect(clock.position(t(4)) == .zero)
        clock.setPaused(true, at: t(7))
        clock.setPaused(false, at: t(9))
        #expect(clock.position(t(8)) == nil)
        #expect(clock.position(t(9)) == t(3))
    }

    @Test func shortcutRefreshLeavesRoomForDelayedScreenDelivery() async throws {
        let encoder = try await MovieEncoder.prepare(size: .init(width: 320, height: 180), options: .init()) {
            Issue.record("Overlay timing test failed: \($0)")
        }
        defer { try? FileManager.default.removeItem(at: encoder.file) }
        let image = try pixelBuffer(red: false)
        func t(_ ms: Int64) -> CMTime { CMTime(value: ms, timescale: 1000) }
        encoder.queue.sync { encoder.acceptScreen(image, at: t(1000), receivedAt: t(1010)) }
        encoder.showShortcut("⌘ C", at: t(1020))
        encoder.queue.sync {
            encoder.refreshOverlays(at: t(1040))
            encoder.acceptScreen(image, at: t(1034), receivedAt: t(1045))
            encoder.refreshOverlays(at: t(1200))
            // After a genuine idle gap a refresh may already be on disk. A new
            // screen sample captured just before the refresh must still appear.
            encoder.acceptScreen(image, at: t(1199), receivedAt: t(1210))
            encoder.acceptScreen(image, at: t(1199), receivedAt: t(1220)) // Still a duplicate.
        }
        let recorded = try await encoder.finish(at: t(1300))
        #expect(recorded.quality.screen.written == 3)
        #expect(recorded.quality.screen.invalidTime == 1)
        #expect(recorded.quality.refresh.written == 1)
    }

    @Test func pauseUsesOneTimeline() {
        func t(_ value: Int64) -> CMTime { CMTime(value: value, timescale: 1) }
        var clock = RecordingClock()
        #expect(clock.position(t(3)) == nil)
        clock.begin(at: t(9))
        #expect(clock.position(t(8)) == nil)
        #expect(clock.position(t(10)) == t(1))
        clock.setPaused(true, at: t(12))
        clock.setPaused(true, at: t(13))
        #expect(clock.position(t(25)) == t(3))
        clock.setPaused(false, at: t(30))
        #expect(clock.position(t(31)) == t(4))
        clock.setPaused(true, at: t(32))
        clock.setPaused(false, at: t(33))
        #expect(clock.position(t(36)) == t(8))
    }

    @Test func shortcutsExcludeNormalTyping() {
        #expect(VideoOverlays.shortcutLabel("s", modifiers: []) == nil)
        #expect(VideoOverlays.shortcutLabel("S", modifiers: [.shift]) == nil)
        #expect(VideoOverlays.shortcutLabel("paste", modifiers: [.command]) == nil)
        #expect(VideoOverlays.shortcutLabel("r", modifiers: [.command, .shift]) == "⇧ ⌘ R")
    }

    @Test func cameraIsCircularAndBadgeExpires() throws {
        let frame = try pixelBuffer(red: false)
        var overlays = VideoOverlays()
        #expect(overlays.render(frame: frame, at: .zero) == nil)
        overlays.shortcut("⌘ C", at: .zero)
        #expect(overlays.render(frame: frame, at: .zero) != nil)
        #expect(overlays.render(frame: frame, at: .init(value: 2, timescale: 1)) == nil)
        overlays.camera = try pixelBuffer(red: true)
        let composited = overlays.render(frame: frame, at: .zero)
        let image = try #require(composited)
        let renderer = CIContext(options: [.useSoftwareRenderer: true])
        let center = try #require(renderer.createCGImage(image, from: .init(x: 291, y: 29, width: 1, height: 1)))
        let corner = try #require(renderer.createCGImage(image, from: .init(x: 271, y: 9, width: 1, height: 1)))
        #expect(try isRed(center))
        #expect(try !isRed(corner))
    }

    @Test func cancelledPreparationNeverStartsAWriter() async {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                let encoder = try await MovieEncoder.prepare(size: .init(width: 320, height: 180), options: .init()) { _ in }
                encoder.cancel()
                Issue.record("A cancelled recording started an encoder")
            } catch is CancellationError {
                // Expected before starting a camera or writing media.
            } catch {
                Issue.record("Unexpected preparation error: \(error)")
            }
        }
        await task.value
    }

    @Test func movieRoundTripAndTrim() async throws {
        let encoder = try await MovieEncoder.prepare(size: .init(width: 320, height: 180), options: .init()) { error in
            Issue.record("Encoder stopped unexpectedly: \(error)")
        }
        defer { try? FileManager.default.removeItem(at: encoder.file) }
        let red = try pixelBuffer(red: true)
        let blue = try pixelBuffer(red: false)
        for index in 0..<30 {
            encoder.queue.sync {
                encoder.acceptScreen(index < 15 ? red : blue, at: CMTime(value: 3000 + Int64(index), timescale: 30))
            }
            try await Task.sleep(for: .milliseconds(33))
        }
        let file = try await encoder.finish(at: .init(value: 101, timescale: 1)).file
        let movie = try await MovieExporter(file: file)
        #expect(abs(movie.duration - 1) < 0.05)
        #expect(movie.size == .init(width: 320, height: 180))
        let mp4 = try await movie.export(.mp4, start: 0.2, end: 0.8)
        defer { try? FileManager.default.removeItem(at: mp4) }
        let trimmed = try await MovieExporter(file: mp4)
        #expect(abs(trimmed.duration - 0.6) < 0.05)
        #expect(abs(movie.frameRate - 30) < 1 && movie.recordedRate == 30)
        var options = ExportOptions(fps: 15, fullSize: false)
        #expect(!movie.isOriginal(start: 0, end: movie.duration, options: options))
        #expect(movie.isOriginal(start: 0, end: movie.duration, options: .init()))
        #expect(movie.estimatedBytes(.mp4, seconds: 1, options: options) < movie.estimatedBytes(.mp4, seconds: 1))
        let small = try await movie.export(.mp4, start: 0, end: movie.duration, options: options)
        defer { try? FileManager.default.removeItem(at: small) }
        let half = try await MovieExporter(file: small)
        #expect(half.size == .init(width: 160, height: 90))
        #expect(abs(half.duration - 1) < 0.08)
        let track = try #require(try await AVURLAsset(url: small).loadTracks(withMediaType: .video).first)
        #expect(try await track.load(.nominalFrameRate) <= 15.5)
        // A GIF never claims more frames than were recorded.
        options.fps = 60
        #expect(movie.outputRate(.gif, options: options) == 30)
        #expect(movie.outputSize(.gif, options: options) == .init(width: 160, height: 90))
        let gif = try await movie.export(.gif, start: 0.1, end: 0.9, options: .init(fps: 10))
        defer { try? FileManager.default.removeItem(at: gif) }
        let images = try #require(CGImageSourceCreateWithURL(gif as CFURL, nil))
        #expect(CGImageSourceGetCount(images) == 8)
        let first = try #require(CGImageSourceCreateImageAtIndex(images, 0, nil))
        let last = try #require(CGImageSourceCreateImageAtIndex(images, 7, nil))
        #expect(try isRed(first))
        #expect(try !isRed(last))
    }

    @MainActor @Test func previewFillsItsPanelWithTrimAndExportControls() async throws {
        _ = NSApplication.shared
        let encoder = try await MovieEncoder.prepare(size: .init(width: 320, height: 180), options: .init()) { _ in }
        // Use the same two synthetic windows as the picker previews for the timeline.
        let sample = CapturePreview()
        let first = try previewBuffer(sample.desktop(recording: true))
        let second = try previewBuffer(sample.desktop(recording: false))
        for index in 0..<30 {
            encoder.queue.sync {
                encoder.acceptScreen(index < 15 ? first : second, at: CMTime(value: 900 + Int64(index), timescale: 30))
            }
            try await Task.sleep(for: .milliseconds(33))
        }
        let recording = try await encoder.finish(at: .init(value: 31, timescale: 1))
        let session = RecordingSession()
        defer { session.close() }
        let movie = try await session.preparePreview(recording)
        #expect(!session.exported && session.hasUnsavedMovie)
        #expect(RecordingPreview.size(in: CGRect(x: 0, y: 0, width: 1440, height: 875)) == CGSize(width: 1240, height: 780))
        let size = RecordingPreview.size(in: CGRect(x: 0, y: 0, width: 1280, height: 775))
        let host = NSHostingView(rootView: RecordingPreview(session: session, movie: movie,
                                                            quality: recording.quality, size: size))
        #expect(host.fittingSize == size)
        guard let folder = ProcessInfo.processInfo.environment["STASH_CAPTURE_STATES"], !folder.isEmpty else { return }
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        window.appearance = NSAppearance(named: .darkAqua)
        let root = URL(fileURLWithPath: folder, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for language in ["en", "zh-Hans"] {
            try await inPreviewLanguage(language) {
                // A fresh view reads its labels in the current language.
                window.contentView = NSHostingView(rootView: RecordingPreview(session: session, movie: movie,
                                                                              quality: recording.quality, size: size))
                try await Task.sleep(for: .milliseconds(800))
                let view = try #require(window.contentView)
                view.layoutSubtreeIfNeeded()
                let output = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: output)
                try #require(output.representation(using: .png, properties: [:]))
                    .write(to: root.appendingPathComponent(language == "en" ? "Preview.png" : "Preview-zh.png"))
            }
        }
    }

    @MainActor @Test func interruptedMovieSurvivesCancelledAndFailedShelfImports() async throws {
        _ = NSApplication.shared
        let fm = FileManager.default
        let encoder = try await MovieEncoder.prepare(size: .init(width: 320, height: 180), options: .init()) { _ in }
        defer { try? fm.removeItem(at: encoder.file) }
        let frame = try pixelBuffer(red: true)
        func time(_ seconds: Int64) -> CMTime { .init(value: seconds, timescale: 1) }
        encoder.queue.sync { encoder.acceptScreen(frame, at: time(4)) }
        encoder.interrupt(NSError(domain: SCStreamError.errorDomain, code: SCStreamError.Code.userStopped.rawValue),
                          at: time(5))
        // A simultaneous Stop must not extend the movie or accept more frames.
        encoder.interrupt(MovieEncoder.encodingError, at: time(6))
        encoder.queue.sync { encoder.acceptScreen(frame, at: time(7)) }
        let recording = try await encoder.finish(at: time(8))
        #expect(recording.quality.screen.written == 1)
        #expect(recording.warning != nil)
        await #expect(throws: CaptureFailure.self) { try await encoder.finish(at: time(9)) }
        let session = RecordingSession()
        defer { session.close() }
        #expect(!session.hasUnsavedMovie)
        let movie = try await session.preparePreview(recording)
        #expect(session.hasUnsavedMovie)
        #expect(abs(movie.duration - 1) < 0.05)
        #expect(session.warning != nil)
        let original = try Data(contentsOf: movie.file)
        var imports = [URL]()
        var completions = 0
        session.saveVideo = { file in
            imports.append(file)
            // The Shelf only stores MP4, whatever format the file export uses.
            #expect(file.pathExtension == "mp4")
            #expect(file != movie.file)
            #expect(try Data(contentsOf: file) == original)
            #expect(fm.fileExists(atPath: movie.file.path))
            if imports.count == 1 { throw CocoaError(.fileWriteOutOfSpace) }
        }
        session.completion = { [weak session] url in
            #expect(url == nil)
            completions += 1
            session?.close()
        }
        func save() throws -> Task<Void, Never> {
            try #require(session.export(movie: movie, range: 0...movie.duration, format: .gif, toShelf: true))
        }
        let cancelled = try save()
        session.cancelExport()
        await cancelled.value
        #expect(imports.isEmpty)
        #expect(completions == 0)
        #expect(!session.busy)
        #expect(fm.fileExists(atPath: movie.file.path))
        try await save().value
        #expect(imports.count == 1)
        #expect(completions == 0)
        #expect(session.hasUnsavedMovie)
        #expect(session.warning != nil)
        #expect(!session.busy)
        #expect(try Data(contentsOf: movie.file) == original)
        #expect(imports.allSatisfy { !fm.fileExists(atPath: $0.path) })
        try await save().value
        #expect(imports.count == 2)
        #expect(completions == 1)
        #expect(!session.hasUnsavedMovie)
        #expect(!fm.fileExists(atPath: movie.file.path))
        #expect(imports.allSatisfy { !fm.fileExists(atPath: $0.path) })
    }

    @Test func interruptionBeforeFirstFrameDoesNotInventAMovie() async throws {
        let encoder = try await MovieEncoder.prepare(size: .init(width: 320, height: 180), options: .init()) { _ in }
        defer { encoder.cancel() }
        encoder.interrupt(CapturePermission.screen)
        await #expect(throws: CapturePermission.screen) { try await encoder.finish() }
    }

    @Test func lowSpaceRequiresTwoReliableSamplesAndExportsBesideDestination() async throws {
        let fm = FileManager.default
        let encoder = try await MovieEncoder.prepare(size: .init(width: 320, height: 180), options: .init()) { _ in }
        defer { try? fm.removeItem(at: encoder.file) }
        let frame = try pixelBuffer(red: true)
        let start = CMClockGetTime(CMClockGetHostTimeClock())
        encoder.queue.sync { encoder.acceptScreen(frame, at: start) }
        let reserve = RecordingSpace.reserve
        let readings: [Int64?] = [0, nil, reserve - 1, -1, reserve, 100, 200, reserve + 20, 50, 45]
        var index = 0
        var delays = [Duration]()
        await RecordingSpace.monitor(encoder) { directory in
            #expect(directory == encoder.file.deletingLastPathComponent())
            guard index < readings.count else { return nil }
            defer { index += 1 }
            return readings[index]
        } wait: { interval in
            delays.append(interval)
            if index >= readings.count { throw CancellationError() }
        }
        #expect(index == readings.count)
        #expect(delays.count == readings.count - 1)
        #expect(delays.first == .milliseconds(500))
        #expect(delays.dropFirst().first == .seconds(2))
        #expect(delays.last == .milliseconds(500))
        let recording = try await encoder.finish()
        #expect(recording.warning == RecordingSpace.low.localizedDescription)
        #expect(recording.quality.screen.written == 1)
        let movie = try await MovieExporter(file: recording.file)
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        let output = try await movie.export(.mp4, start: 0, end: movie.duration, directory: folder)
        #expect(output.deletingLastPathComponent() == folder)
        #expect(try Data(contentsOf: output) == Data(contentsOf: recording.file))
        let destination = folder.appendingPathComponent("saved.mp4")
        try await MovieExporter.install(output, at: destination, keepSource: false)
        #expect(try fm.contentsOfDirectory(atPath: folder.path) == ["saved.mp4"])
    }

    @Test func cancelledSpaceCheckDoesNotStopTheWriter() async throws {
        let encoder = try await MovieEncoder.prepare(size: .init(width: 320, height: 180), options: .init()) { _ in
            Issue.record("Cancelled capacity monitor stopped the movie")
        }
        defer { try? FileManager.default.removeItem(at: encoder.file) }
        await RecordingSpace.monitor(encoder, read: { _ in 0 }, wait: { _ in throw CancellationError() })
        let frame = try pixelBuffer(red: false)
        encoder.queue.sync { encoder.acceptScreen(frame, at: .zero) }
        let movie = try await encoder.finish(at: CMTime(value: 1, timescale: 1))
        #expect(movie.warning == nil)
        #expect(movie.quality.screen.written == 1)
    }

    @Test func exportReplacesOnlyAfterCompleteCopy() async throws {
        let fm = FileManager.default
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let original = root.appendingPathComponent("original.mp4")
        let destination = root.appendingPathComponent("saved.mp4")
        let bytes = Data([1, 2, 3])
        try bytes.write(to: destination)
        await #expect(throws: (any Error).self) {
            try await MovieExporter.install(original, at: destination, keepSource: true)
        }
        #expect(try Data(contentsOf: destination) == bytes)
        try Data([4, 5, 6]).write(to: original)
        try await MovieExporter.install(original, at: destination, keepSource: true)
        #expect(try Data(contentsOf: destination) == Data(contentsOf: original))
        try bytes.write(to: original)
        try await MovieExporter.install(original, at: destination, keepSource: false)
        #expect(try Data(contentsOf: destination) == bytes)
        #expect(try fm.contentsOfDirectory(atPath: root.path) == ["saved.mp4"])
    }

    @Test func mixesSystemAndMicrophoneOnStaticDesktop() async throws {
        var options = RecordingOptions()
        options.microphone = true
        options.systemAudio = true
        let encoder = try MovieEncoder(size: .init(width: 320, height: 180), options: options) { error in
            Issue.record("Audio encoder failed: \(error)")
        }
        defer { try? FileManager.default.removeItem(at: encoder.file) }
        let image = try pixelBuffer(red: true)
        let epoch = CMTime(value: 12, timescale: 1)
        encoder.queue.sync { encoder.acceptScreen(image, at: epoch) }
        for step in 0..<20 {
            let time = epoch + CMTime(value: Int64(step), timescale: 20)
            let system = try audio(channels: 2, at: time)
            let mic = try audio(channels: 1, at: time)
            encoder.queue.sync {
                encoder.acceptAudio(system, of: .audio)
                encoder.acceptAudio(mic, of: .microphone)
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        let recording = try await encoder.finish(at: epoch + CMTime(value: 1, timescale: 1))
        #expect(recording.quality.screen.received == 1)
        #expect(recording.quality.inputLoss == 0)
        #expect(recording.quality.longestInputGap == nil)
        let movie = try await MovieExporter(file: recording.file)
        #expect(movie.audioCount == 2)
        let mixed = try await movie.export(.mp4, start: 0, end: movie.duration)
        defer { try? FileManager.default.removeItem(at: mixed) }
        let output = try await MovieExporter(file: mixed)
        #expect(output.audioCount == 1)
        #expect(abs(output.duration - 1) < 0.05)
        let mute = ExportOptions(removeAudio: true)
        #expect(!movie.hasAudio(.mp4, options: mute) && !movie.isOriginal(start: 0, end: movie.duration, options: mute))
        let silent = try await movie.export(.mp4, start: 0, end: movie.duration, options: mute)
        defer { try? FileManager.default.removeItem(at: silent) }
        let muted = try await MovieExporter(file: silent)
        #expect(muted.audioCount == 0)
        #expect(abs(muted.duration - 1) < 0.05)
        // A range after the last screen frame holds that frame instead of producing nothing.
        let tail = try await movie.export(.mp4, start: 0.5, end: movie.duration, options: mute)
        defer { try? FileManager.default.removeItem(at: tail) }
        #expect(abs(try await MovieExporter(file: tail).duration - 0.5) < 0.05)
    }

    private func audio(channels: UInt32, at time: CMTime) throws -> CMSampleBuffer {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000,
                                                 channels: channels, interleaved: true))
        let frames = 2400
        let bytes = frames * Int(channels) * 2
        var storage: CMBlockBuffer?
        let status = CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes,
                                                       blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
                                                       dataLength: bytes, flags: 0, blockBufferOut: &storage)
        #expect(status == kCMBlockBufferNoErr)
        let block = try #require(storage)
        CMBlockBufferFillDataBytes(with: 0, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes)
        var output: CMSampleBuffer?
        let result = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: format.formatDescription, sampleCount: frames,
            presentationTimeStamp: time, packetDescriptions: nil, sampleBufferOut: &output
        )
        #expect(result == noErr)
        return try #require(output)
    }

    private func isRed(_ image: CGImage) throws -> Bool {
        let canvas = try CaptureTests.canvas(1, 1)
        canvas.draw(image, in: .init(x: 0, y: 0, width: 1, height: 1))
        let bytes = try #require(canvas.data).assumingMemoryBound(to: UInt8.self)
        return bytes[0] > bytes[2]
    }

    private func previewBuffer(_ frame: CGImage) throws -> CVPixelBuffer {
        let buffer = try emptyBuffer()
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let context = try #require(CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: 320, height: 180,
            bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue))
        context.draw(frame, in: CGRect(x: 0, y: -10, width: 320, height: 200))
        return buffer
    }

    private func emptyBuffer() throws -> CVPixelBuffer {
        var created: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, 320, 180, kCVPixelFormatType_32BGRA,
                                         [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &created)
        #expect(status == kCVReturnSuccess)
        return try #require(created)
    }

    private func pixelBuffer(red: Bool) throws -> CVPixelBuffer {
        let buffer = try emptyBuffer()
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let data = try #require(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt32.self)
        data.initialize(repeating: red ? 0xFFFF0000 : 0xFF0000FF, count: CVPixelBufferGetBytesPerRow(buffer) * 180 / 4)
        return buffer
    }
}

/// All status queries, requests and URL opens are simulated. These tests must never call TCC.
@MainActor
struct CapturePermissionTests {
    @Test func screenDenialUsesHostGuideWithoutPromptingOrOpeningAPanel() {
        var routes = [Bool]()
        let controller = CaptureController(authorization: CaptureAuthorization(status: { permission in
            #expect(permission == .screen)
            return .denied
        }, request: { _ in
            Issue.record("Unexpected device prompt")
            return false
        }))
        controller.onPrivacySettings = { routes.append($0) }
        controller.onError = { _ in Issue.record("Unexpected duplicate error") }
        controller.start(.region)
        controller.start(.record)
        #expect(routes == [true, true])
        #expect(CapturePermission.accessibility.showGuide(controller.onPrivacySettings))
        #expect(!CapturePermission.camera.showGuide(controller.onPrivacySettings))
        #expect(!CapturePermission.microphone.showGuide(controller.onPrivacySettings))
        #expect(!CapturePermission.screen.showGuide(nil))
        #expect(routes == [true, true, false])
    }

    @Test func privacyPanesAndDeclinedStreamErrors() {
        for (permission, pane) in [(CapturePermission.screen, "ScreenCapture"), (.accessibility, "Accessibility"),
                                   (.microphone, "Microphone"), (.camera, "Camera")] {
            var paths = [String]()
            let opened = permission.openSettings { url in paths.append(url.absoluteString); return paths.count == 2 }
            #expect(opened)
            #expect(paths == ["x-apple.systempreferences:com.apple.preference.security?Privacy_" + pane,
                              "x-apple.systempreferences:com.apple.preference.security"])
            #expect(permission.settingsLabel.contains(permission.title))
            #expect(CapturePermission.denied(by: permission) == permission)
        }
        let denied = NSError(domain: SCStreamError.errorDomain, code: SCStreamError.Code.userDeclined.rawValue)
        let stopped = NSError(domain: SCStreamError.errorDomain, code: SCStreamError.Code.userStopped.rawValue)
        #expect(CapturePermission.denied(by: denied) == .screen)
        #expect(CapturePermission.denied(by: stopped) == nil)
    }

    @Test func onlySelectedUndeterminedDevicesPromptAfterConfirmation() async throws {
        var calls = [CapturePermission]()
        var requests = [AVMediaType]()
        let access = CaptureAuthorization(status: { permission in
            calls.append(permission)
            return permission == .screen ? .authorized : .notDetermined
        }, request: { type in requests.append(type); return type == .audio })
        try await access.authorize(RecordingOptions(), allowRequests: true)
        #expect(calls == [.screen])
        #expect(requests.isEmpty)
        let options = RecordingOptions(microphone: true, camera: true)
        do {
            try await access.authorize(options, allowRequests: false)
            Issue.record("Unexpected permission grant")
        } catch let permission as CapturePermission {
            #expect(permission == .microphone)
        }
        #expect(requests.isEmpty)
        do {
            try await access.authorize(options, allowRequests: true)
            Issue.record("Camera decline did not stop setup")
        } catch let permission as CapturePermission {
            #expect(permission == .camera)
        }
        #expect(requests == [.audio, .video])
    }

    @Test func blockedOptionsDoNotPromptAgainAndCanBeTurnedOff() async throws {
        for blocked in CapturePermission.allCases {
            let access = CaptureAuthorization(status: { permission in
                permission == blocked ? .denied : .authorized
            }, request: { _ in
                Issue.record("Denied or authorized sources must not be requested again")
                return false
            })
            do {
                try await access.authorize(RecordingOptions(shortcuts: true, microphone: true, camera: true),
                                           allowRequests: true)
                Issue.record("Setup continued despite a denied permission")
            } catch let permission as CapturePermission {
                #expect(permission == blocked)
            }
            if blocked != .screen { try await access.authorize(RecordingOptions(), allowRequests: true) }
        }
    }

    @Test func cancellationWhileRequestingMicrophonePreventsCameraPrompt() async throws {
        var requests = [AVMediaType]()
        let access = CaptureAuthorization(status: { $0 == .screen ? .authorized : .notDetermined },
                                          request: { media in
            requests.append(media)
            withUnsafeCurrentTask { $0?.cancel() }
            return true
        })
        let task = Task {
            try await access.authorize(RecordingOptions(microphone: true, camera: true), allowRequests: true)
        }
        do {
            try await task.value
            Issue.record("Cancelled authorization unexpectedly finished")
        } catch is CancellationError {}
        #expect(requests == [.audio])
    }
}
