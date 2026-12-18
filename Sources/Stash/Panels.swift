import SwiftUI
import AVKit

@MainActor
class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }

    init<V: View>(_ view: V, size: CGSize, interactive: Bool = true, radius: CGFloat = 16) {
        super.init(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        isReleasedWhenClosed = false
        level = .floating
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        hasShadow = true
        becomesKeyOnlyIfNeeded = !interactive
        let host = NSHostingView(rootView: view.clipShape(RoundedRectangle(cornerRadius: radius)))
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
            let height = min(screen.height, 440)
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
    private(set) var pins = [UUID: FloatingPanel]()
    var hasPins: Bool { !pins.isEmpty }
    var showing: Bool { shelf?.isVisible == true }
    var showingPreview: Bool { review?.window.isVisible == true }
    var key: Bool { shelf?.isKeyWindow == true || review?.window.isKeyWindow == true }
    var searchEditor: NSTextView? { shelf?.firstResponder as? NSTextView }
    var quickChanged: ((Bool) -> Void)?
    var quickItem: Entry? { didSet { quickChanged?(quickItem != nil) } }

    // Lay out the actual Shelf once, without ordering a window, attaching
    // a global event monitor or visiting links while the window is hidden.
    @discardableResult
    func prepareShelf(_ model: Browser, width: CGFloat) -> FloatingPanel {
        if let shelf { return shelf }
        let panel = FloatingPanel(Shelf(model: model), size: CGSize(width: width, height: 440))
        shelf = panel
        panel.contentView?.layoutSubtreeIfNeeded()
        return panel
    }

    func show(_ model: Browser) {
        statusMenu.dismiss()
        if showing { dismiss(); return }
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
                context.duration = 0.115
                shelf.animator().setFrame(placement.target, display: true)
                shelf.animator().alphaValue = 1
            }
        }
        if monitor == nil {
            monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                if model.editingBoard == nil { self?.dismiss() }
            }
        }
    }
    func dismiss() {
        statusMenu.dismiss()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        closePreview()
        shelf?.orderOut(nil)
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
        if review != nil { closePreview(); return }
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
                EntryPreview(item: item, store: store, full: true)
                WebActions(item: item, previews: store.linkPreviews, inline: true)
                Text(item.previewAddress).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                    .font(.system(size: 12)).foregroundStyle(Ink.muted)
            }
            else if item.kind.isPicture || item.kind == .color { EntryPreview(item: item, store: store, full: true) }
            else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if !item.original.isEmpty { Text(item.original).foregroundStyle(.secondary) }
                        Text(item.text).font(item.kind == .code ? .body.monospaced() : .body)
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
    func notify(_ text: String) {
        if let notificationHandler { notificationHandler(text); return }
        toast?.orderOut(nil)
        let frame = FloatingPanel.screen
        let panel = FloatingPanel(Text(text).font(.body).lineLimit(4).padding().frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Ink.card), size: CGSize(width: 410, height: 94), interactive: false)
        panel.setFrameOrigin(CGPoint(x: frame.midX - 205, y: frame.maxY - 116))
        panel.orderFrontRegardless()
        toast = panel
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak panel] in panel?.orderOut(nil) }
    }

    func hideQuick() {
        quick?.orderOut(nil)
        quick = nil
        quickItem = nil
    }

    func quickActions(_ item: Entry, model: Browser) {
        hideQuick()
        let size = QuickActions.size
        let frame = FloatingPanel.screen
        let panel = FloatingPanel(QuickActions(model: model, item: item, shortcut: shortcutLabel(.shelf),
                                               close: { [weak self] in self?.hideQuick() }),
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
        let panel = FloatingPanel(PinView(title: item.title, image: image) { [weak self] value, through in
            self?.pins[item.id]?.alphaValue = value
            self?.pins[item.id]?.ignoresMouseEvents = through
        } close: { [weak self] in self?.unpin(item.id) }, size: size, interactive: false, radius: 12)
        panel.isMovableByWindowBackground = true
        panel.setFrameOrigin(CGPoint(x: frame.midX - size.width/2, y: frame.midY - size.height/2))
        setPin(panel, for: item.id)
        panel.orderFrontRegardless()
    }

    func setPin(_ panel: FloatingPanel, for id: UUID) {
        unpin(id)
        pins[id] = panel
    }

    func discard(_ ids: Set<UUID>) {
        if let id = review?.item.id, ids.contains(id) { closePreview() }
        if let id = quickItem?.id, ids.contains(id) { hideQuick() }
        for id in pins.keys.filter({ ids.contains($0) }) { unpin(id) }
    }

    var keyPin: UUID? { pins.first { $0.value.isKeyWindow }?.key }

    func unpin(_ id: UUID) { pins.removeValue(forKey: id)?.orderOut(nil) }
    func restorePins() { for panel in pins.values { panel.ignoresMouseEvents = false } }
}

