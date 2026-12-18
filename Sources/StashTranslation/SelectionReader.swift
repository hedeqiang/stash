import AppKit
import Carbon.HIToolbox

enum SelectionFailure: LocalizedError {
    case ignored, inaccessible, unavailable, protected

    var errorDescription: String? {
        switch self {
        case .ignored: localized("Selection is disabled for this app.", "此应用已被忽略，无法获取选中文字。")
        case .inaccessible: localized("Allow Accessibility in System Settings, or paste text here.",
                                      "请在系统设置中允许辅助功能，或直接粘贴文字。")
        case .unavailable: localized("No selection found. Paste here or try screen translation.",
                                     "未找到选中文字，请粘贴文字或使用截图翻译。")
        case .protected: localized("Cannot read protected text or temporarily replace a private clipboard.",
                                   "无法读取受保护文字或临时替换隐私剪贴板。")
        }
    }
}

@MainActor
struct SelectionReader {
    let ignored: (String) -> Bool
    let suspend: (Bool) -> Void

    func read(from app: NSRunningApplication) async throws -> String {
        guard let id = app.bundleIdentifier, !ignored(id) else { throw SelectionFailure.ignored }
        guard AXIsProcessTrusted() else { throw SelectionFailure.inaccessible }
        guard app.isActive else { throw SelectionFailure.unavailable }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.25)
        if let focused = attribute(kAXFocusedUIElementAttribute, of: element),
           CFGetTypeID(focused) == AXUIElementGetTypeID() {
            let field = focused as! AXUIElement
            AXUIElementSetMessagingTimeout(field, 0.25)
            guard (attribute(kAXSubroleAttribute, of: field) as? String) != kAXSecureTextFieldSubrole else {
                throw SelectionFailure.protected
            }
            if let value = attribute(kAXSelectedTextAttribute, of: field) as? String,
               !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return value
            }
        }

        // Keep the application's selection intact until ⌘C is processed.
        guard app.isActive, !ignored(id) else { throw SelectionFailure.ignored }
        return try await copy(from: .general, expectedSource: id, isActive: { app.isActive && !ignored(id) }) {
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: true),
                  let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: false)
            else { return }
            down.flags = .maskCommand
            up.flags = .maskCommand
            down.postToPid(app.processIdentifier)
            up.postToPid(app.processIdentifier)
        }
    }

    private func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
        return result
    }

    /// Snapshot every representation of every item; skip the temporary copy entirely
    /// if an app marks the clipboard private or a promised value can't be materialized.
    func copy(from board: NSPasteboard, expectedSource: String? = nil,
              isActive: () -> Bool, send: () -> Void) async throws -> String {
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
        guard initial == board.changeCount, isActive() else { throw SelectionFailure.unavailable }
        try Task.checkCancellation()
        suspend(true)
        defer { suspend(false) }
        send()
        for _ in 0..<30 {
            if initial != board.changeCount || Task.isCancelled { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        let copied = board.changeCount
        guard initial != copied, let items = board.pasteboardItems else {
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
        let active = isActive()
        guard active || (expectedSource != nil && !attributed.isEmpty) else { throw SelectionFailure.unavailable }
        defer {
            if board.changeCount == copied {
                board.prepareForNewContents(with: .currentHostOnly)
                if !original.isEmpty { board.writeObjects(original) }
            }
        }
        try Task.checkCancellation()
        guard active, board.changeCount == copied,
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
