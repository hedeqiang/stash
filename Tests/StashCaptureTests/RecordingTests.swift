import AppKit
import AVFoundation
import ScreenCaptureKit
import Testing
@testable import StashCapture

struct RecordingTests {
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

    @Test func movieRoundTripAndTrim() async throws {
        let encoder = try MovieEncoder(size: .init(width: 320, height: 180), options: .init()) { error in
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
        let file = try await encoder.finish(at: .init(value: 101, timescale: 1))
        let movie = try await MovieExporter(file: file)
        #expect(abs(movie.duration - 1) < 0.05)
        #expect(movie.size == .init(width: 320, height: 180))
        let mp4 = try await movie.export(.mp4, start: 0.2, end: 0.8)
        defer { try? FileManager.default.removeItem(at: mp4) }
        let trimmed = try await MovieExporter(file: mp4)
        #expect(abs(trimmed.duration - 0.6) < 0.05)
        let gif = try await movie.export(.gif, start: 0.1, end: 0.9)
        defer { try? FileManager.default.removeItem(at: gif) }
        let images = try #require(CGImageSourceCreateWithURL(gif as CFURL, nil))
        #expect(CGImageSourceGetCount(images) == 8)
        let first = try #require(CGImageSourceCreateImageAtIndex(images, 0, nil))
        let last = try #require(CGImageSourceCreateImageAtIndex(images, 7, nil))
        #expect(try isRed(first))
        #expect(try !isRed(last))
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
        let file = try await encoder.finish(at: epoch + CMTime(value: 1, timescale: 1))
        let movie = try await MovieExporter(file: file)
        #expect(movie.audioCount == 2)
        let mixed = try await movie.export(.mp4, start: 0, end: movie.duration)
        defer { try? FileManager.default.removeItem(at: mixed) }
        let output = try await MovieExporter(file: mixed)
        #expect(output.audioCount == 1)
        #expect(abs(output.duration - 1) < 0.05)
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

    private func pixelBuffer(red: Bool) throws -> CVPixelBuffer {
        var created: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, 320, 180, kCVPixelFormatType_32BGRA,
                                         [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &created)
        #expect(status == kCVReturnSuccess)
        let buffer = try #require(created)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let data = try #require(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt32.self)
        data.initialize(repeating: red ? 0xFFFF0000 : 0xFF0000FF, count: CVPixelBufferGetBytesPerRow(buffer) * 180 / 4)
        return buffer
    }
}
