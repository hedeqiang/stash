import SwiftUI

extension Color {
    static let captureAccent = Color(red: 0.835, green: 0.346, blue: 0.143)
    static let captureSurface = Color(red: 0.078, green: 0.082, blue: 0.098)
    static let captureSecondary = Color(red: 0.68, green: 0.69, blue: 0.73)
    static let captureRed = Color(red: 0.78, green: 0.20, blue: 0.16)
}

/// Keep unavailable icons distinguishable on a dark, nonactivating panel.
private struct CaptureBarButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.contentShape(Rectangle())
            .opacity(!enabled ? 0.78 : configuration.isPressed ? 0.65 : 1)
    }
}

struct CaptureActionButton: ButtonStyle {
    var primary = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: primary ? .semibold : .medium))
            .foregroundStyle(primary ? Color.captureSurface : Color.white)
            .padding(.horizontal, 13).frame(minHeight: 32)
            .background(primary ? Color(white: 0.95) : Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
            .opacity(!enabled ? 0.65 : configuration.isPressed ? 0.78 : 1)
    }
}

extension View {
    func captureBar() -> some View {
        self.font(.system(size: 13, weight: .medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .frame(height: 48)
            .background(Color.captureSurface, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.10), lineWidth: 1))
            .buttonStyle(CaptureBarButton())
            .preferredColorScheme(.dark)
            .fixedSize()
    }
}

final class CapturePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    var escape: (() -> Void)?

    override func cancelOperation(_ sender: Any?) { escape?() }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        backgroundColor = .clear
        isOpaque = false
        isFloatingPanel = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        animationBehavior = .none
        isMovableByWindowBackground = true
    }

    func show<Content: View>(at anchor: NSPoint, screen: NSScreen?, key: Bool = false, bar: Bool = false,
                             @ViewBuilder content: () -> Content) {
        let root = NSHostingView(rootView: content()
            .padding(bar ? 0 : 10)
            .background(bar ? Color.clear : Color.captureSurface, in: RoundedRectangle(cornerRadius: 14))
            .tint(.captureAccent).preferredColorScheme(.dark))
        contentView = root
        let size = root.fittingSize
        let bounds = (screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero).insetBy(dx: 8, dy: 8)
        let frame = CGRect(x: max(bounds.minX, min(anchor.x - size.width / 2, bounds.maxX - size.width)),
                           y: max(bounds.minY, min(anchor.y - size.height - 10, bounds.maxY - size.height)),
                           width: size.width, height: size.height)
        setFrame(frame, display: true)
        if key { makeKeyAndOrderFront(nil) } else { orderFrontRegardless() }
    }

    func showCountdown(_ remaining: Int, cancel: @escaping () -> Void) {
        let screen = NSScreen.atMouse
        let frame = screen?.visibleFrame ?? .zero
        escape = cancel
        show(at: .init(x: frame.midX, y: frame.maxY - 24), screen: screen, key: true) {
            HStack(spacing: 12) {
                Image(systemName: "timer")
                Text(String(remaining)).font(.title2.monospacedDigit().bold())
                Button(local("Cancel", "取消"), action: cancel).keyboardShortcut(.cancelAction)
            }
        }
    }
}
