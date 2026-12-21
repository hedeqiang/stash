import SwiftUI
import StashUI

@MainActor
public final class EditorController: NSObject, NSWindowDelegate {
    private var sessions: [NSWindow: EditingSession] = [:]
    private var keys: [NSWindow: AnyHashable] = [:]

    public override init() { super.init() }

    /// Re-open against the untouched original. The callback supplies a flattened preview
    /// and independent editable layer data. Retain the controller while its windows are open.
    /// `pixelsPerPoint` is the capture's display scale; a 1× export divides by it.
    public func open(image: CGImage, layers: Data?, title: String? = nil, pixelsPerPoint: CGFloat = 2,
                     key: AnyHashable? = nil,
                     onShare: (() -> Void)? = nil, onTranslate: (() -> Void)? = nil,
                     onSave: @escaping (CGImage, Data) throws -> Void) {
        // One editor per capture: a second window would save over the first one's edits.
        if let key, let window = keys.first(where: { $0.value == key })?.key {
            if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
            window.makeKeyAndOrderFront(nil)
            return
        }
        guard let markup = try? Markup.restore(layers, imageSize: image.pixelSize) else {
            let alert = NSAlert()
            alert.messageText = L("Could not open these annotations.", "无法打开标注图层。")
            alert.informativeText = L("The original and layer data are unchanged.", "原图和已有图层均已保留。")
            alert.runModal()
            return
        }
        let session = EditingSession(image: image, markup: markup, title: title, pixelsPerPoint: pixelsPerPoint,
                                     onShare: onShare, onTranslate: onTranslate, onSave: onSave)
        let desktop = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1440, height: 900)
        let size = CGSize(width: min(1380, desktop.width - 40), height: min(846, desktop.height - 32))
        let window = Self.makeWindow(for: session, size: size)
        window.delegate = self
        sessions[window] = session
        if let key { keys[window] = key }
        window.center()
        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        window.makeKeyAndOrderFront(nil)
    }

    static func makeWindow(for session: EditingSession, size: CGSize) -> NSWindow {
        let window = EditorWindow(contentRect: NSRect(origin: .zero, size: size),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.backgroundColor = NSColor(Palette.controls)
        window.titlebarSeparatorStyle = .none
        for button: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(button)?.isHidden = true
        }
        window.minSize = CGSize(width: 900, height: 540)
        session.window = window
        window.session = session
        let editor = EditorView(session: session).stashLocale(in: window) { session.title }
        let content = NSHostingView(rootView: editor.ignoresSafeArea())
        content.sizingOptions = []
        window.contentView = content
        return window
    }

    public func canEndEditing(forUpdate: Bool) -> Bool {
        for (window, session) in sessions where session.dirty || session.hasPendingOperation {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            if forUpdate {
                session.notify(L("Save or close the editor before updating.", "请先保存标注或关闭编辑器，再更新。"))
                return false
            }
            guard windowShouldClose(window) else { return false }
        }
        return true
    }

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let session = sessions[sender] else { return true }
        if session.hasPendingOperation {
            session.notify(L("Finish editing or exporting before closing.", "请先完成当前编辑或导出。"))
            return false
        }
        guard session.dirty else { return true }
        let alert = NSAlert()
        alert.messageText = L("Save changes to Shelf?", "将更改保存到 Shelf？")
        alert.addButton(withTitle: L("Save", "保存"))
        alert.addButton(withTitle: L("Cancel", "取消")).keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: L("Discard", "不保存"))
        switch alert.runModal() {
        case .alertFirstButtonReturn: return session.save()
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }

    public func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        keys.removeValue(forKey: window)
        sessions.removeValue(forKey: window)?.cancelScan()
    }
}

private final class EditorWindow: NSWindow {
    weak var session: EditingSession?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let editor = firstResponder as? NSTextView, attachedSheet == nil {
            return performTextKeyEquivalent(event, in: editor)
        }
        guard let session, attachedSheet == nil, !session.editingText, !(firstResponder is NSText),
              let key = event.charactersIgnoringModifiers?.lowercased() else {
            return super.performKeyEquivalent(with: event)
        }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if (flags == .command && key == "/") || (flags == .shift && key == "?") {
            session.showingShortcuts.toggle()
            session.focusCanvas()
            return true
        }
        // The inspector and toolbar can hold focus. Every tool, including the three
        // inside the More popover, must still return the next Return to the canvas.
        if flags.isEmpty, session.applyToolShortcut(key) { return true }
        guard flags.subtracting(.shift) == .command else { return super.performKeyEquivalent(with: event) }
        // The window can take input before SwiftUI registers its button shortcuts.
        // Handle document commands here, while sheets and field editors keep theirs.
        switch key {
        case "s":
            if flags.contains(.shift) { session.export() }
            else { session.save() }
        case "z":
            if flags.contains(.shift) { session.redo() }
            else { session.undo() }
        case "c" where flags == .command: session.copy()
        case "f" where flags.contains(.shift):
            session.showingShortcuts = false
            session.scan()
        case "\r" where flags == .command && !session.scanning && !session.suggestions.isEmpty:
            session.showingShortcuts = false
            session.coverSuggestions()
        case "." where flags == .command && (session.scanning || !session.suggestions.isEmpty):
            if session.scanning { session.cancelScan() }
            else { session.suggestions.removeAll() }
        case "+", "=": session.zoom(1.25)
        case "-": session.zoom(0.8)
        case "0": session.fit()
        case "[", "]":
            session.nextLayer(step: key == "[" ? -1 : 1)
        case "h" where event.modifierFlags.contains(.shift):
            guard let layer = session.selected else { return super.performKeyEquivalent(with: event) }
            session.toggleVisibility(layer)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    /// While typing on the canvas, letters must reach the field rather than the single-key
    /// tool shortcuts, and the standard editing commands act on the text, not the image.
    private func performTextKeyEquivalent(_ event: NSEvent, in editor: NSTextView) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard flags.contains(.command) || flags.contains(.control) else { return false }
        guard !editor.hasMarkedText(), flags.subtracting(.shift) == .command,
              let key = event.charactersIgnoringModifiers?.lowercased() else {
            return super.performKeyEquivalent(with: event)
        }
        switch (key, flags.contains(.shift)) {
        case ("a", false): editor.selectAll(nil)
        case ("c", false): editor.copy(nil)
        case ("v", false): editor.paste(nil)
        case ("x", false): editor.cut(nil)
        case ("z", false): editor.undoManager?.undo()
        case ("z", true): editor.undoManager?.redo()
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }
}
