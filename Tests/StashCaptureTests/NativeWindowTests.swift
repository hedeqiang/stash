import AppKit
import AVFoundation
import ScreenCaptureKit
import Testing
@testable import StashCapture

/// Explicit opt-in. Capture only this process's test window, even when it is
/// behind another app. Never fall back to display capture or request access.
@MainActor
struct NativeWindowTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["STASH_NATIVE_WINDOW"] == "1"))
    func singleWindowPauseAndResume() async throws {
        guard #available(macOS 15.2, *) else {
            Issue.record("Verifying a single included window requires macOS 15.2 or later.")
            return
        }
        try #require(CGPreflightScreenCaptureAccess(), "The test runner needs existing screen capture access.")
        let app = NSApplication.shared
        let prior = app.activationPolicy()
        if prior != .prohibited { app.setActivationPolicy(.prohibited) }
        defer { if prior != .prohibited { app.setActivationPolicy(prior) } }
        guard !app.isActive, app.activationPolicy() == .prohibited else {
            Issue.record("Run only in an inactive, dedicated test process.")
            return
        }
        let screen = try #require(NSScreen.main)
        let bounds = screen.visibleFrame
        let frame = NSRect(x: bounds.maxX - 336, y: bounds.minY + 10, width: 320, height: 180)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.orderOut(nil); panel.close() }
        panel.animationBehavior = .none
        panel.level = .normal
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.transient, .ignoresCycle]
        panel.isOpaque = true
        let marker = WindowMarker(frame: NSRect(origin: .zero, size: frame.size))
        panel.contentView = marker
        panel.orderBack(nil)
        panel.display()
        CATransaction.flush()
        try await Task.sleep(for: .milliseconds(380))
        try #require(panel.windowNumber > 0 && panel.frame == frame && !panel.isKeyWindow)
        let id = CGWindowID(panel.windowNumber)
        func matches(_ window: SCWindow) -> Bool {
            window.windowID == id && window.owningApplication?.processID == getpid()
        }
        let content = try await SCShareableContent.currentProcess
        let owned = content.windows.filter(matches)
        try #require(owned.count == 1)
        let window = try #require(owned.first)
        let display = try #require(content.displays.first { $0.displayID == screen.displayID })
        let source = CaptureSource(display: display, window: window)
        let filter = source.filter()
        try #require(filter.style == .window && filter.includedWindows.count == 1)
        try #require(filter.includedWindows.allSatisfy(matches))
        try #require(panel.windowNumber == Int(id) && window.frame.size == frame.size && !app.isActive)

        let options = RecordingOptions(mode: .window, fps: 30, cursor: false, clicks: false, shortcuts: false,
                                       microphone: false, systemAudio: false, camera: false)
        let recording = try await LiveRecording(source: source, content: content, options: options) { error in
            Issue.record("Recording interrupted: \(error)")
        }
        let movie: RecordedMovie
        do {
            try await recording.start()
            for phase in WindowMarker.Phase.allCases {
                if phase == .excluded {
                    recording.pause(true)
                    try await Task.sleep(for: .milliseconds(100))
                }
                marker.show(phase, step: 0)
                if phase == .excluded {
                    // A passing movie must not be the result of a missing red fixture.
                    try await Task.sleep(for: .milliseconds(150))
                    let image = try await source.snapshot(cursor: false)
                    let bitmap = NSBitmapImageRep(cgImage: image)
                    let center = try #require(bitmap.colorAt(x: image.width / 2, y: image.height / 2)?.usingColorSpace(.sRGB))
                    // Display profiles map system red to different sRGB values. Require a
                    // bright red dominant channel, as in the decoded frame checks below.
                    try #require(center.redComponent > 0.7 &&
                                 center.redComponent > max(center.greenComponent, center.blueComponent) + 0.45)
                }
                if phase == .after {
                    // Stop showing the excluded frame before resuming the stream.
                    try await Task.sleep(for: .milliseconds(150))
                    recording.pause(false)
                }
                for step in 1...(phase == .excluded ? 24 : 52) {
                    marker.show(phase, step: step)
                    try await Task.sleep(for: .milliseconds(33))
                    try #require(panel.windowNumber == Int(id) && !panel.isKeyWindow)
                }
            }
            movie = try await recording.finish()
        } catch {
            recording.cancel()
            throw error
        }
        defer { try? FileManager.default.removeItem(at: movie.file) }
        panel.orderOut(nil)
        #expect(movie.warning == nil)
        try await verifyFrames(movie)
    }

    private func verifyFrames(_ movie: RecordedMovie) async throws {
        let asset = AVURLAsset(url: movie.file)
        let videos = try await asset.loadTracks(withMediaType: .video)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        try #require(videos.count == 1 && audio.isEmpty)
        let video = try #require(videos.first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: video, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        reader.add(output)
        try #require(reader.startReading())
        var before = 0, after = 0
        var previous = CMTime.negativeInfinity
        while let sample = output.copyNextSampleBuffer() {
            try #require(sample.presentationTimeStamp > previous)
            previous = sample.presentationTimeStamp
            let pixel = try #require(sample.imageBuffer)
            try #require(CVPixelBufferLockBaseAddress(pixel, .readOnly) == kCVReturnSuccess)
            defer { CVPixelBufferUnlockBaseAddress(pixel, .readOnly) }
            let bytes = try #require(CVPixelBufferGetBaseAddress(pixel)).assumingMemoryBound(to: UInt8.self)
            let offset = (CVPixelBufferGetHeight(pixel) / 2) * CVPixelBufferGetBytesPerRow(pixel)
                        + (CVPixelBufferGetWidth(pixel) / 2) * 4
            let b = Int(bytes[offset]), g = Int(bytes[offset + 1]), r = Int(bytes[offset + 2])
            // Compression can shift channels a little. Only the dominant color matters.
            if b > max(r, g) + 25 {
                try #require(after == 0, "Pre-pause frame appeared after resuming.")
                before += 1
            } else if g > max(r, b) + 25 {
                after += 1
            } else {
                Issue.record("Paused or unexpected frame in recording at \(previous.seconds) seconds.")
                return
            }
        }
        #expect(reader.status == .completed)
        #expect(before >= 10 && after >= 10)
        #expect(before + after == movie.quality.outputFrames)
        let duration = try await asset.load(.duration)
        print("Test window · before \(before), after \(after), received \(movie.quality.screen.received), duration \(duration.seconds) s")
    }
}

@MainActor private final class WindowMarker: NSView {
    enum Phase: CaseIterable { case before, excluded, after }
    private var phase = Phase.before
    private var progress = 0
    override var isOpaque: Bool { true }

    func show(_ next: Phase, step: Int) {
        phase = next
        progress = (step * 7) % 320
        needsDisplay = true
        window?.display()
        CATransaction.flush()
    }

    override func draw(_ dirtyRect: NSRect) {
        let color: NSColor = switch phase {
        case .before: .blue
        case .excluded: .red
        case .after: .green
        }
        color.setFill()
        bounds.fill()
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: progress, height: 12).fill()
    }
}
