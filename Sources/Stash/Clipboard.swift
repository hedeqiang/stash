import AppKit
import ImageIO
import UniformTypeIdentifiers

/// A Library window may have to yield focus back to the invoking application.
/// A nonactivating Shelf must never reclaim focus from a third application.
@MainActor
struct PasteDelivery {
    enum Focus { case stash, destination, elsewhere }
    enum Outcome { case sent, contentChanged, targetChanged, unavailable }

    let focus: () -> Focus
    let unchanged: () -> Bool
    let allowed: () -> Bool
    let validate: @MainActor () -> Bool
    let activate: () -> Void
    let send: () -> Bool

    func perform(wait: @MainActor () async -> Void = { try? await Task.sleep(for: .milliseconds(25)) }) async -> Outcome {
        guard unchanged() else { return .contentChanged }
        guard !Task.isCancelled, allowed() else { return .unavailable }
        let origin = focus()
        guard origin != .elsewhere, validate() else { return .targetChanged }
        // Accessibility validation can take time. Check again before changing focus.
        guard unchanged() else { return .contentChanged }
        guard allowed(), !Task.isCancelled else { return .unavailable }
        guard focus() == origin else { return .targetChanged }
        if origin == .stash { activate() }
        for _ in 0..<16 {
            await wait()
            guard unchanged() else { return .contentChanged }
            guard !Task.isCancelled, allowed() else { return .unavailable }
            switch focus() {
            case .stash where origin == .stash: continue
            case .stash: return .targetChanged
            case .elsewhere: return .targetChanged
            case .destination:
                guard validate() else { return .targetChanged }
                guard unchanged() else { return .contentChanged }
                guard allowed(), !Task.isCancelled else { return .unavailable }
                guard focus() == .destination else { return .targetChanged }
                return send() ? .sent : .unavailable
            }
        }
        return .targetChanged
    }
}

private enum CopiedLink {
    static let name = NSPasteboard.PasteboardType("public.url-name")
    private static let webTitles = NSPasteboard.PasteboardType("WebURLsWithTitlesPboardType")

    static func address(_ text: String?) -> String? {
        guard let value = text?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.contains(where: \.isWhitespace), let url = URL(string: value),
              ["http", "https"].contains(url.scheme?.lowercased()), url.host?.isEmpty == false else { return nil }
        return value
    }

    static func title(_ raw: String?) -> String? {
        guard let raw, raw.utf8.count <= 4096 else { return nil }
        // Preserve emoji sequences while removing directional overrides and hidden controls.
        let visible = raw.unicodeScalars.filter {
            $0.properties.isWhitespace || $0.value == 0x200D ||
                ($0.properties.generalCategory != .control && $0.properties.generalCategory != .format)
        }
        let clean = String(visible).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard Entry.safeLabel(clean) != nil, address(clean) == nil else { return nil }
        return String(clean.prefix(240))
    }

    // Safari stores parallel arrays of addresses and titles under a legacy pasteboard name.
    private static func safariLink(_ board: NSPasteboard) -> (url: String, title: String?)? {
        guard board.types?.contains(webTitles) == true, let data = board.data(forType: webTitles),
              data.count <= 64 * 1024,
              let rows = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [[String]],
              rows.count == 2, rows[0].count == 1, rows[1].count == 1,
              let url = address(rows[0][0]) else { return nil }
        return (url, title(rows[1][0]))
    }

    static func read(_ board: NSPasteboard, text: String?, url: String?) -> (url: String, title: String)? {
        let safari = safariLink(board)
        let named = title(board.string(forType: name))
        guard url != nil || safari != nil || named != nil,
              let link = address(url ?? safari?.url ?? text) else { return nil }
        let label = named ?? (safari?.url == link ? safari?.title : nil)
        if let text, !text.isEmpty, text.trimmingCharacters(in: .whitespacesAndNewlines) != link {
            // A selection can include its source URL. Only use a distinct string as
            // a title if it matches the label or is a standalone plain link label.
            guard let candidate = title(text) else { return nil }
            if let label {
                guard candidate == label else { return nil }
            } else {
                guard url != nil, !text.contains(where: \.isNewline), text.count <= 240,
                      board.availableType(from: [.rtf, .rtfd, .html]) == nil else { return nil }
            }
            return (link, candidate)
        }
        if let text, !text.isEmpty { return (text, label ?? "") }
        return (url ?? link, label ?? "")
    }
}

