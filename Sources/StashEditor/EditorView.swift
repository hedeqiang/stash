import SwiftUI

private typealias PanelState<Value> = State<Value>

/// Window controls follow AppKit. Document ink and backdrop colors stay fixed.
enum Palette {
    private static func color(_ dark: Int, _ light: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            Ink(appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light).color
        })
    }

    static let accent = color(0xD45823, 0xC74D19)
    static let action = Color(nsColor: Ink(0xC74D19).color)
    static let emphasis = color(0xF08B50, 0xA03D10)
    static let ink = color(0xF6F6F7, 0x1A1B20)
    static let secondary = color(0xADB0B9, 0x545966)
    static let icon = color(0xD9D9D9, 0x383B44)
    static let windowButton = color(0x393B42, 0xB6BAC4)
    static let canvas = color(0x0B0C0E, 0xE9ECF1)
    static let controls = color(0x0F1014, 0xFFFFFF)
    static let inspector = color(0x131418, 0xF7F8FA)
    static let card = color(0x1C1D21, 0xFFFFFF)
    static let outline = color(0x2B2D33, 0xD6D9DF)
    static let active = color(0x34363D, 0xE1E4EB)
    static let row = color(0x18191D, 0xFFFFFF)
    static let line = color(0x222328, 0xDFE1E6)
    static let track = color(0xF6F6F7, 0xCBD0D9)
    static let checkboxEdge = color(0xFFFFFF, 0x767B85)
}

private extension View {
    func card(_ fill: Color = Palette.card, radius: CGFloat = 8) -> some View {
        background(fill, in: RoundedRectangle(cornerRadius: radius))
            .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(Palette.outline) }
    }
}

private struct ToolButton: View {
    let symbol: String
    let title: String
    var active = false
    var size: CGFloat = 34
    var fontSize: CGFloat = 13.5
    let action: () -> Void

    @PanelState private var hover = false
    var body: some View {
        Button(action: action) {
            Group {
                if symbol == Tool.text.symbol {
                    Text("T").font(.system(size: 15))
                } else {
                    Image(systemName: symbol).font(.system(size: fontSize))
                }
            }
                .frame(width: size, height: size)
                .foregroundStyle(active ? .white : (hover ? Palette.ink : Palette.icon))
                .background(active ? Palette.action : (hover ? Palette.ink.opacity(0.12) : .clear),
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

private struct WindowButtons: View {
    let session: EditingSession
    @PanelState private var hover = false

    var body: some View {
        HStack(spacing: 0) {
            control(L("Close", "关闭"), "xmark", .systemRed) { session.window?.performClose(nil) }
                .keyboardShortcut("w")
            control(L("Minimize", "最小化"), "minus", .systemYellow) { session.window?.miniaturize(nil) }
                .keyboardShortcut("m")
            control(L("Full Screen", "全屏"), "plus", .systemGreen) { session.window?.toggleFullScreen(nil) }
        }
        .onHover { hover = $0 }
    }

    private func control(_ name: String, _ symbol: String, _ color: NSColor,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Circle()
                .fill(hover ? Color(nsColor: color) : Palette.windowButton)
                .frame(width: 12, height: 12)
                .overlay {
                    if hover {
                        Image(systemName: symbol).font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.black.opacity(0.65))
                    }
                }
                .frame(width: 22, height: 30).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(name).help(name)
    }
}

struct EditorView: View {
    @ObservedObject var session: EditingSession
    @PanelState private var moreTools = false
    @PanelState private var showZoom = false
    private let primary: [Tool] = [.arrow, .rectangle, .ellipse, .text, .pen, .mosaic, .counter, .highlight, .crop]

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            Palette.line.frame(height: 1)
            toolbar
            Palette.line.frame(height: 1)
            HStack(spacing: 0) {
                canvas
                Palette.line.frame(width: 1)
                Inspector(session: session).frame(width: 300)
            }
        }
        .background(Palette.controls)
        .foregroundStyle(Palette.ink)
        .tint(Palette.action)
        .onChange(of: session.editingText) { _, editing in
            if editing { session.presentTextPrompt() }
        }
    }

    private var separator: some View { Palette.outline.frame(width: 1, height: 20) }

    private var titleBar: some View {
        HStack(spacing: 7) {
            WindowButtons(session: session).padding(.trailing, 16)
            HStack(spacing: 9) {
                Text(session.title).font(.system(size: 14.5, weight: .semibold)).lineLimit(1)
                    .truncationMode(.middle)
                Text(verbatim: "·  \(session.image.width) × \(session.image.height)")
                    .foregroundStyle(Palette.secondary).fixedSize()
                Spacer()
            }
            .frame(height: 54).contentShape(Rectangle()).gesture(WindowDragGesture())
            ToolButton(symbol: "arrow.uturn.backward", title: L("Undo", "撤销") + " ⌘Z", action: session.undo)
                .keyboardShortcut("z").disabled(!session.canUndo)
            // Always present so the title bar does not shift when redo becomes available.
            ToolButton(symbol: "arrow.uturn.forward", title: L("Redo", "重做") + " ⇧⌘Z", action: session.redo)
                .keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!session.canRedo)
            separator.padding(.horizontal, 6)
            ToolButton(symbol: "arrow.down.to.line", title: L("Export", "导出") + " ⇧⌘S", action: session.export)
                .keyboardShortcut("s", modifiers: [.command, .shift]).disabled(session.exporting)
            ToolButton(symbol: "doc.on.doc", title: L("Copy image", "复制图片") + " ⌘C", action: session.copy)
                .keyboardShortcut("c")
            if let share = session.onShare {
                ToolButton(symbol: "link", title: L("Save & share", "保存并分享")) {
                    if session.save() { share() }
                }
            }
            if let translate = session.onTranslate {
                ToolButton(symbol: "translate", title: L("Save & translate", "保存并翻译")) {
                    if session.save() { translate() }
                }
            }
            Button {
                session.save()
            } label: {
                HStack(spacing: 9) {
                    Text(L("Save to Shelf", "保存到 Shelf"))
                    Text("⌘S").font(.system(size: 12, weight: .medium))
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12).frame(minWidth: 134, minHeight: 30)
                .background(Palette.action, in: RoundedRectangle(cornerRadius: 8))
            }
            .keyboardShortcut("s").buttonStyle(.plain).padding(.leading, 2)
        }
        .font(.system(size: 13))
        .padding(.leading, 12).padding(.trailing, 16).frame(height: 55)
    }

