import SwiftUI

struct Library: View {
    @ObservedObject var model: Browser
    @AppStorage("grid") var grid = true
    @AppStorage("retention") var daysKept = 30
    @Local private var usage = ""
    let primary: [Filter] = [.all, .captures, .clipboard, .recordings, .translations, .favorites]

    var body: some View {
        GeometryReader { area in
            let compact = area.size.width < 1140
            HStack(spacing: 0) {
                sidebar.frame(width: compact ? 188 : 224)
                Ink.line.frame(width: 1)
                VStack(spacing: 0) {
                    header
                    Ink.line.frame(height: 1)
                    content
                }.background(Ink.center)
                Ink.line.frame(width: 1)
                Group {
                    if model.multi.count > 1, case let chosen = model.chosenItems, chosen.count > 1 {
                        SelectionDetail(model: model, items: chosen)
                    } else if let selected = model.selected {
                        Detail(model: model, item: selected)
                    } else if case .smart(let rule) = model.filter, model.items.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: "line.3.horizontal.decrease.circle").font(.title).foregroundStyle(Ink.muted)
                            Text(rule.name).font(.headline).lineLimit(3)
                            Text(rule.summary).foregroundStyle(Ink.muted).font(.callout).lineLimit(4)
                            Button(L("Edit filter…", "编辑筛选…")) { model.editingFilter = rule }
                        }.multilineTextAlignment(.center).padding(22)
                    } else {
                        ContentUnavailableView(L("Select an item", "选择条目"), systemImage: "square.stack")
                    }
                }.frame(width: compact ? 274 : 300)
            }
        }.frame(minWidth: 920, minHeight: 530).font(.system(size: 13))
            .background(Ink.base).foregroundStyle(Ink.text)
            .sheet(item: $model.editingFilter) { draft in SmartFilterEditor(model: model, draft: draft) }
            .sheet(item: model.boardEditor(inLibrary: true)) { board in BoardEdit(model: model, board: board) }
    }

    func name(_ filter: Filter) -> String {
        switch filter {
        case .all: L("All items", "所有条目")
        case .ocr: L("Has text in image", "图片含文字")
        case .source(let source): L("From ", "来自 ") + source
        case .board(let id): model.boards.first(where: { $0.id == id })?.name ?? filter.label
        default: filter.label
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                Text(name(model.filter)).font(.system(size: 18, weight: .bold)).lineLimit(1)
                    .help(name(model.filter))
                if case .smart(let rule) = model.filter {
                    Symbol("slider.horizontal.3", L("Edit filter", "编辑筛选")) { model.editingFilter = rule }
                }
            }
            let count = model.counts[model.filter, default: 0]
            let total = "\(count)" + L(count == 1 ? " item" : " items", " 项")
            let matches = "\(model.items.count)" + (model.hasMore ? "+" : "")
            ViewThatFits(in: .horizontal) {
                Text(model.query.isEmpty ? total : matches).fixedSize()
                Text(model.query.isEmpty ? String(count) : matches).fixedSize()
            }.foregroundStyle(Ink.muted)
            Spacer(minLength: 0)
            SearchBar(model: model, inLibrary: true)
            HStack(spacing: 2) {
                ForEach([true, false], id: \.self) { mode in
                    Button { grid = mode } label: {
                        Image(systemName: mode ? "square.grid.2x2" : "list.bullet")
                            .foregroundStyle(mode == grid ? Ink.text : Ink.muted)
                            .frame(width: 26, height: 24).contentShape(Rectangle())
                            .background(mode == grid ? Ink.selected : .clear, in: RoundedRectangle(cornerRadius: 5))
                    }.buttonStyle(HoverButton()).accessibilityLabel(mode ? L("Grid", "网格") : L("List", "列表"))
                        .help(mode ? L("Grid", "网格") : L("List", "列表"))
                        .stashSelection(mode == grid)
                }
            }.padding(4).background(Ink.card, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Ink.line))
        }.padding(.horizontal, 16).frame(height: 65)
    }

    var sidebar: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        section(L("Library", "资料库")).padding(.bottom, 5)
                        ForEach(primary, id: \.self) { filter in
                            if filter != .translations || model.counts[filter, default: 0] > 0 || model.filter == filter { tab(filter) }
                        }
                        HStack {
                            section(L("Pinboards", "固定板"))
                            Spacer()
                            Symbol("plus", L("New pinboard", "新建固定板")) { model.startBoard(inLibrary: true) }
                        }.padding(.top, 6)
                        ForEach(model.boards) { board in BoardChip(model: model, board: board, inLibrary: true).id(Filter.board(board.id)) }
                        HStack {
                            section(L("Smart filters", "智能筛选"))
                            Spacer()
                            Symbol("plus", L("New smart filter", "新建智能筛选")) { model.startFilter() }
                                .keyboardShortcut("n", modifiers: [.command, .option])
                        }.padding(.top, 6)
                        ForEach(model.savedFilters) { rule in
                            tab(.smart(rule)).help(rule.summary).contextMenu {
                                Button(L("Edit filter…", "编辑筛选…")) { model.editingFilter = rule }
                            }
                        }
                        tab(.links)
                        tab(.ocr)
                    }.padding(.vertical, Self.fade)
                }
                // Rows fade out under the window's edge and the storage card instead of being cut in half.
                .mask {
                    VStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: Self.fade)
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: Self.fade)
                    }
                }
                .task(id: model.filter) {
                    await Task.yield()
                    if !Task.isCancelled { proxy.scrollTo(model.filter) }
                }
            }
            Button { model.launch(.settings) } label: {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        if daysKept == 0 {
                            Text(L("Keep forever", "永久保留"))
                        } else {
                            let period = "\(daysKept)" + L(daysKept == 1 ? " day" : " days", " 天")
                            ViewThatFits(in: .horizontal) {
                                Text(L("History kept for ", "历史保留 ") + period).fixedSize()
                                Text(L("Keep for ", "保留 ") + period).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "gearshape")
                    }
                    if !usage.isEmpty {
                        Text(usage + L(" on this Mac", " · 本机存储")).foregroundStyle(Ink.muted)
                    }
                }.font(.system(size: 12)).padding(12).background(Ink.card, in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Ink.line))
            }.buttonStyle(.plain).help(Action.settings.label)
                .task(id: model.counts[.all]) { usage = await Preferences.storage(at: model.store.root) }
        }.padding(.horizontal, 12).padding(.top, 64 - Self.fade).padding(.bottom, 16)
    }
    private static let fade: CGFloat = 12
    func section(_ title: String) -> some View {
        Text(title.uppercased()).font(.system(size: 11, weight: .semibold)).tracking(0.8).foregroundStyle(Ink.muted).padding(.leading, 10)
    }
    func tab(_ filter: Filter) -> some View {
        Button { model.filter = filter } label: {
            HStack {
                Text(name(filter)).lineLimit(1).help(name(filter))
                Spacer(minLength: 2)
                Text("\(model.counts[filter, default: 0])").foregroundStyle(Ink.muted).font(.system(size: 12)).fixedSize()
            }.padding(.trailing, 10).padding(.leading, 28).frame(height: 32).contentShape(Rectangle())
                .background(model.filter == filter ? Ink.selected : .clear, in: RoundedRectangle(cornerRadius: 7))
        }.buttonStyle(HoverButton()).stashSelection(model.filter == filter).id(filter)
    }

    static func dayName(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return L("Today", "今天") }
        if Calendar.current.isDateInYesterday(date) { return L("Yesterday", "昨天") }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    private static let cellWidth: CGFloat = 169
    private static let cellGap: CGFloat = 14

    static func columns(for width: CGFloat) -> Int {
        max(1, Int((width + cellGap) / (cellWidth + cellGap)))
    }

    struct Day: Identifiable {
        let id: Date
        let items: ArraySlice<Entry>
    }

    // History returns newest first. Find the next boundary once per local
    // day, including the 23- and 25-hour days around daylight saving time.
    static func sections(_ items: [Entry], calendar: Calendar = .current) -> [Day] {
        var result = [Day]()
        var start = items.startIndex
        while start < items.endIndex {
            let day = calendar.startOfDay(for: items[start].date)
            var end = start + 1
            while end < items.endIndex && items[end].date >= day { end += 1 }
            result.append(Day(id: day, items: items[start..<end]))
            start = end
        }
        return result
    }

    var content: some View {
        let days = Self.sections(model.items)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(days) { day in
                        Text(Self.dayName(day.id)).foregroundStyle(Ink.muted).font(.system(size: 12, weight: .medium))
                        LazyVGrid(columns: grid ? [GridItem(.adaptive(minimum: Self.cellWidth), spacing: Self.cellGap)] : [GridItem(.flexible())], spacing: 14) {
                            ForEach(day.items) { entry in
                                if grid { Card(model: model, item: entry).frame(height: 170).id(entry.id) }
                                else { row(entry).id(entry.id) }
                            }
                        }
                    }
                    if model.hasMore { Button(L("Show more", "显示更多")) { model.more() } }
                }
                .onGeometryChange(for: Int.self) { geometry in
                    grid ? Self.columns(for: geometry.size.width) : 1
                } action: { count in model.libraryColumns = count }
                .padding(22).id("libraryTop")
            }.overlay { if model.items.isEmpty { LibraryEmpty(model: model, title: name(model.filter)) } }
                .onChange(of: model.scrollTarget) { old, target in
                    if old.page != target.page { proxy.scrollTo("libraryTop", anchor: .top) }
                    else if let id = target.selection { proxy.scrollTo(id) }
                }
        }
    }
    func row(_ entry: Entry) -> some View {
        let selected = model.selection == entry.id || model.multi.contains(entry.id)
        return HStack {
            Group {
                if entry.kind.isPicture || entry.kind == .recording {
                    EntryPreview(item: entry, store: model.store, compact: true)
                } else if entry.kind == .link {
                    WebPreview(item: entry, layout: .thumbnail, previews: model.store.linkPreviews)
                } else if entry.kind == .color {
                    EntryPreview(item: entry, store: model.store).color
                } else {
                    let icon = [Kind.code: "chevron.left.forwardslash.chevron.right", .translation: "character.bubble", .file: "doc.fill"]
                    Image(systemName: icon[entry.kind] ?? "text.alignleft").font(.title3)
                        .foregroundStyle(entry.kind.tint).frame(maxWidth: .infinity, maxHeight: .infinity).background(Ink.fill)
                }
            }.frame(width: 60, height: 44).clipShape(RoundedRectangle(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 4) {
                Group {
                    if entry.kind == .link { WebTitle(item: entry, previews: model.store.linkPreviews) }
                    else { Text(entry.displayTitle).help(entry.displayTitle) }
                }.lineLimit(entry.kind == .link ? 2 : 1).fontWeight(.medium).truncationMode(entry.kind == .file ? .middle : .tail)
                HStack(spacing: 0) {
                    Text(entry.kindLabel).foregroundStyle(entry.kind.tint).fixedSize()
                    Text(" · " + (entry.webURL?.host ?? entry.source)).foregroundStyle(Ink.muted).lineLimit(1).truncationMode(.middle)
                }.font(.system(size: 12))
            }
            Spacer(minLength: 12)
            if selected, model.multi.count > 1 { MultiCheck() }
            if entry.favorite { Image(systemName: "star.fill").foregroundStyle(Ink.favorite) }
            Text(entry.date, style: .time).monospacedDigit().foregroundStyle(Ink.muted).fixedSize()
        }.padding(8)
            .modifier(ItemSurface(selected: selected, radius: 9))
            .onTapGesture(count: 2) { model.activate(entry, inLibrary: true) }
            .simultaneousGesture(TapGesture().onEnded { model.chooseInLibrary(entry) })
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton).stashSelection(selected)
            .accessibilityAction { model.chooseInLibrary(entry) }
            .entryDrag(entry, model: model).contextMenu { ItemMenu(model: model, item: entry) }
    }
}

