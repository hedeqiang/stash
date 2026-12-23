import AppKit
import SwiftUI
import Testing
@testable import Stash

/// Supply preview focus without bringing a real panel to the front.
private final class PreviewKeyPanel: FloatingPanel {
    var routed = false
    var textResponder: NSTextView?
    override var isKeyWindow: Bool { routed }
    override var firstResponder: NSResponder? { textResponder ?? super.firstResponder }
}

@MainActor
@Suite(.serialized)
struct PanelTests {
    @Test func shelfFitsItsHeaderCardsAndActions() {
        for (width, expectedSearch) in [(600, 156), (730, 180), (900, 222), (1024, 222), (1120, 304), (1440, 304)] {
            let layout = ShelfLayout(CGSize(width: width, height: 352))
            #expect(layout.search == CGFloat(expectedSearch))
            #expect(layout.card == 216 && layout.gap == 16)
            #expect(layout.header + layout.card + layout.gap + layout.footer == ShelfLayout.height)
        }
        let compact = ShelfLayout(CGSize(width: 900, height: 300))
        #expect(compact.header == 56 && compact.footer == 48)
        #expect(compact.card == 184 && compact.gap == 12)
    }

    @Test func sleepingDisplaysAndReducedMotionUseTheFinalShelfPosition() {
        let frame = CGRect(x: -1440, y: 65, width: 1440, height: 805)
        for top in [true, false] {
            let expected = CGRect(x: -1440, y: top ? 518 : 65, width: 1440, height: 352)
            for (reduced, asleep) in [(true, false), (false, true), (true, true)] {
                let layout = Panels.ShelfPlacement(screen: frame, top: top, reduceMotion: reduced, asleep: asleep)
                #expect(!layout.animate && layout.initial == expected && layout.target == expected)
            }
            let live = Panels.ShelfPlacement(screen: frame, top: top, reduceMotion: false, asleep: false)
            #expect(live.animate && live.target == expected)
            #expect(live.initial == expected.offsetBy(dx: 0, dy: top ? 34 : -34))
        }
        let small = CGRect(x: 80, y: -300, width: 800, height: 300)
        #expect(Panels.ShelfPlacement(screen: small, top: true, reduceMotion: false, asleep: true).initial == small)
    }

