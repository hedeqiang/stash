import SwiftUI
import ServiceManagement
import StashEditor
import StashTranslation

enum Page: Int, CaseIterable {
    case general, capture, clipboard, translate, shortcuts, privacy, cloud
    var title: String {
        switch self {
        case .general: L("General", "通用")
        case .capture: L("Capture", "截图")
        case .clipboard: L("Clipboard", "剪贴板")
        case .translate: L("Translate", "翻译")
        case .shortcuts: L("Shortcuts", "快捷键")
        case .privacy: L("Privacy", "隐私")
        case .cloud: L("Cloud", "云")
        }
    }
    var icon: String { ["gearshape", "viewfinder", "doc.on.clipboard", "character.bubble", "keyboard", "shield", "icloud"][rawValue] }
}

enum Preferences {
    static let defaults = UserDefaults.standard
    static var ignored: Set<String> {
        let list = defaults.string(forKey: "ignored") ?? ClipboardValue.defaultIgnored.joined(separator: "\n")
        return Set(list.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
    }
    static var days: Int { defaults.object(forKey: "retention") as? Int ?? 30 }
    static var folder: URL { URL(fileURLWithPath: defaults.string(forKey: "folder") ?? NSHomeDirectory() + "/Pictures/Stash") }
    static var format: ImageFormat { ImageFormat(rawValue: defaults.string(forKey: "format") ?? "") ?? .png }
    static func storage(at root: URL) async -> String {
        let size = await Task.detached { () -> Int64 in
            let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey])
            var total: Int64 = 0
            while let url = files?.nextObject() as? URL { total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
            return total
        }.value
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }
    static func appearance(_ style: String) {
        switch style {
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        default: NSApp.appearance = nil
        }
    }
}

@MainActor
final class PermissionState: ObservableObject {
    @Published var screen = false
    @Published var access = false
    func check() {
        screen = CGPreflightScreenCaptureAccess()
        access = AXIsProcessTrusted()
    }
    func request(_ screen: Bool) {
        if screen {
            if !CGRequestScreenCaptureAccess() { open("ScreenCapture") }
        } else {
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            if !AXIsProcessTrustedWithOptions(options) { open("Accessibility") }
        }
        check()
    }
    private func open(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + pane) { NSWorkspace.shared.open(url) }
    }
}

struct PermissionRow: View {
    @ObservedObject var state: PermissionState
    let screen: Bool
    var granted: Bool { screen ? state.screen : state.access }
    var title: String { screen ? L("Screen recording", "屏幕录制") : L("Accessibility", "辅助功能") }
    var detail: String {
        screen ? L("Take screenshots, record and read text on screen. Reopen Stash after granting access.", "用于截图、录屏和屏幕取字。授权后请重新打开 Stash。") :
            L("Paste into other apps and read selected text. Without access Stash only copies.", "用于粘贴回原应用和读取选中文字。未授权时仍可复制。")
    }
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: screen ? "viewfinder" : "accessibility").font(.title).foregroundStyle(Ink.orange)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).bold()
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if granted { Label(L("Allowed", "已允许"), systemImage: "checkmark.circle").foregroundStyle(.green) }
            else { Button(L("Allow…", "允许…")) { state.request(screen) } }
        }.padding(.vertical, 10)
    }
}

struct Welcome: View {
    @StateObject var permissions = PermissionState()
    @Local var stage = 0
    let done: (Bool) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Image(systemName: "viewfinder").font(.title).frame(width: 46, height: 46).foregroundStyle(.white).background(Ink.action, in: RoundedRectangle(cornerRadius: 12))
                Text("Stash").font(.largeTitle.bold())
                Spacer()
                Text("\(stage+1) / 3").monospacedDigit().foregroundStyle(.secondary)
            }
            Text([L("Your clipboard, on this Mac", "剪贴板历史保存在这台 Mac 上"), L("Capture your screen", "截取屏幕内容"), L("Paste without switching apps", "直接粘贴回原应用")][stage]).font(.title2.bold())
            if stage == 0 {
                Text(L("Stash can save new copies locally for 30 days. Hidden and temporary items are skipped. Unmarked secrets can still be saved. Pause history from the menu bar at any time.", "Stash 可在本机保存新复制的内容，默认保留 30 天。会跳过标记为隐藏或临时的内容，未标记的敏感信息仍可能被记录。可随时从菜单栏暂停。"))
                    .lineSpacing(4).fixedSize(horizontal: false, vertical: true)
            } else { PermissionRow(state: permissions, screen: stage == 1) }
            Spacer()
            HStack {
                if stage == 0 {
                    Button(L("Keep history off", "暂不记录")) { done(false) }
                } else { Button(L("Back", "上一步")) { stage -= 1 } }
                Spacer()
                Button(stage == 0 ? L("Enable history", "启用历史") : stage == 1 ? L("Continue", "继续") : L("Open Shelf", "打开 Shelf")) {
                    if stage == 2 { done(true) } else { stage += 1 }
                }.buttonStyle(Primary())
            }
        }.padding(30).frame(width: 526, height: 340)
            .onAppear { permissions.check() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in permissions.check() }
    }
}

