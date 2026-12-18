import AVFoundation
import AppKit
import SwiftUI
@testable import StashCapture
@testable import StashEditor
@testable import StashTranslation

// All views are rendered offscreen. Nothing is read from the system pasteboard,
// the desktop, user preferences, model endpoints or an Apple language pack.
@MainActor private final class ExampleTranslator: TranslationEngine {
    private var receive: (@MainActor (String) -> Void)?
    private var completion: CheckedContinuation<Void, Never>?

    func translate(_ request: TranslationRequest, receive: @escaping @MainActor (String) -> Void) async throws {
        self.receive = receive
        await withCheckedContinuation { completion = $0 }
    }

    func emit(_ text: String, final: Bool = false) {
        receive?(text)
        if final {
            completion?.resume()
            completion = nil
            receive = nil
        }
    }
}

@main @MainActor enum Demo {
    static let files = FileManager.default
    static let media = URL(fileURLWithPath: "Docs/Media", isDirectory: true)
    static let canvas = CGRect(x: 0, y: 0, width: 1600, height: 900)
    static let fps: Int32 = 24
    static let seconds = 4
    static let ink = NSColor(srgbRed: 0.10, green: 0.11, blue: 0.14, alpha: 1)
    static let orange = NSColor(srgbRed: 0.79, green: 0.26, blue: 0.07, alpha: 1)
    static var images = [String: NSImage]()

