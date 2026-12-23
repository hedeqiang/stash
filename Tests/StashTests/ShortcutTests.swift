import AppKit
import Carbon
import Foundation
import Testing
@testable import Stash

@MainActor
struct ShortcutTests {
    private let edit = Shortcut(code: UInt32(kVK_ANSI_E), modifiers: UInt32(cmdKey), key: "e")

    @MainActor private final class Registry {
        private(set) var active: [Action: Shortcut] = [:]

        func launch(_ defaults: UserDefaults) -> Shortcuts {
            let shortcuts = Shortcuts(defaults: defaults) { action, key in
                guard self.active[action] == nil, !self.active.values.contains(where: {
                    $0.code == key.code && $0.modifiers == key.modifiers
                }) else { return nil }
                self.active[action] = key
                return { self.active[action] = nil }
            }
            shortcuts.start()
            return shortcuts
        }
    }

    @Test func disablingAndResettingAnnotateHaveDifferentEffectsAcrossLaunches() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let registry = Registry()
        let keys = registry.launch(defaults)
        #expect(registry.active[.edit] == nil)
        keys.quickEdit(true)
        #expect(registry.active[.edit] == edit)
        keys.assign(.edit, nil)
        #expect(registry.active[.edit] == nil)
        #expect(defaults.data(forKey: "shortcut.edit") == Data())

        let reopened = Registry()
        let disabled = reopened.launch(defaults)
        disabled.quickEdit(true)
        #expect(reopened.active[.edit] == nil)
        #expect(disabled.label(for: .edit) == L("Disabled", "已停用"))
        disabled.reset(.edit)
        #expect(defaults.object(forKey: "shortcut.edit") == nil)
        #expect(reopened.active[.edit] == edit)
        #expect(disabled.bindings[.edit] == nil)
        #expect(disabled.label(for: .edit).contains("⌘E"))
        disabled.quickEdit(false)
        #expect(reopened.active[.edit] == nil)

        let restored = Registry()
        let fresh = restored.launch(defaults)
        #expect(restored.active[.edit] == nil)
        fresh.quickEdit(true)
        #expect(restored.active[.edit] == edit)
    }

    @Test func resettingCustomAnnotateReleasesItsGlobalKeyBeforeRestoringPanelKey() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let registry = Registry()
        let keys = registry.launch(defaults)
        keys.quickEdit(true)
        keys.assign(.edit, edit)
        keys.quickEdit(false)
        #expect(registry.active[.edit] == edit)
        #expect(!keys.conflicts.contains(.edit))

        let reopened = Registry()
        let custom = reopened.launch(defaults)
        #expect(reopened.active[.edit] == edit)
        custom.quickEdit(true)
        custom.recording = .edit
        custom.reset(.edit)
        #expect(custom.recording == nil)
        #expect(reopened.active[.edit] == edit)
        custom.quickEdit(false)
        #expect(reopened.active[.edit] == nil)
    }

    @Test func recordingReleasesHotKeysAndRefusesDuplicates() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let registry = Registry()
        let keys = registry.launch(defaults)
        let shelf = try #require(Shortcut.initial(.shelf))
        #expect(registry.active[.shelf] == shelf)
        keys.toggleRecording(.region, in: nil)
        #expect(keys.recording == .region)
        #expect(registry.active.isEmpty)
        // A combo another Stash action uses keeps recording and explains why.
        #expect(!keys.record(shelf))
        #expect(keys.recording == .region)
        #expect(keys.warning != nil)
        #expect(keys.bindings[.region] == Shortcut.initial(.region))
        // A second click cancels and registers everything again.
        keys.toggleRecording(.region, in: nil)
        #expect(keys.recording == nil && keys.warning == nil)
        #expect(registry.active[.shelf] == shelf)
        #expect(registry.active[.region] == Shortcut.initial(.region))
        let free = Shortcut(code: UInt32(kVK_ANSI_K), modifiers: UInt32(cmdKey | optionKey), key: "k")
        keys.toggleRecording(.region, in: nil)
        #expect(keys.record(free))
        #expect(keys.recording == nil)
        #expect(registry.active[.region] == free)
        #expect(registry.active[.shelf] == shelf)
    }

    @Test func leavingTheWindowCancelsRecording() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let registry = Registry()
        let keys = registry.launch(defaults)
        _ = NSApplication.shared
        let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        keys.toggleRecording(.shelf, in: window)
        #expect(registry.active.isEmpty)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        #expect(keys.recording == nil)
        #expect(registry.active[.shelf] == Shortcut.initial(.shelf))
    }

    @Test func conflictsRespectCustomBindingsAndResetRestoresGlobalDefaults() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let registry = Registry()
        let keys = registry.launch(defaults)
        let shelf = try #require(Shortcut.initial(.shelf))
        keys.assign(.edit, shelf)
        keys.quickEdit(true)
        #expect(keys.conflicts.contains(.edit))
        #expect(registry.active[.edit] == nil)
        #expect(registry.active[.shelf] == shelf)
        keys.reset(.edit)
        #expect(!keys.conflicts.contains(.edit))
        #expect(registry.active[.edit] == edit)
        keys.assign(.shelf, edit)
        #expect(registry.active[.shelf] == edit)
        #expect(registry.active[.edit] == nil)
        keys.reset(.shelf)
        #expect(defaults.object(forKey: "shortcut.shelf") == nil)
        #expect(registry.active[.shelf] == shelf)
        #expect(registry.active[.edit] == edit)
    }
}

