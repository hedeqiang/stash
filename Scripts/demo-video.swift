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

private struct Scene {
    let name: String
    let title: String
    let shortcut: String
    let width: CGFloat
    let radius: CGFloat
    let start: CGFloat

    init(_ name: String, _ title: String, _ shortcut: String, width: CGFloat,
         radius: CGFloat = 20, start: CGFloat) {
        self.name = name
        self.title = title
        self.shortcut = shortcut
        self.width = width
        self.radius = radius
        self.start = start
    }
}

@main @MainActor private enum Demo {
    static let files = FileManager.default
    static let canvas = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    static let fps: Int32 = 30
    static let duration = 24
    static let chapters = ["Shelf", "截图", "录屏", "标注", "翻译", "资料库"]
    static let published = ["Shelf", "Editor", "Translation", "Library"]
    static let scenes = [
        Scene("Shelf", "在 Shelf 找回最近复制的内容", "⇧⌘V", width: 1736, start: 0),
        Scene("Shelf-Queue", "排好顺序，逐条粘贴", "⌥⌘V", width: 1500, start: 2.1),
        Scene("Capture", "框选要截取的区域", "⇧⌘4", width: 1344, start: 4),
        Scene("Recording", "录下操作和按键", "⇧⌘7", width: 1344, start: 8),
        Scene("Editor", "标出操作步骤，模糊敏感信息", "⌘E", width: 1380, start: 12),
        Scene("Translation", "选中文字，查看译文", "⌥D", width: 1240, radius: 37, start: 16),
        Scene("TranslationCompare", "并排比较两种译文", "⌥D", width: 1520, radius: 45, start: 18.1),
        Scene("Library", "用截图中的文字搜索资料库", "⌥⌘L", width: 1380, start: 20),
        Scene("Link-Library", "查看网页封面，按需刷新预览", "⌘R", width: 1380, start: 22.1)
    ]
    static let accent = color(0xD45823)
    static let ink = color(0x131418)
    static let secondary = color(0x575D67)
    static let space = CGColorSpace(name: CGColorSpace.sRGB)!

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
        var originals: [String: Data] = [:]
        var panels = [Panel]()
        for scene in scenes {
            let url = source.appendingPathComponent(scene.name + ".png")
            if !files.fileExists(atPath: url.path),
               ["Shelf-Queue", "TranslationCompare", "Link-Library"].contains(scene.name) { continue }
            guard let bytes = try? Data(contentsOf: url), let image = NSImage(data: bytes),
                  image.isValid, image.size.width > 0, image.size.height > 0 else {
                throw DemoError.invalid("Missing or unreadable native snapshot at \(url.path)")
            }
            if published.contains(scene.name) { originals[scene.name] = bytes }
            panels.append(try panel(scene, image: image))
        }

        let wallpaper = try background(logo: logo)
        let temporary = files.temporaryDirectory.appendingPathComponent("Stash-\(UUID().uuidString).mp4")
        defer { try? files.removeItem(at: temporary) }
        try await encode(temporary, wallpaper: wallpaper, panels: panels)
        let asset = AVURLAsset(url: temporary)
        let time = try await asset.load(.duration)
        guard abs(time.seconds - Double(duration)) < 0.005,
              let track = try await asset.loadTracks(withMediaType: .video).first,
              try await track.load(.naturalSize) == canvas.size else {
            throw DemoError.invalid("Unexpected encoded duration or frame size")
        }

