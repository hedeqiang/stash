import AppKit
import SwiftUI
import Testing
@testable import Stash
@testable import StashCapture
@testable import StashEditor

// Offscreen input for Scripts/demo-video.sh. Neither the desktop nor the pasteboard is sampled.
@MainActor @Test func walkthroughFrames() async throws {
    guard let path = ProcessInfo.processInfo.environment["STASH_WALKTHROUGH"], !path.isEmpty else { return }
    _ = NSApplication.shared
    let folder = URL(fileURLWithPath: path)
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defaults.set("dark", forKey: "appearance")
    defer { defaults.removePersistentDomain(forName: suite) }
    try await inChinese {
        let demo = Walkthrough(folder: folder, defaults: defaults)
        let proof = try await demo.capture()
        try await demo.shelf(proof)
        try JSONEncoder().encode(demo.positions).write(to: folder.appendingPathComponent("points.json"))
    }
}

@MainActor private final class Walkthrough {
    let folder: URL
    let defaults: UserDefaults
    var positions = [String: CGPoint]()

    init(folder: URL, defaults: UserDefaults) {
        self.folder = folder
        self.defaults = defaults
    }

    func take(_ view: NSView, _ name: String) throws {
        #expect(view.window?.isVisible == false)
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try #require(bitmap.representation(using: .png, properties: [:]))
            .write(to: folder.appendingPathComponent(name + ".png"))
    }