struct PinView: View {
    let title: String
    let image: NSImage
    let update: (Double, Bool) -> Void
    let close: () -> Void
    @Local var opacity = 1.0
    @Local private var adjusting = false

    init(title: String, image: NSImage, update: @escaping (Double, Bool) -> Void, close: @escaping () -> Void) {
        self.title = title
        self.image = image
        self.update = update
        self.close = close
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "pin").foregroundStyle(Ink.orange)
                if adjusting {
                    Slider(value: $opacity, in: 0.15...1).controlSize(.small).tint(Ink.orange)
                        .accessibilityLabel(L("Opacity", "透明度"))
                        .onChange(of: opacity) { _, value in update(value, false) }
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
                Symbol("cursorarrow.rays", L("Click through · restore from menu bar", "点击穿透 · 从菜单栏恢复")) { update(opacity, true) }
                Symbol("xmark", L("Close", "关闭"), close)
            }.font(.system(size: 12)).padding(.leading, 12).padding(.trailing, 6).frame(height: 35)
            Image(nsImage: image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 8))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 9).padding(.bottom, 9)
        }.buttonStyle(.plain).foregroundStyle(Ink.text)
            .background(Ink.base, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Ink.line))
    }
}

struct QuickActions: View {
    static let size = CGSize(width: 300, height: 220)
    @ObservedObject var model: Browser
    let item: Entry
    var shortcut: String?
    var close: () -> Void
    @Local var hovering = false
    @Local var selected = ItemAction.copy

