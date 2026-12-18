import ScreenCaptureKit
import SwiftUI

@MainActor
final class CapturePicker: ObservableObject {
    @Published var mode: CaptureMode
    @Published var cursor: Bool
    @Published var shadow: Bool
    @Published var delay = 0
    let frozenCursor: Bool
    var cancel: () -> Void = {}
    var record: (() -> Void)?
    private(set) var confirm: (CaptureChoice) -> Void = { _ in }
    var modes: [CaptureMode] = [.region, .window, .display, .scroll, .record, .text, .translate]
    var shortcutLabel: (CaptureMode) -> String? = { _ in nil }
    var actionTitle = local("Capture", "截取")
    private var windows: [CapturePanel] = []
    private var observer: NSObjectProtocol?
    var multipleDisplays: Bool { windows.count > 1 }

    init(mode: CaptureMode, cursor: Bool, shadow: Bool) {
        self.mode = mode
        self.cursor = cursor
        self.shadow = shadow
        frozenCursor = cursor
    }

    struct Screen: Equatable, Sendable {
        let id: CGDirectDisplayID
        let frame: CGRect
        let scale: CGFloat

        @MainActor static var current: [Self] {
            NSScreen.screens.compactMap { screen in
                guard let id = screen.displayID else { return nil }
                return Self(id: id, frame: screen.frame, scale: screen.backingScaleFactor)
            }
        }
    }

    @MainActor
    struct Stage {
        let panel: CapturePanel
        let view: CaptureOverlay

        init(_ picker: CapturePicker, frame: CGRect) {
            panel = CapturePanel()
            panel.isMovableByWindowBackground = false
            panel.hasShadow = false
            panel.acceptsMouseMovedEvents = true
            panel.becomesKeyOnlyIfNeeded = false
            panel.setFrame(frame, display: false)
            view = CaptureOverlay(picker: picker, size: frame.size)
            panel.contentView = view
            panel.escape = { [weak view] in view?.escape() }
            view.layoutSubtreeIfNeeded()
        }
    }

    private struct Desktop {
        let content: SCShareableContent
        let windows: [SCWindow]
        let images: [CGDirectDisplayID: CGImage]
    }

    private nonisolated static func freeze(_ screens: [Screen], cursor: Bool) async throws -> Desktop {
        try Task.checkCancellation()
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        try Task.checkCancellation()
        return try await withThrowingTaskGroup(of: (CGDirectDisplayID, CGImage).self) { group in
            for screen in screens {
                guard let display = content.displays.first(where: { $0.displayID == screen.id }),
                      display.frame.size == screen.frame.size else { throw CaptureSource.missingScreen }
                group.addTask {
                    try Task.checkCancellation()
                    let image = try await CaptureSource(display: display).snapshot(cursor: cursor)
                    return (screen.id, image)
                }
            }
            // Resolve z-order while the display snapshots are in flight.
            let ordered = orderedWindows(content)
            var images = [CGDirectDisplayID: CGImage]()
            for try await (id, image) in group { images[id] = image }
            return Desktop(content: content, windows: ordered, images: images)
        }
    }

    // Panel layout and freezing are independent. Keep panels local and
    // invisible until every image arrives and the screen layout still matches.
    func prepare<Frames>(_ screens: [Screen], current: () -> [Screen],
                         freeze: @Sendable () async throws -> Frames) async throws -> ([Stage], Frames) {
        try Task.checkCancellation()
        guard !screens.isEmpty else { throw CaptureSource.missingScreen }
        async let request = freeze()
        var stages = [Stage]()
        for screen in screens {
            try Task.checkCancellation()
            stages.append(Stage(self, frame: screen.frame))
        }
        let frames = try await request
        try Task.checkCancellation()
        guard current() == screens else { throw CaptureSource.missingScreen }
        return (stages, frames)
    }

