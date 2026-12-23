import SwiftUI
import AVKit
import StashUI

@MainActor
class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }

    init<V: View>(_ view: V, size: CGSize, interactive: Bool = true, radius: CGFloat = Ink.panelRadius) {
        super.init(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        isReleasedWhenClosed = false
        level = .floating
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        hasShadow = true
        becomesKeyOnlyIfNeeded = !interactive
        let host = NSHostingView(rootView: view.stashLocale().clipShape(RoundedRectangle(cornerRadius: radius)))
        host.sizingOptions = []
        contentView = host
    }

    static var currentDisplay: NSScreen? {
        NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
    }

    static var screen: CGRect {
        currentDisplay?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 720)
    }
}

@MainActor
final class Panels {
    struct ShelfPlacement {
        let target: CGRect
        let initial: CGRect
        let animate: Bool

        init(screen: CGRect, top: Bool, reduceMotion: Bool, asleep: Bool) {
            let height = min(screen.height, ShelfLayout.height)
            target = CGRect(x: screen.minX, y: top ? screen.maxY - height : screen.minY,
                            width: screen.width, height: height)
            // AppKit may suspend the animation indefinitely on a sleeping
            // display. Start fully opaque and in place when there is no motion.
            animate = !reduceMotion && !asleep
            initial = animate ? target.offsetBy(dx: 0, dy: top ? 34 : -34) : target
        }
    }

    let statusMenu = StatusPopup()
    var shortcutLabel: (Action) -> String? = { _ in nil }
    private var shelf: FloatingPanel?
    var review: (window: FloatingPanel, item: Entry)?
    private var toast: FloatingPanel?
    private var quick: FloatingPanel?
    private var previewPlayer: AVPlayer?
    private var monitor: Any?
    private var localMonitor: Any?
    private var observers = [NSObjectProtocol]()
    private weak var shelfModel: Browser?
    private(set) var pins = [UUID: FloatingPanel]()
    private var pinStates = [UUID: PinState]()
    var hasPins: Bool { !pins.isEmpty }
    var showing: Bool { shelf?.isVisible == true }
    var showingPreview: Bool { review?.window.isVisible == true }
    var key: Bool { shelf?.isKeyWindow == true || review?.window.isKeyWindow == true }
    var searchEditor: NSTextView? { shelf?.firstResponder as? NSTextView }
    var quickChanged: ((Bool) -> Void)?
    var quickItem: Entry? { didSet { quickChanged?(quickItem != nil) } }
    /// Copies without a toast. The quick panel confirms in place.
    var copyQuick: ((Entry) -> Bool)?
    /// Saves straight to the save folder, as the panel's Save promises.
    var saveQuick: ((Entry) -> Void)?

    // Lay out the actual Shelf once, without ordering a window, attaching
    // a global event monitor or visiting links while the window is hidden.
    @discardableResult
    func prepareShelf(_ model: Browser, width: CGFloat) -> FloatingPanel {
        if let shelf { return shelf }
        let panel = FloatingPanel(Shelf(model: model), size: CGSize(width: width, height: ShelfLayout.height))
        shelf = panel
        panel.contentView?.layoutSubtreeIfNeeded()
        return panel
    }

