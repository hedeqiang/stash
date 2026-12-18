import SwiftUI

private enum Palette {
    static let accent = Color(red: 0.77, green: 0.28, blue: 0.1)
    static let canvas = Color(red: 0.043, green: 0.047, blue: 0.06)
    static let controls = Color(red: 0.065, green: 0.069, blue: 0.085)
    static let card = Color.white.opacity(0.046)
    static let secondary = Color(white: 0.71)
}

private struct ToolButton: View {
    let symbol: String
    let title: String
    var active = false
    let action: () -> Void

    private typealias HoverState = State<Bool>
    @HoverState private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 30, height: 30)
                .foregroundStyle(active || hover ? Color.white : Color(white: 0.85))
                .background(active ? Palette.accent : (hover ? .white.opacity(0.12) : .clear),
                            in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityLabel(title)
        .accessibilityAddTraits(active ? .isSelected : [])
        .help(title)
    }
}

private struct Swatch: View {
    var ink: Ink
    var active: Bool
    var round = true
    var action: () -> Void

    var body: some View {
        let hex = String(format: "#%06X", ink.rgb)
        Button(action: action) {
            ZStack {
                RoundedRectangle(cornerRadius: round ? 11 : 6)
                    .fill(Color(nsColor: ink.color))
                    .overlay {
                        if active {
                            Image(systemName: "checkmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(Color(nsColor: ink.contrasting))
                        }
                    }
                    .padding(2.5)
                RoundedRectangle(cornerRadius: round ? 11 : 7)
                    .strokeBorder(active ? Color.white : .white.opacity(0.12), lineWidth: 1)
            }
            .frame(width: round ? 22 : 26, height: round ? 22 : 26)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(hex)
        .accessibilityAddTraits(active ? .isSelected : [])
        .help(hex)
    }
}

struct EditorView: View {
    @ObservedObject var session: EditingSession

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            Divider()
            toolbar
            Divider()
            HStack(spacing: 0) {
                canvas
                Divider()
                Inspector(session: session).frame(width: 264)
            }
        }
        .background(Palette.controls)
        .tint(Palette.accent)
        .preferredColorScheme(.dark)
        .alert(L("Annotation text", "标注文字"), isPresented: $session.editingText) {
            TextField(L("Text", "文字"), text: $session.text)
            Button(L("Cancel", "取消"), role: .cancel) {}
            Button(L("Apply", "应用")) { session.finishText() }.keyboardShortcut(.defaultAction)
        }
    }

