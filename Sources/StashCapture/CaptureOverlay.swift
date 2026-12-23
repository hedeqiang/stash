import ScreenCaptureKit
import SwiftUI

final class CaptureOverlay: NSView {
    struct Candidate {
        let frame: CGRect
        let name: String
    }

    private let picker: CapturePicker
    private struct FrozenFrame {
        let pixels: CGImage
        let background: NSImage
        let candidates: [Candidate]
        let submit: (Int?, CGRect?, CGImage?) -> Void
        var source: ((Int?, CGRect?) -> CaptureSource)?
    }
    private var frozen: FrozenFrame?
    private var candidates: [Candidate] { frozen?.candidates ?? [] }
    private(set) var hovered: Int?
    private(set) var selection: Selection
    private var keyboard = false
    private(set) var guide: NSView?
    private var pointer: CGPoint?
    private var space = false
    private var dragging = false
    /// Where the current drag began and the selection before it, so a stray click keeps the area.
    private var press: (point: CGPoint, rect: CGRect)?
    private var toolbar: NSView?
    private var toolbarBottom: NSLayoutConstraint?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var needsPanelToBecomeKey: Bool { true }

    func install(display: SCDisplay, image: CGImage, candidates: [SCWindow]) {
        let windows = candidates.filter { display.frame.intersects($0.frame) }
        let choices = windows.map { window in
            Candidate(frame: window.frame.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY),
                      name: Self.name(title: window.title, app: window.owningApplication?.applicationName))
        }
        install(image: image, candidates: choices) { [picker] index, rect, frozen in
            let source = CaptureSource(display: display, window: index.map { windows[$0] }, selection: rect)
            picker.confirm(.init(mode: picker.mode, source: source, frozen: frozen,
                                 cursor: picker.cursor, shadow: picker.shadow, delay: picker.delay))
        }
        frozen?.source = { index, rect in
            CaptureSource(display: display, window: index.map { windows[$0] }, selection: rect)
        }
    }

    /// "Title — App", the way the window reads in the overlay label.
    static func name(title: String?, app: String?) -> String {
        let clean = { (text: String?) in
            String((text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        let title = clean(title), app = clean(app)
        if title.isEmpty || title == app { return app }
        return app.isEmpty ? title : title + " — " + app
    }

    /// The window, display or area chosen right now, if it is large enough to record.
    func currentSource() -> CaptureSource? {
        guard let make = frozen?.source else { return nil }
        switch picker.mode {
        case .window: return hovered.map { make($0, nil) }
        case .display: return make(nil, nil)
        default:
            guard selection.isValid, min(selection.pixels.width, selection.pixels.height) >= 32 else { return nil }
            return make(nil, selection.rect)
        }
    }

    convenience init(picker: CapturePicker, size: CGSize, image: CGImage, candidates: [Candidate],
                     submit: @escaping (Int?, CGRect?, CGImage?) -> Void) {
        self.init(picker: picker, size: size)
        install(image: image, candidates: candidates, submit: submit)
    }

    func install(image: CGImage, candidates: [Candidate],
                 submit: @escaping (Int?, CGRect?, CGImage?) -> Void) {
        selection = Selection(size: bounds.size, scale: CGFloat(image.width) / bounds.width)
        frozen = FrozenFrame(pixels: image, background: NSImage(cgImage: image, size: bounds.size),
                             candidates: candidates, submit: submit)
        updateAccessibility()
        needsDisplay = true
    }

    // While the system freezes the desktop, size the controls in a hidden window.
    // The backing scale for selection comes from the actual captured pixels.
    init(picker: CapturePicker, size: CGSize) {
        self.picker = picker
        selection = Selection(size: size, scale: 1)
        super.init(frame: CGRect(origin: .zero, size: size))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        let tools = NSHostingView(rootView: CaptureTools(picker: picker, capture: { [weak self] in self?.finish() },
                                                         compact: size.width < CaptureTools.compactWidth))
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

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
        if let toolbar { addCursorRect(toolbar.frame, cursor: .arrow) }
    }

    func refreshMode(keyboard: Bool = false) {
        self.keyboard = keyboard
        feedback = nil
        if !dragging { space = false }
        hideGuide()
        placeToolbar()
        if keyboard {
            pointer = nil
            if picker.mode == .window { hovered = hovered ?? candidates.indices.first }
        } else if let window, window.isVisible {
            let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            if bounds.contains(point) { track(point) }
        }
        updateAccessibility()
        needsDisplay = true
    }

    private func placeToolbar() {
        guard !dragging, let toolbar, let toolbarBottom else { return }
        let region = picker.mode == .window || picker.mode == .display ? CGRect.zero : selection.rect
        // Space can create a selection before AppKit has laid out the bar for the first time.
        let size = toolbar.frame.isEmpty ? toolbar.fittingSize : toolbar.frame.size
        let inset = CaptureDecoration.toolbarInset(in: bounds, size: size, avoiding: region)
        if toolbarBottom.constant != -inset {
            toolbarBottom.constant = -inset
            layoutSubtreeIfNeeded()
            window?.invalidateCursorRects(for: self)
        }
    }

    private func track(_ point: CGPoint) {
        keyboard = false
        feedback = nil
        pointer = point
        if picker.mode == .window {
            let next = candidates.firstIndex { $0.frame.contains(point) }
            if hovered != next { hovered = next; updateAccessibility() }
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
        guard frozen != nil else { return }
        if guide != nil { hideGuide(); return }
        let point = convert(event.locationInWindow, from: nil)
        if let toolbar, !toolbar.isHidden, toolbar.frame.contains(point) { return }
        window?.makeFirstResponder(self)
        track(point)
        if picker.mode == .window || picker.mode == .display ||
            (event.clickCount > 1 && selection.rect.contains(point)) {
            finish()
        } else {
            dragging = true
            press = (point, selection.rect)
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
        let point = convert(event.locationInWindow, from: nil)
        let moved = press.map { hypot(point.x - $0.point.x, point.y - $0.point.y) >= 3 } ?? true
        let created = selection.isCreating
        if !moved, let previous = press?.rect { selection.rect = previous }
        press = nil
        // The magnifier returns when the pointer moves again.
        pointer = nil
        updateAccessibility()
        placeToolbar()
        toolbar?.isHidden = false
        needsDisplay = true
        // Grab text and Translate act as soon as an area is drawn.
        if moved, created, picker.mode == .text || picker.mode == .translate, selection.isValid,
           min(selection.pixels.width, selection.pixels.height) >= minimumSize {
            finish()
        }
    }

    override func rightMouseDown(with event: NSEvent) { picker.cancel() }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 {
            space = false
            selection.endPan()
        }
    }

    func escape() {
        if guide != nil { hideGuide() }
        else { picker.cancel() }
    }

    private func hideGuide() {
        guard let guide else { return }
        guide.removeFromSuperview()
        self.guide = nil
        window?.makeFirstResponder(self)
    }

    private func toggleGuide() {
        if guide != nil { hideGuide(); return }
        let view = NSHostingView(rootView: CaptureKeyGuide(picker: picker, dismiss: { [weak self] in self?.hideGuide() }))
        let fit = view.fittingSize
        view.frame = CGRect(x: (bounds.width - fit.width) / 2, y: (bounds.height - fit.height) / 2,
                            width: fit.width, height: fit.height).integral
        addSubview(view)
        guide = view
    }

    private var sizeText: String {
        let box = selection.pixels
        return "x \(Int(box.minX)) · y \(Int(box.minY))  \(Int(box.width)) × \(Int(box.height)) px"
    }

    private var windowName: String {
        guard let hovered else {
            return candidates.isEmpty ? local("No windows available", "没有可用窗口") : local("Select a window", "选择窗口")
        }
        let name = candidates[hovered].name
        let title = name.isEmpty ? picker.mode.label : name
        return "\(hovered + 1)/\(candidates.count) · " + title
    }

    private var clickHint: String {
        if picker.forRecording { return local("click to record", "点击录制") }
        if picker.record != nil && picker.shadow {
            return local("click to capture window with shadow", "点击截取窗口（含阴影）")
        }
        return local("click to capture", "点击截取")
    }

    private var feedback: String?
    private var hint: (String, String)? {
        let help = local("? Keys", "? 快捷键")
        if let feedback { return (feedback, help) }
        if picker.mode == .window {
            if candidates.isEmpty {
                return (windowName, local("1 Area  ·  3 Screen", "1 区域  ·  3 全屏"))
            }
            let name = keyboard || hovered == nil ? windowName : hovered.map { candidates[$0].name } ?? ""
            let limit = bounds.width < 720 ? 20 : 40
            let short = name.count > limit ? String(name.prefix(limit - 1)) + "…" : name
            if keyboard || hovered == nil {
                return (short, "← →  ·  ↩ " + picker.actionTitle + "  ·  " + help)
            }
            return (short.isEmpty ? picker.mode.label : short, clickHint)
        }
        if picker.mode == .display {
            let screen = window?.screen?.localizedName ?? picker.mode.label
            let size = frozen.map { "\($0.pixels.width) × \($0.pixels.height)" } ?? ""
            let title = [screen, size].filter { !$0.isEmpty }.joined(separator: " · ")
            if keyboard { return (title, "↩ " + picker.actionTitle + "  ·  " + help) }
            return (title, local("click anywhere", "点击任意位置"))
        }
        if !selection.isValid {
            return (local("Drag or press Space to select", "拖动或按空格创建选区"), help)
        }
        if keyboard {
            if bounds.width < 640 { return (sizeText, help) }
            return (sizeText, local("← → Move  ·  ⌥ Resize", "← → 移动  ·  ⌥ 调整大小") + "  ·  " + help)
        }
        return nil
    }

    private func updateAccessibility() {
        guard let image = frozen?.pixels else { return }
        setAccessibilityLabel(picker.mode.label)
        let value: String
        switch picker.mode {
        case .window: value = windowName
        case .display: value = "\(image.width) × \(image.height) px"
        default: value = selection.isValid ? sizeText : local("Press Space to select", "按空格创建选区")
        }
        setAccessibilityValue(feedback ?? value)
        let tips: String
        switch picker.mode {
        case .window:
            tips = candidates.isEmpty ? local("Press 1 for Area or 3 for Screen.", "按 1 切换区域，按 3 切换全屏。")
                : local("Use arrows or Tab to choose a window.", "按方向键或 Tab 选择窗口。")
        case .display: tips = local("Entire display selected.", "已选择整个屏幕。")
        default: tips = local("Space creates an area. Arrows move it. Option and arrows resize it.",
                              "空格创建选区，方向键移动，按住 Option 调整大小。")
        }
        setAccessibilityHelp(tips + local(" Return to ", "回车") + picker.actionTitle +
            local(". Escape cancels. Press ? for more keys.", "，Esc 取消，按问号查看其他快捷键。"))
        if window?.isKeyWindow == true { NSAccessibility.post(element: self, notification: .valueChanged) }
    }

    private func showKeyboardSelection() {
        keyboard = true
        pointer = nil
        placeToolbar()
        updateAccessibility()
        needsDisplay = true
    }

    func indicateDisplay(_ index: Int, count: Int) {
        feedback = local("Display \(index) of \(count)", "显示器 \(index)/\(count)") + "  ·  ⌃ Tab"
        showKeyboardSelection()
    }

    override func keyDown(with event: NSEvent) {
        guard frozen != nil else { return }
        let code = event.keyCode
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if code == 53 { if !event.isARepeat { escape() }; return }
        if dragging {
            if code == 49, !space, let pointer { selection.beginPan(at: pointer); space = true }
            return
        }
        if flags.subtracting(.shift).isEmpty, key == "?" || key == "？" || key == "/" {
            if !event.isARepeat { toggleGuide() }
            return
        }
        if guide != nil { return }
        if code == 48, flags.subtracting(.shift) == .control {
            if !event.isARepeat { picker.cycleDisplay(from: window, backwards: flags.contains(.shift)) }
            return
        }
        guard flags.isDisjoint(with: [.command, .control]) else { return }
        let arrow = (123...126).contains(code)
        guard arrow || (code == 48 && flags.subtracting(.shift).isEmpty) || flags.isEmpty else { return }
        guard !event.isARepeat || arrow else { return }
        feedback = nil
        switch code {
        case 36, 76: finish(); return
        case 49:
            space = true
            if picker.mode != .window && picker.mode != .display { selection.createIfEmpty() }
        case 48, 123...126:
            if picker.mode == .window {
                let backwards = code == 123 || code == 126 || (code == 48 && flags.contains(.shift))
                hovered = CapturePicker.cycle(hovered, count: candidates.count, backwards: backwards)
            } else if code != 48 && picker.mode != .display {
                let step: CGFloat = flags.contains(.shift) ? 10 : 1
                let dx: CGFloat = code == 123 ? -step : code == 124 ? step : 0
                let dy: CGFloat = code == 126 ? -step : code == 125 ? step : 0
                selection.nudge(dx, dy, resize: flags.contains(.option))
            } else { super.keyDown(with: event); return }
        case 51:
            guard picker.mode != .window && picker.mode != .display else { return }
            selection.rect = .zero
        default:
            if let key, let index = Int(key), index > 0, index <= picker.modes.count {
                let mode = picker.modes[index - 1]
                // An entry shortcut or stray digit must never start a recording.
                guard mode != .record else { return }
                picker.choose(mode, keyboard: true)
                if mode == .window { hovered = hovered ?? candidates.indices.first }
            } else if key == "d" {
                picker.cycleDelay()
                feedback = local("Delay: ", "延时：") + picker.delayLabel
            } else if key == "c", picker.mode != .scroll {
                picker.cursor.toggle()
                feedback = picker.cursor ? local("Pointer on", "包含光标") : local("Pointer off", "不含光标")
            } else if key == "s", picker.mode == .window, picker.record != nil {
                picker.shadow.toggle()
                feedback = picker.shadow ? local("Shadow on", "包含阴影") : local("Shadow off", "不含阴影")
            } else { return }
        }
        showKeyboardSelection()
    }

    override func accessibilityPerformPress() -> Bool {
        guard frozen != nil else { return false }
        if guide != nil { hideGuide() } else { finish() }
        return true
    }

    private var minimumSize: CGFloat {
        picker.mode == .scroll ? 64 : picker.modes.contains(.record) ? 1 : 32
    }

    private func finish() {
        guard let frame = frozen else { return }
        let image = frame.pixels, submit = frame.submit
        feedback = nil
        let reuse = picker.delay == 0 && picker.cursor == picker.frozenCursor
        switch picker.mode {
        case .window:
            if let hovered { submit(hovered, nil, nil); return }
            if candidates.isEmpty {
                picker.choose(.region, keyboard: true)
                selection.createIfEmpty()
                feedback = local("No window found. Adjust the area or press 3 for Screen.",
                                 "没有可用窗口。请调整选区或按 3 切换到全屏。")
            } else { hovered = candidates.indices.first }
            showKeyboardSelection()
        case .display: submit(nil, nil, reuse ? image : nil)
        case .record: return
        default:
            guard selection.isValid else {
                selection.createIfEmpty()
                showKeyboardSelection()
                return
            }
            let minimum = minimumSize
            if min(selection.pixels.width, selection.pixels.height) < minimum {
                let limit = Int(minimum)
                feedback = local("Minimum \(limit) × \(limit) px. Use ⌥ Arrows to resize.",
                                 "至少需要 \(limit) × \(limit) 像素，按 ⌥ 方向键调整大小。")
                showKeyboardSelection()
                return
            }
            let frozen = reuse && picker.mode != .scroll ? image.cropping(to: selection.pixels) : nil
            submit(nil, selection.rect, frozen)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let frozen else { return }
        let image = frozen.pixels
        frozen.background.draw(in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        switch picker.mode {
        case .display:
            CaptureDecoration.display(bounds: bounds, note: hint)
        case .window:
            let area = hovered.map { candidates[$0].frame.intersection(bounds) } ?? .zero
            CaptureDecoration.window(bounds: bounds, area: area, note: hint)
        default:
            let area = selection.rect
            let lens = dragging || area.isEmpty || selection.handles.contains { handle in
                guard let pointer else { return false }
                return hypot(pointer.x - handle.x, pointer.y - handle.y) <= 14
            }
            CaptureDecoration.selection(bounds: bounds, area: area, handles: selection.handles, image: image,
                                        pointer: lens ? pointer : nil, action: picker.actionTitle, note: hint,
                                        recording: picker.forRecording, dragging: dragging)
        }
    }
}

/// The frozen picker and the live, click-through recording indicator share top-left coordinates.
/// Everything here is drawn outside the video pipeline.
@MainActor
enum CaptureDecoration {
    // Resolve against dark Aqua even when AppKit draws over a light desktop.
    private static func dark(_ value: Color) -> NSColor {
        var environment = EnvironmentValues()
        environment.colorScheme = .dark
        let rgb = value.resolve(in: environment)
        return NSColor(srgbRed: CGFloat(rgb.red), green: CGFloat(rgb.green), blue: CGFloat(rgb.blue), alpha: 1)
    }
    static let surface = dark(.captureSurface)
    static let highlight = dark(.captureAccent)
    static let recordingInk = dark(.captureRecording)
    static let paused = dark(.capturePaused)
    private static let windowFill = highlight.withAlphaComponent(0.28)

    // The background may be solid white or black, including during a live recording.
    private static func outline(_ path: NSBezierPath, width: CGFloat, ink: NSColor? = nil) {
        surface.setStroke()
        path.lineWidth = width + 2
        path.stroke()
        (ink ?? highlight).setStroke()
        path.lineWidth = width
        path.stroke()
    }

    // Flipped view coordinates. The size label sits above the selection.
    private static let labelHeight: CGFloat = 30
    private static let labelGap: CGFloat = 7

    static func toolbarInset(in bounds: CGRect, size: CGSize, avoiding area: CGRect) -> CGFloat {
        let gap: CGFloat = 12
        let edge: CGFloat = 8
        let rest = max(edge, min(52, bounds.height - size.height - edge))
        guard !area.isEmpty, size.height > 0 else { return rest }
        let below = bounds.maxY - area.maxY - gap - size.height
        if below >= edge { return below }
        let above = area.minY - labelHeight - labelGap - gap
        if above - size.height >= bounds.minY + edge { return bounds.maxY - above }
        // A nearly full-height selection has no clear strip. Preserve access to the toolbar.
        return rest
    }

    private static func shade(_ bounds: CGRect, outside area: CGRect) {
        let path = NSBezierPath(rect: bounds)
        path.windingRule = .evenOdd
        if !area.isEmpty { path.appendRect(area) }
        NSColor(white: 0.09, alpha: 0.53).setFill()
        path.fill()
    }

    /// Window mode tints the hovered window instead of dimming everything else.
    static func window(bounds: CGRect, area: CGRect, note: (String, String)?) {
        guard !area.isEmpty else {
            if let note {
                label(note.0, hint: note.1, relativeTo: CGRect(x: bounds.midX, y: 90, width: 0, height: 0),
                      in: bounds, centered: true)
            }
            return
        }
        let path = NSBezierPath(roundedRect: area, xRadius: 10, yRadius: 10)
        windowFill.setFill()
        path.fill()
        outline(path, width: 3)
        if let note { label(note.0, hint: note.1, relativeTo: area, in: bounds, centered: true, middle: true) }
    }

    /// Full-screen mode marks the whole display with an inset accent border.
    static func display(bounds: CGRect, note: (String, String)?) {
        let border = NSBezierPath(roundedRect: bounds.insetBy(dx: 7.5, dy: 7.5), xRadius: 6, yRadius: 6)
        outline(border, width: 3)
        if let note { label(note.0, hint: note.1, relativeTo: bounds, in: bounds, centered: true, middle: true) }
    }

    static func selection(bounds: CGRect, area: CGRect, handles: [CGPoint], image: CGImage,
                          pointer: CGPoint?, action: String, note: (String, String)? = nil, recording: Bool = false,
                          dragging: Bool = false) {
        shade(bounds, outside: area)
        if !area.isEmpty {
            outline(NSBezierPath(rect: area), width: 1.5, ink: recording ? recordingInk : .white)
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
            let hint = dragging ? local("Drag to select", "拖动选区")
                : "↩ \(action)  ·  " + local("double-click", "双击")
            label(note?.0 ?? size, hint: note?.1 ?? hint, relativeTo: area, in: bounds,
                  tint: recording ? recordingInk : highlight)
        } else {
            let hint = local("Drag to select  ·  Arrows to move  ·  ⌥ Arrows to resize",
                             "拖动选区  ·  方向键移动  ·  ⌥ 方向键调整大小")
            label(note?.0 ?? hint, hint: note?.1 ?? "", relativeTo: CGRect(x: bounds.midX, y: 90, width: 0, height: 0), in: bounds, centered: true)
        }
        if let pointer, bounds.contains(pointer) { magnify(pointer, image: image, in: bounds) }
    }

    /// Scrolling capture strokes just outside the area, so the border never covers captured content.
    static func scrollOutline(_ area: CGRect) {
        let border = NSBezierPath(roundedRect: area.insetBy(dx: -2, dy: -2), xRadius: 3, yRadius: 3)
        outline(border, width: 2)
    }

    /// The live indicator only outlines the area. Nothing dims the screen, so the menu bar,
    /// Dock and other windows stay usable. `top` is the menu bar height, which the label never covers.
    static func recording(bounds: CGRect, area: CGRect, pixels: CGSize, fps: Int, paused: Bool, top: CGFloat = 0) {
        let color = paused ? Self.paused : recordingInk
        let border = NSBezierPath(roundedRect: area.insetBy(dx: 2, dy: 2), xRadius: 5, yRadius: 5)
        if paused { border.setLineDash([8, 6], count: 2, phase: 0) }
        outline(border, width: 2, ink: color)
        // The control bar shows the state too, so the label is omitted when it cannot sit above the area.
        guard recordingLabelFits(above: area, top: top) else { return }
        let status = paused ? local("PAUSED", "已暂停") : "REC"
        label("\(status) · \(Int(pixels.width)) × \(Int(pixels.height)) · \(fps) fps",
              relativeTo: area, in: bounds, dot: color)
    }

    /// The 26 pt label and its 7 pt gap fit between the menu bar and the top of the area.
    static func recordingLabelFits(above area: CGRect, top: CGFloat) -> Bool {
        area.minY - 26 - 7 >= top + 6
    }

    static func label(_ text: String, hint: String = "", relativeTo area: CGRect, in bounds: CGRect,
                      centered: Bool = false, middle: Bool = false, dot: NSColor? = nil, tint: NSColor? = nil) {
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let title = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.white])
        if !hint.isEmpty {
            title.append(NSAttributedString(string: "  " + hint, attributes: [.font: font, .foregroundColor: tint ?? highlight]))
        }
        let size = title.size()
        let width = ceil(size.width) + (dot == nil ? 20 : 36)
        let height: CGFloat = dot == nil ? labelHeight : 26
        let ideal = centered ? area.midX - width / 2 : area.minX
        let x = max(6, min(bounds.maxX - width - 6, ideal))
        let preferred = middle ? area.midY - height / 2
            : area.minY < height + 12 ? area.minY + 9 : area.minY - height - labelGap
        let y = max(6, min(bounds.maxY - height - 6, preferred))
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
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), .foregroundColor: NSColor.white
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
        view = RecordingMask(size: screen.frame.size, area: area, pixels: pixels, fps: fps,
                             top: max(0, screen.frame.maxY - screen.visibleFrame.maxY))
        // Just below the control bar's level, so the bar always stays on top.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue - 1)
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
    let top: CGFloat
    override var isFlipped: Bool { true }

    init(size: CGSize, area: CGRect, pixels: CGSize, fps: Int, top: CGFloat) {
        self.area = area
        self.pixels = pixels
        self.fps = fps
        self.top = top
        super.init(frame: CGRect(origin: .zero, size: size))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        dirtyRect.fill(using: .copy)
        CaptureDecoration.recording(bounds: bounds, area: area, pixels: pixels, fps: fps, paused: paused, top: top)
    }
}