    func show(_ model: Browser) {
        statusMenu.dismiss()
        if showing {
            // A Shelf left open behind another window comes back to the front;
            // only the one the user is looking at closes.
            if shelf?.isKeyWindow == true || review?.window.isKeyWindow == true { dismiss() } else { shelf?.makeKeyAndOrderFront(nil) }
            return
        }
        shelfModel = model
        let display = FloatingPanel.currentDisplay
        let id = (display?.deviceDescription[.init("NSScreenNumber")] as? NSNumber)?.uint32Value
        let placement = ShelfPlacement(screen: display?.visibleFrame ?? FloatingPanel.screen,
                                       top: UserDefaults.standard.bool(forKey: "shelfTop"),
                                       reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                                       asleep: id.map { CGDisplayIsAsleep($0) != 0 } ?? true)
        let shelf = prepareShelf(model, width: placement.target.width)
        shelf.setFrame(placement.initial, display: false)
        shelf.alphaValue = placement.animate ? 0.3 : 1
        shelf.makeKeyAndOrderFront(nil)
        shelf.makeFirstResponder(nil)
        if placement.animate {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                shelf.animator().setFrame(placement.target, display: true)
                shelf.animator().alphaValue = 1
            }
        }
        if monitor == nil {
            monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                if model.editingBoard == nil { self?.dismiss() }
            }
        }
        // Clicking one of Stash's own windows (Library, Settings, a pinned image)
        // never reaches the global monitor. Treat it like a click in another app.
        if localMonitor == nil {
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                if let self, self.showing, self.clickLeavesShelf(event.window) { self.dismiss() }
                return event
            }
        }
        // Switching apps or Spaces with the keyboard leaves no click behind.
        if observers.isEmpty {
            let own = ProcessInfo.processInfo.processIdentifier
            let center = NSWorkspace.shared.notificationCenter
            observers.append(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard app?.processIdentifier != own else { return }
                MainActor.assumeIsolated { self?.dismiss() }
            })
            observers.append(center.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.dismiss() }
            })
        }
    }

    private func clickLeavesShelf(_ window: NSWindow?) -> Bool {
        guard let window, NSApp.modalWindow == nil, shelfModel?.editingBoard == nil else { return false }
        if window === shelf || window === review?.window || window.sheetParent === shelf { return false }
        // Menus and pop-ups opened from the Shelf run in their own windows.
        return window.level < .popUpMenu
    }

    func dismiss() {
        statusMenu.dismiss()
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        monitor = nil
        localMonitor = nil
        for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observers.removeAll()
        // An unfinished pinboard sheet would otherwise block every Shelf key on the next open.
        let wasShowing = showing
        if wasShowing { shelfModel?.editingBoard = nil }
        closePreview()
        shelf?.orderOut(nil)
        // A confirmation or Quick Look can make Stash the active app. With the Shelf
        // gone and no Stash window left, hand the keyboard back to the user's app.
        if wasShowing, NSApp.isActive,
           !NSApp.windows.contains(where: { $0.isVisible && $0.level == .normal && $0.canBecomeMain }) {
            NSApp.deactivate()
        }
    }

    /// Return keyboard focus to the Shelf after a confirmation closes.
    func refocusShelf() {
        guard showing, NSApp.modalWindow == nil else { return }
        shelf?.makeKey()
    }

    func closePreview() {
        previewPlayer?.pause()
        previewPlayer = nil
        review?.window.orderOut(nil)
        review = nil
        if showing { shelf?.makeKey() }
    }

    var previewHasSelection: Bool {
        guard let window = review?.window else { return false }
        if let text = window.firstResponder as? NSTextInputClient {
            return text.selectedRange().length > 0
        }
        // SwiftUI can host selectable Text without an NSTextView. Respect its
        // Copy command, but never a responder in the Library or Shelf behind it.
        let action = #selector(NSText.copy(_:))
        guard let target = NSApp.target(forAction: action) as? NSView, target.window === window else { return false }
        let copy = NSMenuItem(title: L("Copy", "复制"), action: action, keyEquivalent: "c")
        if let validator = target as? NSMenuItemValidation { return validator.validateMenuItem(copy) }
        return (target as? NSUserInterfaceValidations)?.validateUserInterfaceItem(copy) == true
    }

    func preview(_ item: Entry, store: History) {
        // Space on the item already shown closes it; another item replaces it, like Finder's Quick Look.
        if let shown = review?.item {
            closePreview()
            if shown.id == item.id { return }
        }
        let frame = FloatingPanel.screen
        let size = CGSize(width: min(frame.width - 50, 800), height: min(frame.height - 50, 560))
        if item.kind == .recording { previewPlayer = AVPlayer(url: store.url(item)) }
        let view = VStack(alignment: .leading) {
            HStack {
                Text(item.kind == .link ? (item.webURL?.host ?? item.kind.title) : item.title).bold().lineLimit(1)
                Spacer()
                Symbol("xmark", L("Close", "关闭")) { [weak self] in self?.closePreview() }
            }
            if let player = previewPlayer { VideoPlayer(player: player) }
            else if item.kind == .link {
                EntryPreview(item: item, store: store, layout: .full)
                WebActions(item: item, previews: store.linkPreviews, inline: true)
                Text(item.previewAddress).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                    .font(Ink.detailFont).foregroundStyle(Ink.muted)
            }
            else if item.kind.isPicture || item.kind == .color { EntryPreview(item: item, store: store, layout: .full) }
            else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if !item.original.isEmpty { Text(item.original).foregroundStyle(.secondary) }
                        Text(item.text).font(item.kind == .code ? Ink.codeFont : Ink.bodyFont).lineSpacing(4)
                    }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }
                if item.kind == .file {
                    Button(L("Reveal in Finder", "在访达中显示")) { [weak self] in
                        self?.revealFiles(item, store: store)
                    }
                }
            }
        }.padding().frame(width: size.width, height: size.height).background(Ink.base)
        let panel = FloatingPanel(view, size: size)
        panel.setFrameOrigin(CGPoint(x: frame.midX - size.width/2, y: frame.midY - size.height/2))
        panel.isMovableByWindowBackground = true
        review = (panel, item)
        panel.makeKeyAndOrderFront(nil)
    }

    func revealFiles(_ item: Entry, store: History,
                     select: ([URL]) -> Void = { NSWorkspace.shared.activateFileViewerSelecting($0) }) {
        // Recheck at click time. A path can contain newlines, and the displayed
        // title is truncated. Use the stored paths only to detect a partial manifest.
        guard item.kind == .file, let files = ClipboardValue.files(at: store.url(item)),
              files.map(\.path).joined(separator: "\n") == item.text else {
            notify(L("Some files are unavailable. Nothing was opened in Finder.",
                     "部分文件不可用，未在访达中打开。"))
            return
        }
        select(files)
    }

    var notificationHandler: ((String) -> Void)?

    static let toastFont = NSFont.systemFont(ofSize: 13)
    static let toastPadding = CGSize(width: 18, height: 12)

    /// The toast hugs its text and wraps after about 400 points.
    static func toastSize(_ text: String) -> CGSize {
        let bounds = (text as NSString).boundingRect(
            with: CGSize(width: 400, height: 2000), options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: toastFont])
        // SwiftUI can break a line a little earlier than AppKit measures.
        return CGSize(width: max(120, ceil(bounds.width) + 4 + toastPadding.width * 2),
                      height: ceil(bounds.height) + 2 + toastPadding.height * 2)
    }

    func notify(_ text: String) {
        if let notificationHandler { notificationHandler(text); return }
        toast?.orderOut(nil)
        let frame = FloatingPanel.screen
        let size = Self.toastSize(text)
        let view = Text(text).font(Font(Self.toastFont)).multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Self.toastPadding.width).padding(.vertical, Self.toastPadding.height)
            .frame(width: size.width, height: size.height).foregroundStyle(Ink.text).background(Ink.card)
            .accessibilityHidden(true)
        let panel = FloatingPanel(view, size: size, interactive: false, radius: 12)
        panel.setFrameOrigin(CGPoint(x: frame.midX - size.width / 2, y: frame.maxY - 22 - size.height))
        panel.orderFrontRegardless()
        toast = panel
        // The panel never takes focus. Read the message to VoiceOver directly.
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue
        ])
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak panel] in panel?.orderOut(nil) }
    }

    func hideQuick() {
        quick?.orderOut(nil)
        quick = nil
        quickItem = nil
    }

    func quickActions(_ item: Entry, model: Browser, copied: Bool = false) {
        hideQuick()
        let size = QuickActions.size
        let frame = FloatingPanel.screen
        let panel = FloatingPanel(QuickActions(model: model, item: item, shortcut: shortcutLabel(.shelf),
                                               shortcuts: shortcutLabel, copy: copyQuick, save: saveQuick,
                                               copied: copied,
                                               close: { [weak self] in
                                                   // A newer capture may have replaced this panel meanwhile.
                                                   if self?.quickItem?.id == item.id { self?.hideQuick() }
                                               }),
                                  size: size, interactive: false, radius: 13)
        panel.setFrameOrigin(CGPoint(x: frame.minX + 32, y: frame.minY + 32))
        panel.orderFrontRegardless()
        quick = panel
        quickItem = item
        expireQuick(panel, after: 7)
    }

    private func expireQuick(_ panel: FloatingPanel, after seconds: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self, weak panel] in
            guard let self, let panel, panel === self.quick else { return }
            if panel.frame.contains(NSEvent.mouseLocation) { self.expireQuick(panel, after: 2) }
            else { self.hideQuick() }
        }
    }

    func pin(_ item: Entry, store: History) {
        guard let image = NSImage(contentsOf: store.url(item)) else { return }
        let frame = FloatingPanel.screen
        let ratio = min(1, frame.width * 0.6 / image.size.width, frame.height * 0.7 / image.size.height)
        let size = CGSize(width: max(300, image.size.width * ratio + 18), height: image.size.height * ratio + 44)
        let state = PinState()
        // A click makes the pin key without activating Stash, so Esc and ⌘W can close it.
        let panel = FloatingPanel(PinView(title: item.title, image: image, state: state) { [weak self] value, through in
            self?.pins[item.id]?.alphaValue = value
            self?.pins[item.id]?.ignoresMouseEvents = through
        } close: { [weak self] in self?.closePin(item.id) }, size: size, radius: 12)
        panel.isMovableByWindowBackground = true
        panel.setFrameOrigin(CGPoint(x: frame.midX - size.width/2, y: frame.midY - size.height/2))
        setPin(panel, for: item.id, state: state)
        watchPinModifiers()
        panel.orderFrontRegardless()
        // Key straight away, so the Esc and ⌘W its close button promises work before any click.
        panel.makeKey()
    }

    func setPin(_ panel: FloatingPanel, for id: UUID, state: PinState = PinState()) {
        unpin(id)
        pins[id] = panel
        pinStates[id] = state
    }

    func discard(_ ids: Set<UUID>) {
        if let id = review?.item.id, ids.contains(id) { closePreview() }
        if let id = quickItem?.id, ids.contains(id) { hideQuick() }
        for id in pins.keys.filter({ ids.contains($0) }) { unpin(id) }
    }

    var keyPin: UUID? { pins.first { $0.value.isKeyWindow }?.key }

    func unpin(_ id: UUID) {
        pinStates.removeValue(forKey: id)
        pins.removeValue(forKey: id)?.orderOut(nil)
        if pins.isEmpty, let pinModifiers { NSEvent.removeMonitor(pinModifiers); self.pinModifiers = nil }
    }

    private var pinModifiers: Any?

    /// The user closed a pin. The capture itself stays.
    func closePin(_ id: UUID) {
        unpin(id)
        notify(L("Pin closed · still on your Shelf", "已关闭悬浮图 · 仍在 Shelf 中"))
    }

    /// Holding ⌘ makes click-through pins clickable again, so their own controls
    /// can turn click-through off or close them.
    private func watchPinModifiers() {
        guard pinModifiers == nil else { return }
        pinModifiers = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                let held = event.modifierFlags.contains(.command)
                for (id, panel) in self.pins where self.pinStates[id]?.through == true {
                    panel.ignoresMouseEvents = !held
                }
            }
        }
    }
    func restorePins() {
        for panel in pins.values { panel.ignoresMouseEvents = false }
        for state in pinStates.values { state.through = false }
    }
}