    private var toolbar: some View {
        HStack(spacing: 0) {
            HStack(spacing: 2) {
                ForEach(primary) { tool in
                    ToolButton(symbol: tool.symbol, title: help(tool), active: session.tool == tool) {
                        session.choose(tool)
                    }
                    .keyboardShortcut(KeyEquivalent(Character(tool.key)), modifiers: [])
                }
            }
            separator.padding(.horizontal, 14)
            HStack(spacing: 6) {
                ForEach(Ink.paints.prefix(5), id: \.self) { ink in
                    swatch(ink)
                }
            }
            separator.padding(.leading, 14).padding(.trailing, 4)
            ToolButton(symbol: primary.contains(session.tool) ? "line.3.horizontal" : session.tool.symbol,
                       title: L("More tools & colors", "更多工具与颜色"), active: !primary.contains(session.tool),
                       fontSize: 12) { moreTools.toggle() }
                .popover(isPresented: $moreTools) { extraTools }
            HStack(spacing: 0) {
                ToolButton(symbol: "minus", title: L("Thinner", "减小线宽"), size: 28, fontSize: 10) {
                    session.setWidth(session.width - 1)
                }.keyboardShortcut("[", modifiers: [])
                Text("\(Int(session.width)) px").monospacedDigit().frame(width: 36)
                ToolButton(symbol: "plus", title: L("Thicker", "增大线宽"), size: 28, fontSize: 10) {
                    session.setWidth(session.width + 1)
                }.keyboardShortcut("]", modifiers: [])
            }
            .frame(height: 30).card()
            Spacer(minLength: 10)
            Text(session.tool.name).fontWeight(.medium)
            if session.tool == .arrow || session.tool.isStroke {
                Text(L(" · hold ⇧ to snap", " · 按住 ⇧ 吸附")).foregroundStyle(Palette.secondary)
            } else if session.tool == .select {
                Text(L(" · ⌘[ / ⌘] layers", " · ⌘[ / ⌘] 切换图层")).foregroundStyle(Palette.secondary)
            }
        }
        .lineLimit(1).font(.system(size: 12.5))
        .frame(height: 51).padding(.horizontal, 12)
    }