    // Save the hotspot in the same coordinates as the filmed view, even if the canvas is zoomed.
    func drag(_ name: String, on view: NSView, filming host: NSView, from start: CGPoint, to end: CGPoint,
              steps: Int, flags: NSEvent.ModifierFlags = []) async throws {
        for i in 0...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let u = t * t * (3 - 2 * t)
            let point = CGPoint(x: start.x + (end.x - start.x) * u, y: start.y + (end.y - start.y) * u)
            let type: NSEvent.EventType = i == 0 ? .leftMouseDown : i == steps ? .leftMouseUp : .leftMouseDragged
            let event = try #require(NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil),
                modifierFlags: flags, timestamp: t, windowNumber: view.window?.windowNumber ?? 0,
                context: nil, eventNumber: i, clickCount: 1, pressure: 1))
            if i == 0 {
                view.mouseDown(with: event)
            } else if i == steps {
                view.mouseDragged(with: event)
                view.mouseUp(with: event)
            } else {
                view.mouseDragged(with: event)
            }
            let key = name + String(i)
            let p = view.convert(point, to: host)
            positions[key] = CGPoint(x: p.x, y: host.isFlipped ? p.y : host.bounds.height - p.y)
            try await Task.sleep(for: .milliseconds(i == steps ? 120 : 8))
            try autoreleasepool { try take(host, key) }
        }
    }

    func capture() async throws -> CGImage {
        let image = try #require(Bitmap.load(folder.appendingPathComponent("Desk.png")))
        let size = CGSize(width: 1280, height: 720)
        let picker = CapturePicker(mode: .region, cursor: false, shadow: true)
        picker.record = {}
        picker.shortcutLabel = { $0 == .region ? "⇧⌘4" : nil }
        let overlay = CaptureOverlay(picker: picker, size: size, image: image, candidates: []) { _, _, _ in }
        let panel = CapturePanel()
        panel.setFrame(CGRect(origin: .zero, size: size), display: false)
        panel.contentView = overlay
        defer { panel.contentView = nil; panel.close() }
        try await Task.sleep(for: .milliseconds(100))
        try take(overlay, "Picker")
        try await drag("Crop", on: overlay, filming: overlay, from: CGPoint(x: 160, y: 132),
                       to: CGPoint(x: 1120, y: 588), steps: 36)
        let area = overlay.selection.rect
        #expect(area == CGRect(x: 160, y: 132, width: 960, height: 456))
        return try #require(image.cropping(to: area.applying(.init(scaleX: 2, y: 2))))
    }

    func annotate(_ proof: CGImage, item: Entry, store: History) async throws {
        let session = EditingSession(image: proof, title: item.title, defaults: defaults,
                                     onShare: {}, onTranslate: {}) { image, layers in
            let png = try #require(Bitmap.png(image))
            _ = try store.saveEdit(item.id, replacing: nil, rendered: png, layers: layers,
                                   thumbnail: png, detail: "1920 × 912 · PNG")
        }
        session.width = 7
        let window = EditorController.makeWindow(for: session, size: CGSize(width: 1192, height: 652))
        window.appearance = NSAppearance(named: .darkAqua)
        defer { window.contentView = nil; window.close() }
        let host = try #require(window.contentView)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(160))
        try take(host, "Editor")
        let canvas = try #require(session.canvas)
        let viewport = Viewport(session.renderer.composition, in: canvas.bounds,
                                zoom: session.magnification, pan: session.pan)
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { viewport.point(CGPoint(x: x * 2, y: y * 2)) }
        session.choose(.rectangle)
        try await Task.sleep(for: .milliseconds(100))
        try take(host, "Rectangle")
        try await drag("Box", on: canvas, filming: host, from: point(561, 196), to: point(815, 245), steps: 27)
        session.choose(.arrow)
        try await Task.sleep(for: .milliseconds(110))
        try take(host, "Arrow")
        try await drag("Line", on: canvas, filming: host, from: point(790, 329), to: point(705, 253),
                       steps: 24, flags: .control)
        #expect(session.markup.layers.map(\.tool) == [.rectangle, .arrow])
        session.selection = nil
        try await Task.sleep(for: .milliseconds(90))
        try take(host, "Edited")
        #expect(session.save())
        try await Task.sleep(for: .milliseconds(125))
        try take(host, "Saved")
    }

    func shelf(_ proof: CGImage) async throws {
        let store = try History(root: folder.appendingPathComponent(UUID().uuidString))
        let cover = try Data(contentsOf: folder.appendingPathComponent("Cover.png"))
        try store.insert(Entry(kind: .code, text: "font-family: Georgia;\nline-height: 1.6;", source: "Code", detail: "CSS"))
        try store.insert(Entry(kind: .translation, text: "清晨，薄雾沿着河流升起。", source: "Stash",
                               original: "In the morning, mist rises along the river."))
        try store.insert(Entry(kind: .color, text: "#526E63", source: "取色器"))
        let art = Entry(kind: .image, text: "春季封面", source: "预览", ocr: "Alpine", detail: "1000 × 800")
        try store.insert(art, payload: cover, thumbnail: cover)
        try store.insert(Entry(kind: .text, text: "山谷手记  /  春季特刊\n\n清晨五点，在谷口等第一班渡船。", source: "备忘录"))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1116, height: 352),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        defer { window.contentView = nil; window.close() }
        func mount<V: View>(_ content: V) -> NSView {
            let host = NSHostingView(rootView: content.defaultAppStorage(defaults)
                .background(Color(nsColor: .windowBackgroundColor)))
            host.sizingOptions = []
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            return host
        }
        let model = Browser(store)
        let shelf = mount(Shelf(model: model))
        // Five whole cards fit the opening shot. Keep the same Shelf as it docks.
        try await Task.sleep(for: .milliseconds(140))
        try take(shelf, "Opening")
        window.setContentSize(CGSize(width: 1280, height: 352))
        for i in 0...6 {
            model.query = String("Alpine".prefix(i))
            try await Task.sleep(for: .milliseconds(120))
            try take(shelf, "Shelf\(i)")
        }
        #expect(model.items.map(\.id) == [art.id])
        let original = try #require(Bitmap.png(proof))
        let item = Entry(kind: .screenshot, text: "山谷手记 · 校样", source: "文稿", detail: "1920 × 912")
        try store.insert(item, payload: original, thumbnail: original)
        window.setContentSize(QuickActions.size)
        let quick = mount(QuickActions(model: Browser(store), item: item, shortcut: "⇧⌘V", close: {}))
        try await Task.sleep(for: .milliseconds(110))
        try take(quick, "Quick")
        try await annotate(proof, item: item, store: store)
        let saved = try #require(try store.item(item.id))
        #expect(saved.edited)
        window.setContentSize(CGSize(width: 1280, height: 352))
        let done = mount(Shelf(model: Browser(store)))
        try await Task.sleep(for: .milliseconds(150))
        try take(done, "ShelfDone")
        window.setContentSize(CGSize(width: 800, height: 560))
        let preview = mount(VStack(alignment: .leading) {
            HStack {
                Text(saved.title).bold()
                Spacer()
                Symbol("xmark", "关闭") {}
            }
            EntryPreview(item: saved, store: store, layout: .full)
        }.padding().frame(width: 800, height: 560).background(Stash.Ink.base))
        try await Task.sleep(for: .milliseconds(140))
        try take(preview, "Preview")
    }
}
