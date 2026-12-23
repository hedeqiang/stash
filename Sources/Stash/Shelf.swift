import SwiftUI

struct ShelfLayout {
    static let height: CGFloat = 352
    let width: CGFloat
    let header: CGFloat
    let footer: CGFloat
    let gap: CGFloat
    let card: CGFloat
    var inset: CGFloat { width < 730 ? 12 : 24 }
    var search: CGFloat { width >= 1120 ? 304 : width >= 900 ? 222 : width >= 730 ? 180 : 156 }

    init(_ size: CGSize) {
        width = size.width
        let compact = size.height < Self.height
        header = compact ? 56 : 64
        footer = compact ? 48 : 56
        gap = compact ? 12 : 16
        card = min(216, max(144, size.height - header - footer - gap))
    }
}

struct ScopeBar: View {
    @ObservedObject var model: Browser
    let layout: ShelfLayout
    let showPausedEmptyState: Bool

    let primary: [Filter] = [.all, .captures, .text, .links, .colors, .files]
    var filters: [Filter] { primary + [.recordings, .translations, .favorites, .clipboard, .ocr] }
    var visible: [Filter] {
        if filters.contains(model.filter), !primary.contains(model.filter) {
            return Array(primary.dropLast()) + [model.filter]
        }
        return primary
    }

    // Keep the selected type even when its last item disappears. Fill the
    // remaining space with populated types in the same order as the full menu.
    func compactFilters(limit: Int) -> [Filter] {
        let active = activeType
        guard limit > 1 else { return [active] }
        var choices: [Filter] = active == .all ? [.all] : [.all, active]
        for type in primary.dropFirst() + [.recordings, .translations] {
            guard choices.count < limit else { break }
            if type != active && model.scopedCounts[type, default: 0] > 0 { choices.append(type) }
        }
        return filters.filter { choices.contains($0) }
    }

    private var activeType: Filter {
        filters.contains(model.filter) ? model.filter : .all
    }

    private func typeLabel(_ filter: Filter) -> some View {
        let current = activeType == filter
        return HStack(spacing: 5) {
            if current { Image(systemName: "checkmark").font(Ink.metaFont.bold()) }
            Text(filter.label)
            if current { Text("\(model.scopedCounts[filter, default: 0])").font(Ink.detailFont).monospacedDigit() }
        }.lineLimit(1).padding(.horizontal, 10).frame(height: 32).contentShape(Rectangle())
            .foregroundStyle(current ? Ink.accent : Ink.muted)
            .background(current ? Ink.selected : Color.clear, in: RoundedRectangle(cornerRadius: 8))
    }

    private var typeChoices: some View {
        Picker(L("Filter by type", "按类型筛选"), selection: Binding(get: { activeType }, set: { model.filter = $0 })) {
            ForEach(filters, id: \.self) { filter in
                Text(filter.label + " · \(model.scopedCounts[filter, default: 0])").tag(filter)
            }
        }.pickerStyle(.inline).labelsHidden()
    }

    private var chevron: some View {
        Image(systemName: "chevron.down").font(Ink.metaFont.weight(.semibold)).foregroundStyle(Ink.muted)
    }

    private func filterStrip(_ choices: [Filter]) -> some View {
        HStack(spacing: 0) {
            ForEach(choices, id: \.self) { filter in
                Button { model.filter = filter } label: { typeLabel(filter) }
                    .buttonStyle(HoverButton(radius: 8)).stashSelection(activeType == filter)
                    .accessibilityLabel(filter.label + ", \(model.scopedCounts[filter, default: 0])")
            }
            Menu { typeChoices } label: {
                HStack(spacing: 4) {
                    if choices.isEmpty { typeLabel(activeType) }
                    chevron.frame(width: 28, height: 32)
                }
            }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .accessibilityLabel(L("All types", "全部类型")).accessibilityValue(activeType.label)
                .help(L("All types", "全部类型"))
        }.fixedSize().accessibilityElement(children: .contain).accessibilityLabel(L("Filter by type", "按类型筛选"))
    }

    private var scopeName: String {
        model.boards.first { $0.id == model.pinboard }.map(model.boardLabel) ?? L("Inbox", "收件箱")
    }

    @ViewBuilder private var boardChoices: some View {
        Picker(L("Pinboards", "固定板"), selection: $model.pinboard) {
            Text(L("Inbox", "收件箱")).tag(nil as UUID?)
            ForEach(model.boards) { board in Text(model.boardLabel(board)).tag(Optional(board.id)) }
        }.pickerStyle(.inline).labelsHidden()
        Divider()
        Button(L("New pinboard…", "新建固定板…")) { model.startBoard(inLibrary: false) }
        if !model.boards.isEmpty {
            Menu(L("Edit pinboard…", "编辑固定板…")) {
                ForEach(model.boards) { board in
                    Button(model.boardLabel(board)) { model.startBoard(board, inLibrary: false) }
                }
            }
        }
    }

