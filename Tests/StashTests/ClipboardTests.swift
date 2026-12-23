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

@Test func verificationCodeHeuristicNeedsAStandaloneNumberOrContext() {
    for value in ["您的校驗碼為 123456", "Verification code: 12 34 56", "0042", "12345", " 012345\n", "1234567", "01234567", "123 456", "１２３４５６",
                  "123-456", "【示例】您的验证码是 093841，请勿转发。", "驗證碼：123456", "动态口令：888888",
                  "Your verification code is A7F92B.", "435 286 is your sign-in code.", "OTP: 012345", "Your code is 123456",
                  "Your one-time password is 456123.", "2FA code: 901234"] {
        #expect(ClipboardValue.looksLikeVerificationCode(value))
    }
    for value in ["", "123", "123456789", "订单号 345678", "订单号 12 34 56", "12 34 56", "第 2026 年", "2026-12-21", "Order ID 435281",
                  "#123456", "#5B8DEF", "A7F92B", "https://example.com/123456", "otp", "2FA enabled",
                  "验证码已过期", "Security code not found", "OTP: 123456789", "git switch -c ticket-123456",
                  String(repeating: "x", count: 2049) + " OTP 123456"] {
        #expect(!ClipboardValue.looksLikeVerificationCode(value))
    }
}

@MainActor @Test func verificationCodeFilteringIsOptionalAndNeverChangesThePasteboard() throws {
    let paste = NSPasteboard.withUniqueName()
    defer { paste.releaseGlobally() }
    let clipboard = Clipboard(board: paste)
    func copy(_ value: String) {
        paste.clearContents()
        paste.setString(value, forType: .string)
        clipboard.observe(source: "Demo", bundle: "example.demo", ignored: false)
    }
    copy("012345")
    #expect(clipboard.consume()?.entry.text == "012345")
    copy("012345")
    let stamp = paste.changeCount
    #expect(clipboard.consume(ignoreVerificationCodes: true) == nil)
    #expect(!clipboard.hasPending && paste.changeCount == stamp)
    #expect(paste.string(forType: .string) == "012345")
    #expect(clipboard.consume() == nil)
    copy("Order 012345")
    #expect(clipboard.consume(ignoreVerificationCodes: true)?.entry.text == "Order 012345")
    copy("#123456")
    #expect(clipboard.consume(ignoreVerificationCodes: true)?.entry.kind == .color)
    copy("验证码 123456")
    #expect(clipboard.consume(ignoreVerificationCodes: true) == nil)
    copy("123456")
    #expect(clipboard.consume(ignoreVerificationCodes: false)?.entry.text == "123456")
}

