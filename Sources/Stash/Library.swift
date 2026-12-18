import SwiftUI

struct Library: View {
    @ObservedObject var model: Browser
    @AppStorage("grid") var grid = true
    @AppStorage("smartSources") var sources = ""
    let primary: [Filter] = [.all, .captures, .clipboard, .recordings, .translations, .favorites]

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(spacing: 0) {
                HStack {
                    Text(model.boards.first(where: { model.filter == .board($0.id) })?.name ?? model.filter.label)
                        .font(.headline).lineLimit(1)
                    Text("\(model.items.count)" + (model.hasMore ? "+" : "")).foregroundStyle(.secondary)
                    Spacer()
                    SearchBar(model: model, inLibrary: true)
                    Picker(L("View", "视图"), selection: $grid) {
                        Image(systemName: "list.bullet").tag(false).accessibilityLabel(L("List", "列表"))
                        Image(systemName: "square.grid.2x2").tag(true).accessibilityLabel(L("Grid", "网格"))
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 80)
                }.padding(16)
                Divider()
                content
            }.background(Color.black.opacity(0.2))
            Divider()
            if let selected = model.selected {
                Detail(model: model, item: selected, sources: $sources).frame(width: 284)
            } else {
                ContentUnavailableView(L("Select an item", "选择条目"), systemImage: "square.stack").frame(width: 284)
            }
        }.frame(minWidth: 920, minHeight: 530).font(.system(size: 12))
            .background(Ink.base).foregroundStyle(.white).environment(\.colorScheme, .dark)
            .sheet(item: model.boardEditor(inLibrary: true)) { board in BoardEdit(model: model, board: board) }
    }

    var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    section(L("Library", "资料库"))
                    ForEach(primary, id: \.self) { filter in tab(filter) }
                    HStack {
                        section(L("Pinboards", "固定板"))
                        Spacer()
                        Symbol("plus", L("New pinboard", "新建固定板")) { model.startBoard(inLibrary: true) }
                    }.padding(.top, 12)
                    ForEach(model.boards) { board in BoardChip(model: model, board: board, inLibrary: true) }
                    section(L("Smart filters", "智能筛选")).padding(.top, 18)
                    tab(.ocr)
                    ForEach(sources.split(separator: "\n").map(String.init), id: \.self) { name in
                        tab(.source(name)).contextMenu {
                            Button(L("Remove filter", "移除筛选")) {
                                sources = sources.components(separatedBy: "\n").filter { $0 != name }.joined(separator: "\n")
                                model.filter = .all
                            }
                        }
                    }
                }
            }
            Button { model.launch(.settings) } label: { Label(Action.settings.label, systemImage: "gearshape") }.buttonStyle(.plain)
        }.padding(18).frame(width: 185)
    }
    func section(_ title: String) -> some View {
        Text(title.uppercased()).font(.system(size: 10, weight: .semibold)).tracking(0.8).foregroundStyle(.secondary).padding(.leading, 9)
    }
    func tab(_ filter: Filter) -> some View {
        Button { model.filter = filter } label: {
            HStack {
                Text(filter.label).lineLimit(1)
                Spacer()
                if model.filter == filter { Image(systemName: "checkmark").font(.caption) }
            }.padding(.horizontal, 10).frame(height: 30).contentShape(Rectangle())
                .background(model.filter == filter ? Color.white.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 7))
        }.buttonStyle(.plain)
    }

    var content: some View {
        let days = Dictionary(grouping: model.items) { Calendar.current.startOfDay(for: $0.date) }
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(days.keys.sorted(by: >), id: \.self) { day in
                        Text(day.formatted(date: .abbreviated, time: .omitted)).foregroundStyle(.secondary)
                        LazyVGrid(columns: grid ? [GridItem(.adaptive(minimum: 169), spacing: 12)] : [GridItem(.flexible())], spacing: 12) {
                            ForEach(days[day] ?? []) { entry in
                                if grid { Card(model: model, item: entry).frame(height: 183).id(entry.id) }
                                else { row(entry).id(entry.id) }
                            }
                        }
                    }
                    if model.hasMore { Button(L("Show more", "显示更多")) { model.more() } }
                }.padding(18)
            }.overlay { if model.items.isEmpty { ContentUnavailableView(L("No items", "暂无条目"), systemImage: "tray") } }
                .onChange(of: model.selection) { _, value in if let value { proxy.scrollTo(value) } }
        }
    }
    func row(_ entry: Entry) -> some View {
        HStack {
            Group {
                if entry.kind.isPicture || entry.kind == .recording {
                    EntryPreview(item: entry, store: model.store)
                } else if entry.kind == .color {
                    EntryPreview(item: entry, store: model.store).color
                } else {
                    let icon = [Kind.code: "chevron.left.forwardslash.chevron.right", .link: "link", .translation: "character.bubble", .file: "doc.fill"]
                    Image(systemName: icon[entry.kind] ?? "text.alignleft").font(.title3)
                        .foregroundStyle(entry.kind.tint).frame(maxWidth: .infinity, maxHeight: .infinity).background(Ink.fill)
                }
            }.frame(width: 60, height: 44).clipShape(RoundedRectangle(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.title).lineLimit(1)
                Text(entry.kind.title + " · " + entry.source).foregroundStyle(entry.kind.tint)
            }
            Spacer()
            if entry.favorite { Image(systemName: "star.fill").foregroundStyle(.yellow) }
            Text(entry.date, style: .time).foregroundStyle(.secondary)
        }.padding(8).background(Ink.card, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(model.selection == entry.id || model.multi.contains(entry.id) ? Ink.orange : Ink.line))
            .contentShape(Rectangle()).onTapGesture { model.chooseInLibrary(entry) }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(model.selection == entry.id || model.multi.contains(entry.id) ? [.isSelected, .isButton] : [.isButton])
            .accessibilityAction { model.chooseInLibrary(entry) }
            .onDrag { model.provider(entry) }.contextMenu { ItemMenu(model: model, item: entry) }
    }
}

