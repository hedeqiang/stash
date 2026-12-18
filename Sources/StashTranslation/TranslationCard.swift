import SwiftUI

struct TranslationCard: View {
    @Bindable var workspace: TranslationWorkspace
    let copy: (String) -> Void
    let paste: (String) -> Void
    let manage: (() -> Void)?
    let close: () -> Void
    @FocusState private var focused: Bool

    private var choices: [TranslationPreferences.Choice] { workspace.preferences.choices }

    var body: some View {
        VStack(spacing: 0) {
            header.padding(.horizontal, 14).frame(height: 46)
            Divider()
            source.padding(.horizontal, 16).padding(.vertical, 10)
            if workspace.editing {
                Text(localized("Return to translate · Shift-Return for a new line", "按回车翻译 · 按 Shift-回车换行"))
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.horizontal, 18)
            } else if let choice = workspace.consent {
                privacyPrompt(choice)
            } else {
                HStack(alignment: .top, spacing: 12) {
                    column(workspace.result, provider: workspace.provider)
                    if let second = workspace.compareWith {
                        Divider()
                        column(workspace.comparison, provider: second)
                    }
                }.padding(.horizontal, 16).padding(.bottom, 10)
            }
            Divider()
            footer.padding(.horizontal, 14).frame(height: 48)
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.primary.opacity(0.14)))
        .controlSize(.small)
        .tint(Color(red: 0.86, green: 0.32, blue: 0.12))
        .onAppear { focused = workspace.editing }
        .onChange(of: workspace.editing) { focused = workspace.editing }
    }

    private var header: some View {
        HStack(spacing: 9) {
            Image(systemName: "translate").foregroundStyle(.orange).accessibilityHidden(true)
            Text(workspace.isSelection ? localized("Selection", "划词翻译") : localized("Translate", "翻译")).bold()
            languageMenu(input: true)
            Image(systemName: "arrow.right").foregroundStyle(.secondary).accessibilityHidden(true)
            languageMenu(input: false)
            Spacer(minLength: 0)
            Menu {
                ForEach(Array(choices.enumerated()), id: \.element.id) { index, choice in
                    Button {
                        workspace.provider = choice.id
                        if choice.id == workspace.compareWith { workspace.compareWith = nil }
                        workspace.request()
                    } label: {
                        if workspace.provider == choice.id { Label(choice.name, systemImage: "checkmark") }
                        else { Text(choice.name) }
                    }
                    .keyboardShortcut(index < 9 ? KeyboardShortcut(KeyEquivalent(Character(String(index + 1)))) : nil)
                }
                if choices.count > 1 {
                    Menu(localized("Compare with", "对比译文")) {
                        Button(localized("Off", "关闭")) { workspace.compareWith = nil; workspace.request() }
                        ForEach(choices.filter { $0.id != workspace.provider }) { choice in
                            Button(choice.name) { workspace.compareWith = choice.id; workspace.request() }
                        }
                    }
                }
                if let manage {
                    Divider()
                    Button(localized("Manage services…", "管理服务…")) { close(); manage() }
                }
            } label: {
                Text(name(workspace.provider)).lineLimit(1)
            }.fixedSize(horizontal: false, vertical: true).frame(maxWidth: 135)
            icon("xmark", localized("Close", "关闭"), close).keyboardShortcut(.cancelAction)
        }.lineLimit(1)
    }

    private func languageMenu(input: Bool) -> some View {
        let current = input ? workspace.source : workspace.target
        let actual = input ? workspace.detected : workspace.destination
        return Menu {
            Button(localized("Automatic", "自动")) { language("", input: input) }
            Divider()
            ForEach(TranslationPreferences.languages, id: \.self) { tag in
                Button(TranslationPreferences.name(tag)) { language(tag, input: input) }
            }
        } label: {
            Text(input && current.isEmpty && workspace.sourceText.isEmpty ?
                 localized("Detect", "自动检测") : TranslationPreferences.name(actual))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityLabel(input ? localized("Source language", "原文语言") : localized("Target language", "目标语言"))
        .help(current.isEmpty ? localized("Automatic", "自动") : TranslationPreferences.name(current))
    }

    private func language(_ tag: String, input: Bool) {
        if input { workspace.source = tag } else { workspace.target = tag }
        workspace.request()
    }

    @ViewBuilder private var source: some View {
        if workspace.editing {
            TextField(localized("Enter or paste text", "输入或粘贴文字"), text: $workspace.sourceText, axis: .vertical)
                .lineLimit(3...5)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .padding(10)
                .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 9))
                .focused($focused)
                .onSubmit { workspace.request() }
        } else {
            HStack(alignment: .top, spacing: 10) {
                Capsule().fill(.secondary.opacity(0.45)).frame(width: 3)
                ScrollView {
                    Text(workspace.sourceText).frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled).lineSpacing(4)
                }
                icon("speaker.wave.2", localized("Read original or stop", "朗读原文或停止")) {
                    workspace.speak(workspace.sourceText, language: workspace.detected)
                }
                icon("pencil", localized("Edit text", "编辑原文")) {
                    workspace.reset()
                    workspace.editing = true
                }
            }.foregroundStyle(.secondary).frame(height: 65)
        }
    }

    private func column(_ lane: TranslationResult, provider: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if workspace.compareWith != nil {
                Text(name(provider)).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            ScrollView {
                if let failure = lane.failure {
                    Text(failure).frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text(lane.text).font(.system(size: 17, weight: .medium)).lineSpacing(5)
                        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }
            }
            HStack {
                if lane.pending {
                    ProgressView().controlSize(.small)
                    Text(lane.system?.job?.needsDownload == true ? localized("Allow the language pack download", "请确认下载语言包") :
                            localized("Translating…", "正在翻译…")).foregroundStyle(.secondary)
                }
                if lane.fallback { Text(localized("Using Apple fallback", "已退回系统翻译")).foregroundStyle(.secondary) }
                Spacer()
                if lane.complete {
                    icon("speaker.wave.2", localized("Read translation or stop", "朗读译文或停止")) {
                        workspace.speak(lane.text, language: workspace.destination)
                    }
                    icon("tray.and.arrow.down", localized("Save to Shelf", "保存至 Shelf")) { workspace.save(lane.text) }
                    icon("doc.on.doc", localized("Copy translation", "复制译文")) {
                        copy(lane.text)
                        workspace.notice = localized("Copied", "已复制")
                    }
                    if lane === workspace.comparison {
                        icon("return", localized("Paste second translation", "粘贴第二个译文")) { paste(lane.text) }
                    }
                }
            }.font(.caption)
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background { lane.system?.sessionView }
    }

    private func privacyPrompt(_ choice: TranslationPreferences.Choice) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(localized("Send text to \(choice.name)?", "允许向 \(choice.name) 发送原文？")).font(.headline)
            ScrollView {
                Text(localized("The service receives your text, language pair and instruction. Destination: ",
                               "服务会收到原文、语言对和提示词。发送至 ") + (choice.destination ?? ""))
                    .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            }
            HStack {
                Button(localized("Use Apple instead", "使用系统翻译")) {
                    workspace.provider = "apple"
                    workspace.compareWith = nil
                    workspace.request()
                }
                Button(localized("Allow this service", "允许此服务")) { workspace.allow(choice) }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(16)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Image(systemName: workspace.provider == "apple" && workspace.compareWith == nil ? "lock" : "network")
                .foregroundStyle(.secondary).accessibilityHidden(true)
            Text(workspace.notice ?? privacyStatus).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            Spacer(minLength: 0)
            if workspace.provider != "apple" || workspace.compareWith != nil {
                Menu(workspace.prompt.title) {
                    ForEach(Prompt.allCases, id: \.self) { mode in
                        Button(mode.title) { workspace.prompt = mode; workspace.request() }
                    }
                }.fixedSize()
            }
            if workspace.result.pending || workspace.comparison.pending {
                Button(localized("Cancel", "取消")) { workspace.reset() }
            } else if workspace.result.complete {
                Button(workspace.isSelection ? localized("Replace ↵", "替换 ↵") : localized("Paste ↵", "粘贴 ↵")) {
                    paste(workspace.result.text)
                }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).controlSize(.regular)
            } else if workspace.consent == nil {
                Button(localized("Translate ↵", "翻译 ↵")) { workspace.request() }
                    .disabled(workspace.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).controlSize(.regular)
            }
        }
    }

    private var privacyStatus: String {
        if workspace.provider == "apple" && workspace.compareWith == nil {
            return localized("On this Mac · Apple Translation", "系统翻译 · 仅在本机处理")
        }
        return [workspace.provider, workspace.compareWith].compactMap { id in
            choices.first { $0.id == id }?.destination
        }.joined(separator: " · ")
    }

    private func name(_ id: String) -> String { choices.first { $0.id == id }?.name ?? id }

    private func icon(_ symbol: String, _ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 19, height: 18).contentShape(Rectangle()) }
            .buttonStyle(.plain).help(title).accessibilityLabel(title)
    }
}
