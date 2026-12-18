import Carbon
import SwiftUI

struct Shortcut: Codable, Equatable {
    var code: UInt32
    var modifiers: UInt32
    var key: String
    var label: String {
        [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")]
            .map { modifiers & UInt32($0.0) != 0 ? $0.1 : "" }.joined() + key.uppercased()
    }

    static func initial(_ action: Action) -> Shortcut? {
        let command = UInt32(cmdKey | shiftKey), option = UInt32(optionKey | cmdKey)
        let mapping: [Action: (Int, String, UInt32)] = [
            .shelf: (kVK_ANSI_V, "v", command), .region: (kVK_ANSI_4, "4", command),
            .window: (kVK_ANSI_5, "5", command), .display: (kVK_ANSI_3, "3", command),
            .scroll: (kVK_ANSI_6, "6", command), .record: (kVK_ANSI_7, "7", command),
            .text: (kVK_ANSI_2, "2", command), .selection: (kVK_ANSI_D, "d", UInt32(optionKey)),
            .translate: (kVK_ANSI_T, "t", command), .input: (kVK_ANSI_T, "t", option),
            .library: (kVK_ANSI_L, "l", option), .skip: (kVK_ANSI_I, "i", option),
            .pasteNext: (kVK_ANSI_V, "v", option)
        ]
        guard let (code, label, flags) = mapping[action] else { return nil }
        return Shortcut(code: UInt32(code), modifiers: flags, key: label)
    }

    init(code: UInt32, modifiers: UInt32, key: String) {
        self.code = code; self.modifiers = modifiers; self.key = key
    }
    init?(event: NSEvent) {
        var bits = 0
        for (flag, bit): (NSEvent.ModifierFlags, Int) in [(.command, cmdKey), (.option, optionKey), (.shift, shiftKey), (.control, controlKey)]
        where event.modifierFlags.contains(flag) { bits |= bit }
        guard bits & (cmdKey | optionKey | controlKey) != 0,
              let key = event.charactersIgnoringModifiers, !key.isEmpty else { return nil }
        self.init(code: UInt32(event.keyCode), modifiers: UInt32(bits), key: key == " " ? "Space" : key)
    }
}

@MainActor final class Shortcuts: ObservableObject {
    // A successful registration returns a closure that releases just that hot key.
    typealias Register = (Action, Shortcut) -> (() -> Void)?
    private let defaults: UserDefaults
    private let register: Register?
    private var registered: [Action: () -> Void] = [:]
    private var handler: EventHandlerRef?
    private var started = false
    private var quickActive = false
    private var releaseQuickEdit: (() -> Void)?
    @Published var conflicts = Set<Action>()
    @Published var recording: Action?
    @Published private(set) var bindings: [Action: Shortcut] = [:]
    var invoke: (Action) -> Void = { _ in }
    private let signature: OSType = 0x53544831

    init(defaults: UserDefaults = .standard, register: Register? = nil) {
        self.defaults = defaults
        self.register = register
    }

    func start() {
        guard !started else { return }
        if register == nil { installHandler() }
        started = true
        for action in Action.allCases {
            let data = defaults.data(forKey: "shortcut." + action.rawValue)
            let shortcut = data.flatMap { try? JSONDecoder().decode(Shortcut.self, from: $0) }
            bind(action, data == nil ? Shortcut.initial(action) : shortcut)
        }
    }

    private func installHandler() {
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let context, let event else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard result == noErr else { return result }
            return MainActor.assumeIsolated {
                let hotkeys = Unmanaged<Shortcuts>.fromOpaque(context).takeUnretainedValue()
                guard id.signature == hotkeys.signature, Int(id.id) < Action.allCases.count else { return OSStatus(eventNotHandledErr) }
                if hotkeys.recording == nil { hotkeys.invoke(Action.allCases[Int(id.id)]) }
                return noErr
            }
        }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    private func reserve(_ action: Action, _ shortcut: Shortcut) -> (() -> Void)? {
        if let register { return register(action, shortcut) }
        guard handler != nil, let index = Action.allCases.firstIndex(of: action) else { return nil }
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: signature, id: UInt32(index))
        guard RegisterEventHotKey(shortcut.code, shortcut.modifiers, id, GetApplicationEventTarget(), 0, &ref) == noErr,
              let ref else { return nil }
        return { UnregisterEventHotKey(ref) }
    }

