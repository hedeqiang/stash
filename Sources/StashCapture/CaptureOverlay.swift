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
    private var toolbarBottom: NSLayoutConstraint?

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
        let tools = NSHostingView(rootView: CaptureTools(picker: picker, capture: { [weak self] in self?.finish() },
                                                         compact: display.frame.width < 760))
        addSubview(tools)
        tools.translatesAutoresizingMaskIntoConstraints = false
        let bottom = tools.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -52)
        toolbarBottom = bottom
        NSLayoutConstraint.activate([
            tools.centerXAnchor.constraint(equalTo: centerXAnchor),
            bottom
        ])
        tools.wantsLayer = true
        tools.layer?.masksToBounds = false
        tools.layer?.shadowColor = NSColor.black.cgColor
        tools.layer?.shadowRadius = 18
        tools.layer?.shadowOffset = CGSize(width: 0, height: -9)
        tools.layer?.shadowOpacity = 0.32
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
        placeToolbar()
        if let window {
            let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            if bounds.contains(point) { track(point) }
        }
        needsDisplay = true
    }

    private func placeToolbar() {
        guard !dragging, let toolbar, let toolbarBottom else { return }
        let region = picker.mode == .window || picker.mode == .display ? CGRect.zero : selection.rect
        let inset = CaptureDecoration.toolbarInset(in: bounds, size: toolbar.frame.size, avoiding: region)
        if toolbarBottom.constant != -inset {
            toolbarBottom.constant = -inset
            layoutSubtreeIfNeeded()
            window?.invalidateCursorRects(for: self)
        }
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
        let point = convert(event.locationInWindow, from: nil)
        if let toolbar, !toolbar.isHidden, toolbar.frame.contains(point) { return }
        window?.makeFirstResponder(self)
        track(point)
        if picker.mode == .window || picker.mode == .display ||
            (event.clickCount > 1 && selection.rect.contains(point)) {
            finish()
        } else {
            dragging = true
            selection.begin(point, space: space)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragging else { return }
        let point = convert(event.locationInWindow, from: nil)
        selection.drag(point)
        if let toolbar { toolbar.isHidden = toolbar.frame.intersects(selection.rect) }
        track(point)
    }

    override func mouseUp(with event: NSEvent) {
        guard dragging else { return }
        mouseDragged(with: event)
        selection.endPan()
        dragging = false
        placeToolbar()
        toolbar?.isHidden = false
        needsDisplay = true
    }

    override func rightMouseDown(with event: NSEvent) { picker.cancel() }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 {
            space = false
            selection.endPan()
        }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: picker.cancel()
        case 36, 76: finish()
        case 49:
            if !space && dragging, let pointer { selection.beginPan(at: pointer) }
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
                placeToolbar()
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
        let lens = region && (dragging || area.isEmpty || selection.handles.contains { handle in
            guard let pointer else { return false }
            return hypot(pointer.x - handle.x, pointer.y - handle.y) <= 14
        })
        CaptureDecoration.selection(bounds: bounds, area: area, handles: region ? selection.handles : [],
                                    image: image, pointer: lens ? pointer : nil, action: picker.actionTitle)
    }
}

/// The frozen picker and the live, click-through recording indicator share top-left coordinates.
/// Everything here is drawn outside the video pipeline.
@MainActor
enum CaptureDecoration {
    static let surface = NSColor(srgbRed: 0.078, green: 0.082, blue: 0.098, alpha: 1)
    private static let highlight = NSColor(srgbRed: 1, green: 0.44, blue: 0.20, alpha: 1)
    private static let red = NSColor(srgbRed: 1, green: 0.33, blue: 0.28, alpha: 1)

    /// Prefer the bottom edge, but keep handles reachable after selecting near that edge.
    static func toolbarInset(in bounds: CGRect, size: CGSize, avoiding area: CGRect) -> CGFloat {
        let inset: CGFloat = 52
        guard !area.isEmpty else { return inset }
        let bottom = CGRect(x: bounds.midX - size.width / 2, y: bounds.maxY - size.height - inset,
                            width: size.width, height: size.height)
        let top = CGRect(x: bottom.minX, y: bounds.minY + inset, width: size.width, height: size.height)
        let handles = area.insetBy(dx: -10, dy: -10)
        if bottom.intersects(handles), !top.intersects(handles) { return bounds.height - size.height - inset }
        return inset
    }

