import SwiftUI

struct ServiceEditor: View {
    let preferences: TranslationPreferences
    @ViewState var draft: ModelService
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

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                if draft.preset == nil {
                    TextField(localized("Name", "名称"), text: $draft.name)
                    Picker(localized("Format", "格式"), selection: $draft.format) {
                        ForEach(ModelService.Format.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden()
                } else {
                    Text(draft.name).font(.headline)
                    Spacer()
                }
                Toggle(localized("Enable", "启用"), isOn: $draft.enabled)
            }
            Divider()
            Grid(alignment: .leading, verticalSpacing: 8) {
                GridRow {
                    Text(localized("Base URL", "接口地址"))
                    TextField("https://example.com/v1", text: $draft.baseURL)
                        .textContentType(.URL)
                    if let preset = draft.preset {
                        Button { draft.baseURL = preset.baseURL } label: {
                            Label(localized("Reset URL", "重置地址"), systemImage: "arrow.counterclockwise")
                        }.labelStyle(.iconOnly)
                    }
                }
                GridRow {
                    Text(localized("API key", "密钥"))
                    SecureField(localized("Optional · stored in Keychain", "可选 · 存入钥匙串"), text: $secret)
                        .disabled(eraseKey)
                    if unchanged {
                        Toggle(localized("Erase", "清除"), isOn: $eraseKey).toggleStyle(.checkbox)
                    }
                }
                GridRow {
                    Text(localized("Model", "模型"))
                    TextField(localized("Load models or enter an ID", "获取模型列表或输入 ID"), text: $draft.model)
                        .overlay(alignment: .trailing) {
                            if !models.isEmpty {
                                Menu {
                                    ForEach(models, id: \.self) { name in Button(name) { draft.model = name } }
                                } label: {
                                    Image(systemName: "chevron.down")
                                }.menuStyle(.borderlessButton).fixedSize().accessibilityLabel(localized("Models", "模型列表"))
                            }
                        }
                    Button(localized("Load", "获取")) { perform(test: false) }
                }
            }.textFieldStyle(.roundedBorder)
            Text(unchanged
                 ? localized("Leave the key blank to keep your existing key. Test sends “Hello” to this URL.",
                             "留空沿用已保存的密钥。测试将发送 “Hello” 到此地址。")
                 : localized("New endpoints need their own key. Test sends “Hello” to this URL.",
                             "更换地址后请重新填写密钥。测试将发送 “Hello” 到此地址。"))
                .foregroundStyle(.secondary).font(.caption)
            if !status.isEmpty { Text(status).font(.caption).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if draft.preset == nil {
                    Button(role: .destructive) { confirmDelete = true } label: {
                        Label(localized("Remove", "删除"), systemImage: "trash")
                    }.labelStyle(.iconOnly)
                }
                if operation != nil { ProgressView().controlSize(.small) }
                Spacer()
                Button(localized("Test", "测试")) { perform(test: true) }.disabled(draft.model.isEmpty)
                Button(localized("Save", "保存")) {
                    if draft.enabled && (!unchanged || stored?.enabled != true) { confirm = true }
                    else { save() }
                }.buttonStyle(.borderedProminent).disabled(draft.name.isEmpty || (draft.enabled && draft.model.isEmpty))
            }
        }
        .disabled(operation != nil)
        .onChange(of: draft.keyAccount) {
            secret = ""
            eraseKey = false
            models = []
            draft.model = ""
            status = ""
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
                    try preferences.remove(draft)
                    didFinish("apple")
                } catch { status = error.localizedDescription }
            }
            Button(localized("Cancel", "取消"), role: .cancel) {}
        }
    }

    private func save() {
        do {
            try preferences.update(draft, key: newKey)
            secret = ""
            eraseKey = false
            status = localized("Saved", "已保存")
            didFinish(draft.id)
        } catch { status = error.localizedDescription }
    }

    private func perform(test: Bool) {
        status = ""
        operation = Task {
            defer { operation = nil }
            do {
                let key = try newKey ?? (unchanged ? ModelKeychain.read(draft.keyAccount) : "")
                let engine = ModelEngine(service: draft, key: key)
                if test {
                    try await engine.translate(TranslationRequest(text: "Hello", source: "en", target: "zh-Hans")) { _ in }
                    status = localized("Connected", "连接成功")
                } else {
                    let names = try await engine.models()
                    models = names
                    if !names.contains(draft.model) { draft.model = names[0] }
                    status = localized("\(names.count) models found. Select one, enable and save.", "找到 \(names.count) 个模型，请选择、启用并保存。")
                }
            } catch {
                status = (error as? TranslationFailure)?.localizedDescription ?? localized("Could not connect. Check the URL.", "无法连接，请检查地址。")
            }
        }
    }
}
