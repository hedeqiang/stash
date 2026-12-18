import SwiftUI
import Testing
@testable import Stash

/// Run alone with STASH_LIBRARY_BENCHMARK=1. STASH_LIBRARY_VIEW selects shelf,
/// grid or list. No captured content, web requests or system pasteboard.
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
    let environment = ProcessInfo.processInfo.environment
    let mode = environment["STASH_LIBRARY_VIEW"] ?? "shelf"
    try #require(["shelf", "grid", "list"].contains(mode))
    let suite = "StashBenchmark-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let panel: NSPanel?
    let host: NSView
    if mode == "shelf" {
        panel = panels.prepareShelf(browser, width: 1280)
        host = try #require(panel?.contentView)
    } else {
        panel = nil
        browser.library = true
        browser.reload(reset: true)
        defaults.set(mode == "grid", forKey: "grid")
        host = NSHostingView(rootView: Library(model: browser).defaultAppStorage(defaults))
        host.frame = NSRect(x: 0, y: 0, width: 1380, height: 846)
    }
    defer { panel?.close() }
    let page = browser.library ? 500 : 100
    let cases: [(String, Filter, Int)] = [("版凭", .all, 1), ("not-present", .ocr, 0),
                                          ("文字可以", .captures, page), ("article 9972", .links, 1),
                                          ("截图文字", .all, page), ("笔记", .all, page),
                                          ("never-matched", .all, 0)]
    print("Mixed 10k view", mode, "page", page)
    let clock = ContinuousClock()
    let rounds = min(100, max(9, Int(environment["STASH_LIBRARY_SAMPLES"] ?? "") ?? 9))
    func median(_ times: [Duration]) -> Duration {
        (times[(rounds - 1) / 2] + times[rounds / 2]) / 2
    }
    func report(_ phase: String, _ samples: [Duration]) {
        let times = samples.sorted()
        let p95 = Int(ceil(Double(rounds) * 0.95)) - 1
        print("Mixed 10k · \(phase) · n=\(rounds) · median \(median(times)) · p95 \(times[p95]) · max \(times[rounds - 1])")
    }
    for (term, filter, count) in cases {
        browser.query = ""
        browser.filter = filter
        var samples = [Duration]()
        var data = [Duration](), layout = [Duration]()
        for _ in 0..<rounds {
            browser.query = ""
            host.layoutSubtreeIfNeeded()
            let start = clock.now
            browser.query = term
            let loaded = clock.now
            host.layoutSubtreeIfNeeded()
            let laidOut = clock.now
            data.append(start.duration(to: loaded))
            layout.append(loaded.duration(to: laidOut))
            samples.append(start.duration(to: laidOut))
            try #require(browser.items.count == count)
        }
        report(term + " model", data)
        report(term + " layout", layout)
        report(term + " total", samples)
        #expect(median(samples.sorted()) <= .milliseconds(100))
        let slow = samples.indices.filter { samples[$0] > .milliseconds(100) }
        for index in slow {
            print("Over 100 ms · \(mode) · \(term) · #\(index + 1) · model \(data[index]) · layout \(layout[index]) · total \(samples[index])")
        }
        if environment["STASH_LIBRARY_STRICT"] == "1" {
            #expect(slow.isEmpty, "\(mode) · \(term) · \(slow.count) of \(rounds) searches exceeded 100 ms")
        }
    }
    #expect(host.window?.isVisible != true && !history.linkPreviews.connected)
}
