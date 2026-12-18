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
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = Ink(0x0E0F13).color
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

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let session = sessions[sender], session.dirty else { return true }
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

private final class EditorWindow: NSWindow {
    weak var session: EditingSession?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let session, attachedSheet == nil, !session.editingText,
              event.modifierFlags.intersection([.command, .option, .control]) == .command else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "+", "=": session.zoom(1.25)
        case "-": session.zoom(0.8)
        case "0": session.fit()
        case "[", "]":
            session.nextLayer(step: event.charactersIgnoringModifiers == "[" ? -1 : 1)
            if let canvas = initialFirstResponder as? MarkupCanvas { makeFirstResponder(canvas) }
        case "h" where event.modifierFlags.contains(.shift):
            guard let layer = session.selected else { return super.performKeyEquivalent(with: event) }
            session.toggleVisibility(layer)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }
}
