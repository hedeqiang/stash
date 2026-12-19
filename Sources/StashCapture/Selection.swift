import CoreGraphics

/// Points are snapped to the backing pixel grid, including Option-arrow resizing.
struct Selection {
    let size: CGSize
    let scale: CGFloat
    var rect: CGRect = .zero
    var isValid: Bool { rect.width * scale >= 1 && rect.height * scale >= 1 }
    private var origin = CGPoint.zero
    private var initial = CGRect.zero
    private var move = false
    private var handle: Int?
    private var pan: (start: CGPoint, last: CGPoint, box: CGRect)?
    private var pointerOffset = CGPoint.zero

    init(size: CGSize, scale: CGFloat) {
        self.size = size
        self.scale = max(1, scale)
    }

    /// The current drag draws a new area rather than moving or resizing the old one.
    var isCreating: Bool { !move && handle == nil }

    var handles: [CGPoint] {
        [(rect.minX, rect.minY), (rect.midX, rect.minY), (rect.maxX, rect.minY),
         (rect.maxX, rect.midY), (rect.maxX, rect.maxY), (rect.midX, rect.maxY),
         (rect.minX, rect.maxY), (rect.minX, rect.midY)].map { CGPoint(x: $0, y: $1) }
    }

    var pixels: CGRect {
        let box = rect.applying(.init(scaleX: scale, y: scale))
        return CGRect(x: box.minX.rounded(), y: box.minY.rounded(),
                      width: box.width.rounded(), height: box.height.rounded())
    }

    mutating func begin(_ point: CGPoint, space: Bool) {
        pan = nil
        pointerOffset = .zero
        origin = point
        initial = rect
        // A generous reach, shrunk for small areas so their interior can still be moved.
        let reach = min(12, max(6, min(rect.width, rect.height) / 3))
        handle = isValid ? handles.indices.filter { abs(handles[$0].x - point.x) < reach && abs(handles[$0].y - point.y) < reach }
            .min { hypot(handles[$0].x - point.x, handles[$0].y - point.y) < hypot(handles[$1].x - point.x, handles[$1].y - point.y) }
            : nil
        move = isValid && (space || (handle == nil && rect.contains(point)))
        if !move && handle == nil { rect = .zero }
    }

    mutating func beginPan(at point: CGPoint) {
        guard !move, isValid, pan == nil else { return }
        pan = (point, point, rect)
    }

    mutating func endPan() {
        guard let pan else { return }
        self.pan = nil
        let dx = rect.minX - pan.box.minX, dy = rect.minY - pan.box.minY
        // Keep the drag direction and original handle. At a display edge the
        // pointer may have travelled farther than the box, so rebase it too.
        origin.x += dx
        origin.y += dy
        initial = initial.offsetBy(dx: dx, dy: dy)
        pointerOffset.x += dx - (pan.last.x - pan.start.x)
        pointerOffset.y += dy - (pan.last.y - pan.start.y)
    }

    mutating func drag(_ pointer: CGPoint) {
        if let pan {
            rect = translated(pan.box, pointer.x - pan.start.x, pointer.y - pan.start.y)
            self.pan?.last = pointer
            return
        }
        let point = CGPoint(x: pointer.x + pointerOffset.x, y: pointer.y + pointerOffset.y)
        if move {
            rect = translated(initial, point.x - origin.x, point.y - origin.y)
            return
        }
        var a = origin
        var b = point
        if let handle {
            a = initial.origin
            b = CGPoint(x: initial.maxX, y: initial.maxY)
            if [0, 6, 7].contains(handle) { a.x = point.x }
            if [0, 1, 2].contains(handle) { a.y = point.y }
            if [2, 3, 4].contains(handle) { b.x = point.x }
            if [4, 5, 6].contains(handle) { b.y = point.y }
        }
        a = clamped(a)
        b = clamped(b)
        rect = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y).standardized
    }

    mutating func createIfEmpty() {
        guard !isValid else { return }
        let start = clamped(.init(x: size.width / 4, y: size.height / 4))
        let end = clamped(.init(x: size.width * 0.75, y: size.height * 0.75))
        rect = CGRect(x: start.x, y: start.y, width: end.x - start.x, height: end.y - start.y)
    }

    mutating func nudge(_ dx: CGFloat, _ dy: CGFloat, resize: Bool) {
        createIfEmpty()
        if resize {
            rect.size.width = min(size.width - rect.minX, max(1 / scale, rect.width + dx / scale))
            rect.size.height = min(size.height - rect.minY, max(1 / scale, rect.height + dy / scale))
        } else {
            rect = translated(rect, dx / scale, dy / scale)
        }
    }

    private func translated(_ box: CGRect, _ dx: CGFloat, _ dy: CGFloat) -> CGRect {
        var point = clamped(CGPoint(x: box.minX + dx, y: box.minY + dy))
        point.x = min(point.x, size.width - box.width)
        point.y = min(point.y, size.height - box.height)
        return CGRect(origin: point, size: box.size)
    }

    private func clamped(_ point: CGPoint) -> CGPoint {
        CGPoint(x: min(size.width, max(0, (point.x * scale).rounded() / scale)),
                y: min(size.height, max(0, (point.y * scale).rounded() / scale)))
    }
}
