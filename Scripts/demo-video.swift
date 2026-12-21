import AppKit
import AVFoundation

enum DemoError: Error, CustomStringConvertible {
    case invalid(String)
    var description: String {
        switch self { case .invalid(let message): return message }
    }
}

@main @MainActor enum Demo {
    static let files = FileManager.default
    static let canvas = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    static let fps: Int32 = 30
    static let duration = 30
    static let ink = color(0x242825)
    static let secondary = color(0x59625D)
    static let accent = color(0x455F51)
    static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    static func color(_ hex: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: 1)
    }

    static func stamp(_ context: CGContext, _ draw: () throws -> Void) rethrows {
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
        try draw()
    }

    static func raster(_ size: CGSize, draw: () throws -> Void) throws -> CGImage {
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height),
            bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw DemoError.invalid("Unable to allocate a graphics surface") }
        try stamp(context, draw)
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

    static func fill(_ rect: CGRect, _ radius: CGFloat, _ color: NSColor) {
        color.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
    }

    static func paint(_ image: CGImage, _ rect: CGRect, _ g: CGContext) {
        g.saveGState()
        g.translateBy(x: rect.minX, y: rect.maxY)
        g.scaleBy(x: 1, y: -1)
        g.draw(image, in: CGRect(origin: .zero, size: rect.size))
        g.restoreGState()
    }

    static func main() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let args = CommandLine.arguments
        guard args.count >= 3 else { throw DemoError.invalid("Expected a mode and workspace") }
        let folder = URL(fileURLWithPath: args[2], isDirectory: true)
        if args[1] == "prepare" {
            try prepare(folder)
            return
        }
        let movie = try Walkthrough(folder)
        if args[1] == "check" {
            for frame in args.dropFirst(3).compactMap(Int.init) {
                try autoreleasepool {
                    let image = try raster(canvas.size) {
                        // Draw starts in pixel coordinates, before the shared AppKit flip.
                        let g = NSGraphicsContext.current!.cgContext
                        g.scaleBy(x: 1, y: -1)
                        g.translateBy(x: 0, y: -canvas.height)
                        try movie.draw(g, frame: frame)
                    }
                    let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
                    try png?.write(to: folder.appendingPathComponent("Check\(frame).png"))
                }
            }
            return
        }
        guard args.count == 4, args[1] == "render" else { throw DemoError.invalid("Expected output folder") }
        let media = URL(fileURLWithPath: args[3], isDirectory: true)
        try files.createDirectory(at: media, withIntermediateDirectories: true)
        let silent = folder.appendingPathComponent("Timeline.mp4")
        try await encode(silent, movie: movie)
        try await finish(silent, media: media)
    }

    static func encode(_ output: URL, movie: Walkthrough) async throws {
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
                AVVideoAverageBitRateKey: 5_200_000,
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
                    try movie.draw(context, frame: index)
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