/// Shared with Panels so the menu bar can turn click-through off again.
final class PinState: ObservableObject {
    @Published var through = false
}

struct PinView: View {
    let title: String
    let image: NSImage
    let update: (Double, Bool) -> Void
    let close: () -> Void
    @ObservedObject var state: PinState
    @Local var opacity = 1.0
    @Local private var adjusting = false

    init(title: String, image: NSImage, state: PinState = PinState(),
         update: @escaping (Double, Bool) -> Void, close: @escaping () -> Void) {
        self.title = title
        self.image = image
        self.state = state
        self.update = update
        self.close = close
    }

    private func clickThrough(_ on: Bool) {
        state.through = on
        update(opacity, on)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: state.through ? "cursorarrow.rays" : "pin").foregroundStyle(Ink.accent)
                if adjusting && !state.through {
                    Slider(value: $opacity, in: 0.15...1).controlSize(.small).tint(Ink.accent)
                        .accessibilityLabel(L("Opacity", "透明度"))
                        .onChange(of: opacity) { _, value in update(value, false) }
                } else if state.through {
                    Text(L("Click-through · restore from the menu bar", "点击穿透 · 可从菜单栏恢复")).lineLimit(1)
                        .truncationMode(.tail).foregroundStyle(Ink.accent)
                } else {
                    Text(L("Pinned · ", "已固定 · ") + title).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
                Button { adjusting.toggle() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "circle.lefthalf.filled")
                        Text(opacity, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                    }.frame(height: 28).contentShape(Rectangle())
                }.help(L("Opacity", "透明度")).accessibilityLabel(L("Opacity", "透明度"))
                    .accessibilityValue(opacity.formatted(.percent))
                Symbol("cursorarrow.rays", L("Click through · restore from menu bar", "点击穿透 · 从菜单栏恢复")) { clickThrough(true) }
                Symbol("xmark", L("Close", "关闭"), shortcut: "Esc", close)
            }.font(Ink.detailFont).padding(.leading, 12).padding(.trailing, 6).frame(height: 35)
            Image(nsImage: image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 8))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 9).padding(.bottom, 9)
        }.buttonStyle(.plain).foregroundStyle(Ink.text)
            .background(Ink.base, in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                // Clicks pass to the app below. Mark the pin so it does not look stuck.
                if state.through {
                    RoundedRectangle(cornerRadius: 12).strokeBorder(Ink.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                } else {
                    RoundedRectangle(cornerRadius: 12).strokeBorder(Ink.line)
                }
            }
            .contextMenu {
                Toggle(L("Click through", "点击穿透"), isOn: Binding(get: { state.through }, set: clickThrough))
                Button(L("Close", "关闭"), action: close)
            }
            .accessibilityAction(named: Text(L("Close", "关闭")), close)
    }
}

