import AppKit
import Carbon.HIToolbox
import SwiftUI
import Testing
@testable import StashEditor

private func mark(_ tool: Tool = .rectangle) -> Layer {
    Layer(tool: tool, points: [CGPoint(x: 16, y: 12), CGPoint(x: 92, y: 40)])
}

@MainActor @Test func inProgressEditorOperationsPreventClosingEvenBeforeMarkupIsDirty() throws {
    let session = EditingSession(image: try fixture()) { _, _ in Issue.record("Unexpected save") }
    #expect(!session.dirty && !session.hasPendingOperation)
    session.editingText = true
    #expect(session.hasPendingOperation)
    session.editingText = false
    session.hasMaskDraft = true
    #expect(session.hasPendingOperation)
    session.hasMaskDraft = false
    session.exporting = true
    #expect(session.hasPendingOperation)
    session.exporting = false
    #expect(!session.hasPendingOperation)
}

@Test func layerRoundTrip() throws {
    var state = Markup(backdrop: Backdrop(paper: Ink(0x305080), padding: 14, radius: 5, shadow: .soft, aspect: .wide))
    for tool in Tool.allCases where tool != .select {
        var layer = mark(tool)
        if tool == .counter { layer.label = "1" }
        if tool == .text { layer.label = "获取更新 · Update" }
        state.put(layer)
    }
    let opened = try Markup.restore(JSONEncoder().encode(state))
    #expect(opened == state)
    #expect(opened.nextNumber == 2)
    let output = try Renderer(fixture(), opened).render(scale: 2)
    #expect(output.width == 208)
    #expect(output.height == 118)
}

@Test func invalidLayersAreNotOverwritten() throws {
    var bad = mark()
    bad.points = []
    let bytes = try JSONEncoder().encode(Markup(layers: [bad]))
    #expect(throws: ImageError.self) { try Markup.restore(bytes) }
    #expect(throws: DecodingError.self) { try Markup.restore(Data()) }
}

@Test func reopeningRejectsIneffectiveMasksAndCrop() throws {
    let size = CGSize(width: 256, height: 128)
    for tool in [Tool.conceal, .blur, .mosaic, .crop] {
        for points in [[CGPoint.zero, CGPoint(x: 42, y: 0)],
                       [CGPoint(x: 256, y: 0), CGPoint(x: 350, y: 44)]] {
            let doc = Markup(layers: [Layer(tool: tool, points: points)])
            let bytes = try JSONEncoder().encode(doc)
            #expect(throws: ImageError.self) { try Markup.restore(bytes, imageSize: size) }
        }
    }
    var high = mark(.counter)
    high.label = String(Int.max - 1)
    let reopened = try Markup.restore(JSONEncoder().encode(Markup(layers: [high])))
    #expect(reopened.nextNumber == 1)
}

@Test func viewportRoundTrip() {
    let document = Markup(backdrop: Backdrop(padding: 20), layers: [mark(.crop)])
    let composition = Composition(imageSize: CGSize(width: 300, height: 200), markup: document)
    let view = Viewport(composition, in: CGRect(x: 0, y: 0, width: 1000, height: 800),
                        zoom: 2, pan: CGSize(width: -76, height: 21))
    let point = CGPoint(x: 59, y: 14)
    let roundTrip = view.pixel(view.point(point))
    #expect(abs(roundTrip.x - point.x) < 0.0001)
    #expect(abs(roundTrip.y - point.y) < 0.0001)
}

@Test func maskDoesNotLeakOriginalPixels() throws {
    let source = try fixture()
    let original = try pixels(source)
    for tool in [Tool.conceal, .mosaic, .blur] {
        let layer = Layer(tool: tool, points: [CGPoint.zero, CGPoint(x: 200, y: 40)])
        let edited = try Renderer(source, Markup(layers: [layer])).render()
        let file = try ImageFormat.png.encode(edited)
        let output = try pixels(decodeImage(file))
        #expect(output.prefix(4 * 180) != original.prefix(4 * 180))
        #expect(output.suffix(4 * 256) == original.suffix(4 * 256))
        #expect(file.range(of: Data(layer.id.uuidString.utf8)) == nil)
    }
    #expect(try pixels(source) == original)
}

@Test func cropUsesTopLeftPixels() throws {
    let original = try fixture()
    let layer = Layer(tool: .crop, points: [CGPoint(x: 7, y: 0), CGPoint(x: 55, y: 8)])
    let next = try Renderer(original, Markup(layers: [layer])).render()
    let expected = try #require(original.cropping(to: layer.box))
    #expect(try pixels(next) == pixels(expected))
}

@MainActor
@Test func editSaveAndReopen() throws {
    let original = try fixture()
    var bytes: Data?
    let session = EditingSession(image: original) { _, data in bytes = data }
    session.choose(.counter)
    session.add(at: CGPoint(x: 40, y: 40))
    session.add(at: CGPoint(x: 88, y: 40))
    #expect(session.markup.layers.map(\.label) == ["1", "2"])
    session.beginEdit()
    session.setWidth(6)
    session.setWidth(10)
    session.endEdit()
    session.undo()
    #expect(session.selected?.width == 4)
    session.redo()
    #expect(session.selected?.width == 10)
    #expect(session.dirty)
    #expect(session.save())
    #expect(!session.dirty)
    let opened = try Markup.restore(bytes)
    #expect(opened == session.markup)
    session.removeSelected()
    #expect(session.markup.layers.count == 1)
    session.undo()
    #expect(session.markup == opened)
}

