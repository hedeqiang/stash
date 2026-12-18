import Foundation
import ImageIO
import Testing
@testable import StashEditor

func fixture(width: Int = 256, height: Int = 128) throws -> CGImage {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw ImageError.failed }
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height / 2))
    for i in 0..<width {
        context.setFillColor(CGColor(red: CGFloat(i % 256) / 255, green: CGFloat(255 - i % 256) / 255,
                                     blue: 0.5, alpha: 1))
        context.fill(CGRect(x: i, y: height - 1, width: 1, height: 1))
    }
    guard let image = context.makeImage() else { throw ImageError.failed }
    return image
}

func decodeImage(_ bytes: Data) throws -> CGImage {
    guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw ImageError.failed }
    return image
}

func pixels(_ image: CGImage) throws -> Data {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                  bytesPerRow: image.width * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
          let bytes = context.data else { throw ImageError.failed }
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return withExtendedLifetime(context) { Data(bytes: bytes, count: image.width * image.height * 4) }
}

@Test(arguments: ImageFormat.allCases)
func exportRoundTrip(_ format: ImageFormat) throws {
    let source = try fixture()
    let output = try decodeImage(format.encode(source))
    #expect(output.width == source.width)
    #expect(output.height == source.height)
    if format == .webp || format == .png {
        #expect(try pixels(output) == pixels(source))
    }
}
