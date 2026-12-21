import AppKit
import Testing
import SwiftUI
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

    @Test func temporaryPanResumesForwardAndReverseDrags() {
        var selection = Selection(size: .init(width: 300, height: 220), scale: 2)
        selection.begin(.init(x: 60, y: 40), space: false)
        selection.drag(.init(x: 120, y: 90))
        selection.beginPan(at: .init(x: 120, y: 90))
        selection.drag(.init(x: 130.6, y: 80.6))
        #expect(selection.pixels == CGRect(x: 141, y: 61, width: 120, height: 100))
        selection.endPan()
        selection.drag(.init(x: 145.6, y: 95.6))
        #expect(selection.pixels == CGRect(x: 141, y: 61, width: 150, height: 130))

        selection.begin(.init(x: 180, y: 150), space: false)
        selection.drag(.init(x: 80, y: 90))
        selection.beginPan(at: .init(x: 80, y: 90))
        selection.drag(.init(x: 90, y: 110))
        selection.endPan()
        selection.drag(.init(x: 50, y: 95))
        #expect(selection.rect == CGRect(x: 50, y: 95, width: 140, height: 75))
    }

    @Test func temporaryPanPreservesResizeHandleAtScreenEdge() {
        var selection = Selection(size: .init(width: 300, height: 220), scale: 1)
        selection.rect = CGRect(x: 20, y: 30, width: 100, height: 80)
        selection.begin(selection.handles[3], space: false)
        selection.drag(.init(x: 130, y: 70))
        selection.beginPan(at: .init(x: 130, y: 70))
        selection.drag(.init(x: 80, y: 75))
        #expect(selection.rect == CGRect(x: 0, y: 35, width: 110, height: 80))
        selection.endPan()
        selection.drag(.init(x: 80, y: 75))
        #expect(selection.rect == CGRect(x: 0, y: 35, width: 110, height: 80))
        selection.drag(.init(x: 92, y: 87))
        #expect(selection.rect == CGRect(x: 0, y: 35, width: 122, height: 80))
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

    @Test func scrollRepeatedCardsKeepEachNumberedRowOnce() throws {
        // Each 100 px card has the same decoration. Only its small ID strip
        // distinguishes the card from its neighbours.
        let canvas = try Self.canvas(160, 10_000)
        for y in 0..<canvas.height {
            let line = y % 100
            let tint = line < 4 ? y / 100 : 0
            canvas.setFillColor(red: CGFloat(line) / 100, green: CGFloat(tint) / 100, blue: 0, alpha: 1)
            canvas.fill(CGRect(x: 0, y: y, width: canvas.width, height: 1))
        }
        let expected = try #require(canvas.makeImage())
        func slice(_ y: Int) throws -> CGImage {
            try #require(expected.cropping(to: CGRect(x: 0, y: y, width: canvas.width, height: 600)))
        }
        var assembler = try ScrollAssembler(first: slice(0))
        // Scrolling past a viewport can leave every decoration in the same
        // place but change all six IDs. Never silently treat that as static.
        #expect(try assembler.append(slice(1000)) == .noOverlap)
        #expect(assembler.height == 600)
        let second = try slice(210)
        let firstMove = try assembler.append(second)
        try #require(firstMove == .appended(210))
        #expect(try assembler.append(slice(0)) == .noOverlap)
        #expect(assembler.height == 810)
        var y = 210
        while y < 9400 {
            let delta = min(210, 9400 - y)
            y += delta
            let move = try assembler.append(slice(y))
            try #require(move == .appended(delta))
        }
        let output = try #require(assembler.result())
        #expect(output.height == 10_000)
        let pixels = try #require(output.dataProvider?.data)
        let expectedPixels = try #require(expected.dataProvider?.data)
        #expect(CFEqual(pixels, expectedPixels))
    }

    @Test func scrollingNeverGuessesBetweenIndistinguishableRows() {
        let rows = (0..<600).map { UInt64($0 % 100) }
        var hovering = rows
        hovering[333] = 900
        let shift = ScrollAssembler.displacement(rows, hovering)
        #expect(shift == 0)
        let shifted = (0..<600).map { UInt64(($0 + 210) % 100) }
        let ambiguous = ScrollAssembler.displacement(rows, shifted)
        #expect(ambiguous == nil)
    }

    private func page(height: Int) throws -> CGImage {
        let canvas = try Self.canvas(160, height)
        for row in 0..<canvas.height {
            canvas.setFillColor(red: CGFloat(row % 251) / 250, green: CGFloat((row * 7) % 239) / 238,
                                blue: CGFloat((row * 19) % 233) / 232, alpha: 1)
            canvas.fill(.init(x: 0, y: row, width: canvas.width, height: 1))
        }
        return try #require(canvas.makeImage())
    }

    @Test func tenThousandPixelScroll() throws {
        let expected = try page(height: 10_000)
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

    @MainActor @Test func scrollDoneIncludesLastMotionAndCanRetryAMiss() async throws {
        _ = NSApplication.shared
        let expected = try page(height: 500)
        let first = try #require(expected.cropping(to: .init(x: 0, y: 0, width: 160, height: 300)))
        let final = try #require(expected.cropping(to: .init(x: 0, y: 200, width: 160, height: 300)))
        let session = ScrollCapture()
        defer { session.cancel() }
        var count = 0
        var result: CGImage?
        session.completion = { result = $0 }
        try session.start(first: first) {
            count += 1
            return count == 1 ? expected : final
        }
        let missed = try #require(session.finish())
        #expect(session.finish() == nil)
        await missed.value
        #expect(result == nil)
        #expect(session.warning != nil)
        #expect(session.height == first.height)
        session.retry()
        let done = try #require(session.finish())
        await done.value
        let image = try #require(result)
        #expect(count == 2)
        #expect(image.height == expected.height)
        let pixels = try #require(image.dataProvider?.data)
        let expectedPixels = try #require(expected.dataProvider?.data)
        #expect(CFEqual(pixels, expectedPixels))
    }

    @MainActor @Test func scrollKeepAfterFailureDoesNotCaptureAgain() async throws {
        _ = NSApplication.shared
        let first = try page(height: 240)
        let session = ScrollCapture()
        defer { session.cancel() }
        var count = 0
        var result: CGImage?
        session.completion = { result = $0 }
        try session.start(first: first) {
            count += 1
            throw CapturePermission.screen
        }
        let failed = try #require(session.finish())
        await failed.value
        #expect(session.warning != nil)
        #expect(result == nil)
        let keep = try #require(session.finish())
        await keep.value
        #expect(count == 1)
        #expect(result === first)
    }

    @MainActor @Test func scrollCancelConfirmsOnlyAfterScrolling() throws {
        _ = NSApplication.shared
        let first = try page(height: 240)
        let session = ScrollCapture()
        defer { session.cancel() }
        var cancelled = 0
        session.completion = { image in #expect(image == nil); cancelled += 1 }
        try session.start(first: first) { first }
        // Only the first frame: nothing to lose, so Cancel acts at once.
        session.requestCancel()
        #expect(cancelled == 1 && !session.confirmingCancel)
        session.height = first.height + 120
        session.requestCancel()
        #expect(cancelled == 1 && session.confirmingCancel)
        session.keepCapturing()
        #expect(!session.confirmingCancel)
        session.requestCancel()
        session.requestCancel()
        #expect(cancelled == 2)
    }

    @Test func strayClickKeepsTheAreaAndHandlesAreEasyToHit() {
        var selection = Selection(size: .init(width: 800, height: 600), scale: 1)
        selection.rect = CGRect(x: 100, y: 100, width: 200, height: 150)
        var resize = selection
        resize.begin(.init(x: 309, y: 259), space: false)
        #expect(!resize.isCreating)
        resize.drag(.init(x: 330, y: 280))
        #expect(resize.rect == CGRect(x: 100, y: 100, width: 230, height: 180))
        var fresh = selection
        fresh.begin(.init(x: 500, y: 400), space: false)
        #expect(fresh.isCreating && fresh.rect == .zero)
    }

    @MainActor @Test func liveRecordingLabelNeverCoversTheMenuBar() {
        #expect(!CaptureDecoration.recordingLabelFits(above: CGRect(x: 0, y: 0, width: 1440, height: 900), top: 24))
        #expect(!CaptureDecoration.recordingLabelFits(above: CGRect(x: 0, y: 40, width: 400, height: 300), top: 24))
        #expect(CaptureDecoration.recordingLabelFits(above: CGRect(x: 0, y: 200, width: 400, height: 300), top: 24))
    }

    @MainActor @Test func cancellingScrollCompletionNeverPublishesAnImage() async throws {
        _ = NSApplication.shared
        let first = try page(height: 240)
        let session = ScrollCapture()
        session.completion = { _ in Issue.record("Cancelled capture produced an image") }
        try session.start(first: first) {
            Issue.record("Cancelled capture sampled a new frame")
            return first
        }
        let done = try #require(session.finish())
        session.cancel()
        await done.value
        #expect(session.finish() == nil)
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

/// Isolated fixtures for the same drawing and toolbar views used by the capture panels.
/// The window is never ordered on screen. No stream or device is initialized.
@MainActor
struct CapturePreview {
    private let size = CGSize(width: 1440, height: 900)
    private let selection = CGRect(x: 336, y: 156, width: 618, height: 352)
    private let target = CGRect(x: 259, y: 119, width: 924, height: 564)

    private func press(_ code: UInt16, _ key: String = "", _ flags: NSEvent.ModifierFlags = [],
                       repeatKey: Bool = false, in view: CaptureOverlay) throws {
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: 0, windowNumber: view.window?.windowNumber ?? 0, context: nil, characters: key,
            charactersIgnoringModifiers: key, isARepeat: repeatKey, keyCode: code))
        view.keyDown(with: event)
        if code == 49 { view.keyUp(with: event) }
    }

    private func snapshot(_ name: String, _ view: CaptureOverlay) throws {
        guard let folder = ProcessInfo.processInfo.environment["STASH_CAPTURE_KEYS"] else { return }
        let root = URL(fileURLWithPath: folder, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        view.layoutSubtreeIfNeeded()
        #expect(view.window?.isVisible == false)
        let output = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width),
            pixelsHigh: Int(view.bounds.height), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        view.cacheDisplay(in: view.bounds, to: output)
        let png = try #require(output.representation(using: .png, properties: [:]))
        try png.write(to: root.appendingPathComponent(name + ".png"), options: .atomic)
    }

    @Test func prepareHiddenPanelsAndUseEachFrozenImageScale() async throws {
        _ = NSApplication.shared
        let picker = CapturePicker(mode: .region, cursor: false, shadow: false)
        let screens = [
            CapturePicker.Screen(id: 7, frame: CGRect(x: -800, y: 90, width: 800, height: 600), scale: 1),
            CapturePicker.Screen(id: 8, frame: CGRect(x: 0, y: 0, width: 960, height: 640), scale: 2)
        ]
        let (stages, _) = try await picker.prepare(screens, current: { screens }) { () }
        defer {
            for stage in stages { stage.panel.contentView = nil; stage.panel.close() }
        }
        #expect(stages.count == 2)
        for (screen, stage) in zip(screens, stages) {
            let view = stage.view
            #expect(!stage.panel.isVisible)
            #expect(view.bounds.size == screen.frame.size)
            #expect(!view.accessibilityPerformPress())
            try press(49, " ", in: view)
            #expect(!view.selection.isValid)
            let width = Int(screen.frame.width * screen.scale)
            let height = Int(screen.frame.height * screen.scale)
            let source = try CaptureTests.canvas(width, height)
            let image = try #require(source.makeImage())
            var crop: CGImage?
            view.install(image: image, candidates: []) { _, _, frozen in crop = frozen }
            #expect(stage.panel.makeFirstResponder(view))
            try press(49, " ", in: view)
            try press(124, "", .option, in: view)
            try press(36, in: view)
            #expect(crop?.width == width / 2 + 1 && crop?.height == height / 2)
            #expect(!stage.panel.isVisible)
        }
    }

    @Test func discardCancelledOrReconfiguredPickerBeforePresentation() async throws {
        _ = NSApplication.shared
        let picker = CapturePicker(mode: .region, cursor: false, shadow: false)
        let frame = CGRect(x: 0, y: 0, width: 960, height: 640)
        let screens = [CapturePicker.Screen(id: 8, frame: frame, scale: 2)]
        for current: [CapturePicker.Screen] in [
            [], [.init(id: 9, frame: frame, scale: 2)], [.init(id: 8, frame: frame, scale: 1)],
            [.init(id: 8, frame: frame.offsetBy(dx: -960, dy: 0), scale: 2)],
            [.init(id: 8, frame: frame.insetBy(dx: 20, dy: 20), scale: 2)]
        ] {
            await #expect(throws: CaptureFailure.self) {
                _ = try await picker.prepare(screens, current: { current }) { () }
            }
        }
        let started = AsyncStream<Void>.makeStream()
        let request = Task {
            _ = try await picker.prepare(screens, current: { screens }) {
                started.continuation.yield(())
                // Simulate a late system response even after cancellation.
                try? await Task.sleep(for: .seconds(5))
            }
        }
        for await _ in started.stream { break }
        request.cancel()
        started.continuation.finish()
        await #expect(throws: CancellationError.self) { try await request.value }
        picker.cancel = { Issue.record("A late screen change cancelled a new capture") }
        picker.record = { Issue.record("An old picker started a recording") }
        picker.dismiss()
        picker.cancel()
        picker.choose(.record)
    }

    /// Estimate independent setup and first paint against a simulated 50 ms
    /// frame producer. No real screenshot, global hotkey or compositor involved.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["STASH_CAPTURE_BENCHMARK"] == "1"))
    func offscreenPickerPerformance() async throws {
        _ = NSApplication.shared
        let source = try CaptureTests.canvas(2880, 1800)
        source.setFillColor(red: 0.9, green: 0.8, blue: 0.7, alpha: 1)
        source.fill(CGRect(x: 0, y: 0, width: source.width, height: source.height))
        let image = try #require(source.makeImage())
        let output = try CaptureTests.canvas(image.width, image.height)
        output.translateBy(x: 0, y: CGFloat(image.height))
        output.scaleBy(x: 2, y: -2)
        let graphics = NSGraphicsContext(cgContext: output, flipped: true)
        let screens = [CapturePicker.Screen(id: 8, frame: CGRect(origin: .zero, size: size), scale: 2)]
        let clock = ContinuousClock()
        for index in 0...12 {
            let started = clock.now
            let picker = CapturePicker(mode: .region, cursor: false, shadow: true)
            picker.record = { Issue.record("Unexpected recording") }
            picker.shortcutLabel = { _ in "⌃⌥4" }
            let (stages, ready) = try await picker.prepare(screens, current: { screens }) {
                try await Task.sleep(for: .milliseconds(50))
                return clock.now
            }
            let stage = try #require(stages.first)
            defer { stage.panel.contentView = nil; stage.panel.close() }
            let view = stage.view
            view.install(image: image, candidates: []) { _, _, _ in Issue.record("Unexpected submission") }
            let firstResponder = stage.panel.makeFirstResponder(view)
            view.refreshMode()
            view.layoutSubtreeIfNeeded()
            let laidOut = clock.now
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = graphics
            view.draw(view.bounds)
            NSGraphicsContext.restoreGraphicsState()
            let painted = clock.now
            try press(49, " ", in: view)
            let responded = clock.now
            print("Picker \(index) · frame \(started.duration(to: ready)) · ready \(started.duration(to: laidOut)) · draw \(laidOut.duration(to: painted)) · total \(started.duration(to: responded))")
            #expect(!stage.panel.isVisible && firstResponder)
            #expect(view.selection.pixels == CGRect(x: 720, y: 450, width: 1440, height: 900))
        }
    }

    @Test func keyboardCaptureCreatesAdjustsAndConfirmsOnlyOnExplicitReturn() throws {
        _ = NSApplication.shared
        let picker = CapturePicker(mode: .region, cursor: false, shadow: true)
        var cancelled = false
        picker.record = { Issue.record("A digit or repeated key triggered recording") }
        picker.cancel = { cancelled = true }
        picker.shortcutLabel = { $0 == .region ? "⌃⌥4" : $0 == .record ? "⇧⌘7" : nil }
        var captured = [CGImage]()
        let background = try desktop(recording: false)
        let view = CaptureOverlay(picker: picker, size: size, image: background,
                                  candidates: []) { _, _, image in
            if let image { captured.append(image) }
        }
        let panel = CapturePanel()
        defer { panel.contentView = nil; panel.close() }
        panel.setFrame(CGRect(origin: .zero, size: size), display: false)
        panel.contentView = view
        #expect(panel.makeFirstResponder(view))
        #expect(view.accessibilityHelp()?.contains("Esc") == true)
        try snapshot("Start", view)
        try press(44, "?", .shift, in: view)
        let guide = try #require(view.guide)
        #expect(view.bounds.contains(guide.frame))
        try snapshot("Keys", view)
        try press(36, in: view)
        #expect(!view.selection.isValid)
        try press(53, in: view)
        #expect(view.guide == nil)
        #expect(panel.firstResponder === view)
        #expect(!cancelled)
        try press(23, "5", in: view)
        try press(23, "5", [.command, .shift], in: view)
        try press(21, "4", [.command, .shift], in: view)
        try press(36, in: view)
        try press(36, repeatKey: true, in: view)
        #expect(captured.isEmpty)
        #expect(picker.mode == .region)
        #expect(view.selection.rect == CGRect(x: 360, y: 225, width: 720, height: 450))
        try press(51, in: view)
        #expect(!view.selection.isValid)
        try press(49, " ", in: view)
        try press(123, "", .shift, in: view)
        try press(124, "", [.shift, .option], in: view)
        try press(125, "", .option, in: view)
        let expected = CGRect(x: background.width / 4 - 10, y: background.height / 4,
                              width: background.width / 2 + 10, height: background.height / 2 + 1)
        #expect(view.selection.pixels == expected)
        try snapshot("Area", view)
        try press(76, in: view)
        #expect(captured.count == 1)
        #expect(captured.first?.width == Int(expected.width))
        #expect(captured.first?.height == Int(expected.height))
        try press(53, in: view)
        #expect(cancelled)
    }

    @Test func windowsCycleFromNoHoverAndSupportToolbarKeys() throws {
        _ = NSApplication.shared
        let picker = CapturePicker(mode: .window, cursor: false, shadow: true)
        picker.record = { Issue.record("Unexpected recording") }
        let candidates = [CaptureOverlay.Candidate(frame: selection, name: "Weekly active users"),
                          CaptureOverlay.Candidate(frame: CGRect(x: 70, y: 40, width: 1262, height: 681), name: "Reports")]
        var captured = [Int]()
        let view = CaptureOverlay(picker: picker, size: size, image: try desktop(recording: false),
                                  candidates: candidates) { index, _, _ in
            if let index { captured.append(index) }
        }
        let panel = CapturePanel()
        defer { panel.contentView = nil; panel.close() }
        panel.setFrame(CGRect(origin: .zero, size: size), display: false)
        panel.contentView = view
        #expect(view.hovered == nil)
        try press(124, in: view)
        #expect(view.hovered == 0)
        try press(48, "", .shift, in: view)
        #expect(view.hovered == 1)
        #expect((view.accessibilityValue() as? String)?.contains("Reports") == true)
        try press(48, in: view)
        try snapshot("Window", view)
        try press(1, "s", in: view)
        #expect(!picker.shadow)
        try press(8, "c", in: view)
        #expect(picker.cursor)
        for seconds in [3, 5, 10, 0] {
            try press(2, "d", in: view)
            #expect(picker.delay == seconds)
        }
        try press(36, in: view)
        #expect(captured == [0])
        #expect(CapturePicker.cycle(nil, count: 0, backwards: false) == nil)
        #expect(CapturePicker.cycle(nil, count: 3, backwards: true) == 2)
        #expect(CapturePicker.cycle(2, count: 3, backwards: false) == 0)
    }

    @Test func emptyWindowFallbackAndRecordingSelectionNeedConfirmation() throws {
        _ = NSApplication.shared
        let picker = CapturePicker(mode: .window, cursor: true, shadow: false)
        picker.modes = [.region, .window, .display]
        picker.forRecording = true
        var count = 0
        let view = CaptureOverlay(picker: picker, size: size, image: try desktop(recording: false),
                                  candidates: []) { _, _, _ in count += 1 }
        try press(36, in: view)
        #expect(picker.mode == .region)
        #expect(view.selection.isValid)
        try press(36, repeatKey: true, in: view)
        try press(36, "", .command, in: view)
        try press(21, "4", in: view)
        #expect(picker.mode == .region)
        #expect(count == 0)
        try press(20, "3", in: view)
        #expect(picker.mode == .display)
        #expect(count == 0)
        #expect(view.accessibilityPerformPress())
        #expect(count == 1)
    }

    @Test func smallScrollingAreaCanBeCorrectedWithoutClosingThePicker() throws {
        _ = NSApplication.shared
        let picker = CapturePicker(mode: .scroll, cursor: false, shadow: false)
        let image = try #require(CaptureTests.canvas(96, 96).makeImage())
        var rect: CGRect?
        let view = CaptureOverlay(picker: picker, size: CGSize(width: 96, height: 96), image: image,
                                  candidates: []) { _, box, _ in rect = box }
        try press(49, " ", in: view)
        try press(36, in: view)
        #expect(rect == nil)
        #expect((view.accessibilityValue() as? String)?.contains("64") == true)
        for _ in 0..<2 {
            try press(124, "", [.option, .shift], in: view)
            try press(125, "", [.option, .shift], in: view)
        }
        try press(36, in: view)
        #expect(rect == CGRect(x: 24, y: 24, width: 68, height: 68))
    }

    /// Every overlay style, both languages: hover and keyboard windows, full screen,
    /// scrolling, recording selection and Grab text, plus each toolbar mode.
    @Test func overlayStylesInBothLanguages() async throws {
        guard ProcessInfo.processInfo.environment["STASH_CAPTURE_KEYS"] != nil else { return }
        _ = NSApplication.shared
        let background = try desktop(recording: false)
        let candidates = [CaptureOverlay.Candidate(frame: selection, name: "Dashboard — Safari"),
                          CaptureOverlay.Candidate(frame: CGRect(x: 70, y: 40, width: 1262, height: 681), name: "Reports")]
        for language in ["en", "zh-Hans"] {
            let suffix = language == "en" ? "" : "-zh"
            try await inPreviewLanguage(language) {
                @MainActor func overlay(_ mode: CaptureMode, recording: Bool = false) -> (CaptureOverlay, CapturePanel) {
                    let picker = CapturePicker(mode: mode, cursor: false, shadow: true)
                    if recording {
                        picker.modes = [.region, .window, .display]
                        picker.forRecording = true
                    } else {
                        picker.record = {}
                        picker.shortcutLabel = { $0 == .region ? "⇧⌘4" : $0 == .record ? "⇧⌘7" : nil }
                    }
                    let view = CaptureOverlay(picker: picker, size: size, image: background, candidates: candidates) { _, _, _ in }
                    let panel = CapturePanel()
                    panel.setFrame(CGRect(origin: .zero, size: size), display: false)
                    panel.contentView = view
                    return (view, panel)
                }
                let (hover, hoverPanel) = overlay(.window)
                defer { hoverPanel.contentView = nil; hoverPanel.close() }
                let point = CGPoint(x: selection.midX, y: size.height - selection.midY)
                let move = try #require(NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
                    timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
                hover.mouseMoved(with: move)
                #expect(hover.hovered == 0)
                try snapshot("Window-Hover" + suffix, hover)
                let (screen, screenPanel) = overlay(.display)
                defer { screenPanel.contentView = nil; screenPanel.close() }
                screen.refreshMode(keyboard: true)
                try snapshot("Display" + suffix, screen)
                for (mode, name, recording) in [(CaptureMode.region, "Region", false), (.scroll, "Scrolling", false), (.text, "GrabText", false),
                                                (.region, "Record-Area", true)] {
                    let (view, panel) = overlay(mode, recording: recording)
                    defer { panel.contentView = nil; panel.close() }
                    try press(49, " ", in: view)
                    try snapshot(name + suffix, view)
                    let bar = try #require(view.subviews.first { $0 is NSHostingView<CaptureTools> })
                    #expect(abs(bar.frame.minY - view.selection.rect.maxY - 12) < 1)
                    #expect(bar.frame.height == 48)
                    #expect(panel.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
                }
                let (guide, guidePanel) = overlay(.region)
                defer { guidePanel.contentView = nil; guidePanel.close() }
                try press(44, "?", .shift, in: guide)
                try snapshot("Keys" + suffix, guide)
            }
        }
    }

    @Test func compactToolbarAndSelectionClearance() {
        _ = NSApplication.shared
        let picker = CapturePicker(mode: .window, cursor: true, shadow: true)
        picker.record = {}
        picker.delay = 10
        picker.shortcutLabel = { _ in "⌃⌥⇧⌘Space" }
        let small = NSHostingView(rootView: CaptureTools(picker: picker, capture: {}, compact: true))
        #expect(small.fittingSize.width < 510)
        let normal = NSHostingView(rootView: CaptureTools(picker: picker, capture: {}))
        #expect(normal.fittingSize.width < CaptureTools.compactWidth - 40)
        // Switching modes or cycling the delay must never resize the centered bar.
        let width = normal.fittingSize.width
        for mode in picker.modes where mode != .record {
            picker.mode = mode
            for _ in CapturePicker.delays {
                picker.cycleDelay()
                normal.layoutSubtreeIfNeeded()
                #expect(normal.fittingSize.width == width, "\(mode) · \(picker.delay)")
            }
        }
        picker.mode = .window
        let bounds = CGRect(origin: .zero, size: size)
        let bar = CGSize(width: width, height: 48)
        let bottom = CGRect(x: 510, y: 650, width: 390, height: 212)
        func barRect(for area: CGRect) -> CGRect {
            let inset = CaptureDecoration.toolbarInset(in: bounds, size: bar, avoiding: area)
            return CGRect(x: bounds.midX - bar.width / 2, y: bounds.maxY - inset - bar.height,
                          width: bar.width, height: bar.height)
        }
        #expect(barRect(for: selection).minY == selection.maxY + 12)
        #expect(barRect(for: bottom).maxY <= bottom.minY - 30 - 7 - 12)
        let tight = CGRect(x: 100, y: 200, width: 310, height: 632)
        #expect(barRect(for: tight).maxY == bounds.maxY - 8)
        #expect(barRect(for: tight.offsetBy(dx: 0, dy: 1)).maxY < tight.minY)
        #expect(CaptureMode.text.symbol == "text.viewfinder")
        for mode in picker.modes {
            #expect(NSImage(systemSymbolName: mode.symbol, accessibilityDescription: nil) != nil)
        }
        #expect(CaptureDecoration.toolbarInset(in: bounds, size: bar, avoiding: .zero) == 52)
        #expect(CaptureDecoration.toolbarInset(in: bounds, size: bar, avoiding: bounds) == 52)
    }

    @Test func actionTitlesDelayAndWindowNamesFollowTheDesign() {
        let picker = CapturePicker(mode: .region, cursor: true, shadow: true, freezeCursor: false)
        #expect(picker.cursor && !picker.frozenCursor)
        #expect(picker.title(for: .region) == local("Capture", "截取"))
        #expect(picker.title(for: .text) == local("Copy text", "复制文字"))
        #expect(picker.title(for: .translate) == local("Translate", "翻译"))
        picker.forRecording = true
        #expect(Set(CaptureMode.allCases.map(picker.title(for:))) == [local("Record", "录制")])
        #expect(picker.delayLabel == local("Off", "关闭"))
        picker.cycleDelay()
        #expect(picker.delay == 3 && picker.delayLabel == "3 s")
        #expect(CaptureOverlay.name(title: " Dashboard ", app: "Safari") == "Dashboard — Safari")
        #expect(CaptureOverlay.name(title: "Finder", app: "Finder") == "Finder")
        #expect(CaptureOverlay.name(title: nil, app: "Notes") == "Notes")
        #expect(CaptureOverlay.name(title: "Untitled\n draft", app: nil) == "Untitled draft")
    }

    @Test func controlsFitAndRemainAccessible() throws {
        _ = NSApplication.shared
        let picker = CapturePicker(mode: .region, cursor: false, shadow: true)
        picker.shortcutLabel = { _ in "⇧⌘4" }
        let tools = NSHostingView(rootView: CaptureTools(picker: picker, capture: {}))
        #expect(tools.fittingSize.height == 48)
        #expect((500...680).contains(tools.fittingSize.width))
        let session = RecordingSession()
        session.options.microphone = true
        session.options.shortcuts = true
        #expect(session.supports(.microphone))
        #expect(!session.supports(.camera))
        #expect(session.supports(.clicks))
        let bar = NSHostingView(rootView: RecordingControls(session: session))
        #expect(bar.fittingSize.height == 48)
        #expect((300...355).contains(bar.fittingSize.width))
        guard let folder = ProcessInfo.processInfo.environment["STASH_SNAPSHOTS"], !folder.isEmpty else { return }
        let root = URL(fileURLWithPath: folder, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var box = Selection(size: size, scale: 1)
        box.rect = selection
        let background = try desktop(recording: false)
        let inset = CaptureDecoration.toolbarInset(in: CGRect(origin: .zero, size: size), size: tools.fittingSize, avoiding: selection)
        try render(to: root.appendingPathComponent("Capture.png"), background: background, bar: tools,
                   top: size.height - inset - tools.fittingSize.height) {
            CaptureDecoration.selection(bounds: $0, area: selection, handles: box.handles, image: background,
                                        pointer: .init(x: selection.maxX, y: selection.maxY), action: picker.actionTitle)
        }
        try render(to: root.appendingPathComponent("Recording.png"), background: desktop(recording: true), bar: bar, top: 722) {
            CaptureDecoration.recording(bounds: $0, area: target, pixels: CGSize(width: 1840, height: 1120), fps: 30, paused: false)
        }
    }

    /// The paused recording bar, the scrolling controls and every toolbar mode, in both languages.
    @Test func barsInBothLanguages() async throws {
        guard let folder = ProcessInfo.processInfo.environment["STASH_SNAPSHOTS"], !folder.isEmpty else { return }
        _ = NSApplication.shared
        let root = URL(fileURLWithPath: folder, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for language in ["en", "zh-Hans"] {
            let suffix = language == "en" ? "" : "-zh"
            try await inPreviewLanguage(language) {
                let session = RecordingSession()
                session.options.microphone = true
                session.options.shortcuts = true
                for paused in [false, true] {
                    session.paused = paused
                    let bar = NSHostingView(rootView: RecordingControls(session: session))
                    let state = paused ? "Recording-Paused" : "Recording-Active"
                    try render(to: root.appendingPathComponent(state + suffix + ".png"),
                               background: desktop(recording: true), bar: bar, top: 722) {
                        CaptureDecoration.recording(bounds: $0, area: target, pixels: CGSize(width: 1840, height: 1120),
                                                    fps: 30, paused: paused)
                    }
                }
                let scroll = ScrollCapture()
                scroll.height = 2140
                let background = try desktop(recording: false)
                for warning in [nil, local("No overlap. Scroll back, then retry.", "未匹配到重叠区域，请向上滚回后重试。")] {
                    scroll.warning = warning
                    let controls = NSHostingView(rootView: ScrollControls(session: scroll))
                    let name = (warning == nil ? "Scroll" : "Scroll-Warning") + suffix
                    try render(to: root.appendingPathComponent(name + ".png"), background: background, bar: controls,
                               top: selection.maxY + 14) { _ in CaptureDecoration.scrollOutline(selection) }
                }
                // One row per mode, then the compact bar used below 900 pt.
                let pickers = CaptureMode.allCases.filter { $0 != .record }.map { mode in
                    let picker = CapturePicker(mode: mode, cursor: mode == .window, shadow: true)
                    picker.record = {}
                    picker.delay = mode == .display ? 5 : 0
                    picker.shortcutLabel = { $0 == .region ? "⇧⌘4" : $0 == .window ? "⇧⌘5" : nil }
                    return picker
                }
                let rows = VStack(alignment: .leading, spacing: 12) {
                    ForEach(pickers.indices, id: \.self) { CaptureTools(picker: pickers[$0], capture: {}) }
                    CaptureTools(picker: pickers[0], capture: {}, compact: true)
                }.padding(16).background(Color(white: 0.42))
                let host = NSHostingView(rootView: rows)
                host.frame = CGRect(origin: .zero, size: host.fittingSize)
                host.layoutSubtreeIfNeeded()
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try #require(bitmap.representation(using: .png, properties: [:]))
                    .write(to: root.appendingPathComponent("Toolbars\(suffix).png"), options: .atomic)
            }
        }
    }

    private func render(to file: URL, background: CGImage, bar: NSView, top: CGFloat,
                        decoration: @escaping (CGRect) -> Void) throws {
        let bounds = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
        defer { window.contentView = nil; window.close() }
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        let base = NSImageView(frame: bounds)
        base.image = NSImage(size: size, flipped: true) { rect in
            NSImage(cgImage: background, size: rect.size).draw(in: rect, from: .zero, operation: .copy,
                                                              fraction: 1, respectFlipped: true, hints: nil)
            decoration(rect)
            return true
        }
        window.contentView = base
        base.addSubview(bar)
        let fit = bar.fittingSize
        bar.frame = CGRect(x: (size.width - fit.width) / 2, y: base.isFlipped ? top : size.height - top - fit.height,
                           width: fit.width, height: fit.height)
        bar.wantsLayer = true
        bar.layer?.masksToBounds = false
        bar.layer?.shadowRadius = 18
        bar.layer?.shadowOffset = CGSize(width: 0, height: -9)
        bar.layer?.shadowOpacity = 0.32
        base.layoutSubtreeIfNeeded()
        #expect(!window.isVisible)
        let bitmap = try #require(base.bitmapImageRepForCachingDisplay(in: bounds))
        base.cacheDisplay(in: bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: file, options: .atomic)
    }

    func desktop(recording: Bool) throws -> CGImage {
        let canvas = NSImage(size: size, flipped: true) { rect in
            func color(_ value: Int) -> NSColor {
                NSColor(srgbRed: CGFloat(value >> 16) / 255, green: CGFloat((value >> 8) & 255) / 255,
                        blue: CGFloat(value & 255) / 255, alpha: 1)
            }
            func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ fill: Int, _ r: CGFloat = 0) {
                color(fill).setFill()
                NSBezierPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r).fill()
            }
            func label(_ text: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ bold: Bool = false,
                       _ ink: Int = 0x1d2232) {
                text.draw(at: CGPoint(x: x, y: y), withAttributes: [
                    .font: NSFont.systemFont(ofSize: size, weight: bold ? .bold : .regular),
                    .foregroundColor: color(ink)
                ])
            }
            box(0, 0, rect.width, rect.height, 0xcbd0d7)
            if recording {
                box(259, 119, 924, 564, 0xf3f4f6, 5)
                box(260, 120, 922, 46, 0xffffff, 5)
                box(278, 132, 22, 22, 0x1d2232, 6)
                label("Onboarding · Simulator", 312, 133, 14, true)
                box(288, 196, 260, 440, 0xffffff, 26)
                label("Welcome back", 310, 226, 20, true)
                box(310, 261, 175, 8, 0xe7e9ed, 4)
                box(310, 280, 132, 8, 0xe7e9ed, 4)
                box(310, 567, 218, 40, 0x1d2232, 10)
                label("Continue", 390, 579, 13, false, 0xffffff)
                box(450, 572, 34, 34, 0xdc653c, 17)
                box(452, 574, 30, 30, 0x663f36, 15)
                box(570, 196, 583, 146, 0xffffff, 12)
                label("Get set up", 590, 215, 15, true)
                for (index, name) in ["Create your account", "Connect a workspace", "Invite your team"].enumerated() {
                    let y = CGFloat(245 + index * 30)
                    box(590, y, 18, 18, index < 2 ? 0x1d7d4a : 0xe7e9ed, 9)
                    if index < 2 { label("✓", 594, y + 1, 11, true, 0xffffff) }
                    label(name, 618, y, 13)
                }
                box(570, 354, 583, 139, 0xffffff, 12)
                label("Invite your team", 590, 374, 15, true)
                box(590, 401, 542, 36, 0xdcdfe6, 9)
                box(591, 402, 540, 34, 0xffffff, 9)
                label("name@company.com", 602, 410, 13, false, 0x505667)
                for (index, name) in ["Design", "Engineering", "Support"].enumerated() {
                    let x = CGFloat(590 + 100 * index)
                    box(x, 447, 92, 26, 0xedeff4, 6)
                    label(name, x + 10, 452, 12)
                }
                box(666, 608, 110, 48, 0x333438, 12)
                label("⌘ ⇧ R", 683, 619, 21, true, 0xffffff)
            } else {
                box(70, 40, 1262, 681, 0xf4f5f8, 12)
                for i in 0..<3 { box(CGFloat(86 + 19 * i), 54, 11, 11, 0xd5d9de, 6) }
                box(484, 48, 490, 22, 0xe6e8ed, 6)
                box(90, 98, 136, 12, 0x282d39, 4)
                for (i, width) in [156, 116, 146].enumerated() { box(90, CGFloat(122 + 19 * i), CGFloat(width), 7, 0xccced5, 4) }
                for column in 0..<3 {
                    for (y, h) in [(104, 92), (215, 251)] {
                        let x = CGFloat(370 + column * 317)
                        box(x, CGFloat(y), 300, CGFloat(h), 0xd8dbe3, 10)
                        box(x + 1, CGFloat(y + 1), 298, CGFloat(h - 2), 0xf4f5f8, 9)
                    }
                }
                box(370, 485, 934, 204, 0xd8dbe3, 10)
                box(371, 486, 932, 202, 0xf4f5f8, 9)
                box(336, 156, 618, 352, 0xffffff)
                label("Weekly active users", 356, 179, 14, true)
                label("Last 6 weeks", 504, 181, 12, false, 0x505667)
                label("24.8k", 834, 172, 21, true)
                label("+18%", 900, 180, 12, true, 0x1d7d4a)
                box(336, 217, 618, 1, 0xe7e9ed)
                for (i, value) in [86, 134, 104, 184, 152, 120].enumerated() {
                    let x = CGFloat(350 + 102 * i)
                    box(x, CGFloat(451 - value), 90, CGFloat(value), [0xf5d5c7, 0xf2b699, 0xf5d5c7, 0xed7446, 0xf2b699, 0xf5d5c7][i], 3)
                    label(["Oct 27", "Nov 3", "Nov 10", "Nov 17", "Nov 24", "Dec 1"][i], x + 28, 468, 11)
                }
            }
            return true
        }
        return try #require(canvas.cgImage(forProposedRect: nil, context: nil, hints: nil))
    }
}

@MainActor
struct RecordingSetupPreview {
    @Test func recordingOptionsPersistBetweenSessions() throws {
        let name = "StashCaptureTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let first = RecordingSession(defaults: defaults)
        #expect(first.options == RecordingOptions())
        first.options.mode = .window
        first.options.fps = 60
        first.options.microphone = true
        first.options.clicks = false
        #expect(RecordingSession(defaults: defaults).options == first.options)
        // A session without a store, as in previews and tests, never reads or writes one.
        let detached = RecordingSession()
        detached.options.camera = true
        #expect(RecordingSession(defaults: defaults).options == first.options)
        defaults.set(["mode": "scroll", "fps": 24, "camera": "yes"], forKey: RecordingOptions.defaultsKey)
        #expect(RecordingOptions(defaults: defaults) == RecordingOptions())
    }

    @Test func recordingBarStaysOutsideTheRecordedArea() {
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 875)
        let size = CGSize(width: 340, height: 48)
        let middle = CGRect(x: 400, y: 300, width: 600, height: 300)
        let below = CapturePanel.barFrame(size: size, around: middle, in: visible)
        #expect(below.maxY <= middle.minY && abs(below.midX - middle.midX) < 1)
        // A selection that reaches the bottom of the screen gets the bar above it.
        let bottom = CGRect(x: 400, y: 0, width: 600, height: 500)
        let above = CapturePanel.barFrame(size: size, around: bottom, in: visible)
        #expect(above.minY >= bottom.maxY && !above.intersects(bottom) && visible.contains(above))
        // Only a full screen leaves no room, and the bar still stays on screen.
        let full = CapturePanel.barFrame(size: size, around: visible, in: visible)
        #expect(visible.insetBy(dx: 8, dy: 8).contains(full))
        let edge = CapturePanel.barFrame(size: size, around: CGRect(x: 1400, y: 400, width: 40, height: 100), in: visible)
        #expect(edge.maxX <= visible.maxX - 8 && edge.maxY <= 400)
    }

    @Test func returningFromPrivacySettingsOnlyClearsAnAuthorizedWarning() {
        _ = NSApplication.shared
        let session = RecordingSession()
        session.options.shortcuts = true
        var grants = Set<CapturePermission>()
        var checked = [CapturePermission]()
        let access = CaptureAuthorization(status: { kind in
            checked.append(kind)
            return grants.contains(kind) ? .authorized : .denied
        }, request: { _ in Issue.record("Unexpected permission request"); return false })
        for denied in CapturePermission.allCases {
            session.setupFailed(denied)
            grants = Set(CapturePermission.allCases).subtracting([denied])
            session.recheckPermission(using: access)
            #expect(session.permission == denied && session.warning == denied.localizedDescription)
            grants.insert(denied)
            session.recheckPermission(using: access)
            #expect(session.permission == nil && session.warning == nil)
            #expect(session.options.shortcuts && !session.busy)
        }
        #expect(checked == CapturePermission.allCases.flatMap { [$0, $0] })
        session.setupFailed(CaptureFailure("Unrelated failure", "其他错误"))
        let warning = session.warning
        session.recheckPermission(using: access)
        #expect(warning != nil && session.warning == warning)
    }

    @Test func setupAndPermissionRecovery() async throws {
        _ = NSApplication.shared
        let session = RecordingSession()
        try await renderSetup("Setup", session)
        session.options.shortcuts = true
        session.options.camera = true
        session.options.microphone = true
        for denied in CapturePermission.allCases {
            session.setupFailed(denied)
            #expect(session.permission == denied)
            #expect(session.warning == denied.localizedDescription)
            try await renderSetup("Setup-\(denied.rawValue)", session)
            if denied == .screen { continue }
            let option: WritableKeyPath<RecordingOptions, Bool> = denied == .microphone ? \.microphone :
                denied == .camera ? \.camera : \.shortcuts
            session.options[keyPath: option] = false
            #expect(session.permission == nil)
            #expect(session.warning == nil)
            session.options[keyPath: option] = true
        }
        guard ProcessInfo.processInfo.environment["STASH_CAPTURE_STATES"] != nil else { return }
        try await inPreviewLanguage("zh-Hans") {
            try await renderSetup("Setup-zh", RecordingSession())
            let denied = RecordingSession()
            denied.options.microphone = true
            denied.setupFailed(CapturePermission.microphone)
            try await renderSetup("Setup-Microphone-zh", denied)
            let recovery = RecordingSession()
            recovery.warning = "无法读取视频轨道。"
            try await renderPanel("RecordingRecovery-zh", RecordingRecovery(session: recovery), width: 432)
            var quality = RecordingQuality()
            quality.screen.record(.written(composited: false))
            quality.screen.record(.writerBusy)
            try await renderPanel("RecordingQuality-zh", RecordingQualityView(quality: quality)
                .frame(width: 662, height: 362), width: 682)
        }
    }

    private func renderSetup(_ name: String, _ session: RecordingSession) async throws {
        try await renderPanel(name, RecordingSetup(session: session), width: 460, session: session)
    }

    private func renderPanel<V: View>(_ name: String, _ content: V, width: CGFloat,
                                      session: RecordingSession? = nil) async throws {
        let panel = CapturePanel()
        let host = NSHostingView(rootView: content
            .padding(10).background(Color.captureSurface, in: RoundedRectangle(cornerRadius: 14))
            .tint(.captureAccent).preferredColorScheme(.dark))
        panel.contentView = host
        defer { panel.contentView = nil; panel.close() }
        let size = host.fittingSize
        panel.setFrame(CGRect(origin: .zero, size: size), display: false)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(40))
        #expect(!panel.isVisible)
        #expect(size.width == width)
        #expect(size.height <= 530)
        if let folder = ProcessInfo.processInfo.environment["STASH_CAPTURE_STATES"] {
            let root = URL(fileURLWithPath: folder, isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let output = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: output)
            try #require(output.representation(using: .png, properties: [:]))
                .write(to: root.appendingPathComponent(name + ".png"))
        }
        if name == "Setup", let session {
            var heights = [Bool: CGFloat]()
            for enabled in [true, false] {
                session.options.shortcuts = enabled
                try await Task.sleep(for: .milliseconds(45))
                host.layoutSubtreeIfNeeded()
                heights[enabled] = host.fittingSize.height
                #expect(host.bounds.height + 1 >= host.fittingSize.height)
            }
            // The Accessibility note appears only with Show shortcuts on and access missing.
            #expect((heights[false] ?? 0) <= (heights[true] ?? 0) + 1)
        }
    }
}

/// Render snapshots in another language. Only for the serial preview run: the override is process-wide.
@MainActor func inPreviewLanguage(_ language: String, _ body: @MainActor () async throws -> Void) async rethrows {
    let defaults = UserDefaults.standard
    let previous = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
    var next = previous
    next["AppleLanguages"] = [language]
    defaults.setVolatileDomain(next, forName: UserDefaults.argumentDomain)
    defer { defaults.setVolatileDomain(previous, forName: UserDefaults.argumentDomain) }
    try await body()
}
