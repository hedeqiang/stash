import SwiftUI
import Carbon.HIToolbox

struct CanvasHost: NSViewRepresentable {
    @ObservedObject var session: EditingSession

    func makeNSView(context: Context) -> MarkupCanvas { MarkupCanvas(session) }
    func updateNSView(_ nsView: MarkupCanvas, context: Context) {
        nsView.needsDisplay = true
        nsView.syncTextField()
        nsView.window?.invalidateCursorRects(for: nsView)
        nsView.updateAccessibility()
    }
}

struct Viewport {
    let scale: CGFloat
    let origin: CGPoint
    let inset: CGPoint
    let crop: CGRect

    init(_ composition: Composition, in bounds: CGRect, zoom: CGFloat, pan: CGSize) {
        let canvas = composition.size
        let fit = max(0.001, min((bounds.width - min(172, bounds.width * 0.16)) / canvas.width,
                                 (bounds.height - min(132, bounds.height * 0.18)) / canvas.height))
        scale = fit * (zoom > 0 ? zoom : 1)
        origin = CGPoint(x: bounds.midX - canvas.width * scale / 2 + pan.width,
                         y: bounds.midY - canvas.height * scale / 2 + pan.height)
        inset = composition.inset
        crop = composition.crop
    }

    func pixel(_ view: CGPoint) -> CGPoint {
        CGPoint(x: (view.x - origin.x) / scale - inset.x, y: (view.y - origin.y) / scale - inset.y)
    }

    func point(_ pixel: CGPoint) -> CGPoint {
        CGPoint(x: (pixel.x + inset.x) * scale + origin.x, y: (pixel.y + inset.y) * scale + origin.y)
    }

    func visiblePixels(in bounds: CGRect) -> CGRect {
        let area = CGRect(origin: pixel(bounds.origin),
                          size: CGSize(width: bounds.width / scale, height: bounds.height / scale))
        return area.integral.intersection(crop)
    }
}

private extension CGRect {
    var corners: [CGPoint] {
        [CGPoint(x: minX, y: minY), CGPoint(x: maxX, y: minY),
         CGPoint(x: maxX, y: maxY), CGPoint(x: minX, y: maxY)]
    }
}

/// Keeps a single line of text vertically centred, both drawn and while editing.
private final class CenteredTextCell: NSTextFieldCell {
    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        let base = super.drawingRect(forBounds: rect)
        guard let font else { return base }
        let line = ceil(font.ascender - font.descender + font.leading)
        let inset = max(0, (base.height - line) / 2)
        return base.insetBy(dx: 0, dy: inset)
    }
}

@MainActor
final class MarkupCanvas: NSView, NSTextFieldDelegate {
    private enum Drag {
        case pan(CGPoint, CGSize), draw(Layer), move(Layer, CGPoint), resize(Layer, Int)
    }

    let session: EditingSession
    private var drag: Drag?
    private var draft: Layer? {
        didSet { session.hasMaskDraft = draft?.tool.isMask == true }
    }
    private var holdingSpace = false
    private var endingTextEdit = false
    private lazy var textField: NSTextField = {
        let field = NSTextField(string: "")
        field.cell = CenteredTextCell(textCell: "")
        field.isEditable = true
        field.isSelectable = true
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = true
        field.focusRingType = .none
        field.alignment = .center
        field.usesSingleLineMode = true
        field.lineBreakMode = .byClipping
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.wantsLayer = true
        field.layer?.masksToBounds = true
        field.delegate = self
        field.setAccessibilityLabel(L("Annotation text", "标注文字"))
        field.setAccessibilityHelp(L("Return applies, Escape cancels.", "按回车应用，按 Esc 取消。"))
        return field
    }()
    private var lastAccessibilityValue = ""
    private var viewport: Viewport {
        Viewport(session.renderer.composition, in: bounds, zoom: session.magnification, pan: session.pan)
    }

