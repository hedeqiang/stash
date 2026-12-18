import SwiftUI

@MainActor
final class EditingSession: ObservableObject {
    let image: CGImage
    let title: String
    let onShare: (() -> Void)?
    let onTranslate: (() -> Void)?
    private let onSave: (CGImage, Data) throws -> Void
    private var saved: Markup
    private var undoStack = [Markup]()
    private var redoStack = [Markup]()
    private var starting: Markup?
    weak var window: NSWindow?
    var hasMaskDraft = false

    @Published private(set) var markup: Markup
    @Published var selection: UUID?
    @Published var tool = Tool.arrow
    @Published var ink = Ink.paints[0]
    @Published var width: CGFloat = 4
    @Published var magnification: CGFloat = 0
    @Published var pan = CGSize.zero
    @Published var format = ImageFormat.png
    @Published var scale = 1
    @Published var editingText = false
    @Published var text = ""
    @Published var message: String?
    @Published var exporting = false
    @Published var scanning = false
    @Published var suggestions: [CGRect] = []
    private var textLayer: Layer?
    private var messageTimer: Task<Void, Never>?
    private var scanTask: Task<Void, Never>?

    init(image: CGImage, markup: Markup = Markup(), title: String? = nil,
         onShare: (() -> Void)? = nil, onTranslate: (() -> Void)? = nil,
         onSave: @escaping (CGImage, Data) throws -> Void) {
        self.title = title ?? L("Capture", "截图")
        self.onShare = onShare
        self.onTranslate = onTranslate
        self.image = image
        self.markup = markup
        self.saved = markup
        self.onSave = onSave
    }

    var dirty: Bool { markup != saved }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var selected: Layer? { markup.layers.first { $0.id == selection } }
    var renderer: Renderer { Renderer(image, markup) }

    func choose(_ tool: Tool) {
        self.tool = tool
        if tool != .select { selection = nil }
    }

    func select(_ layer: Layer?) {
        selection = layer?.id
        if let layer {
            ink = layer.ink
            width = layer.width
            tool = .select
        }
    }

    func setInk(_ new: Ink) {
        ink = new
        if var layer = selected {
            layer.ink = new
            edit { $0.put(layer) }
        }
    }

    func setWidth(_ new: CGFloat) {
        width = max(1, min(48, new))
        if var layer = selected {
            layer.width = width
            edit { $0.put(layer) }
        }
    }

    /// A drag or a slider gesture is one undo step, independent of refresh rate.
    func beginEdit() {
        if starting == nil { starting = markup }
    }

    func endEdit(cancel: Bool = false) {
        guard let before = starting else { return }
        starting = nil
        if cancel { markup = before }
        else { record(before) }
    }

    func edit(_ change: (inout Markup) -> Void) {
        let before = markup
        var updated = before
        change(&updated)
        markup = updated
        if starting == nil { record(before) }
    }

    private func record(_ before: Markup) {
        guard markup != before else { return }
        if undoStack.count == 100 { undoStack.removeFirst() }
        undoStack.append(before)
        redoStack.removeAll()
        window?.isDocumentEdited = dirty
        objectWillChange.send()
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(markup)
        restore(previous)
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(markup)
        restore(next)
    }

    private func restore(_ doc: Markup) {
        markup = doc
        select(selected)
        window?.isDocumentEdited = dirty
    }

    func removeSelected() {
        guard let id = selection else { return }
        edit { $0.layers.removeAll { $0.id == id } }
        selection = nil
    }

    func nextLayer(step: Int) {
        let choices = annotations
        guard !choices.isEmpty else { return }
        let current = choices.firstIndex { $0.id == selection } ?? (step > 0 ? -1 : 0)
        select(choices[(current + choices.count + step) % choices.count])
    }

    func toggleVisibility(_ layer: Layer) {
        var next = layer
        next.visible.toggle()
        edit { $0.put(next) }
    }

    func add(at point: CGPoint) {
        let diameter = 24 + width * 2
        let next = CGPoint(x: point.x + diameter, y: point.y + diameter)
        var layer = Layer(tool: tool, points: [point, next], ink: ink, width: width)
        switch tool {
        case .counter:
            layer.label = String(markup.nextNumber)
            layer = layer.moved(by: CGSize(width: -diameter / 2, height: -diameter / 2))
        case .text:
            askText(layer)
            return
        case .select:
            if let selected, selected.tool == .text { askText(selected) }
            else { nextLayer(step: 1) }
            return
        default:
            let rect = renderer.composition.crop
            let box = CGRect(x: point.x - rect.width / 6, y: point.y - rect.height / 6,
                             width: rect.width / 3, height: rect.height / 3)
            layer = layer.resized(to: box)
        }
        edit { $0.put(layer) }
        selection = layer.id
    }

    func askText(_ layer: Layer) {
        text = layer.label
        textLayer = layer
        editingText = true
    }