/// The Library's empty center: a search, a pinboard, a type or the whole history.
struct LibraryEmpty: View {
    @ObservedObject var model: Browser
    let title: String

    var body: some View {
        ContentUnavailableView {
            if !model.query.isEmpty {
                Label(L("No matches", "未找到结果"), systemImage: "magnifyingglass")
            } else if case .board = model.filter {
                Label(L("Nothing on this pinboard yet", "这个固定板还是空的"), systemImage: "pin")
            } else if model.filter == .all {
                Label(L("Your Library is empty", "资料库还是空的"), systemImage: "tray")
            } else {
                Label(L("Nothing in ", "暂无") + title, systemImage: "line.3.horizontal.decrease.circle")
            }
        } description: {
            Group {
                if !model.query.isEmpty {
                    Text(L("Try a different search or filter.", "试试其他关键词或筛选条件。"))
                } else if case .board = model.filter {
                    Text(L("Captures and copies you add to this board show up here.", "添加到这个固定板的截图和复制内容会显示在这里。"))
                } else if model.filter == .all {
                    Text(L("Copy something or take a screenshot.", "复制内容或截取屏幕后会显示在这里。"))
                } else {
                    Text(L("Nothing matches this filter yet.", "目前没有符合此筛选的条目。"))
                }
            }.foregroundStyle(Ink.muted)
        } actions: {
            if !model.query.isEmpty {
                Button(L("Clear search", "清除搜索")) { model.query = "" }
                    .buttonStyle(.plain).foregroundStyle(Ink.orange)
            } else if case .smart(let rule) = model.filter {
                Button(L("Edit filter…", "编辑筛选…")) { model.editingFilter = rule }
                    .buttonStyle(.plain).foregroundStyle(Ink.orange)
            } else if model.filter != .all {
                Button(L("Show all items", "显示所有条目")) { model.filter = .all }
                    .buttonStyle(.plain).foregroundStyle(Ink.orange)
            }
        }
    }
}