    init(_ session: EditingSession) {
        self.session = session
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L("Image canvas", "标注画布"))
        setAccessibilityHelp(L("X then Return adds a redaction. Arrows move, Shift resizes, Option steps by ten. Command brackets switch layers. Command slash lists shortcuts.",
                              "按 X 再按回车添加遮盖。方向键移动，按住 Shift 调整大小，按住 Option 每次调整十像素。Command 加方括号切换图层，Command 加斜杠查看快捷键。"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func accessibilityValue() -> Any? {
        guard let layer = session.selected else {
            return session.tool.name + L(", no layer selected", "，未选择图层")
        }
        let box = layer.box.integral
        let state = layer.visible ? L("shown", "显示") : L("hidden", "隐藏")
        let position = "X \(Int(box.minX)), Y \(Int(box.minY))"
        return "\(layer.tool.name), \(state), \(position), " +
            L("width \(Int(box.width)), height \(Int(box.height)) pixels",
              "宽 \(Int(box.width))，高 \(Int(box.height)) 像素")
    }

    func updateAccessibility() {
        guard let value = accessibilityValue() as? String, value != lastAccessibilityValue else { return }
        lastAccessibilityValue = value
        NSAccessibility.post(element: self, notification: .valueChanged)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.initialFirstResponder = self
        window?.makeFirstResponder(self)
    }

    override func resetCursorRects() {
        let cursor: NSCursor = holdingSpace ? .openHand : (session.tool == .select ? .arrow : .crosshair)
        addCursorRect(bounds, cursor: cursor)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        let view = viewport
        var current = session.markup
        if let draft, draft.tool != .crop { current.put(draft) }
        if let editing = session.editingTextID { current.layers.removeAll { $0.id == editing } }
        c.saveGState()
        c.translateBy(x: view.origin.x, y: view.origin.y)
        c.scaleBy(x: view.scale, y: view.scale)
        let render = Renderer(session.image, current)
        if current.backdrop.paper != nil && current.backdrop.padding > 0 {
            let radius = min(16 / view.scale, current.backdrop.padding)
            c.addPath(CGPath(roundedRect: CGRect(origin: .zero, size: render.composition.size),
                             cornerWidth: radius, cornerHeight: radius, transform: nil))
            c.clip()
        }
        render.draw(in: c)
        c.restoreGState()
        if !session.suggestions.isEmpty {
            c.saveGState()
            c.setStrokeColor(Ink.paints[1].color.cgColor)
            c.setLineWidth(2)
            c.setLineDash(phase: 0, lengths: [5, 3])
            for box in session.suggestions {
                let region = box.intersection(view.crop)
                if region.isEmpty { continue }
                c.stroke(CGRect(origin: view.point(region.origin),
                                size: CGSize(width: region.width * view.scale, height: region.height * view.scale)))
            }
            c.restoreGState()
        }
        // The selection is what colours, widths, arrows and Delete act on, so it is
        // always visible. Handles appear only where dragging them works: the Select tool.
        if let layer = draft ?? (session.editingText ? nil : session.selected), layer.visible {
            let corners = layer.box.corners.map(view.point)
            let rect = CGRect(x: corners[0].x, y: corners[0].y,
                              width: corners[2].x - corners[0].x, height: corners[2].y - corners[0].y)
            let handles = draft != nil || session.tool == .select
            c.saveGState()
            c.setLineWidth(handles ? 1.5 : 1)
            c.setStrokeColor(Ink.paints[0].color.withAlphaComponent(handles ? 1 : 0.85).cgColor)
            c.setLineDash(phase: 0, lengths: handles ? [5, 3] : [3, 3])
            // Without handles, keep the outline clear of the layer's own stroke.
            let stroke = layer.width * (layer.tool == .highlight ? 5 : 1) * view.scale / 2
            let margin = layer.tool.isMask || layer.tool == .text || layer.tool == .counter ? 3 : stroke + 3
            c.stroke(handles ? rect : rect.insetBy(dx: -margin, dy: -margin))
            if handles {
                c.setLineDash(phase: 0, lengths: [])
                c.setFillColor(CGColor(gray: 1, alpha: 1))
                for p in corners {
                    c.addEllipse(in: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8))
                    c.drawPath(using: .fillStroke)
                }
            }
            c.restoreGState()
        }
    }

    private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    // MARK: Inline text

    /// The field while text is being typed on the canvas.
    var inlineTextField: NSTextField? { textField.superview === self ? textField : nil }
    var typedText: String? { inlineTextField?.stringValue }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncTextField()
    }