    @Test func preparingShelfDoesNotShowTheWindowOrFetchLinks() async throws {
        _ = NSApplication.shared
        let id = UUID().uuidString
        let root = URL.temporaryDirectory.appendingPathComponent(id)
        let defaults = try #require(UserDefaults(suiteName: id))
        defer {
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: id)
        }
        let store = try History(root: root)
        let entry = try store.insert(Entry(kind: .link, text: "https://example.org/notes", source: "Browser"))
        store.linkPreviews.connect(defaults) { _ in
            Issue.record("Hidden Shelf requested a URL")
            return LinkMetadata()
        }
        store.linkPreviews.setAutomatic(true)
        let browser = Browser(store)
        let panels = Panels()
        let panel = panels.prepareShelf(browser, width: 1200)
        defer { panel.close() }
        try await Task.sleep(for: .milliseconds(100))
        #expect(panel === panels.prepareShelf(browser, width: 1200))
        #expect(panel.contentView?.bounds.size == CGSize(width: 1200, height: 352))
        #expect(!panels.key && !panels.showing && !panel.isVisible)
        #expect(browser.selection == entry.id)
        #expect(store.linkPreviews.state(for: entry) == nil)
    }

    @Test func retentionCleanupDismissesDeletedMediaWithoutSendingTheNextCopy() throws {
        _ = NSApplication.shared
        try temporaryHistory { store in
            let app = App(isolated: true)
            app.store = store
            let expired = try store.insert(Entry(date: .distantPast, kind: .screenshot, text: "Expired", source: "QA"))
            let kept = try store.insert(Entry(kind: .text, text: "Kept", source: "QA"))
            let model = Browser(store)
            app.model = model
            app.observeDeletions()
            let panels = app.panels
            let popup = FloatingPanel(EmptyView(), size: CGSize(width: 300, height: 140))
            let pin = FloatingPanel(EmptyView(), size: CGSize(width: 300, height: 150))
            let other = FloatingPanel(EmptyView(), size: CGSize(width: 300, height: 150))
            defer { popup.close(); pin.close(); other.close() }
            panels.setPin(pin, for: expired.id)
            panels.setPin(other, for: kept.id)
            panels.quickItem = expired
            panels.review = (popup, expired)
            model.queue = [expired.id, kept.id]
            try store.clean(before: Date(timeIntervalSince1970: 0))
            model.reload()
            #expect(panels.review == nil)
            #expect(panels.quickItem == nil)
            #expect(panels.pins[expired.id] == nil)
            #expect(panels.pins[kept.id] === other)
            #expect(!popup.isVisible && !pin.isVisible && !other.isVisible)
            #expect(model.queueHeadDeleted)
            #expect(model.nextForTransfer() == nil)
            #expect(model.nextForTransfer() == kept)
        }
    }

    @Test func finderSelectionPreservesLongUnicodePathsAndTheEntireFileGroup() throws {
        _ = NSApplication.shared
        try temporaryHistory { store in
            let names = [String(repeating: "设计稿", count: 22) + " #1.pdf", "方案\n第二版 🎨.png"]
            let files = names.map { store.root.appendingPathComponent($0) }
            for file in files { try Data([1]).write(to: file) }
            let entry = try store.insert(Entry(kind: .file, text: files.map(\.path).joined(separator: "\n"), source: "Finder"),
                                         payload: JSONEncoder().encode(files))
            #expect(files[0].path.count > 96 && entry.title != files[0].path)
            let panels = Panels()
            var selections = [[URL]](), alerts = [String]()
            panels.notificationHandler = { alerts.append($0) }
            @MainActor func reveal() { panels.revealFiles(entry, store: store) { selections.append($0) } }
            reveal()
            #expect(selections == [files] && alerts.isEmpty)

            try FileManager.default.removeItem(at: files[1])
            reveal()
            #expect(selections == [files] && alerts.count == 1)
            try Data([2]).write(to: files[1])
            reveal()
            #expect(selections == [files, files] && alerts.count == 1)

            // A shortened but decodable manifest must not reveal a subset.
            try JSONEncoder().encode([files[0]]).write(to: store.url(entry))
            reveal()
            #expect(selections.count == 2 && alerts.count == 2)
            try store.delete([entry.id])
            reveal()
            #expect(selections.count == 2 && alerts.count == 3)
            #expect(alerts.allSatisfy { !$0.isEmpty && !$0.contains(store.root.path) })
        }
    }

    @Test func previewKeysUseTheDisplayedItemAndPreserveTextSelectionAndQueue() throws {
        _ = NSApplication.shared
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = App(isolated: true)
        app.store = try History(root: root)
        let selected = try app.store.insert(Entry(kind: .text, text: "Selected", source: "Notes"))
        let shown = try app.store.insert(Entry(kind: .link, text: "https://example.org/page?q=1", source: "Browser"))
        let queued = try app.store.insert(Entry(kind: .text, text: "Queued", source: "Notes"))
        let model = Browser(app.store)
        app.model = model
        model.selection = selected.id
        model.multi = [selected.id, queued.id]
        model.queue = [queued.id, shown.id]
        model.transfer = .copy
        app.panels.notificationHandler = { _ in }
        let board = app.clipboard.board
        #expect(board.name != .general)
        let panel = PreviewKeyPanel(EmptyView(), size: CGSize(width: 360, height: 240))
        defer {
            panel.routed = false
            app.panels.closePreview()
            panel.close()
            board.releaseGlobally()
        }
        panel.routed = true
        app.panels.review = (panel, shown)
        func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], text: String = "",
                 repeated: Bool = false) throws -> Bool {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
                isARepeat: repeated, keyCode: code))
            return app.key(event)
        }
        let text = NSTextView(frame: .zero)
        text.string = shown.previewAddress
        text.setSelectedRange(NSRange(location: 0, length: 5))
        panel.textResponder = text
        let stamp = board.changeCount
        let defaults = try #require(UserDefaults(suiteName: root.lastPathComponent))
        defer { defaults.removePersistentDomain(forName: root.lastPathComponent) }
        let previews = app.store.linkPreviews
        previews.connect(defaults) { _ in LinkMetadata(title: "Displayed") }
        #expect(try key(15, .command, text: "r"))
        guard case .loading = previews.state(for: shown) else {
            Issue.record("Preview refresh did not target the displayed URL")
            return
        }
        #expect(previews.state(for: selected) == nil && previews.state(for: queued) == nil)
        previews.clear()
        #expect(try key(36, repeated: true))
        #expect(try key(76, .option, repeated: true))
        // Pass through to the native text responder without actually invoking system Copy.
        #expect(try !key(8, .command, text: "c"))
        #expect(try !key(124))
        #expect(try !key(0, .command, text: "a"))
        #expect(try !key(18, .command, text: "1"))
        #expect(try !key(0, text: "a"))
        #expect(board.changeCount == stamp)
        #expect(app.panels.review?.item.id == shown.id)
        text.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(try key(8, .command, text: "c"))
        #expect(board.string(forType: .string) == shown.text)
        #expect(board.string(forType: .URL) == shown.text)
        #expect(app.panels.review == nil)
        panel.textResponder = nil
        for (code, flags) in [(UInt16(36), NSEvent.ModifierFlags()), (76, .option)] {
            board.clearContents()
            app.panels.review = (panel, shown)
            #expect(try key(code, flags))
            #expect(board.string(forType: .string) == shown.text)
            #expect(board.string(forType: .URL) == (flags.isEmpty ? shown.text : nil))
            #expect(app.panels.review == nil)
        }
        for code: UInt16 in [49, 53, 13] {
            app.panels.review = (panel, shown)
            #expect(try key(code, code == 13 ? .command : []))
            #expect(app.panels.review == nil)
        }
        #expect(!panel.isVisible)
        #expect(model.query.isEmpty)
        #expect(model.selection == selected.id)
        #expect(model.multi == [selected.id, queued.id])
        #expect(model.queue == [queued.id, shown.id])
    }

    @Test func keyboardAndRecentCommands() throws {
        _ = NSApplication.shared
        let rows = (0..<7).map { Entry(kind: .text, text: "Entry \($0)", source: "Example") }
        let model = StatusChoices(recent: rows, paused: true, skip: true, history: true, pins: true, queued: true)
        #expect(model.recent.count == 4)
        #expect(model.history.contains(.restore))
        for command in model.main + model.history + model.footer {
            let symbol = try #require(command.icon)
            #expect(NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil)
        }
        #expect(model.main.contains(.action(.pasteNext)))
        let stale = StatusChoices(recent: [], paused: false, skip: false, history: true, pins: false,
                                  queued: true, transfer: .copy, queueHeadDeleted: true)
        #expect(stale.title(.action(.pasteNext)) == L("Remove deleted item", "移除失效队首"))
        #expect(model.main == [Action.region, .window, .display, .scroll, .record, .text, .selection,
                               .translate, .input, .shelf, .pasteNext].map(StatusChoices.Command.action))
        #expect(model.title(.action(.pause)) != Action.pause.label)
        var result: StatusChoices.Command?
        model.choose = { result = $0 }
        func send(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], _ text: String = "",
                  repeated: Bool = false) throws {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                                     windowNumber: 0, context: nil, characters: text,
                                                     charactersIgnoringModifiers: text, isARepeat: repeated, keyCode: code))
            #expect(model.key(event))
        }
        for code: UInt16 in [123, 124, 125, 126, 48] {
            let voiceOver = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.control, .option],
                timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: code))
            #expect(!model.key(voiceOver))
        }
        #expect(model.highlight == nil)
        try send(48, .shift)
        #expect(model.highlight == .quit)
        try send(125)
        #expect(model.highlight == .action(.region))
        for command in model.main.dropFirst() {
            try send(125)
            #expect(model.highlight == command)
            try send(36)
            #expect(result == command)
        }
        result = nil
        model.highlight = .action(.pasteNext)
        try send(125)
        try send(124)
        try send(36, repeated: true)
        try send(21, .command, "4", repeated: true)
        #expect(result == nil)
        try send(36)
        #expect(result == .recent(rows[1].id))
        try send(125)
        #expect(model.highlight == .action(.pause))
        try send(21, .command, "4")
        #expect(result == .recent(rows[3].id))
        model.shortcuts[.window] = Shortcut.initial(.region)
        try send(21, [.command, .shift], "4")
        #expect(result == .action(.window))
        try send(43, .command, ",")
        #expect(result == .action(.settings))
    }

    @Test func statusAndCapturePanels() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try History(root: root)
        let chart = try sample(prices: false)
        let data = try #require(Bitmap.png(chart))
        var items = [
            Entry(kind: .screenshot, text: "Weekly active users", source: "Example"),
            Entry(kind: .text, text: "Ship the onboarding fix", source: "Notes"),
            Entry(kind: .color, text: "#5B8DEF", source: "Design"),
            Entry(kind: .code, text: "git switch -c", source: "Editor")
        ]
        for index in items.indices {
            items[index].date = Date(timeIntervalSince1970: Double(100 - index))
            let pixels = index == 0 ? data : nil
            try store.insert(items[index], payload: pixels, thumbnail: pixels)
        }
        let recent = try store.list(limit: 4)
        let first = try #require(recent.first)
        #expect(first.id == items[0].id)
        let choices = StatusChoices(recent: recent, paused: false, skip: false, history: true, pins: false, queued: false)
        for action in Action.allCases { choices.shortcuts[action] = Shortcut.initial(action) }
        let menu = StatusSheet(choices: choices, store: store)
        #expect(menu.size.width == 320)
        #expect(menu.size.height == 582 && !menu.scrolls)
        try await snapshot("Menu", menu, menu.size)
        try await snapshot("Menu-Light", menu, menu.size, appearance: .aqua)
        let compact = StatusSheet(choices: choices, store: store, availableHeight: 540)
        #expect(compact.size.height <= 540 && !compact.scrolls && compact.rowHeight >= 26)
        let short = StatusSheet(choices: choices, store: store, availableHeight: 400)
        #expect(short.size.height == 400 && short.scrolls)
        try await snapshot("Menu-Short", short, short.size)
        // Paused history, a queued item and pinned windows add rows. Chinese labels must still fit.
        let busy = StatusChoices(recent: recent, paused: true, skip: true, history: true, pins: true, queued: true)
        for action in Action.allCases { busy.shortcuts[action] = Shortcut.initial(action) }
        let active = StatusSheet(choices: busy, store: store)
        try await snapshot("Menu-Active", active, active.size)
        try await inChinese {
            try await snapshot("Menu-zh-Light", menu, menu.size, appearance: .aqua)
            let skipping = StatusChoices(recent: recent, paused: false, skip: true, history: true, pins: false, queued: false)
            skipping.shortcuts = choices.shortcuts
            let privateCopy = StatusSheet(choices: skipping, store: store)
            try await snapshot("Menu-Skip-zh", privateCopy, privateCopy.size, appearance: .aqua)
            let sheet = StatusSheet(choices: busy, store: store)
            try await snapshot("Menu-zh", sheet, sheet.size)
        }
        let model = Browser(store)
        let app = App(isolated: true)
        app.store = store
        app.model = model
        let native = NSMenu()
        app.menuNeedsUpdate(native)
        for command in native.items where command.action != nil && command.target === app {
            #expect(command.image != nil)
        }
        let actions = Set(native.items.compactMap { $0.representedObject as? String })
        for action: Action in [.display, .region, .window, .record, .text, .translate, .input, .library, .settings] {
            #expect(actions.contains(action.rawValue))
        }
        #expect(native.items.compactMap { $0.representedObject as? UUID } == items.map(\.id))
        try await snapshot("QuickActions", QuickActions(model: model, item: first, shortcut: "⇧⌘V", close: {}), QuickActions.size)
        try await snapshot("QuickActions-Light", QuickActions(model: model, item: first, shortcut: "⇧⌘V", close: {}), QuickActions.size, appearance: .aqua)
        try await inChinese {
            try await snapshot("QuickActions-zh", QuickActions(model: model, item: first, shortcut: "⇧⌘V", close: {}), QuickActions.size)
        }
        let image = NSImage(cgImage: try sample(prices: true), size: CGSize(width: 364, height: 200))
        let pin = PinView(title: "Plans & billing", image: image, update: { _, _ in }, close: {})
        try await snapshot("Pin", pin, CGSize(width: 382, height: 244))
        try await snapshot("Pin-Light", pin, CGSize(width: 382, height: 244), appearance: .aqua)
        try await inChinese {
            try await snapshot("Pin-zh", pin, CGSize(width: 382, height: 244))
        }
    }

    private func snapshot<V: View>(_ name: String, _ view: V, _ size: CGSize, appearance: NSAppearance.Name = .darkAqua) async throws {
        let panel = FloatingPanel(view, size: size, interactive: false, radius: 12)
        panel.appearance = NSAppearance(named: appearance)
        defer { panel.contentView = nil; panel.close() }
        let host = try #require(panel.contentView)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(60))
        host.layoutSubtreeIfNeeded()
        #expect(!panel.isVisible)
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(host.bounds.size == size)
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        #expect(png.count > 2_500)
        if let folder = ProcessInfo.processInfo.environment["STASH_SNAPSHOTS"], !folder.isEmpty {
            let directory = URL(fileURLWithPath: folder, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try png.write(to: directory.appendingPathComponent(name + ".png"), options: .atomic)
        }
    }

    private func sample(prices: Bool) throws -> CGImage {
        let size = prices ? CGSize(width: 364, height: 200) : CGSize(width: 282, height: 140)
        let canvas = NSImage(size: size, flipped: true) { rect in
            let ink = NSColor(srgbRed: 0.12, green: 0.14, blue: 0.2, alpha: 1)
            let orange = NSColor(srgbRed: 0.92, green: 0.45, blue: 0.26, alpha: 1)
            let line = NSColor(white: 0.87, alpha: 1)
            func label(_ text: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat) {
                text.draw(at: CGPoint(x: x, y: y), withAttributes: [.font: NSFont.boldSystemFont(ofSize: size), .foregroundColor: ink])
            }
            NSColor.white.setFill()
            rect.fill()
            if prices {
                for (i, plan) in ["Starter", "Team", "Enterprise"].enumerated() {
                    let x = CGFloat(12 + i * 116)
                    let card = NSBezierPath(roundedRect: CGRect(x: x, y: 12, width: 106, height: 176), xRadius: 6, yRadius: 6)
                    card.lineWidth = i == 1 ? 2 : 1
                    (i == 1 ? ink : line).setStroke()
                    card.stroke()
                    label(plan, x + 9, 21, 11)
                    label(["$9", "$29", "Custom"][i], x + 9, 38, 14)
                    line.setFill()
                    CGRect(x: x + 9, y: 66, width: 78, height: 3).fill()
                    CGRect(x: x + 9, y: 74, width: 56, height: 3).fill()
                    let action = NSBezierPath(roundedRect: CGRect(x: x + 8, y: 159, width: 90, height: 20), xRadius: 4, yRadius: 4)
                    if i == 1 {
                        ink.setFill()
                        action.fill()
                        "Upgrade".draw(at: CGPoint(x: x + 32, y: 163), withAttributes: [
                            .font: NSFont.systemFont(ofSize: 10, weight: .medium), .foregroundColor: NSColor.white
                        ])
                        orange.setStroke()
                        let mark = NSBezierPath(roundedRect: action.bounds.insetBy(dx: -3, dy: -3), xRadius: 6, yRadius: 6)
                        mark.lineWidth = 2
                        mark.stroke()
                    } else { line.setStroke(); action.stroke() }
                }
            } else {
                label("Weekly active users", 9, 12, 9)
                label("24.8k", 240, 10, 12)
                for (i, height) in [40, 61, 48, 84, 70, 54].enumerated() {
                    orange.withAlphaComponent(i == 3 ? 1 : i == 1 || i == 4 ? 0.55 : 0.30).setFill()
                    CGRect(x: 10 + i * 45, y: 128 - height, width: 39, height: height).fill()
                }
            }
            return true
        }
        return try #require(canvas.cgImage(forProposedRect: nil, context: nil, hints: nil))
    }
}

