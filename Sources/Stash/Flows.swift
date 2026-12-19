import AppKit
import AVFoundation
import StashCapture
import StashEditor

extension App {
    func connectFeatures() {
        capture.onPrivacySettings = { [weak self] screen in
            guard let self, !self.isolated else { return }
            self.permissionState.check()
            self.permissionState.open(screen ? .screen : .accessibility)
            if self.permissionState.failedToOpen {
                self.panels.notify(L("Open System Settings → Privacy & Security.", "请打开系统设置 → 隐私与安全。"))
            }
        }
        capture.shortcutLabel = { [weak self] mode in
            guard let self, let action = Action(rawValue: mode.rawValue), !self.shortcuts.conflicts.contains(action) else { return nil }
            return self.shortcuts.bindings[action]?.label
        }
        translation.onTranslateScreen = { [weak self] in self?.performAction(.translate) }
        translation.shortcutLabels = { [weak self] in
            [Action.selection, .translate, .input].map { action in
                guard let self, !self.shortcuts.conflicts.contains(action) else { return "" }
                return self.shortcuts.bindings[action]?.label ?? ""
            }
        }
        cloud.share.onOpenSettings = { [weak self] in self?.showSettings(.cloud) }
        cloud.share.onCopy = { [weak self] link in
            guard let self else { return }
            if self.writeText(link) { self.panels.notify(L("Private link copied", "临时分享链接已复制")) }
        }
        capture.onImage = { [weak self] image in self?.receive(image) }
        capture.onError = { [weak self] message in self?.panels.notify(message) }
        capture.onText = { [weak self] text in
            guard let self else { return }
            if self.captureStamp == self.clipboard.board.changeCount {
                self.saveText(text)
            } else {
                self.saveText(text, copy: false)
            }
        }
        capture.onTranslation = { [weak self] text in
            guard let self else { return }
            self.translation.open(text: text, target: self.captureTarget, screenshot: true)
        }
        translation.isIgnored = { Preferences.ignored.contains($0.lowercased()) }
        translation.setCopySuspended = { [weak self] in self?.clipboard.suspended = $0 }
        translation.onSave = { [weak self] original, text in
            guard let self else { return }
            do {
                let saved = try self.store.insert(Entry(kind: .translation, text: text, source: "Stash", original: original))
                self.lastTranslation = saved.id
                self.reloadBrowsers()
            } catch { self.panels.notify(error.localizedDescription) }
        }
        translation.onTranslated = { [weak self] in
            if self?.isolated == false { Diagnostics.record(.translation) }
        }
        translation.onCopy = { [weak self] in self?.writeText($0) }
        translation.onPaste = { [weak self] text, target, validate in
            guard let self else { return }
            guard self.pendingPaste == nil else { self.notifyPasteBusy(); return }
            // Count the paste on the saved translation when this is its result.
            let saved = self.lastTranslation.flatMap { try? self.store.item($0) }
            if self.writeText(text) { self.paste(to: target, entry: saved?.text == text ? saved : nil, validate: validate) }
        }
        if !isolated {
            translation.onManageServices = { [weak self] in self?.showSettings(.translate) }
            translation.onRequestAccessibility = model.enablePaste
        }
    }

    @discardableResult
    func writeText(_ text: String) -> Bool {
        clipboard.write(Entry(kind: .text, text: text, source: "Stash"), url: store.root, plain: true)
    }
    func saveText(_ text: String, copy: Bool = true) {
        guard !text.isEmpty else { panels.notify(L("No text detected", "没有识别到文字")); return }
        do {
            try store.insert(Entry(kind: .text, text: text, source: "Stash"))
            if copy { writeText(text) }
            reloadBrowsers()
            panels.notify(copy ? L("Text copied", "文字已复制") : L("Clipboard changed. Text saved to Shelf.", "剪贴板已变化，文字已存入 Shelf。"))
        } catch { panels.notify(error.localizedDescription) }
    }

