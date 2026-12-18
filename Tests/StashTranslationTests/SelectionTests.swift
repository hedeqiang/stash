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

@MainActor @Test func fixtureRejectsUnrecognizedTranslationRequests() async throws {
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

@MainActor @Test func selectionDoesNotTranslateOrReplaceAnotherApplicationsCopy() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.clearContents()
    board.setString("original", forType: .string)
    var suspended = [Bool]()
    let reader = SelectionReader(ignored: { _ in false }, suspend: { suspended.append($0) })
    await #expect(throws: SelectionFailure.unavailable) {
        try await reader.copy(from: board, expectedSource: "example.target", isActive: { true }) {
            board.clearContents()
            board.setString("newer copy", forType: .string)
            board.setString("example.unrelated", forType: .init("org.nspasteboard.source"))
        }
    }
    #expect(board.string(forType: .string) == "newer copy")
    #expect(suspended == [true, false])
}

@MainActor @Test func selectionRestoresKnownSourceAfterFocusLossAndTaskCancellation() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.clearContents()
    board.setString("original", forType: .string)
    var active = true
    var suspended = [Bool]()
    let reader = SelectionReader(ignored: { _ in false }, suspend: { suspended.append($0) })
    func send() {
        board.clearContents()
        board.setString("selection", forType: .string)
        board.setString("example.Target", forType: .init("org.nspasteboard.source"))
    }
    await #expect(throws: SelectionFailure.unavailable) {
        try await reader.copy(from: board, expectedSource: "example.target", isActive: { active }) {
            send()
            active = false
        }
    }
    #expect(board.string(forType: .string) == "original")
    let job = Task {
        try await reader.copy(from: board, expectedSource: "example.target", isActive: { true }) {
            send()
            withUnsafeCurrentTask { $0?.cancel() }
        }
    }
    await #expect(throws: CancellationError.self) { try await job.value }
    #expect(board.string(forType: .string) == "original")
    #expect(suspended == [true, false, true, false])
}

@Test func selectionCopyRequiresAnActualSelectionAndCompatibleUTF16Length() {
    let caret = TranslationFocus(field: 1, window: 2, range: NSRange(location: 5, length: 0), selectedText: nil)
    #expect(!caret.permitsCopy)
    #expect(!caret.matchesCopy("entire line"))
    let selection = TranslationFocus(field: 1, window: 2, range: NSRange(location: 5, length: 3), selectedText: nil)
    #expect(selection.permitsCopy)
    #expect(selection.matchesCopy("中😀"))
    #expect(!selection.matchesCopy("someone else's copy"))
    #expect(!selection.canPaste(at: selection, replacing: "中😀"))
    let unreported = TranslationFocus(field: 1, window: 2, range: nil, selectedText: nil)
    #expect(unreported.permitsCopy)
    #expect(!unreported.canPaste(at: unreported, replacing: "selection"))
}

@MainActor @Test func delayedReplacementRequiresTheOriginalSelectionAndLiveRequest() {
    func position(_ field: Int = 1, _ window: Int = 2, _ start: Int = 8, _ text: String = "Hello") -> TranslationFocus<Int> {
        TranslationFocus(field: field, window: window, range: NSRange(location: start, length: 5), selectedText: text)
    }
    let requests = TranslationRequests()
    let original = position()
    var current: TranslationFocus<Int>? = original
    var ignored = false
    var attempts = 0
    let validate = requests.validator(focus: original, replacing: "Hello") {
        attempts += 1
        if ignored { throw SelectionFailure.ignored }
        return current
    }
    #expect(validate())
    for change in [position(7), position(1, 7), position(1, 2, 12), position(1, 2, 8, "World")] {
        current = change
        #expect(!validate())
    }
    current = nil
    #expect(!validate())
    current = original
    ignored = true
    #expect(!validate())
    ignored = false
    #expect(validate())
    requests.invalidate()
    let before = attempts
    #expect(!validate())
    #expect(attempts == before)
}