/// The inspector for several selected items. Batch commands act on all of them.
struct SelectionDetail: View {
    @ObservedObject var model: Browser
    let items: [Entry]

    /// Kinds in a stable order with how many of each were selected.
    static func summary(_ items: [Entry]) -> [(title: String, count: Int)] {
        Kind.allCases.compactMap { kind in
            let count = items.filter { $0.kind == kind }.count
            return count == 0 ? nil : (kind.title, count)
        }
    }

    private var title: String { L("\(items.count) items selected", "已选择 \(items.count) 项") }

    private var previews: some View {
        let shown = Array(items.prefix(4))
        let extra = items.count - shown.count
        return LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, entry in
                EntryPreview(item: entry, store: model.store, compact: true).frame(height: 81)
                    .overlay {
                        if extra > 0 && index == shown.count - 1 {
                            Text("+\(extra)").font(.system(size: 17, weight: .bold)).foregroundStyle(.white)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
            }
        }.accessibilityHidden(true)
    }

    var body: some View {
        let favorites = items.allSatisfy(\.favorite)
        VStack(alignment: .leading, spacing: 14) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    previews
                    Text(title).font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    Grid(alignment: .leading, horizontalSpacing: 25, verticalSpacing: 8) {
                        ForEach(Self.summary(items), id: \.title) { row in
                            GridRow {
                                Text(row.title).foregroundStyle(Ink.muted).frame(minWidth: 70, alignment: .leading)
                                Text("\(row.count)").monospacedDigit()
                            }
                        }
                    }.font(.system(size: 12))
                    Text(L("Return queues them on the Shelf in this order. Paste them one by one with Paste next.",
                           "按回车会按此顺序加入 Shelf 的粘贴队列，再用“粘贴队首”逐条粘贴。"))
                        .font(.system(size: 12)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 0) {
                Symbol(favorites ? "star.fill" : "star",
                       favorites ? L("Remove all from Favorites", "全部取消收藏") : L("Add all to Favorites", "全部收藏"),
                       tint: favorites ? Ink.favorite : nil, size: 32, shortcut: "⌘D") { model.toggleFavorite(items) }
                Spacer(minLength: 0)
                Menu { PinboardChoices(model: model, items: items) } label: { Image(systemName: "pin") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 32, height: 32)
                    .accessibilityLabel(L("Add all to pinboard", "全部加入固定板")).help(L("Add all to pinboard", "全部加入固定板"))
                Spacer(minLength: 0)
                Symbol("xmark.circle", L("Clear selection", "取消多选"), size: 32, shortcut: "Esc") { model.collapseSelection() }
                Spacer(minLength: 0)
                Symbol("trash", L("Delete \(items.count) items…", "删除 \(items.count) 项…"), tint: Ink.destructive,
                       size: 32, shortcut: "⌘⌫") { if let first = items.first { model.act(.delete, first) } }
            }.padding(3).background(Ink.card, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Ink.line))
                .accessibilityElement(children: .contain).accessibilityLabel(L("Selection actions", "所选条目操作"))
            Button(action: model.queueSelection) {
                Text(L("Queue \(items.count) for pasting", "加入粘贴队列（\(items.count) 项）") + "  ↩").frame(maxWidth: .infinity)
            }.buttonStyle(Primary(height: 34))
        }.padding(20)
    }
}