@MainActor
@Test func undoAndRedoKeepTheActiveToolAndOnlyLiveSelections() throws {
    let session = EditingSession(image: try fixture()) { _, _ in }
    session.choose(.rectangle)
    let first = Layer(tool: .rectangle, points: [CGPoint(x: 10, y: 10), CGPoint(x: 60, y: 40)])
    session.edit { $0.put(first) }
    session.selection = first.id
    session.setWidth(9)
    session.setInk(Ink.paints[3])
    session.undo()
    #expect(session.tool == .rectangle)
    #expect(session.selection == first.id)
    #expect(session.selected?.ink == Ink.paints[0])
    // The next shape keeps the ink and width the user picked, not the restored layer's.
    #expect(session.ink == Ink.paints[3])
    #expect(session.width == 9)
    session.undo()
    session.undo()
    #expect(session.markup.layers.isEmpty)
    #expect(session.selection == nil)
    #expect(session.tool == .rectangle)
    session.redo()
    #expect(session.markup.layers == [first])
    #expect(session.selection == nil)
    #expect(session.tool == .rectangle)
}

@MainActor
@Test func exportScaleMatchesTheRetainResolutionSetting() async throws {
    let suite = "stash-editor-tests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let source = try fixture(width: 301, height: 128)
    let plain = EditingSession(image: source, defaults: defaults) { _, _ in }
    #expect(plain.format == .png)
    #expect(plain.scale == 2)
    defaults.set("jpeg", forKey: "format")
    defaults.set(false, forKey: "retina")
    let session = EditingSession(image: source, defaults: defaults) { _, _ in }
    #expect(session.format == .jpeg)
    #expect(session.scale == 1)
    #expect(session.outputSize(scale: 2) == CGSize(width: 301, height: 128))
    #expect(session.outputSize(scale: 1) == CGSize(width: 150, height: 64))
    let standard = EditingSession(image: source, pixelsPerPoint: 1, defaults: defaults) { _, _ in }
    #expect(standard.outputSize(scale: 1) == CGSize(width: 301, height: 128))

    // A 1× export is made from the flattened image, so a redaction stays fully opaque.
    session.edit { $0.put(Layer(tool: .conceal, points: [CGPoint(x: 0, y: 0), CGPoint(x: 64, y: 32)])) }
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("out.png")
    #expect(await session.export(to: url, format: .png, scale: 1))
    let output = try decodeImage(Data(contentsOf: url))
    #expect(output.width == 150 && output.height == 64)
    let masked = try pixels(#require(output.cropping(to: CGRect(x: 0, y: 0, width: 31, height: 15))))
    for i in stride(from: 0, to: masked.count, by: 4) {
        #expect(masked[i] < 32 && masked[i + 3] == 255)
    }
}

@Test func detectPrivateTextAndMapVisionCoordinates() {
    #expect(Redaction.containsSensitiveText("person@sample.example"))
    #expect(Redaction.containsSensitiveText("token = 123456abcdef"))
    #expect(Redaction.containsSensitiveText("密钥： 测试密钥"))
    #expect(!Redaction.containsSensitiveText("API token documentation"))
    #expect(!Redaction.containsSensitiveText("keyboard shortcut"))
    let region = Redaction.box(for: CGRect(x: 0, y: 0.75, width: 0.5, height: 0.25),
                               size: CGSize(width: 100, height: 100))
    #expect(region == CGRect(x: 0, y: 0, width: 55, height: 30))
}

@MainActor
@Test func suggestedMasksAreAnUndoableBatch() throws {
    let session = EditingSession(image: try fixture()) { _, _ in }
    session.suggestions = [CGRect(x: 0, y: 0, width: 40, height: 14),
                           CGRect(x: 0, y: 40, width: 32, height: 10)]
    session.coverSuggestions()
    #expect(session.markup.layers.map(\.tool) == [.conceal, .conceal])
    #expect(session.suggestions.isEmpty)
    session.undo()
    #expect(session.markup.layers.isEmpty)
}

@MainActor
@Test func cancellationDoesNotPublishSuggestions() async throws {
    let session = EditingSession(image: try fixture()) { _, _ in }
    session.scan()
    #expect(session.scanning)
    session.cancelScan()
    await Task.yield()
    #expect(!session.scanning)
    #expect(session.suggestions.isEmpty)
    #expect(session.message == nil)
}

@MainActor
@Test func saveFailureKeepsChangesAvailableForRetry() throws {
    var fail = true
    let session = EditingSession(image: try fixture()) { _, _ in
        if fail { throw CocoaError(.fileWriteOutOfSpace) }
    }
    session.choose(.counter)
    session.add(at: CGPoint(x: 44, y: 44))
    let before = session.markup
    #expect(!session.save())
    #expect(session.message != nil)
    #expect(session.dirty)
    #expect(session.markup == before)
    fail = false
    #expect(session.save())
    #expect(!session.dirty)
}

@MainActor
@Test func automaticBlurIsAnIndependentUndoableLayer() throws {
    let manual = mark(.blur)
    let session = EditingSession(image: try fixture(), markup: Markup(layers: [manual])) { _, _ in }
    session.suggestions = [CGRect(x: 12, y: 45, width: 120, height: 18)]
    session.coverSuggestions(blur: true)
    #expect(session.autoBlurred)
    #expect(session.annotations == [manual])
    let opened = try Markup.restore(JSONEncoder().encode(session.markup))
    #expect(opened.layers.last?.automatic == true)
    session.toggleBlur()
    #expect(!session.autoBlurred)
    #expect(session.markup.layers == [manual])
    session.undo()
    #expect(session.markup == opened)
}

@Test func automatedBlurCannotReplaceManualRedaction() throws {
    let image = try fixture()
    let mask = mark(.conceal)
    var automatic = mark(.blur)
    automatic.automatic = true
    let manual = try Renderer(image, Markup(layers: [mask])).render()
    let combined = try Renderer(image, Markup(layers: [mask, automatic])).render()
    #expect(try pixels(manual) == pixels(combined))
}

@Test func solidRedactionsDoNotFeedOverlappingEffects() throws {
    let image = try fixture()
    // The first row is brightly coloured, the next transparent. After a solid redaction
    // neither those pixels nor the colour of neighboring blurred cells may depend on them.
    let mask = Layer(tool: .conceal, points: [.zero, CGPoint(x: 71, y: 17)])
    let sanitized = try Renderer(image, Markup(layers: [mask])).render()
    for tool in [Tool.blur, .mosaic] {
        let effect = Layer(tool: tool, points: [CGPoint(x: 12, y: 0), CGPoint(x: 128, y: 31)])
        for scale in [1, 2] {
            let expected = try Renderer(sanitized, Markup(layers: [effect, mask])).render(scale: scale)
            for layers in [[effect, mask], [mask, effect]] {
                let actual = try Renderer(image, Markup(layers: layers)).render(scale: scale)
                #expect(try pixels(actual) == pixels(expected))
            }
        }
    }
}

@Test func roundedCropDoesNotExposePixelsAtTheEdgeOfARedaction() throws {
    let image = try fixture()
    let mask = Layer(tool: .conceal, points: [CGPoint(x: 48, y: 70), CGPoint(x: 100, y: 111)])
    let crop = Layer(tool: .crop, points: [CGPoint(x: 48, y: 70), CGPoint(x: 201, y: 111)])
    let sanitized = try Renderer(image, Markup(layers: [mask])).render()
    let markup = Markup(backdrop: Backdrop(radius: 18), layers: [crop, mask])
    for scale in [1, 2] {
        let expected = try Renderer(sanitized, markup).render(scale: scale)
        let actual = try Renderer(image, markup).render(scale: scale)
        #expect(try pixels(expected) == pixels(actual))
    }
}

@MainActor
@Test func scanInProgressCannotSaveUnsafePreview() throws {
    var saved = false
    let session = EditingSession(image: try fixture()) { _, _ in saved = true }
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.setString("synthetic", forType: .string)
    session.scan(autoBlur: true)
    defer { session.cancelScan() }
    #expect(!session.save())
    #expect(!session.copy(to: board))
    #expect(board.string(forType: .string) == "synthetic")
    #expect(!saved)
}

@MainActor
@Test func copyExportAndReopenUseTheSameCommittedMasks() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("out.png")
    let previous = Data("previous".utf8)
    try previous.write(to: file)
    let source = try fixture()
    let original = try pixels(source)
    var bytes: Data?
    var flattened: CGImage?
    let session = EditingSession(image: source) { image, layers in
        flattened = image
        bytes = layers
    }
    session.edit {
        $0.put(Layer(tool: .crop, points: [CGPoint(x: 4, y: 2), CGPoint(x: 244, y: 116)]))
    }
    session.suggestions = [CGRect(x: 15, y: 63, width: 96, height: 50)]
    #expect(!session.save())
    #expect(bytes == nil)
    #expect(!session.copy(to: board))
    #expect(await !session.export(to: file, format: .png, scale: 1))
    #expect(try Data(contentsOf: file) == previous)
    session.coverSuggestions()
    session.edit {
        $0.put(Layer(tool: .mosaic, points: [CGPoint(x: 30, y: 61), CGPoint(x: 130, y: 113)]))
    }
    #expect(session.save())
    let saved = try #require(flattened)
    #expect(session.copy(to: board))
    // AppKit may synthesize TIFF and legacy bitmap aliases for a PNG.
    #expect(board.availableType(from: [.string, .fileURL, .URL, .init("public.json")]) == nil)
    let png = try #require(board.data(forType: .png))
    #expect(try pixels(decodeImage(png)) == pixels(saved))
    let opened = try Markup.restore(bytes, imageSize: source.pixelSize)
    #expect(opened == session.markup)
    let reopened = EditingSession(image: source, markup: opened) { _, _ in }
    #expect(try pixels(reopened.renderer.render()) == pixels(saved))
    for format in ImageFormat.allCases {
        for scale in [1, 2] {
            let url = directory.appendingPathComponent("out.\(format.rawValue)")
            #expect(await reopened.export(to: url, format: format, scale: scale))
            let data = try Data(contentsOf: url)
            let output = try decodeImage(data)
            // 2× keeps the captured pixels. 1× is half of them, in points.
            #expect(output.width == 120 * scale)
            #expect(output.height == 57 * scale)
            let center = try #require(output.cropping(to: CGRect(x: 26 * scale, y: 41 * scale, width: 1, height: 1)))
            let pixel = try pixels(center)
            #expect(pixel[3] == 255)
            #expect(pixel.prefix(3).allSatisfy { $0 < 48 })
            for layer in opened.layers {
                #expect(data.range(of: Data(layer.id.uuidString.utf8)) == nil)
            }
        }
    }
    reopened.select(opened.layers.first { $0.tool == .mosaic })
    reopened.removeSelected()
    #expect(reopened.dirty)
    reopened.undo()
    #expect(!reopened.dirty)
    #expect(try pixels(source) == original)
}

