import CryptoKit
import SwiftUI

struct ServiceEditor: View {
    let preferences: TranslationPreferences
    @ViewState var draft: ModelService
    let editsChanged: (Bool) -> Void
    var modelLoader: ModelCatalog.Loader = { service, key in
        try await ModelEngine(service: service, key: key).models()
    }
    /// A new, unsaved service as it was first shown. Untouched, it has no edits to lose.
    var pristine: ModelService?
    let didFinish: (String) -> Void
    @ViewState private var secret = ""
    @ViewState private var eraseKey = false
    @ViewState private var catalog = ModelCatalog()
    @ViewState private var choosing = false
    @ViewState private var allowAlias = false
    @FocusState private var enteringKey: Bool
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
    private var isNew: Bool { stored == nil }
    private var changed: Bool { draft != (stored ?? pristine) || newKey != nil }
    private var valid: Bool {
        !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        catalog.canSave(draft, newKey: newKey) && (try? draft.endpoint()) != nil
    }
    private var hasModel: Bool {
        !draft.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Style.divider.frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    formRow(localized("Base URL", "接口地址"), hint: baseURLHint) {
                        TextField("https://example.com/v1", text: $draft.baseURL,
                                  prompt: Style.placeholder("https://example.com/v1")).textContentType(.URL)
                    } accessory: {
                        if let preset = draft.preset {
                            icon("arrow.counterclockwise", localized("Reset URL", "重置地址")) { draft.baseURL = preset.baseURL }
                        }
                    }
                    formRow(localized("API key", "密钥"), hint: keyHint ?? localized(
                        "Stored in your Mac’s Keychain. Never written to Stash’s database or logs.",
                        "密钥保存在 Mac 钥匙串中，不写入 Stash 的数据库或日志。"), warning: keyHint != nil) {
                        HStack(spacing: 5) {
                            let placeholder = keyPlaceholder
                            if eraseKey {
                                Text(localized("Key will be erased on save", "保存后将清除密钥")).foregroundStyle(Style.warning)
                                    .font(Style.prose)
                                Spacer()
                            } else {
                                // Keep secure input active even when checking the key suffix.
                                SecureField(placeholder, text: Binding(get: { secret }, set: { value in
                                    // AppKit also writes the current value back on focus changes.
                                    if value != secret { editSecret(value) }
                                }), prompt: Style.placeholder(placeholder, font: Style.prose))
                                    .focused($enteringKey)
                                    .onSubmit { if !catalog.loading { loadModels(open: true) } }
                                if showSecret {
                                    Text(Self.keyPreview(secret)).lineLimit(1).fixedSize()
                                        .textSelection(.disabled).accessibilityHidden(true)
                                }
                            }
                            if preferences.hasSavedKey(for: draft) != false {
                                Button(eraseKey ? localized("Undo", "撤销") : localized("Erase", "清除")) {
                                    eraseKey.toggle()
                                    editSecret("")
                                }.buttonStyle(.plain).foregroundStyle(Style.muted).font(.system(size: 11))
                            }
                        }
                    } accessory: {
                        icon(showSecret ? "eye.slash" : "eye", localized("Check the last four characters", "核对末四位")) {
                            showSecret.toggle()
                        }.disabled(eraseKey || secret.isEmpty)
                    }
                    formRow(localized("Model", "模型"), hint: modelHint, warning: catalog.problem != nil) {
                        modelSelector
                    } accessory: {
                        if catalog.loading {
                            icon("xmark", localized("Cancel loading", "取消加载")) { catalog.cancel() }
                        } else {
                            icon("arrow.clockwise", localized("Refresh models", "刷新模型列表")) { loadModels(open: true) }
                        }
                    }
                    formRow(localized("Sends to", "发送至"), hint: localized(
                        "Model discovery sends no text. Translation sends the text, language pair and prompt.",
                        "获取模型不会发送原文。翻译时会发送原文、语言对和提示词。"), readOnly: true) {
                        Text(sendsTo)
                            .font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                            .help(draft.baseURL).textSelection(.enabled)
                            .accessibilityValue(sendsTo)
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
                Text(status.isEmpty ? idleStatus : status)
                    .font(.system(size: 12)).foregroundStyle(failed ? Style.warning : Style.muted)
                    .lineLimit(2).help(status)
                Spacer(minLength: 0)
                if draft.preset == nil {
                    icon("trash", localized("Remove", "删除")) { confirmDelete = true }
                }
                if operation != nil {
                    Button(localized("Cancel", "取消")) { operation?.cancel() }.buttonStyle(ServiceButton())
                } else {
                    if isNew {
                        // A new service is added only once it answers.
                        Button(localized("Test and add", "测试并添加")) { testAndAdd() }
                            .buttonStyle(ServiceButton(prominent: true))
                            .disabled(catalog.loading || !canTestNew)
                    } else {
                        Button(localized("Test", "测试")) { testConnection() }.buttonStyle(ServiceButton())
                            .disabled(!hasModel || catalog.loading || (try? draft.endpoint()) == nil)
                        if changed {
                            Button(localized("Save", "保存")) { requestSave(asDefault: false) }
                                .buttonStyle(ServiceButton(prominent: true)).disabled(!valid)
                        }
                    }
                }
            }.padding(.horizontal, 20).frame(height: 50)
        }
        .textFieldStyle(.plain)
        .tint(Style.emphasis)
        .onChange(of: changed, initial: true) { editsChanged(changed) }
        .onChange(of: draft.keyAccount) {
            // Only a saved key is bound to an address. A key typed in this session
            // stays in the field, and is saved for the address shown on save.
            eraseKey = false
            catalog.reset()
            choosing = false
            allowAlias = false
            status = ""
            failed = false
            draft.model = unchanged && newKey == nil ? stored?.model ?? "" : ""
        }
        .onDisappear { operation?.cancel(); catalog.reset() }
        .alert(localized("Enable model translation?", "启用模型翻译？"), isPresented: $confirm) {
            Button(localized("Enable and save", "启用并保存")) { save(consented: true) }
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
                    if isNew {
                        Picker(localized("Format", "格式"), selection: $draft.format) {
                            ForEach(ModelService.Format.allCases, id: \.self) {
                                Text(localized("\($0.rawValue)-compatible", "兼容 \($0.rawValue)")).tag($0)
                            }
                        }.pickerStyle(.segmented).labelsHidden().fixedSize()
                    } else {
                        Text(localized("\(draft.format.rawValue)-compatible · added by you", "兼容 \(draft.format.rawValue) · 手动添加"))
                            .font(.system(size: 12)).foregroundStyle(Style.muted)
                    }
                } else {
                    Text(draft.name).font(.system(size: 16, weight: .semibold))
                    Text(localized("\(draft.format.rawValue) format · preset", "\(draft.format.rawValue) 格式 · 预设"))
                        .font(.system(size: 12)).foregroundStyle(Style.muted)
                }
            }.lineLimit(1)
            Spacer(minLength: 0)
            if preferences.defaultID == draft.id {
                Text(localized("Default service", "默认服务")).font(.system(size: 12)).foregroundStyle(Style.emphasis)
            } else if !isNew {
                Button(localized("Set as default", "设为默认")) { requestSave(asDefault: true) }
                    .buttonStyle(ServiceButton()).disabled(!valid || !hasModel)
            }
            let show = localized("Show \(draft.name) in the translate window", "在翻译窗口中显示 \(draft.name)")
            Toggle(isOn: Binding(get: { draft.enabled }, set: { enabled in
                draft.enabled = enabled
                if !enabled, stored?.enabled == true {
                    preferences.disable(draft.id)
                    status = localized("Service disabled", "服务已关闭")
                    failed = false
                } else if enabled, onlyEnabling {
                    // Turning on a configured service is the whole edit. Ask once, then apply.
                    requestSave(asDefault: false)
                }
            })) { EmptyView() }
                .accessibilityLabel(show).help(show)
        }.padding(.horizontal, 20).frame(height: 66).disabled(operation != nil)
    }

    private func formRow<Content: View, Accessory: View>(_ label: String, hint: String, readOnly: Bool = false, warning: Bool = false,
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
                Text(hint).font(.system(size: 11.5)).foregroundStyle(warning ? Style.warning : Style.muted)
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

    /// The saved service differs from the draft only in being switched on.
    private var onlyEnabling: Bool {
        guard var current = stored, !current.model.isEmpty, newKey == nil else { return false }
        current.enabled = true
        return current == draft
    }

    private var baseURLHint: String {
        guard let preset = draft.preset else {
            return localized("The address of the compatible API, usually ending in /v1.", "兼容接口的地址，通常以 /v1 结尾。")
        }
        if preset.id == "ollama" && draft.isLocal {
            return localized("The local Ollama server. Nothing leaves this Mac.", "本机的 Ollama 服务，内容不会离开这台 Mac。")
        }
        return localized("Change it to use a proxy or a regional endpoint.", "可改用代理或区域接口。")
    }

    /// A saved key belongs to the address it was saved for. Say so before it disappears.
    private var keyHint: String? {
        guard let stored, stored.keyAccount != draft.keyAccount, newKey == nil,
              preferences.hasSavedKey(for: stored) != false else { return nil }
        return localized("Changing the address removes the saved key. Enter the key for this address.",
                         "更改地址会移除已保存的密钥。请输入此地址对应的密钥。")
    }

    private var sendsTo: String {
        guard let host = try? draft.endpoint().host else { return localized("Enter a valid URL", "请输入有效地址") }
        return draft.isLocal ? localized("Stays on this Mac", "仅在此 Mac 上") : host
    }

    private var idleStatus: String {
        if isNew {
            return localized("Test and add sends “Hello” to check the address, key and model.",
                             "“测试并添加”会发送 “Hello” 检查地址、密钥和模型。")
        }
        return localized("Test sends “Hello” to check the key and model.", "测试会发送 “Hello” 检查密钥和模型。")
    }

    private var canTestNew: Bool {
        !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (try? draft.endpoint()) != nil
    }

    /// Load the model list first when none is chosen. Once a model answers, add the service.
    private func testAndAdd() {
        guard hasModel else {
            loadModels(open: true)
            return
        }
        testConnection { requestSave(asDefault: false) }
    }

    private func requestSave(asDefault: Bool) {
        makeDefault = asDefault
        if !(eraseKey && (!hasModel || ModelCatalog.requiresKey(draft))) && (draft.enabled || asDefault) && (!unchanged || stored?.enabled != true) { confirm = true }
        else { save() }
    }

    private func save(consented: Bool = false) {
        guard valid else { return }
        do {
            var service = draft
            if makeDefault { service.enabled = true }
            if eraseKey && (!hasModel || ModelCatalog.requiresKey(service)) { service.enabled = false }
            service.name = service.name.trimmingCharacters(in: .whitespacesAndNewlines)
            service.model = service.model.trimmingCharacters(in: .whitespacesAndNewlines)
            try preferences.update(service, key: newKey)
            if makeDefault { preferences.options.provider = service.id }
            // The user just agreed to send text here. Don't ask again in the translate window.
            if consented, let choice = preferences.choices.first(where: { $0.id == service.id }) {
                preferences.approve(choice)
            }
            draft = service
            secret = ""
            showSecret = false
            eraseKey = false
            failed = false
            status = localized("Saved", "已保存")
            didFinish(draft.id)
        } catch { failed = true; status = error.localizedDescription }
    }

    private var keyPlaceholder: String {
        if preferences.hasSavedKey(for: draft) == true {
            return localized("Saved in Keychain · Enter a replacement", "已存入钥匙串 · 输入新密钥可替换")
        }
        if preferences.hasSavedKey(for: draft) == nil {
            return localized("Leave blank to keep any saved key", "留空保留已有密钥")
        }
        if ModelCatalog.requiresKey(draft) {
            return localized("Paste an API key to load models", "粘贴 API 密钥，自动获取模型")
        }
        // A proxy for a cloud preset usually still expects that provider's key.
        if let preset = draft.preset, preset.id != "ollama", !draft.isLocal {
            return localized("Enter the API key for this address", "输入此地址使用的 API 密钥")
        }
        return localized("Optional for local or open endpoints", "本机或免密接口可留空")
    }

    private var modelHint: String {
        if catalog.testRejectedKey && newKey != nil {
            return localized("The service rejected this key. Check the key and model, then test again.",
                             "服务拒绝了此密钥，请检查密钥和模型后重新测试。")
        }
        if allowAlias { return localized("Use the alias supplied by this gateway.", "填写此网关提供的模型别名。") }
        if let problem = catalog.problem {
            if draft.id == "ollama", draft.isLocal && problem == .connection {
                return localized("Start Ollama on this Mac and try again.", "请先启动本机的 Ollama，再重试。")
            }
            if draft.id == "ollama", draft.isLocal && problem == .empty {
                return localized("Install a local Ollama model, then refresh.", "请先在 Ollama 安装本地模型，再刷新。")
            }
            return problem.message
        }
        if catalog.loading { return localized("Requesting the model list…", "正在向服务获取模型列表…") }
        if catalog.names.isEmpty {
            return ModelCatalog.requiresKey(draft)
                ? localized("Press Return in the API key field or choose a model to load the list.", "输入密钥后按回车，或点选模型以获取列表。")
                : localized("Click to list the models available at this address.", "点击获取此接口提供的模型。")
        }
        if !draft.model.isEmpty && !catalog.names.contains(draft.model) {
            return localized("The saved model was not listed. Select another to change it.", "列表中没有已保存的模型。选择其他模型后才会替换。")
        }
        return localized("\(catalog.names.count) models available · Search by name", "共 \(catalog.names.count) 个可用模型，可按名称搜索。")
    }

    @ViewBuilder private var modelSelector: some View {
        if allowAlias {
            // Some custom gateways support chat but expose no discovery endpoint.
            let hint = localized("Gateway model alias", "网关模型别名")
            TextField(hint, text: $draft.model, prompt: Style.placeholder(hint, font: Style.prose))
                .onChange(of: draft.model) { status = ""; failed = false }
        } else {
            Button {
                if canUseAlias { allowAlias = true }
                else if catalog.names.isEmpty { loadModels(open: true) }
                else { choosing = true }
            } label: {
                HStack(spacing: 6) {
                    if catalog.loading { ProgressView().controlSize(.mini) }
                    Text(verbatim: draft.model.isEmpty
                         ? (catalog.loading ? localized("Loading…", "正在获取…") : localized("Select a model", "选择模型"))
                         : draft.model).lineLimit(1).truncationMode(.middle)
                        .font(draft.model.isEmpty ? Style.prose : nil)
                        .foregroundStyle(draft.model.isEmpty ? Style.muted : Style.label)
                    Spacer(minLength: 0)
                    if canUseAlias {
                        Text(localized("Use alias", "使用别名")).foregroundStyle(Style.emphasis)
                    } else {
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 10)).foregroundStyle(Style.muted)
                    }
                }.contentShape(Rectangle()).frame(height: 30)
            }.buttonStyle(.plain).disabled(catalog.loading)
                .accessibilityLabel(localized("Select a model", "选择模型"))
                .accessibilityValue(draft.model)
                .help(draft.model.isEmpty ? modelHint : draft.model)
                .popover(isPresented: $choosing, arrowEdge: .bottom) {
                    ModelChoices(models: catalog.names, selected: draft.model, select: { name in
                        // Picking the first model is the moment a service becomes usable.
                        if (stored?.model ?? "").isEmpty && draft.model.isEmpty { draft.enabled = true }
                        draft.model = name
                        choosing = false
                        status = ""
                        failed = false
                    }, dismiss: { choosing = false })
                }
        }
    }

    private var canUseAlias: Bool { draft.preset == nil && catalog.problem == .unavailable }

    private func editSecret(_ value: String) {
        let pasted = secret.isEmpty && value.trimmingCharacters(in: .whitespacesAndNewlines).count >= 12
        secret = value
        showSecret = false
        catalog.reset()
        choosing = false
        allowAlias = false
        status = ""
        failed = false
        draft.model = unchanged && newKey == nil ? stored?.model ?? "" : ""
        // A pasted key can load the provider's own list. A proxy or a manually
        // typed key always waits for an explicit Return or picker click.
        if pasted && ModelCatalog.requiresKey(draft) { loadModels(open: false, afterPaste: true) }
    }

    private func loadModels(open: Bool, afterPaste: Bool = false) {
        choosing = false
        allowAlias = false
        status = ""
        failed = false
        do {
            let key = try newKey ?? preferences.savedKey(for: draft)
            if ModelCatalog.requiresKey(draft), key.isEmpty { enteringKey = true }
            catalog.load(draft, key: key, afterPaste: afterPaste, loader: modelLoader, completed: {
                if open || (afterPaste && enteringKey) { choosing = true }
            })
        } catch {
            catalog.reset()
            failed = true
            status = TranslationFailure.keychain.localizedDescription
        }
    }

    static func connectedStatus(milliseconds: Int, output: String) -> String {
        var line = output.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
        if line.count > 40 { line = String(line.prefix(40)) + "…" }
        return localized("Connected · \(milliseconds) ms · “Hello” → “\(line)”", "连接成功 · \(milliseconds) 毫秒 · “Hello” → “\(line)”")
    }

    private func testConnection(then succeeded: @escaping () -> Void = {}) {
        status = ""
        failed = false
        operation = Task {
            defer { operation = nil }
            do {
                try Task.checkCancellation()
                let key = try newKey ?? preferences.savedKey(for: draft)
                let engine = ModelEngine(service: draft, key: key)
                var output = ""
                let clock = ContinuousClock()
                let start = clock.now
                try await engine.translate(TranslationRequest(text: "Hello", source: "en", target: "zh-Hans")) { output += $0 }
                let elapsed = start.duration(to: clock.now).components
                try Task.checkCancellation()
                catalog.recordTest(error: nil)
                let milliseconds = Int(elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000)
                status = Self.connectedStatus(milliseconds: milliseconds, output: output)
                succeeded()
            } catch {
                guard !Task.isCancelled else { return }
                catalog.recordTest(error: error)
                failed = true
                status = (error as? TranslationFailure)?.localizedDescription ?? localized("Could not connect. Check the URL.", "无法连接，请检查地址。")
            }
        }
    }
}

