import AppKit
import AVFoundation

// Only test-rendered PNGs and the bundled icon are used. Every screen is a real
// app view with synthetic content, including the local translation example.
private enum DemoError: Error, CustomStringConvertible {
    case invalid(String)
    var description: String {
        switch self { case .invalid(let message): return message }
    }
}

@main @MainActor private enum Demo {
    static let files = FileManager.default
    static let canvas = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    static let fps: Int32 = 30
    static let duration = 30
    static let ink = color(0x242825)
    static let secondary = color(0x59625D)
    static let accent = color(0x455F51)
    static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    enum Layout { case shelf, wide, side, end }
    struct Scene {
        let start: CGFloat
        let layout: Layout
        let name, title, detail, key: String
        init(_ at: CGFloat, _ layout: Layout, _ name: String, _ title: String, _ detail: String = "", _ key: String = "") {
            start = at
            self.layout = layout
            self.name = name
            self.title = title
            self.detail = detail
            self.key = key
        }
    }

    static let chapters = ["剪贴板", "资料库", "截图", "标注", "录屏", "翻译", "隐私"]
    static let scenes: [Scene] = [
        Scene(0, .shelf, "Shelf-zh", "找回刚才复制的内容", "打开 Shelf，搜索文字、截图和链接", "⇧⌘V"),
        Scene(2.2, .shelf, "Shelf-Queue-zh", "按顺序，逐条粘贴", "打开队列，依次点选卡片，再用快捷键粘贴队首", "⌥⌘V"),
        Scene(4, .wide, "Library-zh-Light", "在资料库按日期浏览", "", "⌥⌘L"),
        Scene(6, .wide, "Library-Multi-Wide-zh", "多选条目，一起加入队列", "", "Return"),
        Scene(8, .side, "Region-zh", "框选一块屏幕", "用方向键微调选区\n按 Return 完成截图", "⇧⌘4"),
        Scene(10.1, .side, "QuickActions-zh", "截好就能用", "从快捷面板复制、标注或取字\n也可以把图片拖到其他应用"),
        Scene(12, .wide, "Editor-Selected-zh", "用箭头和编号标出重点", "", "⌘E"),
        Scene(14, .wide, "Editor-Text-zh", "补上说明，存回 Shelf", "", "⌘S"),
        Scene(16, .side, "Setup-zh", "录一段操作", "选择录制范围和声音来源\n按需显示点击和快捷键", "⇧⌘7"),
        Scene(18, .side, "Recording-Active-zh", "录下操作细节", "录制中可以随时暂停\n完成后裁剪并导出"),
        Scene(19.2, .side, "Recording-Paused-zh", "录下操作细节", "录制中可以随时暂停\n完成后裁剪并导出"),
        Scene(20, .side, "TranslationZh", "选中文字翻译", "对照原文，复制译文\n或直接替换选中的文字", "⌥D"),
        Scene(22.15, .side, "TranslationCompareZh", "并排比较译文", "在「对比译文」中选择另一个服务\n对照两份翻译结果"),
        Scene(24, .side, "Menu-Skip-zh", "跳过下一次复制", "复制敏感内容前按下快捷键\n仍可正常粘贴", "⌥⌘I"),
        Scene(26, .side, "Settings-privacy-Codes-zh", "忽略疑似验证码", "在「设置 → 隐私」中手动开启\n默认关闭，也可能跳过普通数字"),
        Scene(28, .end, "", "Stash")
    ]

    static func main() async {
        do {
            guard CommandLine.arguments.count == 3 else {
                throw DemoError.invalid("Expected a snapshots folder and a media folder.")
            }
            _ = NSApplication.shared
            NSApp.setActivationPolicy(.prohibited)
            let source = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            let media = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
            try await render(source: source, media: media)
        } catch {
            FileHandle.standardError.write(Data("Demo failed: \(error)\n".utf8))
            exit(1)
        }
    }