@MainActor @Test func enabledMacOSShortcutsAreReportedWithoutChangingDefaults() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let screenshot = SystemHotKey(code: UInt32(kVK_ANSI_4), modifiers: UInt32(cmdKey | shiftKey))
    let keys = Shortcuts(defaults: defaults, register: { _, _ in {} }, system: { [screenshot] })
    keys.start()
    #expect(keys.usedByMacOS(.region))
    #expect(!keys.usedByMacOS(.window))
    #expect(keys.bindings[.region] == Shortcut.initial(.region))
    #expect(!keys.conflicts.contains(.region))
    keys.assign(.region, Shortcut(code: UInt32(kVK_ANSI_4), modifiers: UInt32(cmdKey | optionKey), key: "4"))
    #expect(!keys.usedByMacOS(.region))
    keys.assign(.region, nil)
    #expect(!keys.usedByMacOS(.region))
}

@Test func everyActionHasOneShortcutSection() {
    let listed = ShortcutSettings.sections.flatMap(\.actions)
    #expect(Set(listed) == Set(Action.allCases))
    #expect(listed.count == Action.allCases.count)
}

@Test func ignoredAppsEditAsAListWithoutLosingRawEntries() {
    let list = "com.example.One\n\n  com.example.two \ncom.EXAMPLE.one"
    #expect(IgnoredApps.identifiers(list) == ["com.example.One", "com.example.two"])
    #expect(IgnoredApps.removing("COM.example.one", from: list) == "com.example.two")
    #expect(IgnoredApps.adding("com.example.two", to: list) == list)
    #expect(IgnoredApps.adding("com.example.three", to: "com.example.one") == "com.example.one\ncom.example.three")
}

@MainActor @Test func aboutIsTheLastPageAndNamesTheLicense() {
    #expect(AboutText.copyright.contains("MIT"))
    #expect(Page.allCases.last == .about)
}

@MainActor @Test func suggestedCaptureKeysRespectSystemCustomAndDisabledBindings() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let system = [kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7].map {
        SystemHotKey(code: UInt32($0), modifiers: UInt32(shiftKey | cmdKey))
    } + [SystemHotKey(code: UInt32(kVK_ANSI_5), modifiers: UInt32(optionKey | shiftKey | cmdKey))]
    var active = Set<Action>()
    let keys = Shortcuts(defaults: defaults, register: { action, _ in
        active.insert(action)
        return { active.remove(action) }
    }, system: { system })
    keys.assign(.record, nil)
    keys.assign(.scroll, Shortcut.initial(.scroll))
    keys.assign(.pin, Shortcut(code: UInt32(kVK_ANSI_3), modifiers: UInt32(optionKey | shiftKey | cmdKey), key: "3"))
    keys.loadBindings()
    #expect(active.isEmpty && keys.unavailable(.region))
    #expect(keys.captureAlternatives.map { $0.0 } == [.region])
    keys.useCaptureAlternatives()
    #expect(active.isEmpty)
    keys.start()
    #expect(!keys.unavailable(.region) && active.contains(.region))
    #expect(keys.bindings[.region]?.label == "⌥⇧⌘4")
    #expect(keys.unavailable(.window) && keys.unavailable(.scroll))
    #expect(keys.bindings[.record] == nil)
    keys.toggleRecording(.region, in: nil)
    let blocked = try #require(Shortcut.initial(.region))
    #expect(!keys.record(blocked))
    #expect(keys.recording == .region && keys.warning != nil)
    keys.recording = nil
    keys.reset(.region)
    #expect(keys.unavailable(.region))
}
