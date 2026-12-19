import AppKit
import SwiftUI

/// A second shortcut supersedes the first, but its temporary copy must wait
/// until the previous clipboard snapshot has been restored.
@MainActor
final class TranslationRequests {
    private var generation = UUID()
    private var selection: Task<Void, Never>?

    func invalidate() { generation = UUID() }

    func read(_ action: @escaping (@escaping () -> Bool) async -> Void) {
        invalidate()
        let id = generation
        let previous = selection
        selection = Task { [weak self] in
            await previous?.value
            let current = { [weak self] in self?.generation == id }
            guard current() else { return }
            await action(current)
        }
    }

    func validator<Field>(focus: TranslationFocus<Field>?, replacing source: String?,
                          inspect: @escaping () throws -> TranslationFocus<Field>?) -> @MainActor () -> Bool {
        let id = generation
        return { [weak self] in
            guard let self, generation == id, let focus, let current = try? inspect() else { return false }
            return generation == id && focus.canPaste(at: current, replacing: source)
        }
    }
}

@MainActor
public final class TranslationController: NSObject, NSWindowDelegate {
    public var isIgnored: (String) -> Bool = { _ in false }
    public var setCopySuspended: (Bool) -> Void = { _ in }
    public var onTranslated: () -> Void = {}
    public var onSave: (String, String) -> Void = { _, _ in }
    /// Recheck the destination before activation and immediately before posting ⌘V.
    public var onPaste: (String, NSRunningApplication?, @escaping @MainActor () -> Bool) -> Void = { _, _, _ in }
    public var onCopy: (String) -> Void = { _ in }
    public var onManageServices: (() -> Void)?
    public var onRequestAccessibility: (() -> Void)?
    public var onTranslateScreen: (() -> Void)?
    public var shortcutLabels: () -> [String] = { ["⌥D", "⇧⌘T", "⌥⌘T"] }
    public func settingsView(editsChanged: @escaping (Bool) -> Void) -> some View {
        TranslationSettings(preferences: preferences, editsChanged: editsChanged)
    }

    private let preferences: TranslationPreferences
    private var panel: TranslationPanel?
    private var modeBar: NSPanel?
    private var enginePopup: NSPanel?
    private var engineMenu: EngineMenuState?
    private var dismissalMonitor: Any?
    /// Clicks elsewhere, another app or another Space close the card unless it is pinned.
    private var outsideMonitors: [Any] = []
    private var outsideObservers: [NSObjectProtocol] = []
    /// Our own frame changes are not drags. Only a drag picks a new growth direction.
    private var resizing = false
    private var workspace: TranslationWorkspace?
    private let requests = TranslationRequests()
    private var reader: SelectionReader {
        SelectionReader(ignored: { [weak self] in self?.isIgnored($0) != false }, suspend: setCopySuspended)
    }

    public override init() {
        preferences = TranslationPreferences()
        super.init()
    }

    /// Register a linked translation plugin before displaying settings.
    /// It remains unavailable until explicitly enabled by the user.
    public func registerPlugin(id: String, name: String, privacyNotice: String, engine: TranslationEngine) {
        let identifier = "plugin." + id
        guard !id.isEmpty, !name.isEmpty, !privacyNotice.isEmpty,
              !preferences.plugins.contains(where: { $0.id == identifier }) else { return }
        preferences.plugins.append(TranslationPlugin(id: identifier, name: name, privacyNotice: privacyNotice, engine: engine))
    }

    public func open(text: String = "", target: NSRunningApplication? = nil, screenshot: Bool = false) {
        // Typing again into an open input card keeps its draft.
        if text.isEmpty, !screenshot, let panel, workspace?.mode == .input {
            panel.makeKeyAndOrderFront(nil)
            return
        }
        present(text, target: target ?? NSWorkspace.shared.frontmostApplication, selection: false, screenshot: screenshot)
    }