@MainActor
@Test func automaticMasksAreNotEditableThroughLayerShortcuts() throws {
    var auto = mark(.blur)
    auto.automatic = true
    let label = mark(.text)
    let other = mark(.ellipse)
    let session = EditingSession(image: try fixture(), markup: Markup(layers: [label, auto, other])) { _, _ in }
    session.select(label)
    session.nextLayer(step: 1)
    #expect(session.selected == other)
    session.nextLayer(step: -1)
    #expect(session.selected == label)
}

/// Deliver only to this test window. Never dispatch to NSApplication or the active app.
@MainActor
private func press(_ window: NSWindow, _ code: Int, _ text: String, _ flags: NSEvent.ModifierFlags = []) throws {
    let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                              timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                              characters: text, charactersIgnoringModifiers: text,
                                              isARepeat: false, keyCode: UInt16(code)))
    if !window.performKeyEquivalent(with: event) {
        let canvas = try #require(window.firstResponder as? MarkupCanvas)
        canvas.keyDown(with: event)
    }
}

@MainActor
@Test func keyboardOnlyRedactionInZoomedWindow() throws {
    _ = NSApplication.shared
    let original = try fixture(width: 450, height: 280)
    var savedLayers: Data?
    var output: CGImage?
    let session = EditingSession(image: original) { image, data in output = image; savedLayers = data }
    let window = EditorController.makeWindow(for: session, size: CGSize(width: 900, height: 540))
    defer { window.contentView = nil; window.close() }
    let host = try #require(window.contentView)
    host.layoutSubtreeIfNeeded()
    let canvas = try #require(canvasIn(host))
    window.makeFirstResponder(nil)
    try press(window, kVK_ANSI_Slash, "/", .command)
    #expect(session.showingShortcuts)
    #expect(window.firstResponder === canvas)
    try press(window, kVK_Escape, "\u{1b}")
    #expect(!session.showingShortcuts)

    // Pan until the original centre is outside the viewport. X must work even when
    // the More popover is closed and keyboard focus was previously in the inspector.
    for _ in 0..<6 { try press(window, kVK_ANSI_Equal, "=", .command) }
    for _ in 0..<7 { try press(window, kVK_RightArrow, "\u{F703}", .option) }
    for _ in 0..<4 { try press(window, kVK_DownArrow, "\u{F701}", .option) }
    let view = Viewport(session.renderer.composition, in: canvas.bounds,
                        zoom: session.magnification, pan: session.pan)
    let area = view.visiblePixels(in: canvas.bounds)
    #expect(!area.contains(CGPoint(x: 225, y: 140)))
    window.makeFirstResponder(nil)
    try press(window, kVK_ANSI_X, "x")
    #expect(window.firstResponder === canvas)
    try press(window, kVK_Return, "\r")
    let mask = try #require(session.selected)
    #expect(mask.tool == .conceal)
    #expect(session.tool == .select)
    #expect(area.contains(mask.box))
    #expect(mask.box == mask.box.integral)
    let accessibility = try #require(canvas.accessibilityValue() as? String)
    #expect(accessibility.contains(Tool.conceal.name))
    #expect(accessibility.contains("X \(Int(mask.box.minX))"))
    #expect(canvas.accessibilityHelp()?.contains("X") == true)

    try press(window, kVK_LeftArrow, "\u{F702}", .option)
    try press(window, kVK_DownArrow, "\u{F701}")
    try press(window, kVK_UpArrow, "\u{F700}", [.option, .shift])
    try press(window, kVK_RightArrow, "\u{F703}", .shift)
    let edited = try #require(session.selected)
    #expect(edited.box.minX == mask.box.minX - 10)
    #expect(edited.box.minY == mask.box.minY + 1)
    #expect(edited.box.width == mask.box.width + 1)
    #expect(edited.box.height == mask.box.height - 10)
    #expect(canvas.accessibilityValue() as? String != accessibility)
    for _ in 0..<6 { try press(window, kVK_LeftArrow, "\u{F702}", .option) }
    let moved = try #require(session.selected)
    let adjusted = Viewport(session.renderer.composition, in: canvas.bounds,
                            zoom: session.magnification, pan: session.pan)
    #expect(adjusted.visiblePixels(in: canvas.bounds).contains(moved.box))
    try press(window, kVK_ANSI_Z, "z", .command)
    #expect(session.selected?.box.minX == moved.box.minX + 10)
    try press(window, kVK_ANSI_Z, "Z", [.command, .shift])
    #expect(session.selected == moved)
    try press(window, kVK_ANSI_S, "s", .command)
    #expect(try Markup.restore(savedLayers, imageSize: original.pixelSize).layers == [moved])
    let rendered = try #require(output)
    let pixelsInside = try pixels(#require(rendered.cropping(to: moved.box)))
    #expect(pixelsInside[0] < 32 && pixelsInside[3] == 255)
    #expect(!window.isVisible)
}

@MainActor
@Test func keyboardPrivacyReviewKeepsOutputBlockedUntilResolved() throws {
    _ = NSApplication.shared
    var bytes: Data?
    let session = EditingSession(image: try fixture()) { _, data in bytes = data }
    let window = EditorController.makeWindow(for: session, size: CGSize(width: 900, height: 540))
    defer { window.contentView = nil; window.close() }
    window.contentView?.layoutSubtreeIfNeeded()
    try press(window, kVK_ANSI_F, "F", [.command, .shift])
    #expect(session.scanning)
    try press(window, kVK_ANSI_S, "s", .command)
    #expect(bytes == nil)
    try press(window, kVK_ANSI_Period, ".", .command)
    #expect(!session.scanning)
    let rect = CGRect(x: 14, y: 14, width: 120, height: 32)
    session.suggestions = [rect]
    try press(window, kVK_ANSI_Period, ".", .command)
    #expect(session.suggestions.isEmpty)
    #expect(!session.dirty)
    session.suggestions = [rect]
    try press(window, kVK_ANSI_S, "s", .command)
    #expect(bytes == nil)
    try press(window, kVK_Return, "\r", .command)
    #expect(session.suggestions.isEmpty)
    try press(window, kVK_ANSI_S, "s", .command)
    let result = try Markup.restore(bytes)
    #expect(result.layers.map(\.tool) == [.conceal])
    #expect(result.layers.first?.box == rect)
    #expect(!window.isVisible)
}

@MainActor
private func fieldEditor(_ window: NSWindow) throws -> NSTextView {
    try #require(window.firstResponder as? NSTextView)
}

@MainActor
@Test func keyboardTextInsertionReeditAndCancel() throws {
    _ = NSApplication.shared
    let session = EditingSession(image: try fixture()) { _, _ in Issue.record("Unsaved text was exported") }
    let window = EditorController.makeWindow(for: session, size: CGSize(width: 900, height: 540))
    defer { window.contentView = nil; window.close() }
    let host = try #require(window.contentView)
    host.layoutSubtreeIfNeeded()
    let canvas = try #require(canvasIn(host))
    try press(window, kVK_ANSI_T, "t")
    try press(window, kVK_ANSI_3, "3")
    try press(window, kVK_ANSI_RightBracket, "]")
    try press(window, kVK_Return, "\r")
    #expect(session.editingText)
    #expect(session.annotations.isEmpty)
    #expect(window.attachedSheet == nil)
    let field = try #require(canvas.inlineTextField)
    #expect(field.stringValue.isEmpty)
    var editor = try fieldEditor(window)
    #expect(editor.delegate === field)
    // Letters that are also tool shortcuts are typed, not used to switch tools.
    let letter = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                               timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                               characters: "a", charactersIgnoringModifiers: "a",
                                               isARepeat: false, keyCode: UInt16(kVK_ANSI_A)))
    #expect(!window.performKeyEquivalent(with: letter))
    #expect(session.tool == .text)
    editor.insertText("示例 X · 123", replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(session.text == "示例 X · 123")
    #expect(session.canUndo == false)
    // The field covers the label it becomes, scaled with the canvas.
    let view = Viewport(session.renderer.composition, in: canvas.bounds, zoom: session.magnification, pan: session.pan)
    let geometry = try #require(session.textGeometry(for: session.text))
    #expect(abs(field.frame.minX - view.point(geometry.box.origin).x) < 0.5)
    #expect(abs(field.frame.width - geometry.box.width * view.scale) < 0.5)
    #expect(abs((field.font?.pointSize ?? 0) - geometry.fontSize * view.scale) < 0.5)
    editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    let label = try #require(session.selected)
    #expect(label.tool == .text)
    #expect(label.ink == Ink.paints[2])
    #expect(label.width == 5)
    #expect(label.label == "示例 X · 123")
    #expect(label.box == geometry.box)
    #expect(abs(label.box.midX - 128) <= 0.5)
    #expect(abs(label.box.midY - 64) <= 0.5)
    #expect(!session.editingText)
    #expect(canvas.inlineTextField == nil)
    #expect(window.firstResponder === canvas)

    // Return edits the selected label again. Escape keeps it unchanged.
    try press(window, kVK_Return, "\r")
    #expect(session.text == label.label)
    #expect(session.editingTextID == label.id)
    #expect(canvas.inlineTextField?.stringValue == label.label)
    editor = try fieldEditor(window)
    editor.selectAll(nil)
    editor.insertText("Discard", replacementRange: NSRange(location: NSNotFound, length: 0))
    editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    #expect(session.selected == label)
    #expect(session.text.isEmpty)
    #expect(canvas.inlineTextField == nil)
    #expect(window.firstResponder === canvas)

    // Moving focus away applies the text, as clicking elsewhere on the canvas does.
    try press(window, kVK_Return, "\r")
    editor = try fieldEditor(window)
    editor.selectAll(nil)
    editor.insertText("Updated", replacementRange: NSRange(location: NSNotFound, length: 0))
    window.makeFirstResponder(canvas)
    #expect(!session.editingText)
    #expect(session.annotations.count == 1)
    #expect(session.selected?.id == label.id)
    #expect(session.selected?.label == "Updated")

    // Clearing the text removes the label, as one undo step.
    try press(window, kVK_Return, "\r")
    editor = try fieldEditor(window)
    editor.selectAll(nil)
    editor.deleteBackward(nil)
    editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    #expect(session.annotations.isEmpty)
    #expect(session.selection == nil)
    session.undo()
    #expect(session.annotations.map(\.label) == ["Updated"])

    try press(window, kVK_ANSI_M, "m")
    try press(window, kVK_Return, "\r")
    #expect(session.selected?.tool == .mosaic)
    try press(window, kVK_ANSI_B, "b")
    try press(window, kVK_Return, "\r")
    #expect(session.selected?.tool == .blur)
    #expect(!window.isVisible)
}