struct QuickActions: View {
    static let size = CGSize(width: 300, height: 220)
    @ObservedObject var model: Browser
    let item: Entry
    var shortcut: String?
    var shortcuts: (Action) -> String? = { _ in nil }
    var copy: ((Entry) -> Bool)?
    var save: ((Entry) -> Void)?
    var copied = false
    var close: () -> Void
    @Local var hovering = false
    @Local var selected: ItemAction?
    @Local var copiedHere = false
    private var isCopied: Bool { copied || copiedHere }

    private func perform(_ command: ItemAction) {
        if command == .save, let save { close(); save(item); return }
        guard command == .copy, let copy else { close(); model.act(command, item); return }
        let copied = isCopied
        guard !copied else { return }
        // Fall back to the regular command, which explains a failure.
        guard copy(item) else { close(); model.act(.copy, item); return }
        // Confirm in place, then get out of the way.
        copiedHere = true
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: L("Copied", "已复制"), .priority: NSAccessibilityPriorityLevel.high.rawValue
        ])
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { close() }
    }

    /// Only shortcuts that work while this panel is showing.
    private func help(_ label: String, _ command: ItemAction) -> String {
        switch command {
        case .edit: Symbol.help(label, shortcuts(.edit))
        case .pin: Symbol.help(label, shortcuts(.pin))
        default: label
        }
    }

    private func action(_ icon: String, _ label: String, _ command: ItemAction) -> some View {
        let active = selected == command
        let done = command == .copy && isCopied
        return Button { perform(command) } label: {
            Image(systemName: done ? "checkmark" : icon).font(.system(size: 15, weight: done ? .bold : .regular))
                .foregroundStyle(done ? Ink.success : active ? Ink.accent : Ink.text)
                .frame(maxWidth: .infinity).frame(height: 32).contentShape(Rectangle())
                .background(active ? Ink.selected : Color.clear, in: RoundedRectangle(cornerRadius: 7))
        }.accessibilityLabel(done ? L("Copied", "已复制") : label).help(help(label, command))
            .onHover { inside in
                if inside { selected = command }
                else if selected == command { selected = nil }
            }
    }

    var body: some View {
        VStack(spacing: 6) {
            EntryPreview(item: item, store: model.store, layout: .grid)
                .frame(width: 282, height: 140).clipShape(RoundedRectangle(cornerRadius: 8))
                .onDrag { model.provider(item) }
                .overlay(alignment: .topTrailing) {
                    if hovering {
                        Button(action: close) {
                            Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white).frame(width: 28, height: 28).background(.black.opacity(0.68), in: Circle())
                        }.padding(5).accessibilityLabel(L("Close", "关闭"))
                    }
                }
            HStack(spacing: 2) {
                action("square.on.square", L("Copy", "复制"), .copy)
                action("arrow.down.to.line", L("Save", "保存"), .save)
                action("pencil", Action.edit.label, .edit)
                action(Action.pin.icon, Action.pin.label, .pin)
                action(Action.text.icon, Action.text.label, .ocr)
                action(Action.translate.icon, Action.translate.label, .translate)
            }
            HStack(spacing: 7) {
                if isCopied { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Ink.success) }
                else { Circle().fill(Ink.success).frame(width: 7) }
                Text(isCopied ? L("Copied · on your Shelf", "已复制 · 已在 Shelf 中")
                     : L("On your Shelf · drag into any app", "已加入 Shelf · 可直接拖出")).lineLimit(1)
                Spacer(minLength: 0)
                if let shortcut { Text(shortcut).foregroundStyle(Ink.muted) }
            }.font(Ink.detailFont).frame(height: 18).padding(.horizontal, 6)
        }.buttonStyle(.plain).foregroundStyle(Ink.text)
            .padding(.horizontal, 9)
            .frame(width: Self.size.width, height: Self.size.height)
            .background(Ink.base, in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Ink.overlay.opacity(0.09)))
            .onHover { hovering = $0 }
            .accessibilityAction(named: Text(L("Close", "关闭")), close)
    }
}

