import SwiftUI

/// Pinboards with a checkmark on each one that holds every item, then "New pinboard…".
struct PinboardChoices: View {
    @ObservedObject var model: Browser
    let items: [Entry]
    var inLibrary = true

    init(model: Browser, item: Entry, inLibrary: Bool = true) {
        self.init(model: model, items: [item], inLibrary: inLibrary)
    }
    init(model: Browser, items: [Entry], inLibrary: Bool = true) {
        self.model = model
        self.items = items
        self.inLibrary = inLibrary
    }

    var body: some View {
        ForEach(model.boards) { board in
            Toggle(model.boardLabel(board), isOn: Binding(get: { items.allSatisfy { $0.boards.contains(board.id) } }, set: { on in
                model.modify(all: items) { entry in
                    if on { entry.boards.insert(board.id) } else { entry.boards.remove(board.id) }
                }
            }))
        }
        if !model.boards.isEmpty { Divider() }
        Button(L("New pinboard…", "新建固定板…")) { model.startBoard(pinning: items, inLibrary: inLibrary) }
    }
}

extension Board {
    // Preserve the six existing color indices on disk and in iCloud.
    static let symbols = ["pin", "bookmark", "star", "flag", "briefcase", "folder"]
    var symbol: String { Self.symbols[max(0, color) % Self.symbols.count] }
}

struct BoardEdit: View {
    @ObservedObject var model: Browser
    @Local var board: Board
    /// Items that would lose their pinboard protection, while the delete confirmation is up.
    @Local private var removing: Int?
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(L("Pinboard", "固定板")).font(Ink.headingFont)
            TextField(L("Name", "名称"), text: $board.name).textFieldStyle(.roundedBorder)
            if let message = model.boardNameError(board) {
                Label(message, systemImage: "exclamationmark.triangle").font(Ink.detailFont)
            }
            HStack {
                ForEach(Board.symbols.indices, id: \.self) { i in
                    let selected = board.symbol == Board.symbols[i]
                    Button { board.color = i } label: {
                        Image(systemName: Board.symbols[i]).frame(width: 32, height: 30)
                            .foregroundStyle(selected ? Ink.onAccent : Ink.text)
                            .background(selected ? Ink.accent : Ink.card, in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            HStack {
                if model.boards.contains(where: { $0.id == board.id }) {
                    Button(L("Delete", "删除"), role: .destructive) {
                        removing = (try? model.store.unprotectedCount(removingBoard: board.id)) ?? 0
                    }
                }
                Spacer()
                Button(L("Cancel", "取消")) { model.editingBoard = nil }.keyboardShortcut(.cancelAction)
                Button(L("Save", "保存")) { model.board(board) }.keyboardShortcut(.defaultAction)
                    .buttonStyle(Primary()).disabled(board.trimmedName.isEmpty || model.boardNameError(board) != nil)
            }
        }.font(Ink.bodyFont).padding(24).frame(width: 336).foregroundStyle(Ink.text).background(Ink.base).tint(Ink.accent)
        .alert(L("Delete “\(board.name)”?", "删除「\(board.name)」？"),
               isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button(L("Delete pinboard", "删除固定板"), role: .destructive) { model.board(board, remove: true) }
            Button(L("Cancel", "取消"), role: .cancel) {}
        } message: {
            let count = removing ?? 0
            Text(count == 0 ? L("Its items stay in your history.", "其中的条目会保留在历史中。")
                : L("\(count) items are only on this pinboard. They stay in history but will be removed when they pass your retention period. Favorites are always kept.",
                    "有 \(count) 个条目仅在此固定板中。它们会留在历史中，但超过保留期限后将被清理。收藏的条目始终保留。"))
        }
    }
}

struct BoardChip: View {
    @ObservedObject var model: Browser
    let board: Board?
    var inLibrary = false
    var targetChanged: (Bool) -> Void = { _ in }
    @Local private var targeted = false
    var filter: Filter { board.map { .board($0.id) } ?? .all }
    /// The Library lists boards with its other filters. The Shelf scopes its type segments to one.
    private var chosen: Bool { inLibrary ? model.filter == filter : model.pinboard == board?.id }
    private func choose() {
        if inLibrary { model.filter = filter } else { model.pinboard = board?.id }
    }
    var body: some View {
        Button(action: choose) { label }.buttonStyle(HoverButton())
            .help(board.map(model.boardLabel) ?? L("Inbox", "收件箱"))
            .stashSelection(chosen)
            .contextMenu { if let board { Button(L("Edit pinboard…", "编辑固定板…")) { model.startBoard(board, inLibrary: inLibrary) } } }
            .onChange(of: targeted) { _, value in targetChanged(value) }
            .onDrop(of: [Browser.dragType], isTargeted: $targeted) { providers in
                guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(Browser.dragType) }) else { return false }
                provider.loadDataRepresentation(forTypeIdentifier: Browser.dragType) { data, _ in
                    if let data { Task { @MainActor in model.acceptDrop(data, on: board) } }
                }
                return true
            }
    }

    private var label: some View {
        HStack(spacing: 6) {
            if let board { Image(systemName: board.symbol).frame(width: 18).accessibilityHidden(true) }
            else { Image(systemName: "tray") }
            Text(board.map(model.boardLabel) ?? L("Inbox", "收件箱")).lineLimit(1)
                .frame(maxWidth: inLibrary ? nil : 185, alignment: .leading)
            if inLibrary {
                Spacer(minLength: 0)
                Text("\(model.counts[filter, default: 0])").foregroundStyle(Ink.muted).font(Ink.bodyFont).monospacedDigit().fixedSize()
            }
            if chosen { Image(systemName: "checkmark").font(Ink.metaFont) }
        }.padding(.horizontal, 10).frame(height: 32).contentShape(Rectangle())
            .background(chosen ? Ink.selected : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                if targeted || !inLibrary {
                    RoundedRectangle(cornerRadius: 6).strokeBorder(targeted ? Ink.accent : Ink.muted,
                        style: StrokeStyle(lineWidth: targeted ? 2 : 1, dash: [4, 3]))
                }
            }
    }
}
