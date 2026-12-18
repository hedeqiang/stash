import ScreenCaptureKit
import SwiftUI

final class CaptureOverlay: NSView {
    private let picker: CapturePicker
    private let display: SCDisplay
    private let image: CGImage
    private let background: NSImage
    private let candidates: [SCWindow]
    private var hovered: SCWindow?
    private var selection: Selection
    private var pointer: CGPoint?
    private var space = false
    private var dragging = false
    private var toolbar: NSView?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var needsPanelToBecomeKey: Bool { true }

    init(picker: CapturePicker, display: SCDisplay, image: CGImage, candidates: [SCWindow]) {
        self.picker = picker
        self.display = display
        self.image = image
        background = NSImage(cgImage: image, size: display.frame.size)
        self.candidates = candidates.filter { display.frame.intersects($0.frame) }
        selection = Selection(size: display.frame.size, scale: CGFloat(image.width) / display.frame.width)
        super.init(frame: CGRect(origin: .zero, size: display.frame.size))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(local("Select area with arrows. Option resizes. Return captures. Escape cancels.",
                                    "方向键移动选区，按住 Option 调整大小，回车截取，Esc 取消。"))
        let tools = NSHostingView(rootView: CaptureTools(picker: picker, capture: { [weak self] in self?.finish() }))
        addSubview(tools)
        tools.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            tools.centerXAnchor.constraint(equalTo: centerXAnchor),
            tools.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -38)
        ])
        toolbar = tools
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseMoved,
                                                             .mouseEnteredAndExited], owner: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window, window.frame.contains(NSEvent.mouseLocation) { refreshMode() }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
        if let toolbar { addCursorRect(toolbar.frame, cursor: .arrow) }
    }

    func refreshMode() {
        if let window {
            let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            if bounds.contains(point) { track(point) }
        }
        needsDisplay = true
    }

    private func track(_ point: CGPoint) {
        pointer = point
        if picker.mode == .window {
            let global = CGPoint(x: display.frame.minX + point.x, y: display.frame.minY + point.y)
            hovered = candidates.first { $0.frame.contains(global) }
        }
        needsDisplay = true
    }

    override func mouseEntered(with event: NSEvent) {
        window?.makeKey()
        window?.makeFirstResponder(self)
        mouseMoved(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        pointer = nil
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if toolbar?.frame.contains(point) == true {
            pointer = nil
            needsDisplay = true
        } else {
            track(point)
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        track(point)
        if picker.mode == .window || picker.mode == .display ||
            (event.clickCount > 1 && selection.rect.contains(point)) {
            finish()
        } else {
            dragging = true
            toolbar?.isHidden = true
            selection.begin(point, space: space)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragging else { return }
        let point = convert(event.locationInWindow, from: nil)
        selection.drag(point)
        track(point)
    }

    override func mouseUp(with event: NSEvent) {
        guard dragging else { return }
        mouseDragged(with: event)
        dragging = false
        toolbar?.isHidden = false
        needsDisplay = true
    }

    override func rightMouseDown(with event: NSEvent) { picker.cancel() }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 { space = false }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: picker.cancel()
        case 36, 76: finish()
        case 49:
            if !space && dragging, let pointer { selection.begin(pointer, space: true) }
            space = true
        case 123...126:
            if picker.mode == .window {
                guard !candidates.isEmpty else { return }
                let index = candidates.firstIndex { $0.windowID == hovered?.windowID } ?? 0
                let delta = event.keyCode == 123 || event.keyCode == 126 ? -1 : 1
                hovered = candidates[(index + delta + candidates.count) % candidates.count]
            } else {
                let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
                let dx: CGFloat = event.keyCode == 123 ? -step : event.keyCode == 124 ? step : 0
                let dy: CGFloat = event.keyCode == 126 ? -step : event.keyCode == 125 ? step : 0
                selection.nudge(dx, dy, resize: event.modifierFlags.contains(.option))
            }
            needsDisplay = true
        default:
            if let key = event.charactersIgnoringModifiers, let index = Int(key), index > 0, index <= picker.modes.count {
                picker.choose(picker.modes[index - 1])
            } else {
                super.keyDown(with: event)
            }
        }
    }

    private func finish() {
        var source = CaptureSource(display: display)
        var frozen: CGImage?
        let reuse = picker.delay == 0 && picker.cursor == picker.frozenCursor
        switch picker.mode {
        case .window:
            guard let hovered else { NSSound.beep(); return }
            source.window = hovered
        case .display:
            if reuse { frozen = image }
        default:
            guard selection.isValid else { NSSound.beep(); return }
            source.selection = selection.rect
            if reuse && picker.mode != .scroll { frozen = image.cropping(to: selection.pixels) }
        }
        picker.confirm(.init(mode: picker.mode, source: source, frozen: frozen,
                             cursor: picker.cursor, shadow: picker.shadow, delay: picker.delay))
    }

    override func draw(_ dirtyRect: NSRect) {
        background.draw(in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        let area: CGRect
        let region = picker.mode != .window && picker.mode != .display
        if picker.mode == .display {
            area = bounds
        } else if picker.mode == .window {
            area = hovered?.frame.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY) ?? .zero
        } else {
            area = selection.rect
        }
        let shade = NSBezierPath(rect: bounds)
        shade.windingRule = .evenOdd
        if !area.isEmpty { shade.appendRect(area) }
        NSColor.black.withAlphaComponent(0.48).setFill()
        shade.fill()
        if !area.isEmpty {
            NSColor.white.setStroke()
            NSBezierPath(rect: area).stroke()
            if region {
                for point in selection.handles {
                    let handle = NSBezierPath(rect: CGRect(x: point.x - 5, y: point.y - 5, width: 10, height: 10))
                    NSColor.white.setFill()
                    handle.fill()
                    NSColor.black.setStroke()
                    handle.stroke()
                }
            }
            let size = "\(Int((area.width * selection.scale).rounded())) × \(Int((area.height * selection.scale).rounded())) px"
            label(size + (region ? local("   ↩ Capture", "   ↩ 截取") : ""),
                  at: .init(x: area.minX, y: area.minY < 36 ? area.minY + 10 : area.minY - 34))
        } else {
            label(local("Drag to select  ·  Arrows to move  ·  ⌥ Arrows to resize",
                        "拖动选区  ·  方向键移动  ·  ⌥ 方向键调整大小"), at: .init(x: bounds.midX - 178, y: 60))
        }
        if region, let pointer, bounds.contains(pointer), dragging || area.isEmpty { magnify(pointer) }
    }

    private func label(_ value: String, at point: CGPoint) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.white
        ]
        let size = value.size(withAttributes: attributes)
        let x = max(6, min(bounds.maxX - size.width - 24, point.x))
        let y = max(6, min(bounds.maxY - size.height - 16, point.y))
        NSColor(white: 0.08, alpha: 0.94).setFill()
        NSBezierPath(roundedRect: .init(x: x, y: y, width: size.width + 16, height: size.height + 10),
                     xRadius: 6, yRadius: 6).fill()
        value.draw(at: .init(x: x + 8, y: y + 5), withAttributes: attributes)
    }

    private func magnify(_ point: CGPoint) {
        let px = floor(point.x * selection.scale)
        let py = floor(point.y * selection.scale)
        let x = point.x + 154 < bounds.width ? point.x + 28 : point.x - 148
        let y = point.y + 168 < bounds.height ? point.y + 16 : point.y - 164
        let lens = CGRect(x: x, y: y, width: 120, height: 120)
        let circle = NSBezierPath(ovalIn: lens)
        NSGraphicsContext.saveGraphicsState()
        circle.addClip()
        NSColor.darkGray.setFill()
        lens.fill()
        let sample = CGRect(x: px - 7, y: py - 7, width: 15, height: 15)
        let crop = sample.intersection(.init(x: 0, y: 0, width: image.width, height: image.height))
        if let enlarged = image.cropping(to: crop) {
            NSGraphicsContext.current?.imageInterpolation = .none
            let target = CGRect(x: x + (crop.minX - sample.minX) * 8, y: y + (crop.minY - sample.minY) * 8,
                                width: crop.width * 8, height: crop.height * 8)
            NSImage(cgImage: enlarged, size: target.size)
                .draw(in: target, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        }
        NSColor.systemOrange.setStroke()
        NSBezierPath.strokeLine(from: .init(x: x, y: lens.midY), to: .init(x: lens.maxX, y: lens.midY))
        NSBezierPath.strokeLine(from: .init(x: lens.midX, y: y), to: .init(x: lens.midX, y: lens.maxY))
        NSColor.black.setStroke()
        NSBezierPath(rect: lens.insetBy(dx: 56, dy: 56)).stroke()
        NSGraphicsContext.restoreGraphicsState()
        NSColor.white.setStroke()
        circle.lineWidth = 2
        circle.stroke()
        label("x \(Int(px))  y \(Int(py))", at: .init(x: x, y: y + 124))
    }
}