struct Detail: View {
    @ObservedObject var model: Browser
    let item: Entry

    static func pasted(_ count: Int) -> String {
        switch count {
        case 0: L("Never", "从未")
        case 1: L("Once", "1 次")
        default: "\(count)" + L(" times", " 次")
        }
    }

    /// The text block under the details, labeled by what the item holds.
    static func content(_ item: Entry) -> [(title: String, text: String, mono: Bool)] {
        let limit = 4000
        func clip(_ text: String) -> String { text.count > limit ? String(text.prefix(limit)) + "…" : text }
        switch item.kind {
        case .text, .rich: return [(L("Full text", "全文"), clip(item.text), false)]
        case .code: return [(L("Snippet", "代码片段"), clip(item.text), true)]
        case .file:
            let many = item.text.contains(where: \.isNewline)
            return [(many ? L("Paths", "路径") : L("Path", "路径"), clip(item.text), true)]
        case .color:
            guard let formats = colorFormats(item.text) else { return [] }
            return [(L("Formats", "格式"), formats, true)]
        case .translation:
            return [(L("Original", "原文"), clip(item.original), false), (L("Translation", "译文"), clip(item.text), false)]
                .filter { !$0.1.isEmpty }
        case .screenshot, .image:
            return item.ocr.isEmpty ? [] : [(L("Text found in image", "识别出的文字"), clip(item.ocr), false)]
        case .link, .recording: return []
        }
    }