/// Model choices are scoped to one editing session. Invalidate on every change
/// to credentials or destination, even when the previous request ignores cancellation.
@MainActor @Observable
final class ModelCatalog {
    typealias Loader = @MainActor (ModelService, String) async throws -> [String]

    enum Problem: Equatable {
        case key, access, unavailable, empty, invalidAddress, keychain, offline, rateLimit, connection

        init(_ error: Error) {
            switch error as? TranslationFailure {
            case .invalidKey, .http(401): self = .key
            case .http(403): self = .access
            case .http(429): self = .rateLimit
            case .http(404), .http(405), .http(501): self = .unavailable
            case .missingModel: self = .empty
            case .invalidEndpoint: self = .invalidAddress
            case .keychain: self = .keychain
            default:
                self = (error as? URLError)?.code == .notConnectedToInternet ? .offline : .connection
            }
        }

        var message: String {
            switch self {
            case .key: localized("Check the API key and try again.", "请检查密钥后重试。")
            case .access: localized("This key cannot list models.", "此密钥无权查看模型列表。")
            case .unavailable: localized("This endpoint does not provide a model list.", "此接口不提供模型列表。")
            case .empty: localized("No text models found.", "未找到可用的文本模型。")
            case .invalidAddress: localized("Enter a valid base URL.", "请先填写有效的接口地址。")
            case .keychain: TranslationFailure.keychain.localizedDescription
            case .offline: localized("Offline. Reconnect and try again.", "网络不可用，请联网后重试。")
            case .rateLimit: localized("Too many requests. Try again later.", "请求过于频繁，请稍后重试。")
            case .connection: localized("Could not load models. Check the address and retry.", "获取模型失败，请检查地址后重试。")
            }
        }
    }

