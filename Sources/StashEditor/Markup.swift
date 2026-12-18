import AppKit

enum Tool: String, Codable, CaseIterable, Identifiable {
    case select, arrow, rectangle, ellipse, text, pen, mosaic, blur, conceal, counter, highlight, crop

    var id: String { rawValue }

    var name: String {
        switch self {
        case .select: return L("Select", "选择")
        case .arrow: return L("Arrow", "箭头")
        case .rectangle: return L("Rectangle", "矩形")
        case .ellipse: return L("Ellipse", "椭圆")
        case .text: return L("Text", "文字")
        case .pen: return L("Pen", "画笔")
        case .mosaic: return L("Mosaic", "马赛克")
        case .blur: return L("Blur", "模糊")
        case .conceal: return L("Redact", "遮盖")
        case .counter: return L("Counter", "编号")
        case .highlight: return L("Highlighter", "荧光笔")
        case .crop: return L("Crop", "裁剪")
        }
    }

    var symbol: String {
        switch self {
        case .select: return "cursorarrow"
        case .arrow: return "arrow.up.right"
        case .rectangle: return "rectangle"
        case .ellipse: return "oval"
        case .text: return "textformat.size"
        case .pen: return "pencil.tip"
        case .mosaic: return "square.grid.2x2"
        case .blur: return "drop"
        case .conceal: return "rectangle.fill"
        case .counter: return "1.circle"
        case .highlight: return "highlighter"
        case .crop: return "crop"
        }
    }

    var key: String {
        switch self {
        case .select: return "v"
        case .arrow: return "a"
        case .rectangle: return "r"
        case .ellipse: return "o"
        case .text: return "t"
        case .pen: return "p"
        case .mosaic: return "m"
        case .blur: return "b"
        case .conceal: return "x"
        case .counter: return "n"
        case .highlight: return "h"
        case .crop: return "c"
        }
    }

    var isStroke: Bool { self == .pen || self == .highlight }
    var isMask: Bool { self == .mosaic || self == .blur || self == .conceal }
}

