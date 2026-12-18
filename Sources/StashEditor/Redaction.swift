import Foundation
import Vision

/// Local hints only. The OCR strings never become document layers, telemetry or errors.
enum Redaction {
    static func containsSensitiveText(_ line: String) -> Bool {
        let rules = [
            #"[\w.%+\-]+\s*@\s*[\w.\-]+\.[a-z]{2,}"#,
            #"\b(sk-|rk-|gh[pousr]_|github_pat_|xox[baprs]-|AKIA|ASIA|AIza)[a-z0-9_\-]{12,}"#,
            #"\b(api[ _-]?key|password|secret|token)\s*[:=]\s*\S{6,}"#,
            #"\bbearer\s+\S{10,}"#,
            #"\beyJ[\w\-]{8,}\.[\w\-]{8,}\.[\w\-]{8,}"#,
            #"(密钥|密码|令牌)\s*[:：=]\s*\S{4,}"#
        ]
        return rules.contains {
            line.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil
        }
    }

    static func box(for normalized: CGRect, size: CGSize) -> CGRect {
        let line = CGRect(x: normalized.minX * size.width, y: (1 - normalized.maxY) * size.height,
                          width: normalized.width * size.width, height: normalized.height * size.height)
        let padding = max(4, line.height * 0.2)
        return line.insetBy(dx: -padding, dy: -padding).integral.intersection(CGRect(origin: .zero, size: size))
    }

    static func suggestions(for image: CGImage) async throws -> [CGRect] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US", "zh-Hans", "zh-Hant"]
        request.usesLanguageCorrection = false
        try Task.checkCancellation()
        try await withTaskCancellationHandler {
            try VNImageRequestHandler(cgImage: image).perform([request])
        } onCancel: {
            request.cancel()
        }
        try Task.checkCancellation()
        return (request.results ?? []).compactMap { observation in
            guard observation.topCandidates(2).contains(where: { containsSensitiveText($0.string) })
            else { return nil }
            // Protect the whole line. OCR can truncate a token or include spaces in it.
            let rect = box(for: observation.boundingBox, size: image.pixelSize)
            return rect.isEmpty ? nil : rect
        }
    }
}
