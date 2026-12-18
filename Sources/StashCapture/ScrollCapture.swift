import ScreenCaptureKit
import SwiftUI

/// Match integer-pixel vertical motion. Ignore sticky navigation and the scrollbar,
/// then cut *inside* the overlap so static headers and footers only occur once.
struct ScrollAssembler {
    enum Change: Equatable {
        case unchanged, appended(Int), noOverlap, limit
    }

    private var strips: [CGImage] = []
    private var last: CGImage
    private var rows: [UInt64]
    private var top = 0
    private(set) var height: Int
    private let heightLimit: Int

    init(first: CGImage) throws {
        last = first
        rows = try Self.signatures(first)
        height = first.height
        // A very wide display must not allocate an unbounded bitmap.
        heightLimit = min(24_000, 64_000_000 / first.width)
    }

    mutating func append(_ image: CGImage) throws -> Change {
        guard image.width == last.width, image.height == last.height else { return .noOverlap }
        let next = try Self.signatures(image)
        if rows == next { return .unchanged }
        guard let delta = Self.displacement(rows, next) else { return .noOverlap }
        if delta == 0 { return .unchanged }
        guard height + delta <= heightLimit else { return .limit }
        let oldEnd = (last.height + delta) / 2
        guard let part = last.cropping(to: CGRect(x: 0, y: top, width: last.width, height: oldEnd - top)),
              let buffer = Self.buffer(width: part.width, height: part.height) else { return .limit }
        // CGImage.cropping retains the entire source surface. Copy only the committed lines.
        buffer.draw(part, in: .init(x: 0, y: 0, width: part.width, height: part.height))
        guard let strip = buffer.makeImage() else { return .limit }
        strips.append(strip)
        top = oldEnd - delta
        last = image
        rows = next
        height += delta
        return .appended(delta)
    }

    func result() -> CGImage? {
        if strips.isEmpty { return last }
        guard let context = Self.buffer(width: last.width, height: height),
              let tail = last.cropping(to: .init(x: 0, y: top, width: last.width, height: last.height - top)) else { return nil }
        var y = height
        for image in strips + [tail] {
            y -= image.height
            context.draw(image, in: CGRect(x: 0, y: y, width: image.width, height: image.height))
        }
        return context.makeImage()
    }