    func finishText() {
        guard var layer = textLayer, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let wasEmpty = layer.label.isEmpty
        layer.label = text
        let bounds = renderer.composition.crop
        let fontSize = wasEmpty ? 14 + width : max(8, layer.box.height * 0.6)
        let measured = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: fontSize, weight: .semibold)])
        let w = min(bounds.width, ceil(measured.width * 1.12 + 12))
        let h = min(bounds.height, ceil(measured.height * 1.35))
        let box = CGRect(x: min(layer.box.minX, bounds.maxX - w), y: min(layer.box.minY, bounds.maxY - h),
                         width: w, height: h)
        layer = layer.resized(to: box)
        edit { $0.put(layer) }
        selection = layer.id
        textLayer = nil
    }

    var annotations: [Layer] { markup.layers.filter { $0.automatic != true } }
    var autoBlurred: Bool { markup.layers.contains { $0.automatic == true && $0.visible } }

    func toggleBlur() {
        if autoBlurred {
            if selected?.automatic == true { selection = nil }
            edit { $0.layers.removeAll { $0.automatic == true } }
        } else {
            scan(autoBlur: true)
        }
    }

    func scan(autoBlur: Bool = false) {
        guard !scanning else { return }
        scanning = true
        scanTask = Task { [weak self, image] in
            defer {
                if !Task.isCancelled {
                    self?.scanning = false
                    self?.scanTask = nil
                }
            }
            do {
                let rectangles = try await Redaction.suggestions(for: image)
                guard !Task.isCancelled, let self else { return }
                // Automatic protection must survive a later crop expansion or deletion
                // of a manually drawn mask. Manual suggestions concern the visible page.
                self.suggestions = autoBlur ? rectangles : rectangles.filter { rect in
                    self.renderer.composition.crop.intersects(rect) &&
                    !self.markup.layers.contains { $0.visible && $0.tool == .conceal && $0.box.contains(rect) }
                }
                if autoBlur && !self.suggestions.isEmpty {
                    self.coverSuggestions(blur: true)
                } else if self.suggestions.isEmpty {
                    self.notify(L("No new matches. Check the image before sharing.", "未发现新匹配，分享前请人工复核。"))
                }
            } catch {
                guard !Task.isCancelled else { return }
                self?.notify(L("Scan failed. Use the Redact tool to cover private data.", "识别失败，请手动遮盖敏感信息。"))
            }
        }
    }

    func cancelScan() {
        scanTask?.cancel()
        scanTask = nil
        scanning = false
    }

    func coverSuggestions(blur: Bool = false) {
        let boxes = suggestions
        edit { doc in
            for rect in boxes {
                let end = CGPoint(x: rect.maxX, y: rect.maxY)
                doc.put(Layer(tool: blur ? .blur : .conceal, points: [rect.origin, end],
                              ink: Ink(0x141414), automatic: blur ? true : nil))
            }
        }
        suggestions.removeAll()
        select(nil)
        notify(L("Check the image before sharing.", "分享前请检查遮盖结果。"))
    }

    func fit() {
        magnification = 0
        pan = .zero
    }

    func zoom(_ factor: CGFloat) {
        let old = magnification == 0 ? 1 : magnification
        magnification = min(32, max(0.1, old * factor))
        pan = CGSize(width: pan.width * magnification / old, height: pan.height * magnification / old)
    }

    func notify(_ value: String) {
        messageTimer?.cancel()
        message = value
        messageTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { self?.message = nil }
        }
    }

    /// The canvas may still be showing a temporary mask or unresolved scan outlines.
    /// All output paths, including save-and-share, must use the same committed image.
    private func readyForOutput() -> Bool {
        if hasMaskDraft {
            notify(L("Finish drawing the mask first.", "请先完成当前遮挡。"))
        } else if scanning {
            notify(L("Wait for the privacy scan or cancel it first.", "请等待隐私识别完成，或先取消识别。"))
        } else if !suggestions.isEmpty {
            notify(L("Redact or dismiss the outlined areas first.", "请先遮盖或忽略虚线标记的区域。"))
        } else if !markup.isValid(for: image.pixelSize) {
            notify(L("Invalid annotation. Undo the last change and try again.", "标注无效，请撤销上次修改后重试。"))
        } else {
            return true
        }
        return false
    }

    @discardableResult
    func save() -> Bool {
        guard readyForOutput() else { return false }
        do {
            let rendered = try renderer.render()
            let layers = try JSONEncoder().encode(markup)
            try onSave(rendered, layers)
            saved = markup
            window?.isDocumentEdited = false
            notify(L("Saved to Shelf", "已保存到 Shelf"))
            return true
        } catch {
            notify(error.localizedDescription)
            return false
        }
    }

    func copy() {
        copy(to: .general)
    }

    @discardableResult
    func copy(to pasteboard: NSPasteboard) -> Bool {
        guard readyForOutput() else { return false }
        do {
            let data = try ImageFormat.png.encode(renderer.render())
            pasteboard.clearContents()
            guard pasteboard.setData(data, forType: .png) else { throw ImageError.failed }
            notify(L("Image copied", "已复制图片"))
            return true
        } catch {
            notify(error.localizedDescription)
            return false
        }
    }

    func export() {
        guard let window, !exporting, readyForOutput() else { return }
        let panel = NSSavePanel()
        let format = format, scale = scale
        panel.allowedContentTypes = [format.contentType]
        panel.nameFieldStringValue = "Stash.\(format.rawValue)"
        panel.beginSheetModal(for: window) { [weak self] result in
            guard let self, result == .OK, let url = panel.url else { return }
            Task {
                await self.export(to: url, format: format, scale: scale)
            }
        }
    }

    @discardableResult
    func export(to url: URL, format: ImageFormat, scale: Int) async -> Bool {
        guard !exporting, readyForOutput() else { return false }
        exporting = true
        defer { exporting = false }
        do {
            let image = try renderer.render(scale: scale)
            try await Task.detached(priority: .userInitiated) {
                try format.encode(image).write(to: url, options: .atomic)
            }.value
            notify(L("Exported", "已导出"))
            return true
        } catch {
            notify(error.localizedDescription)
            return false
        }
    }
}
