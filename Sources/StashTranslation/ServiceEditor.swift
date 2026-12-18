import SwiftUI

struct ServiceEditor: View {
    let preferences: TranslationPreferences
    @ViewState var draft: ModelService
    let editsChanged: (Bool) -> Void
    let didFinish: (String) -> Void
    @ViewState private var secret = ""
    @ViewState private var eraseKey = false
    @ViewState private var models: [String] = []
    @ViewState private var status = ""
    @ViewState private var operation: Task<Void, Never>?
    @ViewState private var confirm = false
    @ViewState private var confirmDelete = false

    private var stored: ModelService? { preferences.options.services.first { $0.id == draft.id } }
    private var unchanged: Bool { stored?.keyAccount == draft.keyAccount }
    private var newKey: String? {
        if eraseKey { return "" }
        let key = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? nil : key
    }

    static func keyPreview(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count > 8 ? "•••••••• " + trimmed.suffix(4) : "••••••••"
    }

    @ViewState private var showSecret = false
    @ViewState private var makeDefault = false
    @ViewState private var failed = false
    private typealias Style = TranslationStyle
    private var changed: Bool { draft != stored || newKey != nil }
    private var valid: Bool {
        !draft.name.isEmpty && (!draft.enabled || !draft.model.isEmpty) && (try? draft.endpoint()) != nil
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Style.divider.frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    formRow(localized("Base URL", "接口地址"), hint: localized(
                        "Change it to use a proxy or a regional endpoint.", "可改用代理或区域接口。")) {
                        TextField("https://example.com/v1", text: $draft.baseURL,
                                  prompt: Style.placeholder("https://example.com/v1")).textContentType(.URL)
                    } accessory: {
                        if let preset = draft.preset {
                            icon("arrow.counterclockwise", localized("Reset URL", "重置地址")) { draft.baseURL = preset.baseURL }
                        }
                    }
                    formRow(localized("API key", "密钥"), hint: localized(
                        "Stored in your Mac’s Keychain. Never written to Stash’s database or logs.",
                        "密钥保存在 Mac 钥匙串中，不写入 Stash 的数据库或日志。")) {
                        HStack(spacing: 5) {
                            let placeholder = unchanged ? localized("Leave blank to keep any saved key", "留空保留已保存的密钥") :
                                localized("Optional · stored in Keychain", "可选 · 存入钥匙串")
                            if eraseKey {
                                Text(localized("Key will be erased on save", "保存后将清除密钥")).foregroundStyle(Style.warning)
                                Spacer()
                            } else {
                                // Keep secure input active even when checking the key suffix.
                                SecureField(placeholder, text: $secret, prompt: Style.placeholder(placeholder))
                                if showSecret {
                                    Text(Self.keyPreview(secret)).lineLimit(1).fixedSize()
                                        .textSelection(.disabled).accessibilityHidden(true)
                                }
                            }
                            if unchanged {
                                Button(eraseKey ? localized("Undo", "撤销") : localized("Erase", "清除")) {
                                    eraseKey.toggle()
                                    secret = ""
                                    showSecret = false
                                }.buttonStyle(.plain).foregroundStyle(Style.muted).font(.system(size: 11))
                            }
                        }
                    } accessory: {
                        icon(showSecret ? "eye.slash" : "eye", localized("Check the last four characters", "核对末四位")) {
                            showSecret.toggle()
                        }.disabled(eraseKey || secret.isEmpty)
                    }
                    formRow(localized("Model", "模型"), hint: models.isEmpty ?
                            localized("Enter a model ID or load models from the service.", "输入模型 ID 或点击右侧刷新按钮获取模型列表。") :
                            localized("\(models.count) models from the service’s model list. Smaller models are faster for translation.",
                                      "已获取 \(models.count) 个模型，较小的模型通常翻译更快。")) {
                        HStack(spacing: 4) {
                            let hint = localized("Model ID", "模型 ID")
                            TextField(hint, text: $draft.model, prompt: Style.placeholder(hint))
                            if !models.isEmpty {
                                Menu {
                                    ForEach(models, id: \.self) { name in Button(name) { draft.model = name } }
                                } label: {
                                    Image(systemName: "chevron.down").font(.system(size: 9))
                                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                                    .accessibilityLabel(localized("Models", "模型列表"))
                            }
                        }
                    } accessory: {
                        icon("arrow.clockwise", localized("Load models", "获取模型列表")) { perform(test: false) }
                    }
                    formRow(localized("Sends to", "发送至"), hint: localized(
                        "The text you translate and the language pair. Nothing is sent until you translate with this service.",
                        "仅使用此服务翻译时才发送原文、语言对和提示词。"), readOnly: true) {
                        Text((try? draft.endpoint().host) ?? localized("Enter a valid URL", "请输入有效地址"))
                            .font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                            .help(draft.baseURL).textSelection(.enabled)
                    } accessory: { EmptyView() }
                }.padding(.horizontal, 20).padding(.vertical, 14)
            }
            Style.divider.frame(height: 1)
            HStack(spacing: 10) {
                if operation != nil {
                    ProgressView().controlSize(.small)
                } else {
                    Circle().fill(status.isEmpty ? Style.dim.opacity(0.55) : failed ? Style.warning : Style.ready)
                        .frame(width: 7, height: 7)
                }
                Text(status.isEmpty ? localized("Test sends “Hello” to check the key and model.", "测试会发送 “Hello” 检查密钥和模型。") : status)
                    .font(.system(size: 12)).foregroundStyle(failed ? Style.warning : Style.muted)
                    .lineLimit(2).help(status)
                Spacer(minLength: 0)
                if draft.preset == nil {
                    icon("trash", localized("Remove", "删除")) { confirmDelete = true }
                }
                if operation != nil {
                    Button(localized("Cancel", "取消")) { operation?.cancel() }.buttonStyle(ServiceButton())
                } else {
                    Button(localized("Test", "测试")) { perform(test: true) }.buttonStyle(ServiceButton()).disabled(draft.model.isEmpty)
                    if changed {
                        Button(localized("Save", "保存")) { requestSave(asDefault: false) }
                            .buttonStyle(ServiceButton(prominent: true)).disabled(!valid)
                    }
                }
            }.padding(.horizontal, 20).frame(height: 50)
        }
        .textFieldStyle(.plain)
        .tint(Style.emphasis)
        .onChange(of: changed, initial: true) { editsChanged(changed) }
        .onChange(of: secret) { showSecret = false }
        .onChange(of: draft.keyAccount) {
            secret = ""
            showSecret = false
            eraseKey = false
            models = []
            draft.model = ""
            status = ""
            failed = false
        }
        .onDisappear { operation?.cancel() }
        .alert(localized("Enable model translation?", "启用模型翻译？"), isPresented: $confirm) {
            Button(localized("Enable and save", "启用并保存")) { save() }
            Button(localized("Cancel", "取消"), role: .cancel) {}
        } message: {
            Text(localized("When you translate with this service, your text, language pair and prompt are sent to ",
                           "使用此服务翻译时，原文、语言对和提示词会发送至 ") + draft.baseURL)
        }
        .alert(localized("Remove this service and its key?", "删除此服务和密钥？"), isPresented: $confirmDelete) {
            Button(localized("Remove", "删除"), role: .destructive) {
                do {
                    if let stored { try preferences.remove(stored) }
                    didFinish("apple")
                } catch { failed = true; status = error.localizedDescription }
            }
            Button(localized("Cancel", "取消"), role: .cancel) {}
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            ServiceIcon(id: draft.id, name: draft.name, size: 36)
            VStack(alignment: .leading, spacing: 2) {
                if draft.preset == nil {
                    let hint = localized("Name", "名称")
                    TextField(hint, text: $draft.name, prompt: Style.placeholder(hint))
                        .font(.system(size: 15, weight: .semibold))
                    Picker(localized("Format", "格式"), selection: $draft.format) {
                        ForEach(ModelService.Format.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().fixedSize()
                } else {
                    Text(draft.name).font(.system(size: 16, weight: .semibold))
                    Text(localized("\(draft.format.rawValue) format · preset", "\(draft.format.rawValue) 格式 · 预设"))
                        .font(.system(size: 12)).foregroundStyle(Style.muted)
                }
            }.lineLimit(1)
            Spacer(minLength: 0)
            if preferences.defaultID != draft.id {
                Button(localized("Set as default", "设为默认")) { requestSave(asDefault: true) }
                    .buttonStyle(ServiceButton()).disabled(!valid || draft.model.isEmpty)
            }
            Toggle(isOn: Binding(get: { draft.enabled }, set: { enabled in
                draft.enabled = enabled
                if !enabled, stored?.enabled == true {
                    preferences.disable(draft.id)
                    status = localized("Service disabled", "服务已关闭")
                    failed = false
                }
            })) { EmptyView() }
                .accessibilityLabel(localized("Enable", "启用"))
        }.padding(.horizontal, 20).frame(height: 66).disabled(operation != nil)
    }

    private func formRow<Content: View, Accessory: View>(_ label: String, hint: String, readOnly: Bool = false,
                                                        @ViewBuilder content: () -> Content,
                                                        @ViewBuilder accessory: () -> Accessory) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(label).foregroundStyle(Style.muted).frame(width: 96, height: 30, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    content().accessibilityLabel(label)
                        .font(.system(size: 12, design: .monospaced))
                        .padding(.horizontal, 11).frame(maxWidth: .infinity, alignment: .leading).frame(height: 30)
                        .background(Style.control, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(readOnly ? .clear : Style.border))
                    if !readOnly { accessory().frame(width: 28, height: 30) }
                }
                Text(hint).font(.system(size: 11.5)).foregroundStyle(Style.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }.disabled(operation != nil)
    }

    private func icon(_ symbol: String, _ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12))
                .foregroundStyle(Style.muted).frame(width: 26, height: 26).contentShape(Rectangle())
        }.buttonStyle(.plain).help(title).accessibilityLabel(title)
    }

    private func requestSave(asDefault: Bool) {
        makeDefault = asDefault
        if (draft.enabled || asDefault) && (!unchanged || stored?.enabled != true) { confirm = true }
        else { save() }
    }

    private func save() {
        do {
            var service = draft
            if makeDefault { service.enabled = true }
            try preferences.update(service, key: newKey)
            if makeDefault { preferences.options.provider = service.id }
            draft = service
            secret = ""
            showSecret = false
            eraseKey = false
            failed = false
            status = localized("Saved", "已保存")
            didFinish(draft.id)
        } catch { failed = true; status = error.localizedDescription }
    }

    private func perform(test: Bool) {
        status = ""
        failed = false
        operation = Task {
            defer { operation = nil }
            do {
                try Task.checkCancellation()
                let key = try newKey ?? (unchanged ? ModelKeychain.read(draft.keyAccount) : "")
                let engine = ModelEngine(service: draft, key: key)
                if test {
                    try await engine.translate(TranslationRequest(text: "Hello", source: "en", target: "zh-Hans")) { _ in }
                    status = localized("Connected", "连接成功")
                } else {
                    let names = try await engine.models()
                    models = names
                    if !names.contains(draft.model) { draft.model = names[0] }
                    status = localized("Choose a model, enable and save.", "请选择模型，启用并保存。")
                }
            } catch {
                guard !Task.isCancelled else { return }
                failed = true
                status = (error as? TranslationFailure)?.localizedDescription ?? localized("Could not connect. Check the URL.", "无法连接，请检查地址。")
            }
        }
    }
}