    func present(onConfirm: @escaping (CaptureChoice, SCShareableContent) -> Void) async throws {
        let screens = Screen.current
        let (stages, desktop) = try await prepare(screens, current: { Screen.current }) { [frozenCursor] in
            try await Self.freeze(screens, cursor: frozenCursor)
        }
        let content = desktop.content
        for (screen, stage) in zip(screens, stages) {
            guard let display = content.displays.first(where: { $0.displayID == screen.id }),
                  let image = desktop.images[screen.id] else { throw CaptureSource.missingScreen }
            stage.view.install(display: display, image: image, candidates: desktop.windows)
        }
        try Task.checkCancellation()
        confirm = { onConfirm($0, content) }
        windows = stages.map(\.panel)
        let active = screens.firstIndex { $0.frame.contains(NSEvent.mouseLocation) } ?? 0
        for panel in windows { panel.orderFrontRegardless() }
        focus(windows[active], keyboard: false)
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in Task { @MainActor in self?.cancel() } }
    }

    static func cycle(_ current: Int?, count: Int, backwards: Bool) -> Int? {
        guard count > 0 else { return nil }
        guard let current else { return backwards ? count - 1 : 0 }
        return (current + count + (backwards ? -1 : 1)) % count
    }

    private func focus(_ panel: CapturePanel, keyboard: Bool) {
        guard let view = panel.contentView as? CaptureOverlay else { return }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(view)
        view.refreshMode(keyboard: keyboard)
    }

    func cycleDisplay(from window: NSWindow?, backwards: Bool) {
        let current = windows.firstIndex { $0 === window }
        guard multipleDisplays, let next = Self.cycle(current, count: windows.count, backwards: backwards) else { return }
        (window?.contentView as? CaptureOverlay)?.refreshMode()
        focus(windows[next], keyboard: true)
        (windows[next].contentView as? CaptureOverlay)?.indicateDisplay(next + 1, count: windows.count)
    }

    func dismiss() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        // A screen-change notification may already have enqueued its main-actor callback.
        cancel = {}
        record = nil
        confirm = { _ in }
        for window in windows {
            window.orderOut(nil)
            window.contentView = nil
        }
        windows.removeAll()
    }

    func choose(_ next: CaptureMode, keyboard: Bool = false) {
        guard modes.contains(next) else { return }
        if next == .record { record?(); return }
        mode = next
        for window in windows {
            guard let overlay = window.contentView as? CaptureOverlay else { continue }
            if window.isKeyWindow { window.makeFirstResponder(overlay) }
            overlay.refreshMode(keyboard: keyboard && window.isKeyWindow)
        }
    }

    private nonisolated static func orderedWindows(_ content: SCShareableContent) -> [SCWindow] {
        // SCShareableContent does not document z-order. CGWindowList is front to back.
        let order = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let ids = order.compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value }
        let ranks = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        return content.windows.filter {
            $0.isOnScreen && $0.windowLayer == 0 && $0.frame.width > 10 && $0.frame.height > 10
        }.sorted { ranks[$0.windowID, default: .max] < ranks[$1.windowID, default: .max] }
    }
}

struct CaptureKeyGuide: View {
    let picker: CapturePicker
    let dismiss: () -> Void

    private func row(_ keys: String, _ description: String) -> some View {
        HStack {
            Text(description).foregroundStyle(.white)
            Spacer(minLength: 12)
            Text(keys).font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(.white).padding(.horizontal, 7).frame(height: 23)
                .background(.white.opacity(0.11), in: RoundedRectangle(cornerRadius: 5))
        }.accessibilityElement(children: .combine)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Label(local("Keyboard shortcuts", "键盘快捷键"), systemImage: "keyboard").font(.headline)
                Spacer()
                Button(action: dismiss) {
                    Text(local("Esc  Close", "Esc  关闭")).foregroundStyle(Color.captureSecondary)
                }.buttonStyle(.plain)
            }.padding(.bottom, 5)
            row(local("Space", "空格"), local("Create a centered area", "创建居中选区"))
            row("← ↑ ↓ →", local("Move area or cycle windows", "移动选区或切换窗口"))
            row("⌥ ← ↑ ↓ →", local("Resize area", "调整选区大小"))
            row("⇧", local("Hold for 10-pixel steps", "按住后每次调整 10 像素"))
            row("Tab   ⇧ Tab", local("Next or previous window", "下一个或上一个窗口"))
            row("1   2   3", local("Area, Window, Screen", "区域、窗口、全屏"))
            if picker.multipleDisplays { row("⌃ Tab", local("Next display", "下一块显示器")) }
            if picker.record != nil {
                row("4   6   7", local("Scroll, Grab text, Translate", "滚动、取字、翻译"))
                row("D   C   S", local("Delay, Pointer, Window shadow", "延时、光标、窗口阴影"))
                if let shortcut = picker.shortcutLabel(.record) {
                    row(shortcut, local("Recording setup", "录屏设置"))
                }
            } else {
                row("D   C", local("Delay, Pointer", "延时、光标"))
            }
            Divider().padding(.vertical, 2)
            row("↩", picker.actionTitle)
            row("Esc", local("Cancel selection", "取消选择"))
        }
        .font(.system(size: 13)).foregroundStyle(.white)
        .padding(18).frame(width: 376)
        .background(Color.captureSurface, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.15)))
        .preferredColorScheme(.dark)
    }
}