    private func help(_ tool: Tool) -> String {
        let name = tool.name + "  " + tool.key.uppercased()
        return tool == .arrow ? name + L(" · Hold ⌃ for a curve", " · 按住 ⌃ 绘制曲线") : name
    }

    private func swatch(_ ink: Ink) -> some View {
        let active = session.ink == ink
        let names = [L("Orange", "橙色"), L("Yellow", "黄色"), L("Blue", "蓝色"),
                     L("Green", "绿色"), L("White", "白色"), L("Black", "黑色")]
        let title = Ink.paints.firstIndex(of: ink).map { names[$0] + "  \($0 + 1)" }
            ?? String(format: "#%06X", ink.rgb)
        let color = Color(nsColor: ink.color)
        let neutral = Ink.paints.suffix(2).contains(ink)
        let ring = neutral ? (active ? Palette.accent : Palette.secondary) : (active ? Palette.ink : color)
        return Button { session.setInk(ink) } label: {
            Circle().fill(color)
                .overlay { if neutral { Circle().strokeBorder(Palette.outline) } }
                .padding(4)
                .overlay { Circle().strokeBorder(ring, lineWidth: 1.6) }
                .frame(width: 22, height: 22).contentShape(Circle())
        }
        .buttonStyle(.plain).accessibilityLabel(title).help(title)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var extraTools: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Tool.allCases.filter { !primary.contains($0) }) { tool in
                Button {
                    session.choose(tool)
                    moreTools = false
                } label: {
                    HStack {
                        Image(systemName: tool.symbol).frame(width: 20)
                        Text(tool.name)
                        Spacer()
                        Text(tool.key.uppercased()).foregroundStyle(Palette.secondary)
                    }
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            Divider()
            HStack {
                swatch(Ink.paints.last ?? Ink(0x15161B))
                ColorPicker(L("Custom color", "自定义颜色"), selection: Binding(
                    get: { Color(nsColor: session.ink.color) },
                    set: { session.setInk(Ink(NSColor($0))) }
                ), supportsOpacity: false)
            }
        }
        .font(.system(size: 13)).padding(16).frame(width: 202)
    }