    private var titleBar: some View {
        HStack(spacing: 9) {
            Text(L("Annotate", "标注")).font(.headline)
            Text("\(session.image.width) × \(session.image.height)").foregroundStyle(Palette.secondary)
            Spacer()
            ToolButton(symbol: "arrow.uturn.backward", title: L("Undo", "撤销") + " ⌘Z", action: session.undo)
                .keyboardShortcut("z").disabled(!session.canUndo)
            ToolButton(symbol: "arrow.uturn.forward", title: L("Redo", "重做") + " ⇧⌘Z", action: session.redo)
                .keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!session.canRedo)
            Divider().frame(height: 18)
            ToolButton(symbol: "square.and.arrow.down", title: L("Export", "导出") + " ⇧⌘S", action: session.export)
                .keyboardShortcut("s", modifiers: [.command, .shift]).disabled(session.exporting)
            ToolButton(symbol: "doc.on.doc", title: L("Copy image", "复制图片") + " ⌘C", action: session.copy)
                .keyboardShortcut("c")
            Button {
                session.save()
            } label: {
                Text(L("Save to Shelf", "保存到 Shelf") + "  ⌘S")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14).frame(height: 29)
                    .background(Palette.accent, in: RoundedRectangle(cornerRadius: 7))
            }
            .keyboardShortcut("s")
            .buttonStyle(.plain)
        }
        .padding(.leading, 86).padding(.trailing, 14).frame(height: 46)
    }

    private var toolbar: some View {
        HStack(spacing: 4) {
            ForEach(Tool.allCases) { tool in
                ToolButton(symbol: tool.symbol, title: tool.name + "  " + tool.key.uppercased(),
                           active: session.tool == tool) { session.choose(tool) }
                    .keyboardShortcut(KeyEquivalent(Character(tool.key)), modifiers: [])
            }
            Divider().frame(height: 18).padding(.horizontal, 6)
            ForEach(Ink.paints, id: \.self) { ink in
                Swatch(ink: ink, active: session.ink == ink) { session.setInk(ink) }
            }
            ColorPicker(L("Custom color", "自定义颜色"), selection: Binding(
                get: { Color(nsColor: session.ink.color) },
                set: { session.setInk(Ink(NSColor($0))) }
            ), supportsOpacity: false).labelsHidden()
            Divider().frame(height: 18).padding(.horizontal, 6)
            HStack(spacing: 2) {
                ToolButton(symbol: "minus", title: L("Thinner", "减小线宽")) { session.setWidth(session.width - 1) }
                    .keyboardShortcut("[", modifiers: [])
                Text("\(Int(session.width)) px").monospacedDigit().frame(minWidth: 36)
                ToolButton(symbol: "plus", title: L("Thicker", "增大线宽")) { session.setWidth(session.width + 1) }
                    .keyboardShortcut("]", modifiers: [])
            }
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 8))
            Spacer(minLength: 4)
            Text(session.tool.name).fontWeight(.medium)
            if session.tool == .arrow || session.tool.isStroke {
                Text(L("· ⇧ to snap", "· ⇧ 吸附")).foregroundStyle(Palette.secondary)
            }
        }
        .lineLimit(1).font(.system(size: 12))
        .frame(height: 45).padding(.horizontal, 14)
    }

    private var canvas: some View {
        ZStack(alignment: .bottomLeading) {
            Palette.canvas
            CanvasHost(session: session)
            HStack(spacing: 6) {
                ToolButton(symbol: "minus.magnifyingglass", title: L("Zoom out", "缩小")) { session.zoom(0.8) }
                    .keyboardShortcut("-")
                Button(session.magnification == 0 ? L("Fit", "适应窗口") : "\(Int(100 * session.magnification))%") {
                    session.fit()
                }
                .keyboardShortcut("0")
                .buttonStyle(.plain).monospacedDigit()
                ToolButton(symbol: "plus.magnifyingglass", title: L("Zoom in", "放大")) { session.zoom(1.25) }
                    .keyboardShortcut("=")
                Divider().frame(height: 14)
                Text("\(session.markup.layers.count) " + L("layers", "个图层")).padding(.trailing, 8)
            }
            .font(.caption)
            .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 7))
            .padding(12)
        }
        .overlay(alignment: .top) {
            if let message = session.message {
                Text(message).font(.callout).padding(10)
                    .background(.regularMaterial, in: Capsule()).padding(.top, 14)
                    .accessibilityLabel(message)
            }
        }
    }
}

private struct Inspector: View {
    @ObservedObject var session: EditingSession