    public func translateSelection() {
        close()
        guard let app = NSWorkspace.shared.frontmostApplication else { requests.invalidate(); return }
        requests.read { [weak self] current in
            guard let self else { return }
            do {
                let selection = try await reader.read(from: app, current: current)
                guard current(), app.isActive, let id = app.bundleIdentifier, !isIgnored(id) else { return }
                present(selection.text, target: app, selection: true, focus: selection.focus)
            } catch {
                guard current(), app.isActive else { return }
                present("", target: app, selection: false, error: error)
            }
        }
    }

    private func present(_ text: String, target: NSRunningApplication?, selection: Bool,
                         screenshot: Bool = false, error: Error? = nil, focus: SelectionReader.Focus? = nil) {
        close()
        requests.invalidate()
        let originalFocus = selection ? focus : target.flatMap {
            try? reader.focus(in: $0, includeSelection: false)
        }
        let workspace = TranslationWorkspace(preferences: preferences, text: text, isSelection: selection, onSave: onSave)
        workspace.isScreenshot = screenshot && !selection
        if selection, let id = target?.bundleIdentifier {
            workspace.sourceAllowed = { [weak self] in self?.isIgnored(id) == false }
        }
        workspace.result.onTranslated = onTranslated
        self.workspace = workspace
        if let error { workspace.selectionFailed(error, requestAccess: onRequestAccessibility) }
        let panel = TranslationPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless],
                                     backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.level = .floating
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient]
        panel.hidesOnDeactivate = false
        panel.hasShadow = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.title = localized("Translation", "翻译")
        panel.handleKey = { [weak self] event in self?.handleKey(event) == true }
        let paste: (String) -> Void = { [weak self, weak workspace] output in
            guard let self, let workspace, self.workspace === workspace, workspace.checkSource() else { return }
            self.close()
            // Window teardown invalidates old work. Issue the paste token only
            // afterwards, independent of the closed window and its workspace.
            let validate = self.requests.validator(focus: originalFocus, replacing: selection ? text : nil) { [weak self] in
                guard let self, let target else { return nil }
                return try self.reader.focus(in: target, includeSelection: selection, expected: originalFocus)
            }
            self.onPaste(output, target, validate)
        }
        // Text recognized in a screenshot has no field to paste back into. Whatever
        // the frontmost app has focused is not a destination the user chose.
        let deliver: (String) -> Void = workspace.isScreenshot ? { [weak self, weak workspace] output in
            guard let self, let workspace, self.workspace === workspace, workspace.checkSource() else { return }
            self.onCopy(output)
            self.close()
        } : paste
        panel.submit = { [weak workspace] in workspace?.submit(paste: deliver) }
        let host = NSHostingView(rootView: TranslationCard(
            workspace: workspace,
            copy: onCopy,
            paste: deliver,
            manage: onManageServices,
            close: { [weak self] in self?.close() },
            targetName: workspace.isInput ? target?.localizedName : nil,
            showEngines: { [weak self] in self?.toggleEngines() },
            resize: { [weak self, weak panel] comparing, height in
                guard let self, self.panel === panel else { return }
                self.resizePanel(comparing: comparing, idealHeight: height)
            }
        ))
        host.sizingOptions = []
        panel.contentView = host
        let pointer = NSEvent.mouseLocation
        let frame = (NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main)?.visibleFrame ?? .zero
        let size = Self.panelSize(on: frame, comparing: workspace.isScreenshot)
        panel.setContentSize(size)
        panel.setFrameOrigin(Self.origin(pointer: pointer, size: size, screen: frame))
        panel.growsUpwards = panel.frame.minY > pointer.y
        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
        showModes(workspace.mode, on: frame, target: target)
        watchOutside(ignoring: target)
        if !text.isEmpty { workspace.request() }
    }

    /// The panel never activates Stash, so hidesOnDeactivate cannot close it.
    /// Watch for the user moving on instead, as the status menu does.
    private func watchOutside(ignoring target: NSRunningApplication?) {
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] _ in
            self?.dismissIfIdle()
        }) { outsideMonitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: clicks, handler: { [weak self] event in
            if let self, !self.owns(event.window) { self.dismissIfIdle() }
            return event
        }) { outsideMonitors.append(local) }
        let center = NSWorkspace.shared.notificationCenter
        let own = ProcessInfo.processInfo.processIdentifier
        let ignored = target?.processIdentifier
        outsideObservers.append(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                   object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let pid = app?.processIdentifier
            guard pid != own, pid != ignored else { return }
            MainActor.assumeIsolated { self?.dismissIfIdle() }
        })
        outsideObservers.append(center.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                                   object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismissIfIdle() }
        })
    }

    private func stopWatchingOutside() {
        for monitor in outsideMonitors { NSEvent.removeMonitor(monitor) }
        outsideMonitors.removeAll()
        for observer in outsideObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        outsideObservers.removeAll()
    }

    /// The card, its popups and sheets, and the menus it opens all count as inside.
    private func owns(_ window: NSWindow?) -> Bool {
        guard let window, let panel else { return false }
        if window === panel || window === modeBar || window === enginePopup || window.sheetParent === panel ||
            panel.childWindows?.contains(where: { $0 === window }) == true { return true }
        return String(describing: type(of: window)).contains("Menu")
    }

    /// Keep a card the user is still working in: pinned, holding an unsent draft,
    /// showing a sheet, or waiting for Apple's language pack download.
    private func dismissIfIdle() {
        guard let panel, let workspace, !workspace.pinned, !workspace.hasDraft, !workspace.preparingLanguages,
              panel.attachedSheet == nil else { return }
        close()
    }

    private var manage: (() -> Void)? {
        guard let open = onManageServices else { return nil }
        return { [weak self] in self?.close(); open() }
    }

    static func panelSize(on screen: NSRect, comparing: Bool) -> NSSize {
        NSSize(width: min(comparing ? 760 : 562, max(480, screen.width - 24)),
               height: min(comparing ? 328 : 222, max(222, screen.height - 24)))
    }

    /// Keep the edge closest to the selection fixed as a translation streams in.
    /// Leave room for the document and the mode bar even on a small display.
    static func resizedFrame(_ frame: NSRect, on screen: NSRect, upwards: Bool,
                             comparing: Bool, idealHeight: CGFloat) -> NSRect {
        var size = panelSize(on: screen, comparing: comparing)
        let room = upwards ? screen.maxY - frame.minY : frame.maxY - screen.minY
        let limit = min(room, 480, floor(screen.height * 0.7))
        size.height = max(size.height, min(limit, ceil(idealHeight)))
        let x = min(screen.maxX - size.width, max(screen.minX, frame.midX - size.width / 2))
        let y = upwards ? frame.minY : frame.maxY - size.height
        return NSRect(x: x, y: min(screen.maxY - size.height, max(screen.minY, y)),
                      width: size.width, height: size.height)
    }

    private func resizePanel(comparing: Bool, idealHeight: CGFloat) {
        guard let panel, let screen = panel.screen?.visibleFrame else { return }
        let frame = Self.resizedFrame(panel.frame, on: screen, upwards: panel.growsUpwards,
                                      comparing: comparing, idealHeight: idealHeight)
        guard frame != panel.frame else { return }
        resizing = true
        panel.setFrame(frame, display: true)
        resizing = false
        placeModeBar()
    }

    /// The mode bar sits just below the card, or above it when the screen has no room.
    static func modeBarOrigin(frame: NSRect, size: NSSize, on screen: NSRect) -> NSPoint {
        let gap: CGFloat = 8
        let x = min(screen.maxX - size.width, max(screen.minX, frame.midX - size.width / 2))
        let below = frame.minY - gap - size.height
        if below >= screen.minY { return NSPoint(x: x, y: below) }
        let above = frame.maxY + gap
        if above + size.height <= screen.maxY { return NSPoint(x: x, y: above) }
        return NSPoint(x: x, y: max(screen.minY, min(screen.maxY - size.height, below)))
    }

    private func placeModeBar() {
        guard let panel, let bar = modeBar, let screen = panel.screen?.visibleFrame else { return }
        let origin = Self.modeBarOrigin(frame: panel.frame, size: bar.frame.size, on: screen)
        if origin != bar.frame.origin { bar.setFrameOrigin(origin) }
    }

    public func windowDidMove(_ notification: Notification) {
        guard let panel, notification.object as? NSWindow === panel else { return }
        if !resizing, let screen = panel.screen?.visibleFrame {
            // After a drag, let a streamed translation grow toward the side with more room.
            panel.growsUpwards = screen.maxY - panel.frame.maxY > panel.frame.minY - screen.minY
        }
        placeModeBar()
    }

    public func windowDidResize(_ notification: Notification) {
        guard notification.object as? NSWindow === panel else { return }
        placeModeBar()
    }

    private func showModes(_ mode: TranslationMode, on screen: NSRect, target: NSRunningApplication?) {
        let view = TranslationModeBar(mode: mode, shortcuts: shortcutLabels(), switchMode: { [weak self] next in
            guard let self else { return }
            guard next != mode else {
                // Try a failed selection again. Otherwise return to the open card as it is.
                if mode == .selection, self.workspace?.isSelection == false { self.translateSelection() }
                else { self.panel?.makeKeyAndOrderFront(nil) }
                return
            }
            switch next {
            case .selection: self.close(); self.translateSelection()
            case .screenshot:
                guard let start = self.onTranslateScreen else { return }
                self.close()
                start()
            case .input: self.open(target: target)
            }
        }, manage: manage)
        let bar = auxiliary(view)
        bar.setFrameOrigin(Self.modeBarOrigin(frame: panel?.frame ?? .zero, size: bar.frame.size, on: screen))
        modeBar = bar
        // A child window follows the card when it is dragged and closes with it.
        panel?.addChildWindow(bar, ordered: .above)
        bar.orderFront(nil)
    }

    private func auxiliary<Content: View>(_ content: Content, size: NSSize? = nil) -> NSPanel {
        let window = NSPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless],
                             backing: .buffered, defer: false)
        let host = NSHostingView(rootView: content)
        let contentSize = size ?? host.fittingSize
        host.sizingOptions = []
        window.contentView = host
        window.setContentSize(contentSize)
        window.level = .floating
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient]
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.hidesOnDeactivate = false
        window.becomesKeyOnlyIfNeeded = true
        return window
    }

    private func toggleEngines() {
        guard enginePopup == nil else { dismissEngines(); return }
        guard let panel, let workspace, let screen = panel.screen?.visibleFrame else { return }
        let menu = EngineMenuState(workspace)
        let manage = manage
        let view = TranslationEngineMenu(menu: menu, choose: { [weak self] id in
            self?.dismissEngines()
            self?.workspace?.choose(id)
        }, manage: manage, setUp: manage.map { open in
            { [weak self] id in
                self?.preferences.requestedService = id
                open()
            }
        })
        let height = CGFloat(min(8, menu.rows.count) * 41 + 12 + (manage == nil ? 0 : 41))
        let size = NSSize(width: 314, height: min(height, screen.height))
        let popup = auxiliary(view, size: size)
        let below = panel.frame.maxY - 43 - size.height
        let y = below >= screen.minY ? below : min(screen.maxY - size.height, panel.frame.maxY + 4)
        popup.setFrameOrigin(NSPoint(x: panel.frame.maxX - size.width - 11, y: y))
        engineMenu = menu
        enginePopup = popup
        panel.addChildWindow(popup, ordered: .above)
        popup.orderFront(nil)
        dismissalMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, event.window !== self.enginePopup else { return event }
            if event.window === self.panel, let parent = self.panel,
               event.locationInWindow.y > parent.frame.height - 46,
               event.locationInWindow.x > parent.frame.width - 145 { return event }
            self.dismissEngines()
            return event
        }
    }

    private func dismissEngines() {
        if let monitor = dismissalMonitor { NSEvent.removeMonitor(monitor) }
        dismissalMonitor = nil
        if let popup = enginePopup {
            panel?.removeChildWindow(popup)
            popup.close()
        }
        enginePopup = nil
        engineMenu = nil
    }

    /// ⌘C copies the translation only when nothing else would handle it:
    /// no text is selected and the editor holds no unsent revision.
    private func copiesResult(_ workspace: TranslationWorkspace) -> Bool {
        guard workspace.result.complete, !workspace.editing, workspace.consent == nil, let panel else { return false }
        let responder = panel.firstResponder
        if let text = responder as? NSTextView { return text.selectedRange().length == 0 }
        return responder === panel || responder === panel.contentView
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.charactersIgnoringModifiers?.lowercased()
        if event.type == .keyDown, let workspace {
            if flags == .command, key == "e" {
                toggleEngines()
                return true
            }
            if flags == .command, key == "w" {
                close()
                return true
            }
            if flags == [.command, .shift], key == "c", workspace.isScreenshot, workspace.result.complete,
               !workspace.editing, workspace.checkSource() {
                onCopy(workspace.sourceText + "\n\n" + workspace.result.text)
                workspace.flash(localized("Copied the original and the translation", "已复制原文和译文"))
                return true
            }
            if flags == .command, key == "c", copiesResult(workspace), workspace.checkSource() {
                onCopy(workspace.result.text)
                workspace.flash(localized("Copied the translation", "已复制译文"))
                return true
            }
        }
        if let workspace, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           let key = event.charactersIgnoringModifiers, let index = Int(key), (1...9).contains(index),
           index <= workspace.preferences.choices.count {
            dismissEngines()
            workspace.choose(workspace.preferences.choices[index - 1].id)
            return true
        }
        guard let menu = engineMenu else { return false }
        switch event.keyCode {
        case 53: dismissEngines()
        case 125: menu.focus = (menu.focus + 1) % menu.enabledCount
        case 126: menu.focus = (menu.focus + menu.enabledCount - 1) % menu.enabledCount
        case 36, 76:
            dismissEngines()
            workspace?.choose(menu.rows[menu.focus].id)
        default: return false
        }
        return true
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
        guard let current = panel, notification.object as? NSWindow === current else { return }
        requests.invalidate()
        stopWatchingOutside()
        dismissEngines()
        if let bar = modeBar {
            current.removeChildWindow(bar)
            bar.close()
        }
        modeBar = nil
        workspace?.reset()
        workspace = nil
        panel = nil
    }

    public func windowDidResignKey(_ notification: Notification) {
        if enginePopup?.isKeyWindow != true { dismissEngines() }
    }
}

final class TranslationPanel: NSPanel {
    var handleKey: ((NSEvent) -> Bool)?
    var submit: (() -> Void)?
    var growsUpwards = false
    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) { close() }

    /// Handle Return in one place, including the keypad Enter key. During
    /// composition the input method owns Return and the arrow keys.
    private func routeKey(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown,
              (firstResponder as? NSTextInputClient)?.hasMarkedText() != true else { return false }
        let enter = event.keyCode == 36 || event.keyCode == 76
        let plain = event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
        if enter && plain && event.isARepeat { return true }
        if handleKey?(event) == true { return true }
        guard enter, plain, let submit else { return false }
        submit()
        return true
    }

    override func sendEvent(_ event: NSEvent) {
        if !routeKey(event) { super.sendEvent(event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if routeKey(event) { return true }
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
