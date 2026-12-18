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
    var confirm: (CaptureChoice) -> Void = { _ in }
    var modes: [CaptureMode] = [.region, .window, .display, .scroll, .record, .text, .translate]
    var shortcutLabel: (CaptureMode) -> String? = { _ in nil }
    var actionTitle = local("Capture", "截取")
    private var windows: [CapturePanel] = []
    private var observer: NSObjectProtocol?

    init(mode: CaptureMode, cursor: Bool, shadow: Bool) {
        self.mode = mode
        self.cursor = cursor
        self.shadow = shadow
        frozenCursor = cursor
    }

    func present(content: SCShareableContent) async throws {
        let displays = content.displays.filter { display in
            NSScreen.screens.contains { $0.displayID == display.displayID }
        }
        guard !displays.isEmpty else { throw CaptureSource.missingScreen }
        // Capture each display before presenting any overlay, so menus and hover states stay intact.
        let images = try await withThrowingTaskGroup(of: (CGDirectDisplayID, CGImage).self) { group in
            for display in displays {
                group.addTask { [frozenCursor] in
                    let image = try await CaptureSource(display: display).snapshot(cursor: frozenCursor)
                    return (display.displayID, image)
                }
            }
            var result = [CGDirectDisplayID: CGImage]()
            for try await (id, image) in group { result[id] = image }
            return result
        }
        try Task.checkCancellation()
        let ordered = Self.orderedWindows(content)
        for display in displays {
            guard let image = images[display.displayID], let screen = CaptureSource(display: display).screen else { continue }
            let panel = CapturePanel()
            panel.isMovableByWindowBackground = false
            panel.hasShadow = false
            panel.acceptsMouseMovedEvents = true
            panel.becomesKeyOnlyIfNeeded = false
            panel.setFrame(screen.frame, display: false)
            let view = CaptureOverlay(picker: self, display: display, image: image, candidates: ordered)
            panel.contentView = view
            panel.escape = cancel
            windows.append(panel)
            panel.orderFrontRegardless()
            panel.makeFirstResponder(view)
            if screen == NSScreen.atMouse { panel.makeKey() }
        }
        guard !windows.isEmpty else { throw CaptureSource.missingScreen }
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in Task { @MainActor in self?.cancel() } }
    }

    func dismiss() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        for window in windows {
            window.orderOut(nil)
            window.contentView = nil
        }
        windows.removeAll()
    }

    func choose(_ next: CaptureMode) {
        if next == .record { record?(); return }
        mode = next
        for window in windows { (window.contentView as? CaptureOverlay)?.refreshMode() }
    }

    static private func orderedWindows(_ content: SCShareableContent) -> [SCWindow] {
        // SCShareableContent does not document z-order. CGWindowList is front to back.
        let order = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let ids = order.compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value }
        let ranks = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })
        return content.windows.filter {
            $0.isOnScreen && $0.windowLayer == 0 && $0.frame.width > 10 && $0.frame.height > 10
        }.sorted { ranks[$0.windowID, default: .max] < ranks[$1.windowID, default: .max] }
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
                    .background(selected ? Color.captureAccent : .clear, in: RoundedRectangle(cornerRadius: 9))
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
                    Image(systemName: "timer")
                    if picker.delay > 0 { Text("\(picker.delay)s").font(.caption) }
                }.frame(minWidth: 28, minHeight: 32)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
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
            Button(action: picker.cancel) {
                HStack(spacing: 4) {
                    Text("Esc")
                    if !compact { Text(local("cancel", "取消")).foregroundStyle(Color.captureSecondary) }
                }
                .font(.system(size: 12)).padding(.horizontal, 8).frame(height: 36).contentShape(Rectangle())
            }.accessibilityLabel(local("Cancel", "取消"))
        }.captureBar()
    }
}