    func receive(_ image: CGImage) {
        let title = L("Capture ", "截图 ") + Self.timestamp()
        let stamp = captureStamp ?? clipboard.board.changeCount
        let entry = Entry(kind: .screenshot, text: title, source: captureTarget?.localizedName ?? "Stash",
                          detail: "\(image.width) × \(image.height) · PNG")
        pendingImages += 1
        Task {
            defer { pendingImages -= 1 }
            do {
                let (png, thumb) = try await Task.detached(priority: .userInitiated) {
                    let data = try ImageFormat.png.encode(image)
                    return (data, Bitmap.thumbnail(data))
                }.value
                try store.insert(entry, payload: png, thumbnail: thumb)
                if !isolated { Diagnostics.record(.capture) }
                reloadBrowsers(resetShelf: true)
                switch defaults.string(forKey: "afterCapture") ?? "copy" {
                case "save": savePicture(entry, automatic: true)
                case "edit": edit(entry)
                case "pin": panels.pin(entry, store: store)
                case "panel": panels.quickActions(entry, model: model)
                default:
                    var copied = false
                    if stamp == clipboard.board.changeCount {
                        copied = clipboard.write(entry, url: store.url(entry), plain: false)
                    } else {
                        panels.notify(L("Clipboard changed. Capture saved to Shelf.", "剪贴板已变化，截图已保存到 Shelf。"))
                    }
                    // Already on the clipboard: the panel says so instead of offering Copy again.
                    panels.quickActions(entry, model: model, copied: copied)
                }
                indexImage(entry)
            } catch { panels.notify(error.localizedDescription) }
        }
    }

    // Capture owns the temporary export and the original recording. Only
    // acknowledge the export once the library owns an independent movie.
    func receiveMovie(_ url: URL, source: String) async throws {
        try Task.checkCancellation()
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let seconds = try await asset.load(.duration).seconds
        guard !tracks.isEmpty, seconds.isFinite, seconds > 0, seconds < Double(Int.max) else {
            throw StorageError(L("The recording has no playable video.", "录屏中没有可播放的视频。"))
        }
        // Keep the duration first. Cards read it from the start of the detail.
        var pixels = ""
        if let track = tracks.first, let natural = try? await track.load(.naturalSize),
           let transform = try? await track.load(.preferredTransform) {
            let size = CGRect(origin: .zero, size: natural).applying(transform).size
            let width = Int(abs(size.width).rounded()), height = Int(abs(size.height).rounded())
            if width > 0 && height > 0 { pixels = "\(width) × \(height) · " }
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 480, height: 480)
        let image = try? await generator.image(at: .zero).image
        let duration = Int(seconds)
        let detail = String(format: "%d:%02d · ", duration/60, duration%60) + pixels + "MP4"
        let movie = Entry(kind: .recording, text: L("Recording ", "录屏 ") + Self.timestamp(),
                          source: source, detail: detail)
        try Task.checkCancellation()
        try store.insert(movie, movie: url, thumbnail: image.flatMap(Bitmap.png))
        if !isolated { Diagnostics.record(.recording) }
        reloadBrowsers(resetShelf: true)
        panels.notify(L("Recording saved to Shelf", "录屏已存入 Shelf"))
    }

