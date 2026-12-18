import SwiftUI

/// A saved rule, not an item list. It stays local even when history sync is on.
struct SmartFilter: Codable, Identifiable, Hashable {
    var id = UUID()
    var name = ""
    var source: String?
    var kind: Kind?
    var requiresOCR = false
    var favoritesOnly = false

    var hasCriteria: Bool { source != nil || kind != nil || requiresOCR || favoritesOnly }

    var summary: String {
        var fields = [String]()
        if let source { fields.append(source) }
        if let kind { fields.append(kind.title) }
        if requiresOCR { fields.append(L("Text in image", "图片含文字")) }
        if favoritesOnly { fields.append(L("Favorites", "收藏")) }
        return fields.joined(separator: " · ")
    }

    func validated(against all: [SmartFilter]) throws -> SmartFilter {
        var result = self
        result.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.name.isEmpty, !result.name.contains(where: \.isNewline) else {
            throw StorageError(L("Enter a filter name.", "请输入筛选名称。"))
        }
        guard hasCriteria, source?.isEmpty != true, !requiresOCR || kind?.isPicture != false else {
            throw StorageError(L("Choose at least one matching condition.", "请至少选择一个有效条件。"))
        }
        guard !all.contains(where: { $0.id != id && $0.name.localizedCaseInsensitiveCompare(result.name) == .orderedSame }) else {
            throw StorageError(L("That filter name is already in use.", "该筛选名称已存在。"))
        }
        return result
    }

    static func from(_ source: String) -> SmartFilter {
        SmartFilter(name: L("From ", "来自 ") + source, source: source)
    }
}

extension Browser {
    var savedFilters: [SmartFilter] {
        counts.keys.compactMap { filter -> SmartFilter? in
            if case .smart(let rule) = filter { return rule }
            return nil
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func sources(including current: String?) -> [String] {
        var sources = Set(counts.keys.compactMap { filter -> String? in
            if case .source(let name) = filter, !name.isEmpty { return name }
            return nil
        })
        if let current { sources.insert(current) }
        return sources.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func startFilter(source: String? = nil) {
        if let source {
            editingFilter = savedFilters.first {
                $0.source == source && $0.kind == nil && !$0.requiresOCR && !$0.favoritesOnly
            } ?? SmartFilter.from(source)
            return
        }
        var draft = SmartFilter()
        switch filter {
        case .favorites: draft.favoritesOnly = true
        case .ocr: draft.requiresOCR = true
        case .source(let name): draft = .from(name)
        case .recordings: draft.kind = .recording
        case .translations: draft.kind = .translation
        case .links: draft.kind = .link
        case .colors: draft.kind = .color
        case .files: draft.kind = .file
        default: break
        }
        editingFilter = draft
    }

    func saveFilter(_ draft: SmartFilter) throws {
        let saved = try store.saveFilter(draft)
        editingFilter = nil
        if filter != .smart(saved) { filter = .smart(saved) }
        else { reload() }
    }

    func removeFilter(_ rule: SmartFilter) throws {
        try store.removeFilter(rule.id)
        editingFilter = nil
        if case .smart(let current) = filter, current.id == rule.id { filter = .all }
        else { reload() }
    }
}

struct SmartFilterEditor: View {
    @ObservedObject var model: Browser
    @Local var draft: SmartFilter
    @Local private var error: String?
    @Local private var confirmingRemoval = false
    @FocusState private var focusName: Bool
    private var existing: Bool { model.savedFilters.contains { $0.id == draft.id } }
    private var canSave: Bool {
        draft.hasCriteria && !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 9) {
                Image(systemName: "line.3.horizontal.decrease.circle").foregroundStyle(Ink.orange)
                Text(existing ? L("Edit smart filter", "编辑智能筛选") : L("New smart filter", "新建智能筛选"))
            }.font(.system(size: 17, weight: .semibold))
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 13) {
                GridRow {
                    Text(L("Name", "名称")).foregroundStyle(Ink.muted)
                    TextField(L("Filter name", "筛选名称"), text: $draft.name)
                        .labelsHidden().textFieldStyle(.roundedBorder).focused($focusName)
                }
                GridRow {
                    Text(L("Source", "来源")).foregroundStyle(Ink.muted)
                    Picker(L("Source", "来源"), selection: $draft.source) {
                        Text(L("Any app", "所有应用")).tag(String?.none)
                        ForEach(model.sources(including: draft.source), id: \.self) { source in
                            Text(source).tag(Optional(source))
                        }
                    }.labelsHidden().frame(maxWidth: .infinity, alignment: .leading)
                }
                GridRow {
                    Text(L("Type", "类型")).foregroundStyle(Ink.muted)
                    Picker(L("Type", "类型"), selection: $draft.kind) {
                        Text(L("Any type", "所有类型")).tag(Kind?.none)
                        ForEach(Kind.allCases, id: \.self) { kind in
                            Text(kind.title).tag(Optional(kind))
                        }
                    }.labelsHidden().frame(maxWidth: .infinity, alignment: .leading).onChange(of: draft.kind) { _, kind in
                        if kind?.isPicture == false { draft.requiresOCR = false }
                    }
                }
                GridRow {
                    Color.clear.frame(width: 1, height: 1)
                    HStack(spacing: 16) {
                        Toggle(L("Favorites only", "仅收藏"), isOn: $draft.favoritesOnly)
                        Toggle(L("Text in image", "图片含文字"), isOn: $draft.requiresOCR)
                            .disabled(draft.kind?.isPicture == false).opacity(draft.kind?.isPicture == false ? 0.55 : 1)
                    }.toggleStyle(.checkbox)
                }
            }.padding(16).background(Ink.card, in: RoundedRectangle(cornerRadius: 10))
            Text(error ?? L("Items must match all conditions. Saved on this Mac.", "条目须符合所有条件。筛选仅保存在本机。"))
                .foregroundStyle(error == nil ? Ink.muted : Ink.orange).font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isStaticText)
            HStack(spacing: 12) {
                if existing {
                    Button(L("Remove…", "移除…"), role: .destructive) { confirmingRemoval = true }
                        .buttonStyle(.plain).foregroundStyle(Ink.adaptive(0xF18D7E, 0xA62E2A))
                }
                Spacer()
                Button(L("Cancel", "取消")) { model.editingFilter = nil }.keyboardShortcut(.cancelAction)
                Button(L("Save", "保存")) {
                    do { try model.saveFilter(draft) }
                    catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction).buttonStyle(Primary()).disabled(!canSave).opacity(canSave ? 1 : 0.45)
            }
        }.padding(24).frame(width: 440).frame(minHeight: 324, alignment: .leading)
            .foregroundStyle(Ink.text).background(Ink.base).tint(Ink.action)
            .onAppear { focusName = true }
            .onChange(of: draft) { error = nil }
            .alert(L("Remove this filter?", "移除此筛选？"), isPresented: $confirmingRemoval) {
                Button(L("Cancel", "取消"), role: .cancel) {}
                Button(L("Remove", "移除"), role: .destructive) {
                    do { try model.removeFilter(draft) }
                    catch { self.error = error.localizedDescription }
                }
            } message: { Text(L("All history items will be kept.", "所有历史条目都会保留。")) }
    }
}