    static func render(source: URL, media: URL) async throws {
        guard let logo = NSImage(contentsOfFile: "Resources/Stash.icns") else {
            throw DemoError.invalid("Missing Resources/Stash.icns")
        }
        let frames = try scenes.map { scene in
            try autoreleasepool {
                let url = source.appendingPathComponent(scene.name + ".png")
                let view = scene.layout == .end ? nil : NSImage(contentsOf: url)
                guard scene.layout == .end || view?.isValid == true else {
                    throw DemoError.invalid("Missing native snapshot at \(url.path)")
                }
                return try raster(canvas.size) { compose(scene, logo: logo, view: view) }
            }
        }
        let temporary = files.temporaryDirectory.appendingPathComponent("Stash-\(UUID().uuidString).mp4")
        defer { try? files.removeItem(at: temporary) }
        try await encode(temporary, frames: frames)
        let asset = AVURLAsset(url: temporary)
        let time = try await asset.load(.duration)
        guard abs(time.seconds - Double(duration)) < 0.005,
              let track = try await asset.loadTracks(withMediaType: .video).first,
              try await track.load(.naturalSize) == canvas.size else {
            throw DemoError.invalid("Unexpected encoded duration or frame size")
        }
        try files.createDirectory(at: media, withIntermediateDirectories: true)
        let output = media.appendingPathComponent("Stash.mp4")
        try Data(contentsOf: temporary).write(to: output, options: .atomic)
        print("Rendered \(time.seconds) s at 1920 × 1080, \(fps) fps. \(output.path)")
    }

