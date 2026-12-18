import AppKit
import Testing
@testable import StashCapture

struct CaptureTests {
    @Test(arguments: [1.0, 2.0])
    func reverseDragAndClamp(scale: Double) {
        var selection = Selection(size: .init(width: 1280, height: 720), scale: scale)
        selection.begin(.init(x: 100, y: 64), space: false)
        selection.drag(.init(x: -35, y: -10))
        #expect(selection.pixels == CGRect(x: 0, y: 0, width: 100 * scale, height: 64 * scale))
        selection.nudge(1, 1, resize: false)
        #expect(selection.pixels.origin == .init(x: 1, y: 1))
        selection.nudge(-1, 1, resize: true)
        #expect(selection.pixels.size == .init(width: 100 * scale - 1, height: 64 * scale + 1))
        selection.begin(.init(x: 80, y: 60), space: true)
        selection.drag(.init(x: 2000, y: 1200))
        #expect(selection.rect.maxX == 1280)
        #expect(selection.rect.maxY == 720)
    }

    @Test func resizeHandles() {
        var selection = Selection(size: .init(width: 1280, height: 720), scale: 2)
        selection.rect = CGRect(x: 30, y: 20, width: 110, height: 100)
        for (index, handle) in selection.handles.enumerated() {
            var copy = selection
            copy.begin(handle, space: false)
            copy.drag(CGPoint(x: handle.x + 0.6, y: handle.y + 1.2))
            #expect(copy.pixels.minX == ([0, 6, 7].contains(index) ? 61 : 60))
            #expect(copy.pixels.maxX == ([2, 3, 4].contains(index) ? 281 : 280))
            #expect(copy.pixels.minY == ([0, 1, 2].contains(index) ? 42 : 40))
            #expect(copy.pixels.maxY == ([4, 5, 6].contains(index) ? 242 : 240))
        }
    }

    @Test func scrollingWithStickyNavigation() throws {
        let old = (0..<800).map { UInt64($0) }
        var moved = (0..<800).map { UInt64($0 + 176) }
        moved.replaceSubrange(0..<88, with: old[0..<88])
        moved.replaceSubrange(720..., with: old[720...])
        #expect(ScrollAssembler.displacement(old, moved) == 176)
        #expect(ScrollAssembler.displacement(moved, old) == nil)
        #expect(ScrollAssembler.displacement(old, [UInt64](repeating: 9, count: old.count)) == nil)
    }

    @Test func tenThousandPixelScroll() throws {
        let canvas = try Self.canvas(160, 10_000)
        for row in 0..<canvas.height {
            canvas.setFillColor(red: CGFloat(row % 251) / 250, green: CGFloat((row * 7) % 239) / 238,
                                blue: CGFloat((row * 19) % 233) / 232, alpha: 1)
            canvas.fill(.init(x: 0, y: row, width: canvas.width, height: 1))
        }
        let expected = try #require(canvas.makeImage())
        func slice(_ y: Int) throws -> CGImage {
            try #require(expected.cropping(to: .init(x: 0, y: y, width: 160, height: 500)))
        }
        var assembler = try ScrollAssembler(first: slice(0))
        #expect(try assembler.append(slice(0)) == .unchanged)
        #expect(try assembler.append(slice(1700)) == .noOverlap)
        for y in stride(from: 250, through: 9500, by: 250) {
            let change = try assembler.append(slice(y))
            #expect(change == .appended(250))
            if change != .appended(250) { return }
        }
        let result = try #require(assembler.result())
        #expect(result.height == expected.height)
        let expectedBytes = try #require(expected.dataProvider?.data)
        let resultBytes = try #require(result.dataProvider?.data)
        #expect(CFEqual(expectedBytes, resultBytes))
    }

    @Test func recognizesGeneratedText() async throws {
        let canvas = try Self.canvas(900, 180)
        canvas.setFillColor(gray: 1, alpha: 1)
        canvas.fill(.init(x: 0, y: 0, width: canvas.width, height: canvas.height))
        let string = NSAttributedString(string: "Stash Capture 2026", attributes: [
            .font: CTFontCreateWithName("Helvetica" as CFString, 76, nil),
            .foregroundColor: CGColor(gray: 0, alpha: 1)
        ])
        canvas.textPosition = .init(x: 42, y: 64)
        CTLineDraw(CTLineCreateWithAttributedString(string), canvas)
        let image = try #require(canvas.makeImage())
        let text = try await CaptureController.recognize(image)
        #expect(text.contains("Stash Capture"))
    }

    static func canvas(_ width: Int, _ height: Int) throws -> CGContext {
        try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    }
}

/// Run with STASH_OCR_BENCHMARK=1 Scripts/test.sh --filter PrintedOCR.
/// Only generated pixels enter Vision. Model scores are observations, not CI gates.
struct PrintedOCR {
    private struct Page {
        let name: String
        let font: String
        let size: CGFloat
        let reversed: Bool
        let lines: [String]

