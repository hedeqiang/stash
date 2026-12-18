import SwiftUI

private struct TranslationHover: ViewModifier {
    @ViewState private var hovering = false
    func body(content: Content) -> some View {
        content
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .fill(TranslationStyle.overlayInk.opacity(hovering ? 0.085 : 0))
                    .allowsHitTesting(false)
            }
            .onHover { hovering = $0 }
    }
}

/// The original card has 38 pt for the source and 53 pt for the translation.
/// Measure the wrapped text inside each scroll view, including explicit line breaks.
private struct TextHeights: Equatable, PreferenceKey {
    var source: CGFloat = 38
    var result: CGFloat = 53
    static let defaultValue = TextHeights()

    static func reduce(value: inout TextHeights, nextValue: () -> TextHeights) {
        let next = nextValue()
        value.source = max(value.source, next.source)
        value.result = max(value.result, next.result)
    }

    var preferredSource: CGFloat { min(132, max(38, ceil(source))) }
    func panelHeight(comparing: Bool) -> CGFloat {
        let label: CGFloat = comparing ? 24 : 0
        return 222 + (preferredSource - 38) + (max(53, ceil(result)) - 53) + label
    }
}

struct TranslationCard: View {
    @Bindable var workspace: TranslationWorkspace
    let copy: (String) -> Void
    let paste: (String) -> Void
    let manage: (() -> Void)?
    let close: () -> Void
    var screenshot = false
    var demo = false
    var showEngines: (() -> Void)?
    var resize: ((Bool, CGFloat) -> Void)?
    @ViewState private var heights = TextHeights()
    @FocusState private var focused: Bool
    private typealias Style = TranslationStyle

    private var choices: [TranslationPreferences.Choice] { workspace.preferences.choices }
    private var pending: Bool { workspace.pending }
    private var local: Bool { workspace.provider == "apple" && workspace.compareWith == nil }
    private var waitingOrFailed: Bool {
        workspace.consent != nil || workspace.result.pending || workspace.result.failure != nil
    }
    var engineIndicator: Color { waitingOrFailed ? Style.warning : Style.ready }
    var statusIndicator: Color {
        if waitingOrFailed || workspace.comparison.pending || workspace.comparison.failure != nil ||
            (workspace.notice != nil && !workspace.result.complete) { return Style.warning }
        return local ? Style.ready : Style.emphasis
    }
    private var title: String {
        workspace.isSelection ? localized("Selection", "划词翻译") :
            screenshot ? localized("Screen", "截图翻译") : localized("Input", "输入翻译")
    }