        try files.createDirectory(at: media, withIntermediateDirectories: true)
        for (name, data) in originals {
            let destination = media.appendingPathComponent(name + ".png")
            // Never rasterize the view again or change the PNG's color space, scale or metadata.
            if (try? Data(contentsOf: destination)) != data {
                try data.write(to: destination, options: .atomic)
            }
        }
        let output = media.appendingPathComponent("Stash.mp4")
        try Data(contentsOf: temporary).write(to: output, options: .atomic)
        print("Rendered \(time.seconds) s at 1920 × 1080, \(fps) fps, using \(panels.count) native views. \(output.path)")
    }

    struct Panel {
        let scene: Scene
        let image: CGImage
        let frame: CGRect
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

    static func panel(_ scene: Scene, image: NSImage) throws -> Panel {
        let ratio = image.size.width / image.size.height
        let width = min(scene.width, 848 * ratio).rounded()
        let height = (width / ratio).rounded()
        let bounds = CGRect(x: 68, y: 48, width: width, height: height)
        let size = CGSize(width: width + 136, height: height + 136)
        let frame = CGRect(x: (canvas.midX - width / 2).rounded() - 68,
                           y: (554 - height / 2).rounded() - 48,
                           width: size.width, height: size.height)
        let cgImage = try raster(size) {
            let shape = NSBezierPath(roundedRect: bounds, xRadius: scene.radius, yRadius: scene.radius)
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = color(0x14192A).withAlphaComponent(0.31)
            shadow.shadowBlurRadius = 44
            shadow.shadowOffset = NSSize(width: 0, height: -19)
            shadow.set()
            ink.setFill()
            shape.fill()
            NSGraphicsContext.restoreGraphicsState()
            shape.addClip()
            image.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        return Panel(scene: scene, image: cgImage, frame: frame)
    }

    static func label(_ text: String, center: CGPoint, size: CGFloat, weight: NSFont.Weight, color: NSColor) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color
        ]
        let bounds = (text as NSString).size(withAttributes: attrs)
        (text as NSString).draw(at: CGPoint(x: (center.x - bounds.width / 2).rounded(),
                                            y: (center.y - bounds.height / 2).rounded()), withAttributes: attrs)
    }

    static func background(logo: NSImage) throws -> CGImage {
        try raster(canvas.size) {
            NSGradient(starting: color(0xF1F2F5), ending: color(0xCED3DE))?.draw(in: canvas, angle: 82)
            logo.draw(in: CGRect(x: 62, y: 32, width: 68, height: 68), from: .zero,
                      operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            label("Stash", center: .init(x: 192, y: 65), size: 38, weight: .bold, color: ink)
            label("macOS  ·  示例数据", center: .init(x: 158, y: 1031), size: 21, weight: .medium, color: secondary)
            label("github.com/hedeqiang/stash", center: .init(x: 1707, y: 1031),
                  size: 21, weight: .medium, color: secondary)
        }
    }

    static func ease(_ value: CGFloat) -> CGFloat {
        let t = min(1, max(0, value))
        return t * t * (3 - 2 * t)
    }

    static func draw(_ context: CGContext, time: CGFloat, panels: [Panel]) {
        // The native view stays at a fixed scale while readable. Only the handoff
        // between two states moves, so toolbar details remain pixel-aligned.
        for (index, panel) in panels.enumerated() {
            let start = panel.scene.start
            let end = index + 1 == panels.count ? CGFloat(duration) + 1 : panels[index + 1].scene.start
            let entering = index == 0 ? 1 : ease((time - start + 0.4) / 0.4)
            let leaving = ease((time - end + 0.4) / 0.4)
            if entering == 0 || leaving == 1 { continue }
            let offset = (1 - entering - leaving) * canvas.width
            context.saveGState()
            // Core Graphics images are bottom-up. AppKit text below uses flipped coordinates.
            var rect = panel.frame
            rect.origin.y = canvas.height - rect.maxY
            rect.origin.x += offset.rounded()
            context.draw(panel.image, in: rect)
            // Never superimpose two different titles or shortcut labels.
            context.setAlpha(ease((entering - 0.5) * 2) * (1 - ease(leaving * 2)))
            stamp(context) {
                label(panel.scene.title, center: .init(x: 960, y: 65),
                      size: 42, weight: .semibold, color: ink)
                let key = NSRect(x: 1715, y: 39, width: 136, height: 54)
                color(0xFFFFFF).withAlphaComponent(0.68).setFill()
                NSBezierPath(roundedRect: key, xRadius: 13, yRadius: 13).fill()
                label(panel.scene.shortcut, center: .init(x: key.midX, y: key.midY),
                      size: 29, weight: .semibold, color: ink)
            }
            context.restoreGState()
        }
        stamp(context) {
            for (i, name) in chapters.enumerated() {
                let progress = min(1, max(0, time / 4 - CGFloat(i)))
                let x = CGFloat(483 + 162 * i)
                let bar = NSRect(x: x, y: 1013, width: 144, height: 5)
                ink.withAlphaComponent(0.13).setFill()
                NSBezierPath(roundedRect: bar, xRadius: 2.5, yRadius: 2.5).fill()
                if progress > 0 {
                    accent.setFill()
                    let filled = NSRect(x: x, y: bar.minY, width: bar.width * progress, height: bar.height)
                    NSBezierPath(roundedRect: filled, xRadius: 2.5, yRadius: 2.5).fill()
                }
                let active = i == Int(time / 4)
                label(name, center: .init(x: bar.midX, y: 1041), size: 20,
                      weight: active ? .bold : .medium, color: active ? ink : secondary)
            }
        }
    }

    static func encode(_ output: URL, wallpaper: CGImage, panels: [Panel]) async throws {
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
                AVVideoAverageBitRateKey: 2_800_000,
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
                    context.draw(wallpaper, in: canvas)
                    draw(context, time: CGFloat(index) / CGFloat(fps), panels: panels)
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