struct CaptureTools: View {
    @ObservedObject var picker: CapturePicker
    var capture: () -> Void
    var compact = false

    private var separator: some View {
        Rectangle().fill(.white.opacity(0.14)).frame(width: 1, height: 22).padding(.horizontal, 5)
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(picker.modes, id: \.self) { mode in
                let selected = picker.mode == mode
                Button { picker.choose(mode) } label: {
                    Group {
                        if mode == .text { Text("T").font(.system(size: 16, weight: .medium)) }
                        else { Image(systemName: mode.symbol).font(.system(size: 14)) }
                    }
                    .foregroundStyle(selected ? .white : .white.opacity(0.84))
                    .frame(width: selected ? 36 : 33, height: 36)
                    .contentShape(Rectangle())
                    .background(selected ? Color(red: 0.782, green: 0.295, blue: 0.105) : .clear,
                                in: RoundedRectangle(cornerRadius: 9))
                }
                .accessibilityLabel(mode.label)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help(mode.label)
            }
            if !compact {
                HStack(spacing: 4) {
                    Text(picker.mode.label)
                    if let shortcut = picker.shortcutLabel(picker.mode) {
                        Text(shortcut).foregroundStyle(Color.captureSecondary).lineLimit(1)
                            .frame(maxWidth: 86).fixedSize(horizontal: false, vertical: true)
                    }
                }.font(.system(size: 12)).padding(.horizontal, 5)
            }
            separator
            Menu {
                ForEach([0, 3, 5, 10], id: \.self) { seconds in
                    Button(seconds == 0 ? local("No delay", "无延时") : "\(seconds)s") { picker.delay = seconds }
                }
            } label: {
                HStack(spacing: 2) {
                    Image(systemName: "timer").symbolRenderingMode(.palette).foregroundStyle(.white)
                    if picker.delay > 0 { Text("\(picker.delay)s").font(.caption).foregroundStyle(.white) }
                }.frame(minWidth: 28, minHeight: 32).environment(\.colorScheme, .dark)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().tint(.white)
            .accessibilityLabel(local("Delay", "延时")).accessibilityValue("\(picker.delay)s")
            .help(local("Delay", "延时"))
            if picker.mode != .scroll {
                Button { picker.cursor.toggle() } label: {
                    Image(systemName: picker.cursor ? "cursorarrow.rays" : "cursorarrow")
                        .frame(width: 34, height: 36).contentShape(Rectangle())
                        .foregroundStyle(picker.cursor ? Color.orange : Color.captureSecondary)
                }.help(local("Include pointer", "包含光标")).accessibilityLabel(local("Include pointer", "包含光标"))
                    .accessibilityValue(picker.cursor ? local("On", "开启") : local("Off", "关闭"))
            }
            if picker.mode == .window && picker.record != nil {
                Button { picker.shadow.toggle() } label: {
                    Group {
                        if compact { Image(systemName: "square.on.square") }
                        else { Text(local("Shadow", "阴影")).font(.system(size: 12)) }
                    }.padding(.horizontal, 6).frame(minWidth: 32, minHeight: 32)
                        .foregroundStyle(picker.shadow ? Color.orange : .captureSecondary)
                        .background(.white.opacity(picker.shadow ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 7))
                }.accessibilityLabel(local("Shadow", "阴影"))
                    .accessibilityValue(picker.shadow ? local("On", "开启") : local("Off", "关闭"))
                    .help(local("Include window shadow", "包含窗口阴影"))
            }
            separator
            Button(action: capture) {
                HStack(spacing: 8) {
                    if !compact { Text(picker.actionTitle).fontWeight(.semibold) }
                    Image(systemName: "return").font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color(white: 0.28))
                }
                .padding(.horizontal, 8).frame(minWidth: compact ? 36 : 90, minHeight: 32)
                .foregroundStyle(Color.captureSurface).background(Color(white: 0.95), in: RoundedRectangle(cornerRadius: 8))
            }.accessibilityLabel(picker.actionTitle).help(picker.actionTitle)
            Button { picker.cancel() } label: {
                HStack(spacing: 4) {
                    Text("Esc")
                    if !compact { Text(local("cancel", "取消")).foregroundStyle(Color.captureSecondary) }
                }
                .font(.system(size: 12)).padding(.horizontal, 8).frame(height: 36).contentShape(Rectangle())
            }.accessibilityLabel(local("Cancel", "取消"))
        }.captureBar()
    }
}
