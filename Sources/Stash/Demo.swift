import AppKit

extension App {
    // Isolated data for UI checks. Never sample the general pasteboard to populate a demo.
    func populateDemo() throws {
        let work = Board(name: L("Bug reports", "问题反馈"), color: 0)
        try store.save(work)
        try store.save(Board(name: L("Design refs", "设计参考"), color: 1))
        try store.save(Board(name: L("Snippets", "代码片段"), color: 2))
        let samples: [Entry] = [
            Entry(kind: .text, text: L("Ship the onboarding fix before Thursday’s review, then tag design on the empty-state copy.", "周四评审前修复首次引导的问题，再请设计同事确认空状态文案。"), source: L("Notes", "备忘录"), boards: [work.id]),
            Entry(kind: .translation, text: "重新联网后，离线编辑会自动合并。", source: "Docs", original: "Offline edits now merge automatically when you reconnect."),
            Entry(kind: .link, text: "https://example.org/release", source: "Safari", detail: L("Release checklist", "发布检查清单")),
            Entry(kind: .code, text: "git switch -c\n    fix/onboarding\nnpm run test\n    -- --watch", source: "Terminal"),
            Entry(kind: .color, text: "#5B8DEF", source: L("Picker", "取色器")),
            Entry(kind: .text, text: L("Polish release notes", "整理发布说明"), source: "Pages", favorite: true)
        ]
        for (i, var entry) in samples.enumerated() {
            entry.date = Date().addingTimeInterval(-Double(i+1)*120)
            try store.insert(entry)
        }
        let image = NSImage(size: CGSize(width: 560, height: 360), flipped: false) { rect in
            NSColor(white: 0.98, alpha: 1).setFill(); rect.fill()
            NSColor.darkGray.setFill(); NSRect(x: 24, y: 306, width: 245, height: 26).fill()
            NSColor(white: 0.86, alpha: 1).setFill(); NSRect(x: 24, y: 24, width: 135, height: 258).fill()
            for i in 0..<4 { NSRect(x: 190, y: 270 - i * 28, width: 290 - i * 33, height: 12).fill() }
            NSColor.systemOrange.setFill(); NSRect(x: 190, y: 24, width: 150, height: 44).fill()
            return true
        }
        if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil), let png = Bitmap.png(cg) {
            try store.insert(Entry(kind: .screenshot, text: L("Release notes", "发布说明"), source: "Figma", ocr: "Release notes", detail: "\(cg.width) × \(cg.height)"), payload: png, thumbnail: Bitmap.thumbnail(png))
        }
    }
}