    static func colorFormats(_ hex: String) -> String? {
        guard let c = ClipboardColor(hex: hex) else { return nil }
        let r = Double(c.red) / 255, g = Double(c.green) / 255, b = Double(c.blue) / 255
        let high = max(r, g, b), low = min(r, g, b), lightness = (high + low) / 2
        var hue = 0.0, saturation = 0.0
        if high > low {
            let delta = high - low
            saturation = delta / (1 - abs(2 * lightness - 1))
            switch high {
            case r: hue = 60 * ((g - b) / delta).truncatingRemainder(dividingBy: 6)
            case g: hue = 60 * ((b - r) / delta + 2)
            default: hue = 60 * ((r - g) / delta + 4)
            }
            if hue < 0 { hue += 360 }
        }
        let alpha = c.alpha == 255 ? "" : String(format: " · %d%%", Int((Double(c.alpha) / 255 * 100).rounded()))
        return hex.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            + "\nrgb(\(c.red), \(c.green), \(c.blue))"
            + "\nhsl(\(Int(hue.rounded()) % 360), \(Int((saturation * 100).rounded()))%, \(Int((lightness * 100).rounded()))%)" + alpha
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Button { model.act(.preview, item) } label: {
                        if item.kind == .link {
                            WebPreview(item: item, layout: .grid, previews: model.store.linkPreviews)
                                .frame(height: 144).clipShape(RoundedRectangle(cornerRadius: 9))
                        } else {
                            EntryPreview(item: item, store: model.store, compact: true).frame(height: 168)
                        }
                    }.buttonStyle(.plain).accessibilityLabel(Action.preview.label).help(Symbol.help(Action.preview.label, "Space"))
                    if item.kind == .link {
                        WebDescription(item: item, previews: model.store.linkPreviews)
                        WebActions(item: item, previews: model.store.linkPreviews, inline: true)
                        Text(item.previewAddress).font(.system(size: 12)).lineLimit(4).truncationMode(.middle).textSelection(.enabled)
                    } else {
                        // Text and code repeat in full below. Keep the title to a glance there.
                        let repeated = Self.content(item).contains { $0.text.hasPrefix(item.displayTitle.prefix(40)) }
                        Text(item.displayTitle).font(.system(size: 15, weight: .semibold)).lineLimit(repeated ? 1 : 3)
                            .textSelection(.enabled)
                    }
                    Grid(alignment: .leading, horizontalSpacing: 25, verticalSpacing: 8) {
                        line(L("Type", "类型"), item.kindLabel)
                        line(L("Source", "来源"), item.source)
                        if item.kind != .link, !item.subtitle.isEmpty { line(L("Details", "详情"), item.subtitle) }
                        line(L("Added", "添加时间"), Library.dayName(item.date) + ", " + item.date.formatted(date: .omitted, time: .shortened))
                        line(model.transfer == .paste ? L("Pasted", "粘贴次数") : L("Copied", "复制次数"), Self.pasted(item.pastes))
                    }.font(.system(size: 12))
                    boards
                    ForEach(Array(Self.content(item).enumerated()), id: \.offset) { _, block in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(block.title.uppercased()).font(.system(size: 11, weight: .semibold)).tracking(0.6).foregroundStyle(Ink.muted)
                                .accessibilityAddTraits(.isHeader)
                            Text(block.text).font(block.mono ? .system(size: 12, design: .monospaced) : .system(size: 12))
                                .lineSpacing(3).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }.padding(11).frame(maxWidth: .infinity, alignment: .leading)
                            .background(Ink.card, in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Ink.line))
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            toolbar
            Button { model.act(.paste, item) } label: {
                Text(model.transfer.title() + "  ↩").frame(maxWidth: .infinity)
            }.buttonStyle(Primary(height: 34))
        }.padding(20)
    }

    @ViewBuilder private var boards: some View {
        let chosen = model.boards.filter { item.boards.contains($0.id) }
        if chosen.isEmpty {
            Text(L("Not on a pinboard", "未加入固定板")).font(.system(size: 12)).foregroundStyle(Ink.muted)
        } else {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(chosen) { board in
                        Button { model.filter = .board(board.id) } label: {
                            HStack(spacing: 6) {
                                Circle().fill(Ink.dots[board.color % Ink.dots.count]).frame(width: 7)
                                Text(board.name).lineLimit(1).frame(maxWidth: 177)
                            }.font(.system(size: 12)).padding(.horizontal, 10).frame(height: 26)
                                .background(Ink.card, in: Capsule()).overlay(Capsule().strokeBorder(Ink.line))
                        }.buttonStyle(.plain).help(board.name)
                            .accessibilityLabel(L("Show pinboard ", "显示固定板 ") + board.name)
                    }
                }.padding(1) // The scroll view clips the outer capsule strokes otherwise.
            }.scrollIndicators(.hidden)
        }
    }

    private var toolbar: some View {
        let favoriteLabel = item.favorite ? L("Remove from Favorites", "取消收藏") : L("Add to Favorites", "加入收藏")
        return HStack(spacing: 0) {
            Symbol("square.on.square", L("Copy", "复制"), size: 32, shortcut: "⌘C") { model.act(.copy, item) }
            if item.kind.isPicture {
                Spacer(minLength: 0)
                Symbol(Action.edit.icon, Action.edit.label, size: 32, shortcut: "⌘E") { model.act(.edit, item) }
            }
            if item.kind != .recording && item.kind != .file {
                Spacer(minLength: 0)
                Symbol("character.bubble", L("Translate", "翻译"), size: 32) { model.act(.translate, item) }
            }
            Spacer(minLength: 0)
            Symbol(item.favorite ? "star.fill" : "star", favoriteLabel, tint: item.favorite ? Ink.favorite : nil,
                   size: 32, shortcut: "⌘D") { model.modify(item) { $0.favorite.toggle() } }
                .accessibilityAddTraits(item.favorite ? .isSelected : [])
            Spacer(minLength: 0)
            Menu { PinboardChoices(model: model, item: item) } label: { Image(systemName: "pin") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 32, height: 32)
                .accessibilityLabel(L("Add to pinboard", "加入固定板")).help(L("Add to pinboard", "加入固定板"))
            // Pin on screen, Save and Share live in More. Seven buttons fit the narrow inspector.
            Spacer(minLength: 0)
            Menu {
                if !item.source.isEmpty {
                    Button(L("Filter by source…", "按来源筛选…")) { model.startFilter(source: item.source) }
                    Divider()
                }
                ItemMenu(model: model, item: item)
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 32, height: 32).accessibilityLabel(L("More", "更多"))
                .help(L("More", "更多"))
            Spacer(minLength: 0)
            Symbol("trash", L("Delete…", "删除…"), tint: Ink.destructive, size: 32, shortcut: "⌘⌫") { model.act(.delete, item) }
        }.padding(3).background(Ink.card, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Ink.line))
            .accessibilityElement(children: .contain).accessibilityLabel(L("Item actions", "条目操作"))
    }

    func line(_ title: String, _ value: String) -> some View {
        GridRow { Text(title).foregroundStyle(Ink.muted).frame(minWidth: 70, alignment: .leading); Text(value).lineLimit(2).textSelection(.enabled).help(value) }
    }
}