    private static func buffer(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    private static func signatures(_ image: CGImage) throws -> [UInt64] {
        // Constant-width row hashes keep the matcher linear even for a Retina display.
        guard let context = buffer(width: 64, height: image.height), let data = context.data else {
            throw CaptureFailure("Insufficient memory for this area.", "内存不足，请缩小截图范围。")
        }
        context.interpolationQuality = .low
        context.draw(image, in: .init(x: 0, y: 0, width: 64, height: image.height))
        return (0..<image.height).map { y in
            let row = data.advanced(by: y * context.bytesPerRow).assumingMemoryBound(to: UInt64.self)
            var hash: UInt64 = 14695981039346656037
            for x in 1..<30 { hash = (hash ^ row[x]) &* 1099511628211 }
            return hash
        }
    }

    static func displacement(_ old: [UInt64], _ new: [UInt64]) -> Int? {
        let count = old.count
        guard count == new.count, count >= 32 else { return nil }
        var positions: [UInt64: [Int]] = [:]
        for (index, hash) in old.enumerated() where (positions[hash]?.count ?? 0) < 9 {
            positions[hash, default: []].append(index)
        }
        // A repeated card can appear at several offsets. The smallest shift
        // wins a raw vote simply because it has the largest overlap.
        var frequency = [UInt64: Int]()
        for hash in new where positions[hash]?.count == 1 { frequency[hash, default: 0] += 1 }
        var votes: [Int: (total: Int, unique: Int)] = [:]
        var firstChange = count, lastChange = -1
        for (index, hash) in new.enumerated() {
            if old[index] != hash {
                firstChange = min(firstChange, index)
                lastChange = index
            }
            guard let matches = positions[hash], matches.count <= 8 else { continue }
            for previous in matches where previous != index && abs(previous - index) < count * 4 / 5 {
                let offset = previous - index
                votes[offset, default: (0, 0)].total += 1
                if frequency[hash] == 1 { votes[offset]?.unique += 1 }
            }
        }
        // Test both directions. When the user scrolls up, a plausible smaller
        // forward match must not duplicate a row or change the retry baseline.
        let ranked = votes.filter { $0.value.total >= 4 }.sorted { a, b in
            if a.value.unique != b.value.unique { return a.value.unique > b.value.unique }
            if a.value.total != b.value.total { return a.value.total > b.value.total }
            return a.key < b.key
        }
        let candidates = ranked.prefix(16).filter { offset, _ in
            let overlap = count - abs(offset)
            let middle = (overlap / 4)..<(overlap * 3 / 4)
            let oldStart = max(0, offset), newStart = max(0, -offset)
            let matched = middle.reduce(0) { $0 + (old[oldStart + $1] == new[newStart + $1] ? 1 : 0) }
            return matched * 10 >= middle.count * 9
        }
        // Require independent evidence to break a tie between repeating patterns.
        if let best = candidates.first, best.value.unique >= 4,
           best.value.unique > (candidates.dropFirst().first?.value.unique ?? 0) {
            return best.key > 0 ? best.key : nil
        }
        // Ignore a small, local hover animation. Sparse changes spread across
        // the viewport could instead be entirely new IDs after a large jump.
        if lastChange - firstChange < count / 20 { return 0 }
        guard candidates.count == 1, let only = candidates.first, only.key > 0 else { return nil }
        return only.key
    }
}

@MainActor
final class ScrollCapture: ObservableObject {
    var completion: (CGImage?) -> Void = { _ in }
    @Published var height = 0
    @Published var warning: String?
    @Published var limited = false
    @Published private(set) var finishing = false
    private var worker: Task<Void, Never>?
    private let controls = CapturePanel()
    private var outline: ScrollOutline?
    private var assembler: ScrollAssembler?
    private var sample: (@MainActor () async throws -> CGImage)?

    func start(_ source: CaptureSource, content: SCShareableContent) async throws {
        let apps = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = source.filter(excluding: apps)
        let config = source.configuration(filter, cursor: false)
        guard config.height >= 64, config.width >= 64 else {
            throw CaptureFailure("Select an area at least 64 × 64 pixels.", "请选择至少 64 × 64 像素的范围。")
        }
        let first = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        try Task.checkCancellation()
        try start(first: first) {
            try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        }
        outline = ScrollOutline(source)
        controls.show(at: source.controlPosition, screen: source.screen, bar: true, around: source.screenArea) {
            ScrollControls(session: self)
        }
    }

    func start(first: CGImage, sample: @escaping @MainActor () async throws -> CGImage) throws {
        assembler = try ScrollAssembler(first: first)
        height = first.height
        self.sample = sample
        poll()
    }

    func bringForward() {
        outline?.bringForward()
        if controls.isVisible { controls.orderFrontRegardless() }
    }

    func retry() {
        guard !finishing, !limited, warning != nil, assembler != nil else { return }
        warning = nil
        poll()
    }

    private func poll() {
        worker = Task {
            var misses = 0
            while !Task.isCancelled && warning == nil {
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled else { return }
                if await appendSample(allowMiss: misses < 2) { misses = 0 }
                else { misses += 1 }
            }
        }
    }

    private func appendSample(allowMiss: Bool) async -> Bool {
        guard let sample else { return false }
        do {
            let frame = try await sample()
            try Task.checkCancellation()
            switch try assembler?.append(frame) {
            case .unchanged, .appended:
                height = assembler?.height ?? height
                return true
            case .noOverlap:
                if !allowMiss {
                    warning = local("No overlap. Scroll back, then retry.", "未匹配到重叠区域，请向上滚回后重试。")
                }
            case .limit:
                limited = true
                warning = local("Size limit reached. Keep captured part.", "已达长度上限，请保留已截部分。")
            case nil: break
            }
        } catch {
            if !Task.isCancelled {
                warning = local("Capture failed. Retry or keep captured part.", "截取失败。请重试或保留已截部分。")
            }
        }
        return false
    }