@MainActor @Test func verificationCodeFilterHandlesRichTextAndMultipleItems() throws {
    let paste = NSPasteboard.withUniqueName()
    defer { paste.releaseGlobally() }
    let label = NSAttributedString(string: "Your verification code is 493817")
    let data = try label.data(from: NSRange(location: 0, length: label.length),
                              documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
    paste.clearContents()
    paste.setData(data, forType: .rtf)
    #expect(ClipboardValue.read(paste, source: "Demo")?.entry.kind == .rich)
    #expect(ClipboardValue.read(paste, source: "Demo", ignoreVerificationCodes: true) == nil)
    paste.setString("Message", forType: .string)
    #expect(ClipboardValue.read(paste, source: "Demo", ignoreVerificationCodes: true) == nil)
    paste.clearContents()
    let publicItem = NSPasteboardItem(), codeItem = NSPasteboardItem()
    publicItem.setString("Ordinary text", forType: .string)
    codeItem.setString("123456", forType: .string)
    try #require(paste.writeObjects([publicItem, codeItem]))
    #expect(ClipboardValue.read(paste, source: "Demo", ignoreVerificationCodes: true) == nil)
}

@MainActor @Test func skipNextIsBoundToTheCopyAfterTheShortcut() {
    let paste = NSPasteboard.withUniqueName()
    defer { paste.releaseGlobally() }
    let clipboard = Clipboard(board: paste)
    func copy(_ value: String) {
        paste.clearContents()
        paste.setString(value, forType: .string)
    }
    copy("Before shortcut")
    clipboard.skipNext = true
    #expect(clipboard.poll(source: "Test", ignored: false)?.entry.text == "Before shortcut")
    #expect(clipboard.skipNext)
    copy("Do not store")
    clipboard.observe(source: "Test", bundle: "test", ignored: false)
    #expect(!clipboard.hasPending && !clipboard.skipNext)
    clipboard.skipNext = true
    copy("Already skipped before cancellation")
    clipboard.skipNext = false
    #expect(clipboard.poll(source: "Test", ignored: false) == nil)
    copy("Next ordinary copy")
    #expect(clipboard.poll(source: "Test", ignored: false)?.entry.text == "Next ordinary copy")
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

@MainActor struct BrowserClipboardTests {
    let address = "https://example.org/guide?q=a%20b#start"
    let name = NSPasteboard.PasteboardType("public.url-name")
    let webTitles = NSPasteboard.PasteboardType("WebURLsWithTitlesPboardType")

    @Test func browserTitleRoundTripsWithoutChangingThePastedURL() throws {
        let paste = NSPasteboard.withUniqueName()
        defer { paste.releaseGlobally() }
        let clipboard = Clipboard(board: paste)
        paste.clearContents()
        paste.setString(address, forType: .URL)
        paste.setString(address, forType: .string)
        paste.setString("  标题\n\t\u{202e}Test\u{200b} 👩‍💻  ", forType: name)
        let value = try #require(clipboard.poll(source: "Browser", ignored: false))
        #expect(value.entry.kind == .link)
        #expect(value.entry.detail == "标题 Test 👩‍💻")
        #expect(value.entry.text == address)
        #expect(value.payload == nil)
        let unused = URL.temporaryDirectory
        #expect(clipboard.write(value.entry, url: unused, plain: false))
        #expect(paste.string(forType: .string) == address)
        #expect(paste.string(forType: .URL) == address)
        #expect(paste.string(forType: name) == value.entry.detail)
        #expect(clipboard.write(value.entry, url: unused, plain: true))
        #expect(paste.string(forType: .string) == address)
        #expect(paste.string(forType: .URL) == nil)
        #expect(paste.string(forType: name) == nil)
    }

    @Test func browserRepresentationsAndUntrustedTitles() throws {
        let paste = NSPasteboard.withUniqueName()
        defer { paste.releaseGlobally() }
        func read() -> Entry? { ClipboardValue.read(paste, source: "Browser")?.entry }
        paste.setString(address, forType: .URL)
        #expect(read()?.kind == .link)
        #expect(read()?.detail == "")
        paste.setString("Example Guide", forType: .string)
        #expect(read()?.text == address)
        #expect(read()?.detail == "Example Guide")
        paste.clearContents()
        paste.setPropertyList([[address], ["指南"]], forType: webTitles)
        #expect(read()?.text == address)
        #expect(read()?.detail == "指南")
        paste.setString("https://different.example.org/", forType: .URL)
        #expect(read()?.detail == "")
        paste.clearContents()
        paste.setString(address, forType: .string)
        paste.setPropertyList([[address], []], forType: webTitles)
        #expect(read()?.detail == "")
        paste.setString(String(repeating: "页", count: 320), forType: name)
        #expect(read()?.detail.count == 240)
        for invalid in [address, "Guide https://name@example.org/?invite=sample", " \u{202a}\u{202c} ", String(repeating: "z", count: 5000)] {
            paste.setString(invalid, forType: name)
            #expect(read()?.detail == "")
        }
        for invalid in ["file:///tmp/link", "javascript:example", "mailto:test@example.org", "https:///bad"] {
            paste.clearContents()
            paste.setString(invalid, forType: .URL)
            paste.setString("Title", forType: name)
            #expect(read()?.kind == .text)
            #expect(read()?.detail == "")
        }
    }

    @Test func selectionsAndImagesKeepTheirOwnPayloads() throws {
        let paste = NSPasteboard.withUniqueName()
        defer { paste.releaseGlobally() }
        func read() -> ClipboardValue? { ClipboardValue.read(paste, source: "Browser") }
        let label = NSAttributedString(string: "Guide")
        let rtf = try label.data(from: NSRange(location: 0, length: label.length),
                                 documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        paste.setString(address, forType: .URL)
        paste.setData(rtf, forType: .rtf)
        #expect(read()?.entry.kind == .rich)
        #expect(read()?.entry.text == "Guide")
        paste.setString("Guide", forType: .string)
        paste.setString("Guide", forType: name)
        #expect(read()?.entry.kind == .link)
        #expect(read()?.entry.text == address)
        #expect(read()?.payload == nil)
        paste.setString("Different page title", forType: name)
        #expect(read()?.entry.kind == .rich)
        #expect(read()?.payload == rtf)
        paste.setString(address, forType: .string)
        #expect(read()?.entry.kind == .link)
        #expect(read()?.entry.detail == "Different page title")
        paste.clearContents()
        paste.setString(address, forType: .string)
        paste.setData(rtf, forType: .rtf)
        #expect(read()?.entry.kind == .rich)
        #expect(read()?.payload == rtf)
        paste.clearContents()
        paste.setString("An ordinary selection", forType: .string)
        paste.setPropertyList([[address], ["Page title"]], forType: webTitles)
        #expect(read()?.entry.kind == .text)
        #expect(read()?.entry.text == "An ordinary selection")
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        paste.setString(address, forType: .URL)
        paste.setData(rep.representation(using: .png, properties: [:]), forType: .png)
        #expect(read()?.entry.kind == .image)
        paste.clearContents()
        paste.setString(address, forType: .URL)
        paste.setString("Title", forType: name)
        paste.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        #expect(read() == nil)
    }
}

@MainActor @Test func colorRetainsAlphaAcrossCaptureCopyPlainTextAndDrag() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let input = NSColor(srgbRed: 0.8, green: 0.45, blue: 0.1, alpha: 0.5)
    board.clearContents()
    try #require(board.writeObjects([input]))
    let entry = try #require(ClipboardValue.read(board, source: "Picker")?.entry)
    #expect(entry.kind == .color)
    #expect(entry.text == "#CC731A80")
    #expect(ClipboardColor(hex: "#369C")?.hex == "#336699CC")
    #expect(ClipboardColor(hex: "#ABC")?.hex == "#AABBCC")
    #expect(ClipboardColor(hex: "#3355FF00")?.alpha == 0)
    #expect(ClipboardColor(hex: "#12345") == nil)
    #expect(ClipboardValue.classify("#FACE") == .color)
    let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try History(root: root)
    let clipboard = Clipboard(board: board)
    #expect(clipboard.write(entry, url: root, plain: false))
    #expect(board.string(forType: .string) == "#CC731A80")
    let pasted = try #require(NSColor(from: board))
    #expect(ClipboardColor(pasted)?.hex == entry.text)
    #expect(clipboard.write(entry, url: root, plain: true))
    #expect(board.types?.contains(.color) != true)
    #expect(board.string(forType: .string) == entry.text)
    let provider = Browser(store).provider(entry)
    let colorData: Data? = await withCheckedContinuation { continuation in
        provider.loadDataRepresentation(forTypeIdentifier: NSPasteboard.PasteboardType.color.rawValue) { data, _ in
            continuation.resume(returning: data)
        }
    }
    board.clearContents()
    let dragData = try #require(colorData)
    #expect(board.setData(dragData, forType: .color))
    #expect(ClipboardValue.read(board, source: "Drop")?.entry.text == entry.text)
}

@MainActor @Test func trackedEventsDoNotStallClipboardToShelfDelivery() throws {
    _ = NSApplication.shared
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let clipboard = Clipboard(board: board)
    try temporaryHistory { history in
        let browser = Browser(history)
        let timer = Clipboard.monitor {
            guard let value = clipboard.poll(source: "Synthetic", ignored: false) else { return }
            do {
                try history.insert(value.entry, payload: value.payload)
                browser.reload(reset: true)
            } catch { Issue.record(error) }
        }
        defer { timer.invalidate() }
        let clock = ContinuousClock()
        for (n, mode) in [RunLoop.Mode.eventTracking, .eventTracking, .default, .eventTracking].enumerated() {
            let text = "触发 \(n)"
            board.clearContents()
            board.setString(text, forType: .string)
            let start = clock.now
            let limit = Date(timeIntervalSinceNow: 1.5)
            while browser.selected?.text != text && Date() < limit {
                _ = RunLoop.main.run(mode: mode, before: Date(timeIntervalSinceNow: 0.01))
            }
            let time = start.duration(to: clock.now)
            print("Private pasteboard to Shelf · \(mode.rawValue) · \(time)")
            try #require(browser.selected?.text == text)
            #expect(browser.items.count == n + 1)
            if ProcessInfo.processInfo.environment["STASH_LIBRARY_BENCHMARK"] == "1" {
                #expect(time < .milliseconds(500))
            }
        }
    }
}

@MainActor @Test func appKitTextViewsAcceptStashRichPlainAndLinkRepresentations() throws {
    _ = NSApplication.shared
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let clipboard = Clipboard(board: board)
    let word = "Stash 测试"
    let attributed = NSAttributedString(string: word, attributes: [.underlineStyle: NSUnderlineStyle.single.rawValue])
    let rtf = try attributed.data(from: NSRange(location: 0, length: attributed.length),
                                  documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
    try temporaryHistory { history in
        let rich = try history.insert(Entry(kind: .rich, text: word, source: "Example"), payload: rtf)
        let link = try history.insert(Entry(kind: .link, text: "https://example.org/page?q=one#section",
                                            source: "Browser", detail: "Page title"))
        for (entry, plain, richTarget) in [(rich, false, true), (rich, true, true), (rich, false, false),
                                           (link, false, false), (link, true, true)] {
            let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 420, height: 100))
            editor.isRichText = richTarget
            editor.string = "begin ... end"
            editor.setSelectedRange(NSRange(location: 6, length: 3))
            try #require(clipboard.write(entry, url: history.url(entry), plain: plain))
            try #require(editor.readSelection(from: board))
            #expect(editor.string == "begin " + entry.text + " end")
            let underline = (editor.textStorage?.attribute(.underlineStyle, at: 6, effectiveRange: nil) as? Int) ?? 0
            #expect((underline != 0) == (entry.kind == .rich && !plain && richTarget))
            #expect(!clipboard.changed)
        }
    }
}