@MainActor @Test func inputPasteTracksTheCaretWithoutReadingSelectedText() {
    let original = TranslationFocus(field: 1, window: 2, range: NSRange(location: 5, length: 0), selectedText: nil)
    var current = original
    let requests = TranslationRequests()
    let valid = requests.validator(focus: original, replacing: nil) { current }
    #expect(valid())
    current = TranslationFocus(field: 1, window: 2, range: NSRange(location: 6, length: 0), selectedText: nil)
    #expect(!valid())
    let stale = requests.validator(focus: original, replacing: nil) {
        requests.invalidate()
        return original
    }
    #expect(!stale())
}

@MainActor @Test func selectionWaitsForClipboardDataAndRejectsMultipleChanges() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.clearContents()
    board.setString("snapshot", forType: .string)
    var states = [Bool]()
    let reader = SelectionReader(ignored: { _ in false }, suspend: { states.append($0) })
    let result = try await reader.copy(from: board, isActive: { true }) {
        board.clearContents()
        Task { @MainActor in board.setString("published after clear", forType: .string) }
    }
    #expect(result == "published after clear")
    #expect(board.string(forType: .string) == "snapshot")
    await #expect(throws: SelectionFailure.unavailable) {
        try await reader.copy(from: board, isActive: { true }) {
            board.clearContents()
            board.setString("selection", forType: .string)
            board.clearContents()
            board.setString("newer unrelated copy", forType: .string)
        }
    }
    #expect(board.string(forType: .string) == "newer unrelated copy")
    #expect(states == [true, false, true, false])
}

@MainActor @Test func selectionRejectsFocusChangesBeforeAndAfterTemporaryCopy() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.clearContents()
    board.setString("snapshot", forType: .string)
    let reader = SelectionReader(ignored: { _ in false }, suspend: { _ in })
    await #expect(throws: SelectionFailure.unavailable) {
        try await reader.copy(from: board, isActive: { true }, validate: { false }) {
            Issue.record("Focus changed before the copy")
        }
    }
    var valid = true
    await #expect(throws: SelectionFailure.unavailable) {
        try await reader.copy(from: board, isActive: { true }, validate: { valid }) {
            board.clearContents()
            board.setString("late", forType: .string)
            valid = false
        }
    }
    #expect(board.string(forType: .string) == "snapshot")
}

@MainActor @Test func supersededSelectionRestoresBeforeTheNewestShortcutReads() async throws {
    let requests = TranslationRequests()
    var resume: CheckedContinuation<Void, Never>?
    var events = [String]()
    requests.read { current in
        events.append("start")
        await withCheckedContinuation { resume = $0 }
        events.append("restored")
        if current() { events.append("stale") }
    }
    for _ in 0..<80 where resume == nil { await Task.yield() }
    let release = try #require(resume)
    requests.read { _ in events.append("superseded") }
    requests.read { current in
        if current() { events.append("new") }
    }
    await Task.yield()
    #expect(events == ["start"])
    release.resume()
    for _ in 0..<80 where events.last != "new" { await Task.yield() }
    #expect(events == ["start", "restored", "new"])
}

@MainActor @Test func switchingAwayAndBackDuringCopyInvalidatesTheSelection() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.clearContents()
    board.setString("snapshot", forType: .string)
    let reader = SelectionReader(ignored: { _ in false }, suspend: { _ in })
    var active = true
    await #expect(throws: SelectionFailure.unavailable) {
        try await reader.copy(from: board, expectedSource: "example.target", isActive: { active }) {
            active = false
            Task { @MainActor in
                board.clearContents()
                board.setString("stale", forType: .string)
                board.setString("example.target", forType: .init("org.nspasteboard.source"))
                active = true
            }
        }
    }
    #expect(active)
    #expect(board.string(forType: .string) == "snapshot")
}

@MainActor final class SampleTranslation: TranslationEngine {
    static let source = "Offline edits now merge automatically when you reconnect. If two people changed the same line, the newer edit wins and the older one is kept in version history."
    static let output = "重新联网后，离线编辑会自动合并。如果两个人修改了同一行，以较新的修改为准，较早的修改会保留在版本历史中。"

    func translate(_ request: TranslationRequest, receive: @escaping @MainActor (String) -> Void) async throws {
        switch (request.text, request.target) {
        case (Self.source, "zh-Hans"): receive(Self.output)
        case (Self.output, "en"): receive(Self.source)
        default: throw TranslationFailure.unsupportedPair
        }
    }
}