@MainActor
final class StatusChoices: ObservableObject {
    static let captureActions: [Action] = [.region, .window, .display, .scroll, .record, .text]
    static let translationAndShelf: [Action] = [.selection, .translate, .input, .shelf]

    enum Command: Hashable {
        case action(Action), recent(UUID), restore, update, quit

        var icon: String? {
            switch self {
            case .action(let action): action.icon
            case .restore: "cursorarrow.rays"
            case .update: "arrow.down.circle"
            case .quit: "power"
            case .recent: nil
            }
        }
    }
    let recent: [Entry]
    let transfer: TransferMode
    let queueHeadDeleted: Bool
    let paused: Bool
    let skip: Bool
    let main: [Command]
    let history: [Command]
    let footer: [Command]
    let updateTitle: String?
    var shortcuts = [Action: Shortcut]()
    var choose: (Command) -> Void = { _ in }
    @Published var highlight: Command?

    init(recent: [Entry], paused: Bool, skip: Bool, history: Bool, pins: Bool, queued: Bool,
         transfer: TransferMode = .paste, queueHeadDeleted: Bool = false, updateTitle: String? = nil) {
        self.updateTitle = updateTitle
        footer = [.action(.library), .action(.settings)] + (updateTitle == nil ? [] : [.update]) + [.quit]
        self.queueHeadDeleted = queueHeadDeleted
        self.transfer = transfer
        self.recent = Array(recent.prefix(4))
        self.paused = paused
        self.skip = skip
        main = (Self.captureActions + Self.translationAndShelf).map(Command.action)
            + (queued ? [.action(.pasteNext)] : [])
        self.history = (history ? [.action(.pause), .action(.skip)] : []) + (pins ? [.restore] : [])
    }