    private static func shade(_ bounds: CGRect, outside area: CGRect) {
        let path = NSBezierPath(rect: bounds)
        path.windingRule = .evenOdd
        if !area.isEmpty { path.appendRect(area) }
        NSColor(srgbRed: 0.08, green: 0.095, blue: 0.13, alpha: 0.53).setFill()
        path.fill()
    }

    static func selection(bounds: CGRect, area: CGRect, handles: [CGPoint], image: CGImage,
                          pointer: CGPoint?, action: String) {
        shade(bounds, outside: area)
        if !area.isEmpty {
            NSColor.white.setStroke()
            NSBezierPath(rect: area).stroke()
            for (index, point) in handles.enumerated() {
                // Mid-edge handles remain available without covering the content at rest.
                if index % 2 == 1, pointer.map({ hypot($0.x - point.x, $0.y - point.y) > 14 }) ?? true { continue }
                let handle = NSBezierPath(rect: CGRect(x: point.x - 5.5, y: point.y - 5.5, width: 11, height: 11))
                NSColor.white.setFill()
                handle.fill()
                surface.setStroke()
                handle.lineWidth = 1.5
                handle.stroke()
            }
            let size = "\(Int(area.width.rounded())) × \(Int(area.height.rounded())) pt"
            let hint = pointer == nil ? "↩ \(action)" : local("Drag to select", "拖动选区")
            label(size, hint: hint, relativeTo: area, in: bounds)
        } else {
            let hint = local("Drag to select  ·  Arrows to move  ·  ⌥ Arrows to resize",
                             "拖动选区  ·  方向键移动  ·  ⌥ 方向键调整大小")
            label(hint, relativeTo: CGRect(x: bounds.midX, y: 90, width: 0, height: 0), in: bounds, centered: true)
        }
        if let pointer, bounds.contains(pointer) { magnify(pointer, image: image, in: bounds) }
    }

    static func recording(bounds: CGRect, area: CGRect, pixels: CGSize, fps: Int, paused: Bool) {
        shade(bounds, outside: area)
        let color = paused ? highlight : red
        color.setStroke()
        let border = NSBezierPath(roundedRect: area.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5)
        border.lineWidth = 2
        border.stroke()
        let status = paused ? local("PAUSED", "已暂停") : "REC"
        label("\(status) · \(Int(pixels.width)) × \(Int(pixels.height)) · \(fps) fps",
              relativeTo: area, in: bounds, dot: color)
    }

    private static func label(_ text: String, hint: String = "", relativeTo area: CGRect, in bounds: CGRect,
                              centered: Bool = false, dot: NSColor? = nil) {
        let font = NSFont.monospacedSystemFont(ofSize: dot == nil ? 12.5 : 11.75, weight: .regular)
        let title = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.white])
        if !hint.isEmpty {
            title.append(NSAttributedString(string: "  " + hint, attributes: [.font: font, .foregroundColor: highlight]))
        }
        let size = title.size()
        let width = ceil(size.width) + (dot == nil ? 20 : 36)
        let height: CGFloat = dot == nil ? 30 : 26
        let ideal = centered ? area.midX - width / 2 : area.minX
        let x = max(6, min(bounds.maxX - width - 6, ideal))
        let y = max(6, min(bounds.maxY - height - 6, area.minY < height + 12 ? area.minY + 9 : area.minY - height - 7))
        let rect = CGRect(x: x, y: y, width: width, height: height)
        surface.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7).fill()
        if let dot {
            dot.setFill()
            NSBezierPath(ovalIn: CGRect(x: x + 10, y: rect.midY - 4, width: 8, height: 8)).fill()
        }
        title.draw(at: CGPoint(x: x + (dot == nil ? 10 : 26), y: rect.midY - size.height / 2))
    }

    private static func magnify(_ point: CGPoint, image: CGImage, in bounds: CGRect) {
        let px = floor(point.x * CGFloat(image.width) / bounds.width)
        let py = floor(point.y * CGFloat(image.height) / bounds.height)
        let x = point.x + 136 < bounds.width ? point.x + 14 : point.x - 126
        let y = max(8, min(bounds.maxY - 150, point.y - 8))
        let lens = CGRect(x: x, y: y, width: 112, height: 112)
        let circle = NSBezierPath(ovalIn: lens)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 17
        shadow.shadowOffset = CGSize(width: 0, height: -7)
        shadow.shadowColor = .black.withAlphaComponent(0.38)
        shadow.set()
        surface.setFill()
        circle.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.saveGraphicsState()
        circle.addClip()
        let sample = CGRect(x: px - 4, y: py - 4, width: 9, height: 9)
        let crop = sample.intersection(.init(x: 0, y: 0, width: image.width, height: image.height))
        if let enlarged = image.cropping(to: crop) {
            NSGraphicsContext.current?.imageInterpolation = .none
            let unit = lens.width / sample.width
            let target = CGRect(x: x + (crop.minX - sample.minX) * unit, y: y + (crop.minY - sample.minY) * unit,
                                width: crop.width * unit, height: crop.height * unit)
            NSImage(cgImage: enlarged, size: target.size)
                .draw(in: target, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        }
        highlight.setStroke()
        let crosshair = NSBezierPath()
        crosshair.lineWidth = 1.5
        crosshair.move(to: .init(x: x, y: lens.midY))
        crosshair.line(to: .init(x: lens.maxX, y: lens.midY))
        crosshair.move(to: .init(x: lens.midX, y: y))
        crosshair.line(to: .init(x: lens.midX, y: lens.maxY))
        crosshair.stroke()
        surface.setStroke()
        let center = NSBezierPath(rect: lens.insetBy(dx: 49, dy: 49))
        center.lineWidth = 1.5
        center.stroke()
        NSGraphicsContext.restoreGraphicsState()
        NSColor.white.setStroke()
        circle.lineWidth = 2
        circle.stroke()
        let coordinate = "x \(Int(px)) · y \(Int(py))"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular), .foregroundColor: NSColor.white
        ]
        let size = coordinate.size(withAttributes: attrs)
        let width = ceil(size.width) + 16
        let origin = max(4, min(bounds.maxX - width - 4, lens.midX - width / 2))
        let badge = CGRect(x: origin, y: lens.maxY + 5, width: width, height: 24)
        surface.setFill()
        NSBezierPath(roundedRect: badge, xRadius: 5, yRadius: 5).fill()
        coordinate.draw(at: .init(x: origin + 8, y: badge.midY - size.height / 2), withAttributes: attrs)
    }
}