struct Detail: View {
    @ObservedObject var model: Browser
    let item: Entry
    @Binding var sources: String
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    EntryPreview(item: item, store: model.store).frame(height: 166)
                        .onTapGesture { model.act(.preview, item) }
                    Text(item.title).font(.headline).lineLimit(3).textSelection(.enabled)
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                        line(L("Type", "类型"), item.kind.title)
                        line(L("Source", "来源"), item.source)
                        if !item.detail.isEmpty { line(L("Details", "详情"), item.detail) }
                        line(L("Added", "添加时间"), item.date.formatted(date: .abbreviated, time: .shortened))
                        line(L("Pasted", "粘贴次数"), "\(item.pastes)")
                    }
                    if !sources.components(separatedBy: "\n").contains(item.source) {
                        Button(L("Save source filter", "保存来源筛选")) {
                            sources = ([sources, item.source].filter { !$0.isEmpty }).joined(separator: "\n")
                        }
                    }
                    ForEach(model.boards.filter { item.boards.contains($0.id) }) { board in
                        BoardChip(model: model, board: board, inLibrary: true)
                    }
                    if !item.ocr.isEmpty {
                        Text(L("Text found in image", "识别出的文字")).foregroundStyle(.secondary)
                        Text(item.ocr).textSelection(.enabled).padding(10).background(Ink.fill, in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            if model.multi.count > 1 { Text(L("Selected", "已选") + " · \(model.multi.count)").foregroundStyle(Ink.orange) }
            HStack(spacing: 8) {
                Symbol("square.on.square", L("Copy", "复制")) { model.act(.copy, item) }
                if item.kind.isPicture {
                    Symbol("pencil", Action.edit.label) { model.act(.edit, item) }
                    Symbol("pin", Action.pin.label) { model.act(.pin, item) }
                }
                if item.kind != .recording && item.kind != .file {
                    Symbol("character.bubble", Action.input.label) { model.act(.translate, item) }
                }
                Symbol(item.favorite ? "star.fill" : "star", L("Favorite", "收藏")) { model.modify(item) { $0.favorite.toggle() } }
                Menu { ItemMenu(model: model, item: item) } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 23).accessibilityLabel(L("More", "更多"))
                Spacer()
                Symbol("trash", L("Delete", "删除")) { model.act(.delete, item) }.foregroundStyle(.red)
            }.padding(6).background(Ink.fill, in: RoundedRectangle(cornerRadius: 8))
            Button { model.act(.paste, item) } label: {
                Text(L("Paste  ↩", "粘贴  ↩")).frame(maxWidth: .infinity)
            }.buttonStyle(Primary())
        }.padding(16)
    }
    func line(_ title: String, _ value: String) -> some View {
        GridRow { Text(title).foregroundStyle(.secondary); Text(value).lineLimit(2).textSelection(.enabled) }
    }
}