struct SettingsView: View {
    @Local var page: Page
    var cloud = CloudLink()
    let shortcuts: Shortcuts
    let translation: TranslationController
    let store: History
    let cleanup: (Bool) -> Void
    let notify: (String) -> Void
    @StateObject var permissions = PermissionState()
    @AppStorage("appearance") var appearance = "auto"
    @AppStorage("shelfTop") var top = false
    @AppStorage("afterCapture") var afterCapture = "copy"
    @AppStorage("cursor") var cursor = false
    @AppStorage("shadow") var shadow = true
    @AppStorage("sound") var sound = true
    @AppStorage("delay") var delay = 0
    @AppStorage("format") var format = "png"
    @AppStorage("retina") var retina = true
    @AppStorage("folder") var folder = Preferences.folder.path
    @AppStorage("retention") var days = 30
    @AppStorage("ignored") var ignored = ClipboardValue.defaultIgnored.joined(separator: "\n")
    @AppStorage("onDemand") var onDemand = false
    @Local var launch = SMAppService.mainApp.status == .enabled
    @Local var diskUsage = ""
    @Environment(\.colorScheme) private var scheme
    private var dark: Bool { scheme == .dark }
    private var tabs: some View {
        VStack(spacing: 0) {
            Text(page.title).font(.system(size: 13, weight: .semibold)).frame(height: 36)
            HStack(spacing: 6) {
                ForEach(Page.allCases, id: \.self) { tab in
                    Button { page = tab } label: {
                        VStack(spacing: 6) {
                            Image(systemName: tab.icon).font(.system(size: 14))
                            Text(tab.title).font(.system(size: 12))
                        }.frame(width: 92, height: 56).contentShape(Rectangle())
                            .foregroundStyle(page == tab ? Color.primary : dark ? Ink.muted : Color.secondary)
                            .background(page == tab ? (dark ? Ink.selected : Color.black.opacity(0.08)) : .clear,
                                        in: RoundedRectangle(cornerRadius: 9))
                    }.buttonStyle(.plain).accessibilityAddTraits(page == tab ? .isSelected : [])
                }
            }
        }.padding(.bottom, 11).frame(maxWidth: .infinity)
            .background(dark ? Ink.rgb(0x17181C) : Color(nsColor: .windowBackgroundColor))
    }

