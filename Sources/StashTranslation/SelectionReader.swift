import AppKit
import Carbon.HIToolbox

enum SelectionFailure: LocalizedError {
    case ignored, inaccessible, unavailable, protected

    var errorDescription: String? {
        switch self {
        case .ignored: localized("Selection is disabled for this app.", "此应用已被忽略，无法获取选中文字。")
        case .inaccessible: localized("Reading a selection requires Accessibility. You can also paste text here.",
                                      "读取选中文字需要辅助功能权限，也可以直接粘贴文字。")
        case .unavailable: localized("No selection found. Paste here or try screen translation.",
                                     "未找到选中文字，请粘贴文字或使用截图翻译。")
        case .protected: localized("Cannot read protected text or temporarily replace a private clipboard.",
                                   "无法读取受保护文字或临时替换隐私剪贴板。")
        }
    }
}

/// Only selection translation reads text. Input and screenshot commands
/// remember an insertion point without inspecting the field's contents.
struct TranslationFocus<Element: Equatable> {
    let field: Element
    let window: Element?
    let range: NSRange?
    let selectedText: String?

    func samePosition(as current: Self?) -> Bool {
        guard let current else { return false }
        return field == current.field && window == current.window && range == current.range
    }

    func canPaste(at current: Self?, replacing original: String?) -> Bool {
        guard samePosition(as: current) else { return false }
        guard let original else { return true }
        // A copied selection the app cannot subsequently confirm is useful for
        // translation, but not sufficient authority for a destructive replacement.
        guard range?.length != 0, let selected = current?.selectedText else { return false }
        return selected == original
    }

    var permitsCopy: Bool {
        // Some editors implement ⌘C without a selection as "copy entire line".
        range?.length != 0
    }

    func matchesCopy(_ text: String) -> Bool {
        guard let range else { return true }
        return range.length > 0 && range.length == text.utf16.count
    }
}

@MainActor
struct SelectionReader {
    typealias Focus = TranslationFocus<AXUIElement>
    struct Selection {
        let text: String
        let focus: Focus?
    }

    let ignored: (String) -> Bool
    let suspend: (Bool) -> Void

    private func isFrontmost(_ app: NSRunningApplication) -> Bool {
        !app.isTerminated && app.isActive &&
            NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
    }