    private(set) var names: [String] = []
    private(set) var problem: Problem?
    private(set) var loading = false
    private var listRejection: Problem?
    private(set) var testRejectedKey = false
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var account: String?
    @ObservationIgnored private var keyDigest: SHA256.Digest?

    static func requiresKey(_ service: ModelService) -> Bool {
        guard let preset = service.preset else { return false }
        return preset.id != "ollama" && preset.keyAccount == service.keyAccount
    }

    // A gateway may serve a public model list but require credentials for chat.
    func recordTest(error: Error?) {
        guard let error else { testRejectedKey = false; return }
        if [.key, .access].contains(Problem(error)) { testRejectedKey = true }
    }

    func canSave(_ service: ModelService, newKey: String?) -> Bool {
        guard !loading else { return false }
        if newKey == "" { return true } // Explicit removal also disables a service that requires a key.
        if newKey != nil, listRejection != nil || testRejectedKey { return false }
        let hasModel = !service.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return hasModel || (!service.enabled && newKey == nil)
    }

    func cancel() {
        task?.cancel()
        task = nil
        generation = UUID()
        loading = false
        if let listRejection { problem = listRejection }
    }

    func reset() {
        cancel()
        account = nil
        keyDigest = nil
        listRejection = nil
        testRejectedKey = false
        names = []
        problem = nil
    }

