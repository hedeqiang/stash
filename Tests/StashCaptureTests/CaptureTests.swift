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