    // Reserve ⌘E only during the post-capture panel. Do not override a
    // custom binding, or a user's explicit choice to disable this action.
    private var usesQuickEdit: Bool { defaults.data(forKey: "shortcut.edit") == nil }

    func quickEdit(_ active: Bool) {
        quickActive = active
        releaseQuickEdit?()
        releaseQuickEdit = nil
        guard started, active, usesQuickEdit else { return }
        releaseQuickEdit = reserve(.edit, Shortcut(code: UInt32(kVK_ANSI_E), modifiers: UInt32(cmdKey), key: "e"))
    }

    // A missing preference selects the factory behavior. Empty data means disabled,
    // even for actions like Annotate that have no permanent global shortcut.
    func reset(_ action: Action) {
        defaults.removeObject(forKey: "shortcut." + action.rawValue)
        bind(action, Shortcut.initial(action))
    }

    func assign(_ action: Action, _ shortcut: Shortcut?) {
        let data = shortcut.flatMap { try? JSONEncoder().encode($0) } ?? Data()
        defaults.set(data, forKey: "shortcut." + action.rawValue)
        bind(action, shortcut)
    }

    private func bind(_ action: Action, _ shortcut: Shortcut?) {
        if recording == action { recording = nil }
        // A permanent binding takes priority if it uses the panel's ⌘E.
        let restoreQuick = quickActive
        if restoreQuick { quickEdit(false) }
        defer { if restoreQuick { quickEdit(true) } }
        registered.removeValue(forKey: action)?()
        bindings[action] = shortcut
        conflicts.remove(action)
        guard started, let shortcut else { return }
        if let release = reserve(action, shortcut) { registered[action] = release }
        else { conflicts.insert(action) }
    }

    func label(for action: Action) -> String {
        if recording == action { return L("Press keys…", "按下组合键…") }
        if let shortcut = bindings[action] { return shortcut.label }
        if action == .edit && usesQuickEdit { return L("⌘E after capture", "截图后 ⌘E") }
        if defaults.data(forKey: "shortcut." + action.rawValue)?.isEmpty == true { return L("Disabled", "已停用") }
        return L("Record", "录制")
    }

    func capture(_ event: NSEvent) -> Bool {
        guard let action = recording else { return false }
        if event.keyCode == 53 { recording = nil; return true }
        guard let key = Shortcut(event: event) else { NSSound.beep(); return true }
        recording = nil
        assign(action, key)
        return true
    }
}

struct ShortcutSettings: View {
    @ObservedObject var shortcuts: Shortcuts
    var body: some View {
        Form {
            Section {
                ForEach(Action.allCases, id: \.self) { action in
                    HStack {
                        Label(action.label, systemImage: action.icon)
                        Spacer()
                        if shortcuts.conflicts.contains(action) { Text(L("In use", "已被占用")).foregroundStyle(.orange) }
                        Button(shortcuts.label(for: action)) {
                            shortcuts.recording = action
                        }.frame(minWidth: 90)
                        Symbol("arrow.counterclockwise", L("Reset", "重置")) { shortcuts.reset(action) }
                        Symbol("xmark", L("Disable", "停用")) { shortcuts.assign(action, nil) }
                    }
                }
            } header: {
                Text(L("Include ⌘, ⌥ or ⌃. Press Esc to cancel. macOS may reserve screenshot shortcuts. Choose another combination or change System Settings → Keyboard → Keyboard Shortcuts.", "需包含 ⌘、⌥ 或 ⌃，按 Esc 取消。macOS 可能已占用截图快捷键，可更换组合或前往系统设置 → 键盘 → 键盘快捷键修改。"))
            }
        }.formStyle(.grouped).onDisappear { shortcuts.recording = nil }
    }
}