    func load(_ service: ModelService, key: String, afterPaste: Bool = false,
              loader: @escaping Loader, completed: @escaping @MainActor () -> Void = {}) {
        // Keep the last successful list through transient failures, scoped to
        // this exact endpoint, format and credential without retaining the key.
        let digest = SHA256.hash(data: Data(key.utf8))
        if account != service.keyAccount || keyDigest != digest {
            reset()
            account = service.keyAccount
            keyDigest = digest
        } else {
            cancel()
            problem = nil
        }
        guard (try? service.endpoint()) != nil else { problem = .invalidAddress; return }
        guard !key.isEmpty || !Self.requiresKey(service) else { problem = .key; return }
        loading = true
        let token = generation
        task = Task { [weak self] in
            do {
                if afterPaste { try await Task.sleep(for: .milliseconds(450)) }
                try Task.checkCancellation()
                let result = try await loader(service, key)
                try Task.checkCancellation()
                guard !result.isEmpty else { throw TranslationFailure.missingModel }
                guard let self, generation == token else { return }
                listRejection = nil
                names = result
                loading = false
                task = nil
                completed()
            } catch {
                guard let self, generation == token, !Task.isCancelled else { return }
                let failure = Problem(error)
                switch failure {
                case .offline, .connection, .rateLimit: break
                case .key, .access:
                    listRejection = failure
                    names = []
                default: names = []
                }
                problem = failure
                loading = false
                task = nil
            }
        }
    }
}

