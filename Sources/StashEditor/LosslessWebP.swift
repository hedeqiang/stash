import Foundation
import CoreGraphics

/// Small VP8L encoder for screenshots. ImageIO can read WebP but cannot write it on macOS 15.
/// Fixed canonical trees and distance-one LZ77 runs favour flat areas over photographic detail.
/// See https://developers.google.com/speed/webp/docs/webp_lossless_bitstream_specification
enum LosslessWebP {
    static func encode(_ image: CGImage) throws -> Data {
        let width = image.width, height = image.height
        guard width <= 16_384, height <= 16_384 else { throw ImageError.webPSize }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let buffer = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                  bytesPerRow: width * 4, space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let bytes = buffer.data else { throw ImageError.failed }
        buffer.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = bytes.assumingMemoryBound(to: UInt32.self)
        var stream = BitStream()
        stream.write(0x2F, 8)
        stream.write(width - 1, 14)
        stream.write(height - 1, 14)
        stream.write(1, 4) // alpha present, version zero
        stream.write(0, 3) // no transforms, cache or meta codes
        stream.writeTree(green: true)
        for _ in 0..<3 { stream.writeTree(green: false) }
        stream.write(0b1001, 4) // simple tree, single distance symbol 1 (pixel to the left)

        var index = 0
        while index < width * height {
            let rgba = pixels[index].littleEndian
            stream.writePixel(rgba)
            index += 1
            while index < width * height && pixels[index].littleEndian == rgba {
                let start = index
                repeat { index += 1 }
                while index < width * height && index - start < 4096 && pixels[index].littleEndian == rgba
                stream.repeatPrevious(index - start)
            }
        }
        withExtendedLifetime(buffer) {}
        return stream.finish()
    }

    private struct BitStream {
        var bytes = Data("RIFF    WEBPVP8L    ".utf8)
        var bits = 0
        var count = 0

        mutating func write(_ number: Int, _ length: Int) {
            bits |= number << count
            count += length
            while count >= 8 {
                bytes.append(UInt8(truncatingIfNeeded: bits))
                bits >>= 8
                count -= 8
            }
        }

        mutating func writeTree(green: Bool) {
            write(0, 1)
            write(13 - 4, 4)
            // Code length symbols 8 and 9, one bit each.
            for i in 0..<13 { write(i >= 11 ? 1 : 0, 3) }
            write(0, 1)
            // Green also contains 24 run length symbols. 232/256 + 48/512 = 1.
            for _ in 0..<(green ? 232 : 256) { write(0, 1) }
            if green { for _ in 0..<48 { write(1, 1) } }
        }

        // Huffman codes are MSB first, unlike the other fields.
        static let reversed = (0..<512).map { value in
            (0..<9).reduce(0) { ($0 << 1) | ((value >> $1) & 1) }
        }

        mutating func writeGreen(_ value: Int) {
            if value < 232 { write(Self.reversed[value] >> 1, 8) }
            else { write(Self.reversed[value + 232], 9) }
        }

        mutating func writePixel(_ rgba: UInt32) {
            let alpha = Int(rgba >> 24)
            func channel(_ shift: Int) -> Int {
                let byte = Int((rgba >> shift) & 255)
                return alpha == 255 || alpha == 0 ? byte : min(255, (byte * 255 + alpha / 2) / alpha)
            }
            writeGreen(channel(8))
            write(Self.reversed[channel(0)] >> 1, 8)
            write(Self.reversed[channel(16)] >> 1, 8)
            write(Self.reversed[alpha] >> 1, 8)
        }

        mutating func repeatPrevious(_ length: Int) {
            let n = length - 1
            if n < 4 {
                writeGreen(256 + n)
            } else {
                let extra = Int.bitWidth - n.leadingZeroBitCount - 2
                let prefix = 2 * extra + 2 + ((n >> extra) & 1)
                writeGreen(256 + prefix)
                write(n & ((1 << extra) - 1), extra)
            }
        }

        mutating func finish() -> Data {
            if count != 0 { write(0, 8 - count) }
            let payload = bytes.count - 20
            if payload % 2 != 0 { bytes.append(0) }
            for (start, value) in [(4, bytes.count - 8), (16, payload)] {
                for i in 0..<4 { bytes[start + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
            }
            return bytes
        }
    }
}