    private var canvas: some View {
        GeometryReader { geometry in
            let view = Viewport(session.renderer.composition, in: CGRect(origin: .zero, size: geometry.size),
                                zoom: session.magnification, pan: session.pan)
            let scale = "\(Int((view.scale * 100).rounded()))%"
            let count = session.annotations.count
            ZStack(alignment: .bottomLeading) {
                Palette.canvas
                CanvasHost(session: session)
                HStack(spacing: 6) {
                    Button {
                        showZoom.toggle()
                    } label: {
                        Text(session.magnification == 0 ? L("Fit · ", "适应 · ") + scale : scale)
                            .monospacedDigit().padding(.horizontal, 9).frame(height: 26).card(radius: 6)
                    }
                    .buttonStyle(.plain)
                    .popover(isPresented: $showZoom) {
                        HStack {
                            ToolButton(symbol: "minus.magnifyingglass", title: L("Zoom out", "缩小") + " ⌘−") {
                                session.zoom(0.8)
                            }
                            Button(L("Fit", "适应窗口")) { session.fit() }.help("⌘0")
                            ToolButton(symbol: "plus.magnifyingglass", title: L("Zoom in", "放大") + " ⌘+") {
                                session.zoom(1.25)
                            }
                        }.padding(8)
                    }
                    Text("\(count) " + L(count == 1 ? "annotation" : "annotations", "个标注"))
                        .padding(.horizontal, 9).frame(height: 26).card(radius: 6)
                    Button {
                        session.showingShortcuts.toggle()
                        session.focusCanvas()
                    } label: {
                        Image(systemName: "keyboard").frame(width: 34, height: 26).card(radius: 6)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L("Keyboard shortcuts", "键盘快捷键") + "  ⌘/")
                    .help(L("Keyboard shortcuts", "键盘快捷键") + "  ⌘/")
                    if session.tool == .select, let layer = session.selected {
                        let box = layer.box.integral
                        Text(verbatim: "X \(Int(box.minX))   Y \(Int(box.minY))   ·   \(Int(box.width)) × \(Int(box.height)) px")
                            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.85)
                            .padding(.horizontal, 9).frame(height: 26).card(radius: 6)
                    }
                }
                .font(.system(size: 12)).foregroundStyle(Palette.secondary)
                .padding(.leading, 16).padding(.bottom, 14)
                if session.showingShortcuts {
                    shortcuts.padding(.leading, 16).padding(.bottom, 50)
                }
            }
        }
        .clipped()
        .overlay(alignment: .top) {
            if let message = session.message, !session.showingShortcuts {
                Text(message).font(.callout).padding(10)
                    .background(.regularMaterial, in: Capsule()).padding(.top, 14)
                    .accessibilityLabel(message)
                    .allowsHitTesting(false)
            }
        }
    }

    private var shortcuts: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L("Keyboard shortcuts", "键盘快捷键")).font(.system(size: 14, weight: .semibold))
                Spacer()
                ToolButton(symbol: "xmark", title: L("Close shortcuts", "关闭快捷键") + "  Esc", size: 20, fontSize: 10) {
                    session.showingShortcuts = false
                    session.focusCanvas()
                }
            }
            Palette.outline.frame(height: 1)
            HStack(alignment: .top, spacing: 20) {
                VStack(spacing: 5) {
                    ForEach(Tool.allCases) { tool in
                        shortcut(tool.name, tool.key.uppercased(), symbol: tool.symbol)
                    }
                    shortcut(L("Privacy scan", "隐私识别"), "⇧⌘F", symbol: "text.viewfinder")
                }.frame(width: 176)
                Palette.outline.frame(width: 1)
                VStack(spacing: 5) {
                    shortcut(L("Insert layer / edit text", "插入图层 / 编辑文字"), "↩")
                    shortcut(L("Move / resize", "移动 / 调整大小"), "←↑↓→ / ⇧←↑↓→")
                    shortcut(L("Step by 10 pixels", "每次调整 10 像素"), "⌥←↑↓→")
                    shortcut(L("Switch layers", "切换图层"), "⌘[ / ⌘]")
                    shortcut(L("Show / hide", "显示 / 隐藏"), "⇧⌘H")
                    shortcut(L("Delete / deselect", "删除 / 取消选择"), "⌫ / Esc")
                    shortcut(L("Color / line width", "颜色 / 线宽"), "1–6 / [ ]")
                    shortcut(L("Undo / redo", "撤销 / 重做"), "⌘Z / ⇧⌘Z")
                    shortcut(L("Zoom / fit", "缩放 / 适应"), "⌘+ − / ⌘0")
                    shortcut(L("Save to Shelf", "保存到 Shelf"), "⌘S")
                    shortcut(L("Copy / export", "复制 / 导出"), "⌘C / ⇧⌘S")
                    shortcut(L("Redact matches / dismiss", "遮盖匹配项 / 忽略"), "⌘↩ / ⌘.")
                    shortcut(L("Keyboard shortcuts", "键盘快捷键"), "⌘/")
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16).frame(width: 510).card(Palette.inspector, radius: 12)
        .compositingGroup()
        .shadow(color: .black.opacity(0.2), radius: 10, y: 4)
        .accessibilityElement(children: .contain)
    }

    private func shortcut(_ title: String, _ key: String, symbol: String? = nil) -> some View {
        HStack(spacing: 7) {
            if let symbol { Image(systemName: symbol).frame(width: 16).accessibilityHidden(true) }
            Text(title)
            Spacer(minLength: 4)
            Text(verbatim: key).foregroundStyle(Palette.secondary)
        }
        .font(.system(size: 12.5)).frame(height: 17).lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}

private struct Inspector: View {
    @ObservedObject var session: EditingSession
    @PanelState private var moreColors = false
    @PanelState private var showExport = false
    private var paperNames: [String] {
        [L("Slate", "石板灰"), L("Sand", "沙色"), L("Mint", "薄荷绿"),
         L("Coral", "珊瑚橙"), L("Graphite", "石墨黑")]
    }