struct Ink: Equatable, Codable, Hashable {
    var rgb: Int
    var color: NSColor {
        NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
                green: CGFloat((rgb >> 8) & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
    var contrasting: NSColor {
        let c = color
        let y = 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent
        return y > 0.56 ? .black : .white
    }
    init(_ rgb: Int) { self.rgb = rgb }
    init(_ source: NSColor) {
        let c = source.usingColorSpace(.sRGB) ?? .black
        rgb = Int(c.redComponent * 255) << 16 | Int(c.greenComponent * 255) << 8 | Int(c.blueComponent * 255)
    }
    static let paints = [0xED632F, 0xFFBE21, 0x3D85FF, 0x29B581, 0xFFFFFF, 0x15161B].map(Ink.init)
    static let papers = [0x3B4251, 0xE9E1D2, 0xCDE6DA, 0xEE916C, 0x1B1C21].map(Ink.init)
}

enum Shadow: String, Codable, CaseIterable {
    case none, soft, hard
    var title: String {
        switch self {
        case .none: return L("None", "无")
        case .soft: return L("Soft", "柔和")
        case .hard: return L("Hard", "硬朗")
        }
    }
}

enum Aspect: String, Codable, CaseIterable {
    case auto, wide = "16:9", standard = "4:3", square = "1:1"
    var ratio: CGFloat? {
        switch self {
        case .auto: return nil
        case .wide: return 16 / 9
        case .standard: return 4 / 3
        case .square: return 1
        }
    }
}

struct Backdrop: Codable, Equatable {
    var paper: Ink?
    var padding: CGFloat = 0
    var radius: CGFloat = 0
    var shadow: Shadow = .none
    var aspect: Aspect = .auto
}

/// All points, sizes and line weights use original pixels, with the origin at top left.
struct Layer: Identifiable, Codable, Equatable {
    var id = UUID()
    var tool: Tool
    var points: [CGPoint]
    var ink: Ink = Ink.paints[0]
    var width: CGFloat = 4
    var label: String = ""
    var visible = true
    var automatic: Bool?

    var title: String {
        if tool == .counter { return tool.name + " " + label }
        return label.isEmpty ? tool.name : tool.name + " · " + label
    }

    var box: CGRect {
        guard let first = points.first else { return .zero }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in points.dropFirst() {
            minX = min(p.x, minX)
            maxX = max(p.x, maxX)
            minY = min(p.y, minY)
            maxY = max(p.y, maxY)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    func moved(by delta: CGSize) -> Layer {
        var output = self
        output.points = points.map { CGPoint(x: $0.x + delta.width, y: $0.y + delta.height) }
        return output
    }

    func canPlace(in bounds: CGRect) -> Bool {
        let rect = box
        if tool.isMask || tool == .crop {
            return !rect.isEmpty && !rect.intersection(bounds).isEmpty
        }
        // Horizontal and vertical strokes may have zero height or width.
        return !rect.insetBy(dx: -1, dy: -1).intersection(bounds).isEmpty
    }

    func resized(to rect: CGRect) -> Layer {
        var output = self
        let old = box
        output.points = points.enumerated().map { i, p in
            let fraction = i == 0 ? CGFloat.zero : 1
            let x = old.width > 0 ? (p.x - old.minX) / old.width : fraction
            let y = old.height > 0 ? (p.y - old.minY) / old.height : fraction
            return CGPoint(x: rect.origin.x + x * rect.size.width, y: rect.origin.y + y * rect.size.height)
        }
        return output
    }
}

struct Markup: Codable, Equatable {
    var backdrop = Backdrop()
    var layers: [Layer] = []

    var nextNumber: Int {
        let labels = layers.filter { $0.tool == .counter }.compactMap { Int($0.label) }
        let highest = labels.max() ?? 0
        if highest < Int.max - 1 { return highest + 1 }
        let used = Set(labels)
        var next = 1
        while used.contains(next) { next += 1 }
        return next
    }

    static func restore(_ data: Data?, imageSize: CGSize? = nil) throws -> Markup {
        guard let data else { return Markup() }
        let doc = try JSONDecoder().decode(Markup.self, from: data)
        guard doc.isValid(for: imageSize) else { throw ImageError.failed }
        return doc
    }

    func isValid(for imageSize: CGSize?) -> Bool {
        let bounds = imageSize.map { CGRect(origin: .zero, size: $0) } ?? .infinite
        guard Set(layers.map(\.id)).count == layers.count,
              (0...512).contains(backdrop.padding), (0...512).contains(backdrop.radius)
        else { return false }
        return layers.allSatisfy { layer in
            guard layer.tool != .select, layer.points.count >= 2, (1...96).contains(layer.width),
                  layer.automatic != true || layer.tool == .blur,
                  layer.tool != .counter || (0..<Int.max).contains(Int(layer.label) ?? -1),
                  layer.points.allSatisfy({ abs($0.x) < 1_000_000 && abs($0.y) < 1_000_000 })
            else { return false }
            if layer.tool.isMask || layer.tool == .crop { return layer.canPlace(in: bounds) }
            return true
        }
    }

    mutating func put(_ layer: Layer) {
        if let i = layers.firstIndex(where: { $0.id == layer.id }) {
            layers[i] = layer
        } else {
            if layer.tool == .crop { layers.removeAll { $0.tool == .crop } }
            layers.append(layer)
        }
    }
}

struct Composition {
    let crop: CGRect
    let size: CGSize
    let inset: CGPoint

    init(imageSize: CGSize, markup: Markup) {
        let original = CGRect(origin: .zero, size: imageSize)
        let chosen = markup.layers.last { $0.tool == .crop && $0.visible }?.box.integral
        let bounds = chosen?.intersection(original) ?? original
        crop = bounds.isEmpty ? original : bounds
        let frame = markup.backdrop
        var w = crop.width + 2 * frame.padding, h = crop.height + 2 * frame.padding
        if let ratio = frame.aspect.ratio {
            w = max(w, (h * ratio).rounded())
            h = max(h, (w / ratio).rounded())
        }
        size = CGSize(width: w, height: h)
        inset = CGPoint(x: floor((w - crop.width) / 2) - crop.minX,
                        y: floor((h - crop.height) / 2) - crop.minY)
    }
}

extension CGImage {
    var pixelSize: CGSize { CGSize(width: width, height: height) }
}
