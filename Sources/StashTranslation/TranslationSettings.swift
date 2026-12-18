import SwiftUI

struct TranslationSettings: View {
    @Bindable var preferences: TranslationPreferences
    @ViewState private var selected = "apple"
    @ViewState private var pendingPlugin: TranslationPlugin?
    @ViewState private var draft: ModelService?
    @ViewState private var prompt = Prompt.translate

    private var options: Binding<TranslationOptions> { $preferences.options }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 9) {
                    GridRow {
                        Picker(localized("Default service", "默认服务"), selection: options.provider) {
                            ForEach(preferences.choices) { Text($0.name).tag($0.id) }
                        }
                        languagePicker(localized("Translate into", "目标语言"), selection: options.preferred)
                    }
                    GridRow {
                        Toggle(localized("Swap for same language", "原文为目标语言时切换"), isOn: options.swap)
                        languagePicker(localized("Then use", "切换至"), selection: options.reverse)
                            .disabled(!preferences.options.swap)
                    }
                    GridRow {
                        Toggle(localized("Fall back to Apple Translation", "失败时退回系统翻译"), isOn: options.fallback)
                        Toggle(localized("Save results to Shelf", "保存译文至 Shelf"), isOn: options.save)
                    }
                }
                Toggle(localized("Ask before sending text to a new service", "首次发送至新服务时询问"), isOn: options.ask)
                Divider()
                Text(localized("Services", "服务")).font(.headline)
                HStack(alignment: .top, spacing: 0) {
                    VStack(alignment: .leading, spacing: 4) {
                        serviceRow(id: "apple", name: localized("Apple Translation", "系统翻译"),
                                   detail: localized("On this Mac", "在此 Mac 上"), active: true)
                        ForEach(preferences.options.services) { service in
                            serviceRow(id: service.id, name: service.name, detail: service.enabled ? service.model :
                                        localized("Off", "已关闭"), active: service.enabled)
                        }
                        ForEach(preferences.plugins) { plugin in
                            serviceRow(id: plugin.id, name: plugin.name, detail: localized("Plugin", "插件"),
                                       active: preferences.options.enabledPlugins.contains(plugin.id))
                        }
                        if let draft {
                            serviceRow(id: draft.id, name: draft.name, detail: localized("New", "新建"), active: false)
                        }
                        Divider()
                        Button {
                            let service = ModelService(name: localized("Custom service", "自定义服务"), format: .openAI, baseURL: "")
                            draft = service
                            selected = service.id
                        } label: {
                            Label(localized("Add service", "添加服务"), systemImage: "plus")
                        }.buttonStyle(.plain).padding(6)
                    }.padding(6).frame(width: 180)
                    Divider()
                    details.frame(maxWidth: .infinity, alignment: .leading).padding(14)
                }
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(.quaternary))
                DisclosureGroup(localized("Model prompts", "模型提示词")) {
                    Picker(localized("Mode", "模式"), selection: $prompt) {
                        ForEach(Prompt.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.pickerStyle(.segmented)
                    TextEditor(text: Binding(
                        get: { preferences.options.prompts[prompt.rawValue] ?? prompt.instruction },
                        set: { preferences.options.prompts[prompt.rawValue] = $0 }
                    )).frame(height: 70)
                    HStack {
                        Text(localized("Use {source} and {target} for language names.", "使用 {source} 和 {target} 代表原文和目标语言。"))
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button(localized("Reset", "重置")) { preferences.options.prompts.removeValue(forKey: prompt.rawValue) }
                    }
                }
            }.padding(20)
        }
        .toggleStyle(.switch).controlSize(.small)
        .tint(.orange)
        .alert(localized("Enable this plugin?", "启用此插件？"), isPresented: Binding(
            get: { pendingPlugin != nil }, set: { if !$0 { pendingPlugin = nil } }
        ), presenting: pendingPlugin) { plugin in
            Button(localized("Enable", "启用")) { preferences.options.enabledPlugins.insert(plugin.id) }
            Button(localized("Cancel", "取消"), role: .cancel) {}
        } message: { plugin in
            Text(localized("The plugin receives your text, languages and prompt. ", "插件将收到原文、语言对和提示词。") + plugin.privacyNotice)
        }
    }

    private func languagePicker(_ label: String, selection: Binding<String>) -> some View {
        Picker(label, selection: selection) {
            ForEach(TranslationPreferences.languages, id: \.self) { Text(TranslationPreferences.name($0)).tag($0) }
        }
    }

    private func serviceRow(id: String, name: String, detail: String, active: Bool) -> some View {
        Button {
            selected = id
            if draft?.id != id { draft = nil }
        } label: {
            HStack(spacing: 8) {
                Text(String(name.prefix(1))).font(.headline)
                    .frame(width: 23, height: 23)
                    .background(active ? Color.teal.opacity(0.55) : Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading) {
                    Text(name).fontWeight(.medium)
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }.lineLimit(1)
                Spacer(minLength: 0)
                if preferences.defaultID == id {
                    Image(systemName: "checkmark").foregroundStyle(.orange)
                        .accessibilityLabel(localized("Default", "默认"))
                }
            }.padding(6).background(selected == id ? Color.primary.opacity(0.09) : .clear, in: RoundedRectangle(cornerRadius: 7))
        }.buttonStyle(.plain)
            .accessibilityAddTraits(selected == id ? .isSelected : [])
    }

    @ViewBuilder private var details: some View {
        if let service = preferences.options.services.first(where: { $0.id == selected }) ?? draft {
            ServiceEditor(preferences: preferences, draft: service) { id in
                draft = nil
                selected = id
            }.id(selected)
        } else if let plugin = preferences.plugins.first(where: { $0.id == selected }) {
            VStack(alignment: .leading, spacing: 14) {
                Toggle(plugin.name, isOn: Binding(
                    get: { preferences.options.enabledPlugins.contains(plugin.id) },
                    set: { if $0 { pendingPlugin = plugin } else { preferences.disable(plugin.id) } }
                ))
                Text(plugin.privacyNotice).foregroundStyle(.secondary)
            }
        } else {
            VStack(alignment: .leading, spacing: 14) {
                Label(localized("Apple Translation", "系统翻译"), systemImage: "apple.logo").font(.headline)
                Text(localized("Translate locally on this Mac. When you use a new language, macOS will ask to download its language pack.",
                               "翻译在本机完成。首次使用新语言时，macOS 会提示下载所需语言包。"))
                Text(localized("Model services stay off until you enable them. Choose a service to set its endpoint, key and model.",
                               "模型服务默认关闭。选择服务后可设置接口地址、密钥和模型。"))
                    .foregroundStyle(.secondary)
                if preferences.defaultID != "apple" {
                    Button(localized("Set as default", "设为默认")) { preferences.options.provider = "apple" }
                }
            }.fixedSize(horizontal: false, vertical: true)
        }
    }
}