    private func scopeMenu(combined: Bool) -> some View {
        Menu {
            if combined { typeChoices; Divider() }
            boardChoices
        } label: {
            HStack(spacing: 6) {
                Image(systemName: model.pinboard == nil ? "tray" : "pin")
                Text(scopeName).truncationMode(.middle).frame(maxWidth: combined ? 88 : 132).help(scopeName)
                if combined {
                    Text(activeType.label + " \(model.scopedCounts[activeType, default: 0])")
                        .foregroundStyle(Ink.accent).fixedSize()
                }
                chevron
            }.lineLimit(1).frame(height: 32)
        }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help(scopeName).accessibilityLabel(combined ? scopeName + ", " + activeType.label : scopeName)
    }

    private var clearTitle: String {
        L("Clear queue (\(model.queue.count) items)", "清空队列（\(model.queue.count) 项）")
    }

    private func clearQueue() {
        model.queue.removeAll()
        model.queuing = false
    }

    private func queueToggle(compact: Bool) -> some View {
        let active = model.queuing
        let title = active ? L("Finish editing the queue", "完成队列编辑") : L("Edit paste queue", "编辑粘贴队列")
        return Button {
            model.queuing.toggle()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: active ? "checkmark" : "list.number")
                if !compact { Text(active ? L("Done", "完成") : L("Queue", "队列")) }
                if active || !model.queue.isEmpty { Text("\(model.queue.count)").monospacedDigit() }
            }.padding(.horizontal, 8).frame(height: 32).contentShape(Rectangle())
                .foregroundStyle(active ? Ink.onAccent : Ink.text)
                .background(active ? Ink.accent : .clear, in: RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(HoverButton(radius: 8)).fixedSize().help(title)
            .accessibilityLabel(title + L(", \(model.queue.count) queued", "，队列中有 \(model.queue.count) 项"))
            .accessibilityAddTraits(.isToggle).accessibilityValue(model.queuing ? L("On", "开") : L("Off", "关"))
    }

    private var moreMenu: some View {
        Menu {
            Button(Action.library.label) { model.launch(.library) }
            Button(Action.settings.label) { model.launch(.settings) }
            Divider()
            if let item = model.selected {
                Menu(L("Pin selected item", "固定所选条目")) { PinboardChoices(model: model, item: item, inLibrary: false) }
            }
            if !model.queue.isEmpty { Button(clearTitle, action: clearQueue) }
            if model.historyPaused { Button(L("Resume clipboard history", "继续记录剪贴板"), action: model.resumeHistory) }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 16, weight: .medium)).frame(width: 32, height: 32)
        }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel(L("More", "更多")).help(L("More · Settings", "更多 · 设置"))
    }

    var body: some View {
        let wide = layout.width >= 900
        let narrow = layout.width < 730
        return HStack(spacing: narrow ? 6 : 12) {
            if wide { StashBadge(size: 28, label: "Stash") }
            SearchBar(model: model).frame(maxWidth: layout.search)
            scopeMenu(combined: narrow)
            if !narrow {
                Ink.line.frame(width: 1, height: 20).accessibilityHidden(true)
                ViewThatFits(in: .horizontal) {
                    if layout.width >= 1120 { filterStrip(visible) }
                    if wide {
                        filterStrip(compactFilters(limit: 4))
                        filterStrip(compactFilters(limit: 2))
                    }
                    filterStrip([])
                }.frame(maxWidth: .infinity, alignment: .leading)
            } else { Spacer(minLength: 0) }
            if model.historyPaused && !showPausedEmptyState {
                Button(action: model.resumeHistory) {
                    HStack(spacing: 4) {
                        Image(systemName: "pause.circle")
                        if layout.width >= 820 { Text(L("History paused", "记录已暂停")) }
                    }.fixedSize().padding(.horizontal, 6).frame(minWidth: 28, minHeight: 32)
                        .foregroundStyle(Ink.warning)
                }.buttonStyle(HoverButton())
                    .help(L("Resume clipboard history", "继续记录剪贴板"))
                    .accessibilityLabel(L("History paused. Resume clipboard history", "记录已暂停。继续记录剪贴板"))
            }
            queueToggle(compact: narrow)
            if wide {
                Symbol("square.grid.2x2", Action.library.label, size: 32, shortcut: model.shortcutLabel(.library)) {
                    model.launch(.library)
                }
            }
            moreMenu
        }.font(Ink.controlFont)
    }
}

