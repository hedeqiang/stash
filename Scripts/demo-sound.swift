import AVFoundation

extension Demo {
    // Original electric keys and mechanical accents. No samples or microphone input.
    static func soundtrack(_ url: URL) throws {
        let rate = 44_100
        let count = rate * duration
        let format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))!
        buffer.frameLength = buffer.frameCapacity
        let samples = buffer.floatChannelData![0]
        samples.initialize(repeating: 0, count: count)
        var state: UInt32 = 71
        func noise() -> Double {
            state = state &* 1_664_525 &+ 1_013_904_223
            return Double(state) / Double(UInt32.max) * 2 - 1
        }
        func mix(_ at: Double, _ length: Double, _ wave: (Double) -> Double) {
            let start = Int(at * Double(rate))
            let n = min(Int(length * Double(rate)), count - start)
            for i in 0..<n {
                samples[start + i] += Float(wave(Double(i) / Double(rate)) * min(1, Double(n-i) / 450))
            }
        }
        func note(_ key: Int, _ start: Double, _ level: Double, _ decay: Double) {
            let omega = 2 * Double.pi * 440 * pow(2, Double(key-69) / 12)
            mix(start, 4 * decay) { t in
                let phase = t * omega
                let bell = sin(phase + 0.39 * exp(-7*t) * sin(phase * 2.01))
                let soft = 0.14 * sin(phase * 2.003) + 0.16 * sin(phase * 0.997)
                return (bell + soft) * level * (1 - exp(-135*t)) * exp(-t / decay)
            }
        }
        let chords = [[38, 57, 61, 64, 66], [45, 56, 59, 61, 64], [42, 57, 59, 61, 64], [40, 56, 59, 62, 66]]
        let melody = [73, 71, 69, 68, 66, 64, 68, 71, 73, 76, 73, 69]
        for bar in 0..<12 {
            let at = Double(bar) * 2.5
            let chord = chords[bar == 11 ? 1 : bar % 4]
            for (i, pitch) in chord.enumerated() {
                note(pitch, at + Double(i) * 0.038, i == 0 ? 0.073 : 0.035, i == 0 ? 0.8 : 1.05)
            }
            note(melody[bar], at + 0.9375, 0.038, 0.68)
            if bar < 11 {
                note(chord[2], at + 1.5625, 0.032, 0.36)
                note(chord[4], at + 1.875, 0.028, 0.32)
            }
        }
        for frame in typing + clicks + keys.map({ $0.0 }) {
            let at = Double(frame) / Double(fps)
            let mouse = clicks.contains(frame)
            let pitch = (mouse ? 1250 : 435) + 65 * noise()
            for (offset, level) in [(0.0, 0.14), (0.046, 0.065)] {
                mix(at + offset, 0.085) { t in
                    let pop = sin(2 * Double.pi * pitch * t) + 0.41 * sin(2 * Double.pi * pitch * 1.81 * t)
                    return level * (pop + noise() * 0.65) * exp(-t * (mouse ? 255 : 142)) * min(1, t * 3000)
                }
            }
        }
        for frame in [10, 114, 229, 438, 486, 744, 789, 840] {
            var filtered = 0.0
            mix(Double(frame) / Double(fps), 0.41) { t in
                filtered += (noise() - filtered) * 0.08
                return filtered * 0.11 * sin(.pi * t / 0.41)
            }
        }
        for i in 0..<count { samples[i] *= min(1, Float(count-i) / Float(rate)) }
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: 1,
            AVSampleRateKey: rate, AVEncoderBitRateKey: 128_000
        ])
        try file.write(from: buffer)
        file.close()
    }

    static func finish(_ video: URL, media: URL) async throws {
        let sound = video.deletingLastPathComponent().appendingPathComponent("Keys.m4a")
        try soundtrack(sound)
        let composition = AVMutableComposition()
        let range = CMTimeRange(start: .zero, duration: CMTime(seconds: Double(duration), preferredTimescale: 44100))
        for (url, type) in [(video, AVMediaType.video), (sound, AVMediaType.audio)] {
            let asset = AVURLAsset(url: url)
            guard let source = try await asset.loadTracks(withMediaType: type).first,
                  let track = composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw DemoError.invalid("Missing media track") }
            try track.insertTimeRange(range, of: source, at: .zero)
        }
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough)
        else { throw DemoError.invalid("Cannot combine video and audio") }
        export.shouldOptimizeForNetworkUse = true
        let result = video.deletingLastPathComponent().appendingPathComponent("Final.mp4")
        try await export.export(to: result, as: .mp4)
        let destination = media.appendingPathComponent("Stash.mp4")
        if files.fileExists(atPath: destination.path) {
            _ = try files.replaceItemAt(destination, withItemAt: result)
        } else {
            try files.moveItem(at: result, to: destination)
        }
    }
}
