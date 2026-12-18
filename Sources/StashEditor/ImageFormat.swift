import Foundation
import ImageIO
import UniformTypeIdentifiers

func L(_ en: String, _ zh: String) -> String {
    Locale.preferredLanguages.first?.hasPrefix("zh") == true ? zh : en
}

enum ImageError: LocalizedError {
    case failed, tooLarge, webPSize

    var errorDescription: String? {
        switch self {
        case .failed: return L("Could not render this image.", "图像渲染失败。")
        case .tooLarge: return L("Image too large. Try cropping or exporting at 1×.", "图片太大，请先裁剪或以 1× 导出。")
        case .webPSize: return L("WebP supports up to 16,384 pixels per side.", "WebP 单边尺寸不能超过 16,384 像素。")
        }
    }
}

public enum ImageFormat: String, CaseIterable, Sendable {
    case png, jpeg, heic, webp

    public var contentType: UTType {
        switch self {
        case .png: return .png
        case .jpeg: return .jpeg
        case .heic: return .heic
        case .webp: return .webP
        }
    }

    /// Create a new file from pixels only. Neither source metadata nor editor layers are copied.
    public func encode(_ image: CGImage) throws -> Data {
        if self == .webp { return try LosslessWebP.encode(image) }
        let result = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            result, contentType.identifier as CFString, 1, nil
        ) else { throw ImageError.failed }
        let settings: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.94,
            kCGImageDestinationBackgroundColor: CGColor(gray: 1, alpha: 1)
        ]
        CGImageDestinationAddImage(destination, image, settings as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ImageError.failed }
        return result as Data
    }
}