    @discardableResult
    func finish() -> Task<Void, Never>? {
        guard !finishing, assembler != nil else { return nil }
        finishing = true
        let previous = worker
        previous?.cancel()
        worker = Task {
            defer { finishing = false }
            await previous?.value
            guard !Task.isCancelled else { return }
            // Done can land between two 180 ms samples. Take the last frame
            // once, unless the user explicitly chose Keep after a failure.
            if warning == nil {
                guard await appendSample(allowMiss: false) else { return }
            }
            guard let assembler, !Task.isCancelled else { return }
            let image = await Task.detached(priority: .userInitiated) { assembler.result() }.value
            guard !Task.isCancelled else { return }
            guard let image else {
                limited = true
                warning = local("Not enough memory. Try keeping again.", "内存不足，请再次尝试保留。")
                return
            }
            cancel()
            completion(image)
        }
        return worker
    }

    func cancel() {
        worker?.cancel()
        worker = nil
        assembler = nil
        sample = nil
        controls.orderOut(nil)
        controls.contentView = nil
        outline?.dismiss()
        outline = nil
    }

    var status: String {
        if finishing { return local("Finishing…", "正在拼接…") }
        if let warning { return warning }
        return local("Scroll or press ↓ to extend · \(height.formatted()) px so far",
                     "滚动或按 ↓ 继续延长 · 已截取 \(height.formatted()) px")
    }
}

/// Marks the captured region while the user scrolls. Stash is excluded from
/// the samples and the window ignores the mouse, so scrolling reaches the app below.
@MainActor
private final class ScrollOutline {
    private let panel = CapturePanel()

    init?(_ source: CaptureSource) {
        guard let screen = source.screen else { return nil }
        panel.ignoresMouseEvents = true
        panel.isMovableByWindowBackground = false
        panel.hasShadow = false
        panel.setAccessibilityElement(false)
        panel.setFrame(screen.frame, display: false)
        panel.contentView = OutlineView(size: screen.frame.size, area: source.area)
        panel.orderFrontRegardless()
    }

    func bringForward() { panel.orderFrontRegardless() }

    func dismiss() {
        panel.orderOut(nil)
        panel.contentView = nil
    }

    private final class OutlineView: NSView {
        let area: CGRect
        override var isFlipped: Bool { true }

        init(size: CGSize, area: CGRect) {
            self.area = area
            super.init(frame: CGRect(origin: .zero, size: size))
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func draw(_ dirtyRect: NSRect) {
            NSColor.clear.setFill()
            dirtyRect.fill(using: .copy)
            // Stroke just outside the area so the border never covers captured content.
            let border = NSBezierPath(roundedRect: area.insetBy(dx: -2, dy: -2), xRadius: 3, yRadius: 3)
            border.lineWidth = 2
            CaptureDecoration.highlight.setStroke()
            border.stroke()
        }
    }
}

private struct ScrollControls: View {
    @ObservedObject var session: ScrollCapture

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.down").font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.captureAccentLight).accessibilityHidden(true)
            // A fixed width keeps the panel from clipping a warning or the Retry button.
            HStack(spacing: 8) {
                Text(session.status).monospacedDigit()
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if session.warning != nil && !session.limited {
                    Button(local("Retry", "重试")) { session.retry() }
                        .buttonStyle(CaptureActionButton()).disabled(session.finishing)
                }
            }.frame(width: 340)
            Rectangle().fill(.white.opacity(0.14)).frame(width: 1, height: 22).padding(.horizontal, 2)
            Button(local("Cancel", "取消")) { session.completion(nil) }
                .buttonStyle(CaptureActionButton())
            Button(session.warning == nil ? local("Done", "完成") : local("Keep", "保留")) { session.finish() }
                .buttonStyle(CaptureActionButton(primary: true)).disabled(session.finishing)
        }
        .padding(.leading, 8)
        .captureBar()
    }
}