    /// Show, move or remove the text field so it covers the label at the current zoom.
    func syncTextField() {
        guard session.editingText, let geometry = session.textGeometry(for: session.text) else {
            // AppKit is still ending the edit. Remove the field once it has finished.
            if textField.superview != nil && !endingTextEdit {
                if textField.currentEditor() != nil { textField.abortEditing() }
                textField.removeFromSuperview()
            }
            return
        }
        let view = viewport
        let origin = view.point(geometry.box.origin)
        let ink = session.editingTextInk
        let font = NSFont.systemFont(ofSize: max(4, geometry.fontSize * view.scale), weight: .semibold)
        textField.frame = CGRect(x: origin.x, y: origin.y, width: max(24, geometry.box.width * view.scale),
                                 height: max(12, geometry.box.height * view.scale))
        textField.layer?.cornerRadius = min(6, geometry.box.width / 2, geometry.box.height / 2) * view.scale
        textField.backgroundColor = ink.color
        textField.textColor = ink.contrasting
        if textField.font != font {
            textField.font = font
            textField.placeholderAttributedString = NSAttributedString(string: L("Text", "文字"), attributes: [
                .font: font, .foregroundColor: ink.contrasting.withAlphaComponent(0.55)
            ])
        }
        (textField.currentEditor() as? NSTextView)?.insertionPointColor = ink.contrasting
        if textField.superview !== self { addSubview(textField) }
        if textField.currentEditor() == nil {
            textField.stringValue = session.text
            window?.makeFirstResponder(textField)
            (textField.currentEditor() as? NSTextView)?.insertionPointColor = ink.contrasting
        }
    }