    func title(_ choice: Command) -> String {
        switch choice {
        case .action(.text): L("Grab text (OCR)", "屏幕取字 (OCR)")
        case .action(.pause): L("Pause clipboard history", "暂停记录剪贴板")
        case .action(.pasteNext): transfer.title(queued: true, deleted: queueHeadDeleted)
        case .action(.library): Action.library.label + "…"
        case .action(let action): action.label
        case .restore: L("Restore pinned controls", "恢复悬浮窗口操作")
        case .update: updateTitle ?? L("Check for updates…", "检查更新…")
        case .quit: L("Quit Stash", "退出 Stash")
        case .recent: ""
        }
    }

    /// Pause and Ignore next copy are switches, shown with a checkmark.
    func isOn(_ choice: Command) -> Bool? {
        switch choice {
        case .action(.pause): paused
        case .action(.skip): skip
        default: nil
        }
    }

    func key(_ event: NSEvent) -> Bool {
        let code = event.keyCode
        if let pressed = Shortcut(event: event), let pair = shortcuts.first(where: {
            $0.value.code == pressed.code && $0.value.modifiers == pressed.modifiers
        }) {
            if !event.isARepeat { choose(.action(pair.key)) }
            return true
        }
        let modifiers = event.modifierFlags.intersection([.control, .option, .shift, .command])
        if modifiers == .command {
            if let n = Int(event.charactersIgnoringModifiers ?? ""), (1...4).contains(n), n <= recent.count {
                if !event.isARepeat { choose(.recent(recent[n - 1].id)) }
            } else if code == 43 { choose(.action(.settings)) }
            else if code == 12 { choose(.quit) }
            else { return false }
            return true
        }
        let tiles = recent.map { Command.recent($0.id) }
        let commands = main + tiles + history + footer
        switch code {
        case 36, 49, 76:
            guard modifiers.isEmpty else { return false }
            if !event.isARepeat, let highlight { choose(highlight) }
        case 48, 123...126:
            guard modifiers.isEmpty || (code == 48 && modifiers == .shift) else { return false }
            let forward = code == 124 || code == 125 || (code == 48 && !event.modifierFlags.contains(.shift))
            if let highlight, var index = commands.firstIndex(of: highlight) {
                if case .recent = highlight, code == 125 { index = main.count + tiles.count - 1 }
                if case .recent = highlight, code == 126 { index = main.count }
                self.highlight = commands[(index + commands.count + (forward ? 1 : -1)) % commands.count]
            } else { highlight = forward ? commands.first : commands.last }
        default: return false
        }
        return true
    }
}