    func focus(in app: NSRunningApplication, includeSelection: Bool, expected: Focus? = nil) throws -> Focus? {
        guard let id = app.bundleIdentifier, !ignored(id) else { throw SelectionFailure.ignored }
        let pid = app.processIdentifier
        guard !app.isTerminated, pid != ProcessInfo.processInfo.processIdentifier,
              let active = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              active == pid || active == ProcessInfo.processInfo.processIdentifier else {
            throw SelectionFailure.unavailable
        }
        guard AXIsProcessTrusted() else { throw SelectionFailure.inaccessible }
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.12)
        guard let field = element(kAXFocusedUIElementAttribute, of: root) else { return nil }
        AXUIElementSetMessagingTimeout(field, 0.12)
        guard (attribute(kAXSubroleAttribute, of: field) as? String) != kAXSecureTextFieldSubrole else {
            throw SelectionFailure.protected
        }
        let window = element(kAXWindowAttribute, of: field) ?? element(kAXFocusedWindowAttribute, of: root)
        var range: NSRange?
        if let raw = attribute(kAXSelectedTextRangeAttribute, of: field), CFGetTypeID(raw) == AXValueGetTypeID() {
            var value = CFRange()
            if AXValueGetValue(raw as! AXValue, .cfRange, &value), value.location >= 0, value.length >= 0 {
                range = NSRange(location: value.location, length: value.length)
            }
        }
        let position = Focus(field: field, window: window, range: range, selectedText: nil)
        guard expected?.samePosition(as: position) != false, !ignored(id) else { throw SelectionFailure.unavailable }
        guard includeSelection, position.permitsCopy else { return position }
        let selected = attribute(kAXSelectedTextAttribute, of: field) as? String
        return Focus(field: field, window: window, range: range, selectedText: selected)
    }

    func read(from app: NSRunningApplication, current: () -> Bool) async throws -> Selection {
        guard let id = app.bundleIdentifier, !ignored(id) else { throw SelectionFailure.ignored }
        func active() -> Bool { isFrontmost(app) && !ignored(id) }
        guard current(), active() else { throw SelectionFailure.unavailable }
        let original = try focus(in: app, includeSelection: true)
        guard current(), active(), original?.permitsCopy != false else { throw SelectionFailure.unavailable }
        if let value = original?.selectedText, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return Selection(text: value, focus: original)
        }

        // Keep the application's selection intact until ⌘C is processed.
        let result = try await copy(from: .general, expectedSource: id, isActive: active, validate: {
            guard current(), active() else { return false }
            let now = try focus(in: app, includeSelection: false)
            return original?.samePosition(as: now) ?? (now == nil)
        }) {
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: true),
                  let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: false)
            else { return }
            down.flags = .maskCommand
            up.flags = .maskCommand
            down.postToPid(app.processIdentifier)
            up.postToPid(app.processIdentifier)
        }
        guard current(), active(), original?.matchesCopy(result) != false else { throw SelectionFailure.unavailable }
        return Selection(text: result, focus: original)
    }

    private func element(_ name: String, of parent: AXUIElement) -> AXUIElement? {
        guard let value = attribute(name, of: parent), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
        return result
    }

    /// Snapshot every representation of every item; skip the temporary copy entirely
    /// if an app marks the clipboard private or a promised value can't be materialized.
    func copy(from board: NSPasteboard, expectedSource: String? = nil,
              isActive: () -> Bool, validate: () throws -> Bool = { true }, send: () -> Void) async throws -> String {
        guard isActive() else { throw SelectionFailure.unavailable }
        let initial = board.changeCount
        let items = try safeItems(on: board)
        let original = try items.map { item -> NSPasteboardItem in
            let copy = NSPasteboardItem()
            for type in item.types {
                guard let data = item.data(forType: type), copy.setData(data, forType: type) else {
                    throw SelectionFailure.unavailable
                }
            }
            return copy
        }
        guard isActive(), try validate(), initial == board.changeCount, isActive() else { throw SelectionFailure.unavailable }
        try Task.checkCancellation()
        suspend(true)
        defer { suspend(false) }
        send()
        var uninterrupted = true
        for _ in 0..<30 {
            if !isActive() { uninterrupted = false }
            if Task.isCancelled { break }
            // A writer can clear the pasteboard before publishing its items.
            if initial != board.changeCount, board.pasteboardItems?.isEmpty == false { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        let copied = board.changeCount
        guard copied == initial &+ 1, let items = board.pasteboardItems else {
            try Task.checkCancellation()
            throw SelectionFailure.unavailable
        }
        // Another app can copy while we wait for ⌘C. Never translate its text
        // or replace that newer copy with our snapshot.
        let attributed = items.filter { $0.types.contains(Self.sourceType) }
        if let expectedSource {
            guard attributed.allSatisfy({
                $0.string(forType: Self.sourceType)?.caseInsensitiveCompare(expectedSource) == .orderedSame
            }) else { throw SelectionFailure.unavailable }
        }
        let active = uninterrupted && isActive()
        guard active || (expectedSource != nil && !attributed.isEmpty) else { throw SelectionFailure.unavailable }
        defer {
            if board.changeCount == copied {
                board.prepareForNewContents(with: .currentHostOnly)
                if !original.isEmpty { board.writeObjects(original) }
            }
        }
        try Task.checkCancellation()
        guard active, items.count == 1, try validate(), board.changeCount == copied,
              let result = try safeItems(on: board).first?.string(forType: .string),
              !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              board.changeCount == copied, isActive() else { throw SelectionFailure.unavailable }
        return result
    }

    private static let sourceType = NSPasteboard.PasteboardType("org.nspasteboard.source")

    private func safeItems(on board: NSPasteboard) throws -> [NSPasteboardItem] {
        let sensitive: Set<String> = [
            "org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType",
            "org.nspasteboard.AutoGeneratedType", "com.agilebits.onepassword", "com.apple.is-remote-clipboard",
            "de.petermaurer.TransientPasteboardType", "com.typeit4me.clipping",
            "Pasteboard generator type", "com.apple.is-remote-clipboard-concealed"
        ]
        guard let items = board.pasteboardItems else { throw SelectionFailure.unavailable }
        guard !items.contains(where: { $0.types.contains { sensitive.contains($0.rawValue) } }) else {
            throw SelectionFailure.protected
        }
        for item in items where item.types.contains(Self.sourceType) {
            guard let source = item.string(forType: Self.sourceType), !ignored(source) else {
                throw SelectionFailure.ignored
            }
        }
        return items
    }
}
