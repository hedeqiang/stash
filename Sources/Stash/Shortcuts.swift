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

/// A keyboard shortcut macOS handles itself, such as ⇧⌘4 for screenshots.
/// An enabled one fires before any app's hot key with the same keys.
struct SystemHotKey: Equatable {
    static let modifierMask = UInt32(cmdKey | shiftKey | optionKey | controlKey)
    let code: UInt32
    let modifiers: UInt32

    func matches(_ shortcut: Shortcut) -> Bool {
        code == shortcut.code && modifiers & Self.modifierMask == shortcut.modifiers & Self.modifierMask
    }

    /// The enabled entries of System Settings → Keyboard → Keyboard Shortcuts.
    static func enabled() -> [SystemHotKey] {
        var keys: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&keys) == noErr,
              let list = keys?.takeRetainedValue() as? [[String: Any]] else { return [] }
        return list.compactMap { item in
            guard (item[kHISymbolicHotKeyEnabled as String] as? Bool) == true,
                  let code = (item[kHISymbolicHotKeyCode as String] as? NSNumber)?.uint32Value,
                  let modifiers = (item[kHISymbolicHotKeyModifiers as String] as? NSNumber)?.uint32Value
            else { return nil }
            return SystemHotKey(code: code, modifiers: modifiers)
        }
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
    /// While recording, Stash's own hot keys are released so their combos reach the
    /// Settings window as key events. Ending the recording registers them again.
    @Published var recording: Action? {
        didSet {
            guard (oldValue == nil) != (recording == nil) else { return }
            if recording == nil { resume() } else { suspend() }
        }
    }
    /// Why the last recorded combination was not assigned.
    @Published var warning: String?
    private var resignObserver: NSObjectProtocol?
    @Published private(set) var bindings: [Action: Shortcut] = [:]
    @Published private(set) var systemKeys: [SystemHotKey] = []
    var invoke: (Action) -> Void = { _ in }
    private let signature: OSType = 0x53544831
    private let system: () -> [SystemHotKey]

    init(defaults: UserDefaults = .standard, register: Register? = nil, system: (() -> [SystemHotKey])? = nil) {
        self.defaults = defaults
        self.register = register
        // Tests that replace registration don't read this Mac's settings.
        self.system = system ?? (register == nil ? SystemHotKey.enabled : { [] })
    }

    /// Reread macOS shortcuts. The user may have changed them in System Settings.
    func refreshSystemKeys() {
        let keys = system()
        if keys != systemKeys { systemKeys = keys }
    }

    /// The binding is taken by an enabled macOS shortcut, which wins over Stash's.
    func usedByMacOS(_ action: Action) -> Bool {
        guard let shortcut = bindings[action] else { return false }
        return systemKeys.contains { $0.matches(shortcut) }
    }

    func start() {
        guard !started else { return }
        if register == nil { installHandler() }
        started = true
        refreshSystemKeys()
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

    private func suspend() {
        for release in registered.values { release() }
        registered.removeAll()
    }

    private func resume() {
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        guard started else { return }
        let restoreQuick = quickActive
        if restoreQuick { quickEdit(false) }
        defer { if restoreQuick { quickEdit(true) } }
        for action in Action.allCases where registered[action] == nil {
            conflicts.remove(action)
            guard let shortcut = bindings[action] else { continue }
            if let release = reserve(action, shortcut) { registered[action] = release }
            else { conflicts.insert(action) }
        }
    }

    /// A second click on the same row cancels. Leaving the window cancels too, so
    /// global shortcuts never stay released in the background.
    func toggleRecording(_ action: Action) { toggleRecording(action, in: NSApp.keyWindow) }

    func toggleRecording(_ action: Action, in window: NSWindow?) {
        warning = nil
        if recording == action { recording = nil; return }
        recording = nil
        recording = action
        if let window {
            resignObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.recording = nil }
            }
        }
    }

    /// Another Stash action already bound to the same keys.
    func duplicate(of shortcut: Shortcut, except action: Action) -> Action? {
        Action.allCases.first { other in
            other != action && bindings[other].map { $0.code == shortcut.code && $0.modifiers == shortcut.modifiers } == true
        }
    }

    /// Assign a recorded combination unless another Stash action already uses it.
    @discardableResult
    func record(_ shortcut: Shortcut) -> Bool {
        guard let action = recording else { return false }
        if let other = duplicate(of: shortcut, except: action) {
            warning = L("\(shortcut.label) is already used for “\(other.label)”. Press another combination, or Esc to cancel.",
                        "\(shortcut.label) 已用于「\(other.label)」。请按其他组合键，或按 Esc 取消。")
            NSSound.beep()
            return false
        }
        warning = nil
        recording = nil
        assign(action, shortcut)
        return true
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
        guard started, recording == nil, let shortcut else { return }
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
        guard recording != nil else { return false }
        if event.keyCode == 53 { warning = nil; recording = nil; return true }
        guard let key = Shortcut(event: event) else { NSSound.beep(); return true }
        record(key)
        return true
    }
}