@MainActor
@Test func outputAppliesTextStillBeingTyped() throws {
    _ = NSApplication.shared
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let session = EditingSession(image: try fixture()) { _, _ in }
    let window = EditorController.makeWindow(for: session, size: CGSize(width: 900, height: 540))
    defer { window.contentView = nil; window.close() }
    window.contentView?.layoutSubtreeIfNeeded()
    session.choose(.text)
    session.add(at: CGPoint(x: 30, y: 30))
    #expect(session.editingText)
    try fieldEditor(window).insertText("Ship it", replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(session.copy(to: board))
    #expect(!session.editingText)
    #expect(session.annotations.map(\.label) == ["Ship it"])
    // Picking another tool also applies the text first.
    session.add(at: CGPoint(x: 30, y: 80))
    try fieldEditor(window).insertText("Second", replacementRange: NSRange(location: NSNotFound, length: 0))
    session.choose(.arrow)
    #expect(session.annotations.map(\.label) == ["Ship it", "Second"])
    #expect(session.selection == nil)
    #expect(session.tool == .arrow)
    // Deleting the label being edited discards its pending text.
    let second = try #require(session.annotations.last)
    session.select(second)
    session.askText(second)
    try fieldEditor(window).insertText(" more", replacementRange: NSRange(location: NSNotFound, length: 0))
    session.removeSelected()
    #expect(!session.editingText)
    #expect(session.annotations.map(\.label) == ["Ship it"])
}

@MainActor
@Test func drawnLayerStaysSelectedInItsTool() throws {
    _ = NSApplication.shared
    let session = EditingSession(image: try fixture()) { _, _ in }
    let window = EditorController.makeWindow(for: session, size: CGSize(width: 900, height: 540))
    defer { window.contentView = nil; window.close() }
    let host = try #require(window.contentView)
    host.layoutSubtreeIfNeeded()
    let canvas = try #require(canvasIn(host))
    let view = Viewport(session.renderer.composition, in: canvas.bounds, zoom: 0, pan: .zero)
    func mouse(_ type: NSEvent.EventType, _ pixel: CGPoint) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: canvas.convert(view.point(pixel), to: nil),
                                        modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }
    try press(window, kVK_ANSI_R, "r")
    canvas.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: 20, y: 20)))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, CGPoint(x: 80, y: 60)))
    canvas.mouseUp(with: try mouse(.leftMouseUp, CGPoint(x: 80, y: 60)))
    let drawn = try #require(session.selected)
    #expect(drawn.tool == .rectangle)
    #expect(session.tool == .rectangle)
    try press(window, kVK_ANSI_2, "2")
    try press(window, kVK_RightArrow, "\u{F703}")
    #expect(session.selected?.ink == Ink.paints[1])
    #expect(session.selected?.box.minX == drawn.box.minX + 1)
    #expect(session.tool == .rectangle)
    // A click that draws nothing clears the selection, so the next colour is not applied to it.
    canvas.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: 150, y: 90)))
    canvas.mouseUp(with: try mouse(.leftMouseUp, CGPoint(x: 150, y: 90)))
    #expect(session.selection == nil)
    #expect(session.tool == .rectangle)
    #expect(session.annotations.count == 1)

    // With the Text tool, clicking an existing label edits it.
    var label = Layer(tool: .text, points: [CGPoint(x: 120, y: 80), CGPoint(x: 200, y: 104)])
    label.label = "Note"
    session.edit { $0.put(label) }
    try press(window, kVK_ANSI_T, "t")
    canvas.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: 150, y: 90)))
    #expect(session.editingTextID == label.id)
    #expect(canvas.inlineTextField?.stringValue == "Note")
    #expect(session.annotations.count == 2)
}

