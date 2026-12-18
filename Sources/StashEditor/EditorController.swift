import SwiftUI

@MainActor
public final class EditorController: NSObject, NSWindowDelegate {
    private var sessions: [NSWindow: EditingSession] = [:]

    public override init() { super.init() }

    /// Re-open against the untouched original. The callback supplies a flattened preview
    /// and independent editable layer data. Retain the controller while its windows are open.
    public func open(image: CGImage, layers: Data?, title: String? = nil,
                     onShare: (() -> Void)? = nil, onTranslate: (() -> Void)? = nil,
                     onSave: @escaping (CGImage, Data) throws -> Void) {
        guard let markup = try? Markup.restore(layers, imageSize: image.pixelSize) else {
            let alert = NSAlert()
            alert.messageText = L("Could not open these annotations.", "无法打开标注图层。")
            alert.informativeText = L("The original and layer data are unchanged.", "原图和已有图层均已保留。")
            alert.runModal()
            return
        }
        let session = EditingSession(image: image, markup: markup, title: title,
                                     onShare: onShare, onTranslate: onTranslate, onSave: onSave)
        let desktop = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1440, height: 900)
        let size = CGSize(width: min(1380, desktop.width - 40), height: min(846, desktop.height - 32))
        let window = Self.makeWindow(for: session, size: size)
        window.delegate = self
        sessions[window] = session
        window.center()
        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        window.makeKeyAndOrderFront(nil)
    }

    static func makeWindow(for session: EditingSession, size: CGSize) -> NSWindow {
        let window = EditorWindow(contentRect: NSRect(origin: .zero, size: size),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = session.title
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
        let content = NSHostingView(rootView: EditorView(session: session).ignoresSafeArea())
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
        if let window = notification.object as? NSWindow { sessions.removeValue(forKey: window)?.cancelScan() }
    }
}

private final class AnnotationField: NSTextField, NSTextFieldDelegate {
    weak var applyButton: NSButton?

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard commandSelector == #selector(NSResponder.insertNewline(_:)),
              !textView.hasMarkedText(), let applyButton else { return false }
        applyButton.performClick(nil)
        return true
    }
}

extension EditingSession {
    /// SwiftUI's macOS alert text field can reopen empty despite a nonempty binding.
    /// Give each request a fresh field whose initial value and keyboard focus are explicit.
    func makeTextPrompt() -> (alert: NSAlert, field: NSTextField) {
        let alert = NSAlert()
        alert.messageText = L("Annotation text", "标注文字")
        let apply = alert.addButton(withTitle: L("Apply", "应用"))
        apply.keyEquivalent = "\r"
        alert.addButton(withTitle: L("Cancel", "取消")).keyEquivalent = "\u{1b}"
        let field = AnnotationField(string: text)
        field.delegate = field
        field.applyButton = apply
        field.frame = CGRect(x: 0, y: 0, width: 300, height: 24)
        field.placeholderString = L("Text", "文字")
        field.setAccessibilityLabel(alert.messageText)
        field.usesSingleLineMode = true
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        return (alert, field)
    }

    func presentTextPrompt() {
        guard let window, window.attachedSheet == nil, editingText else { return }
        let (alert, field) = makeTextPrompt()
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            if response == .alertFirstButtonReturn {
                self.text = field.stringValue
                self.finishText()
            } else { self.cancelText() }
        }
        field.selectText(nil)
    }
}

private final class EditorWindow: NSWindow {
    weak var session: EditingSession?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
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
}