    private func action(_ icon: String, _ label: String, _ command: ItemAction) -> some View {
        let active = selected == command
        return Button { close(); model.act(command, item) } label: {
            Image(systemName: icon).font(.system(size: 13, weight: .medium))
                .foregroundStyle(active ? Ink.orange : Ink.text)
                .frame(maxWidth: .infinity).frame(height: 32).contentShape(Rectangle())
                .background(active ? Ink.adaptive(0x35221B, 0xFFE9DB) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
        }.accessibilityLabel(label).help(label)
            .onHover { inside in
                if inside { selected = command }
                else if selected == command { selected = .copy }
            }
    }

    var body: some View {
        VStack(spacing: 6) {
            EntryPreview(item: item, store: model.store, compact: true)
                .frame(width: 282, height: 140).clipShape(RoundedRectangle(cornerRadius: 8))
                .onDrag { model.provider(item) }
                .overlay(alignment: .topTrailing) {
                    if hovering {
                        Button(action: close) {
                            Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white).frame(width: 23, height: 23).background(.black.opacity(0.68), in: Circle())
                        }.padding(5).accessibilityLabel(L("Close", "关闭"))
                    }
                }
            HStack(spacing: 2) {
                action("square.on.square", L("Copy", "复制"), .copy)
                action("arrow.down.to.line", L("Save", "保存"), .save)
                action("pencil", Action.edit.label, .edit)
                action("pin", Action.pin.label, .pin)
                action("text.alignleft", Action.text.label, .ocr)
                action("character.bubble", Action.translate.label, .translate)
            }
            HStack(spacing: 7) {
                Circle().fill(Ink.success).frame(width: 7)
                Text(L("On your Shelf · drag into any app", "已加入 Shelf · 可直接拖出")).lineLimit(1)
                Spacer(minLength: 0)
                if let shortcut { Text(shortcut).foregroundStyle(Ink.muted) }
            }.font(.system(size: 11.5)).frame(height: 18).padding(.horizontal, 6)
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
        case action(Action), recent(UUID), restore, quit
    }
    let recent: [Entry]
    let transfer: TransferMode
    let queueHeadDeleted: Bool
    let paused: Bool
    let skip: Bool
    let main: [Command]
    let history: [Command]
    let footer: [Command] = [.action(.library), .action(.settings), .quit]
    var shortcuts = [Action: Shortcut]()
    var choose: (Command) -> Void = { _ in }
    @Published var highlight: Command?

    init(recent: [Entry], paused: Bool, skip: Bool, history: Bool, pins: Bool, queued: Bool,
         transfer: TransferMode = .paste, queueHeadDeleted: Bool = false) {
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
        case .action(.pause): paused ? L("Resume clipboard history", "继续记录剪贴板") : L("Pause clipboard history", "暂停记录剪贴板")
        case .action(.pasteNext): transfer.title(queued: true, deleted: queueHeadDeleted)
        case .action(.library): Action.library.label + "…"
        case .action(let action): action.label
        case .restore: L("Restore pinned controls", "恢复悬浮窗口操作")
        case .quit: L("Quit Stash", "退出 Stash")
        case .recent: ""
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
            thumbnails[entry.id] = NSImage(contentsOf: store.url(entry, "thumb.png"))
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

    @ViewBuilder private func row(_ command: StatusChoices.Command, icons: Bool = false) -> some View {
        let action: Action? = { if case .action(let value) = command { return value }; return nil }()
        let selected = choices.highlight == command
        Button { choices.choose(command) } label: {
            HStack(spacing: 8) {
                Group {
                    if icons, let action {
                        if action == .text { Text("T").font(.system(size: 15, weight: .medium)) }
                        else { Image(systemName: action == .selection ? "character.bubble" : action.icon) }
                    } else if action == .skip && choices.skip { Image(systemName: "checkmark") }
                    else { Color.clear }
                }.frame(width: 18, height: 18).foregroundStyle(Ink.text.opacity(0.88))
                Text(choices.title(command)).font(.system(size: 13)).foregroundStyle(Ink.text)
                Spacer(minLength: 4)
                if let action, let shortcut = choices.shortcuts[action]?.label ?? (action == .settings ? "⌘," : nil) {
                    Text(shortcut).font(.system(size: 12)).foregroundStyle(Ink.muted).lineLimit(1)
                }
            }.padding(.horizontal, 8).frame(height: rowHeight)
                .background(selected ? Ink.selected : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .accessibilityLabel(choices.title(command))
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
                        .background(Ink.rgb(0xECEEF1))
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
                        .foregroundStyle(entry.kind == .code ? entry.kind.tint : Ink.text)
                        .padding(6).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .background(entry.kind == .code ? Ink.center : Ink.fill)
                }
            }.frame(width: 68, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(selected ? Ink.orange : .clear, lineWidth: 1.5))
        }.onHover { hover(command, $0) }
            .help(entry.displayTitle).accessibilityLabel(choices.transfer.title() + " " + entry.displayTitle)
            .stashSelection(selected)
            .id(command)
    }

    private var commands: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(choices.main, id: \.self) { row($0, icons: true) }
            if !choices.recent.isEmpty {
                divider
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("RECENT", "最近使用")).tracking(0.65).font(.system(size: 10.5, weight: .semibold))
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
            .background(Ink.adaptive(0x1A1B1F, 0xFFFFFF), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Ink.overlay.opacity(0.10)))
    }
}
