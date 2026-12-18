import AppKit
import Testing
@testable import Stash

@MainActor @Test func resumingDoesNotImportPendingOrPausedCopies() throws {
    let paste = NSPasteboard.withUniqueName()
    defer { paste.releaseGlobally() }
    let clipboard = Clipboard(board: paste)
    paste.clearContents()
    paste.setString("Deferred", forType: .string)
    clipboard.observe(source: "Test", bundle: "test", ignored: false)
    #expect(clipboard.hasPending)
    clipboard.paused = true
    paste.clearContents()
    paste.setString("While paused", forType: .string)
    clipboard.paused = false
    #expect(clipboard.poll(source: "Visible", ignored: false) == nil)
    paste.clearContents()
    paste.setString("After resume", forType: .string)
    #expect(clipboard.poll(source: "Visible", ignored: false)?.entry.text == "After resume")
}

@MainActor @Test func privacyAndSkip() throws {
    let paste = NSPasteboard.withUniqueName()
    defer { paste.releaseGlobally() }
    let clipboard = Clipboard(board: paste)
    func copy(_ text: String) {
        paste.clearContents()
        paste.setString(text, forType: .string)
    }
    for type in ClipboardValue.privateTypes {
        copy("Private")
        paste.setData(Data(), forType: .init(type))
        #expect(clipboard.poll(source: "Test", ignored: false) == nil)
    }
    copy("Private")
    #expect(clipboard.poll(source: "Test", ignored: true) == nil)
    clipboard.skipNext = true
    copy("Skip")
    #expect(clipboard.poll(source: "Test", ignored: false) == nil)
    clipboard.suspended = true
    copy("Translating")
    clipboard.suspended = false
    #expect(clipboard.poll(source: "Test", ignored: false) == nil)
    for (text, kind) in [("#AAb", Kind.color), ("https://example.com", .link), ("Hello", .text), ("git status", .code)] {
        copy(text)
        let value = try #require(clipboard.poll(source: "Test", ignored: false))
        #expect(value.entry.kind == kind)
        #expect(clipboard.poll(source: "Test", ignored: false) == nil)
        #expect(clipboard.write(value.entry, url: URL(fileURLWithPath: "/"), plain: true))
        #expect(clipboard.poll(source: "Test", ignored: false) == nil)
    }
}

@MainActor @Test func richTextImageAndFile() throws {
    let paste = NSPasteboard.withUniqueName()
    defer { paste.releaseGlobally() }
    let value = NSAttributedString(string: "Formatted")
    let data = try value.data(from: NSRange(location: 0, length: value.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
    paste.setData(data, forType: .rtf)
    #expect(ClipboardValue.read(paste, source: "Test")?.entry.kind == .rich)
    paste.clearContents()
    paste.writeObjects([URL(fileURLWithPath: "/tmp/example") as NSURL])
    #expect(ClipboardValue.read(paste, source: "Test")?.entry.kind == .file)
    paste.clearContents()
    let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    paste.setData(rep.representation(using: .png, properties: [:]), forType: .png)
    #expect(ClipboardValue.read(paste, source: "Test")?.entry.kind == .image)
}

@MainActor @Test func deferredReadPreservesPrivacyAcrossAppSwitches() throws {
    let paste = NSPasteboard.withUniqueName()
    defer { paste.releaseGlobally() }
    let clipboard = Clipboard(board: paste)
    paste.clearContents()
    paste.setString("hidden", forType: .string)
    clipboard.observe(source: "Hidden", bundle: "hidden", ignored: true)
    clipboard.observe(source: "Finder", bundle: "finder", ignored: false)
    #expect(clipboard.consume() == nil)
    paste.clearContents()
    paste.setString("visible", forType: .string)
    clipboard.observe(source: "Notes", bundle: "notes", ignored: false)
    clipboard.observe(source: "Finder", bundle: "finder", ignored: false)
    #expect(clipboard.consume()?.entry.source == "Notes")
    paste.clearContents()
    paste.setString("later excluded", forType: .string)
    clipboard.observe(source: "Notes", bundle: "notes", ignored: false)
    #expect(clipboard.consume(ignored: ["notes"]) == nil)
}

@MainActor @Test func ignoredPasteboardSourceOverridesForeground() throws {
    let paste = NSPasteboard.withUniqueName()
    defer { paste.releaseGlobally() }
    let clipboard = Clipboard(board: paste)
    paste.clearContents()
    paste.setString("private", forType: .string)
    paste.setString("org.test.Passwords", forType: .init("org.nspasteboard.source"))
    clipboard.observe(source: "Visible", bundle: "visible", ignored: false)
    #expect(clipboard.consume(ignored: ["org.test.passwords"]) == nil)
    #expect(clipboard.hasPending == false)
}