struct Shelf: View {
    @ObservedObject var model: Browser
    @Local private var overShelf = false
    @Local private var overBoard = false
    @Local private var dropping = false
    private var showPausedEmptyState: Bool {
        model.historyPaused && model.items.isEmpty && model.query.isEmpty && model.filter == .all && model.pinboard == nil
    }

    private var dropTargets: some View {
        HStack(spacing: 12) {
            Text(L("Drop on a pinboard", "拖到固定板")).foregroundStyle(Ink.muted)
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    BoardChip(model: model, board: nil) { overBoard = $0 }
                    ForEach(model.boards) { board in
                        BoardChip(model: model, board: board) { overBoard = $0 }
                    }
                }
            }.scrollIndicators(.hidden)
        }.font(Ink.controlFont)
    }

    private func hintCapture(_ shortcut: String) -> some View {
        HStack(spacing: 6) {
            KeyCap(shortcut)
            Text(Action.region.label).font(Ink.detailFont).foregroundStyle(Ink.muted)
        }
    }

    @ViewBuilder private func cards(_ layout: ShelfLayout) -> some View {
        if model.items.isEmpty {
            let emptyBoard = model.query.isEmpty && model.filter == .all && model.pinboard != nil
            let empty = model.query.isEmpty && model.filter == .all && model.pinboard == nil
            ContentUnavailableView {
                if showPausedEmptyState {
                    Label(L("Clipboard history is paused", "剪贴板记录已暂停"), systemImage: "pause.circle")
                } else if emptyBoard {
                    Label(L("Nothing on this pinboard yet", "这个固定板还是空的"), systemImage: "pin")
                } else {
                    Label(empty ? L("Your Shelf is empty", "Shelf 还是空的") : L("No matches", "未找到结果"),
                          systemImage: empty ? "square.stack" : "magnifyingglass")
                }
            } description: {
                Text(showPausedEmptyState ? L("Screenshots still appear here. Only new copies will be saved after you resume.",
                                               "截图仍会保存在这里。恢复后只记录新复制的内容。")
                     : emptyBoard ? L("Drag cards here, or use Pinboards in a card’s menu.", "把卡片拖到这里，或在卡片菜单的“固定板”中添加。")
                     : empty ? L("Copy something or take a screenshot.", "复制内容或截取屏幕后会显示在这里。")
                     : model.query.isEmpty ? L("Try another filter or pinboard.", "试试其他筛选条件或固定板。")
                     : L("Try a different search.", "试试其他关键词。"))
                    .foregroundStyle(Ink.muted)
            } actions: {
                if showPausedEmptyState {
                    Button(L("Resume clipboard history", "继续记录剪贴板"), action: model.resumeHistory)
                        .buttonStyle(Primary())
                } else if !model.query.isEmpty {
                    Button(L("Clear search", "清除搜索")) { model.query = "" }
                        .buttonStyle(.plain).foregroundStyle(Ink.accent)
                } else if emptyBoard {
                    Button(L("Show Inbox", "显示收件箱")) { model.pinboard = nil }
                        .buttonStyle(.plain).foregroundStyle(Ink.accent)
                } else if empty, let key = model.shortcutLabel(.region) {
                    hintCapture(key)
                } else if !empty {
                    Button(L("Show all", "显示全部")) { model.filter = .all }
                        .buttonStyle(.plain).foregroundStyle(Ink.accent)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 12) {
                        ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                            Card(model: model, item: item, index: index).frame(width: 204, height: layout.card).id(item.id)
                        }
                        if model.hasMore { Button(L("More", "更多")) { model.more() } }
                    }.padding(.bottom, layout.gap).id("shelfStart")
                }.scrollIndicators(.visible).onChange(of: model.scrollTarget) { old, target in
                    if old.page != target.page { proxy.scrollTo("shelfStart", anchor: .leading) }
                    else if let id = target.selection { proxy.scrollTo(id) }
                }
            }
        }
    }

    var body: some View {
        GeometryReader { area in
            let layout = ShelfLayout(area.size)
            VStack(spacing: 0) {
                // Keep the text field mounted while the drag destinations replace the toolbar.
                ScopeBar(model: model, layout: layout, showPausedEmptyState: showPausedEmptyState)
                    .opacity(dropping ? 0 : 1).allowsHitTesting(!dropping).accessibilityHidden(dropping)
                    .overlay { if dropping { dropTargets } }
                    .frame(height: layout.header)
                if area.size.height < layout.header + layout.footer + layout.card + layout.gap {
                    ScrollView { cards(layout).frame(height: layout.card + layout.gap) }
                } else {
                    cards(layout).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                TransferBar(model: model).frame(height: layout.footer)
                    .overlay(alignment: .top) { Ink.line.frame(height: 1) }
            }.padding(.horizontal, layout.inset)
        }
        .font(Ink.bodyFont).foregroundStyle(Ink.text).background(Ink.base).tint(Ink.accent)
        .onDrop(of: [Browser.dragType], isTargeted: $overShelf) { _ in false }
        .task(id: overShelf || overBoard) {
            if overShelf || overBoard { dropping = true }
            else if dropping {
                // A child drop target briefly takes ownership from the parent.
                try? await Task.sleep(for: .milliseconds(100))
                if !Task.isCancelled { dropping = false }
            }
        }
        .sheet(item: model.boardEditor(inLibrary: false)) { board in BoardEdit(model: model, board: board) }
    }
}