/// Keep the native pasteboard color and its textual representation in sync.
struct ClipboardColor: Equatable {
    let red: Int
    let green: Int
    let blue: Int
    let alpha: Int

    init?(hex raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.first == "#" else { return nil }
        var digits = String(text.dropFirst())
        if digits.count == 3 || digits.count == 4 { digits = digits.map { "\($0)\($0)" }.joined() }
        if digits.count == 6 { digits += "FF" }
        guard digits.count == 8, digits.allSatisfy(\.isHexDigit), let value = UInt32(digits, radix: 16) else { return nil }
        red = Int(value >> 24)
        green = Int(value >> 16 & 255)
        blue = Int(value >> 8 & 255)
        alpha = Int(value & 255)
    }

    init?(_ input: NSColor) {
        guard let color = input.usingColorSpace(.sRGB) else { return nil }
        let parts = [color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent]
        guard parts.allSatisfy(\.isFinite) else { return nil }
        let values = parts.map { Int((min(1, max(0, $0)) * 255).rounded()) }
        red = values[0]
        green = values[1]
        blue = values[2]
        alpha = values[3]
    }

    var hex: String {
        String(format: "#%02X%02X%02X", red, green, blue) + (alpha == 255 ? "" : String(format: "%02X", alpha))
    }

    var native: NSColor {
        NSColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255,
                blue: CGFloat(blue) / 255, alpha: CGFloat(alpha) / 255)
    }
    var encoded: Data? { native.pasteboardPropertyList(forType: .color) as? Data }
}

struct ClipboardValue {
    var entry: Entry
    var payload: Data?

    static let privateTypes: Set<String> = [
        "org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType",
        "org.nspasteboard.AutoGeneratedType", "com.agilebits.onepassword",
        "de.petermaurer.TransientPasteboardType", "com.typeit4me.clipping",
        "Pasteboard generator type", "com.apple.is-remote-clipboard-concealed"
    ]
    static let defaultIgnored = [
        "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop",
        "com.apple.Passwords", "com.lastpass.LastPass", "com.dashlane.dashlanephonefinal",
        "com.apple.keychainaccess"
    ]

