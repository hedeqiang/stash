import SwiftUI

@MainActor
final class EditingSession: ObservableObject {
    let image: CGImage
    private let customTitle: String?
    var title: String { customTitle ?? L("Capture", "截图") }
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
    @Published var format: ImageFormat
    /// 2× keeps every captured pixel; 1× is the size in points, as in Settings.
    @Published var scale: Int
    /// Captured pixels per point. Captures from Retina displays hold two.
    let pixelsPerPoint: CGFloat
    @Published var showingShortcuts = false
    @Published var editingText = false
    @Published var text = ""
    @Published var message: String?
    @Published var exporting = false
    @Published var scanning = false
    @Published var suggestions: [CGRect] = []
    private var textLayer: Layer?
    private var keyboardTextCenter: CGPoint?
    private var messageTimer: Task<Void, Never>?
    private var scanTask: Task<Void, Never>?

    init(image: CGImage, markup: Markup = Markup(), title: String? = nil, pixelsPerPoint: CGFloat = 2,
         defaults: UserDefaults = .standard,
         onShare: (() -> Void)? = nil, onTranslate: (() -> Void)? = nil,
         onSave: @escaping (CGImage, Data) throws -> Void) {
        // Start from the image settings: the saved format and "Retain 2× resolution".
        format = defaults.string(forKey: "format").flatMap(ImageFormat.init(rawValue:)) ?? .png
        scale = defaults.object(forKey: "retina") as? Bool == false ? 1 : 2
        self.pixelsPerPoint = max(1, pixelsPerPoint)
        customTitle = title
        self.onShare = onShare
        self.onTranslate = onTranslate
        self.image = image
        self.markup = markup
        self.saved = markup
        self.onSave = onSave
    }

    var dirty: Bool { markup != saved }
    var hasPendingOperation: Bool { editingText || hasMaskDraft || exporting || window?.attachedSheet != nil }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var selected: Layer? { markup.layers.first { $0.id == selection } }
    var renderer: Renderer { Renderer(image, markup) }

    var canvas: MarkupCanvas? { window?.initialFirstResponder as? MarkupCanvas }

    func focusCanvas() {
        if let canvas, window?.firstResponder !== canvas {
            window?.makeFirstResponder(canvas)
        }
    }

    func applyToolShortcut(_ key: String) -> Bool {
        if let tool = Tool.allCases.first(where: { $0.key == key }) {
            choose(tool)
            return true
        }
        if let index = Int(key), (1...Ink.paints.count).contains(index) {
            setInk(Ink.paints[index - 1])
        } else if key == "[" || key == "]" {
            setWidth(width + (key == "[" ? -1 : 1))
        } else { return false }
        showingShortcuts = false
        focusCanvas()
        return true
    }

    func choose(_ tool: Tool) {
        showingShortcuts = false
        // Moving focus first applies any text being typed, before the selection changes.
        focusCanvas()
        commitText()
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
        if editingText { textLayer?.ink = new }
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
        guard !editingText, let previous = undoStack.popLast() else { return }
        redoStack.append(markup)
        restore(previous)
    }

    func redo() {
        guard !editingText, let next = redoStack.popLast() else { return }
        undoStack.append(markup)
        restore(next)
    }

    /// Undo and redo change the document only. The active tool, ink and width stay as
    /// the user chose them; the selection survives only while its layer still exists.
    private func restore(_ doc: Markup) {
        markup = doc
        if selected == nil { selection = nil }
        window?.isDocumentEdited = dirty
    }

    func removeSelected() {
        guard let id = selection else { return }
        // Deleting the label being typed must not let the pending text bring it back.
        if editingTextID == id { cancelText() }
        edit { $0.layers.removeAll { $0.id == id } }
        selection = nil
    }

    func nextLayer(step: Int) {
        showingShortcuts = false
        focusCanvas()
        let choices = annotations
        guard !choices.isEmpty else { return }
        let current = choices.firstIndex { $0.id == selection } ?? (step > 0 ? -1 : 0)
        select(choices[(current + choices.count + step) % choices.count])
        (window?.initialFirstResponder as? MarkupCanvas)?.revealSelection()
    }

    func toggleVisibility(_ layer: Layer) {
        var next = layer
        next.visible.toggle()
        edit { $0.put(next) }
    }