    var body: some View {
        VStack(spacing: 0) {
            tabs
            (dark ? Ink.rgb(0x24252A) : Color(nsColor: .separatorColor)).frame(height: 1)
            Group {
                switch page {
                case .translate: translation.settingsView
                case .cloud: CloudView(link: cloud)
                case .shortcuts: ShortcutSettings(shortcuts: shortcuts)
                default: Form { form }.formStyle(.grouped).scrollContentBackground(.hidden)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }.frame(minWidth: 790, minHeight: 560).tint(Ink.action)
            .background(dark ? Ink.rgb(0x131418) : Color(nsColor: .windowBackgroundColor))
            .onAppear { permissions.check() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in permissions.check() }
    }

    @ViewBuilder var form: some View {
        switch page {
        case .general:
            Section {
                Toggle(L("Launch at login", "登录时启动"), isOn: Binding(get: { launch }, set: { enable in
                    Task {
                        do {
                            if enable { try SMAppService.mainApp.register() }
                            else { try await SMAppService.mainApp.unregister() }
                        } catch { notify(error.localizedDescription) }
                        launch = SMAppService.mainApp.status == .enabled
                    }
                }))
                Picker(L("Appearance", "外观"), selection: $appearance) {
                    Text(L("System", "跟随系统")).tag("auto")
                    Text(L("Light", "浅色")).tag("light")
                    Text(L("Dark", "深色")).tag("dark")
                }.onChange(of: appearance) { _, v in Preferences.appearance(v) }
                Picker(L("Shelf position", "Shelf 位置"), selection: $top) {
                    Text(L("Bottom", "底部")).tag(false)
                    Text(L("Top", "顶部")).tag(true)
                }
            }
            Section {
                let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
                Text("Stash \(version) · MIT")
                Button(L("Check for updates…", "检查更新…")) { Updater.check() }
                Link(L("Source and acknowledgments", "源代码与致谢"), destination: URL(string: "https://github.com/hedeqiang/stash")!)
                Link(L("Report a problem", "反馈问题"), destination: URL(string: "https://github.com/hedeqiang/stash/issues/new/choose")!)
            }
        case .capture:
            Section {
                Picker(L("After capture", "截图后"), selection: $afterCapture) {
                    Text(L("Copy & show actions", "复制并显示快捷面板")).tag("copy")
                    Text(L("Show actions", "仅显示快捷面板")).tag("panel")
                    Text(L("Save to folder", "保存到文件夹")).tag("save")
                    Text(Action.edit.label).tag("edit")
                    Text(Action.pin.label).tag("pin")
                }
                Picker(L("Delay", "延时"), selection: $delay) {
                    ForEach([0, 3, 5, 10], id: \.self) { Text("\($0) s").tag($0) }
                }
                Toggle(L("Include cursor", "包含光标"), isOn: $cursor)
                Toggle(L("Window shadow", "窗口阴影"), isOn: $shadow)
                Toggle(L("Play shutter sound", "播放截图音效"), isOn: $sound)
            }
            Section {
                Picker(L("Save as", "保存格式"), selection: $format) {
                    ForEach(ImageFormat.allCases, id: \.rawValue) { Text($0.rawValue.uppercased()).tag($0.rawValue) }
                }
                Toggle(L("Retain 2× resolution", "保留 2× 分辨率"), isOn: $retina)
                LabeledContent(L("Save location", "保存位置")) {
                    Text(folder).lineLimit(1).truncationMode(.middle)
                    Button(L("Choose…", "选择…")) {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
                        if panel.runModal() == .OK, let url = panel.url { folder = url.path }
                    }
                }
            }
        case .clipboard:
            Section {
                Toggle(L("Only read clipboard when opening Shelf", "仅在打开 Shelf 时读取剪贴板"), isOn: $onDemand)
                Picker(L("Keep history", "历史保留期限"), selection: $days) {
                    Text(L("7 days", "7 天")).tag(7)
                    Text(L("30 days", "30 天")).tag(30)
                    Text(L("1 year", "1 年")).tag(365)
                    Text(L("Forever", "永久")).tag(0)
                }
                Text(L("Pinboard items are kept. Cleanup runs daily.", "固定板中的条目会保留，每天自动清理过期条目。")).foregroundStyle(.secondary)
                Button(L("Clean expired items now", "立即清理过期条目")) { cleanup(false) }
            }
            Section {
                LabeledContent(L("Local storage", "本地占用"), value: diskUsage)
                Button(L("Reveal history folder", "显示历史目录")) { NSWorkspace.shared.open(store.root) }
                Button(L("Clear unpinned history…", "清空未固定历史…"), role: .destructive) { cleanup(true) }
            }.task {
                diskUsage = await Preferences.storage(at: store.root)
            }
        case .privacy:
            DiagnosticsView()
            Section {
                PermissionRow(state: permissions, screen: true)
                PermissionRow(state: permissions, screen: false)
            }
            Section(L("Ignored apps · one bundle identifier per line", "忽略的应用 · 每行一个 App 标识符")) {
                TextEditor(text: $ignored).font(.body.monospaced()).frame(minHeight: 105)
                Button(L("Add app…", "添加应用…")) {
                    let panel = NSOpenPanel()
                    panel.directoryURL = URL(fileURLWithPath: "/Applications")
                    panel.allowedContentTypes = [.applicationBundle]
                    if panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier {
                        if !Preferences.ignored.contains(id.lowercased()) { ignored += "\n" + id }
                    }
                }
                Text(L("Ignored apps are excluded from clipboard logging and selection translation.", "忽略名单内的应用不记录剪贴板，也不读取选中文字。")).foregroundStyle(.secondary)
            }
        default: EmptyView()
        }
    }
}