@MainActor
@Test func canvasDragsAndKeyboardCommandsKeepMasksSafe() throws {
    _ = NSApplication.shared
    var auto = mark(.blur)
    auto.automatic = true
    var label = mark(.text)
    label.label = "Demo"
    label = label.moved(by: CGSize(width: 110, height: 0))
    let session = EditingSession(image: try fixture(), markup: Markup(layers: [label, auto])) { _, _ in
        Issue.record("Unexpected save while drawing")
    }
    let window = EditorController.makeWindow(for: session, size: CGSize(width: 900, height: 540))
    defer { window.contentView = nil; window.close() }
    let host = try #require(window.contentView)
    host.layoutSubtreeIfNeeded()
    let canvas = try #require(canvasIn(host))
    let view = Viewport(session.renderer.composition, in: canvas.bounds, zoom: 0, pan: .zero)
    func mouse(_ type: NSEvent.EventType, _ pixel: CGPoint) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: canvas.convert(view.point(pixel), to: nil),
                                        modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }
    func key(_ code: Int, _ text: String, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                      timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                      characters: text, charactersIgnoringModifiers: text,
                                      isARepeat: false, keyCode: UInt16(code)))
    }
    session.choose(.select)
    canvas.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: 28, y: 21)))
    canvas.mouseUp(with: try mouse(.leftMouseUp, CGPoint(x: 28, y: 21)))
    #expect(session.selection == nil)
    canvas.keyDown(with: try key(kVK_ANSI_X, "x"))
    #expect(session.tool == .conceal)
    canvas.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: 40, y: 60)))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, CGPoint(x: 80, y: 80)))
    #expect(!session.save())
    canvas.mouseUp(with: try mouse(.leftMouseUp, CGPoint(x: 80, y: 80)))
    #expect(!session.hasMaskDraft)
    let mask = try #require(session.selected)
    #expect(mask.tool == .conceal)

    window.makeFirstResponder(nil)
    let previous = try key(kVK_ANSI_LeftBracket, "[", .command)
    let next = try key(kVK_ANSI_RightBracket, "]", .command)
    #expect(window.performKeyEquivalent(with: previous))
    #expect(session.selected == label)
    #expect(window.firstResponder === canvas)
    #expect(window.performKeyEquivalent(with: next))
    #expect(session.selected == mask)
    let hide = try key(kVK_ANSI_H, "H", [.command, .shift])
    #expect(window.performKeyEquivalent(with: hide))
    #expect(session.selected?.visible == false)
    #expect(window.performKeyEquivalent(with: previous))
    #expect(window.performKeyEquivalent(with: next))
    #expect(session.selected?.id == mask.id)
    #expect(window.performKeyEquivalent(with: hide))
    #expect(session.selected == mask)
    canvas.keyDown(with: try key(kVK_RightArrow, "\u{F703}", .option))
    #expect(session.selected?.box.minX == mask.box.minX + 10)
    canvas.keyDown(with: try key(kVK_DownArrow, "\u{F701}", .shift))
    #expect(session.selected?.box.height == mask.box.height + 1)
    canvas.keyDown(with: try key(kVK_Delete, "\u{7f}"))
    #expect(session.annotations == [label])
    session.undo()
    #expect(session.annotations.count == 2)
    #expect(session.markup.layers.contains(auto))
}

