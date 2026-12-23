import AppKit
import SwiftUI
import StashCapture
import StashEditor
import StashTranslation
import StashUI

func L(_ en: String, _ zh: String) -> String {
    InterfaceLanguage.text(en, zh)
}

extension Date {
    func interfaceString(_ style: Date.FormatStyle) -> String {
        formatted(style.locale(InterfaceLanguage.current.locale))
    }
}

@main
@MainActor
final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static func main() {
        // Older builds used this flag to guarantee a temporary library. Never
        // fall through to a normal launch with real history in that case.
        if CommandLine.arguments.dropFirst().contains("--demo") { exit(64) }
        // Launch via Launch Services to query the signed app's own grants.
        // Never open history, register shortcuts or request access in this mode.
        if CommandLine.arguments.dropFirst().contains("--permission-status") {
            let permissions = PermissionState()
            permissions.check()
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            do { print(String(decoding: try encoder.encode(permissions.grants), as: UTF8.self)) }
            catch { exit(EXIT_FAILURE) }
            return
        }
        let app = NSApplication.shared
        let delegate = App()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    lazy var status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let cloud = CloudLink()
    let shortcuts = Shortcuts()
    let panels = Panels()
    let permissionState = PermissionState()
    let capture = CaptureController()
    let editor = EditorController()
    lazy var translation = TranslationController()
    let defaults = UserDefaults.standard
    let isolated: Bool
    lazy var clipboard = Clipboard(board: isolated ? .withUniqueName() : .general)
    var pendingPaste: Task<Void, Never>?
    var pendingImages = 0
    /// The most recent translation result saved to history.
    var lastTranslation: UUID?
    var store: History!
    /// The Shelf's browser. It owns the paste queue.
    var model: Browser!
    /// The Library keeps its own scope, search and selection.
    var libraryModel: Browser!
    var browsers: [Browser] { [model, libraryModel].compactMap { $0 } }
    var previous: NSRunningApplication?
    var captureTarget: NSRunningApplication?
    var captureStamp: Int?
    var libraryWindow: NSWindow?
    var settingsWindow: NSWindow?
    var welcomeWindow: NSWindow?
    private var timer: Timer?
    private var localEvents: Any?
    private var lastCleanup = Date.distantPast
    private var monitoring = false
    private var lastSource: NSRunningApplication?
    var foreground: NSRunningApplication? {
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        return app
    }

    init(isolated: Bool = false) {
        self.isolated = isolated
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !isolated else { return }
        do {
            let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                   appropriateFor: nil, create: true).appendingPathComponent("Stash")
            store = try History(root: root)
        } catch {
            NSAlert(error: error).runModal()
            NSApp.terminate(nil)
            return
        }
        store.linkPreviews.connect(defaults)
        do { try store.importSourceFilters(defaults) }
        catch { panels.notify(L("Could not import saved filters. ", "无法迁移已保存的筛选。") + error.localizedDescription) }
        model = Browser(store)
        libraryModel = Browser(store, library: true)
        connectBrowsers()
        observeDeletions()
        panels.quickChanged = { [weak self] active in self?.shortcuts.quickEdit(active) }
        panels.saveQuick = { [weak self] entry in self?.savePicture(entry, automatic: true) }
        panels.copyQuick = { [weak self] entry in
            guard let self, let current = try? self.store.item(entry.id),
                  self.clipboard.write(current, url: self.store.url(current), plain: false) else { return false }
            self.countUse(current)
            return true
        }
        shortcuts.invoke = { [weak self] in self?.performAction($0) }
        Preferences.appearance(defaults.string(forKey: "appearance") ?? Preferences.defaultAppearance)
        installMainMenu()
        status.button?.image = StashBrand.status
        status.button?.toolTip = L("Stash · Right-click for all actions", "Stash · 右键查看全部操作")
        status.button?.target = self
        status.button?.action = #selector(statusClicked)
        status.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        panels.shortcutLabel = { [weak self] action in self?.shortcutLabel(action) }
        connectFeatures()
        localEvents = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.key(event) == true ? nil : event
        }
        Diagnostics.record(.launch)
        Updater.shared.scheduleAutomaticChecks()
        if !defaults.bool(forKey: "welcomed") { welcome() }
        else { begin() }
    }

    func connectBrowsers() {
        libraryModel?.pasteQueue = model
        for browser in browsers {
            browser.resumeHistory = { [weak self] in
                guard let self, self.monitoring, self.clipboard.paused else { return }
                self.pauseHistory(false)
            }
            browser.enablePaste = { [weak self] in
                guard let self, !self.isolated else { return }
                self.panels.dismiss()
                self.permissionState.check()
                self.permissionState.request(.accessibility)
                self.refreshTransferMode()
                if self.permissionState.failedToOpen { self.showSettings(.privacy) }
            }
            browser.launch = { [weak self] in self?.performAction($0) }
            browser.act = { [weak self, weak browser] in self?.handle($0, item: $1, from: browser) }
            browser.failed = { [weak self] in self?.panels.notify($0) }
            browser.announce = { [weak self] in self?.panels.notify($0) }
            browser.shortcutLabel = { [weak self] in self?.shortcutLabel($0) }
            // An edit in one window must show up in the other.
            browser.onChange = { [weak self, weak browser] in
                for other in self?.browsers ?? [] where other !== browser { other.reload() }
            }
        }
    }

    func shortcutLabel(_ action: Action) -> String? {
        if action == .settings { return "⌘," }
        guard !shortcuts.unavailable(action) else { return nil }
        if let shortcut = shortcuts.bindings[action] { return shortcut.label }
        // Annotate uses ⌘E right after a capture unless the user bound it.
        return action == .edit && defaults.data(forKey: "shortcut.edit") == nil ? "⌘E" : nil
    }

    /// Reload both windows. Only the Shelf returns to its first page.
    func reloadBrowsers(resetShelf: Bool = false) {
        model?.reload(reset: resetShelf)
        libraryModel?.reload()
    }

    /// The browser behind the key window, for commands that act on a selection.
    var activeModel: Browser {
        libraryWindow?.isKeyWindow == true ? libraryModel ?? model : model
    }

    // History calls this after commit, including retention cleanup and cloud deletes.
    func observeDeletions() {
        store.didDelete = { [weak self] ids in
            guard let self else { return }
            self.model.itemsDeletedFromQueue(ids)
            self.panels.discard(ids)
            self.store.linkPreviews.discard(ids)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        pendingPaste?.cancel()
        if !isolated { Updater.shared.cancel() }
        timer?.invalidate()
        if let localEvents { NSEvent.removeMonitor(localEvents) }
    }

    private func begin() {
        guard !monitoring, !isolated else { return }
        monitoring = true
        cloud.configure(model, libraryModel)
        clipboard.paused = defaults.bool(forKey: "paused")
        updateStatusIcon()
        lastSource = NSWorkspace.shared.frontmostApplication
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(appChanged),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
        shortcuts.start()
        if Action.allCases.contains(where: shortcuts.unavailable) { panels.notify(L("Some shortcuts are in use. Open Settings → Shortcuts.", "部分快捷键已被占用，请在设置 → 快捷键中更改。")) }
        timer = Clipboard.monitor { [weak self] in self?.tick() }
        tick()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.monitoring, let screen = NSScreen.main else { return }
            self.panels.prepareShelf(self.model, width: screen.visibleFrame.width)
        }
    }

    private func tick() {
        if !clipboard.paused && (clipboard.changed || clipboard.hasPending && !defaults.bool(forKey: "onDemand")) {
            poll(read: !defaults.bool(forKey: "onDemand"))
        }
        if Date().timeIntervalSince(lastCleanup) > 86400 { lastCleanup = Date(); cleanup(false) }
    }
    @objc private func appChanged(_ notification: Notification) {
        // Paste goes back to the app the user last worked in, even when the Shelf
        // or Library is opened from another Stash window.
        if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
           app.processIdentifier != ProcessInfo.processInfo.processIdentifier { previous = app }
        poll(read: !defaults.bool(forKey: "onDemand"))
    }

    private func poll(read: Bool = true) {
        guard monitoring, !clipboard.paused else { return }
        let front = NSWorkspace.shared.frontmostApplication
        let before = lastSource
        lastSource = front
        let ignored = Preferences.ignored
        if clipboard.changed {
            let source = before ?? front
            let id = source?.bundleIdentifier?.lowercased() ?? ""
            let next = front?.bundleIdentifier?.lowercased() ?? ""
            // If focus moved between samples, discard ambiguous changes at both privacy boundaries.
            clipboard.observe(source: source?.localizedName ?? "—", bundle: id,
                              ignored: id.isEmpty || next.isEmpty || ignored.contains(id) || ignored.contains(next))
        }
        guard read, let value = clipboard.consume(ignored: ignored,
            ignoreVerificationCodes: defaults.bool(forKey: "ignoreVerificationCodes")) else { return }
        do {
            let thumb = value.entry.kind.isPicture ? value.payload.flatMap(Bitmap.thumbnail) : nil
            let entry = try store.insert(value.entry, payload: value.payload, thumbnail: thumb)
            if entry.kind.isPicture, entry.ocr.isEmpty { indexImage(entry) }
            reloadBrowsers(resetShelf: !panels.showing)
        } catch { panels.notify(error.localizedDescription) }
    }

    private func refreshTransferMode() {
        guard !isolated else { return }
        let mode: TransferMode = AXIsProcessTrusted() ? .paste : .copy
        for browser in browsers where browser.transfer != mode { browser.transfer = mode }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        shortcuts.refreshSystemKeys()
        if panels.showing || libraryWindow?.isVisible == true { refreshTransferMode() }
    }

    private func updateStatusIcon() {
        for browser in browsers { browser.historyPaused = clipboard.paused }
        let label = clipboard.paused ? L("Stash · History paused", "Stash · 记录已暂停") : "Stash"
        status.button?.image = clipboard.paused
            ? NSImage(systemSymbolName: "pause.circle", accessibilityDescription: label)
            : StashBrand.status
        status.button?.toolTip = label + L(" · Right-click for all actions", " · 右键查看全部操作")
    }

    private func pauseHistory(_ paused: Bool) {
        // Changing this flag resets the pasteboard stamp. Copies made before
        // the user resumed history must stay out of the next poll.
        clipboard.paused = paused
        lastSource = NSWorkspace.shared.frontmostApplication
        defaults.set(paused, forKey: "paused")
        updateStatusIcon()
    }

    func refreshInterfaceLanguage() {
        guard !isolated else { return }
        installMainMenu()
        updateStatusIcon()
    }

    private func installMainMenu() {
        let main = NSMenu()
        let edit = NSMenu(title: L("Edit", "编辑"))
        for (title, action, key) in [(L("Undo", "撤销"), "undo:", "z"), (L("Cut", "剪切"), "cut:", "x"),
                                      (L("Copy", "复制"), "copy:", "c"), (L("Paste", "粘贴"), "paste:", "v"),
                                      (L("Select All", "全选"), "selectAll:", "a")] {
            edit.addItem(withTitle: title, action: NSSelectorFromString(action), keyEquivalent: key)
        }
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: L("Quit Stash", "退出 Stash"), action: #selector(quit), keyEquivalent: "q").target = self
        let appItem = NSMenuItem()
        appItem.submenu = appMenu
        main.addItem(appItem)
        let windowMenu = NSMenu()
        windowMenu.addItem(withTitle: L("Close", "关闭"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: L("Minimize", "最小化"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        let windowItem = NSMenuItem()
        windowItem.submenu = windowMenu
        main.addItem(windowItem)
        let editItem = NSMenuItem(); editItem.submenu = edit; main.addItem(editItem)
        NSApp.mainMenu = main
    }

    @objc private func statusClicked(_ button: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let native = event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true
        refreshTransferMode()
        let wasShowing = panels.statusMenu.showing
        panels.statusMenu.dismiss()
        if native || !(monitoring || isolated) {
            let menu = NSMenu()
            menuNeedsUpdate(menu)
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.isFlipped ? button.bounds.maxY + 3 : -3), in: button)
            return
        }
        guard !wasShowing else { return }
        let target = foreground
        let recent = (try? store.list(limit: 4)) ?? []
        let menu = StatusChoices(recent: recent, paused: clipboard.paused, skip: clipboard.skipNext,
                                 history: !isolated, pins: panels.hasPins, queued: !model.queue.isEmpty,
                                 transfer: model.transfer, queueHeadDeleted: model.queueHeadDeleted,
                                 updateTitle: isolated ? nil : Updater.shared.phase.menuTitle)
        menu.shortcuts = shortcuts.bindings.filter { !shortcuts.unavailable($0.key) }
        menu.choose = { [weak self] command in
            guard let self else { return }
            self.panels.statusMenu.dismiss()
            switch command {
            case .action(let action): self.performAction(action)
            case .recent(let id):
                guard let item = try? self.store.item(id) else { return }
                self.previous = target?.processIdentifier == self.foreground?.processIdentifier ? target : nil
                self.handle(.paste, item: item)
            case .restore: self.restorePins()
            case .update: self.checkUpdates()
            case .quit: self.quit()
            }
        }
        panels.statusMenu.present(menu, store: store, button: button)
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector, value: Any? = nil, icon: String? = nil) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = value
            if let icon { item.image = NSImage(systemSymbolName: icon, accessibilityDescription: title) }
        }
        func line(_ action: Action) {
            var label = action.label
            if action == .pasteNext { label = model.transfer.title(queued: true, deleted: model.queueHeadDeleted) }
            if let shortcut = shortcuts.bindings[action] {
                label += "      " + shortcut.label + (shortcuts.unavailable(action) ? " ⚠︎" : "")
            }
            add(label, #selector(clicked), value: action.rawValue, icon: action.icon)
            // Both are switches. A checkmark reads better than a changing title.
            if action == .pause { menu.items.last?.state = clipboard.paused ? .on : .off }
            if action == .skip { menu.items.last?.state = clipboard.skipNext ? .on : .off }
        }
        if monitoring || isolated {
            for action in StatusChoices.captureActions { line(action) }
            menu.addItem(.separator())
            for action in StatusChoices.translationAndShelf { line(action) }
            if !model.queue.isEmpty { line(.pasteNext) }
            if let recent = try? store.list(limit: 4), !recent.isEmpty {
                menu.addItem(.separator())
                menu.addItem(.sectionHeader(title: L("Recent", "最近使用")))
                for entry in recent {
                    let name = entry.displayTitle
                    add(String(name.prefix(34)), #selector(clicked), value: entry.id, icon: entry.kind.symbol)
                }
            }
            menu.addItem(.separator())
            if !isolated { line(.pause); line(.skip) }
            if panels.hasPins { add(L("Restore pinned window controls", "恢复悬浮窗口操作"), #selector(restorePins), icon: StatusChoices.Command.restore.icon) }
            line(.library)
        } else { add(L("Set up Stash…", "设置 Stash…"), #selector(welcome), icon: "gearshape") }
        line(.settings)
        add(L("About Stash", "关于 Stash"), #selector(about), icon: "info.circle")
        if !isolated {
            add(Updater.shared.phase.menuTitle ?? L("Check for updates…", "检查更新…"),
                #selector(checkUpdates), icon: "arrow.triangle.2.circlepath")
        }
        menu.addItem(.separator())
        add(L("Quit Stash", "退出 Stash"), #selector(quit), icon: StatusChoices.Command.quit.icon)
    }

    @objc private func checkUpdates() {
        showSettings(.general)
        guard (settingsWindow?.delegate as? SettingsSession)?.page == .general else { return }
        if Updater.shared.phase.menuTitle == nil { Updater.shared.check() }
    }
    @objc private func about() { showSettings(.about) }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func restorePins() { panels.restorePins() }
    @objc private func clicked(_ sender: NSMenuItem) {
        if let app = foreground { previous = app }
        if let name = sender.representedObject as? String, let action = Action(rawValue: name) { performAction(action) }
        if let id = sender.representedObject as? UUID, let item = try? store.item(id) { handle(.paste, item: item) }
    }

    func performAction(_ action: Action) {
        if let app = foreground { previous = app }
        // Keep focus until pasteNext has resolved the preview or window selection.
        if action != .shelf && action != .pasteNext { panels.dismiss() }
        if isolated {
            switch action {
            case .selection, .input, .translate, .region, .window, .display, .record, .scroll, .text, .pause, .skip, .settings:
                return
            default: break
            }
        }
        switch action {
        case .shelf:
            if !panels.showing {
                if monitoring { poll() }
                model.openShelf()
                refreshTransferMode()
                panels.hideQuick()
            }
            panels.show(model)
        case .library:
            refreshTransferMode()
            if libraryWindow?.isVisible != true { libraryModel.reload(reset: true) }
            if let window = libraryWindow, window.contentView != nil {
                NSApp.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
            } else {
                libraryWindow = showWindow(libraryWindow, title: L("Stash Library", "Stash 资料库"), size: Library.initialSize, unified: true, content: Library(model: libraryModel))
            }
        case .settings: showSettings()
        case .pause:
            pauseHistory(!clipboard.paused)
            panels.notify(clipboard.paused
                          ? L("Clipboard history paused — copies aren’t saved", "剪贴板记录已暂停，复制的内容不会保存")
                          : L("Clipboard history resumed", "剪贴板记录已恢复"))
        case .skip:
            clipboard.skipNext.toggle()
            panels.notify(clipboard.skipNext
                          ? L("Next copy won’t be saved to history", "下一次复制不会保存到历史")
                          : L("Next copy will be saved as usual", "下一次复制将照常保存"))
        case .selection: translation.translateSelection()
        case .input: translation.open(target: previous)
        case .pasteNext:
            if !model.queue.isEmpty {
                // A missing head must never fall through to a different item.
                if let entry = model.nextForTransfer() { handle(.paste, item: entry, from: model) }
            } else if let entry = panels.review?.item ?? activeModel.selected {
                handle(.paste, item: entry, consumeQueue: false, from: activeModel)
            }
        case .preview, .edit, .pin:
            if let entry = panels.quickItem ?? activeModel.selected {
                panels.hideQuick()
                handle(action == .preview ? .preview : action == .edit ? .edit : .pin, item: entry)
            }
        default:
            if let mode = CaptureMode(rawValue: action.rawValue) {
                panels.hideQuick()
                capture.delay = defaults.integer(forKey: "delay")
                capture.includesCursor = defaults.bool(forKey: "cursor")
                capture.includesShadow = !defaultsValueOff("shadow")
                capture.playsSound = !defaultsValueOff("sound")
                captureTarget = previous
                captureStamp = clipboard.board.changeCount
                // The region picker can switch to recording without another
                // call to performAction. Bind the importer for every entry point.
                let source = captureTarget?.localizedName ?? "Stash"
                capture.saveVideo = { [weak self] url in
                    guard let self else { throw CancellationError() }
                    try await self.receiveMovie(url, source: source)
                }
                capture.start(mode)
            }
        }
    }

    func defaultsValueOff(_ key: String) -> Bool { defaults.object(forKey: key) as? Bool == false }

    private func requestWebPreview(_ item: Entry?, event: NSEvent) -> Bool {
        guard let item, item.kind == .link, store.linkPreviews.canRequest(item) else { return false }
        if !event.isARepeat { store.linkPreviews.request(item, manual: true) }
        return true
    }

    func key(_ event: NSEvent) -> Bool {
        if panels.statusMenu.showing { return panels.statusMenu.key(event) }
        if settingsWindow?.isKeyWindow == true && shortcuts.capture(event) { return true }
        if event.modifierFlags.contains(.command), event.keyCode == 43, NSApp.modalWindow == nil {
            performAction(.settings)
            return true
        }
        let code = event.keyCode
        let flags = event.modifierFlags
        let modifiers = flags.intersection([.command, .option, .control, .shift])
        // A floating pin takes key focus when clicked. Esc or ⌘W closes it.
        if NSApp.modalWindow == nil, let pin = panels.keyPin,
           (code == 53 && modifiers.isEmpty) || (code == 13 && modifiers == .command) {
            panels.closePin(pin)
            return true
        }
        let library = libraryWindow?.isKeyWindow == true
        guard (panels.key || library), let model = library ? libraryModel : self.model,
              model.editingBoard == nil, model.editingFilter == nil,
              NSApp.modalWindow == nil else { return false }
        // A context menu can preview a different item from the one selected
        // behind it. Keep text selection, scrolling and other keys in the panel.
        if let review = panels.review, review.window.isKeyWindow {
            if code == 53 || (code == 49 && modifiers.isEmpty) || (code == 13 && modifiers == .command) {
                panels.closePreview()
            } else if code == 8 && modifiers == .command {
                guard !panels.previewHasSelection else { return false }
                handle(.copy, item: review.item, from: model)
            } else if code == 15 && modifiers == .command {
                return requestWebPreview(review.item, event: event)
            } else if (code == 36 || code == 76) && (modifiers.isEmpty || modifiers == .option) {
                guard !event.isARepeat else { return true }
                handle(modifiers == .option ? .plain : .paste, item: review.item, consumeQueue: false, from: model)
            } else if code == 12 && modifiers == .command {
                if panels.showing { panels.dismiss() } else { quit() }
            } else { return false }
            return true
        }
        let editor = library ? libraryWindow?.firstResponder as? NSTextView : panels.searchEditor
        let editing = editor != nil
        if editor?.hasMarkedText() == true { return false }
        if code == 53 {
            if panels.showingPreview { panels.closePreview() }
            else if !model.query.isEmpty { model.query = "" }
            else if library && model.multi.count > 1 { model.collapseSelection() }
            else if library { libraryWindow?.orderOut(nil); syncActivationPolicy() }
            else { panels.dismiss() }
            return true
        }
        if flags.contains(.command) {
            guard modifiers == .command else { return false }
            // Search is the only field editor here while the board sheet is closed.
            // Leave read-only text selections in the inspector with AppKit.
            if code == 15 && (!editing || editor?.isFieldEditor == true) {
                return requestWebPreview(model.selected, event: event)
            }
            if let n = Int(event.charactersIgnoringModifiers ?? ""), (1...9).contains(n), n <= model.items.count {
                guard !event.isARepeat else { return true }
                handle(.paste, item: model.items[n - 1], from: model); return true
            }
            if code == 3 { NotificationCenter.default.post(name: .init("FocusStashSearch"), object: library); return true }
            if code == 14, let item = model.selected, item.kind.isPicture { handle(.edit, item: item, from: model); return true }
            if code == 8, !editing, let entry = model.selected { handle(.copy, item: entry, from: model); return true }
            if code == 2, let entry = model.selected {
                if !event.isARepeat {
                    let chosen = library ? model.chosenItems : []
                    if chosen.isEmpty { model.modify(entry) { $0.favorite.toggle() } }
                    else { model.toggleFavorite(chosen) }
                }
                return true
            }
            // ⌘⌫ deletes a whole line in the search field.
            if code == 51, !editing, let entry = model.selected {
                if !event.isARepeat { handle(.delete, item: entry, from: model) }
                return true
            }
            if code == 0, library, !editing {
                model.selectAllLoaded()
                return true
            }
            // The Shelf floats over the user's own app, so ⌘W and ⌘Q there mean "go away",
            // not "quit Stash".
            if !library && (code == 13 || code == 12) { panels.dismiss(); return true }
            if code == 12 { quit(); return true }
            return false
        }
        // A selectable inspector is a text view too. Leave its selection
        // and navigation with AppKit instead of moving the library cursor.
        if let editor, !editor.isFieldEditor { return false }
        if code == 36 || code == 76 {
            guard modifiers.isEmpty || modifiers == .option else { return false }
            guard !event.isARepeat else { return true }
            model.performDefault(plain: modifiers == .option)
            return true
        }
        if editing && modifiers.isEmpty && (code == 125 || code == 126) {
            event.window?.makeFirstResponder(nil)
            // Search already highlights the first result; the first ↓ only moves focus onto it.
            let onFirst = model.selected?.id == model.items.first?.id
            if !(code == 125 && onFirst) { model.move(code == 125 ? 1 : -1, vertical: library) }
            return true
        }
        if editing { return false }
        if code == 49, modifiers.isEmpty, let entry = model.selected {
            if !event.isARepeat { handle(.preview, item: entry, from: model) }
            return true
        }
        if code == 51, modifiers.isEmpty, let entry = model.selected {
            if !event.isARepeat { handle(.delete, item: entry, from: model) }
            return true
        }
        if (123...126).contains(code) {
            guard modifiers.isEmpty || (library && modifiers == .shift) else { return false }
            model.move(code == 123 || code == 126 ? -1 : 1, vertical: library && code >= 125,
                       extending: library && flags.contains(.shift))
            // An open Quick Look follows the selection.
            if let shown = panels.review?.item, let entry = model.selected, entry.id != shown.id {
                panels.preview(entry, store: store)
            }
            return true
        }
        if !library, !flags.contains(.control), !flags.contains(.option), let input = event.characters,
           let scalar = input.unicodeScalars.first, !(0xF700...0xF8FF).contains(scalar.value),
           input.rangeOfCharacter(from: Self.searchable.inverted) == nil {
            // The field is not focused yet. Hand it this key so the input method
            // composes it (pinyin) and symbols like # . / start a search too.
            NotificationCenter.default.post(name: .init("FocusStashSearch"), object: false, userInfo: ["key": event])
            return true
        }
        return false
    }

    /// Printable characters that start a Shelf search. Space stays Quick Look.
    private static let searchable = CharacterSet.whitespacesAndNewlines.union(.controlCharacters).inverted

    @objc private func welcome() {
        shortcuts.loadBindings()
        let content = Welcome(permissions: permissionState, shortcuts: shortcuts) { [weak self] enable in
            guard let self else { return }
            self.defaults.set(true, forKey: "welcomed")
            self.defaults.set(!enable, forKey: "paused")
            self.welcomeWindow?.orderOut(nil)
            self.syncActivationPolicy()
            self.begin()
            self.performAction(.shelf)
        }
        welcomeWindow = showWindow(welcomeWindow, title: L("Welcome to Stash", "欢迎使用 Stash"), size: CGSize(width: 570, height: 382), content: content)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        canEndSession(forUpdate: false) ? .terminateNow : .terminateCancel
    }

    func canEndSession(forUpdate: Bool) -> Bool {
        if capture.revealUnsavedCapture() {
            panels.notify(L("Finish the recording or scrolling capture before quitting.",
                            "请先处理录屏或滚动截图，再退出。"))
            return false
        }
        if pendingImages > 0 {
            panels.notify(L("Wait for the screenshot to finish saving.", "请等待截图保存完成。"))
            return false
        }
        guard editor.canEndEditing(forUpdate: forUpdate) else { return false }
        guard let window = settingsWindow, let settings = window.delegate as? SettingsSession else { return true }
        if forUpdate && settings.hasServiceEdits {
            if !isolated { window.makeKeyAndOrderFront(nil) }
            panels.notify(L("Save or discard translation changes before updating.", "请先保存或放弃翻译服务的修改，再更新。"))
            return false
        }
        return settings.canLeave()
    }

    func showSettings(_ page: Page? = nil) {
        if let window = settingsWindow, let session = window.delegate as? SettingsSession, window.contentView != nil {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            if let page { session.select(page) }
            return
        }
        let session = SettingsSession(page: page ?? .general) { [weak self] in
            self?.confirm(L("Discard unsaved changes to the translation service?", "放弃对翻译服务所做的修改？"),
                          label: L("Discard", "放弃修改")) == true
        }
        let content = SettingsView(session: session, cloud: cloud, shortcuts: shortcuts, translation: translation, store: store,
                                   cleanup: { [weak self] in self?.cleanup($0) }, notify: { [weak self] in self?.panels.notify($0) }, permissions: permissionState)
        settingsWindow = showWindow(settingsWindow, title: L("Stash Settings", "Stash 设置"), size: CGSize(width: 1024, height: 782), unified: true, content: content)
        settingsWindow?.delegate = session
    }

    private func showWindow<V: View>(_ old: NSWindow?, title: @autoclosure @escaping () -> String, size: CGSize, unified: Bool = false, content: V) -> NSWindow {
        let frame = FloatingPanel.screen
        let size = CGSize(width: min(size.width, frame.width - 40), height: min(size.height, frame.height - 50))
        let window = old ?? NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: content.stashLocale(in: window, title: title))
        if unified {
            window.styleMask.insert(.fullSizeContentView)
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
            window.isMovableByWindowBackground = true
            host.safeAreaRegions = []
        }
        host.sizingOptions = [.minSize]
        window.contentView = host
        if old == nil {
            // Reopen where the user left it, keyed by a name that doesn't change with the language.
            let name = "Stash." + String(describing: V.self)
            if !window.setFrameUsingName(name) { window.center() }
            window.setFrameAutosaveName(name)
            if !isolated {
                windowCloses.append(NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self, weak window] _ in
                    MainActor.assumeIsolated { self?.syncActivationPolicy(closing: window) }
                })
            }
        }
        if !isolated && NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        return window
    }

    private var windowCloses = [NSObjectProtocol]()

    /// A Dock icon and a ⌘Tab entry while the Library, Settings or Welcome window
    /// is open, so they can't get lost behind other apps; a menu-bar-only app otherwise.
    func syncActivationPolicy(closing: NSWindow? = nil) {
        guard !isolated else { return }
        let open = [libraryWindow, settingsWindow, welcomeWindow].contains { window in
            guard let window, window !== closing else { return false }
            return window.isVisible || window.isMiniaturized
        }
        let policy: NSApplication.ActivationPolicy = open ? .regular : .accessory
        if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
    }

    func confirm(_ message: String, label: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: L("Cancel", "取消"))
        alert.addButton(withTitle: label).hasDestructiveAction = true
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertSecondButtonReturn
    }

    func cleanup(_ all: Bool) {
        if all && !confirm(L("Delete all unpinned history and its local media?", "要删除所有未固定历史及关联的本地媒体吗？"), label: L("Delete", "删除")) { return }
        guard all || Preferences.days > 0 else { return }
        do {
            try store.clean(before: all ? .distantFuture : Date().addingTimeInterval(-86400 * Double(Preferences.days)))
            reloadBrowsers()
        } catch { panels.notify(error.localizedDescription) }
    }
}
