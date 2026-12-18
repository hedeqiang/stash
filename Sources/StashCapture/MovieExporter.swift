import AVFoundation
import ImageIO
import UniformTypeIdentifiers

struct MovieExporter {
    enum Format: String, CaseIterable { case mp4 = "MP4", gif = "GIF" }

    let file: URL
    let duration: Double
    let size: CGSize
    let byteCount: Int64
    let audioCount: Int

    init(file: URL) async throws {
        self.file = file
        let asset = AVURLAsset(url: file)
        guard let video = try await asset.loadTracks(withMediaType: .video).first else { throw MovieEncoder.encodingError }
        duration = try await asset.load(.duration).seconds
        guard duration.isFinite && duration > 0 else { throw MovieEncoder.encodingError }
        size = try await video.load(.naturalSize)
        byteCount = Int64(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        audioCount = try await asset.loadTracks(withMediaType: .audio).count
    }

    func estimate(_ format: Format, seconds: Double) -> String {
        let bytes: Double
        if format == .mp4 {
            bytes = Double(byteCount) * seconds / duration
        } else {
            let scale = min(1, 960 / max(size.width, size.height))
            bytes = size.width * size.height * scale * scale * 10 * seconds * 0.35
        }
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    /// Stage beside the destination so even a cross-volume export publishes a
    /// complete file. Cancellation or a failed copy leaves the old file intact.
    static func install(_ source: URL, at destination: URL, keepSource: Bool) async throws {
        try Task.checkCancellation()
        let fm = FileManager.default
        let staging = destination.deletingLastPathComponent().appendingPathComponent(".Stash-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: staging) }
        if keepSource { try fm.copyItem(at: source, to: staging) }
        else { try fm.moveItem(at: source, to: staging) }
        try Task.checkCancellation()
        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: staging)
        } else {
            try fm.moveItem(at: staging, to: destination)
        }
    }

    /// Always create a fresh file. Clients can move it on success without risking the source.
    func export(_ format: Format, start: Double, end: Double, directory: URL? = nil) async throws -> URL {
        try Task.checkCancellation()
        guard start.isFinite, end.isFinite, start >= 0, end > start, end <= duration else {
            throw CaptureFailure("Choose a valid trim range.", "请选择有效的裁剪范围。")
        }
        // An external drive must remain a viable rescue destination when the
        // recording volume no longer has space for a second full-size file.
        let folder = directory ?? FileManager.default.temporaryDirectory
        let prefix = directory == nil ? "Stash-" : ".Stash-"
        let output = folder.appendingPathComponent("\(prefix)\(UUID().uuidString).\(format.rawValue.lowercased())")
        let asset = AVURLAsset(url: file)
        do {
            if format == .gif {
                try await gif(asset, from: start, to: end, at: output)
            } else if start == 0 && end == duration && audioCount < 2 {
                try FileManager.default.copyItem(at: file, to: output)
            } else {
                try await mp4(asset, from: start, to: end, at: output)
            }
            try Task.checkCancellation()
            return output
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
    }

    private func mp4(_ asset: AVAsset, from start: Double, to end: Double, at output: URL) async throws {
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
            throw MovieEncoder.encodingError
        }
        if audioCount > 1 {
            // Merge separate capture tracks so players that select the first track hear both.
            let mix = AVMutableAudioMix()
            mix.inputParameters = try await asset.loadTracks(withMediaType: .audio).map { track in
                let input = AVMutableAudioMixInputParameters(track: track)
                input.setVolume(0.8, at: .zero)
                return input
            }
            session.audioMix = mix
        }
        session.timeRange = .init(start: .init(seconds: start, preferredTimescale: 60_000),
                                  end: .init(seconds: end, preferredTimescale: 60_000))
        try await session.export(to: output, as: .mp4)
    }

    private func gif(_ asset: AVAsset, from start: Double, to end: Double, at output: URL) async throws {
        let count = max(1, Int(ceil((end - start) * 10)))
        guard let destination = CGImageDestinationCreateWithURL(
            output as CFURL, UTType.gif.identifier as CFString, count, nil
        ) else { throw MovieEncoder.encodingError }
        CGImageDestinationSetProperties(destination, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
        ] as CFDictionary)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.maximumSize = CGSize(width: 960, height: 960)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let attributes = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary
        for index in 0..<count {
            try Task.checkCancellation()
            let time = CMTime(seconds: start + Double(index) / 10, preferredTimescale: 60_000)
            let (image, _) = try await generator.image(at: time)
            autoreleasepool { CGImageDestinationAddImage(destination, image, attributes) }
        }
        guard CGImageDestinationFinalize(destination) else { throw MovieEncoder.encodingError }
    }
}