    func add(at point: CGPoint, keyboardArea: CGRect? = nil) {
        let rect = keyboardArea ?? renderer.composition.crop
        let diameter = min(24 + width * 2, rect.width, rect.height)
        let next = CGPoint(x: point.x + diameter, y: point.y + diameter)
        var layer = Layer(tool: tool, points: [point, next], ink: ink, width: width)
        switch tool {
        case .counter:
            layer.label = String(markup.nextNumber)
            layer = layer.moved(by: CGSize(width: -diameter / 2, height: -diameter / 2))
        case .text:
            askText(layer, keyboardCenter: keyboardArea == nil ? nil : point)
            return
        case .select:
            if let selected, selected.tool == .text { askText(selected) }
            else { nextLayer(step: 1) }
            return
        default:
            // Whole-pixel origins make a 1 px keyboard resize exactly 1 px at export.
            let w = max(1, (rect.width / 3).rounded())
            let h = max(1, (rect.height / 3).rounded())
            let box = CGRect(x: (point.x - w / 2).rounded(), y: (point.y - h / 2).rounded(),
                             width: w, height: h)
            layer = layer.resized(to: box)
        }
        edit { $0.put(layer) }
        if keyboardArea != nil { select(layer) }
        else { selection = layer.id }
        if layer.tool == .crop { fit() }
    }

    /// Text is typed straight onto the canvas. The canvas shows a field over `textGeometry`.
    func askText(_ layer: Layer, keyboardCenter: CGPoint? = nil) {
        commitText()
        showingShortcuts = false
        keyboardTextCenter = keyboardCenter
        text = layer.label
        textLayer = layer
        editingText = true
        canvas?.syncTextField()
    }

    /// The layer whose text is being typed. The canvas leaves it out while the field covers it.
    var editingTextID: UUID? { editingText ? textLayer?.id : nil }
    var editingTextInk: Ink { textLayer?.ink ?? ink }

    /// Where the label lands and its font size in original pixels, for the text typed so far.
    func textGeometry(for string: String) -> (box: CGRect, fontSize: CGFloat)? {
        guard let layer = textLayer else { return nil }
        let bounds = renderer.composition.crop
        let fontSize = layer.label.isEmpty ? 14 + width : max(8, layer.box.height * 0.6)
        let sample = string.isEmpty ? L("Text", "文字") : string
        let measured = (sample as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: fontSize, weight: .semibold)])
        let w = min(bounds.width, ceil(measured.width * 1.12 + 12))
        let h = min(bounds.height, ceil(measured.height * 1.35))
        let x = keyboardTextCenter.map { max(bounds.minX, ($0.x - w / 2).rounded()) } ?? layer.box.minX
        let y = keyboardTextCenter.map { max(bounds.minY, ($0.y - h / 2).rounded()) } ?? layer.box.minY
        let box = CGRect(x: min(x, bounds.maxX - w), y: min(y, bounds.maxY - h), width: w, height: h)
        return (box, fontSize)
    }

    func cancelText(refocus: Bool = true) {
        editingText = false
        textLayer = nil
        keyboardTextCenter = nil
        text = ""
        if refocus { focusCanvas() }
        canvas?.syncTextField()
    }

    /// Apply the text being typed, if any. Output and tool changes call this first.
    func commitText() {
        guard editingText else { return }
        if let typed = canvas?.typedText { text = typed }
        finishText()
    }

    func finishText(refocus: Bool = true) {
        defer { cancelText(refocus: refocus) }
        guard let base = textLayer else { return }
        let existing = markup.layers.first { $0.id == base.id }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            // Clearing a label's text removes the label.
            if existing != nil {
                edit { $0.layers.removeAll { $0.id == base.id } }
                if selection == base.id { selection = nil }
            }
            return
        }
        guard let geometry = textGeometry(for: text) else { return }
        var layer = existing ?? base
        layer.ink = base.ink
        layer.label = text
        layer.points = base.points
        layer = layer.resized(to: geometry.box)
        edit { $0.put(layer) }
        if keyboardTextCenter != nil { select(layer) }
        else { selection = layer.id }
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
        if showingShortcuts { showingShortcuts = false }
        message = value
        messageTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { self?.message = nil }
        }
    }

    /// The canvas may still be showing a temporary mask or unresolved scan outlines.
    /// All output paths, including save-and-share, must use the same committed image.
    private func readyForOutput() -> Bool {
        commitText()
        if editingText {
            notify(L("Press Return to apply the text or Esc to cancel.", "按回车应用文字，或按 Esc 取消。"))
        } else if hasMaskDraft {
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

    /// Pixel size of an export at `scale`.
    func outputSize(scale: Int) -> CGSize {
        let size = renderer.composition.size
        guard scale < 2, pixelsPerPoint > 1 else { return size }
        return CGSize(width: max(1, (size.width / pixelsPerPoint).rounded(.down)),
                      height: max(1, (size.height / pixelsPerPoint).rounded(.down)))
    }

    /// 2× is the committed image at its captured pixels. 1× scales that flattened image
    /// down, so pixels under a mask are already gone before any resampling.
    func output(scale: Int) throws -> CGImage {
        let native = try renderer.render()
        let size = outputSize(scale: scale)
        guard size != renderer.composition.size else { return native }
        return try Renderer.resample(native, to: size)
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
            let image = try output(scale: scale)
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
