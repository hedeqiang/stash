import SwiftUI
import AVKit

@MainActor
class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }

    init<V: View>(_ view: V, size: CGSize, interactive: Bool = true) {
        super.init(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        isReleasedWhenClosed = false
        level = .floating
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        hasShadow = true
        becomesKeyOnlyIfNeeded = !interactive
        let host = NSHostingView(rootView: view.clipShape(RoundedRectangle(cornerRadius: 16)))
        host.sizingOptions = []
        contentView = host
        appearance = NSAppearance(named: .darkAqua)
    }

    static var screen: CGRect {
        (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 1280, height: 720)
    }
}

@MainActor
final class Panels {
    private var shelf: FloatingPanel?
    private var review: FloatingPanel?
    private var toast: FloatingPanel?
    private var quick: FloatingPanel?
    private var previewPlayer: AVPlayer?
    private var monitor: Any?
    private var pins = [UUID: FloatingPanel]()
    var hasPins: Bool { !pins.isEmpty }
    var showing: Bool { shelf?.isVisible == true }
    var showingPreview: Bool { review?.isVisible == true }
    var key: Bool { shelf?.isKeyWindow == true || review?.isKeyWindow == true }
    var searching: Bool { shelf?.firstResponder is NSTextView }
    var quickChanged: ((Bool) -> Void)?
    var quickItem: Entry? { didSet { quickChanged?(quickItem != nil) } }

    func show(_ model: Browser) {
        if showing { dismiss(); return }
        let screen = FloatingPanel.screen
        if shelf == nil { shelf = FloatingPanel(Shelf(model: model), size: CGSize(width: screen.width, height: 440)) }
        guard let shelf else { return }
        let top = UserDefaults.standard.bool(forKey: "shelfTop")
        let height = min(screen.height, 440)
        let target = CGRect(x: screen.minX, y: top ? screen.maxY - height : screen.minY, width: screen.width, height: height)
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        shelf.setFrame(animate ? target.offsetBy(dx: 0, dy: top ? 34 : -34) : target, display: false)
        shelf.alphaValue = animate ? 0.3 : 1
        shelf.makeKeyAndOrderFront(nil)
        shelf.makeFirstResponder(nil)
        if animate {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.115
                shelf.animator().setFrame(target, display: true)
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
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        closePreview()
        shelf?.orderOut(nil)
    }

    func closePreview() {
        previewPlayer?.pause()
        previewPlayer = nil
        review?.orderOut(nil)
        review = nil
        if showing { shelf?.makeKey() }
    }

    func preview(_ item: Entry, store: History) {
        if review != nil { closePreview(); return }
        let frame = FloatingPanel.screen
        let size = CGSize(width: min(frame.width - 50, 800), height: min(frame.height - 50, 560))
        if item.kind == .recording { previewPlayer = AVPlayer(url: store.url(item)) }
        let view = VStack(alignment: .leading) {
            HStack {
                Text(item.title).bold().lineLimit(1)
                Spacer()
                Symbol("xmark", L("Close", "关闭")) { [weak self] in self?.closePreview() }
            }
            if let player = previewPlayer { VideoPlayer(player: player) }
            else if item.kind.isPicture || item.kind == .color { EntryPreview(item: item, store: store, full: true) }
            else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if !item.original.isEmpty { Text(item.original).foregroundStyle(.secondary) }
                        Text(item.text).font(item.kind == .code ? .body.monospaced() : .body)
                    }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }
                if item.kind == .file { Button(L("Reveal in Finder", "在访达中显示")) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.title)]) } }
            }
        }.padding().frame(width: size.width, height: size.height).background(Ink.base)
        let panel = FloatingPanel(view, size: size)
        panel.setFrameOrigin(CGPoint(x: frame.midX - size.width/2, y: frame.midY - size.height/2))
        panel.isMovableByWindowBackground = true
        panel.makeKeyAndOrderFront(nil)
        review = panel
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
        let size = CGSize(width: 315, height: 232)
        let frame = FloatingPanel.screen
        let panel = FloatingPanel(QuickActions(model: model, item: item, close: { [weak self] in self?.hideQuick() }), size: size, interactive: false)
        panel.setFrameOrigin(CGPoint(x: frame.minX + 28, y: frame.minY + 28))
        panel.orderFrontRegardless()
        quick = panel
        quickItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 7) { [weak self, weak panel] in
            guard let self, let panel, panel === self.quick else { return }
            self.hideQuick()
        }
    }

    func pin(_ item: Entry, store: History) {
        guard let image = NSImage(contentsOf: store.url(item)) else { return }
        unpin(item.id)
        let frame = FloatingPanel.screen
        let ratio = min(1, frame.width * 0.6 / image.size.width, frame.height * 0.7 / image.size.height)
        let size = CGSize(width: max(300, image.size.width * ratio + 16), height: image.size.height * ratio + 56)
        let panel = FloatingPanel(PinView(title: item.title, image: image) { [weak self] value, through in
            self?.pins[item.id]?.alphaValue = value
            self?.pins[item.id]?.ignoresMouseEvents = through
        } close: { [weak self] in self?.unpin(item.id) }, size: size, interactive: false)
        panel.isMovableByWindowBackground = true
        panel.setFrameOrigin(CGPoint(x: frame.midX - size.width/2, y: frame.midY - size.height/2))
        panel.orderFrontRegardless()
        pins[item.id] = panel
    }
    func unpin(_ id: UUID) { pins.removeValue(forKey: id)?.orderOut(nil) }
    func restorePins() { for panel in pins.values { panel.ignoresMouseEvents = false } }
}

struct PinView: View {
    let title: String
    let image: NSImage
    let update: (Double, Bool) -> Void
    let close: () -> Void
    @Local var opacity = 1.0
    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Image(systemName: "pin.fill").foregroundStyle(Ink.orange)
                Text(title).lineLimit(1)
                Spacer()
                Slider(value: $opacity, in: 0.15...1).frame(width: 76).accessibilityLabel(L("Opacity", "透明度"))
                    .onChange(of: opacity) { _, v in update(v, false) }
                Text(opacity, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                Symbol("cursorarrow.rays", L("Click through · restore from menu bar", "点击穿透 · 从菜单栏恢复")) { update(opacity, true) }
                Symbol("xmark", L("Close", "关闭"), close)
            }.font(.caption)
            Image(nsImage: image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 8))
        }.padding(8).frame(maxWidth: .infinity, maxHeight: .infinity).background(Ink.base)
    }
}

struct QuickActions: View {
    @ObservedObject var model: Browser
    let item: Entry
    var close: () -> Void
    var body: some View {
        VStack(spacing: 8) {
            EntryPreview(item: item, store: model.store).onDrag { model.provider(item) }
            HStack(spacing: 12) {
                Symbol("square.on.square", L("Copy", "复制")) { run(.copy) }
                Symbol("arrow.down.to.line", L("Save", "保存")) { run(.save) }
                Symbol("pencil", Action.edit.label) { run(.edit) }
                Symbol("pin", Action.pin.label) { run(.pin) }
                Symbol("text.viewfinder", Action.text.label) { run(.ocr) }
                Symbol("character.bubble", Action.translate.label) { run(.translate) }
                Symbol("xmark", L("Close", "关闭"), close)
            }
            HStack {
                Circle().fill(.green).frame(width: 7)
                Text(L("On your Shelf · drag into any app", "已加入 Shelf · 可直接拖出"))
                Spacer()
                Text("⇧⌘V")
            }.font(.caption).foregroundStyle(.secondary)
        }.padding(11).background(Ink.base)
    }
    private func run(_ action: ItemAction) { close(); model.act(action, item) }
}
