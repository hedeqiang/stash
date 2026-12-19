import SwiftUI
import Translation

enum TranslationStyle {
    private static func color(_ dark: Int, _ light: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(value >> 16) / 255, green: CGFloat((value >> 8) & 255) / 255,
                           blue: CGFloat(value & 255) / 255, alpha: 1)
        })
    }

    static let base = color(0x131418, 0xf7f8fa)
    static let panel = color(0x17181c, 0xeff0f3)
    static let control = color(0x1c1d21, 0xffffff)
    static let selected = color(0x2b2c31, 0xe0e2e7)
    static let border = color(0x303137, 0xd6d8de)
    static let divider = color(0x24252a, 0xdfe1e6)
    static let label = color(0xf1f1f3, 0x191b20)
    static let muted = color(0xaaaab2, 0x565b65)
    static let dim = color(0x92949f, 0x5f636f)
    static let overlayInk = color(0xffffff, 0x000000)
    static let accent = color(0xd55928, 0xca4d1f)
    static let prominent = color(0xc74d1f, 0xca4d1f)
    static let emphasis = color(0xf08b50, 0xa44320)
    static let ready = color(0x57c793, 0x23875e)
    static let warning = color(0xe2ad45, 0x90550c)

    /// Without a font the placeholder inherits the field's font.
    static func placeholder(_ label: String, font: Font? = nil) -> Text {
        Text(label).font(font).foregroundStyle(dim)
    }
    /// Service fields use a monospaced font for addresses, keys and model IDs.
    /// Instructions in an empty field read as prose, so they stay proportional.
    static let prose = Font.system(size: 12)
}

struct ServiceIcon: View {
    let id: String
    let name: String
    var size: CGFloat = 26

    // Only built-in service IDs can select a bundled asset. A custom service
    // can use any name or API format without inheriting another provider's logo.
    private static let logos: [String: NSImage] = {
        var images = [String: NSImage]()
        for id in ["openai", "anthropic", "deepseek", "ollama"] {
            let file = id == "deepseek" ? "deepseek-color" : id
            var url = Bundle.main.url(forResource: file, withExtension: "svg", subdirectory: "ServiceIcons")
            #if SWIFT_PACKAGE && (DEBUG || STASH_TESTING)
            if url == nil {
                let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                    .deletingLastPathComponent().deletingLastPathComponent()
                url = root.appendingPathComponent("Resources/ServiceIcons/\(file).svg")
            }
            #endif
            guard let url, let image = NSImage(contentsOf: url) else { continue }
            // AppKit reads the SVG's 1em intrinsic dimensions as one point.
            image.size = NSSize(width: 96, height: 96)
            images[id] = image
        }
        return images
    }()

    @ViewBuilder private var mark: some View {
        if id == "apple" {
            Image(systemName: "apple.logo").font(.system(size: size * 0.66))
        } else if let image = Self.logos[id] {
            Image(nsImage: image).renderingMode(id == "deepseek" ? .original : .template)
                .resizable().interpolation(.high).scaledToFit()
                .padding(size * (id == "ollama" ? 0.05 : 0.12))
        } else {
            Image(systemName: "server.rack").font(.system(size: size * 0.57))
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
        mark.foregroundStyle(TranslationStyle.label)
            .frame(width: size, height: size)
            .background(id == "deepseek" ? Color.white : TranslationStyle.control, in: shape)
            .overlay(shape.strokeBorder(TranslationStyle.border, lineWidth: 0.5))
            .accessibilityHidden(true)
    }
}

struct ServiceButton: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let fill = prominent ? TranslationStyle.prominent : TranslationStyle.control
        configuration.label
            .font(.system(size: 12))
            .foregroundStyle(isEnabled ? (prominent ? Color.white : TranslationStyle.label) : TranslationStyle.dim)
            .padding(.horizontal, 11).frame(height: 28)
            .background(isEnabled ? fill : TranslationStyle.selected,
                        in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(prominent || !isEnabled ? Color.clear : TranslationStyle.border))
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

struct TranslationSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 12) {
                Capsule().fill(configuration.isOn ? TranslationStyle.accent : TranslationStyle.dim.opacity(0.55))
                    .frame(width: 34, height: 20)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle().fill(.white).frame(width: 16, height: 16).padding(2)
                    }
                    .animation(.easeOut(duration: 0.13), value: configuration.isOn)
                configuration.label
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch) }
    }
}