struct ShortcutSettings: View {
    @ObservedObject var shortcuts: Shortcuts

    static var sections: [(title: String, actions: [Action])] {
        [
            (L("Capture", "截图"), [.region, .window, .display, .scroll, .record, .text, .edit, .pin]),
            (L("Clipboard", "剪贴板"), [.shelf, .library, .pasteNext, .skip, .pause, .preview]),
            (L("Translate", "翻译"), [.selection, .translate, .input]),
            (L("General", "通用"), [.settings])
        ]
    }

    var body: some View {
        Form {
            Section {
                Text(L("Include ⌘, ⌥ or ⌃. Press Esc to cancel. If macOS already uses a combination, choose another or change it in System Settings → Keyboard → Keyboard Shortcuts.", "需包含 ⌘、⌥ 或 ⌃，按 Esc 取消。如组合已被 macOS 占用，请更换，或前往系统设置 → 键盘 → 键盘快捷键修改。"))
                    .font(.system(size: 12)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
            }
            if let warning = shortcuts.warning {
                Section {
                    Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            ForEach(Self.sections, id: \.title) { section in
                Section(section.title) {
                    ForEach(section.actions, id: \.self) { action in row(action) }
                }
            }
        }.formStyle(.grouped)
            .onAppear { shortcuts.refreshSystemKeys() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                shortcuts.refreshSystemKeys()
            }
            .onDisappear { shortcuts.recording = nil; shortcuts.warning = nil }
    }

    private func row(_ action: Action) -> some View {
        HStack {
            // Symbols differ in width. A fixed column keeps the titles aligned.
            Label {
                Text(action.label)
            } icon: {
                Image(systemName: action.icon).frame(width: 20)
            }
            Spacer()
            if shortcuts.usedByMacOS(action) {
                Text(L("Used by macOS", "已被 macOS 使用")).foregroundStyle(.orange)
                    .help(L("macOS handles this shortcut first. Choose another, or turn it off in System Settings → Keyboard → Keyboard Shortcuts.",
                            "macOS 会优先响应此快捷键。请更换组合，或前往系统设置 → 键盘 → 键盘快捷键关闭它。"))
            } else if shortcuts.conflicts.contains(action) {
                if let shortcut = shortcuts.bindings[action], let other = shortcuts.duplicate(of: shortcut, except: action) {
                    Text(L("Same as “\(other.label)”", "与「\(other.label)」相同")).foregroundStyle(.orange)
                } else {
                    Text(L("In use", "已被占用")).foregroundStyle(.orange)
                }
            }
            Button(shortcuts.label(for: action)) {
                shortcuts.toggleRecording(action)
            }.frame(minWidth: 90)
                .help(shortcuts.recording == action ? L("Click again or press Esc to cancel", "再次点击或按 Esc 取消") : "")
            Symbol("arrow.counterclockwise", L("Reset", "重置")) { shortcuts.reset(action) }
            Symbol("xmark", L("Disable", "停用")) { shortcuts.assign(action, nil) }
        }
    }
}
