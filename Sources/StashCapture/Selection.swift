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

    init(size: CGSize, scale: CGFloat) {
        self.size = size
        self.scale = max(1, scale)
    }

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
        origin = point
        initial = rect
        handle = isValid ? handles.firstIndex { abs($0.x - point.x) < 6 && abs($0.y - point.y) < 6 } : nil
        move = isValid && (space || (handle == nil && rect.contains(point)))
        if !move && handle == nil { rect = .zero }
    }

    mutating func drag(_ point: CGPoint) {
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

    mutating func nudge(_ dx: CGFloat, _ dy: CGFloat, resize: Bool) {
        if !isValid {
            rect = CGRect(x: size.width / 4, y: size.height / 4, width: size.width / 2, height: size.height / 2).integral
        }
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