    static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return formatter.string(from: Date())
    }

    func indexImage(_ item: Entry, then action: ItemAction? = nil, consumeQueue: Bool = true) {
        let target = previous
        let change = action == nil ? nil : clipboard.board.changeCount
        let file = store.url(item)
        let stamp = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        Task {
            do {
                guard let image = Bitmap.load(file) else { throw StorageError(L("Image unavailable", "图片无法打开")) }
                let text = try await CaptureController.recognize(image)
                guard var current = try store.item(item.id), store.url(current) == file,
                      stamp == (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) else { return }
                current.ocr = text
                try store.update(current)
                reloadBrowsers()
                if let action {
                    // Only a paste has a destination that can change while text is read.
                    let pasting = action == .paste || action == .plain
                    guard !pasting || (change == clipboard.board.changeCount && previous?.processIdentifier == target?.processIdentifier &&
                          (foreground == nil || foreground?.processIdentifier == target?.processIdentifier)) else {
                        panels.notify(L("Target changed. Text is available on Shelf.", "目标已改变，识别结果已保存在 Shelf。"))
                        return
                    }
                    if text.isEmpty { panels.notify(L("No text detected", "没有识别到文字")) }
                    else { handle(action, item: current, consumeQueue: consumeQueue) }
                }
            } catch { if action != nil { panels.notify(error.localizedDescription) } }
        }
    }

    /// `browser` is where the command came from. Only the Library can act on a multiple selection.
    func handle(_ action: ItemAction, item: Entry, consumeQueue: Bool = true, from browser: Browser? = nil) {
        if (action == .paste || action == .plain) && pendingPaste != nil {
            notifyPasteBusy()
            return
        }
        // Delete asks first. Keep the Shelf open behind the confirmation.
        if action != .preview && action != .delete { panels.dismiss() }
        switch action {
        case .paste, .plain, .copy:
            if action == .plain && item.kind.isPicture && item.ocr.isEmpty {
                indexImage(item, then: .plain, consumeQueue: consumeQueue)
                return
            }
            guard clipboard.write(item, url: store.url(item), plain: action == .plain) else {
                if item.kind == .file {
                    panels.notify(L("Some files are unavailable. Use ⌥Return for paths only.",
                                    "部分文件不可用。需要原路径时可按 ⌥Return。"))
                } else {
                    panels.notify(L("Unable to copy this item", "无法复制此条目"))
                }
                return
            }
            if action == .copy { panels.notify(L("Copied", "已复制")); return }
            // The queue lives on the Shelf, whichever window sent the item.
            if (browser ?? model).transfer == .copy {
                if consumeQueue { model.queue.removeAll { $0 == item.id } }
                countUse(item)
                panels.notify(L("Copied · press ⌘V to paste", "已复制，按 ⌘V 粘贴"))
            } else {
                paste(to: previous, entry: item, consumeQueue: consumeQueue)
            }
        case .edit: edit(item)
        case .save: savePicture(item, automatic: false)
        case .pin: panels.pin(item, store: store)
        case .preview: panels.preview(item, store: store)
        case .translate, .ocr:
            if isolated && action == .translate { return }
            // The panel or a pin may hold the entry from before background OCR finished.
            let item = (try? store.item(item.id)) ?? item
            if item.kind.isPicture && item.ocr.isEmpty {
                panels.notify(L("Reading text on this Mac…", "正在本机识别文字…"))
                indexImage(item, then: action)
                return
            }
            let text = item.kind.isPicture ? item.ocr : item.text
            if action == .translate { translation.open(text: text, target: previous, screenshot: item.kind.isPicture) }
            else { saveText(text) }
        case .delete:
            let source = browser ?? model!
            let ids: Set<UUID> = source.library && source.multi.contains(item.id) ? source.multi : [item.id]
            let message = ids.count == 1
                ? L("Delete this item and its local media?", "要删除此条目及关联的本地媒体吗？")
                : L("Delete \(ids.count) items and their local media?", "要删除 \(ids.count) 个条目及关联的本地媒体吗？")
            if confirm(message, label: L("Delete", "删除")) {
                do {
                    try store.delete(ids)
                    source.multi.removeAll()
                    reloadBrowsers()
                } catch { panels.notify(error.localizedDescription) }
            }
            panels.refocusShelf()
        case .share:
            guard !isolated else { return }
            guard let current = try? store.item(item.id), current.kind.isPicture || current.kind == .recording else { return }
            cloud.share.share(file: store.url(current))
        }
    }

    private func notifyPasteBusy() {
        panels.notify(L("Still pasting the previous item", "正在粘贴上一条，请稍候"))
    }

    func paste(to target: NSRunningApplication?, entry: Entry? = nil, consumeQueue: Bool = false,
               validate: @escaping @MainActor () -> Bool = { true }) {
        let fallback = AXIsProcessTrusted() || isolated
            ? L("Copied · press ⌘V to paste.", "已复制，按 ⌘V 粘贴。")
            : L("Copied · press ⌘V to paste. Check Accessibility in Settings → Privacy.", "已复制，按 ⌘V 粘贴。可在设置 → 隐私中检查辅助功能权限。")
        guard !isolated, AXIsProcessTrusted(), let target, !target.isTerminated,
              target.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            if consumeQueue, let entry { model.queue.removeAll { $0 == entry.id } }
            if let entry { countUse(entry) }
            panels.notify(fallback)
            return
        }
        let board = clipboard.board
        let stamp = board.changeCount
        let delivery = PasteDelivery(
            focus: {
                guard let front = NSWorkspace.shared.frontmostApplication else { return .elsewhere }
                if front.processIdentifier == ProcessInfo.processInfo.processIdentifier { return .stash }
                return front.processIdentifier == target.processIdentifier && target.isActive ? .destination : .elsewhere
            },
            unchanged: { board.changeCount == stamp },
            allowed: { !target.isTerminated && AXIsProcessTrusted() },
            validate: validate,
            activate: { _ = target.activate() },
            send: {
                guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: true),
                      let up = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: false) else { return false }
                down.flags = .maskCommand
                up.flags = .maskCommand
                down.postToPid(target.processIdentifier)
                up.postToPid(target.processIdentifier)
                return true
            })
        deliver(delivery, entry: entry, consumeQueue: consumeQueue)
    }

    func deliver(_ delivery: PasteDelivery, entry: Entry?, consumeQueue: Bool) {
        guard pendingPaste == nil else { notifyPasteBusy(); return }
        pendingPaste = Task { [weak self] in
            let outcome = await delivery.perform()
            guard let self else { return }
            defer { pendingPaste = nil }
            guard !Task.isCancelled else { return }
            switch outcome {
            case .sent:
                if consumeQueue, let entry { model.queue.removeAll { $0 == entry.id } }
                if !isolated { Diagnostics.record(.paste) }
                if let entry { countUse(entry) }
            case .targetChanged:
                panels.notify(L("Input target changed. Check the destination before pressing ⌘V.",
                                "原输入位置已变化或无法核对，请确认后按 ⌘V 粘贴。"))
            case .contentChanged:
                panels.notify(L("Clipboard changed. Paste cancelled.", "剪贴板已变化，已取消粘贴。"))
            case .unavailable:
                panels.notify(L("Automatic paste unavailable. Press ⌘V to paste.", "无法自动粘贴，请按 ⌘V 粘贴。"))
            }
        }
    }

    /// "Pasted" counts every time Stash hands an item to another app: an
    /// automatic paste, or a copy that stands in for it without Accessibility.
    func countUse(_ entry: Entry) {
        do {
            guard var current = try store.item(entry.id) else { return }
            current.pastes += 1
            try store.update(current)
            reloadBrowsers()
        } catch { panels.notify(error.localizedDescription) }
    }

    func edit(_ item: Entry) {
        do {
            guard let current = try store.item(item.id), current.kind.isPicture else {
                throw StorageError(L("Original deleted", "原图已删除"))
            }
            var base = try store.editLayers(for: current)
            guard let image = Bitmap.load(store.url(current, current.filename)) else {
                throw StorageError(L("Image unavailable", "图片无法打开"))
            }
            let action: (ItemAction) -> Void = { [weak self] kind in
                guard let self, let latest = try? self.store.item(current.id) else { return }
                self.handle(kind, item: latest)
            }
            editor.open(image: image, layers: base, title: current.title, key: current.id,
                        onShare: { action(.share) }, onTranslate: { action(.translate) }) { [weak self] flattened, layers in
                guard let self else { throw CocoaError(.userCancelled) }
                let data = try ImageFormat.png.encode(flattened)
                guard let thumbnail = Bitmap.thumbnail(data) else { throw CocoaError(.fileWriteUnknown) }
                let saved = try self.store.saveEdit(item.id, replacing: base, rendered: data, layers: layers,
                                                    thumbnail: thumbnail,
                                                    detail: "\(flattened.width) × \(flattened.height) · PNG")
                base = layers
                self.reloadBrowsers(resetShelf: true)
                self.indexImage(saved)
                // The editor confirms the save in its own window.
            }
        } catch { panels.notify(error.localizedDescription) }
    }

    func savePicture(_ item: Entry, automatic: Bool) {
        let format = Preferences.format
        do {
            guard var image = Bitmap.load(store.url(item)) else { throw StorageError(L("Image unavailable", "图片无法打开")) }
            if defaultsValueOff("retina"), let resized = Self.half(image) { image = resized }
            let ext = format.contentType.preferredFilenameExtension ?? format.rawValue
            let base = "Stash " + Self.timestamp()
            let url: URL
            if automatic {
                let folder = Preferences.folder
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                url = folder.appendingPathComponent(base + "-" + item.id.uuidString.prefix(6)).appendingPathExtension(ext)
            } else {
                let dialog = NSSavePanel()
                dialog.allowedContentTypes = [format.contentType]
                dialog.directoryURL = Preferences.folder
                dialog.nameFieldStringValue = base + "." + ext
                NSApp.activate(ignoringOtherApps: true)
                guard dialog.runModal() == .OK, let destination = dialog.url else { return }
                url = destination
            }
            try format.encode(image).write(to: url, options: .atomic)
            panels.notify(L("Saved ", "已保存 ") + url.lastPathComponent)
        } catch { panels.notify(error.localizedDescription) }
    }

    static func half(_ image: CGImage) -> CGImage? {
        let width = max(1, image.width / 2), height = max(1, image.height / 2)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}