extension PanelTests {
    @Test func restorePinsUpdatesBothTheWindowAndItsCurrentControls() {
        _ = NSApplication.shared
        let panels = Panels()
        let panel = PreviewKeyPanel(EmptyView(), size: CGSize(width: 200, height: 120))
        let id = UUID()
        defer { panels.unpin(id); panel.close() }
        let first = PinState(), replacement = PinState()
        first.through = true
        replacement.through = true
        panels.setPin(panel, for: id, state: first)
        panels.setPin(panel, for: id, state: replacement)
        panel.ignoresMouseEvents = true
        panels.restorePins()
        #expect(!panel.ignoresMouseEvents && !replacement.through)
        #expect(first.through)
    }

    @Test func escapeAndCommandWCloseOnlyTheFocusedPin() throws {
        _ = NSApplication.shared
        let app = App(isolated: true)
        let first = PreviewKeyPanel(EmptyView(), size: CGSize(width: 200, height: 120))
        let second = PreviewKeyPanel(EmptyView(), size: CGSize(width: 200, height: 120))
        defer { first.close(); second.close() }
        let a = UUID(), b = UUID()
        app.panels.setPin(first, for: a)
        app.panels.setPin(second, for: b)
        func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws -> Bool {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: code))
            return app.key(event)
        }
        #expect(try !key(53))
        first.routed = true
        #expect(try !key(53, .shift))
        #expect(try key(53))
        #expect(app.panels.pins[a] == nil && app.panels.pins[b] === second)
        first.routed = false
        second.routed = true
        #expect(try key(13, .command))
        #expect(!app.panels.hasPins)
    }

    @Test func toastsFitTheirTextAndStatusSwitchesReportTheirState() {
        let short = Panels.toastSize("Copied")
        let long = Panels.toastSize(String(repeating: "Clipboard history paused — copies aren’t saved. ", count: 4))
        #expect(short.width < 200 && short.height < 50)
        #expect(long.width <= 400 + 4 + 36)
        #expect(long.height >= short.height + 30, "\(short) \(long)")
        let paused = StatusChoices(recent: [], paused: true, skip: false, history: true, pins: false, queued: false)
        #expect(paused.isOn(.action(.pause)) == true && paused.isOn(.action(.skip)) == false)
        #expect(paused.isOn(.action(.library)) == nil)
        #expect(paused.title(.action(.pause)) == L("Pause clipboard history", "暂停记录剪贴板"))
    }
}
