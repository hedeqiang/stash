import AppKit
import Testing
@testable import StashEditor

private func mark(_ tool: Tool = .rectangle) -> Layer {
    Layer(tool: tool, points: [CGPoint(x: 16, y: 12), CGPoint(x: 92, y: 40)])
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
    #expect(session.annotations.count == 5)
    for size in [CGSize(width: 1380, height: 846), window.minSize] {
        window.setFrame(CGRect(origin: .zero, size: size), display: false)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(125))
        host.layoutSubtreeIfNeeded()
        let canvas = try #require(canvasIn(host))
        #expect(!window.isVisible)
        #expect(canvas.bounds.width == size.width - 301)
        #expect(canvas.bounds.height == size.height - 108)
        if let path = ProcessInfo.processInfo.environment["STASH_SNAPSHOTS"], !path.isEmpty {
            let folder = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let name = size.width == 1380 ? "Editor.png" : "Editor-compact.png"
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: folder.appendingPathComponent(name), options: .atomic)
        }
    }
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
