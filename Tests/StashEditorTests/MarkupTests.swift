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