    func controlTextDidChange(_ notification: Notification) {
        session.text = textField.stringValue
        syncTextField()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertLineBreak(_:)):
            guard !textView.hasMarkedText() else { return false }
            session.commitText()
        case #selector(NSResponder.cancelOperation(_:)):
            session.cancelText()
        default:
            return false
        }
        return true
    }

    /// Clicking elsewhere or choosing a tool applies the text, as Return does.
    func controlTextDidEndEditing(_ notification: Notification) {
        guard session.editingText else { return }
        endingTextEdit = true
        session.text = textField.stringValue
        session.finishText(refocus: false)
        endingTextEdit = false
        DispatchQueue.main.async { [weak self] in self?.syncTextField() }
    }

    /// Keep the selected layer in view as it moves at high magnification.
    func revealSelection() {
        guard let layer = session.selected, layer.visible, !bounds.isEmpty else { return }
        let view = viewport
        let box = layer.box.insetBy(dx: -1, dy: -1).intersection(view.crop)
        guard !box.isEmpty else { return }
        let start = view.point(box.origin)
        let end = view.point(CGPoint(x: box.maxX, y: box.maxY))
        func shift(_ a: CGFloat, _ b: CGFloat, in range: ClosedRange<CGFloat>) -> CGFloat {
            if b - a > range.upperBound - range.lowerBound {
                if b < range.lowerBound || a > range.upperBound {
                    return (range.lowerBound + range.upperBound - a - b) / 2
                }
                return 0
            }
            return max(0, range.lowerBound - a) + min(0, range.upperBound - b)
        }
        let dx = shift(start.x, end.x, in: 10...max(10, bounds.width - 10))
        let dy = shift(start.y, end.y, in: 10...max(10, bounds.height - 48))
        if dx != 0 || dy != 0 {
            session.pan = CGSize(width: session.pan.width + dx, height: session.pan.height + dy)
        }
    }

    override func mouseDown(with event: NSEvent) {
        session.showingShortcuts = false
        window?.makeFirstResponder(self)
        let location = point(event), view = viewport
        let p = view.pixel(location)
        if holdingSpace || event.modifierFlags.contains(.option) {
            drag = .pan(location, session.pan)
        } else if session.tool == .select || event.modifierFlags.contains(.command) {
            let tolerance = 7 / view.scale
            if let layer = session.selected, layer.visible,
               let index = layer.box.corners.firstIndex(where: { hypot($0.x - p.x, $0.y - p.y) <= tolerance }) {
                drag = .resize(layer, index)
                return
            }
            let hit = session.annotations.reversed().first {
                $0.visible && $0.tool != .crop && $0.box.insetBy(dx: -tolerance, dy: -tolerance).contains(p)
            }
            session.select(hit)
            if let hit {
                if event.clickCount == 2 && hit.tool == .text { session.askText(hit) }
                else { drag = .move(hit, p) }
            }
        } else if session.tool == .text, let label = session.annotations.reversed().first(where: {
            $0.visible && $0.tool == .text && $0.box.contains(p)
        }) {
            // The Text tool edits a label it lands on instead of stacking a new one.
            session.selection = label.id
            session.askText(label)
        } else if view.crop.contains(p) {
            if session.tool == .text || session.tool == .counter {
                session.add(at: p)
            } else {
                let layer = Layer(tool: session.tool, points: [p], ink: session.ink, width: session.width)
                drag = .draw(layer)
            }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag else { return }
        let location = point(event), view = viewport
        var p = view.pixel(location)
        let snap = event.modifierFlags.contains(.shift)
        switch drag {
        case .pan(let base, let pan):
            session.pan = CGSize(width: pan.width + location.x - base.x, height: pan.height + location.y - base.y)
        case .move(let layer, let start):
            draft = layer.moved(by: CGSize(width: p.x - start.x, height: p.y - start.y))
        case .resize(let layer, let handle):
            let corners = layer.box.corners
            let other = corners[(handle + 2) % 4]
            let left = handle == 0 || handle == 3 ? p.x : other.x
            let top = handle < 2 ? p.y : other.y
            let width = (handle == 0 || handle == 3 ? -1 : 1) * (p.x - other.x)
            let height = (handle < 2 ? -1 : 1) * (p.y - other.y)
            draft = layer.resized(to: CGRect(x: left, y: top, width: width, height: height))
        case .draw(var layer):
            let first = layer.points[0]
            let dx = p.x - first.x, dy = p.y - first.y
            if snap {
                let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4)
                p = CGPoint(x: first.x + cos(angle) * hypot(dx, dy), y: first.y + sin(angle) * hypot(dx, dy))
            }
            if layer.tool.isStroke && !snap, let previous = draft {
                layer.points = previous.points
            }
            if layer.tool == .arrow, event.modifierFlags.contains(.control), !snap {
                layer.points.append(CGPoint(x: (first.x + p.x) / 2 + dy * 0.23,
                                            y: (first.y + p.y) / 2 - dx * 0.23))
            }
            layer.points.append(p)
            draft = layer
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if let layer = draft, layer.box.width + layer.box.height > 1,
           layer.canPlace(in: viewport.crop) {
            session.edit { $0.put(layer) }
            session.selection = layer.id
            if layer.tool == .crop { session.fit() }
        } else if case .draw = drag {
            // A click that draws nothing deselects, as it does with the Select tool.
            session.selection = nil
        }
        draft = nil
        drag = nil
        needsDisplay = true
    }

    override func magnify(with event: NSEvent) { session.zoom(1 + event.magnification) }
    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) {
            session.zoom(exp(event.scrollingDeltaY * 0.01))
        } else {
            session.pan.width += event.scrollingDeltaX
            session.pan.height += event.scrollingDeltaY
        }
    }

    override func keyDown(with event: NSEvent) {
        guard !session.editingText, event.modifierFlags.intersection([.control, .command]).isEmpty else {
            super.keyDown(with: event)
            return
        }
        let code = Int(event.keyCode)
        if session.showingShortcuts {
            session.showingShortcuts = false
            if code == kVK_Escape { return }
        }
        switch code {
        case kVK_Space:
            holdingSpace = true
            window?.invalidateCursorRects(for: self)
        case kVK_Escape:
            // Esc backs out one step: a drag or draft, then the selection, and only then the tool.
            if drag == nil && draft == nil {
                if session.selection == nil { session.choose(.select) } else { session.selection = nil }
            }
            drag = nil
            draft = nil
            needsDisplay = true
        case kVK_Delete, kVK_ForwardDelete: session.removeSelected()
        case kVK_Return, kVK_ANSI_KeypadEnter:
            var area = viewport.visiblePixels(in: bounds)
            if area.isEmpty {
                session.fit()
                area = viewport.crop
            }
            session.add(at: CGPoint(x: area.midX, y: area.midY), keyboardArea: area)
        case kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow:
            let step: CGFloat = event.modifierFlags.contains(.option) ? 10 : 1
            let dx: CGFloat = code == kVK_LeftArrow ? -step : (code == kVK_RightArrow ? step : 0)
            let dy: CGFloat = code == kVK_UpArrow ? -step : (code == kVK_DownArrow ? step : 0)
            guard let layer = session.selected else {
                session.pan.width -= dx * 10
                session.pan.height -= dy * 10
                return
            }
            var next = layer.moved(by: CGSize(width: dx, height: dy))
            if event.modifierFlags.contains(.shift) {
                var rect = layer.box
                rect.size.width = max(1, rect.width + dx)
                rect.size.height = max(1, rect.height + dy)
                next = layer.resized(to: rect)
            }
            // Nudging edits the visible selection in place and never changes the tool.
            if next.canPlace(in: viewport.crop) {
                session.edit { $0.put(next) }
                revealSelection()
            }
        default:
            if event.modifierFlags.intersection([.option, .shift]).isEmpty,
               let key = event.charactersIgnoringModifiers?.lowercased(),
               session.applyToolShortcut(key) { return }
            super.keyDown(with: event)
        }
    }

    override func keyUp(with event: NSEvent) {
        if Int(event.keyCode) == kVK_Space {
            holdingSpace = false
            window?.invalidateCursorRects(for: self)
        } else { super.keyUp(with: event) }
    }
}