struct ModelChoices: View {
    let models: [String]
    let selected: String
    let select: (String) -> Void
    let dismiss: () -> Void
    @ViewState private var query = ""
    @ViewState private var highlight: String?
    @FocusState private var focused: Bool
    private typealias Style = TranslationStyle

    static func matches(_ names: [String], query: String) -> [String] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty ? names : names.filter { $0.localizedCaseInsensitiveContains(term) }
    }

    var body: some View {
        let matches = Self.matches(models, query: query)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Style.muted)
                TextField(localized("Search models", "搜索模型"), text: $query)
                    .textFieldStyle(.plain).focused($focused)
                    .onSubmit {
                        if let name = highlight, matches.contains(name) { select(name) }
                        else if let first = matches.first { select(first) }
                    }
                    .onKeyPress(.upArrow) { move(-1, in: matches); return .handled }
                    .onKeyPress(.downArrow) { move(1, in: matches); return .handled }
                Text(String(matches.count)).font(.caption.monospacedDigit()).foregroundStyle(Style.muted)
            }.padding(.horizontal, 14).frame(height: 40)
            Style.divider.frame(height: 1)
            if matches.isEmpty {
                Text(localized("No matching models", "没有匹配的模型")).foregroundStyle(Style.muted)
                    .frame(maxWidth: .infinity).padding(.vertical, 18)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(matches, id: \.self) { name in
                                Button { select(name) } label: {
                                    HStack(spacing: 7) {
                                        Image(systemName: "checkmark").foregroundStyle(Style.emphasis)
                                            .opacity(selected == name ? 1 : 0).frame(width: 14)
                                        Text(verbatim: name).lineLimit(1).truncationMode(.middle).help(name)
                                        Spacer(minLength: 0)
                                    }.padding(.horizontal, 10).frame(height: 30)
                                        .background(highlight == name ? Style.selected : .clear, in: RoundedRectangle(cornerRadius: 6))
                                        .contentShape(Rectangle())
                                }.buttonStyle(.plain).id(name)
                                    .accessibilityAddTraits(selected == name ? .isSelected : [])
                                    .onHover { if $0 { highlight = name } }
                            }
                        }.padding(5)
                    }.frame(height: CGFloat(min(8, models.count) * 32 + 8))
                        .onChange(of: query) {
                            if let first = matches.first { proxy.scrollTo(first, anchor: .top) }
                        }
                        .onChange(of: highlight, initial: true) { _, value in
                            if let value { proxy.scrollTo(value) }
                        }
                }
            }
        }.frame(width: 350).background(Style.panel)
            .foregroundStyle(Style.label).font(.system(size: 13))
            .onExitCommand(perform: dismiss)
            .onAppear {
                highlight = models.contains(selected) ? selected : models.first
                focused = true
            }
            .onChange(of: query) { highlight = matches.first }
    }

    private func move(_ step: Int, in names: [String]) {
        guard !names.isEmpty else { return }
        let index = highlight.flatMap { names.firstIndex(of: $0) } ?? 0
        highlight = names[min(names.count - 1, max(0, index + step))]
    }
}