@MainActor
@Test func editorTextContrastAcrossAppearances() {
    for scheme in [ColorScheme.light, .dark] {
        var environment = EnvironmentValues()
        environment.colorScheme = scheme
        func luminance(_ color: Color) -> Float {
            let c = color.resolve(in: environment)
            return 0.2126 * c.linearRed + 0.7152 * c.linearGreen + 0.0722 * c.linearBlue
        }
        func contrast(_ foreground: Color, _ background: Color) -> Float {
            let a = luminance(foreground), b = luminance(background)
            return (max(a, b) + 0.05) / (min(a, b) + 0.05)
        }
        for background in [Palette.controls, Palette.inspector, Palette.card, Palette.row, Palette.active] {
            for foreground in [Palette.ink, Palette.secondary, Palette.accent] {
                #expect(contrast(foreground, background) >= 4.5)
            }
        }
        #expect(contrast(Palette.onAccent, Palette.accent) >= 4.5)
        #expect(contrast(Palette.checkboxEdge, Palette.inspector) >= 3)
    }
}

/// Render the live editor over a synthetic page. No screen, files, network or pasteboard input.
@MainActor
@Test func editorWindowSnapshot() async throws {
    _ = NSApplication.shared
    let session = EditingSession(image: try pricingPage(), title: "Capture 2026-12-08 at 14.32",
                                 onShare: { Issue.record("Unexpected sharing") },
                                 onTranslate: { Issue.record("Unexpected translation") }) { _, _ in }
    session.edit { doc in
        doc.backdrop = Backdrop(paper: Ink.papers[0], padding: 48, radius: 10, shadow: .soft)
        doc.put(Layer(tool: .arrow, points: [CGPoint(x: 110, y: 318), CGPoint(x: 140, y: 259), CGPoint(x: 205, y: 243)]))
        doc.put(Layer(tool: .rectangle, points: [CGPoint(x: 213, y: 216), CGPoint(x: 388, y: 254)]))
        doc.put(Layer(tool: .counter, points: [CGPoint(x: 379, y: 201), CGPoint(x: 405, y: 227)], label: "1"))
        doc.put(Layer(tool: .counter, points: [CGPoint(x: 557, y: 33), CGPoint(x: 583, y: 59)], label: "2"))
        doc.put(Layer(tool: .text, points: [CGPoint(x: 24, y: 322), CGPoint(x: 178, y: 348)], label: "Click here to upgrade"))
    }
    session.suggestions = [CGRect(x: 448, y: 9, width: 138, height: 28)]
    session.coverSuggestions(blur: true)
    session.message = nil
    session.scale = 2
    let window = EditorController.makeWindow(for: session, size: CGSize(width: 1380, height: 846))
    defer { window.contentView = nil; window.close() }
    let host = try #require(window.contentView)
    #expect(window.titlebarAppearsTransparent)
    #expect(window.titleVisibility == .hidden)
    #expect(window.title == session.title)
    #expect(window.appearance == nil)
    #expect(session.annotations.count == 5)
    let full = CGSize(width: 1380, height: 846)
    let expected = try pixels(session.renderer.render(scale: session.scale))
    let previews: [(String, CGSize, NSAppearance.Name)] = [
        ("Editor", full, .darkAqua), ("Editor-Light", full, .aqua),
        ("Editor-compact", window.minSize, .darkAqua), ("Editor-Keys", window.minSize, .darkAqua),
        ("Editor-Keys-Light", window.minSize, .aqua)
    ]
    for (name, size, appearance) in previews {
        window.appearance = NSAppearance(named: appearance)
        session.showingShortcuts = name.hasPrefix("Editor-Keys")
        window.setFrame(CGRect(origin: .zero, size: size), display: false)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(125))
        host.layoutSubtreeIfNeeded()
        let canvas = try #require(canvasIn(host))
        #expect(!window.isVisible)
        #expect(canvas.bounds.width == size.width - 301)
        #expect(canvas.bounds.height == size.height - (52 + 48 + 2))
        #expect(host.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == appearance)
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        // Sample the canvas margin, outside both the artwork and shortcut overlay.
        let margin = try #require(bitmap.colorAt(x: 6, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
        #expect(appearance == .aqua ? margin.redComponent > 0.8 : margin.redComponent < 0.2)
        if size == full {
            // The selected ink, counter, blurred region and backdrop must export identically.
            var flattened: Data?
            window.effectiveAppearance.performAsCurrentDrawingAppearance {
                flattened = try? pixels(session.renderer.render(scale: session.scale))
            }
            #expect(flattened == expected)
        }
        if let path = ProcessInfo.processInfo.environment["STASH_SNAPSHOTS"], !path.isEmpty {
            let folder = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: folder.appendingPathComponent(name + ".png"), options: .atomic)
        }
    }
    // The selected layer's outline and handles, then typing into a label on the canvas, in both languages.
    if let path = ProcessInfo.processInfo.environment["STASH_SNAPSHOTS"], !path.isEmpty {
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        window.appearance = NSAppearance(named: .darkAqua)
        window.setFrame(CGRect(origin: .zero, size: full), display: false)
        session.showingShortcuts = false
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let label = try #require(session.annotations.first { $0.tool == .text })
        let box = try #require(session.annotations.first { $0.tool == .rectangle })
        for language in ["en", "zh-Hans"] {
            let suffix = language == "en" ? "" : "-zh"
            try await inPreviewLanguage(language) {
                // Rebuild the window so every label reads in this language.
                let localized = EditorController.makeWindow(for: session, size: full)
                defer { localized.contentView = nil; localized.close() }
                localized.appearance = NSAppearance(named: .darkAqua)
                let view = try #require(localized.contentView)
                session.choose(.select)
                session.select(session.annotations.first { $0.id == box.id })
                @MainActor func shoot(_ name: String) async throws {
                    view.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(125))
                    view.layoutSubtreeIfNeeded()
                    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                    view.cacheDisplay(in: view.bounds, to: bitmap)
                    try #require(bitmap.representation(using: .png, properties: [:]))
                        .write(to: folder.appendingPathComponent(name + ".png"), options: .atomic)
                }
                try await shoot("Editor-Selected" + suffix)
                session.askText(label)
                let canvas = try #require(canvasIn(view))
                canvas.syncTextField()
                #expect(canvas.inlineTextField != nil)
                try await shoot("Editor-Text" + suffix)
                session.cancelText()
                #expect(session.annotations.contains { $0.id == label.id && $0.label == label.label })
            }
        }
    }
    window.appearance = nil
    #expect(host.effectiveAppearance.name == NSApp.effectiveAppearance.name)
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

