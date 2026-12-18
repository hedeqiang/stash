import SwiftUI

@MainActor
public final class EditorController: NSObject, NSWindowDelegate {
    private var sessions: [NSWindow: EditingSession] = [:]

    public override init() { super.init() }

    /// Re-open against the untouched original. The callback supplies a flattened preview
    /// and independent editable layer data. Retain the controller while its windows are open.
    public func open(image: CGImage, layers: Data?, onSave: @escaping (CGImage, Data) throws -> Void) {
        guard let markup = try? Markup.restore(layers) else {
            let alert = NSAlert()
            alert.messageText = L("Could not open these annotations.", "无法打开标注图层。")
            alert.informativeText = L("The original and layer data are unchanged.", "原图和已有图层均已保留。")
            alert.runModal()
            return
        }
        let session = EditingSession(image: image, markup: markup, onSave: onSave)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Stash · " + L("Annotate", "标注")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.minSize = CGSize(width: 958, height: 540)
        window.delegate = self
        session.window = window
        sessions[window] = session
        let content = NSHostingView(rootView: EditorView(session: session).ignoresSafeArea())
        content.sizingOptions = []
        window.contentView = content
        window.center()
        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        window.makeKeyAndOrderFront(nil)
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