    private func bind<T>(_ keyPath: WritableKeyPath<Backdrop, T>) -> Binding<T> {
        Binding(get: { session.markup.backdrop[keyPath: keyPath] },
                set: { newValue in session.edit { $0.backdrop[keyPath: keyPath] = newValue } })
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        backdrop
                        privacy.padding(.top, 18).id("privacy")
                        layerList.padding(.top, 17)
                    }
                    .padding(.horizontal, 20).padding(.top, 22).padding(.bottom, 12)
                }
                .onChange(of: session.selection) { _, id in
                    if let id, session.tool == .select { proxy.scrollTo(id) }
                }
                .onChange(of: session.suggestions.isEmpty) { _, empty in
                    if !empty { proxy.scrollTo("privacy") }
                }
            }
            exportControls
        }
        .font(.system(size: 13)).background(Palette.inspector)
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.system(size: 15, weight: .semibold)).frame(height: 19)
    }

    private var backdrop: some View {
        let paper = session.markup.backdrop.paper
        let name = paper.flatMap { ink in
            Ink.papers.firstIndex(of: ink).map { paperNames[$0] } ?? String(format: "#%06X", ink.rgb)
        } ?? L("Transparent", "透明")
        return VStack(alignment: .leading, spacing: 0) {
            heading(L("Backdrop", "背景"))
            HStack(spacing: 0) {
                ForEach(Ink.papers.indices, id: \.self) { index in
                    paperButton(Ink.papers[index], title: paperNames[index])
                    Spacer(minLength: 0)
                }
                paperButton(nil, title: L("None", "无"))
            }.padding(.top, 11)
            Button { moreColors.toggle() } label: {
                HStack(spacing: 5) {
                    Text(name)
                    Image(systemName: "chevron.down").font(.system(size: 8))
                }
                .foregroundStyle(Palette.secondary).frame(height: 16)
            }
            .buttonStyle(.plain).padding(.top, 6)
            .help(L("Custom backdrop & reset", "自定义背景色与重置"))
            .popover(isPresented: $moreColors) {
                VStack(spacing: 12) {
                    ColorPicker(L("Background color", "背景色"), selection: Binding(
                        get: { Color(nsColor: (session.markup.backdrop.paper ?? Ink.papers[0]).color) },
                        set: { setPaper(Ink(NSColor($0))) }
                    ), supportsOpacity: false)
                    Button(L("Reset backdrop", "重置背景")) {
                        session.edit { $0.backdrop = Backdrop() }
                        moreColors = false
                    }
                }.padding(16)
            }
            slider(L("Padding", "内边距"), bind(\.padding), range: 96, limit: 192).padding(.top, 10)
            slider(L("Corner radius", "圆角"), bind(\.radius), range: 24, limit: 96).padding(.top, 15)
            segments(L("Shadow", "阴影"), Shadow.allCases, bind(\.shadow)) { $0.title }.padding(.top, 15)
            segments(L("Aspect ratio", "画面比例"), Aspect.allCases, bind(\.aspect)) {
                $0 == .auto ? L("Auto", "自动") : $0.rawValue
            }.padding(.top, 13)
        }
    }

    private func paperButton(_ ink: Ink?, title: String) -> some View {
        let active = session.markup.backdrop.paper == ink
        let shape = RoundedRectangle(cornerRadius: 8)
        return Button { setPaper(ink) } label: {
            shape.fill(ink.map { Color(nsColor: $0.color) } ?? Palette.inspector)
                .overlay { shape.strokeBorder(active ? Palette.accent : Palette.outline, lineWidth: 2) }
                .overlay {
                    if ink == nil {
                        Text(title).font(.system(size: 10)).foregroundStyle(Palette.secondary)
                    }
                }
                .frame(width: 36, height: 36).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title).accessibilityAddTraits(active ? .isSelected : []).help(title)
    }

    private func setPaper(_ ink: Ink?) {
        session.edit {
            if ink != nil && $0.backdrop == Backdrop() {
                $0.backdrop = Backdrop(paper: ink, padding: 48, radius: 10, shadow: .soft)
            } else { $0.backdrop.paper = ink }
        }
    }

    private func segments<T: Hashable>(_ title: String, _ options: [T], _ value: Binding<T>,
                                       label: @escaping (T) -> String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).frame(height: 16)
            HStack(spacing: 2) {
                ForEach(options, id: \.self) { option in
                    let active = value.wrappedValue == option
                    Button { value.wrappedValue = option } label: {
                        Text(label(option)).font(.system(size: 12, weight: active ? .medium : .regular))
                            .frame(maxWidth: .infinity).frame(height: 24)
                            .foregroundStyle(active ? Palette.ink : Palette.secondary)
                            .background(active ? Palette.active : .clear, in: RoundedRectangle(cornerRadius: 5))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
                }
            }
            .padding(4).card()
            .accessibilityElement(children: .contain).accessibilityLabel(title)
        }
    }

    private func slider(_ title: String, _ value: Binding<CGFloat>, range: CGFloat, limit: CGFloat) -> some View {
        // Fine adjustment for everyday values, with the last quarter for large backdrops.
        let split = 0.75 * range
        let fraction = value.wrappedValue <= split ? value.wrappedValue / range
            : min(1, 0.75 + 0.25 * (value.wrappedValue - split) / (limit - split))
        return VStack(spacing: 7) {
            HStack {
                Text(title)
                Spacer()
                Text("\(Int(value.wrappedValue)) px").monospacedDigit().foregroundStyle(Palette.secondary)
            }.frame(height: 16)
            GeometryReader { bounds in
                let track = bounds.size.width - 16
                let offset = fraction * track
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.track).frame(height: 7).padding(.horizontal, 2)
                    Capsule().fill(Palette.accent).frame(width: offset + 6, height: 7).padding(.leading, 2)
                    Circle().fill(Palette.accent).frame(width: 16, height: 16).offset(x: offset)
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    session.beginEdit()
                    let x = min(1, max(0, (drag.location.x - 8) / max(1, track)))
                    value.wrappedValue = (x <= 0.75 ? x * range : split + (x - 0.75) * 4 * (limit - split)).rounded()
                }.onEnded { _ in session.endEdit() })
            }.frame(height: 16)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title).accessibilityValue("\(Int(value.wrappedValue)) px")
        .accessibilityAdjustableAction { direction in
            value.wrappedValue = min(limit, max(0, value.wrappedValue + (direction == .increment ? 1 : -1)))
        }
        .focusable()
        .onKeyPress(.leftArrow) { value.wrappedValue = max(0, value.wrappedValue - 1); return .handled }
        .onKeyPress(.rightArrow) { value.wrappedValue = min(limit, value.wrappedValue + 1); return .handled }
    }

    private var privacy: some View {
        VStack(alignment: .leading, spacing: 9) {
            heading(L("Privacy", "隐私"))
            if session.scanning {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(L("Scanning locally…", "本机识别中…"))
                    Spacer()
                    Button(L("Cancel", "取消"), action: session.cancelScan)
                        .help(L("Cancel scan", "取消识别") + "  ⌘.")
                }.frame(height: 20)
            } else {
                HStack {
                    Button(action: session.toggleBlur) {
                        HStack(spacing: 10) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(session.autoBlurred ? Palette.action : .white)
                                .frame(width: 16, height: 16)
                                .overlay {
                                    if session.autoBlurred {
                                        Image(systemName: "checkmark").font(.system(size: 12, weight: .bold))
                                            .foregroundStyle(.white)
                                    } else {
                                        RoundedRectangle(cornerRadius: 2).strokeBorder(Palette.checkboxEdge)
                                    }
                                }
                            Text(L("Auto-blur emails & tokens", "自动模糊邮箱和密钥"))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(session.autoBlurred ? L("On", "开启") : L("Off", "关闭"))
                    Spacer()
                    ToolButton(symbol: "text.viewfinder", title: L("Find emails & keys to redact", "查找邮箱和密钥并遮盖") + "  ⇧⌘F",
                               size: 20) { session.scan() }
                }.frame(height: 20)
            }
            HStack(spacing: 10) {
                Image(systemName: "lock.fill").frame(width: 16).foregroundStyle(Palette.secondary)
                Text(L("Location stripped on export", "导出时自动移除位置信息"))
            }.frame(height: 20)
            if !session.suggestions.isEmpty {
                Text(L("Outlined areas are not hidden yet.", "虚线标记处尚未遮盖。")).foregroundStyle(Palette.secondary)
                HStack {
                    Button(L("Redact", "遮盖") + " (\(session.suggestions.count))") { session.coverSuggestions() }
                        .buttonStyle(.borderedProminent)
                        .help(L("Redact matches", "遮盖匹配项") + "  ⌘↩")
                    Button(L("Dismiss", "忽略")) { session.suggestions.removeAll() }
                        .help(L("Dismiss matches", "忽略匹配项") + "  ⌘.")
                }
            }
        }
    }

    private var layerList: some View {
        let layers = session.annotations
        return VStack(alignment: .leading, spacing: 11) {
            HStack {
                heading(L("Annotations", "标注图层"))
                    .help(L("Previous / next layer", "上一图层 / 下一图层") + "  ⌘[ / ⌘]")
                Spacer()
                if session.selected != nil {
                    ToolButton(symbol: "trash", title: L("Delete layer", "删除图层"), size: 20, action: session.removeSelected)
                }
            }.frame(height: 19)
            if layers.isEmpty {
                Text(L("Drag to annotate or choose a tool and press Return. Try X then Return to redact. Press ⌘/ for shortcuts.",
                       "拖动添加标注，或选择工具后按回车。按 X 再按回车添加遮盖，按 ⌘/ 查看快捷键。"))
                    .foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(spacing: 0) {
                    ForEach(layers) { layer in
                        annotation(layer)
                    }
                }.clipShape(RoundedRectangle(cornerRadius: 9)).card(Palette.row, radius: 9)
            }
        }
    }

    private func annotation(_ layer: Layer) -> some View {
        let selected = session.selection == layer.id
        // A hidden layer reads as inactive: neutral swatch and secondary text.
        let swatch = layer.visible ? Color(nsColor: layer.ink.color) : Palette.windowButton
        let mark = layer.visible ? Color(nsColor: layer.ink.contrasting) : Palette.secondary
        return HStack(spacing: 5) {
            Button { session.select(layer) } label: {
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(swatch)
                        .frame(width: 10, height: 10)
                        .overlay {
                            RoundedRectangle(cornerRadius: 3).strokeBorder(Palette.ink.opacity(0.2), lineWidth: 0.5)
                            if selected {
                                Image(systemName: "checkmark").font(.system(size: 8, weight: .bold))
                                    .foregroundStyle(mark)
                            }
                        }
                    Text(layer.title).lineLimit(1)
                        .foregroundStyle(layer.visible ? Palette.ink : Palette.secondary)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(layer.title)
            .accessibilityAddTraits(selected ? .isSelected : [])
            if selected && layer.tool == .text {
                ToolButton(symbol: "pencil", title: L("Edit text", "编辑文字"), size: 20) { session.askText(layer) }
            }
            Button { session.toggleVisibility(layer) } label: {
                Text(layer.visible ? L("Shown", "显示") : L("Hidden", "隐藏"))
                    .foregroundStyle(layer.visible ? Palette.secondary : Palette.emphasis)
                    .fixedSize().frame(maxHeight: .infinity).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel((layer.visible ? L("Hide", "隐藏") : L("Show", "显示")) + " " + layer.title)
            .help((layer.visible ? L("Hide", "隐藏") : L("Show", "显示")) + (selected ? "  ⇧⌘H" : ""))
        }
        .font(.system(size: 12)).frame(height: 30)
        .padding(.horizontal, 11)
        .background(selected ? Palette.active : .clear)
        .overlay(alignment: .bottom) { Palette.line.frame(height: 1) }
    }

    private var exportControls: some View {
        let size = session.renderer.composition.size
        let pixels = "\(Int(size.width) * session.scale) × \(Int(size.height) * session.scale)"
        let label = "\(session.format.rawValue.uppercased()) · \(session.scale)× · \(pixels)"
        return VStack(spacing: 5) {
            Button { showExport.toggle() } label: {
                HStack {
                    Text(L("Export", "导出")).foregroundStyle(Palette.secondary)
                    Spacer()
                    Text(verbatim: label)
                }.frame(height: 16).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(L("Export format and scale", "导出格式和倍率"))
            .popover(isPresented: $showExport, arrowEdge: .top) {
                VStack(spacing: 12) {
                    segments(L("File format", "导出格式"), ImageFormat.allCases, $session.format) {
                        $0.rawValue.uppercased()
                    }
                    segments(L("Scale", "导出倍率"), [1, 2], $session.scale) { "\($0)×" }
                    Button {
                        showExport = false
                        session.export()
                    } label: {
                        Text(L("Export", "导出") + " · " + pixels).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).disabled(session.exporting)
                }
                .padding(16).frame(width: 300)
            }
            HStack {
                Text(L("Original", "原图")).foregroundStyle(Palette.secondary)
                Spacer()
                Text(L("Kept on Shelf", "保留在 Shelf"))
            }.frame(height: 16)
        }
        .font(.system(size: 12)).padding(.horizontal, 20).padding(.top, 11).padding(.bottom, 22)
    }
}
