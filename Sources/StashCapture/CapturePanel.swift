import SwiftUI

extension Color {
    static let captureAccent = Color(red: 0.73, green: 0.265, blue: 0.105)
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

    func show<Content: View>(at anchor: NSPoint, screen: NSScreen?, key: Bool = false,
                             @ViewBuilder content: () -> Content) {
        let root = NSHostingView(rootView: content()
            .padding(10)
            .background(Color(red: 0.08, green: 0.084, blue: 0.1), in: RoundedRectangle(cornerRadius: 14))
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