private struct TransferBar: View {
    @ObservedObject var model: Browser
    @Local private var queueHead: (id: UUID, label: String)?

    private func hint(_ key: String, _ name: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                KeyCap(key)
                Text(name).foregroundStyle(Ink.muted)
            }.frame(minHeight: 28).contentShape(Rectangle())
        }.buttonStyle(.plain).fixedSize()
    }

    @ViewBuilder private func contextualAction(_ item: Entry) -> some View {
        if item.kind.isPicture {
            hint("⌘E", L("Annotate", "标注")) { model.act(.edit, item) }
        } else if item.kind == .link {
            WebPreviewButton(item: item, previews: model.store.linkPreviews, inShelf: true).buttonStyle(.plain)
        } else {
            hint("⌘D", item.favorite ? L("Unfavorite", "取消收藏") : L("Favorite", "收藏")) {
                model.modify(item) { $0.favorite.toggle() }
            }
        }
    }

    private var pasteLabel: String? {
        if model.queueHeadDeleted { return nil }
        if let id = model.queue.first {
            guard let queueHead, queueHead.id == id else { return nil }
            return L("First · ", "队首 · ") + queueHead.label
        }
        return model.selected.map { $0.kindLabel + " · " + $0.source }
    }

    var body: some View {
        HStack(spacing: 12) {
            if model.queuing && model.queue.isEmpty {
                Text(L("Click cards in paste order", "按粘贴顺序点选卡片")).lineLimit(1).foregroundStyle(Ink.accent)
            } else if let item = model.selected {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) {
                        let key = model.searchFocused ? L("↓ then Space", "↓ 再按空格") : L("Space", "空格")
                        hint(key, L("Preview", "预览")) { model.act(.preview, item) }
                        contextualAction(item)
                    }.fixedSize()
                    contextualAction(item)
                    Color.clear.frame(width: 0)
                }
            }
            Spacer(minLength: 0)
            if model.selected != nil || !model.queue.isEmpty {
                if model.transfer == .copy && !model.queueHeadDeleted {
                    Button(L("Enable paste…", "启用粘贴…"), action: model.enablePaste)
                        .buttonStyle(.plain).fixedSize().foregroundStyle(Ink.link)
                        .help(L("Open Accessibility settings to paste back into other apps.", "打开辅助功能设置，以便直接粘贴回原应用。"))
                }
                if let pasteLabel {
                    Text(pasteLabel).foregroundStyle(Ink.muted).lineLimit(1)
                        .truncationMode(.middle).frame(maxWidth: 210, alignment: .trailing)
                        .help(pasteLabel).layoutPriority(1)
                }
                Button { model.performDefault() } label: {
                    HStack(spacing: 8) {
                        Text(model.transfer.title(queued: !model.queue.isEmpty, deleted: model.queueHeadDeleted))
                        Image(systemName: "return").font(Ink.metaFont.weight(.semibold))
                    }.fixedSize()
                }.buttonStyle(Primary()).fixedSize().layoutPriority(2)
                    .help(model.queueHeadDeleted ? model.transfer.title(deleted: true)
                          : "⌥↵ " + model.transfer.plain + "   ⌘1–9 " + model.transfer.quick)
            }
        }.font(Ink.detailFont)
            .task(id: model.queue.first) {
                guard !model.queue.isEmpty, let next = model.next else { queueHead = nil; return }
                queueHead = (next.id, next.kindLabel + " · " + next.source)
                if let pasteLabel { AccessibilityNotification.Announcement(pasteLabel).post() }
            }
    }
}
