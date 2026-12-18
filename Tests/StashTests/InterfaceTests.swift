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

        browser.library = true
        browser.queuing = false
        browser.queue.removeAll()
        browser.query = ""
        try await render("Library", 1380, 846, Library(model: browser), defaults)
        defaults.set(false, forKey: "grid")
        try await render("Library-List", 960, 630, Library(model: browser), defaults)

        for page in [Page.general, .capture, .translate] {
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

    private func seed(_ store: History) throws {
        let work = Board(name: L("Bug reports", "问题反馈"), color: 0)
        try store.save(work)
        try store.save(Board(name: L("Design refs", "设计参考"), color: 1))
        try store.save(Board(name: L("Snippets", "代码片段"), color: 2))
        let entries: [Entry] = [
            Entry(kind: .screenshot, text: L("Weekly active users", "每周活跃用户"), source: "Figma",
                  ocr: "Weekly active users\nLast 6 weeks · +18%", detail: "960 × 540 · PNG", pastes: 3, boards: [work.id]),
            Entry(kind: .text, text: L("Ship the onboarding fix before Thursday’s review, then ask design to review the empty state.",
                                       "周四评审前修复首次引导的问题，再请设计同事确认空状态文案。"), source: L("Notes", "备忘录")),
            Entry(kind: .translation, text: "重新联网后，离线编辑会自动合并。", source: "Docs",
                  original: "Offline edits now merge automatically when you reconnect."),
            Entry(kind: .link, text: "https://example.org/release", source: "Safari"),
            Entry(kind: .recording, text: "Onboarding walkthrough", source: "Simulator", detail: "0:24 · MP4"),
            Entry(kind: .code, text: "git switch -c fix/onboarding\nnpm run test\n    -- --watch", source: "Terminal"),
            Entry(kind: .color, text: "#5B8DEF", source: L("Picker", "取色器")),
            Entry(kind: .file, text: "QA notes.pdf", source: "Finder"),
            Entry(kind: .text, text: L("Prepare release notes", "整理发布说明"), source: "Pages", favorite: true)
        ]
        let chart = try #require(CGContext(data: nil, width: 960, height: 540, bitsPerComponent: 8, bytesPerRow: 0,
                                           space: CGColorSpaceCreateDeviceRGB(),
                                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        chart.setFillColor(gray: 0.99, alpha: 1)
        chart.fill(.init(x: 0, y: 0, width: 960, height: 540))
        let title = NSAttributedString(string: "Weekly active users", attributes: [
            .font: CTFontCreateWithName("Helvetica-Bold" as CFString, 32, nil),
            .foregroundColor: CGColor(gray: 0.13, alpha: 1)
        ])
        chart.textPosition = CGPoint(x: 42, y: 460)
        CTLineDraw(CTLineCreateWithAttributedString(title), chart)
        for (index, value) in [120, 210, 166, 265, 372, 294].enumerated() {
            chart.setFillColor(red: 0.93, green: 0.38, blue: 0.16, alpha: index == 4 ? 1 : 0.45)
            chart.fill(.init(x: 42 + 150 * index, y: 32, width: 125, height: value))
        }
        let image = try #require(chart.makeImage())
        let png = try #require(Bitmap.png(image))
        let now = Date()
        for (index, var entry) in entries.enumerated() {
            entry.date = now.addingTimeInterval(-Double(index * 120 + (index > 5 ? 86_400 : 0)))
            try store.insert(entry, payload: entry.kind.isPicture ? png : nil, thumbnail: entry.kind.isPicture ? png : nil)
        }
    }
}
