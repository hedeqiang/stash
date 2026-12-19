import SwiftUI

extension Color {
    /// #D35A2B, the brand accent for selected controls and primary actions.
    static let captureAccent = Color(red: 211 / 255, green: 90 / 255, blue: 43 / 255)
    /// #F08A5D, the lighter accent for active toggles and hints on dark surfaces.
    static let captureAccentLight = Color(red: 240 / 255, green: 138 / 255, blue: 93 / 255)
    static let captureSurface = Color(red: 0.078, green: 0.082, blue: 0.098)
    static let captureSecondary = Color(red: 0.68, green: 0.69, blue: 0.73)
    /// #C2352B, the stop button and the selected Record mode.
    static let captureRed = Color(red: 194 / 255, green: 53 / 255, blue: 43 / 255)
    /// #E5544A, the live recording dot and outline.
    static let captureRecording = Color(red: 229 / 255, green: 84 / 255, blue: 74 / 255)
    /// #E9B44C, paused recordings and the trim range.
    static let capturePaused = Color(red: 233 / 255, green: 180 / 255, blue: 76 / 255)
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

    /// An overlay by default. `document` makes an ordinary window that activates Stash,
    /// takes key focus when clicked and stays in its own Space below other apps' windows.
    init(document: Bool = false) {
        super.init(contentRect: .zero, styleMask: document ? [.borderless] : [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        backgroundColor = .clear
        isOpaque = false
        isFloatingPanel = !document
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = !document
        level = document ? .normal : .screenSaver
        collectionBehavior = document ? [.fullScreenAuxiliary] : [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        animationBehavior = .none
        isMovableByWindowBackground = true
    }

    /// With `area`, the panel sits below that region, or above it when the region
    /// reaches the bottom of the screen, so controls never cover what is being captured.
    func show<Content: View>(at anchor: NSPoint, screen: NSScreen?, key: Bool = false, bar: Bool = false,
                             around area: CGRect? = nil, @ViewBuilder content: () -> Content) {
        let root = NSHostingView(rootView: content()
            .padding(bar ? 0 : 10)
            .background(bar ? Color.clear : Color.captureSurface, in: RoundedRectangle(cornerRadius: 14))
            .tint(.captureAccent).preferredColorScheme(.dark))
        contentView = root
        let size = root.fittingSize
        let visible = screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        let bounds = visible.insetBy(dx: 8, dy: 8)
        let frame = area.map { Self.barFrame(size: size, around: $0, in: visible) } ??
            CGRect(x: max(bounds.minX, min(anchor.x - size.width / 2, bounds.maxX - size.width)),
                   y: max(bounds.minY, min(anchor.y - size.height - 10, bounds.maxY - size.height)),
                   width: size.width, height: size.height)
        setFrame(frame, display: true)
        if key { makeKeyAndOrderFront(nil) } else { orderFrontRegardless() }
    }

    /// Fit the content again after it grows or shrinks, keeping the top edge in place.
    func refit() {
        guard let view = contentView, isVisible else { return }
        view.layoutSubtreeIfNeeded()
        let size = view.fittingSize
        guard size.height > 0, size != frame.size else { return }
        setFrame(CGRect(x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height), display: true)
    }

    /// AppKit coordinates. Prefer the space below `area`, then above it. Only a region
    /// that leaves no room on either side (a full screen) gets the bar inside its bottom edge.
    static func barFrame(size: CGSize, around area: CGRect, in visible: CGRect, gap: CGFloat = 12) -> CGRect {
        let bounds = visible.insetBy(dx: 8, dy: 8)
        let x = max(bounds.minX, min(area.midX - size.width / 2, bounds.maxX - size.width))
        let below = area.minY - gap - size.height
        if below >= bounds.minY { return CGRect(x: x, y: below, width: size.width, height: size.height) }
        let above = area.maxY + gap
        if above + size.height <= bounds.maxY { return CGRect(x: x, y: above, width: size.width, height: size.height) }
        let inside = max(bounds.minY, area.minY + gap)
        return CGRect(x: x, y: min(inside, bounds.maxY - size.height), width: size.width, height: size.height)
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