    static func classify(_ text: String) -> Kind {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if ClipboardColor(hex: value) != nil { return .color }
        if CopiedLink.address(value) != nil { return .link }
        if value.range(of: #"^(?:[\$>]?\s*(?:git |npm |swift |brew |func |import |let |var |def |const |class |SELECT |sudo |curl )|#!)"#, options: .regularExpression) != nil { return .code }
        return .text
    }

    /// Finder references are links to the original files. Never replace an
    /// unavailable group with a partial set or accidentally paste its paths.
    static func files(at manifest: URL) -> [URL]? {
        guard let data = try? Data(contentsOf: manifest),
              let urls = try? JSONDecoder().decode([URL].self, from: data), !urls.isEmpty,
              urls.allSatisfy({ $0.isFileURL && FileManager.default.fileExists(atPath: $0.path) })
        else { return nil }
        return urls
    }

    /// An opt-in heuristic for copied text. Limit work on long documents and never
    /// classify an ordinary number embedded in prose without a verification cue.
    static func looksLikeVerificationCode(_ text: String) -> Bool {
        guard text.utf8.prefix(2049).count <= 2048 else { return false }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.range(of: #"^(?:\d{4,8}|\d{3}[\p{Zs}-]\d{3})$"#, options: .regularExpression) != nil {
            return true
        }
        let cue = #"验证码|驗證碼|校验码|校驗碼|动态码|動態碼|动态口令|動態口令|登录码|登入碼|一次性密码|一次性密碼|"#
            + #"\b(?:otp|2fa|passcode|one[ -]?time (?:password|code|passcode)|(?:your|verification|security|login|sign[ -]?in|authentication) code)\b"#
        guard value.range(of: cue, options: [.regularExpression, .caseInsensitive]) != nil else { return false }
        // Include codes such as A7F92B, but not words or substrings of long identifiers.
        let token = #"(?<![a-z0-9])(?:(?:\d{2}\p{Zs}){2}\d{2}|\d{3}[\p{Zs}-]\d{3}|(?=[a-z0-9]{0,7}\d)[a-z0-9]{4,8})(?![a-z0-9])"#
        return value.range(of: token, options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func read(_ board: NSPasteboard, source: String, ignored: Set<String> = [],
                     ignoreVerificationCodes: Bool = false) -> ClipboardValue? {
        let types = Set((board.types ?? []).map(\.rawValue))
        guard types.isDisjoint(with: privateTypes) else { return nil }
        let origin = NSPasteboard.PasteboardType("org.nspasteboard.source")
        let items = board.pasteboardItems ?? []
        for item in items {
            guard privateTypes.isDisjoint(with: item.types.map(\.rawValue)) else { return nil }
            if item.types.contains(origin) {
                guard let name = item.string(forType: origin), !ignored.contains(name.lowercased()) else { return nil }
            }
        }
        func value(_ kind: Kind, _ text: String, _ data: Data? = nil) -> ClipboardValue {
            ClipboardValue(entry: Entry(kind: kind, text: text, source: source), payload: data)
        }
        if types.contains(NSPasteboard.PasteboardType.fileURL.rawValue),
           let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            return value(.file, urls.map(\.path).joined(separator: "\n"), try? JSONEncoder().encode(urls))
        }
        if types.contains(NSPasteboard.PasteboardType.color.rawValue),
           let native = NSColor(from: board), let color = ClipboardColor(native) {
            return value(.color, color.hex)
        }
        if let imageType = board.availableType(from: [.png, .tiff]) ?? items.first?.types.first(where: {
            UTType($0.rawValue)?.conforms(to: .image) == true
        }) {
            guard let data = board.data(forType: imageType), let image = Bitmap.load(data) else { return nil }
            var result = value(.image, L("Copied image", "复制的图片"), Bitmap.png(image))
            result.entry.detail = "\(image.width) × \(image.height) · PNG"
            return result.payload == nil ? nil : result
        }
        let rtf = board.data(forType: .rtf)
        let plain = board.string(forType: .string)
        let text = plain ?? rtf.flatMap { NSAttributedString(rtf: $0, documentAttributes: nil)?.string }
        if ignoreVerificationCodes {
            if let text, looksLikeVerificationCode(text) { return nil }
            // AppKit joins multiple strings. Check individual items, including any
            // rich payload that would be retained alongside a different plain label.
            for item in items {
                if items.count > 1, let part = item.string(forType: .string),
                   looksLikeVerificationCode(part) { return nil }
                if items.count > 1 || plain != nil, let data = item.data(forType: .rtf),
                   let rich = NSAttributedString(rtf: data, documentAttributes: nil),
                   looksLikeVerificationCode(rich.string) { return nil }
            }
        }
        let url = board.string(forType: .URL)
        if items.count == 1, let link = CopiedLink.read(board, text: text, url: url) {
            var result = value(.link, link.url)
            result.entry.detail = link.title
            return result
        }
        let raw = text ?? url
        if let rtf, let raw { return value(.rich, raw, rtf) }
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return value(classify(raw), raw)
    }
}

enum Bitmap {
    static func load(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
    static func load(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
    static func png(_ image: CGImage) -> Data? {
        NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
    static func thumbnail(_ data: Data) -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 500,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return png(image)
    }
}

@MainActor
final class Clipboard {
    let board: NSPasteboard
    private var stamp: Int
    private var pending: (name: String, bundle: String)?
    var paused = false {
        didSet { reset() }
    }
    // A previous copy may still be waiting for the next timer tick when the
    // shortcut is pressed. Only a change after that press consumes the skip.
    private var skipAfter: Int?
    var skipNext: Bool {
        get { skipAfter != nil }
        set {
            guard newValue != skipNext else { return }
            let current = board.changeCount
            if newValue {
                skipAfter = current
            } else {
                // Cancelling after a copy must not expose it to the next poll.
                if current != skipAfter, current != stamp {
                    stamp = current
                    pending = nil
                }
                skipAfter = nil
            }
        }
    }
    var suspended = false {
        didSet { if !suspended { reset() } }
    }
    init(board: NSPasteboard = .general) {
        self.board = board
        stamp = board.changeCount
    }

    // Scrollbars, menu tracking and drags can hold the run loop outside its
    // default mode for seconds. Continue sampling, but stay out of modal alerts.
    static func monitor(_ tick: @escaping @MainActor () -> Void) -> Timer {
        let timer = Timer(timeInterval: 0.25, repeats: true) { _ in
            MainActor.assumeIsolated { tick() }
        }
        timer.tolerance = 0.04
        RunLoop.main.add(timer, forMode: .default)
        RunLoop.main.add(timer, forMode: .eventTracking)
        return timer
    }

    var hasPending: Bool { pending != nil }
    var changed: Bool { board.changeCount != stamp }
    func reset() { stamp = board.changeCount; pending = nil }

    // In on-demand mode only observe the change counter and source. Never assign
    // a past copy to whichever app happens to be frontmost when Shelf opens.
    func observe(source: String, bundle: String, ignored: Bool) {
        guard changed else { return }
        reset()
        guard !paused, !suspended else { return }
        if let skipAfter, stamp != skipAfter { self.skipAfter = nil; return }
        guard !ignored else { return }
        pending = (source, bundle)
    }

    func consume(ignored: Set<String> = [], ignoreVerificationCodes: Bool = false) -> ClipboardValue? {
        guard let pending else { return nil }
        self.pending = nil
        guard !paused, !suspended, !changed, !ignored.contains(pending.bundle) else { return nil }
        let value = ClipboardValue.read(board, source: pending.name, ignored: ignored,
                                        ignoreVerificationCodes: ignoreVerificationCodes)
        return !changed ? value : nil
    }

    func poll(source: String, ignored: Bool) -> ClipboardValue? {
        observe(source: source, bundle: "", ignored: ignored)
        return consume()
    }

    @discardableResult
    func write(_ item: Entry, url: URL, plain: Bool) -> Bool {
        let before = board.changeCount
        defer { if board.changeCount != before { reset() } }
        if !plain {
            if item.kind == .file {
                guard let urls = ClipboardValue.files(at: url) else { return false }
                board.clearContents()
                return board.writeObjects(urls as [NSURL])
            }
            if item.kind == .recording {
                guard FileManager.default.fileExists(atPath: url.path) else { return false }
                board.clearContents()
                return board.writeObjects([url as NSURL])
            }
            if item.kind.isPicture || item.kind == .rich {
                guard let data = try? Data(contentsOf: url) else { return false }
                board.clearContents()
                if item.kind.isPicture { return board.setData(data, forType: .png) }
                guard board.setData(data, forType: .rtf) else { return false }
                return board.setString(item.text, forType: .string)
            }
        }
        let text = item.kind.isPicture ? item.ocr : item.text
        guard !text.isEmpty else { return false }
        board.clearContents()
        if !plain, item.kind == .color, let data = ClipboardColor(hex: text)?.encoded {
            board.setData(data, forType: .color)
        }
        if !plain && item.kind == .link {
            board.setString(text, forType: .URL)
            if let title = CopiedLink.title(item.detail) { board.setString(title, forType: CopiedLink.name) }
        }
        return board.setString(text, forType: .string)
    }
}