    static func color(_ hex: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: 1)
    }

    static func stamp(_ context: CGContext, _ draw: () -> Void) {
        context.saveGState()
        NSGraphicsContext.saveGraphicsState()
        defer {
            NSGraphicsContext.restoreGraphicsState()
            context.restoreGState()
        }
        context.translateBy(x: 0, y: CGFloat(context.height))
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .high
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        draw()
    }

    static func raster(_ size: CGSize, draw: () -> Void) throws -> CGImage {
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height),
            bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw DemoError.invalid("Unable to allocate a graphics surface") }
        stamp(context, draw)
        guard let image = context.makeImage() else { throw DemoError.invalid("Failed to rasterize panel") }
        return image
    }

    static func text(_ value: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat,
                     _ weight: NSFont.Weight, _ color: NSColor, centered: Bool = false) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color
        ]
        let width = (value as NSString).size(withAttributes: attrs).width
        let origin = CGPoint(x: centered ? (x - width / 2).rounded() : x, y: y)
        (value as NSString).draw(at: origin, withAttributes: attrs)
    }

    static func key(_ value: String, _ x: CGFloat, _ y: CGFloat) {
        guard !value.isEmpty else { return }
        let box = NSRect(x: x, y: y, width: 162, height: 66)
        accent.setFill()
        NSBezierPath(roundedRect: box, xRadius: 15, yRadius: 15).fill()
        text(value, box.midX, y + 12, 34, .medium, color(0xFFFFFF), centered: true)
    }

    static func panel(_ view: NSImage, in area: CGRect, radius: CGFloat = 22) {
        let scale = min(area.width / view.size.width, area.height / view.size.height)
        let w = (view.size.width * scale).rounded(), h = (view.size.height * scale).rounded()
        let rect = CGRect(x: (area.midX - w / 2).rounded(), y: (area.midY - h / 2).rounded(), width: w, height: h)
        let outline = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = color(0x25342D).withAlphaComponent(0.23)
        shadow.shadowBlurRadius = 38
        shadow.shadowOffset = NSSize(width: 0, height: -16)
        shadow.set()
        color(0xF7F7F4).setFill()
        outline.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.saveGraphicsState()
        outline.addClip()
        view.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
    }

    static func compose(_ scene: Scene, logo: NSImage, view: NSImage?) {
        NSGradient(starting: color(0xF8F8F3), ending: color(0xDDE6DE))?.draw(in: canvas, angle: 70)
        if scene.layout == .end {
            logo.draw(in: NSRect(x: 822, y: 245, width: 276, height: 276))
            text("Stash", 960, 534, 92, .bold, ink, centered: true)
            text("github.com/hedeqiang/stash", 960, 692, 36, .medium, accent, centered: true)
            return
        }
        logo.draw(in: NSRect(x: 82, y: 49, width: 78, height: 78))
        text("Stash", 171, 62, 42, .bold, ink)
        guard let view else { return }
        switch scene.layout {
        case .shelf:
            text(scene.title, 960, 191, 70, .semibold, ink, centered: true)
            key(scene.key, 1669, 53)
            panel(view, in: CGRect(x: 90, y: 342, width: 1740, height: 436))
            text(scene.detail, 960, 841, 33, .medium, secondary, centered: true)
        case .wide:
            text(scene.title, 960, 51, 50, .semibold, ink, centered: true)
            key(scene.key, 1669, 53)
            panel(view, in: CGRect(x: 100, y: 161, width: 1720, height: 786))
        case .side:
            let chapter = Int(scene.start / 4)
            text("0\(chapter + 1)    /    \(chapters[chapter])", 110, 314, 28, .medium, accent)
            text(scene.title, 106, 377, 65, .semibold, ink)
            for (i, line) in scene.detail.split(separator: "\n").enumerated() {
                text(String(line), 110, 510 + CGFloat(i * 52), 33, .regular, secondary)
            }
            key(scene.key, 110, 675)
            let small = scene.name == "QuickActions-zh" || scene.name == "Setup-zh"
            let width: CGFloat = small ? 820 : 1110
            let area = NSRect(x: 1270 - width / 2, y: 99, width: width, height: 854)
            panel(view, in: area, radius: small ? 37 : 24)
        case .end: break
        }
        text("macOS   ·   示例数据", 91, 999, 22, .medium, secondary)
        text("github.com/hedeqiang/stash", 1518, 999, 22, .medium, secondary)
        for (i, title) in chapters.enumerated() {
            let x = CGFloat(492 + i * 136)
            let current = Int(scene.start / 4) == i
            text(title, x + 59, 1009, 21, current ? .semibold : .regular, current ? accent : secondary, centered: true)
            secondary.withAlphaComponent(0.17).setFill()
            NSRect(x: x, y: 992, width: 118, height: 5).fill()
        }
    }

    // Only blend between adjacent states. Static shots retain the original glyph shapes.
    static func draw(_ context: CGContext, time: CGFloat, frames: [CGImage]) {
        let index = scenes.lastIndex { $0.start <= time } ?? 0
        context.draw(frames[index], in: canvas)
        if index + 1 < scenes.count {
            let next = scenes[index + 1]
            let blend: CGFloat = scenes[index].layout == next.layout ? 0.14 : 0.26
            let t = max(0, 1 - (next.start - time) / blend)
            if t > 0 {
                context.saveGState()
                context.setAlpha(t * t * (3 - 2 * t))
                context.draw(frames[index + 1], in: canvas)
                context.restoreGState()
            }
        }
        guard time < 28 else { return }
        context.setFillColor(accent.withAlphaComponent(min(1, (28 - time) / 0.26)).cgColor)
        for i in chapters.indices {
            let progress = min(1, max(0, time / 4 - CGFloat(i)))
            context.fill(CGRect(x: 492 + CGFloat(i * 136), y: 83, width: 118 * progress, height: 5))
        }
    }

    static func encode(_ output: URL, frames: [CGImage]) async throws {
        let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(canvas.width), AVVideoHeightKey: Int(canvas.height),
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 2_600_000,
                AVVideoMaxKeyFrameIntervalKey: Int(fps) * 2,
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
            ]
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let adapter = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(canvas.width),
            kCVPixelBufferHeightKey as String: Int(canvas.height)
        ])
        guard writer.canAdd(input) else { throw DemoError.invalid("H.264 encoder unavailable") }
        writer.add(input)
        writer.shouldOptimizeForNetworkUse = true
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        guard let pool = adapter.pixelBufferPool else { throw DemoError.invalid("Missing pixel buffer pool") }
        for index in 0..<(duration * Int(fps)) {
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
                try await Task.sleep(for: .milliseconds(5))
            }
            try autoreleasepool {
                var raw: CVPixelBuffer?
                guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &raw) == kCVReturnSuccess, let buffer = raw,
                      CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else {
                    throw DemoError.invalid("Unable to reserve video frame \(index)")
                }
                do {
                    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
                    guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer),
                        width: Int(canvas.width), height: Int(canvas.height),
                        bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                        space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
                    else { throw DemoError.invalid("Could not draw frame \(index)") }
                    draw(context, time: CGFloat(index) / CGFloat(fps), frames: frames)
                }
                let time = CMTime(value: Int64(index), timescale: fps)
                guard adapter.append(buffer, withPresentationTime: time) else {
                    throw writer.error ?? CocoaError(.fileWriteUnknown)
                }
            }
        }
        writer.endSession(atSourceTime: CMTime(value: Int64(duration), timescale: 1))
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }
}