/// This transparent window belongs to Stash, which is excluded from display
/// captures. Independent window captures only contain the selected window.
@MainActor
final class RecordingIndicator {
    private let panel = CapturePanel()
    private let view: RecordingMask
    private var timer: Timer?
    var paused = false { didSet { view.paused = paused } }

    init?(source: CaptureSource, pixels: CGSize, fps: Int) {
        guard let screen = source.screen else { return nil }
        let display = source.display.frame
        let area = source.window?.frame.offsetBy(dx: -display.minX, dy: -display.minY) ?? source.area
        view = RecordingMask(size: screen.frame.size, area: area, pixels: pixels, fps: fps)
        panel.ignoresMouseEvents = true
        panel.isMovableByWindowBackground = false
        panel.hasShadow = false
        panel.setAccessibilityElement(false)
        panel.setFrame(screen.frame, display: false)
        panel.contentView = view
        panel.orderFrontRegardless()
        guard let id = source.window?.windowID else { return }
        // Only query geometry of the selected window, never its contents or other windows.
        timer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]]
                guard let entry = list?.first, entry[kCGWindowIsOnscreen as String] as? Bool == true,
                      let info = entry[kCGWindowBounds as String] as? [String: Any],
                      let rect = CGRect(dictionaryRepresentation: info as CFDictionary),
                      display.intersects(rect) else {
                    if self.panel.isVisible { self.panel.orderOut(nil) }
                    return
                }
                self.view.area = rect.offsetBy(dx: -display.minX, dy: -display.minY)
                if !self.panel.isVisible { self.panel.orderFrontRegardless() }
            }
        }
    }

    func dismiss() {
        timer?.invalidate()
        timer = nil
        panel.orderOut(nil)
        panel.contentView = nil
    }
}

private final class RecordingMask: NSView {
    var area: CGRect { didSet { if area != oldValue { needsDisplay = true } } }
    var paused = false { didSet { needsDisplay = true } }
    let pixels: CGSize
    let fps: Int
    override var isFlipped: Bool { true }

    init(size: CGSize, area: CGRect, pixels: CGSize, fps: Int) {
        self.area = area
        self.pixels = pixels
        self.fps = fps
        super.init(frame: CGRect(origin: .zero, size: size))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        dirtyRect.fill(using: .copy)
        CaptureDecoration.recording(bounds: bounds, area: area, pixels: pixels, fps: fps, paused: paused)
    }
}
