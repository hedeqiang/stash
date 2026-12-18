import AppKit
import SwiftUI

@MainActor
public final class TranslationController: NSObject, NSWindowDelegate {
    public var isIgnored: (String) -> Bool = { _ in false }
    public var setCopySuspended: (Bool) -> Void = { _ in }
    public var onTranslated: () -> Void = {}
    public var onSave: (String, String) -> Void = { _, _ in }
    public var onPaste: (String, NSRunningApplication?) -> Void = { _, _ in }
    public var onCopy: (String) -> Void = { _ in }
    public var onManageServices: (() -> Void)?
    public var settingsView: some View { TranslationSettings(preferences: preferences) }

    private let preferences = TranslationPreferences()
    private var panel: TranslationPanel?
    private var workspace: TranslationWorkspace?
    private var reading = false

    public override init() { super.init() }

    /// Register a linked translation plugin before displaying settings.
    /// It remains unavailable until explicitly enabled by the user.
    public func registerPlugin(id: String, name: String, privacyNotice: String, engine: TranslationEngine) {
        let identifier = "plugin." + id
        guard !id.isEmpty, !name.isEmpty, !privacyNotice.isEmpty,
              !preferences.plugins.contains(where: { $0.id == identifier }) else { return }
        preferences.plugins.append(TranslationPlugin(id: identifier, name: name, privacyNotice: privacyNotice, engine: engine))
    }

    public func open(text: String = "", target: NSRunningApplication? = nil) {
        present(text, target: target ?? NSWorkspace.shared.frontmostApplication, selection: false)
    }

    public func translateSelection() {
        guard !reading, let app = NSWorkspace.shared.frontmostApplication else { return }
        reading = true
        let reader = SelectionReader(ignored: isIgnored, suspend: setCopySuspended)
        Task {
            defer { reading = false }
            do {
                let text = try await reader.read(from: app)
                guard app.isActive, let id = app.bundleIdentifier, !isIgnored(id) else { return }
                present(text, target: app, selection: true)
            } catch {
                present("", target: app, selection: false, error: error.localizedDescription)
            }
        }
    }

    private func present(_ text: String, target: NSRunningApplication?, selection: Bool, error: String? = nil) {
        close()
        let workspace = TranslationWorkspace(preferences: preferences, text: text, isSelection: selection, onSave: onSave)
        workspace.result.onTranslated = onTranslated
        self.workspace = workspace
        workspace.notice = error
        let panel = TranslationPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless],
                                     backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.hidesOnDeactivate = false
        panel.hasShadow = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.isMovableByWindowBackground = true
        panel.title = localized("Translation", "翻译")
        panel.contentView = NSHostingView(rootView: TranslationCard(
            workspace: workspace,
            copy: onCopy,
            paste: { [weak self] output in
                self?.close()
                self?.onPaste(output, target)
            },
            manage: onManageServices,
            close: { [weak self] in self?.close() }
        ))
        let pointer = NSEvent.mouseLocation
        let frame = (NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main)?.visibleFrame ?? .zero
        let size = NSSize(width: min(620, max(480, frame.width - 24)), height: min(306, max(290, frame.height - 24)))
        panel.setContentSize(size)
        panel.setFrameOrigin(Self.origin(pointer: pointer, size: size, screen: frame))
        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
        if !text.isEmpty { workspace.request() }
    }

    static func origin(pointer: NSPoint, size: NSSize, screen: NSRect) -> NSPoint {
        let below = pointer.y - size.height - 16
        return NSPoint(x: max(screen.minX, min(screen.maxX - size.width, pointer.x - size.width / 2)),
                       y: max(screen.minY, min(screen.maxY - size.height, below >= screen.minY ? below : pointer.y + 16)))
    }

    private func close() {
        panel?.close()
    }

    public func windowWillClose(_ notification: Notification) {
        workspace?.reset()
        workspace = nil
        panel = nil
    }
}

private final class TranslationPanel: NSPanel {
    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) { close() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           let editor = firstResponder as? NSTextView {
            switch event.charactersIgnoringModifiers {
            case "a": editor.selectAll(nil)
            case "c": editor.copy(nil)
            case "v": editor.paste(nil)
            case "x": editor.cut(nil)
            case "z": editor.undoManager?.undo()
            default: return super.performKeyEquivalent(with: event)
            }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