/// Hold the proposed destination until any in-memory edits have been resolved.
/// API keys never leave the secure editor when navigating between services.
struct ServiceSelection {
    struct Destination: Identifiable {
        let id: String
        var draft: ModelService?
    }
    private(set) var current = Destination(id: "openai")
    var pending: Destination?
    var hasEdits = false

    mutating func select(_ destination: Destination) {
        guard destination.id != current.id else { return }
        if hasEdits { pending = destination }
        else { finish(destination) }
    }

    mutating func finish(_ destination: Destination) {
        current = destination
        pending = nil
        hasEdits = false
    }
}

struct TranslationSettings: View {
    @Bindable var preferences: TranslationPreferences
    var editsChanged: (Bool) -> Void = { _ in }
    @ViewState private var selection = ServiceSelection()
    private var selected: String { selection.current.id }
    private var draft: ModelService? { selection.current.draft }
    @ViewState private var pendingPlugin: TranslationPlugin?
    @ViewState private var prompt = Prompt.translate
    @ViewState private var promptsOpen = false
    /// Local services that refused a connection when Settings opened.
    @ViewState private var notRunning: Set<String> = []
    @ViewState private var packs: [(tag: String, status: LanguageAvailability.Status)] = []
    private var options: Binding<TranslationOptions> { $preferences.options }
    private typealias Style = TranslationStyle

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                // One column, like the other settings pages: what to translate into,
                // which services can do it, then the rarely changed safeguards.
                VStack(alignment: .leading, spacing: 0) {
                    card {
                        row(localized("Translate into", "翻译为")) {
                            box(localized("Translate into", "翻译为"), value: TranslationPreferences.name(preferences.options.preferred)) {
                                languagePicker(options.preferred)
                            }
                        }
                        divider
                        row(localized("If the text is already in that language", "原文已是目标语言时")) { swapPicker }
                        divider
                        row(localized("Default service", "默认服务")) { defaultPicker }
                        divider
                        row(localized("Save translations to the Shelf", "保存译文到 Shelf")) {
                            toggle(options.save, localized("Save translations to the Shelf", "保存译文到 Shelf"))
                        }
                    }
                    title(localized("Services", "服务"))
                    HStack(alignment: .top, spacing: 0) {
                        serviceList.frame(width: proxy.size.width < 900 ? 210 : 240)
                        Style.divider.frame(width: 1)
                        details.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                    .frame(height: 400)
                    .background(Style.panel.opacity(0.5))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Style.divider))
                    title(localized("Advanced", "高级"))
                    card {
                        row(localized("Use Apple Translation if the default fails", "默认服务失败时改用系统翻译")) {
                            toggle(options.fallback, localized("Use Apple Translation if the default fails", "默认服务失败时改用系统翻译"))
                        }
                        divider
                        row(localized("Ask before sending text to a service for the first time", "首次向新服务发送原文前询问")) {
                            toggle(options.ask, localized("Ask before sending text to a service for the first time", "首次向新服务发送原文前询问"))
                        }
                        divider
                        row(localized("Model prompts", "模型提示词")) {
                            Button(localized("Edit…", "编辑…")) { promptsOpen.toggle() }
                                .buttonStyle(ServiceButton())
                                .popover(isPresented: $promptsOpen) { prompts }
                        }
                    }
                }
                .frame(maxWidth: 860)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 24)
                .padding(.top, 28).padding(.bottom, 20)
            }
        }
        .font(.system(size: 13)).foregroundStyle(Style.label)
        .background(Style.base)
        .toggleStyle(TranslationSwitch()).controlSize(.small)
        .tint(Style.accent)
        .onChange(of: selection.hasEdits) { editsChanged(selection.hasEdits) }
        .onChange(of: preferences.requestedService, initial: true) {
            // The translate window asked to set up a service it couldn't use.
            guard let id = preferences.requestedService else { return }
            preferences.requestedService = nil
            selection.select(.init(id: id))
        }
        .task { await probeLocalServices() }
        .alert(localized("Discard unsaved changes?", "放弃未保存的修改？"), isPresented: Binding(
            get: { selection.pending != nil }, set: { if !$0 { selection.pending = nil } }
        ), presenting: selection.pending) { destination in
            Button(localized("Keep editing", "继续编辑"), role: .cancel) {}
            Button(localized("Discard and switch", "放弃并切换"), role: .destructive) { selection.finish(destination) }
        } message: { _ in
            Text(localized("To keep your changes, return to the editor and save before switching services.",
                           "如要保留修改，请先返回编辑器保存，再切换服务。"))
        }
        .alert(localized("Enable this plugin?", "启用此插件？"), isPresented: Binding(
            get: { pendingPlugin != nil }, set: { if !$0 { pendingPlugin = nil } }
        ), presenting: pendingPlugin) { plugin in
            Button(localized("Enable", "启用")) { preferences.options.enabledPlugins.insert(plugin.id) }
            Button(localized("Cancel", "取消"), role: .cancel) {}
        } message: { plugin in
            Text(localized("The plugin receives your text, languages and prompt. ", "插件将收到原文、语言对和提示词。") + plugin.privacyNotice)
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0) { content() }
            .background(Style.panel, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Style.divider))
    }

    private var divider: some View { Style.divider.frame(height: 1).padding(.leading, 14) }

    private func title(_ text: String) -> some View {
        Text(text).font(.system(size: 13, weight: .semibold)).foregroundStyle(Style.muted)
            .padding(.leading, 4).padding(.top, 24).padding(.bottom, 8)
    }

    private func row<Control: View>(_ label: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 16) {
            Text(label).lineLimit(1)
            Spacer(minLength: 0)
            control()
        }.padding(.horizontal, 14).frame(height: 44)
    }

    private func toggle(_ value: Binding<Bool>, _ label: String) -> some View {
        Toggle(isOn: value) { EmptyView() }.accessibilityLabel(label)
    }

    /// One choice instead of a switch plus a language: leave it, or translate into another language.
    private var swapPicker: some View {
        let label = localized("If the text is already in that language", "原文已是目标语言时")
        let value = preferences.options.swap
            ? localized("Translate into \(TranslationPreferences.name(preferences.options.reverse))",
                        "改译为\(TranslationPreferences.name(preferences.options.reverse))")
            : localized("Leave it", "不切换")
        return box(label, value: value) {
            Menu {
                Button(localized("Leave it", "不切换")) { preferences.options.swap = false }
                Divider()
                ForEach(TranslationPreferences.languages, id: \.self) { tag in
                    Button(localized("Translate into \(TranslationPreferences.name(tag))", "改译为\(TranslationPreferences.name(tag))")) {
                        preferences.options.reverse = tag
                        preferences.options.swap = true
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(value)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down").font(.system(size: 9)).foregroundStyle(Style.muted)
                }
            }
        }
    }

    private var defaultPicker: some View {
        let name = preferences.choices.first { $0.id == preferences.defaultID }?.name ?? ""
        return box(localized("Default service", "默认服务"), value: name) {
            Menu {
                ForEach(preferences.choices) { choice in
                    Button(choice.name) { preferences.options.provider = choice.id }
                }
            } label: {
                HStack(spacing: 8) {
                    Circle().fill(defaultIsLocal ? Style.ready : Style.warning).frame(width: 7, height: 7)
                    Text(name)
                    Spacer(minLength: 4)
                    Text(preferences.defaultID == "apple" ? localized("On-device", "本机") :
                        preferences.options.services.first { $0.id == preferences.defaultID }?.model ?? localized("Plugin", "插件"))
                        .foregroundStyle(Style.muted).truncationMode(.middle)
                    Image(systemName: "chevron.down").font(.system(size: 9)).foregroundStyle(Style.muted)
                }
            }
        }
    }

    private var defaultIsLocal: Bool {
        preferences.defaultID == "apple" || preferences.options.services.first { $0.id == preferences.defaultID }?.isLocal == true
    }

    private func box<Content: View>(_ title: String, value: String, @ViewBuilder menu: () -> Content) -> some View {
        menu().menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .font(.system(size: 12)).lineLimit(1).accessibilityLabel(title).accessibilityValue(value)
            .padding(.horizontal, 10).frame(width: 260, height: 28)
            .background(Style.control, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Style.border))
    }

    private func languagePicker(_ selection: Binding<String>) -> some View {
        Menu {
            ForEach(TranslationPreferences.languages, id: \.self) { tag in
                Button(TranslationPreferences.name(tag)) { selection.wrappedValue = tag }
            }
        } label: {
            HStack(spacing: 4) {
                Text(TranslationPreferences.name(selection.wrappedValue))
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.system(size: 9)).foregroundStyle(Style.muted)
            }
        }.menuIndicator(.hidden)
    }

    private var serviceList: some View {
        VStack(spacing: 0) {
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        group(localized("On this Mac", "在此 Mac 上"))
                        serviceRow(id: "apple", name: localized("Apple Translation", "系统翻译"),
                                   detail: localized("Ready", "可用"), active: true)
                        ForEach(preferences.options.services.filter { $0.preset != nil && $0.isLocal }) { row($0) }
                        group(localized("Cloud", "云端"))
                        ForEach(preferences.options.services.filter { $0.preset != nil && !$0.isLocal }) { row($0) }
                        let custom = preferences.options.services.filter { $0.preset == nil }
                        if !custom.isEmpty || draft != nil || !preferences.plugins.isEmpty {
                            group(localized("Added by you", "手动添加"))
                            ForEach(custom) { row($0) }
                            ForEach(preferences.plugins) { plugin in
                                serviceRow(id: plugin.id, name: plugin.name, detail: localized("Plugin", "插件"),
                                           active: preferences.options.enabledPlugins.contains(plugin.id))
                            }
                            if let draft, !preferences.options.services.contains(where: { $0.id == draft.id }) {
                                serviceRow(id: draft.id, name: draft.name, detail: localized("New", "新建"), active: false)
                            }
                        }
                    }.padding(.horizontal, 7).padding(.vertical, 6)
                }.onChange(of: selected) { reader.scrollTo(selected) }
            }
            Style.divider.frame(height: 1)
            Button {
                // A new service is meant to be used. It starts on, and is added only after a test.
                let service = ModelService(name: localized("Custom service", "自定义服务"), format: .openAI, baseURL: "",
                                           enabled: true)
                selection.select(.init(id: service.id, draft: service))
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "plus").font(.system(size: 11, weight: .medium))
                    Text(localized("Add a compatible service", "添加兼容服务")).font(.system(size: 12))
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16).frame(height: 38).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }.background(Style.panel)
    }

    private func group(_ title: String) -> some View {
        Text(title.uppercased()).font(.system(size: 10, weight: .semibold)).tracking(0.65)
            .foregroundStyle(Style.dim).padding(.leading, 8).padding(.top, 8).padding(.bottom, 4)
    }

    private func row(_ service: ModelService) -> some View {
        let active = service.enabled && !service.model.isEmpty
        if notRunning.contains(service.id) {
            return serviceRow(id: service.id, name: service.name, detail: localized("Not running", "未运行"), active: active)
        }
        let status = preferences.status(of: service)
        return serviceRow(id: service.id, name: service.name, detail: status.text, active: active, warning: status.warning)
    }

    /// Ask the local Ollama server whether it is up, without blocking or leaving this Mac.
    private func probeLocalServices() async {
        for service in preferences.options.services where service.id == "ollama" && service.isLocal {
            guard let url = try? service.endpoint().appendingPathComponent("models") else { continue }
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 2
            configuration.urlCache = nil
            let session = URLSession(configuration: configuration)
            defer { session.invalidateAndCancel() }
            do {
                _ = try await session.data(from: url)
                notRunning.remove(service.id)
            } catch {
                guard !Task.isCancelled, let code = (error as? URLError)?.code,
                      [.cannotConnectToHost, .timedOut, .networkConnectionLost].contains(code) else { continue }
                notRunning.insert(service.id)
            }
        }
    }

    private func serviceRow(id: String, name: String, detail: String, active: Bool, warning: Bool = false) -> some View {
        Button {
            selection.select(.init(id: id))
        } label: {
            HStack(spacing: 10) {
                ServiceIcon(id: id, name: name)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(.system(size: 13)).foregroundStyle(active || selected == id ? Style.label : Style.muted)
                    Text(detail).font(.system(size: 11)).foregroundStyle(warning ? Style.warning : Style.muted)
                }.lineLimit(1)
                Spacer(minLength: 0)
                if preferences.defaultID == id {
                    Text(localized("Default", "默认")).font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Style.emphasis)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Style.accent.opacity(0.55)))
                }
            }.padding(.horizontal, 8).frame(height: 44).contentShape(Rectangle())
                .background(selected == id ? Style.selected : .clear, in: RoundedRectangle(cornerRadius: 7))
        }.buttonStyle(.plain).id(id)
            .accessibilityAddTraits(selected == id ? .isSelected : [])
    }

    @ViewBuilder private var details: some View {
        if let service = preferences.options.services.first(where: { $0.id == selected }) ?? draft {
            ServiceEditor(preferences: preferences, draft: service, editsChanged: { changed in
                if service.id == selected { selection.hasEdits = changed }
            }, pristine: draft) { id in
                selection.finish(.init(id: id))
            }.id(selected)
        } else if let plugin = preferences.plugins.first(where: { $0.id == selected }) {
            VStack(alignment: .leading, spacing: 14) {
                Toggle(plugin.name, isOn: Binding(
                    get: { preferences.options.enabledPlugins.contains(plugin.id) },
                    set: { if $0 { pendingPlugin = plugin } else { preferences.disable(plugin.id) } }
                ))
                Text(plugin.privacyNotice).foregroundStyle(Style.muted)
            }.padding(20)
        } else {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    ServiceIcon(id: "apple", name: "Apple", size: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(localized("Apple Translation", "系统翻译")).font(.system(size: 16, weight: .semibold))
                        Text(localized("Built in · on-device", "系统内置 · 本机运行")).font(.system(size: 12)).foregroundStyle(Style.muted)
                    }
                    Spacer()
                }
                Style.divider.frame(height: 1)
                Text(localized("Runs on this Mac, offline, with no key.",
                               "在本机离线运行，无需密钥。"))
                VStack(spacing: 0) {
                    ForEach(packs, id: \.tag) { pack in
                        HStack {
                            Text(TranslationPreferences.name(pack.tag))
                            Spacer()
                            Text(Self.packLabel(pack.status)).font(.system(size: 12))
                                .foregroundStyle(pack.status == .installed ? Style.ready : Style.muted)
                        }.padding(.horizontal, 12).frame(height: 32)
                            .accessibilityElement(children: .combine)
                        if pack.tag != packs.last?.tag { Style.divider.frame(height: 1) }
                    }
                }.background(Style.control, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Style.border))
                Text(localized("Missing languages download the first time you need them, from Apple.",
                               "缺少的语言会在首次使用时从 Apple 下载。"))
                    .font(.system(size: 11.5)).foregroundStyle(Style.muted)
                Spacer(minLength: 0)
            }.padding(20)
                .task(id: [preferences.options.preferred, preferences.options.reverse]) { await loadPacks() }
        }
    }

    static func packLabel(_ status: LanguageAvailability.Status) -> String {
        switch status {
        case .installed: localized("Downloaded", "已下载")
        case .supported: localized("Downloads when needed", "需要时下载")
        default: localized("Not available", "不可用")
        }
    }

    /// The languages people use most here, each paired with the language it translates into.
    static func packLanguages(preferred: String, reverse: String) -> [String] {
        var seen = Set<String>()
        return [preferred, reverse, "en", "zh-Hans", "ja", "ko"].filter { seen.insert($0).inserted }.prefix(5).map { $0 }
    }

    private func loadPacks() async {
        let preferred = preferences.options.preferred, reverse = preferences.options.reverse
        let availability = LanguageAvailability()
        var rows: [(tag: String, status: LanguageAvailability.Status)] = []
        for tag in Self.packLanguages(preferred: preferred, reverse: reverse) {
            let other = TranslationRequest.sameLanguage(tag, preferred) ? reverse : preferred
            guard !TranslationRequest.sameLanguage(tag, other) else { continue }
            let status = await availability.status(from: Locale.Language(identifier: tag), to: Locale.Language(identifier: other))
            guard !Task.isCancelled else { return }
            rows.append((tag, status))
        }
        packs = rows
    }

    private var prompts: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker(localized("Mode", "模式"), selection: $prompt) {
                ForEach(Prompt.allCases, id: \.self) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented)
            TextEditor(text: Binding(
                get: { preferences.options.prompts[prompt.rawValue] ?? prompt.instruction },
                set: { text in
                    // Only a real change is an override. The default keeps following updates.
                    if text == prompt.instruction {
                        preferences.options.prompts.removeValue(forKey: prompt.rawValue)
                    } else {
                        preferences.options.prompts[prompt.rawValue] = text
                    }
                }
            )).frame(height: 100).font(.body).foregroundStyle(Style.label).tint(Style.emphasis)
            HStack {
                Text(localized("Use {source} and {target} for language names.", "使用 {source} 和 {target} 代表原文和目标语言。"))
                    .font(.caption).foregroundStyle(Style.muted)
                Spacer()
                Button(localized("Reset", "重置")) { preferences.options.prompts.removeValue(forKey: prompt.rawValue) }
            }
        }.padding(18).frame(width: 450)
    }
}