    var body: some View {
        VStack(spacing: 0) {
            header.padding(.leading, 17).padding(.trailing, 13).padding(.top, 1).frame(height: 47).background(Style.panel)
            Style.divider.frame(height: 1)
            if workspace.editing {
                editor
            } else if let choice = workspace.consent {
                privacyPrompt(choice)
            } else {
                GeometryReader { geometry in
                    VStack(alignment: .leading, spacing: 15.5) {
                        // Reserve space for the result if the screen constrains growth.
                        let label: CGFloat = workspace.compareWith == nil ? 0 : 24
                        let room = max(38, geometry.size.height - 15.5 - 53 - label)
                        source.frame(height: min(heights.preferredSource, room))
                        HStack(alignment: .top, spacing: 12) {
                            column(workspace.result, provider: workspace.provider)
                            if let second = workspace.compareWith {
                                Style.border.frame(width: 1)
                                column(workspace.comparison, provider: second)
                            }
                        }
                    }
                }.padding(.horizontal, 17).padding(.top, 14.5).padding(.bottom, 9)
            }
            Style.divider.frame(height: 1)
            footer.padding(.leading, 17).padding(.trailing, 9).frame(height: 43)
        }
        .background(Style.base)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Style.overlayInk.opacity(0.09)))
        .foregroundStyle(Style.label)
        .controlSize(.small)
        .tint(Style.accent)
        .onAppear { focused = workspace.editing }
        .onChange(of: workspace.editing) { focused = workspace.editing }
        .onPreferenceChange(TextHeights.self) { measured in
            heights = measured
            let comparing = workspace.compareWith != nil
            resize?(comparing, measured.panelHeight(comparing: comparing))
        }
        .onChange(of: workspace.compareWith != nil) { _, comparing in
            resize?(comparing, heights.panelHeight(comparing: comparing))
        }
        .contextMenu { actions }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Menu {
                actions
            } label: {
                HStack(spacing: 9) {
                    ZStack {
                        Text("文").font(.system(size: 8, weight: .semibold)).offset(x: -3, y: -2)
                        Text("A").font(.system(size: 9, weight: .semibold)).offset(x: 3, y: 3)
                    }.frame(width: 14, height: 14).foregroundStyle(Style.emphasis).accessibilityHidden(true)
                    Text(title).font(.system(size: 13, weight: .semibold))
                }
            }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .modifier(TranslationHover())
                .help(localized("Edit, read aloud or compare translations", "编辑、朗读或对比译文"))
            HStack(spacing: 7.5) {
                languageMenu(input: true)
                Image(systemName: "arrow.right").font(.system(size: 9, weight: .medium))
                    .foregroundStyle(Style.muted)
                languageMenu(input: false)
            }
            .padding(.horizontal, 11).frame(height: 28)
            .background(Style.control, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Style.border))
            .layoutPriority(1)
            if workspace.source.isEmpty && !workspace.sourceText.isEmpty {
                Text(localized("Auto-detected", "自动检测")).font(.system(size: 12)).foregroundStyle(Style.muted)
            }
            Spacer(minLength: 0)
            if demo {
                Text(localized("Demo", "示例")).foregroundStyle(Style.muted)
            } else if let showEngines {
                Button(action: showEngines) { engineLabel }.buttonStyle(.plain)
                    .modifier(TranslationHover())
                    .accessibilityLabel(localized("Change translation service", "切换翻译服务"))
            } else {
                Menu {
                    ForEach(choices) { choice in Button(choice.name) { workspace.choose(choice.id) } }
                    if let manage { Button(localized("Manage services…", "管理服务…")) { close(); manage() } }
                } label: { engineLabel }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            }
        }.lineLimit(1)
    }

    private var engineLabel: some View {
        HStack(spacing: 7) {
            Circle().fill(engineIndicator).frame(width: 7, height: 7)
            Text(workspace.provider == "apple" ? "Apple" : name(workspace.provider))
                .font(.system(size: 12)).lineLimit(1).truncationMode(.tail)
            Image(systemName: "chevron.down").font(.system(size: 8)).foregroundStyle(Style.muted)
        }
        .padding(.horizontal, 11).frame(minWidth: 86, maxWidth: 138).fixedSize(horizontal: true, vertical: false)
        .frame(height: 26)
        .background(Style.control, in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Style.border))
        .contentShape(Rectangle())
    }

    @ViewBuilder private var actions: some View {
        if !workspace.editing {
            Button(localized("Edit text", "编辑原文")) {
                guard workspace.checkSource() else { return }
                workspace.reset()
                workspace.editing = true
            }
            Button(localized("Read original or stop", "朗读原文或停止")) {
                workspace.speak(workspace.sourceText, language: workspace.detected)
            }
            if workspace.result.complete {
                Button(localized("Read translation or stop", "朗读译文或停止")) {
                    workspace.speak(workspace.result.text, language: workspace.destination)
                }
            }
            Divider()
        }
        if !local {
            Menu(localized("Mode", "模式")) {
                ForEach(Prompt.allCases, id: \.self) { mode in
                    Button {
                        workspace.prompt = mode
                        workspace.refreshTranslation()
                    } label: {
                        if workspace.prompt == mode { Label(mode.title, systemImage: "checkmark") }
                        else { Text(mode.title) }
                    }
                }
            }
        }
        if choices.count > 1 {
            Menu(localized("Compare with", "对比译文")) {
                Button(localized("Off", "关闭")) { workspace.compareWith = nil; workspace.refreshTranslation() }
                ForEach(choices.filter { $0.id != workspace.provider }) { choice in
                    Button(choice.name) { workspace.compareWith = choice.id; workspace.refreshTranslation() }
                }
            }
        }
        if let manage { Button(localized("Manage services…", "管理服务…")) { close(); manage() } }
        Button(localized("Close", "关闭")) { close() }.keyboardShortcut(.cancelAction)
    }

    private func languageMenu(input: Bool) -> some View {
        let current = input ? workspace.source : workspace.target
        let actual = input ? workspace.detected : workspace.destination
        return Menu {
            languageOption("", label: localized("Automatic", "自动"), current: current, input: input)
            Divider()
            ForEach(TranslationPreferences.languages, id: \.self) { tag in
                languageOption(tag, label: TranslationPreferences.name(tag), current: current, input: input)
            }
        } label: {
            Text(input && current.isEmpty && workspace.sourceText.isEmpty ?
                 localized("Detect", "自动检测") : TranslationPreferences.name(actual))
                .font(.system(size: 12))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .modifier(TranslationHover())
        .accessibilityLabel(input ? localized("Source language", "原文语言") : localized("Target language", "目标语言"))
        .help(current.isEmpty ? localized("Automatic", "自动") : TranslationPreferences.name(current))
    }

    private func languageOption(_ tag: String, label: String, current: String, input: Bool) -> some View {
        Button {
            if input { workspace.source = tag } else { workspace.target = tag }
            workspace.refreshTranslation()
        } label: {
            if current == tag { Label(label, systemImage: "checkmark") }
            else { Text(label) }
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 8) {
            let hint = localized("Enter or paste text", "输入或粘贴文字")
            TextField(hint, text: $workspace.sourceText, prompt: Style.placeholder(hint), axis: .vertical)
                .lineLimit(3...4).textFieldStyle(.plain).font(.system(size: 15))
                .foregroundStyle(Style.label).tint(Style.emphasis)
                .padding(9).background(Style.control, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(focused ? Style.emphasis : Style.border))
                .focused($focused)
            Text(localized("Return to translate · Return again to paste · Shift-Return for a new line",
                           "回车翻译 · 再按回车粘贴译文 · Shift-回车换行"))
                .font(.system(size: 12)).foregroundStyle(Style.muted)
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, 16).padding(.vertical, 11)
    }

    private var source: some View {
        HStack(spacing: 10) {
            Rectangle().fill(Style.muted.opacity(0.3)).frame(width: 2)
            ScrollView {
                Text(workspace.sourceText)
                    .font(.system(size: 12.55)).tracking(0.035).lineSpacing(4.5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .background {
                        GeometryReader { proxy in
                            Color.clear.preference(key: TextHeights.self, value: TextHeights(source: proxy.size.height))
                        }
                    }
            }
        }.foregroundStyle(Style.muted)
    }

    private func column(_ lane: TranslationResult, provider: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if workspace.compareWith != nil {
                HStack {
                    Text(name(provider)).font(.caption.weight(.semibold)).foregroundStyle(Style.muted).lineLimit(1)
                    Spacer(minLength: 0)
                    if lane.complete {
                        icon("speaker.wave.2", localized("Read translation or stop", "朗读译文或停止"), size: 20) {
                            workspace.speak(lane.text, language: workspace.destination)
                        }
                        if lane === workspace.comparison {
                            icon("tray", localized("Save to Shelf", "保存至 Shelf"), size: 20) { workspace.save(lane.text) }
                            icon("square.on.square", localized("Copy translation", "复制译文"), size: 20) { copyResult(lane) }
                            icon("arrow.left.arrow.right", localized("Paste second translation", "粘贴第二个译文"), size: 20) {
                                paste(lane.text)
                            }
                        }
                    }
                }.frame(height: 20)
            }
            ScrollView {
                if let failure = lane.failure {
                    Text(failure).font(.system(size: 13)).frame(maxWidth: .infinity, alignment: .leading)
                } else if lane.pending, let system = lane.system, let job = system.job, job.phase == .needsDownload {
                    HStack(spacing: 10) {
                        Text(localized("Download language packs to translate on this Mac.",
                                       "需要先下载语言包，才能在本机翻译。"))
                            .font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button(localized("Download…", "下载语言包…")) {
                            if workspace.checkSource() { system.requestDownload(job.id) }
                        }
                            .buttonStyle(ServiceButton(prominent: true)).fixedSize()
                    }
                } else if lane.pending && lane.text.isEmpty {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(lane.system?.job?.phase == .preparing ? localized("Preparing language packs…", "正在准备语言包…") :
                                localized("Translating…", "正在翻译…")).font(.system(size: 13)).foregroundStyle(Style.muted)
                        Spacer()
                    }
                } else {
                    Text(lane.text).font(.system(size: 16)).tracking(0.09).lineSpacing(7.5)
                        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .background {
                            GeometryReader { proxy in
                                Color.clear.preference(key: TextHeights.self, value: TextHeights(result: proxy.size.height))
                            }
                        }
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background { lane.system?.sessionView }
    }

    private func privacyPrompt(_ choice: TranslationPreferences.Choice) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(localized("Send text to \(choice.name)?", "允许向 \(choice.name) 发送原文？"))
                .font(.headline).lineLimit(1)
            ScrollView {
                Text(localized("The service receives your text, language pair and instruction. Destination: ",
                               "服务会收到原文、语言对和提示词。发送至 ") + (choice.destination ?? ""))
                    .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            }
            HStack {
                Button(localized("Use Apple instead", "使用系统翻译")) {
                    workspace.compareWith = nil
                    workspace.choose("apple")
                }.buttonStyle(ServiceButton())
                Button(localized("Allow this service", "允许此服务")) { workspace.allow(choice) }
                    .buttonStyle(ServiceButton(prominent: true))
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(12)
    }

    func requestSelectionAccess() {
        guard workspace.editing, workspace.sourceText.isEmpty, let request = workspace.requestAccessibility else { return }
        close()
        request()
    }

    private var footer: some View {
        HStack(spacing: 2) {
            let status = workspace.notice ?? privacyStatus
            Circle().fill(statusIndicator)
                .frame(width: 7, height: 7).padding(.trailing, 8)
            Text(status).font(.system(size: 11.6)).foregroundStyle(Style.muted).lineLimit(2)
                .truncationMode(.middle).help(status)
            Spacer(minLength: 0)
            if pending {
                Button(localized("Cancel", "取消")) {
                    workspace.reset()
                    workspace.notice = localized("Cancelled. Press Return to retry.", "已取消，按回车可重试。")
                }.buttonStyle(ServiceButton())
            } else if workspace.result.complete {
                icon("arrow.left.arrow.right", workspace.isSelection ? localized("Replace ↵", "替换 ↵") : localized("Paste ↵", "粘贴 ↵"),
                     highlighted: true) { workspace.submit(paste: paste) }
                icon("square.on.square", localized("Copy translation", "复制译文")) { copyResult(workspace.result) }
                icon("tray", localized("Save to Shelf", "保存至 Shelf")) { workspace.save(workspace.result.text) }
            } else if workspace.requestAccessibility != nil {
                Button(localized("Allow Accessibility…", "允许辅助功能…"), action: requestSelectionAccess)
                    .buttonStyle(ServiceButton(prominent: true)).fixedSize()
            } else if workspace.consent == nil {
                Button(localized("Translate ↵", "翻译 ↵")) { workspace.submit(paste: paste) }
                    .buttonStyle(ServiceButton(prominent: true))
                    .disabled(workspace.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private var privacyStatus: String {
        if demo { return localized("Offline demo · sample text only", "离线演示 · 仅支持示例原文") }
        if local { return workspace.localStatus }
        var destinations = [workspace.result.requestedDestination, workspace.comparison.requestedDestination]
            .compactMap { $0 }
        if workspace.result.fallback || workspace.comparison.fallback {
            destinations.insert(localized("Using Apple fallback", "已退回系统翻译"), at: 0)
        } else if destinations.isEmpty {
            destinations = [workspace.provider, workspace.compareWith].compactMap { id in
                choices.first { $0.id == id }?.destination
            }
        }
        return destinations.joined(separator: " · ")
    }

    private func name(_ id: String) -> String { choices.first { $0.id == id }?.name ?? id }

    private func copyResult(_ lane: TranslationResult) {
        guard workspace.checkSource(), lane.complete else { return }
        copy(lane.text)
        workspace.notice = localized("Copied", "已复制")
    }

    private func icon(_ symbol: String, _ title: String, size: CGFloat = 30,
                      highlighted: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if symbol == "arrow.left.arrow.right" {
                    Path { path in
                        path.move(to: CGPoint(x: 1, y: 3))
                        path.addLine(to: CGPoint(x: 10, y: 3))
                        path.addLine(to: CGPoint(x: 8, y: 1))
                        path.move(to: CGPoint(x: 12, y: 10))
                        path.addLine(to: CGPoint(x: 3, y: 10))
                        path.addLine(to: CGPoint(x: 5, y: 12))
                    }.stroke(style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
                        .frame(width: 13, height: 13)
                } else if symbol == "tray" {
                    Path { path in
                        path.addRoundedRect(in: CGRect(x: 0.5, y: 7.5, width: 12, height: 4), cornerSize: CGSize(width: 1, height: 1))
                        path.move(to: CGPoint(x: 2, y: 5))
                        path.addLine(to: CGPoint(x: 11, y: 5))
                        path.move(to: CGPoint(x: 4, y: 2.5))
                        path.addLine(to: CGPoint(x: 9, y: 2.5))
                    }.stroke(style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
                        .frame(width: 13, height: 13)
                } else {
                    Image(systemName: symbol).font(.system(size: size == 30 ? 12 : 11, weight: .medium))
                }
            }
                .foregroundStyle(highlighted ? Style.emphasis : Style.muted)
                .frame(width: size, height: size)
                .background(highlighted ? Style.accent.opacity(0.17) : .clear, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).modifier(TranslationHover()).help(title).accessibilityLabel(title)
    }
}

enum TranslationMode: Int, CaseIterable {
    case selection, screenshot, input
    var title: String {
        switch self {
        case .selection: localized("Selection", "划词翻译")
        case .screenshot: localized("Screen", "截图翻译")
        case .input: localized("Input", "输入翻译")
        }
    }
    var symbol: String { ["textformat", "viewfinder", "keyboard"][rawValue] }
}

struct TranslationModeBar: View {
    let mode: TranslationMode
    let shortcuts: [String]
    let switchMode: (TranslationMode) -> Void
    let manage: (() -> Void)?
    private typealias Style = TranslationStyle

    var body: some View {
        HStack(spacing: 3) {
            ForEach(TranslationMode.allCases, id: \.rawValue) { item in
                Button { switchMode(item) } label: {
                    Group {
                        if item == .selection { Text("T").font(.system(size: 16, weight: .medium)) }
                        else { Image(systemName: item.symbol).font(.system(size: 13)) }
                    }
                    .frame(width: 36, height: 36)
                    .foregroundStyle(item == mode ? Color.white : Style.label)
                    .background(item == mode ? Style.prominent : Color.clear, in: RoundedRectangle(cornerRadius: 9))
                    .contentShape(Rectangle())
                }.modifier(TranslationHover()).help(item.title + "  " + shortcut(item))
                    .accessibilityLabel(item.title)
                    .accessibilityAddTraits(item == mode ? .isSelected : [])
            }
            HStack(spacing: 5) {
                Text(mode.title)
                Text(shortcut(mode)).foregroundStyle(Style.muted)
            }.lineLimit(1).font(.system(size: 12)).padding(.horizontal, 9)
            if let manage {
                Style.border.frame(width: 1, height: 22)
                Button(action: manage) {
                    Image(systemName: "slider.horizontal.3").font(.system(size: 13))
                        .frame(width: 36, height: 36).contentShape(Rectangle())
                }.modifier(TranslationHover()).help(localized("Manage services…", "管理服务…"))
                    .accessibilityLabel(localized("Manage services", "管理服务"))
            }
        }
        .padding(6).buttonStyle(.plain).foregroundStyle(Style.label)
        .background(Style.base, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Style.border))
    }

    private func shortcut(_ item: TranslationMode) -> String {
        shortcuts.indices.contains(item.rawValue) ? shortcuts[item.rawValue] : ""
    }
}

/// Display unavailable services without adding them to the keyboard shortcut order.
@Observable @MainActor
final class EngineMenuState {
    struct Row: Identifiable {
        let id: String
        let name: String
        let detail: String
        let enabled: Bool
    }

    let rows: [Row]
    let current: String
    var focus: Int
    let enabledCount: Int

    init(_ workspace: TranslationWorkspace) {
        let prefs = workspace.preferences
        let choices = prefs.choices
        current = workspace.provider
        focus = choices.firstIndex { $0.id == workspace.provider } ?? 0
        enabledCount = choices.count
        rows = choices.map { choice in
            let service = prefs.options.services.first { $0.id == choice.id }
            let detail: String
            if choice.id == "apple" { detail = localized("On this Mac · offline", "在此 Mac 上 · 离线") }
            else if let service {
                detail = service.preset == nil ? [service.model, try? service.endpoint().host].compactMap { $0 }.joined(separator: " · ") :
                    service.model
            } else { detail = choice.destination ?? "" }
            return Row(id: choice.id, name: choice.name, detail: detail, enabled: true)
        } + prefs.options.services.filter { !$0.enabled || $0.model.isEmpty }.map { service in
            Row(id: service.id, name: service.name,
                detail: service.status + localized(" · set up in Settings", " · 前往设置"), enabled: false)
        }
    }
}

struct TranslationEngineMenu: View {
    let menu: EngineMenuState
    let choose: (String) -> Void
    let manage: (() -> Void)?
    private typealias Style = TranslationStyle

    /// Keep setup instructions legible even when the engine cannot be chosen.
    private struct RowButton: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.opacity(configuration.isPressed ? 0.75 : 1)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { reader in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(menu.rows.enumerated()), id: \.element.id) { index, row in
                            Button { choose(row.id) } label: {
                                HStack(spacing: 10) {
                                    ServiceIcon(id: row.id, name: row.name, size: 22)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(row.name).font(.system(size: 13))
                                            .foregroundStyle(row.enabled ? Style.label : Style.muted)
                                        Text(row.detail).font(.system(size: 11))
                                            .foregroundStyle(row.enabled ? Style.muted : Style.warning)
                                    }.lineLimit(1)
                                    Spacer(minLength: 0)
                                    if row.id == menu.current {
                                        Image(systemName: "checkmark").font(.system(size: 11, weight: .medium))
                                            .foregroundStyle(Style.emphasis)
                                    }
                                    if row.enabled && index < 9 {
                                        Text("⌘\(index + 1)").font(.system(size: 11)).foregroundStyle(Style.dim)
                                            .frame(width: 24)
                                    }
                                }.padding(.horizontal, 8).frame(height: 41)
                                    .background(index == menu.focus ? Style.selected : Color.clear,
                                                in: RoundedRectangle(cornerRadius: 7))
                                    .contentShape(Rectangle())
                            }
                            .id(index).buttonStyle(RowButton()).disabled(!row.enabled)
                            .onHover { if $0 && row.enabled { menu.focus = index } }
                            .accessibilityAddTraits(menu.current == row.id ? .isSelected : [])
                        }
                    }
                }.onAppear { reader.scrollTo(menu.focus) }
                    .onChange(of: menu.focus) { reader.scrollTo(menu.focus) }
            }
            if let manage {
                Style.border.frame(height: 1).padding(.vertical, 4)
                Button(action: manage) {
                    HStack(spacing: 11) {
                        Image(systemName: "slider.horizontal.3").foregroundStyle(Style.muted)
                        Text(localized("Manage services…", "管理服务…"))
                        Spacer()
                    }.font(.system(size: 13)).padding(.horizontal, 9).frame(height: 32).contentShape(Rectangle())
                }
            }
        }.padding(6).buttonStyle(.plain).foregroundStyle(Style.label)
            .background(Style.panel, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Style.border))
    }
}
