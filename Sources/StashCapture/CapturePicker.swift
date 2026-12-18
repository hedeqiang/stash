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
    var modes = CaptureMode.allCases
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
    var body: some View {
        HStack(spacing: 3) {
            ForEach(picker.modes, id: \.self) { mode in
                let selected = picker.mode == mode
                Button { picker.choose(mode) } label: {
                    Image(systemName: mode.symbol)
                        .frame(width: 32, height: 32)
                        .background(selected ? Color.captureAccent : .clear, in: RoundedRectangle(cornerRadius: 7))
                }
                .accessibilityLabel(mode.label)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help(mode.label)
            }
            Text(picker.mode.label).font(.callout).padding(.horizontal, 6)
            Divider().frame(height: 20)
            Menu {
                ForEach([0, 3, 5, 10], id: \.self) { seconds in
                    Button(seconds == 0 ? local("No delay", "无延时") : "\(seconds)s") { picker.delay = seconds }
                }
            } label: {
                Label(picker.delay > 0 ? "\(picker.delay)s" : "", systemImage: "timer")
            }
            .menuStyle(.borderlessButton).fixedSize().padding(.horizontal, 5)
            .accessibilityLabel(local("Delay", "延时"))
            if picker.mode != .scroll {
                Button { picker.cursor.toggle() } label: {
                    Image(systemName: picker.cursor ? "cursorarrow.rays" : "cursorarrow")
                        .frame(width: 24, height: 30)
                        .foregroundStyle(picker.cursor ? Color.orange : .white)
                }.help(local("Include pointer", "包含光标")).accessibilityLabel(local("Include pointer", "包含光标"))
                    .accessibilityValue(picker.cursor ? local("On", "开启") : local("Off", "关闭"))
            }
            if picker.mode == .window && picker.record != nil {
                Toggle(local("Shadow", "阴影"), isOn: $picker.shadow)
            }
            Button(action: capture) {
                Text("\(picker.actionTitle)  ↩").fontWeight(.semibold)
                    .padding(.horizontal, 12).frame(height: 30)
                    .foregroundStyle(.black).background(.white, in: RoundedRectangle(cornerRadius: 7))
            }
            .padding(.leading, 8)
            Button("Esc", action: picker.cancel).foregroundStyle(.secondary).padding(.horizontal, 6)
        }
        .buttonStyle(.plain)
        .padding(6)
        .foregroundStyle(.white)
        .background(Color(red: 0.08, green: 0.084, blue: 0.1), in: RoundedRectangle(cornerRadius: 12))
        .preferredColorScheme(.dark)
        .fixedSize()
    }
}