        func image() throws -> CGImage {
            let ink = CGColor(gray: reversed ? 0.96 : 0.09, alpha: 1)
            let face = CTFontCreateWithName(font as CFString, size, nil)
            let rendered = lines.map {
                CTLineCreateWithAttributedString(NSAttributedString(string: $0, attributes: [
                    .font: face, .foregroundColor: ink
                ]))
            }
            let widths = rendered.map { CTLineGetTypographicBounds($0, nil, nil, nil) }
            let width = Int(ceil(try #require(widths.max()))) + 64
            let rowHeight = Int(ceil(size * 1.6))
            let canvas = try CaptureTests.canvas(width, 64 + rowHeight * lines.count)
            canvas.setFillColor(gray: reversed ? 0.08 : 1, alpha: 1)
            canvas.fill(CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height))
            for (index, line) in rendered.enumerated() {
                canvas.textPosition = CGPoint(x: 32, y: canvas.height - 32 - Int(size) - index * rowHeight)
                CTLineDraw(line, canvas)
            }
            return try #require(canvas.makeImage())
        }
    }

    private let pages = [
        Page(name: "zh-heading", font: "PingFangSC-Semibold", size: 52, reversed: false,
             lines: ["截图之后直接粘贴到原来的应用"]),
        Page(name: "en-heading", font: "HelveticaNeue-Bold", size: 52, reversed: false,
             lines: ["Save a capture to your library"]),
        Page(name: "zh-body", font: "PingFangSC-Regular", size: 30, reversed: false,
             lines: ["在资料库中搜索截图里的文字。", "识别完成后可以复制，也可以翻译。", "历史记录默认只保存在这台电脑上。"]),
        Page(name: "en-body", font: "Georgia", size: 30, reversed: false,
             lines: ["Search for text inside a screenshot.", "Select an item to see its original size.",
                     "Pin a favorite so it stays in your library."]),
        Page(name: "zh-dark", font: "PingFangSC-Medium", size: 26, reversed: true,
             lines: ["周五例会改到上午十点", "请带上本周的设计稿"]),
        Page(name: "en-dark", font: "Menlo-Regular", size: 26, reversed: true,
             lines: ["Build 128 completed", "All 42 tests passed"]),
        Page(name: "zh-small", font: "PingFangSC-Regular", size: 18, reversed: false,
             lines: ["文件已保存到下载文件夹", "按空格键预览选中的图片"]),
        Page(name: "en-small", font: "HelveticaNeue", size: 18, reversed: false,
             lines: ["Open settings to change the shortcut.", "Press Escape to cancel."])
    ]

    // Ignore differences in word/line segmentation only. Keep case, digits and punctuation.
    private func normalized(_ text: String) -> [Character] {
        text.precomposedStringWithCanonicalMapping.filter { !$0.isWhitespace }.map { $0 }
    }

    private func edits(_ expected: [Character], _ actual: [Character]) -> Int {
        var previous = Array(0...actual.count)
        for (i, x) in expected.enumerated() {
            var row = [i + 1]
            for (j, y) in actual.enumerated() {
                row.append(min(previous[j + 1] + 1, row[j] + 1, previous[j] + (x == y ? 0 : 1)))
            }
            previous = row
        }
        return previous[actual.count]
    }

    @Test func scoringAndFixtures() throws {
        #expect(edits(normalized("中 文\n café"), normalized("中文cafe\u{301}")) == 0)
        #expect(edits(normalized("小图A"), normalized("大图a!")) == 3)
        #expect(edits(normalized("编辑"), []) == 2)
        #expect(edits([], normalized("ABC")) == 3)
        for page in pages {
            let image = try page.image()
            #expect(image.width > 64 && image.height > 64)
            #expect(!normalized(page.lines.joined()).isEmpty)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STASH_OCR_BENCHMARK"] == "1"))
    func benchmark() async throws {
        func report(_ name: String, edits: Int, length: Int) {
            let rate = Double(edits) / Double(length)
            let values = String(format: "CER=%.4f accuracy=%.2f%%", rate, max(0, 1 - rate) * 100)
            print("OCR \(name) edits=\(edits)/\(length) \(values)")
        }
        var totalEdits = 0, totalLength = 0
        for language in ["zh", "en"] {
            var mistakes = 0, characters = 0
            for page in pages where page.name.hasPrefix(language + "-") {
                let actual = try await CaptureController.recognize(page.image())
                let expected = normalized(page.lines.joined())
                let distance = edits(expected, normalized(actual))
                report(page.name, edits: distance, length: expected.count)
                mistakes += distance
                characters += expected.count
            }
            report(language, edits: mistakes, length: characters)
            totalEdits += mistakes
            totalLength += characters
        }
        report("all", edits: totalEdits, length: totalLength)
    }
}
