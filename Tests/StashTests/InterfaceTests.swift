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
                let labels = [Ink.text, Ink.muted, Ink.link, Ink.orange, Ink.success] + Kind.allCases.map(\.tint)
                for surface in [Ink.base, Ink.center, Ink.card, Ink.fill, Ink.selected, Ink.segment] {
                    for label in labels { #expect(contrast(label, surface) >= 4.5) }
                }
                for action in [Ink.action, Ink.pressed] { #expect(contrast(.white, action) >= 4.5) }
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
        try await render("Shelf-FirstCopy", 900, 440, Shelf(model: empty), defaults)
        empty.historyPaused = true
        try await render("Shelf-Paused", 900, 440, Shelf(model: empty), defaults)
        try await render("Shelf-Paused-Light", 900, 440, Shelf(model: empty), defaults, appearance: .aqua)
        try seed(store)
        let browser = Browser(store)
        #expect(browser.selected?.kind == .screenshot)
        try await render("Shelf", 1440, 440, Shelf(model: browser), defaults)
        browser.queuing = true
        browser.choose(browser.items[2])
        browser.choose(browser.items[0])
        #expect(browser.next?.kind == .translation)
        try await render("Shelf-Queue", 1024, 440, Shelf(model: browser), defaults)
        try await render("Shelf-Queue-Light", 1024, 440, Shelf(model: browser), defaults, appearance: .aqua)
        browser.transfer = .copy
        try await render("Shelf-CopyQueue", 730, 440, Shelf(model: browser), defaults)
        browser.historyPaused = true
        try await render("Shelf-PausedQueue", 730, 440, Shelf(model: browser), defaults)
        browser.historyPaused = false
        browser.queue.removeAll()
        browser.queuing = false
        try await render("Shelf-CopyOnly", 1024, 440, Shelf(model: browser), defaults)
        // A pinboard scopes the type strip and its counts.
        let snippets = try #require(browser.boards.first { $0.color == 2 })
        browser.pinboard = snippets.id
        browser.filter = .text
        #expect(!browser.items.isEmpty && browser.items.allSatisfy { $0.boards.contains(snippets.id) && $0.kind.isText })
        #expect(browser.scopedCounts[.all] == browser.counts[.board(snippets.id)])
        try await render("Shelf-Pinboard", 1440, 440, Shelf(model: browser), defaults)
        try await render("Shelf-Pinboard-Light", 1024, 440, Shelf(model: browser), defaults, appearance: .aqua)
        try await inChinese {
            try await render("Shelf-Pinboard-zh", 1024, 440, Shelf(model: browser), defaults)
        }
        browser.openShelf()
        browser.query = "no-matching-item"
        #expect(browser.items.isEmpty)
        try await render("Shelf-Empty", 1024, 440, Shelf(model: browser), defaults)

        let translucent = Entry(kind: .color, text: "#5B8DEF80", source: "Picker")
        try await render("Color-Alpha", 270, 180, EntryPreview(item: translucent, store: store), defaults)

        let libraryStore = try History(root: root.appendingPathComponent("Library"))
        try seed(libraryStore, library: true)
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
        #expect(library.libraryColumns == Library.columns(for: 1380 - 224 - 300 - 2 - 44))
        // Every kind gets its own inspector content. The narrow inspector must fit its toolbar.
        for kind in Kind.allCases {
            guard let item = library.items.first(where: { $0.kind == kind }) else { continue }
            library.chooseInLibrary(item, extending: false, range: false)
            try await render("Inspector-\(kind)", 274, 846, Detail(model: library, item: item), defaults)
        }
        library.chooseInLibrary(library.items[0], extending: false, range: false)
        try await render("Library-Compact", 1100, 700, Library(model: library), defaults)
        try await inChinese {
            try await render("Library-zh", 1100, 700, Library(model: library), defaults)
        }
        library.chooseInLibrary(library.items[3], extending: false, range: true)
        #expect(library.chosenItems.map(\.id) == library.items.prefix(4).map(\.id))
        try await render("Library-Multi", 1380, 846, Library(model: library), defaults)
        try await inChinese {
            try await render("Library-Multi-zh", 1100, 700, Library(model: library), defaults, appearance: .aqua)
        }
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
        // Bind the factory shortcuts without registering hot keys. macOS owns ⇧⌘4 here.
        let shortcuts = Shortcuts(defaults: defaults, register: { _, _ in {} },
                                  system: { [SystemHotKey(code: 21, modifiers: 768)] })
        shortcuts.start()
        #expect(shortcuts.usedByMacOS(.region) && !shortcuts.usedByMacOS(.window))
        for page in Page.allCases {
            let session = SettingsSession(page: page) { Issue.record("Unexpected discard"); return false }
            let view = SettingsView(session: session, shortcuts: shortcuts, translation: .init(), store: store,
                                    cleanup: { _ in Issue.record("Unexpected cleanup") },
                                    notify: { _ in Issue.record("Unexpected notification") }, permissions: permissions)
            try await render("Settings-\(page)", 1024, 782, view, defaults)
            if page == .general || page == .privacy || page == .cloud || page == .shortcuts {
                try await render("Settings-\(page)-Light", 1024, 782, view, defaults, appearance: .aqua)
            }
            try await inChinese {
                try await render("Settings-\(page)-zh", 1024, 782, view, defaults)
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
        try await render("Link-Fallback", 720, 400, EntryPreview(item: item, store: store, full: true), defaults)
        #expect(requests.isEmpty)
        previews.setAutomatic(false)
        browser.transfer = .copy
        try await render("Link-Compact", 760, 440, Shelf(model: browser), defaults)
        try await render("Link-Compact-Light", 760, 440, Shelf(model: browser), defaults, appearance: .aqua)
        try await render("Link-Copy", 900, 440, Shelf(model: browser), defaults)
        #expect(requests.isEmpty)
        browser.transfer = .paste
        previews.request(item, manual: true)
        for _ in 0..<100 where previews.metadata(for: item) == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(previews.metadata(for: item) == metadata)
        try await render("Link-Shelf", 1140, 440, Shelf(model: browser), defaults)
        try await render("Link-Shelf-Light", 1140, 440, Shelf(model: browser), defaults, appearance: .aqua)
        try await render("Link-QuickLook", 720, 400, EntryPreview(item: item, store: store, full: true), defaults)
        try await render("Link-QuickLook-Light", 720, 400, EntryPreview(item: item, store: store, full: true), defaults, appearance: .aqua)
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
        try await render("Link-Related", 760, 440, Shelf(model: browser), defaults)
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

    private func seed(_ store: History, library: Bool = false) throws {
        let work = Board(name: L("Bug reports", "问题反馈"), color: 0)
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
        if !library {
            entries.remove(at: 6)
            entries = Array(entries.prefix(8))
            entries.insert(Entry(kind: .translation, text: "重新联网后，离线编辑会自动合并。",
                                 source: "Docs", original: "Offline edits now merge automatically when you reconnect.", detail: "EN → 中文"), at: 2)
        }
        let minutes = [0, 2, 4, 6, 11, 18, 25, 32, 48, 55, 65, 72]
        let cal = Calendar.current
        let now = Date()
        for (index, var entry) in entries.enumerated() {
            if library {
                let date = cal.date(byAdding: .day, value: index < 8 ? 0 : -1, to: now)!
                let time = [872, 870, 866, 861, 854, 847, 840, 792, 1068, 602, 581, 555][index]
                entry.date = cal.date(bySettingHour: time/60, minute: time%60, second: 0, of: date)!
            } else {
                entry.date = now.addingTimeInterval(-Double(minutes[index] * 60))
            }
            let png = entry.kind.isPicture ? try sample(blue: index == 8, square: !library) : nil
            try store.insert(entry, payload: png, thumbnail: png)
        }
    }

    private func sample(blue: Bool, square: Bool) throws -> Data {
        let width = square ? 860 : 1140
        let context = try #require(CGContext(data: nil, width: width, height: 720, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        func rect(_ color: Int, _ x: Int, _ y: Int, _ w: Int, _ h: Int) {
            context.setFillColor(red: CGFloat(color >> 16) / 255, green: CGFloat(color >> 8 & 255) / 255,
                                 blue: CGFloat(color & 255) / 255, alpha: 1)
            context.fill(CGRect(x: x, y: 720-y-h, width: w, height: h))
        }
        rect(0xEDEEF1, 0, 0, width, 720)
        rect(0x202431, 68, 62, width/2, 55)
        rect(0xD4D7DF, 68, 160, width/4, 490)
        let x = width/4 + 107
        rect(0xD4D7DF, x, 160, width-x-68, 27)
        rect(0xD4D7DF, x, 212, (width-x-68)*7/10, 27)
        rect(blue ? 0x5B8DEF : 0xEA6D39, x, 570, width*29/100, 80)
        let image = try #require(context.makeImage())
        return try #require(Bitmap.png(image))
    }
}
