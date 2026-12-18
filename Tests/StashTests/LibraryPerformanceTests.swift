import AppKit
import Testing
@testable import Stash

/// Run alone with STASH_LIBRARY_BENCHMARK=1. The private database includes real
/// thumbnails, but no captured content, browser requests or system pasteboard.
@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["STASH_LIBRARY_BENCHMARK"] == "1"))
func mixedLibraryPerformance() throws {
    _ = NSApplication.shared
    let picture = try #require(CGContext(data: nil, width: 160, height: 100, bitsPerComponent: 8,
                                         bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    picture.setFillColor(red: 0.2, green: 0.5, blue: 0.7, alpha: 1)
    picture.fill(CGRect(x: 0, y: 0, width: 160, height: 100))
    let png = try #require(picture.makeImage().flatMap(Bitmap.png))
    let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let history = try History(root: root)
    let paragraph = String(repeating: "This screenshot contains printed text. 截图文字可以在本机直接搜索。\n", count: 20)
    for index in 0..<10_000 {
        let date = Date(timeIntervalSince1970: Double(index))
        switch index % 5 {
        case 0:
            let ocr = paragraph + (index == 0 ? "旧版凭证" : "Page \(index)")
            let item = Entry(date: date, kind: .screenshot, text: "Capture \(index)", source: "Demo", ocr: ocr)
            try history.insert(item, payload: png, thumbnail: png)
        case 1, 2:
            let item = Entry(date: date, kind: .link, text: "https://example.org/docs/topic-\(index)",
                             source: "Browser", detail: "Reference article \(index)")
            try history.insert(item)
        default:
            try history.insert(Entry(date: date, kind: .text, text: "Memo \(index) 笔记", source: "Notes"))
        }
    }
    let browser = Browser(history)
    try #require(browser.counts[.all] == 10_000 && browser.counts[.ocr] == 2_000 && browser.counts[.links] == 4_000)
    let panels = Panels()
    let panel = panels.prepareShelf(browser, width: 1280)
    defer { panel.close() }
    let host = try #require(panel.contentView)
    let cases: [(String, Filter, Int)] = [("版凭", .all, 1), ("not-present", .ocr, 0),
                                          ("文字可以", .captures, 100), ("article 9972", .links, 1),
                                          ("笔记", .all, 100), ("never-matched", .all, 0)]
    let clock = ContinuousClock()
    for (term, filter, count) in cases {
        browser.query = ""
        browser.filter = filter
        var samples = [Duration]()
        for _ in 0..<9 {
            browser.query = ""
            host.layoutSubtreeIfNeeded()
            let start = clock.now
            browser.query = term
            host.layoutSubtreeIfNeeded()
            samples.append(start.duration(to: clock.now))
            try #require(browser.items.count == count)
        }
        samples.sort()
        print("Mixed 10k · \(term) · median \(samples[4]) · max \(samples[8])")
        #expect(samples[4] <= .milliseconds(100))
    }
    #expect(!panel.isVisible && !history.linkPreviews.connected)
}
