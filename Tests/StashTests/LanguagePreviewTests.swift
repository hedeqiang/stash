import AppKit
import SwiftUI
import Testing
import StashUI
@testable import Stash

extension InterfaceTests {
    // Use the live segmented control, keeping the same hosting view between choices.
    @Test func languagePreview() async throws {
        guard let destination = ProcessInfo.processInfo.environment["STASH_SNAPSHOTS"], !destination.isEmpty else { return }
        let folder = URL(fileURLWithPath: destination, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = NSApplication.shared
        let domain = "Stash.LanguageTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(domain)
        let original = InterfaceLanguage.current
        defer {
            InterfaceLanguage.current = original
            defaults.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: root)
        }
        defaults.set("light", forKey: "appearance")
        let shortcuts = Shortcuts(defaults: defaults, register: { _, _ in {} }, system: { [] })
        let session = SettingsSession(page: .general) { Issue.record("Unexpected discard"); return false }
        let view = SettingsView(session: session, shortcuts: shortcuts, translation: .init(), store: try History(root: root),
                                cleanup: { _ in }, notify: { _ in }, permissions: PermissionState(preview: nil))
        let rect = CGRect(x: 0, y: 0, width: 790, height: 560)
        let window = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        InterfaceLanguage.current = .english
        let content = view.defaultAppStorage(defaults).stashLocale(in: window) { Page.general.title }
        let host = NSHostingView(rootView: content)
        host.sizingOptions = []
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        func controls(_ view: NSView) -> [NSSegmentedControl] {
            if let control = view as? NSSegmentedControl { return [control] }
            return view.subviews.flatMap { controls($0) }
        }
        for language in [InterfaceLanguage.english, .simplifiedChinese, .system] {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(80))
            let picker = try #require(controls(host).first { $0.segmentCount == 3 && $0.label(forSegment: 2) == "English" })
            let index = try #require(InterfaceLanguage.allCases.firstIndex(of: language))
            if language != .english {
                picker.selectedSegment = index
                #expect(picker.sendAction(picker.action, to: picker.target))
                try await Task.sleep(for: .milliseconds(180))
                host.layoutSubtreeIfNeeded()
            }
            #expect(picker.selectedSegment == index)
            #expect(window.title == Page.general.title)
            #expect(InterfaceLanguage.current == language)
            #expect(session.page == .general && window.contentView === host)
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: folder.appendingPathComponent("Settings-\(language.rawValue).png"))
        }
    }
}