    private func bind<T>(_ keyPath: WritableKeyPath<Backdrop, T>) -> Binding<T> {
        Binding(get: { session.markup.backdrop[keyPath: keyPath] },
                set: { newValue in session.edit { $0.backdrop[keyPath: keyPath] = newValue } })
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    backdrop
                    Divider()
                    privacy
                    layerList
                }.padding(17)
            }
            Divider()
            exportControls
        }.font(.system(size: 12))
    }

    private var backdrop: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L("Backdrop", "背景")).font(.headline)
                Spacer()
                Button(L("Reset", "重置")) { session.edit { $0.backdrop = Backdrop() } }
                    .buttonStyle(.plain).foregroundStyle(Palette.secondary)
            }
            HStack(spacing: 4) {
                ForEach(Ink.papers, id: \.self) { ink in
                    Swatch(ink: ink, active: session.markup.backdrop.paper == ink, round: false) {
                        setPaper(ink)
                    }
                }
                ColorPicker(L("Background color", "背景色"), selection: Binding(
                    get: { Color(nsColor: (session.markup.backdrop.paper ?? Ink.papers[0]).color) },
                    set: { setPaper(Ink(NSColor($0))) }
                ), supportsOpacity: false).labelsHidden()
                ToolButton(symbol: "nosign", title: L("Transparent", "透明"),
                           active: session.markup.backdrop.paper == nil) { setPaper(nil) }
            }
            slider(L("Padding", "内边距"), bind(\.padding), limit: 192)
            slider(L("Corner radius", "圆角"), bind(\.radius), limit: 96)
            Text(L("Shadow", "阴影"))
            Picker(L("Shadow", "阴影"), selection: bind(\.shadow)) {
                ForEach(Shadow.allCases, id: \.self) { shadow in Text(shadow.title).tag(shadow) }
            }.pickerStyle(.segmented).labelsHidden()
            Text(L("Aspect ratio", "画面比例"))
            Picker(L("Aspect ratio", "画面比例"), selection: bind(\.aspect)) {
                ForEach(Aspect.allCases, id: \.self) { aspect in
                    Text(aspect == .auto ? L("Auto", "自动") : aspect.rawValue).tag(aspect)
                }
            }.pickerStyle(.segmented).labelsHidden()
        }
    }

    private func setPaper(_ ink: Ink?) {
        session.edit {
            if ink != nil && $0.backdrop == Backdrop() {
                $0.backdrop = Backdrop(paper: ink, padding: 48, radius: 10, shadow: .soft)
            } else { $0.backdrop.paper = ink }
        }
    }

    private func slider(_ title: String, _ value: Binding<CGFloat>, limit: CGFloat) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text("\(Int(value.wrappedValue)) px").monospacedDigit().foregroundStyle(Palette.secondary)
            }
            Slider(value: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = $0.rounded() }),
                   in: 0...limit, onEditingChanged: {
                if $0 { session.beginEdit() } else { session.endEdit() }
            })
            .controlSize(.small)
            .accessibilityLabel(title)
        }
    }

    private var privacy: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(L("Privacy", "隐私")).font(.headline)
            if session.scanning {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(L("Scanning locally…", "本机识别中…"))
                    Spacer()
                    Button(L("Cancel", "取消"), action: session.cancelScan)
                }
            } else if session.suggestions.isEmpty {
                Button(action: session.scan) {
                    Label(L("Find emails & keys", "查找邮箱和密钥"), systemImage: "text.viewfinder")
                        .frame(maxWidth: .infinity)
                }
            } else {
                Text(L("Outlined areas are not hidden yet.", "虚线标记处尚未遮盖。")).foregroundStyle(Palette.secondary)
                HStack {
                    Button(L("Redact", "遮盖") + " (\(session.suggestions.count))") { session.coverSuggestions() }
                        .buttonStyle(.borderedProminent)
                    Button(L("Dismiss", "忽略")) { session.suggestions.removeAll() }
                }
            }
        }
    }

    private var layerList: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("Annotations", "标注图层")).font(.headline)
                Spacer()
                ToolButton(symbol: "trash", title: L("Delete layer", "删除图层"), action: session.removeSelected)
                    .disabled(session.selected == nil)
            }
            if session.markup.layers.isEmpty {
                Text(L("Drag on the image to annotate. Hold Space to pan.", "在画布上拖动添加标注，按住空格键平移。"))
                    .foregroundStyle(Palette.secondary)
            }
            ForEach(session.markup.layers) { layer in
                HStack(spacing: 4) {
                    Button {
                        session.select(layer)
                    } label: {
                        HStack {
                            Image(systemName: layer.tool.symbol).foregroundStyle(Color(nsColor: layer.ink.color))
                            Text(layer.title).lineLimit(1)
                            Spacer()
                            if session.selection == layer.id { Image(systemName: "checkmark") }
                        }
                        .frame(maxWidth: .infinity, minHeight: 28).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if layer.tool == .text {
                        ToolButton(symbol: "pencil", title: L("Edit text", "编辑文字")) { session.askText(layer) }
                    }
                    ToolButton(symbol: layer.visible ? "eye" : "eye.slash",
                               title: layer.visible ? L("Hide", "隐藏") : L("Show", "显示")) {
                        var next = layer
                        next.visible.toggle()
                        session.edit { $0.put(next) }
                    }
                }
                .padding(.leading, 8)
                .background(session.selection == layer.id ? Palette.accent.opacity(0.4) : Palette.card,
                            in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }

    private var exportControls: some View {
        let size = session.renderer.composition.size
        return VStack(spacing: 9) {
            HStack {
                Picker(L("File format", "导出格式"), selection: $session.format) {
                    ForEach(ImageFormat.allCases, id: \.self) { format in
                        Text(format.rawValue.uppercased()).tag(format)
                    }
                }.labelsHidden()
                Picker(L("Scale", "导出倍率"), selection: $session.scale) {
                    Text("1×").tag(1)
                    Text("2×").tag(2)
                }.pickerStyle(.segmented).labelsHidden()
            }
            Button(action: session.export) {
                Text(L("Export", "导出") + "  ·  \(Int(size.width) * session.scale) × \(Int(size.height) * session.scale)")
                    .frame(maxWidth: .infinity)
            }.controlSize(.large).disabled(session.exporting)
            Text(L("Original kept on Shelf", "原图保留在 Shelf")).foregroundStyle(Palette.secondary)
        }.padding(15)
    }
}