    static func main() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        try files.createDirectory(at: media, withIntermediateDirectories: true)
        for name in ["Shelf", "Library"] {
            let file = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(name + ".png")
            try Data(contentsOf: file).write(to: media.appendingPathComponent(name + ".png"), options: .atomic)
            images[name] = NSImage(contentsOf: file)
        }
        images["logo"] = NSImage(contentsOfFile: "Resources/Stash.icns")
        try await nativeViews()
        let video = media.appendingPathComponent("Stash.mp4")
        let output = files.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        defer { try? files.removeItem(at: output) }
        try await encode(output)
        let asset = AVURLAsset(url: output)
        let duration = try await asset.load(.duration)
        precondition(abs(duration.seconds - Double(seconds * 6)) < 0.05)
        try Data(contentsOf: output).write(to: video, options: .atomic)
        print("Rendered \(duration.seconds) seconds, 1600 × 900. Synthetic release assets in Docs/Media.")
    }

    static func nativeViews() async throws {
        let domain = "Stash.Media." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let preferences = TranslationPreferences(defaults: defaults)
        let example = ExampleTranslator()
        preferences.plugins = [TranslationPlugin(id: "demo", name: "Demo", privacyNotice: "Local sample", engine: example)]
        preferences.options.enabledPlugins = ["demo"]
        preferences.options.provider = "demo"
        preferences.options.ask = false
        let workspace = TranslationWorkspace(preferences: preferences,
            text: "Offline edits now merge automatically when you reconnect. If two people edit the same line, the newer edit wins and the older one is kept in version history.",
            isSelection: true, onSave: { _, _ in })
        workspace.request()
        let card = TranslationCard(workspace: workspace, copy: { _ in }, paste: { _ in }, manage: nil, close: {})
            .background(Color(nsColor: .windowBackgroundColor))
        try await capture("reading", 620, 306, card)
        example.emit("重新联网后，离线编辑会自动合并。")
        try await capture("partial", 620, 306, card)
        example.emit("如果两个人修改了同一行，以较新的修改为准，较早的修改会保留在版本历史中。", final: true)
        try await capture("Translation", 620, 306, card, save: true)
        precondition(workspace.result.complete)

        // Match the graph in InterfaceTests and anchor the callout to its peak.
        let source = NSImage(size: NSSize(width: 960, height: 540), flipped: true) { bounds in
            NSColor.white.setFill()
            bounds.fill()
            label("Weekly active users", 42, 39, 32, .bold)
            for (i, h) in [120, 210, 166, 265, 372, 294].enumerated() {
                NSColor(srgbRed: 0.93, green: 0.38, blue: 0.16, alpha: i == 4 ? 1 : 0.45).setFill()
                NSRect(x: 42 + 150 * i, y: 508 - h, width: 125, height: h).fill()
            }
            return true
        }
        images["chart"] = source
        let chart = source.cgImage(forProposedRect: nil, context: nil, hints: nil)!
        let scale = CGFloat(chart.width) / 960
        var state = Markup(backdrop: Backdrop(paper: Ink.papers[0], padding: 42 * scale, radius: 10 * scale, shadow: .soft))
        func add(_ tool: Tool, _ x: CGFloat, _ y: CGFloat, _ x2: CGFloat, _ y2: CGFloat, _ text: String = "") {
            state.put(Layer(tool: tool, points: [CGPoint(x: scale * x, y: scale * y), CGPoint(x: scale * x2, y: scale * y2)],
                            width: 4 * scale, label: text))
        }
        add(.rectangle, 631, 124, 778, 520)
        add(.arrow, 477, 154, 604, 182)
        add(.counter, 752, 100, 798, 146, "1")
        add(.text, 246, 118, 455, 166, "Peak activity")
        for count in 0...4 {
            var stage = state
            stage.layers = Array(state.layers.prefix(count))
            let editor = EditingSession(image: chart, markup: stage, onSave: { _, _ in })
            try await capture(count == 4 ? "Editor" : "step" + String(count),
                              1180, 760, EditorView(session: editor).ignoresSafeArea(), save: count == 4)
        }

        if let setup = NSImage(contentsOfFile: "tmp/StashCaptureMovie/setup.png"),
           let tool = NSImage(contentsOfFile: "tmp/StashCaptureMovie/capture.png") {
            images["record"] = setup
            images["tool"] = tool
        } else {
            let session = RecordingSession()
            try await capture("record", 460, 316, RecordingSetup(session: session).padding(10)
                .background(Color(red: 0.08, green: 0.084, blue: 0.1)).tint(.captureAccent))
            let picker = CapturePicker(mode: .window, cursor: false, shadow: true)
            picker.record = {}
            try await capture("tool", 600, 64, CaptureTools(picker: picker, capture: {}))
        }
    }

    static func capture<V: View>(_ name: String, _ width: Int, _ height: Int, _ content: V, save: Bool = false) async throws {
        let frame = NSRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = .clear
        let host = NSHostingView(rootView: content)
        host.sizingOptions = []
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        host.layoutSubtreeIfNeeded()
        precondition(!window.isVisible)
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: rep)
        images[name] = NSImage(cgImage: rep.cgImage!, size: frame.size)
        if save {
            let png = rep.representation(using: .png, properties: [:])!
            try png.write(to: media.appendingPathComponent(name + ".png"), options: .atomic)
        }
    }

    static func encode(_ output: URL) async throws {
        let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 1600, AVVideoHeightKey: 900,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 1_100_000, AVVideoMaxKeyFrameIntervalKey: 48,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
            ]
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let adapter = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 1600, kCVPixelBufferHeightKey as String: 900
        ])
        writer.add(input)
        writer.shouldOptimizeForNetworkUse = true
        guard writer.startWriting() else { throw writer.error! }
        writer.startSession(atSourceTime: .zero)
        for index in 0..<(seconds * 6 * Int(fps)) {
            while !input.isReadyForMoreMediaData {
                if let error = writer.error { throw error }
                try await Task.sleep(for: .milliseconds(5))
            }
            try autoreleasepool {
                var raw: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, adapter.pixelBufferPool!, &raw)
                let buffer = raw!
                CVPixelBufferLockBaseAddress(buffer, [])
                let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: 1600, height: 900,
                    bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
                context.translateBy(x: 0, y: 900)
                context.scaleBy(x: 1, y: -1)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
                draw(time: CGFloat(index) / CGFloat(fps))
                NSGraphicsContext.restoreGraphicsState()
                CVPixelBufferUnlockBaseAddress(buffer, [])
                guard adapter.append(buffer, withPresentationTime: CMTime(value: Int64(index), timescale: fps)) else {
                    throw writer.error ?? CocoaError(.fileWriteUnknown)
                }
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        if let error = writer.error { throw error }
    }

    static func label(_ text: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat,
                      _ weight: NSFont.Weight = .medium, color: NSColor? = nil) {
        (text as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: [
            .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color ?? ink
        ])
    }

    static func panel(_ name: String, x: CGFloat, y: CGFloat, width: CGFloat, radius: CGFloat = 18) {
        let image = images[name]!
        let rect = NSRect(x: x.rounded(), y: y.rounded(), width: width, height: width * image.size.height / image.size.width)
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        NSGraphicsContext.saveGraphicsState()
        if radius > 0 {
            let shadow = NSShadow()
            shadow.shadowBlurRadius = 30
            shadow.shadowOffset = NSSize(width: 0, height: -12)
            shadow.shadowColor = ink.withAlphaComponent(0.2)
            shadow.set()
            ink.setFill()
            path.fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
    }

    static func ease(_ t: CGFloat) -> CGFloat {
        let x = min(1, max(0, t))
        return x * x * (3 - 2 * x)
    }

    static func draw(time: CGFloat) {
        let index = Int(time) / seconds
        let t = time - CGFloat(index * seconds)
        let incoming = 1 - ease(t / 0.42)
        NSColor(srgbRed: 0.966, green: 0.958, blue: 0.947, alpha: 1).setFill()
        canvas.fill()
        panel("logo", x: 62, y: 42, width: 72, radius: 0)
        label("Stash", 143, 56, 34, .bold)
        label("macOS", 260, 67, 21, color: ink.withAlphaComponent(0.65))
        for chapter in 0..<6 {
            let bar = NSRect(x: 1176 + chapter * 63, y: 74, width: 51, height: 5)
            (chapter <= index ? orange : ink.withAlphaComponent(0.15)).setFill()
            NSBezierPath(roundedRect: bar, xRadius: 2.5, yRadius: 2.5).fill()
        }
        let title = ["截图、剪贴板和翻译，都在 Shelf。", "截下图表\n录下操作", "标出峰值", "划词翻译", "用文字找图", "回到原应用，按回车粘贴。"][index]
        let subtitle = ["⇧⌘V  呼出最近的图片、文字和录屏", "⇧⌘5  窗口截图\n⇧⌘7  开始录屏", "⌘E  打开标注\n⌘S  保存到 Shelf", "⌥D  翻译选中文字\nReturn  替换原文", "⌥⌘L  打开资料库\n搜索截图中的文字", "⇧⌘V  →  Return"][index]
        if index == 0 || index == 5 {
            label(title, 80, 184 + incoming * 15, 66, .bold)
            label(subtitle, 84, 295, 34, .semibold, color: orange)
            panel("Shelf", x: 76, y: 408 + incoming * 12, width: 1448)
        } else {
            label(title, 76, 304 + incoming * 15, 62, .bold)
            label(subtitle, 81, index == 1 ? 524 : 433, 29, color: orange)
            switch index {
            case 1:
                panel("chart", x: 587, y: 184, width: 894)
                let enter = ease((t - 1.65) / 0.45)
                if enter == 0 {
                    panel("tool", x: 656, y: 638, width: 760)
                } else {
                    panel("record", x: 714, y: 281 + 650 * (1 - enter), width: 645)
                }
            case 2:
                let step = Int(t / 0.57)
                panel(step < 4 ? "step" + String(step) : "Editor", x: 467, y: 150 + incoming * 30, width: 1060)
            case 3:
                let state = t < 0.7 ? "reading" : t < 1.46 ? "partial" : "Translation"
                panel(state, x: 509, y: 229 + incoming * 48, width: 985)
            default:
                panel("Library", x: 466, y: 165 + incoming * 30, width: 1061)
                if t > 0.6 {
                    let rect = t < 1.9 ? NSRect(x: 927, y: 172, width: 280, height: 39)
                        : NSRect(x: 1290, y: 510, width: 224, height: 96)
                    let border = NSBezierPath(roundedRect: rect, xRadius: 12, yRadius: 12)
                    border.lineWidth = 3
                    NSColor.systemOrange.setStroke()
                    border.stroke()
                }
            }
        }
        label(index == 5 ? "github.com/hedeqiang/stash" : "示例数据", 80, 836, 19, .medium, color: ink.withAlphaComponent(0.62))
        orange.setFill()
        if index > 0 && t < 0.26 {
            let left = 1600 * ease(t / 0.26)
            NSRect(x: left, y: 0, width: 1600 - left, height: 900).fill()
        } else if index != 5 {
            NSRect(x: 0, y: 0, width: 1600 * ease((t - 3.74) / 0.26), height: 900).fill()
        }
    }
}