@MainActor
final class StatusPopup {
    private var window: FloatingPanel?
    private var choices: StatusChoices?
    private var global: Any?
    private var local: Any?
    private var observers = [NSObjectProtocol]()
    private weak var button: NSStatusBarButton?
    var showing: Bool { window?.isVisible == true }

    func present(_ choices: StatusChoices, store: History, button: NSStatusBarButton) {
        dismiss()
        guard let parent = button.window else { return }
        let anchor = parent.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = parent.screen?.visibleFrame ?? FloatingPanel.screen
        let ceiling = min(anchor.minY, screen.maxY)
        let view = StatusSheet(choices: choices, store: store, availableHeight: max(1, ceiling - screen.minY - 10))
        let size = view.size
        let panel = FloatingPanel(view, size: size, radius: 12)
        panel.level = .popUpMenu
        let x = max(screen.minX + 5, min(screen.maxX - size.width - 5, anchor.midX - size.width / 2))
        panel.setFrameOrigin(CGPoint(x: x, y: max(screen.minY, ceiling - size.height - 5)))
        self.choices = choices
        self.button = button
        window = panel
        button.highlight(true)
        panel.makeKeyAndOrderFront(nil)
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        global = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in self?.dismiss() }
        local = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
            if let self, event.window !== self.window, event.window !== self.button?.window { self.dismiss() }
            return event
        }
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification] {
            observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) {
                [weak self] _ in MainActor.assumeIsolated { self?.dismiss() }
            })
        }
    }

    func key(_ event: NSEvent) -> Bool {
        if event.keyCode == 53 { dismiss(); return true }
        return choices?.key(event) ?? false
    }

    func dismiss() {
        if let global { NSEvent.removeMonitor(global) }
        if let local { NSEvent.removeMonitor(local) }
        for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        button?.highlight(false)
        button = nil
        global = nil
        local = nil
        observers.removeAll()
        window?.orderOut(nil)
        window = nil
        choices = nil
    }
}

struct StatusSheet: View {
    @ObservedObject var choices: StatusChoices
    let store: History
    private let images: [UUID: NSImage]
    let rowHeight: CGFloat
    let size: CGSize
    let scrolls: Bool

    init(choices: StatusChoices, store: History, availableHeight: CGFloat = .infinity) {
        self.choices = choices
        self.store = store
        let rows = CGFloat(choices.main.count + choices.history.count + choices.footer.count)
        let fixed: CGFloat = 27 + (choices.recent.isEmpty ? 0 : 92) + (choices.history.isEmpty ? 0 : 13)
        rowHeight = max(26, min(30, floor((availableHeight - fixed) / rows)))
        let ideal = rows * rowHeight + fixed
        size = CGSize(width: 320, height: min(ideal, availableHeight))
        scrolls = ideal > availableHeight
        var thumbnails = [UUID: NSImage]()
        for entry in choices.recent where entry.kind.isPicture || entry.kind == .recording {
            thumbnails[entry.id] = store.thumbnail(for: entry)
        }
        images = thumbnails
    }

    private var divider: some View {
        Rectangle().fill(Ink.line).frame(height: 1).padding(.vertical, 6).padding(.horizontal, 4)
    }

    private func hover(_ command: StatusChoices.Command, _ entered: Bool) {
        if entered { choices.highlight = command }
        else if choices.highlight == command { choices.highlight = nil }
    }

