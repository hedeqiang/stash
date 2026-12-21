import SwiftUI
import StashUI

typealias Local<Value> = SwiftUI.State<Value>
typealias Ink = StashTheme
typealias Primary = StashPrimaryButton

extension StashTheme {
    // Persisted board colors refer to positions in this array.
    static let dots = [0x8A9EBA, 0xD3B384, 0x8FB29B, 0xC294A9, 0xA49CC1, 0xCA9177].map(rgb)
}

// Pointer feedback is independent of keyboard selection and the current drop target.
private struct SelectionIndicator: ViewModifier {
    let selected: Bool
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate

    func body(content: Content) -> some View {
        content.accessibilityAddTraits(selected ? .isSelected : [])
            .overlay(alignment: .bottom) {
                if selected && differentiate {
                    Capsule().fill(Ink.text).frame(width: 14, height: 3)
                        .overlay(Capsule().stroke(Ink.base, lineWidth: 1))
                        .padding(.bottom, 2).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
    }
}

extension View {
    func stashSelection(_ selected: Bool) -> some View {
        modifier(SelectionIndicator(selected: selected))
    }
}

struct ItemSurface: ViewModifier {
    let cursor: Bool
    let checked: Bool
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Local private var hovered = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Ink.cardRadius)
        return content
            .background {
                shape.fill(checked ? Ink.selected : hovered ? Ink.hover : Ink.card)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: hovered)
            }
            .overlay {
                if cursor { shape.strokeBorder(Ink.accent, lineWidth: contrast == .increased ? 3 : Ink.focusWidth) }
                else if contrast == .increased { shape.strokeBorder(Ink.muted) }
            }
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
    }
}

struct KeyCap: View {
    let key: String
    init(_ key: String) { self.key = key }
    var body: some View {
        Text(key).font(Ink.metaFont).monospacedDigit().foregroundStyle(Ink.muted)
            .padding(.horizontal, 5).frame(height: 16)
            .background(Ink.overlay.opacity(0.07), in: RoundedRectangle(cornerRadius: 4))
            .fixedSize()
    }
}

struct HoverButton: ButtonStyle {
    var radius: CGFloat = 6
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(Highlight(pressed: configuration.isPressed, radius: radius))
    }

    private struct Highlight: ViewModifier {
        let pressed: Bool
        let radius: CGFloat
        @Local private var hovered = false

        func body(content: Content) -> some View {
            content.overlay {
                RoundedRectangle(cornerRadius: radius)
                    .fill(Ink.overlay.opacity(pressed ? 0.14 : hovered ? 0.07 : 0))
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
        }
    }
}

struct Symbol: View {
    let name: String
    let label: String
    var active = false
    var tint: Color?
    var size: CGFloat = 30
    var shortcut: String?
    let perform: () -> Void
    init(_ name: String, _ label: String, active: Bool = false, tint: Color? = nil, size: CGFloat = 30,
         shortcut: String? = nil, _ perform: @escaping () -> Void) {
        self.name = name; self.label = label; self.active = active; self.tint = tint
        self.size = size; self.shortcut = shortcut; self.perform = perform
    }
    static func help(_ label: String, _ shortcut: String?) -> String {
        shortcut.map { label + " (" + $0 + ")" } ?? label
    }
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size >= 34 ? 9 : size >= 32 ? 8 : 6)
        Button(action: perform) {
            Image(systemName: name).font(.system(size: size >= 32 ? 14 : 13, weight: .regular))
                .frame(width: size, height: size).contentShape(Rectangle())
                .foregroundStyle(active ? Ink.onAccent : tint ?? Ink.text)
                .background(active ? Ink.accent : Color.clear, in: shape)
        }.buttonStyle(HoverButton(radius: shape.cornerSize.width)).help(Self.help(label, shortcut)).accessibilityLabel(label)
            .stashSelection(active)
    }
}

struct SearchBar: View {
    @ObservedObject var model: Browser
    var inLibrary = false
    @FocusState var focused: Bool
    @Local private var caretToEnd = false
    @Local private var pendingKey: NSEvent?
    var body: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(Ink.muted)
            TextField("", text: $model.query)
                .accessibilityLabel(L("Search", "搜索")).font(Ink.bodyFont)
                .textFieldStyle(.plain).focused($focused)
                .background(alignment: .leading) {
                    if model.query.isEmpty {
                        ViewThatFits(in: .horizontal) {
                            Text(inLibrary ? L("Search items", "搜索内容") : L("Search, even text in images", "搜索内容或图片中的文字")).fixedSize()
                            Text(L("Search", "搜索")).lineLimit(1)
                        }.font(Ink.bodyFont).foregroundStyle(Ink.muted)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: .init("FocusStashSearch"))) { notification in
                    guard (notification.object as? Bool) == inLibrary else { return }
                    caretToEnd = true
                    pendingKey = notification.userInfo?["key"] as? NSEvent
                    focused = true
                }
                .onChange(of: focused) { _, now in
                    guard now, caretToEnd else { return }
                    caretToEnd = false
                    let key = pendingKey
                    pendingKey = nil
                    // AppKit selects the whole field on focus. Type-to-search
                    // must keep typing after the characters already there, and
                    // the first key goes through the input method so pinyin composes.
                    DispatchQueue.main.async {
                        guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isFieldEditor else {
                            if let text = key?.characters { model.query += text }
                            return
                        }
                        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
                        if let key { editor.interpretKeyEvents([key]) }
                    }
                }
            if !model.query.isEmpty {
                Symbol("xmark.circle.fill", L("Clear", "清除"), size: 28) { model.query = "" }
            } else if !focused {
                KeyCap("⌘F").accessibilityHidden(true)
            }
        }.font(Ink.bodyFont).padding(.horizontal, 10)
            .frame(minWidth: 120, idealWidth: 222, maxWidth: inLibrary ? 240 : 304).frame(height: 34)
            .background(Ink.card, in: RoundedRectangle(cornerRadius: Ink.controlRadius))
            .overlay(RoundedRectangle(cornerRadius: Ink.controlRadius)
                .strokeBorder(focused ? Ink.accent : Ink.line, lineWidth: focused ? Ink.focusWidth : 1))
    }
}