@MainActor
private func canvasIn(_ view: NSView) -> MarkupCanvas? {
    if let canvas = view as? MarkupCanvas { return canvas }
    for subview in view.subviews {
        if let canvas = canvasIn(subview) { return canvas }
    }
    return nil
}

@MainActor
private func pricingPage() throws -> CGImage {
    let size = CGSize(width: 600, height: 370)
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let ctx = try #require(CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                                     bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.translateBy(x: 0, y: size.height)
    ctx.scaleBy(x: 1, y: -1)
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
    let navy = 0x202431, line = 0xE7E9EF
    func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ radius: CGFloat, _ color: Int,
             stroke: CGFloat = 0) {
        let path = NSBezierPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), xRadius: radius, yRadius: radius)
        Ink(color).color.set()
        if stroke > 0 { path.lineWidth = stroke; path.stroke() }
        else { path.fill() }
    }
    func label(_ text: String, _ x: CGFloat, _ y: CGFloat, _ fontSize: CGFloat,
               _ weight: NSFont.Weight = .semibold, _ color: Int = 0x202431) {
        (text as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [
            .font: NSFont.systemFont(ofSize: fontSize, weight: weight), .foregroundColor: Ink(color).color
        ])
    }
    box(0, 0, 600, 370, 0, 0xFFFFFF)
    box(0, 0, 600, 44, 0, 0xF7F8FC)
    box(0, 44, 600, 1, 0, line)
    box(16, 13, 18, 18, 5, navy)
    label("Plans & billing", 44, 14, 13, .bold)
    label("taylor@example.com", 454, 14, 12, .medium)
    for i in 0..<3 {
        let x = CGFloat(16 + i * 194)
        box(x, 62, 180, 194, 8, i == 1 ? navy : line, stroke: i == 1 ? 2 : 1)
        label(["Starter", "Team", "Enterprise"][i], x + 13, 74, 12.5)
        label(["$9", "$29", "Custom"][i], x + 13, 95, 21, .bold)
        box(x + 13, 131, 124, 5, 0, line)
        box(x + 13, 142, 92, 5, 0, line)
        if i == 1 {
            box(x + 13, 214, 154, 29, 5, navy)
            label("Upgrade", x + 65, 221, 12.5, .medium, 0xFFFFFF)
        } else {
            box(x + 13, 214, 154, 29, 5, 0xD5D7DF, stroke: 1)
        }
    }
    return try #require(ctx.makeImage())
}
