import SwiftUI
import Carbon.HIToolbox

struct CanvasHost: NSViewRepresentable {
    @ObservedObject var session: EditingSession

    func makeNSView(context: Context) -> MarkupCanvas { MarkupCanvas(session) }
    func updateNSView(_ nsView: MarkupCanvas, context: Context) {
        nsView.needsDisplay = true
        nsView.window?.invalidateCursorRects(for: nsView)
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
}

private extension CGRect {
    var corners: [CGPoint] {
        [CGPoint(x: minX, y: minY), CGPoint(x: maxX, y: minY),
         CGPoint(x: maxX, y: maxY), CGPoint(x: minX, y: maxY)]
    }
}

@MainActor
final class MarkupCanvas: NSView {
    private enum Drag {
        case pan(CGPoint, CGSize), draw(Layer), move(Layer, CGPoint), resize(Layer, Int)
    }

    let session: EditingSession
    private var drag: Drag?
    private var draft: Layer? {
        didSet { session.hasMaskDraft = draft?.tool.isMask == true }
    }
    private var holdingSpace = false
    private var viewport: Viewport {
        Viewport(session.renderer.composition, in: bounds, zoom: session.magnification, pan: session.pan)
    }

    init(_ session: EditingSession) {
        self.session = session
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L("Image canvas. Return inserts a layer. Command brackets switch layers. Arrow keys move, Shift resizes.",
                               "标注画布。回车插入图层，⌘[ 和 ⌘] 切换图层，方向键移动，按住 Shift 调整大小。"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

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
        let layer = draft ?? (session.tool == .select ? session.selected : nil)
        if let layer, layer.visible {
            let corners = layer.box.corners.map(view.point)
            let rect = CGRect(x: corners[0].x, y: corners[0].y,
                              width: corners[2].x - corners[0].x, height: corners[2].y - corners[0].y)
            c.setLineWidth(1.5)
            c.setStrokeColor(Ink.paints[0].color.cgColor)
            c.setLineDash(phase: 0, lengths: [5, 3])
            c.stroke(rect)
            c.setLineDash(phase: 0, lengths: [])
            c.setFillColor(CGColor(gray: 1, alpha: 1))
            for p in corners {
                c.addEllipse(in: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8))
                c.drawPath(using: .fillStroke)
            }
        }
    }

    private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    override func mouseDown(with event: NSEvent) {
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
        let code = Int(event.keyCode)
        switch code {
        case kVK_Space:
            holdingSpace = true
            window?.invalidateCursorRects(for: self)
        case kVK_Escape:
            if drag == nil { session.choose(.select); session.selection = nil }
            drag = nil
            draft = nil
            needsDisplay = true
        case kVK_Delete, kVK_ForwardDelete: session.removeSelected()
        case kVK_Return, kVK_ANSI_KeypadEnter:
            let crop = viewport.crop
            session.add(at: CGPoint(x: crop.midX, y: crop.midY))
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
            if next.canPlace(in: viewport.crop) {
                session.edit { $0.put(next) }
            }
        default:
            if !event.modifierFlags.intersection([.control, .command, .option]).isEmpty {
                super.keyDown(with: event)
            } else if let tool = Tool.allCases.first(where: { $0.key == event.charactersIgnoringModifiers?.lowercased() }) {
                session.choose(tool)
            } else { super.keyDown(with: event) }
        }
    }

    override func keyUp(with event: NSEvent) {
        if Int(event.keyCode) == kVK_Space {
            holdingSpace = false
            window?.invalidateCursorRects(for: self)
        } else { super.keyUp(with: event) }
    }
}