    @ViewBuilder private func row(_ command: StatusChoices.Command) -> some View {
        let action: Action? = { if case .action(let value) = command { return value }; return nil }()
        let selected = choices.highlight == command
        let on = choices.isOn(command)
        Button { choices.choose(command) } label: {
            HStack(spacing: 8) {
                if let icon = command.icon {
                    Image(systemName: icon).font(.system(size: 14)).frame(width: 18, height: 18)
                        .foregroundStyle(Ink.text.opacity(0.88)).accessibilityHidden(true)
                }
                HStack(spacing: 4) {
                    Text(choices.title(command)).font(Ink.controlFont).foregroundStyle(Ink.text).lineLimit(1)
                    if on == true {
                        Image(systemName: "checkmark").font(Ink.detailFont.bold()).foregroundStyle(Ink.accent)
                            .accessibilityHidden(true)
                    }
                }
                Spacer(minLength: 0)
                Group {
                    if command == .action(.pause) && choices.paused {
                        Text(L("until resumed", "直到恢复"))
                    } else if command == .quit {
                        Text("⌘Q")
                    } else if let action, let shortcut = choices.shortcuts[action]?.label ?? (action == .settings ? "⌘," : nil) {
                        Text(shortcut)
                    }
                }.font(Ink.detailFont).foregroundStyle(Ink.muted).fixedSize()
            }.padding(.horizontal, 8).frame(height: rowHeight)
                .background(selected ? Ink.selected : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .accessibilityLabel(choices.title(command))
        .accessibilityAddTraits(on == nil ? [] : .isToggle)
        .accessibilityValue(on.map { $0 ? L("On", "开") : L("Off", "关") } ?? "")
        .stashSelection(selected)
        .onHover { hover(command, $0) }
        .id(command)
    }

    private func tile(_ entry: Entry) -> some View {
        let command = StatusChoices.Command.recent(entry.id)
        let selected = choices.highlight == command
        return Button { choices.choose(command) } label: {
            Group {
                if let image = images[entry.id] {
                    Image(nsImage: image).resizable().scaledToFit().frame(width: 68, height: 52)
                        .background(Ink.canvas)
                        .overlay {
                            if entry.kind == .recording { Image(systemName: "play.fill").foregroundStyle(.white).shadow(radius: 3) }
                        }
                } else if entry.kind == .link {
                    WebPreview(item: entry, layout: .thumbnail, previews: store.linkPreviews)
                } else if entry.kind == .color {
                    EntryPreview(item: entry, store: store).color
                } else {
                    Text(String(entry.displayTitle.prefix(70)))
                        .lineLimit(4).multilineTextAlignment(.leading)
                        .font(.system(size: 9.5, design: entry.kind == .code ? .monospaced : .default))
                        .foregroundStyle(entry.kind == .code ? Ink.muted : Ink.text)
                        .padding(6).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .background(entry.kind == .code ? Ink.canvas : Ink.hover)
                }
            }.frame(width: 68, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(selected ? Ink.accent : .clear, lineWidth: Ink.focusWidth))
        }.onHover { hover(command, $0) }
            .help(entry.displayTitle).accessibilityLabel(choices.transfer.title() + " " + entry.displayTitle)
            .stashSelection(selected)
            .id(command)
    }

    private var commands: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(choices.main, id: \.self) { row($0) }
            if !choices.recent.isEmpty {
                divider
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("Recent", "最近使用")).font(Ink.metaFont.weight(.semibold))
                        .foregroundStyle(Ink.muted)
                    HStack(spacing: 6) { ForEach(choices.recent) { tile($0) } }
                }.padding(.leading, 7).frame(height: 79)
            }
            if !choices.history.isEmpty {
                divider
                ForEach(choices.history, id: \.self) { row($0) }
            }
            divider
            ForEach(choices.footer, id: \.self) { row($0) }
        }.buttonStyle(.plain)
    }

    var body: some View {
        Group {
            if scrolls {
                ScrollViewReader { reader in
                    ScrollView { commands }
                        .onChange(of: choices.highlight) { _, command in
                            if let command { reader.scrollTo(command) }
                        }
                }
            } else { commands }
        }.padding(7)
            .frame(width: size.width, height: size.height)
            .background(Ink.base, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Ink.overlay.opacity(0.10)))
    }
}
