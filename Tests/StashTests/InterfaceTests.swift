import AppKit
import SwiftUI
import Testing
@testable import Stash

/// Render only app views with generated entries. Never order windows on screen, sample
/// the desktop, poll the system pasteboard, register shortcuts, or request permissions.
@Suite(.serialized)
@MainActor
struct InterfaceTests {
    @Test func brandUsesDifferentVectorsForShelfAndMenuBar() throws {
        _ = NSApplication.shared
        let badge = try #require(StashBrand.badge)
        let menu = try #require(StashBrand.status)
        #expect(badge.size.width == badge.size.height)
        #expect(!badge.isTemplate)
        #expect(menu.size == NSSize(width: 20, height: 20))
        #expect(menu.isTemplate)
        #expect(badge.representations.contains { $0 is NSPDFImageRep })
        #expect(menu.representations.contains { $0 is NSPDFImageRep })
    }

    @Test func textContrastInBothAppearances() throws {
        _ = NSApplication.shared
        func luminance(_ color: Color) -> Double {
            guard let c = NSColor(color).usingColorSpace(.sRGB) else { Issue.record("Missing RGB components"); return 0 }
            func linear(_ component: Double) -> Double {
                component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(c.redComponent) + 0.7152 * linear(c.greenComponent) + 0.0722 * linear(c.blueComponent)
        }
        func contrast(_ label: Color, _ background: Color) -> Double {
            let a = luminance(label), b = luminance(background)
            return (max(a, b) + 0.05) / (min(a, b) + 0.05)
        }
        for name: NSAppearance.Name in [.aqua, .darkAqua] {
            let appearance = try #require(NSAppearance(named: name))
            appearance.performAsCurrentDrawingAppearance {
                #expect((luminance(Ink.base) > 0.5) == (name == .aqua))
                let labels = [Ink.text, Ink.muted, Ink.link, Ink.accent, Ink.warning, Ink.danger, Ink.success]
                let surfaces = [Ink.base, Ink.canvas, Ink.card, Ink.hover, Ink.selected]
                for color in surfaces + labels + [Ink.onAccent, Ink.pressed, Ink.line] {
                    guard let c = NSColor(color).usingColorSpace(.sRGB) else { Issue.record("Missing color"); continue }
                    #expect(abs(c.redComponent - c.greenComponent) < 0.001)
                    #expect(abs(c.greenComponent - c.blueComponent) < 0.001)
                }
                for surface in surfaces {
                    for label in labels { #expect(contrast(label, surface) >= 4.5) }
                }
                for action in [Ink.accent, Ink.pressed] { #expect(contrast(Ink.onAccent, action) >= 4.5) }
            }
        }
    }

    @Test func offscreenViews() async throws {
        _ = NSApplication.shared
        let domain = "Stash.InterfaceTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(domain)
        defer {
            defaults.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: root)
        }
        defaults.set("/Pictures/Stash", forKey: "folder")
        defaults.set(true, forKey: "grid")
        let store = try History(root: root)
        let empty = Browser(store)
        try await render("Shelf-FirstCopy", 900, 352, Shelf(model: empty), defaults)
        empty.historyPaused = true
        try await render("Shelf-Paused", 900, 352, Shelf(model: empty), defaults)
        try await render("Shelf-Paused-Light", 900, 352, Shelf(model: empty), defaults, appearance: .aqua)
        try seed(store)
        let browser = Browser(store)
        #expect(browser.selected?.kind == .screenshot)
        try await render("Shelf", 1440, 352, Shelf(model: browser), defaults)
        try await render("Shelf-Compact", 900, 300, Shelf(model: browser), defaults)
        try await inChinese {
            let localized = try History(root: root.appendingPathComponent("Shelf-zh"))
            try seed(localized)
            let chinese = Browser(localized)
            try await render("Shelf-zh", 1440, 352, Shelf(model: chinese), defaults)
            try await render("Shelf-zh-Light", 1440, 352, Shelf(model: chinese), defaults, appearance: .aqua)
            chinese.queuing = true
            chinese.choose(chinese.items[2])
            chinese.choose(chinese.items[0])
            try await render("Shelf-Queue-zh", 1440, 352, Shelf(model: chinese), defaults)
        }
        browser.queuing = true
        browser.choose(browser.items[2])
        browser.choose(browser.items[0])
        #expect(browser.next?.kind == .translation)
        try await render("Shelf-Queue", 1024, 352, Shelf(model: browser), defaults)
        try await render("Shelf-Queue-Light", 1024, 352, Shelf(model: browser), defaults, appearance: .aqua)
        browser.transfer = .copy
        try await render("Shelf-CopyQueue", 730, 352, Shelf(model: browser), defaults)
        browser.historyPaused = true
        try await render("Shelf-PausedQueue", 730, 352, Shelf(model: browser), defaults)
        try await render("Shelf-Narrow", 600, 300, Shelf(model: browser), defaults)
        browser.itemsDeletedFromQueue([browser.items[2].id])
        try await render("Shelf-Deleted", 730, 352, Shelf(model: browser), defaults)
        browser.historyPaused = false
        browser.queue.removeAll()
        browser.queuing = false
        try await render("Shelf-CopyOnly", 1024, 352, Shelf(model: browser), defaults)
        // A pinboard scopes the type strip and its counts.
        let snippets = try #require(browser.boards.first { $0.color == 2 })
        browser.pinboard = snippets.id
        browser.filter = .text
        #expect(!browser.items.isEmpty && browser.items.allSatisfy { $0.boards.contains(snippets.id) && $0.kind.isText })
        #expect(browser.scopedCounts[.all] == browser.counts[.board(snippets.id)])
        try await render("Shelf-Pinboard", 1440, 352, Shelf(model: browser), defaults)
        try await render("Shelf-Pinboard-Light", 1024, 352, Shelf(model: browser), defaults, appearance: .aqua)
        try await inChinese {
            try await render("Shelf-Pinboard-zh", 1024, 352, Shelf(model: browser), defaults)
        }
        let long = Board(name: "Work — mobile and desktop design references", color: 3)
        try store.save(long)
        browser.reload()
        browser.pinboard = long.id
        browser.filter = .translations
        try await render("Shelf-LongName", 730, 352, Shelf(model: browser), defaults)
        try await render("Shelf-Combined", 600, 300, Shelf(model: browser), defaults)
        browser.openShelf()
        browser.query = "no-matching-item"
        #expect(browser.items.isEmpty)
        try await render("Shelf-Empty", 1024, 352, Shelf(model: browser), defaults)

        let translucent = Entry(kind: .color, text: "#5B8DEF80", source: "Picker")
        try await render("Color-Alpha", 270, 180, EntryPreview(item: translucent, store: store), defaults)

        let libraryStore = try History(root: root.appendingPathComponent("Library"))
        try seed(libraryStore, scene: .library)
        defaults.set("Safari", forKey: "smartSources")
        try libraryStore.importSourceFilters(defaults)
        let library = Browser(libraryStore)
        library.library = true
        #expect(library.counts[.all] == 12)
        #expect(library.counts[.captures] == 5 && library.counts[.recordings] == 2)
        #expect(library.counts[.source("Safari")] == 3)
        #expect(library.counts[.ocr] == 3)
        #expect(library.boards.allSatisfy { library.counts[.board($0.id)] == 4 })
        try await render("Library", 1380, 846, Library(model: library), defaults)
        try await render("Library-Light", 1380, 846, Library(model: library), defaults, appearance: .aqua)
        #expect(library.libraryColumns == Library.columns(for: 1380 - 224 - 300 - 2 - 2 * Library.contentInset))
        // Every kind gets its own inspector content. The narrow inspector must fit its toolbar.
        for kind in Kind.allCases {
            guard let item = library.items.first(where: { $0.kind == kind }) else { continue }
            library.chooseInLibrary(item, extending: false, range: false)
            try await render("Inspector-\(kind)", 274, 846, Detail(model: library, item: item), defaults)
        }
        library.chooseInLibrary(library.items[0], extending: false, range: false)
        try await render("Library-Compact", 1100, 700, Library(model: library), defaults)
        try await render("Library-Minimum", 920, 530, Library(model: library), defaults)
        #expect(library.libraryColumns == 2)
        try await inChinese {
            // Same window size, language, dates and media types as page 7 of the UI specification.
            let reference = try History(root: root.appendingPathComponent("Library-zh"))
            try seed(reference, scene: .reference)
            let localized = Browser(reference, library: true)
            #expect(Library.sections(localized.items).map { $0.items.count } == [8, 1])
            #expect(Library.initialSize == CGSize(width: 1380, height: 700))
            try await render("Library-zh-Light", 1380, 700, Library(model: localized), defaults, appearance: .aqua)
            #expect(localized.libraryColumns == 4)
            try await render("Library-zh", 1380, 700, Library(model: localized), defaults)
            try await render("Library-Compact-zh", 1100, 700, Library(model: localized), defaults)
            #expect(localized.libraryColumns == 3)
            localized.chooseInLibrary(localized.items[3], extending: false, range: true)
            try await render("Library-Multi-zh", 1100, 700, Library(model: localized), defaults, appearance: .aqua)
            try await render("Library-Multi-Wide-zh", 1380, 700, Library(model: localized), defaults, appearance: .aqua)
            localized.chooseInLibrary(localized.items[0], extending: false, range: false)
            defaults.set(false, forKey: "grid")
            try await render("Library-List-zh", 960, 630, Library(model: localized), defaults)
            defaults.set(true, forKey: "grid")
        }
        library.chooseInLibrary(library.items[3], extending: false, range: true)
        #expect(library.chosenItems.map(\.id) == library.items.prefix(4).map(\.id))
        try await render("Library-Multi", 1380, 846, Library(model: library), defaults)
        library.chooseInLibrary(library.items[0], extending: false, range: false)
        defaults.set(false, forKey: "grid")
        try await render("Library-List", 960, 630, Library(model: library), defaults)
        try await render("Library-List-Light", 960, 630, Library(model: library), defaults, appearance: .aqua)

        #expect(library.libraryColumns == 1)
        let links = SmartFilter(name: L("Reading list", "稍后阅读"), source: "Safari", kind: .link)
        try await render("Filter-Editor", 440, 324, SmartFilterEditor(model: library, draft: links), defaults)
        try library.saveFilter(links)
        #expect(library.items.count == 1)
        try await render("Filter-Library", 920, 570, Library(model: library), defaults)
        try await render("Filter-Editor-Light", 440, 324, SmartFilterEditor(model: library, draft: links), defaults, appearance: .aqua)
        var onlyFavorites = links
        onlyFavorites.favoritesOnly = true
        try library.saveFilter(onlyFavorites)
        #expect(library.items.isEmpty)
        try await render("Filter-Empty", 920, 570, Library(model: library), defaults)

        let appURL = try appFixture(in: root)
        let permissions = PermissionState(preview: appURL)
        let guide = PermissionGuide(kind: .accessibility, appURL: appURL, request: {}, close: {})
        try await render("PermissionGuide", Int(PermissionGuide.size.width), Int(PermissionGuide.size.height), guide, defaults)
        try await render("PermissionGuide-Light", Int(PermissionGuide.size.width), Int(PermissionGuide.size.height), guide, defaults, appearance: .aqua)
        let rejected = PermissionState(preview: appURL)
        rejected.finishedDrop(.accessibility, accepted: false)
        let feedback = PermissionGuide(kind: .accessibility, appURL: appURL, request: {}, close: {}, state: rejected)
        try await render("PermissionRejected", Int(PermissionGuide.size.width), Int(PermissionGuide.size.height), feedback, defaults)
        rejected.finishedDrop(.accessibility, accepted: true)
        try await render("PermissionWaiting", Int(PermissionGuide.size.width), Int(PermissionGuide.size.height), feedback, defaults, appearance: .aqua)
        let screenGuide = PermissionGuide(kind: .screen, appURL: appURL, request: {}, close: {})
        try await render("PermissionScreenGuide", Int(PermissionGuide.size.width), Int(PermissionGuide.size.height), screenGuide, defaults)
        let initial = Welcome(permissions: permissions, stage: 0, done: { _ in })
        try await render("Welcome", 570, 382, initial, defaults)
        try await render("Welcome-Light", 570, 382, initial, defaults, appearance: .aqua)
        let granted = PermissionState(preview: appURL, allowed: [.screen, .accessibility])
        #expect(granted.grants == ["screen": true, "accessibility": true, "microphone": false, "camera": false])
        #expect(granted.requested.isEmpty)
        #expect(permissions.grants.values.allSatisfy { !$0 })
        let ready = Welcome(permissions: granted, stage: 2, done: { _ in })
        try await render("Welcome-Ready", 570, 382, ready, defaults)
        // The drag helper appears only after Allow… has been clicked.
        let asked = PermissionState(preview: appURL, requested: [.screen, .accessibility])
        for stage in 1...2 {
            let welcome = Welcome(permissions: asked, stage: stage, done: { _ in })
            try await render("Permission-\(stage)", 570, 382, welcome, defaults)
        }
        try await inChinese {
            try await render("Welcome-zh", 570, 382, initial, defaults, appearance: .aqua)
            try await render("Permission-zh", 570, 382, Welcome(permissions: asked, stage: 1, done: { _ in }), defaults)
            try await render("PermissionGuide-zh", Int(PermissionGuide.size.width), Int(PermissionGuide.size.height), guide, defaults)
            let board = BoardEdit(model: library, board: Board(name: "设计参考", color: 1))
            let filter = SmartFilterEditor(model: library, draft: SmartFilter(name: "稍后阅读", source: "Safari", kind: .link))
            let report = DiagnosticPreview(report: DiagnosticTotals(launches: 8, captures: 20, recordings: 4, translations: 9, pastes: 21))
            try await render("BoardEdit-zh", 336, Int(NSHostingView(rootView: board).fittingSize.height.rounded(.up)), board, defaults)
            try await render("Filter-Editor-zh", 440, 324, filter, defaults, appearance: .aqua)
            try await render("Diagnostic-zh", 523, Int(NSHostingView(rootView: report).fittingSize.height.rounded(.up)), report, defaults)
        }
        // Bind the factory shortcuts without registering hot keys. macOS owns ⇧⌘4 here.
        let shortcuts = Shortcuts(defaults: defaults, register: { _, _ in {} },
                                  system: { [SystemHotKey(code: 21, modifiers: 768)] })
        shortcuts.start()
        #expect(shortcuts.usedByMacOS(.region) && !shortcuts.usedByMacOS(.window))
        let conflicts = Welcome(permissions: asked, shortcuts: shortcuts, stage: 1, done: { _ in })
        try await render("Permission-Shortcuts", 570, 382, conflicts, defaults)
        for page in Page.allCases {
            let session = SettingsSession(page: page) { Issue.record("Unexpected discard"); return false }
            let view = SettingsView(session: session, shortcuts: shortcuts, translation: .init(), store: store,
                                    cleanup: { _ in Issue.record("Unexpected cleanup") },
                                    notify: { _ in Issue.record("Unexpected notification") }, permissions: permissions)
            try await render("Settings-\(page)", 1024, 782, view, defaults)
            try await render("Settings-\(page)-Minimum", 790, 560, view, defaults)
            try await render("Settings-\(page)-Light", 1024, 782, view, defaults, appearance: .aqua)
            try await inChinese {
                try await render("Settings-\(page)-zh", 1024, 782, view, defaults)
                let height = page == .shortcuts ? 1200 : page == .privacy ? 1200 : page == .translate ? 870 : 782
                try await render("Settings-\(page)-zh-Light", 1024, height, view, defaults, appearance: .aqua)
                if page == .privacy {
                    defaults.set(true, forKey: "ignoreVerificationCodes")
                    defer { defaults.removeObject(forKey: "ignoreVerificationCodes") }
                    try await render("Settings-privacy-Codes-zh", 1024, 680, view, defaults, appearance: .aqua)
                }
            }
        }
    }

    @Test func linkCardsWithAndWithoutWebMetadata() async throws {
        _ = NSApplication.shared
        let domain = "Stash.LinkUITests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(domain)
        defer {
            defaults.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: root)
        }
        let store = try History(root: root)
        let now = Date()
        let links = [
            ("https://stash.example.org/guide", ""),
            ("https://type.example.org/notes", L("A guide to typography", "给设计师的排版指南")),
            ("https://docs.example.com/release-checklist", ""),
            ("https://studio.example.net/story", L("Designing a better experience for readers on small screens", "为小屏幕设计更舒适的长文阅读体验")),
            ("https://press.example.org/weekly?ref=sample", L("Weekly roundup", "本周精选"))
        ]
        for (index, link) in links.enumerated() {
            let id = try #require(UUID(uuidString: "00000000-0000-4000-8000-0000000000\(index)0"))
            try store.insert(Entry(id: id, date: now.addingTimeInterval(Double(index) * -121), kind: .link,
                                   text: link.0, source: "Safari", detail: link.1))
        }
        let badge = try #require(StashBrand.badge)
        // Keep fixtures independent of a GPU on virtualized Intel test hosts.
        func artwork(_ width: Int, _ height: Int, draw: () -> Void) throws -> Data {
            let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0))
            let graphics = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = graphics
            draw()
            return try #require(bitmap.representation(using: .png, properties: [:]))
        }
        let image = try artwork(1024, 536) {
            let colors = [NSColor(srgbRed: 0.35, green: 0.22, blue: 0.20, alpha: 1),
                          NSColor(srgbRed: 0.12, green: 0.12, blue: 0.15, alpha: 1),
                          NSColor(srgbRed: 0.07, green: 0.07, blue: 0.09, alpha: 1)]
            NSGradient(colors: colors)?.draw(in: NSRect(x: 0, y: 0, width: 1024, height: 536), angle: -30)
            let title = NSAttributedString(string: "Stash", attributes: [
                .font: NSFont.systemFont(ofSize: 130, weight: .bold), .foregroundColor: NSColor.white
            ])
            let left = (1024 - 198 - title.size().width) / 2
            badge.draw(in: NSRect(x: left, y: 183, width: 170, height: 170))
            title.draw(at: NSPoint(x: left + 198, y: (536 - title.size().height) / 2))
        }
        let icon = try artwork(64, 64) { badge.draw(in: NSRect(x: 0, y: 0, width: 64, height: 64)) }
        let metadata = LinkMetadata(title: L("Stash for Mac · Quick start", "Stash for Mac 使用指南"),
                                    summary: L("Save links, search your clipboard and organize screenshots on your Mac.",
                                               "在 Mac 上收藏链接、搜索剪贴板历史，用固定板整理截图。"),
                                    image: image, icon: icon)
        let browser = Browser(store)
        let item = try #require(browser.selected)
        let samples: [(NSColor, LinkIconBacking)] = [(.black, .light), (.white, .dark), (.clear, .missing)]
        let icons = try samples.map { color, expected in
            let png = try artwork(64, 64) {
                NSColor.clear.setFill()
                NSRect(x: 0, y: 0, width: 64, height: 64).fill(using: .copy)
                color.setFill()
                NSBezierPath(ovalIn: NSRect(x: 12, y: 6, width: 40, height: 52)).fill()
            }
            #expect(LinkIconBacking(NSImage(data: png)) == expected)
            return png
        }
        let cards = HStack(spacing: 12) {
            ForEach(icons.indices, id: \.self) { index in
                LinkCard(item: item, metadata: LinkMetadata(icon: icons[index]), layout: .shelf, loading: false)
            }
        }.padding(12).background(Ink.base)
        try await render("Link-Icons", 630, 190, cards, defaults)
        try await render("Link-Icons-Light", 630, 190, cards, defaults, appearance: .aqua)
        let previews = store.linkPreviews
        var requests = [URL]()
        previews.connect(defaults) { url in
            requests.append(url)
            if requests.count > 1 { throw URLError(.notConnectedToInternet) }
            return metadata
        }
        previews.setAutomatic(true)
        try await render("Link-Fallback", 720, 400, EntryPreview(item: item, store: store, layout: .full), defaults)
        #expect(requests.isEmpty)
        previews.setAutomatic(false)
        browser.transfer = .copy
        try await render("Link-Compact", 760, 352, Shelf(model: browser), defaults)
        try await render("Link-Compact-Light", 760, 352, Shelf(model: browser), defaults, appearance: .aqua)
        try await render("Link-Copy", 900, 352, Shelf(model: browser), defaults)
        #expect(requests.isEmpty)
        browser.transfer = .paste
        previews.request(item, manual: true)
        for _ in 0..<100 where previews.metadata(for: item) == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(previews.metadata(for: item) == metadata)
        try await render("Link-Shelf", 1140, 352, Shelf(model: browser), defaults)
        try await render("Link-Shelf-Light", 1140, 352, Shelf(model: browser), defaults, appearance: .aqua)
        try await render("Link-QuickLook", 720, 400, EntryPreview(item: item, store: store, layout: .full), defaults)
        try await render("Link-QuickLook-Light", 720, 400, EntryPreview(item: item, store: store, layout: .full), defaults, appearance: .aqua)
        browser.library = true
        defaults.set(true, forKey: "grid")
        try await render("Link-Library", 1160, 710, Library(model: browser), defaults)
        try await render("Link-Library-Light", 1160, 710, Library(model: browser), defaults, appearance: .aqua)
        defaults.set(false, forKey: "grid")
        try await render("Link-List", 940, 630, Library(model: browser), defaults)
        browser.filter = .links
        browser.selection = browser.items[3].id
        try await render("Link-Long", 920, 530, Library(model: browser), defaults)
        try await render("Link-Long-Light", 920, 530, Library(model: browser), defaults, appearance: .aqua)
        #expect(requests == [item.webURL])
        browser.query = "Stash"
        previews.request(item, manual: true)
        for _ in 0..<100 {
            if case .failed = previews.state(for: item) { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(previews.metadata(for: item) == metadata)
        #expect(browser.selection == item.id)
        try await render("Link-Offline", 940, 630, Library(model: browser), defaults)
        for (index, route) in ["team-a/notes/issues/42", "team-b/notes/issues/42", "team-b/notes/pull/42"].enumerated() {
            let id = try #require(UUID(uuidString: "00000000-0000-4000-8000-00000000005\(index)"))
            try store.insert(Entry(id: id, date: now.addingTimeInterval(Double(index) * -121), kind: .link,
                                   text: "https://github.com/\(route)?ref=sample", source: "Safari"))
        }
        browser.library = false
        browser.query = "github.com"
        try await render("Link-Related", 760, 352, Shelf(model: browser), defaults)
        #expect(requests == [item.webURL, item.webURL])
    }

    private func appFixture(in root: URL) throws -> URL {
        let app = root.appendingPathComponent("Test folder #1 授权/Stash.app")
        let contents = app.appendingPathComponent("Contents")
        let executable = contents.appendingPathComponent("MacOS/Stash")
        try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: contents.appendingPathComponent("Resources"), withIntermediateDirectories: true)
        let info = ["CFBundleName": "Stash", "CFBundleIdentifier": "com.hedeqiang.stash",
                    "CFBundleExecutable": "Stash", "CFBundlePackageType": "APPL", "CFBundleIconFile": "Stash.icns"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let icon = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/Stash.icns")
        try FileManager.default.copyItem(at: icon, to: contents.appendingPathComponent("Resources/Stash.icns"))
        return app
    }

    @Test func translationEditsSurviveCancelledTabChangesAndWindowClose() {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: .zero, styleMask: .closable, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        var prompts = 0
        var discard = false
        let session = SettingsSession(page: .translate) { prompts += 1; return discard }
        window.delegate = session
        session.hasServiceEdits = true
        session.select(.translate)
        #expect(prompts == 0)
        session.select(.general)
        #expect(session.page == .translate && session.hasServiceEdits)
        #expect(!session.windowShouldClose(window))
        #expect(prompts == 2)
        discard = true
        session.select(.privacy)
        #expect(session.page == .privacy && !session.hasServiceEdits)
        #expect(session.windowShouldClose(window))
        #expect(prompts == 3)
        window.close()
        #expect(window.delegate == nil)
        #expect(window.contentView == nil)
    }

    @Test func quitAndUpdateWaitForImageWritesAndRespectUnsavedSettings() {
        _ = NSApplication.shared
        let app = App(isolated: true)
        var messages = [String]()
        app.panels.notificationHandler = { messages.append($0) }
        let window = NSWindow(contentRect: .zero, styleMask: .closable, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        var prompts = 0
        let session = SettingsSession(page: .translate) { prompts += 1; return false }
        window.delegate = session
        app.settingsWindow = window
        app.pendingImages = 1
        #expect(app.applicationShouldTerminate(NSApp) == .terminateCancel)
        #expect(!app.canEndSession(forUpdate: true))
        app.pendingImages = 0
        session.hasServiceEdits = true
        #expect(!app.canEndSession(forUpdate: true))
        #expect(prompts == 0 && messages.count == 3)
        #expect(app.applicationShouldTerminate(NSApp) == .terminateCancel)
        #expect(prompts == 1 && session.hasServiceEdits)
        session.hasServiceEdits = false
        #expect(app.canEndSession(forUpdate: true))
        #expect(app.applicationShouldTerminate(NSApp) == .terminateNow)
    }

    @Test func openingAccessibilitySettingsRequestsAccessBeforeOpeningThePane() {
        for permission in AppPermission.allCases {
            for granted in [false, true] {
                var events = [String]()
                let opened = permission.openSettings(granted: granted, prompt: {
                    events.append("prompt")
                }, openURL: { url in
                    events.append(url.absoluteString)
                    return false
                })
                let expected = permission == .accessibility && !granted ? ["prompt"] : []
                #expect(events == expected + [permission.settingsURL.absoluteString])
                #expect(!opened)
            }
        }
    }

    @Test func dragOutcomesNeverGrantPermissionsOrReportSuccessOnAnotherRow() {
        let state = PermissionState(preview: nil, allowed: [.screen])
        state.finishedDrop(.accessibility, accepted: false)
        let rejected = state.dropFeedback(.accessibility)
        #expect(rejected != nil)
        #expect(state.dropFeedback(.screen) == nil)
        state.finishedDrop(.accessibility, accepted: true)
        #expect(state.dropFeedback(.accessibility) != nil)
        #expect(state.dropFeedback(.accessibility) != rejected)
        let accepted = state.dropFeedback(.accessibility)
        state.recheck(.accessibility)
        #expect(state.dropFeedback(.accessibility) != accepted)
        #expect(state.allowed == [.screen])
        state.finishedDrop(.screen, accepted: true)
        #expect(state.dropFeedback(.screen) == nil)
        state.dismiss()
        #expect(state.dropFeedback(.accessibility) == nil)
    }

    @Test func draggingAndRecheckingRenewEachPermissionIndependently() throws {
        let state = PermissionState(preview: nil)
        state.finishedDrop(.screen, accepted: false)
        state.finishedDrop(.accessibility, accepted: true)
        let accepted = try #require(state.dropFeedback(.accessibility))
        for _ in 0..<179 { state.pollPermissions() }
        #expect(state.dropFeedback(.screen) != nil)
        state.finishedDrop(.accessibility, accepted: false)
        state.pollPermissions()
        #expect(state.dropFeedback(.screen) == nil)
        let rejected = try #require(state.dropFeedback(.accessibility))
        #expect(rejected != accepted)
        for _ in 0..<178 { state.pollPermissions() }
        state.recheck(.accessibility)
        state.pollPermissions()
        let waiting = try #require(state.dropFeedback(.accessibility))
        #expect(waiting != rejected)
        for _ in 0..<179 { state.pollPermissions() }
        #expect(state.dropFeedback(.accessibility) == nil)
        #expect(state.allowed.isEmpty)
    }

    @Test func permissionDragOnlyExportsTheApplicationURL() throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try appFixture(in: root)
        let bundle = try #require(Bundle(url: app))
        let url = try #require(PermissionState.appLocation(bundle))
        #expect(url.path == app.path)
        #expect(PermissionDragSource.item(for: app.appendingPathComponent("Contents/MacOS/Stash")) == nil)
        #expect(PermissionDragSource.item(for: URL(string: "https://example.org/Test.app")!) == nil)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let item = try #require(PermissionDragSource.item(for: url))
        #expect(item.writableTypes(for: board).contains(.fileURL))
        #expect(board.writeObjects([item]))
        let urls = try #require(board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])
        #expect(urls.map(\.path) == [app.path])
        #expect(board.propertyList(forType: .init("NSFilenamesPboardType")) as? [String] == [app.path])
        #expect(PermissionDragSource.item(for: root.appendingPathComponent("Missing.app")) == nil)
        #expect(AppPermission.allCases.filter(\.supportsAppDrop) == [.screen, .accessibility])
        #expect(AppPermission.screen.settingsURL.absoluteString.hasSuffix("Privacy_ScreenCapture"))
        #expect(AppPermission.accessibility.settingsURL.absoluteString.hasSuffix("Privacy_Accessibility"))
        #expect(Set(AppPermission.allCases.map(\.settingsURL)).count == 4)
    }

    private func render<V: View>(_ name: String, _ width: Int, _ height: Int, _ content: V,
                                 _ defaults: UserDefaults, appearance: NSAppearance.Name = .darkAqua) async throws {
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        defaults.set(appearance == .aqua ? "light" : "dark", forKey: "appearance")
        let window = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        let host = NSHostingView(rootView: content.defaultAppStorage(defaults)
            .background(Color(nsColor: .windowBackgroundColor)))
        host.sizingOptions = []
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        host.layoutSubtreeIfNeeded()
        // Give lazy grids and bridged native controls a layout pass before caching their view.
        try await Task.sleep(for: .milliseconds(80))
        host.layoutSubtreeIfNeeded()
        #expect(!window.isVisible)
        #expect(host.bounds.size == rect.size)
        if name.hasPrefix("Permission") || name.hasPrefix("Welcome") || name.hasPrefix("Settings-privacy") {
            func controls(in view: NSView) -> [PermissionDragSource] {
                if let control = view as? PermissionDragSource { return [control] }
                return view.subviews.flatMap { controls(in: $0) }
            }
            let controls = controls(in: host)
            // Settings opens before anything is requested, so it shows no drag helper yet.
            let expected = name.hasPrefix("Welcome") || name.hasPrefix("Settings-privacy") ? 0 : 1
            #expect(controls.count == expected)
            for control in controls {
                #expect(control.bounds.width >= 110 && control.bounds.height >= 30)
                #expect(control.url?.lastPathComponent == "Stash.app")
                let center = NSPoint(x: control.bounds.midX, y: control.bounds.midY)
                let point = control.convert(center, to: host.superview)
                #expect(host.hitTest(point) === control)
            }
        }
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let image = try #require(bitmap.cgImage)
        #expect(image.width >= width)
        #expect(image.height >= height)
        let thumb = try #require(CGContext(data: nil, width: 144, height: 90, bitsPerComponent: 8,
                                          bytesPerRow: 144, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue))
        thumb.draw(image, in: CGRect(x: 0, y: 0, width: 144, height: 90))
        let bytes = try #require(thumb.data).assumingMemoryBound(to: UInt8.self)
        let pixels = UnsafeBufferPointer(start: bytes, count: 144 * 90)
        #expect(Set(pixels).count > 20, "Blank or incomplete render of \(name)")
        if let path = ProcessInfo.processInfo.environment["STASH_SNAPSHOTS"], !path.isEmpty {
            let folder = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: folder.appendingPathComponent(name + ".png"), options: .atomic)
        }
    }

    private enum Scene { case shelf, library, reference }

    private func seed(_ store: History, scene: Scene = .shelf) throws {
        let work = Board(name: scene == .reference ? "印刷打样" : L("Bug reports", "问题反馈"), color: 0)
        let design = Board(name: L("Design refs", "设计参考"), color: 1)
        let snippets = Board(name: L("Snippets", "代码片段"), color: 2)
        for board in [work, design, snippets] { try store.save(board) }
        var entries: [Entry] = [
            Entry(kind: .screenshot, text: L("Plans & billing — annotated", "套餐与账单 — 已标注"), source: "Figma",
                  ocr: "Plans & billing · Starter · Team · Upgrade · Enterprise · Custom", detail: "1280 × 720 · PNG", pastes: 3, boards: [work.id, design.id]),
            Entry(kind: .text, text: L("Ship the onboarding fix before Thursday’s review, then tag design on the empty-state copy.",
                                       "周四评审前修复首次引导的问题，再请设计同事确认空状态文案。"), source: L("Notes", "备忘录"), boards: [work.id]),
            Entry(kind: .link, text: "https://docs.example.com/release-checklist", source: "Safari", boards: [snippets.id]),
            Entry(kind: .recording, text: L("Onboarding flow walkthrough", "引导流程演示"), source: "Simulator", detail: "0:24 · MP4", boards: [work.id]),
            Entry(kind: .code, text: "git switch -c\n    fix/onboarding\nnpm run test\n    -- --watch", source: "Terminal", detail: "Shell", boards: [snippets.id]),
            Entry(kind: .color, text: "#5B8DEF", source: L("Picker", "取色器"), boards: [design.id]),
            Entry(kind: .screenshot, text: L("Pricing page, full length", "完整价格页"), source: "Safari", ocr: "Pricing page", boards: [design.id]),
            Entry(kind: .file, text: "Q4-roadmap.pdf", source: "Finder", boards: [snippets.id]),
            Entry(kind: .screenshot, text: L("Empty state — inbox zero", "空状态 — 收件箱"), source: "Simulator", ocr: "Inbox zero", boards: [design.id]),
            Entry(kind: .text, text: L("Blocked on the billing webhook; pairing with Sam after lunch. Release notes draft is in the shared folder.", "午饭后和同事一起排查计费回调，更新说明已放到共享文件夹。"), source: "Slack", favorite: true, boards: [snippets.id]),
            Entry(kind: .link, text: "https://figma.com/file", source: "Figma"),
            Entry(kind: .recording, text: L("Checkout bug repro", "复现结账问题"), source: "Safari", detail: "1:12 · MP4", boards: [work.id])
        ]
        if scene != .library {
            entries.remove(at: 6)
            entries = Array(entries.prefix(8))
            entries[0].detail = "1440 × 1152"
            entries[1].text = L("Please confirm the cover color and title before Friday.\n\nLeave 3 mm of bleed for print. Export a PDF for digital.",
                                "周五交付前，确认封面的色值和英文标题。\n\n印刷版保留 3 mm 出血，电子版导出为 PDF。")
            entries[2].text = "https://print.example.com/guide"
            entries[2].detail = L("Paper and binding guide", "印刷样张与装订说明")
            entries[3].source = "QuickTime"
            entries[5].text = "#586E65"
            entries.insert(entries.remove(at: 5), at: 2)
            entries.insert(Entry(kind: .translation, text: "清晨，薄雾沿着河流升起。",
                                 source: "Stash", original: "In the morning, mist rises along the river.", detail: "EN → 中文"), at: 2)
        }
        if scene == .reference {
            entries[0].text = "山谷手记 · 封面"
            entries[0].ocr = "FIELD NOTES    /    01\nAlpine    山谷手记"
            entries[0].detail = "1440 × 1152 · PNG"
            entries[0].boards = [design.id]
            entries[1].text = "周五付印前，确认封面的色值和英文标题。"
            entries[4].favorite = true
            entries[4].boards = [work.id]
            entries[5].text = "翻页效果预览"
            entries[6].text = "git switch -c cover\ngit add cover.svg\ngit commit -m\n  \"revise proofs\""
            entries[7].text = "装帧打样清单.pdf"
            entries[7].boards = []
            entries[8].text = "北岸来信 · 封面"
            entries[8].favorite = true
            entries[8].boards = []
        }
        let minutes = [0, 2, 4, 6, 11, 18, 25, 32, 48, 55, 65, 72]
        let cal = Calendar.current
        let now = Date()
        for (index, var entry) in entries.enumerated() {
            if scene != .shelf {
                let date = cal.date(byAdding: .day, value: index < 8 ? 0 : -1, to: now)!
                let time = [872, 870, 868, 866, 863, 861, 858, 852, 1100, 602, 581, 555][index]
                entry.date = cal.date(bySettingHour: time/60, minute: time%60, second: 0, of: date)!
            } else {
                entry.date = now.addingTimeInterval(-Double(minutes[index] * 60))
            }
            let cover = entry.kind == .recording ? Cover.dunes : scene == .reference && index == 8 ? .atlantic : .alpine
            let png = entry.kind.isPicture || entry.kind == .recording ? try sample(cover) : nil
            try store.insert(entry, payload: entry.kind.isPicture ? png : nil, thumbnail: png)
        }
    }

    /// Small, reproducible artwork for screenshot and recording thumbnails. No external assets.
    private enum Cover: String { case alpine = "Alpine", dunes = "Dunes", atlantic = "Atlantic" }

    private func sample(_ cover: Cover) throws -> Data {
        let canvas = try #require(CGContext(data: nil, width: 720, height: 576, bitsPerComponent: 8, bytesPerRow: 0,
                                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        func paint(_ hex: Int) {
            canvas.setFillColor(red: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255,
                                blue: CGFloat(hex & 255) / 255, alpha: 1)
        }
        let (paper, sun, hills) = switch cover {
        case .alpine: (0xECE9DD, 0xCB9277, [0xCDBDAD, 0xAEB9AB, 0x85998D, 0x586E65, 0x334B43])
        case .dunes: (0xF3E9DB, 0xD8B993, [0xD5B291, 0xB58E74, 0x936E60, 0x75554D, 0x523F3B])
        case .atlantic: (0xE3E8E8, 0xFFFBEA, [0xB9C7CE, 0x98ADB7, 0x7A909F, 0x596F7D, 0x384A58])
        }
        paint(paper)
        canvas.fill(CGRect(x: 0, y: 0, width: 720, height: 576))
        paint(sun)
        canvas.fillEllipse(in: CGRect(x: 445, y: 305, width: 168, height: 168))
        for (i, heights) in [[320, 338, 322, 350, 315, 364, 298, 314, 260, 256, 280, 302, 350],
                             [379, 349, 303, 288, 271, 261, 241, 267, 270, 300, 328, 356, 389],
                             [312, 298, 265, 249, 222, 211, 203, 212, 247, 253, 268, 292, 328],
                             [247, 233, 213, 185, 164, 153, 146, 155, 170, 197, 219, 239, 274],
                             [151, 167, 156, 134, 117, 102, 109, 112, 123, 150, 164, 188, 208]].enumerated() {
            paint(hills[i])
            canvas.move(to: .zero)
            for (x, y) in heights.enumerated() { canvas.addLine(to: CGPoint(x: x * 60, y: y)) }
            canvas.addLine(to: CGPoint(x: 720, y: 0))
            canvas.fillPath()
        }
        paint(paper)
        canvas.move(to: CGPoint(x: 376, y: 220))
        canvas.addCurve(to: CGPoint(x: 382, y: 167), control1: CGPoint(x: 261, y: 197), control2: CGPoint(x: 510, y: 187))
        canvas.addCurve(to: CGPoint(x: 303, y: 0), control1: CGPoint(x: 111, y: 126), control2: CGPoint(x: 183, y: 67))
        canvas.addLine(to: CGPoint(x: 544, y: 0))
        canvas.addCurve(to: CGPoint(x: 411, y: 157), control1: CGPoint(x: 359, y: 51), control2: CGPoint(x: 128, y: 115))
        canvas.addCurve(to: CGPoint(x: 376, y: 220), control1: CGPoint(x: 579, y: 185), control2: CGPoint(x: 289, y: 202))
        canvas.fillPath()
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: canvas, flipped: false)
        let label = cover.rawValue
        let ink = NSColor(white: 0.2, alpha: 1)
        label.draw(at: CGPoint(x: 34, y: 402), withAttributes: [.font: NSFont(name: "Georgia", size: 86) ?? .systemFont(ofSize: 86), .foregroundColor: ink])
        "F I E L D   N O T E S    /    0 1".draw(at: CGPoint(x: 40, y: 520), withAttributes: [.font: NSFont.systemFont(ofSize: 16), .foregroundColor: ink])
        NSGraphicsContext.restoreGraphicsState()
        let image = try #require(canvas.makeImage())
        return try #require(Bitmap.png(image))
    }
}
