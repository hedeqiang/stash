import AppKit
import Testing
@testable import StashTranslation

@MainActor @Test func temporaryCopyRestoresAllClipboardItems() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let first = NSPasteboardItem()
    let second = NSPasteboardItem()
    first.setString("first", forType: .string)
    first.setString("<b>first</b>", forType: .html)
    second.setString("second", forType: .string)
    board.clearContents()
    board.writeObjects([first, second])
    var states: [Bool] = []
    let reader = SelectionReader(ignored: { _ in false }, suspend: { states.append($0) })
    let result = try await reader.copy(from: board, isActive: { true }) {
        #expect(states == [true])
        board.clearContents()
        board.setString("selected text", forType: .string)
    }
    #expect(result == "selected text")
    #expect(states == [true, false])
    let restored = try #require(board.pasteboardItems)
    #expect(restored.compactMap { $0.string(forType: .string) } == ["first", "second"])
    #expect(restored.first?.string(forType: .html) == "<b>first</b>")
}

@MainActor @Test func privateSelectionIsNotRead() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let reader = SelectionReader(ignored: { _ in false }, suspend: { _ in })
    let marker = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    func conceal() {
        board.clearContents()
        board.setString("secret", forType: .string)
        board.setData(Data(), forType: marker)
    }
    board.clearContents()
    board.setString("first", forType: .string)
    await #expect(throws: SelectionFailure.protected) {
        try await reader.copy(from: board, isActive: { true }, send: conceal)
    }
    #expect(board.string(forType: .string) == "first")
    conceal()
    await #expect(throws: SelectionFailure.protected) {
        try await reader.copy(from: board, isActive: { true }) {
            Issue.record("Should not replace a protected clipboard")
        }
    }
}

@Test func languageDefaults() {
    #expect(TranslationRequest.destination(from: "zh-Hant", preferred: "zh-Hans", reverse: "en", swap: true) == "en")
    #expect(TranslationRequest.destination(from: "fr", preferred: "zh-Hans", reverse: "en", swap: true) == "zh-Hans")
    #expect(TranslationRequest.destination(from: "en-US", preferred: "en", reverse: "fr", swap: true) == "fr")
    #expect(TranslationRequest.destination(from: "en", preferred: "en", reverse: "fr", swap: false) == "en")
}

@MainActor @Test func selectionHonorsIgnoredSourceMetadata() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let reader = SelectionReader(ignored: { $0 == "example.ignored" }, suspend: { _ in })
    board.clearContents()
    board.setString("original", forType: .string)
    await #expect(throws: SelectionFailure.ignored) {
        try await reader.copy(from: board, isActive: { true }) {
            board.clearContents()
            board.setString("private", forType: .string)
            board.setString("example.ignored", forType: .init("org.nspasteboard.source"))
        }
    }
    #expect(board.string(forType: .string) == "original")
}

@MainActor @Test func demoOnlyTranslatesTheBuiltInExample() async throws {
    let sample = SampleTranslation()
    var results = [String]()
    let example = TranslationRequest(text: SampleTranslation.source, source: "en", target: "zh-Hans")
    try await sample.translate(example) { results.append($0) }
    #expect(results == [SampleTranslation.output])
    let other = TranslationRequest(text: "Not the built-in example", source: "en", target: "zh-Hans")
    await #expect(throws: TranslationFailure.unsupportedPair) {
        try await sample.translate(other) { results.append($0) }
    }
    #expect(results.count == 1)
}
