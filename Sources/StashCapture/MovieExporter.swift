import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// Choices in the preview's Export sidebar. The Shelf always receives MP4 with these settings.
struct ExportOptions: Equatable {
    static let rates = [15, 30, 60]
    /// GIF players clamp short frame delays, so animated GIFs stop at 30 fps.
    static let gifRate = 30

    var fps = 30
    var removeAudio = false
    /// Keep every captured pixel. Off exports at half the width and height.
    var fullSize = true

    func frameRate(for format: MovieExporter.Format) -> Int {
        format == .gif ? min(fps, Self.gifRate) : fps
    }
}

struct MovieExporter {
    enum Format: String, CaseIterable { case mp4 = "MP4", gif = "GIF" }

    let file: URL
    let duration: Double
    let size: CGSize
    let byteCount: Int64
    let audioCount: Int
    /// The recorded rate. An export never invents frames above it.
    let frameRate: Double

    init(file: URL) async throws {
        self.file = file
        let asset = AVURLAsset(url: file)
        guard let video = try await asset.loadTracks(withMediaType: .video).first else { throw MovieEncoder.encodingError }
        duration = try await asset.load(.duration).seconds
        guard duration.isFinite && duration > 0 else { throw MovieEncoder.encodingError }
        size = try await video.load(.naturalSize)
        byteCount = Int64(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        audioCount = try await asset.loadTracks(withMediaType: .audio).count
        // Screen recordings have a variable rate. The shortest frame gives the
        // capture ceiling, while the nominal rate is only an average.
        let shortest = try await video.load(.minFrameDuration).seconds
        let nominal = Double(try await video.load(.nominalFrameRate))
        let rate = shortest.isFinite && shortest > 0 ? 1 / shortest : nominal
        // Recordings are captured at 30 or 60 fps. Overlay refreshes can sit closer together.
        frameRate = rate.isFinite && rate > 0 ? min(60, rate) : 60
    }

    /// Even dimensions for H.264, at full or half size.
    func outputSize(_ format: Format, options: ExportOptions) -> CGSize {
        let scale: CGFloat = options.fullSize ? 1 : 0.5
        if format == .gif {
            let limit = options.fullSize ? 1280 : 640
            let fit = min(scale, CGFloat(limit) / max(size.width, size.height, 1))
            return CGSize(width: (size.width * fit).rounded(), height: (size.height * fit).rounded())
        }
        return CGSize(width: max(2, Int(size.width * scale) / 2 * 2), height: max(2, Int(size.height * scale) / 2 * 2))
    }

    /// The rate actually written: the chosen rate, never above what was recorded.
    func outputRate(_ format: Format, options: ExportOptions) -> Int {
        max(1, min(options.frameRate(for: format), Int(frameRate.rounded())))
    }

    /// The export rate that keeps every recorded frame.
    var recordedRate: Int {
        ExportOptions.rates.first { Double($0) >= frameRate.rounded() } ?? ExportOptions.rates.last ?? 60
    }

    func hasAudio(_ format: Format, options: ExportOptions) -> Bool {
        format == .mp4 && audioCount > 0 && !options.removeAudio
    }

    func estimatedBytes(_ format: Format, seconds: Double, options: ExportOptions = .init()) -> Int64 {
        let output = outputSize(format, options: options)
        let rate = Double(outputRate(format, options: options))
        let bytes: Double
        if format == .mp4 {
            // Bitrate grows more slowly than pixel count or frame rate.
            let area = Double(output.width * output.height) / Double(max(1, size.width * size.height))
            let frames = min(1, rate / frameRate)
            bytes = Double(byteCount) * seconds / duration * pow(area, 0.75) * pow(frames, 0.6)
        } else {
            bytes = Double(output.width * output.height) * rate * seconds * 0.035
        }
        return Int64(bytes)
    }

    func estimate(_ format: Format, seconds: Double, options: ExportOptions = .init()) -> String {
        ByteCountFormatter.string(fromByteCount: estimatedBytes(format, seconds: seconds, options: options),
                                  countStyle: .file)
    }

    /// Whether an MP4 export can copy the original byte for byte.
    func isOriginal(start: Double, end: Double, options: ExportOptions) -> Bool {
        start == 0 && end == duration && audioCount < 2 && options.fullSize
            && (!options.removeAudio || audioCount == 0) && Double(options.fps) >= frameRate.rounded()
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
    /// `progress` receives the completed fraction, from 0 to 1, on an arbitrary thread.
    func export(_ format: Format, start: Double, end: Double, options: ExportOptions = .init(),
                directory: URL? = nil, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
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
                try await gif(asset, from: start, to: end, options: options, at: output, progress: progress)
            } else if isOriginal(start: start, end: end, options: options) {
                try FileManager.default.copyItem(at: file, to: output)
            } else {
                try await mp4(asset, from: start, to: end, options: options, at: output, progress: progress)
            }
            try Task.checkCancellation()
            return output
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
    }

    private func mp4(_ asset: AVAsset, from start: Double, to end: Double, options: ExportOptions,
                     at output: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let range = CMTimeRange(start: .init(seconds: start, preferredTimescale: 60_000),
                                end: .init(seconds: end, preferredTimescale: 60_000))
        // Assemble only the tracks to keep. Leaving audio out removes it from the file.
        let composition = AVMutableComposition()
        guard let source = try await asset.loadTracks(withMediaType: .video).first,
              let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw MovieEncoder.encodingError }
        try await Self.insert(source, range: range, into: video)
        video.preferredTransform = try await source.load(.preferredTransform)
        var audio = [AVMutableCompositionTrack]()
        if !options.removeAudio {
            for track in try await asset.loadTracks(withMediaType: .audio) {
                guard let copy = composition.addMutableTrack(withMediaType: .audio,
                                                             preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
                try copy.insertTimeRange(range, of: track, at: .zero)
                audio.append(copy)
            }
        }
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw MovieEncoder.encodingError
        }
        if audio.count > 1 {
            // Merge separate capture tracks so players that select the first track hear both.
            let mix = AVMutableAudioMix()
            mix.inputParameters = audio.map { track in
                let input = AVMutableAudioMixInputParameters(track: track)
                input.setVolume(0.8, at: .zero)
                return input
            }
            session.audioMix = mix
        }
        let target = outputSize(.mp4, options: options)
        if target != size || Double(options.fps) < frameRate.rounded() {
            let instruction = AVMutableVideoCompositionInstruction()
            instruction.timeRange = CMTimeRange(start: .zero, duration: composition.duration)
            let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: video)
            layer.setTransform(CGAffineTransform(scaleX: target.width / size.width, y: target.height / size.height),
                               at: .zero)
            instruction.layerInstructions = [layer]
            let composition = AVMutableVideoComposition()
            composition.instructions = [instruction]
            composition.renderSize = target
            composition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(outputRate(.mp4, options: options)))
            session.videoComposition = composition
        }
        let states = session.states(updateInterval: 0.1)
        let watcher = Task {
            for await state in states {
                if case .exporting(let current) = state { progress(current.fractionCompleted) }
            }
        }
        defer { watcher.cancel() }
        try await session.export(to: output, as: .mp4)
    }

    /// A still screen produces no new frames, so the video track can end long before
    /// the audio. Hold the last frame to the end of the range, as players do with audio.
    private static func insert(_ source: AVAssetTrack, range: CMTimeRange,
                               into video: AVMutableCompositionTrack) async throws {
        let available = try await source.load(.timeRange)
        let overlap = range.intersection(available)
        if overlap.duration > .zero {
            try video.insertTimeRange(overlap, of: source, at: overlap.start - range.start)
        } else {
            // The range lies entirely after the last frame. Start from that frame.
            var frame = try await source.load(.minFrameDuration)
            if !frame.isValid || frame <= .zero { frame = CMTime(value: 1, timescale: 30) }
            let last = CMTimeRange(start: max(available.start, available.end - frame), end: available.end)
            guard last.duration > .zero else { throw MovieEncoder.encodingError }
            try video.insertTimeRange(last, of: source, at: .zero)
        }
        let covered = video.timeRange.end
        guard covered < range.duration, let segment = video.segments.last else { return }
        let target = segment.timeMapping.target
        video.scaleTimeRange(target, toDuration: target.duration + (range.duration - covered))
    }

    private func gif(_ asset: AVAsset, from start: Double, to end: Double, options: ExportOptions,
                     at output: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let rate = Double(outputRate(.gif, options: options))
        let count = max(1, Int(ceil((end - start) * rate - 1e-6)))
        guard let destination = CGImageDestinationCreateWithURL(
            output as CFURL, UTType.gif.identifier as CFString, count, nil
        ) else { throw MovieEncoder.encodingError }
        CGImageDestinationSetProperties(destination, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
        ] as CFDictionary)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.maximumSize = outputSize(.gif, options: options)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let attributes = [kCGImagePropertyGIFDictionary: [
            kCGImagePropertyGIFDelayTime: 1 / rate, kCGImagePropertyGIFUnclampedDelayTime: 1 / rate
        ]] as CFDictionary
        for index in 0..<count {
            try Task.checkCancellation()
            let time = CMTime(seconds: start + Double(index) / rate, preferredTimescale: 60_000)
            let (image, _) = try await generator.image(at: time)
            autoreleasepool { CGImageDestinationAddImage(destination, image, attributes) }
            progress(Double(index + 1) / Double(count))
        }
        guard CGImageDestinationFinalize(destination) else { throw MovieEncoder.encodingError }
    }
}
