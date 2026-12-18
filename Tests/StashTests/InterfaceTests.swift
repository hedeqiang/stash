import AppKit
import SwiftUI
import Testing
@testable import Stash

/// Render only app views with generated entries. Never order windows on screen, sample
/// the desktop, poll the system pasteboard, register shortcuts, or request permissions.
@Suite(.serialized)
@MainActor
struct InterfaceTests {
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
        try seed(store)
        let browser = Browser(store)
        #expect(browser.selected?.kind == .screenshot)
        try await render("Shelf", 1440, 440, Shelf(model: browser), defaults)
        browser.queuing = true
        browser.choose(browser.items[2])
        browser.choose(browser.items[0])
        #expect(browser.next?.kind == .translation)
        try await render("Shelf-Queue", 1024, 440, Shelf(model: browser), defaults)
        browser.query = "no-matching-item"
        #expect(browser.items.isEmpty)
        try await render("Shelf-Empty", 1024, 440, Shelf(model: browser), defaults)

        let libraryStore = try History(root: root.appendingPathComponent("Library"))
        try seed(libraryStore, library: true)
        defaults.set("Safari", forKey: "smartSources")
        let library = Browser(libraryStore)
        library.library = true
        #expect(library.counts[.all] == 12)
        #expect(library.counts[.captures] == 3)
        #expect(library.counts[.source("Safari")] == 3)
        #expect(library.counts[.ocr] == 3)
        #expect(library.boards.allSatisfy { library.counts[.board($0.id)] == 4 })
        try await render("Library", 1380, 846, Library(model: library), defaults)
        defaults.set(false, forKey: "grid")
        try await render("Library-List", 960, 630, Library(model: library), defaults)

        for page in Page.allCases {
            let view = SettingsView(page: page, shortcuts: Shortcuts(), translation: .init(), store: store,
                                    cleanup: { _ in Issue.record("Unexpected cleanup") },
                                    notify: { _ in Issue.record("Unexpected notification") })
            try await render("Settings-\(page)", 1024, 782, view, defaults)
        }
    }

    private func render<V: View>(_ name: String, _ width: Int, _ height: Int, _ content: V,
                                 _ defaults: UserDefaults) async throws {
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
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
