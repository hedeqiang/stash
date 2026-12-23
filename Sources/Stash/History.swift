import AppKit
import CryptoKit
import SQLite3

enum Kind: String, CaseIterable, Codable {
    case screenshot, image, recording, text, rich, code, translation, link, color, file

    var title: String {
        switch self {
        case .screenshot: L("Screenshot", "截图")
        case .image: L("Image", "图片")
        case .recording: L("Recording", "录屏")
        case .text: L("Text", "文本")
        case .rich: L("Rich text", "富文本")
        case .code: L("Code", "代码")
        case .translation: L("Translation", "翻译")
        case .link: L("Link", "链接")
        case .color: L("Color", "颜色")
        case .file: L("Files", "文件")
        }
    }

    var isPicture: Bool { self == .screenshot || self == .image }
    var isCapture: Bool { self == .screenshot || self == .recording }
    var isText: Bool { [.text, .rich, .code].contains(self) }
}

struct Entry: Identifiable, Codable, Equatable {
    var id = UUID()
    var date = Date()
    var kind: Kind
    var text: String
    var source: String
    var original = ""
    var ocr = ""
    var detail = ""
    var favorite = false
    var pastes = 0
    var boards = Set<UUID>()
    var edited = false
    var filename: String {
        switch kind {
        case .recording: "clip.mp4"
        case .file: "urls.json"
        case .rich: "content.rtf"
        default: "original.png"
        }
    }
    var displayFile: String { edited ? "rendered.png" : filename }
    var search: String {
        var fields = [text, original, source, ocr, detail]
        if kind == .link && detail.isEmpty { fields.append(displayTitle) }
        return fields.joined(separator: " ").lowercased()
    }
    var title: String {
        if kind == .file, let path = text.split(maxSplits: 1, whereSeparator: \.isNewline).first {
            return URL(fileURLWithPath: String(path)).lastPathComponent
        }
        // A grid can ask for this several times per card. Never split the whole clipboard payload.
        let first = text.drop(while: \.isNewline).prefix(96).prefix(while: { !$0.isNewline })
        return first.isEmpty ? kind.title : String(first)
    }
}

struct Board: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var color: Int

    var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    func hasSameName(as other: Board) -> Bool {
        trimmedName.localizedCaseInsensitiveCompare(other.trimmedName) == .orderedSame
    }
}

struct StorageError: LocalizedError {
    let errorDescription: String?
    init(_ reason: String) { errorDescription = reason }
}

// The connection and its files are owned by the caller's serial executor.
final class History {
    @MainActor lazy var linkPreviews = LinkPreviews()
    var didDelete: ((Set<UUID>) -> Void)?
    let root: URL
    private let thumbnails: NSCache<NSUUID, NSImage> = {
        let cache = NSCache<NSUUID, NSImage>()
        cache.countLimit = 128
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()
    private var db: OpaquePointer?
    private var needsCheckpoint = false
    private let files = FileManager.default
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var previousPage = [Int64: (bytes: Data, entry: Entry)]()
    private var cachedCounts: (revision: Int32, values: [Filter: Int])?

    init(root: URL) throws {
        self.root = root
        try files.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard sqlite3_open(root.appendingPathComponent("history.sqlite").path, &db) == SQLITE_OK else { throw error }
        try run("PRAGMA secure_delete = ON")
        try run("PRAGMA journal_mode = WAL")
        try run("CREATE TABLE IF NOT EXISTS entries(id TEXT UNIQUE, stamp REAL, digest TEXT, data BLOB, pinned INTEGER)")
        try run("CREATE INDEX IF NOT EXISTS by_date ON entries(stamp DESC)")
        try run("CREATE INDEX IF NOT EXISTS by_digest ON entries(digest)")
        // The JSON payload stays compatible with existing databases. SQLite can narrow the
        // candidate set before Swift decodes even a single entry.
        try run("CREATE INDEX IF NOT EXISTS by_kind ON entries(json_extract(CAST(data AS TEXT), '$.kind'), stamp DESC)")
        try run("CREATE INDEX IF NOT EXISTS by_source ON entries(json_extract(CAST(data AS TEXT), '$.source'), stamp DESC)")
        try run("CREATE INDEX IF NOT EXISTS by_favorite ON entries(stamp DESC) WHERE json_extract(CAST(data AS TEXT), '$.favorite')=1")
        try run("CREATE INDEX IF NOT EXISTS by_ocr ON entries(stamp DESC) WHERE json_extract(CAST(data AS TEXT), '$.ocr')!=''")
        try run("CREATE VIRTUAL TABLE IF NOT EXISTS search USING fts5(body, tokenize='unicode61')")
        try run("CREATE TABLE IF NOT EXISTS boards(id TEXT PRIMARY KEY, data BLOB)")
        try run("CREATE TABLE IF NOT EXISTS smart_filters(id TEXT PRIMARY KEY, data BLOB NOT NULL)")
        try run("CREATE TABLE IF NOT EXISTS committed_imports(id TEXT PRIMARY KEY)")
        // SQLite's secure_delete pragma alone does not remove old FTS5 tokens.
        var protected = false
        try run("SELECT 1 FROM search_config WHERE k='secure-delete' AND v=1") { _ in protected = true }
        if !protected {
            try transaction {
                try run("INSERT INTO search(search) VALUES('rebuild')")
                try run("INSERT INTO search(search,rank) VALUES('secure-delete',1)")
            }
        }
        // Favorites are protected from retention like pinboard items. Rows saved by
        // older versions only flagged pinboards. Idempotent and uses the partial index.
        try run("UPDATE entries SET pinned=1 WHERE pinned=0 AND json_extract(CAST(data AS TEXT), '$.favorite')=1")
        try recoverImports()
        try recoverMedia()
        checkpoint()
    }

    /// Retention never removes an item on a pinboard or a favorite.
    static func isProtected(_ entry: Entry) -> Bool { !entry.boards.isEmpty || entry.favorite }
    /// Repeat the favorite check so a row written by an older version is never purged.
    private static let expiring = "pinned=0 AND json_extract(CAST(data AS TEXT), '$.favorite') IS NOT 1"

    // An open reader may still need the old pages. Retry after the next write
    // or on reopen instead of reporting a committed deletion as a failure.
    private func checkpoint() {
        needsCheckpoint = sqlite3_wal_checkpoint_v2(db, "main", SQLITE_CHECKPOINT_TRUNCATE, nil, nil) != SQLITE_OK
    }
    deinit { sqlite3_close(db) }

    private var error: StorageError { StorageError(String(cString: sqlite3_errmsg(db))) }

    @discardableResult
    private func run(_ sql: String, _ args: [Any] = [], read: ((OpaquePointer) throws -> Void)? = nil) throws -> Int {
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK, let s else { throw error }
        defer { sqlite3_finalize(s) }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, value) in args.enumerated() {
            let i = Int32(offset + 1)
            let status: Int32
            switch value {
            case let data as Data:
                status = data.withUnsafeBytes { sqlite3_bind_blob(s, i, $0.baseAddress, Int32($0.count), copy) }
            case let n as Int: status = sqlite3_bind_int64(s, i, Int64(n))
            case let n as Double: status = sqlite3_bind_double(s, i, n)
            case let str as String: status = sqlite3_bind_text(s, i, str, Int32(str.utf8.count), copy)
            default: throw StorageError("Unsupported SQL parameter")
            }
            guard status == SQLITE_OK else { throw error }
        }
        var status = sqlite3_step(s)
        while status == SQLITE_ROW {
            try read?(s)
            status = sqlite3_step(s)
        }
        guard status == SQLITE_DONE else { throw error }
        return Int(sqlite3_changes(db))
    }

    func transaction(_ body: () throws -> Void) throws {
        try run("BEGIN IMMEDIATE")
        defer { previousPage.removeAll() }
        do {
            try body()
            try run("COMMIT")
            if needsCheckpoint { checkpoint() }
        } catch {
            _ = try? run("ROLLBACK")
            throw error
        }
    }

    private func fetch<T: Decodable>(_ sql: String, _ args: [Any] = []) throws -> [T] {
        var rows = [T]()
        try run(sql, args) { stmt in
            guard let bytes = sqlite3_column_blob(stmt, 0) else { throw self.error }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0)))
            rows.append(try self.decoder.decode(T.self, from: data))
        }
        return rows
    }

    func item(_ id: UUID) throws -> Entry? {
        try fetch("SELECT data FROM entries WHERE id=?", [id.uuidString]).first
    }

    /// Sidebar totals cover the whole library, even when only its first page is loaded.
    /// History owns one SQLite connection. A search or a focus change reuses its totals.
    func counts() throws -> [Filter: Int] {
        let revision = sqlite3_total_changes(db)
        if let cachedCounts, cachedCounts.revision == revision { return cachedCounts.values }
        var values = [Filter: Int]()
        func grouped(_ statement: String, _ add: @escaping (String, Int) -> Void) throws {
            try run(statement) { row in
                guard let text = sqlite3_column_text(row, 0) else { return }
                add(String(cString: text), Int(sqlite3_column_int64(row, 1)))
            }
        }
        var kinds = [Kind: Int]()
        try grouped("SELECT json_extract(CAST(data AS TEXT),'$.kind'), count(*) FROM entries GROUP BY 1") { raw, count in
            if let kind = Kind(rawValue: raw) { kinds[kind] = count }
        }
        values.merge(Filter.totals(kinds)) { $1 }
        try grouped("SELECT json_extract(CAST(data AS TEXT),'$.source'), count(*) FROM entries GROUP BY 1") {
            values[.source($0)] = $1
        }
        try grouped("SELECT p.value, count(*) FROM entries e, json_each(CAST(e.data AS TEXT),'$.boards') p WHERE e.pinned=1 GROUP BY p.value") {
            if let id = UUID(uuidString: $0) { values[.board(id)] = $1 }
        }
        for (filter, condition) in [(Filter.favorites, "'$.favorite')=1"), (.ocr, "'$.ocr')!=''")] {
            try run("SELECT count(*) FROM entries WHERE json_extract(CAST(data AS TEXT), " + condition) {
                values[filter] = Int(sqlite3_column_int64($0, 0))
            }
        }
        for rule in try smartFilters() {
            let conditions = smartConditions(rule)
            try run("SELECT count(*) FROM entries WHERE " + conditions.sql, conditions.arguments) { statement in
                values[.smart(rule)] = Int(sqlite3_column_int64(statement, 0))
            }
        }
        cachedCounts = (revision, values)
        return values
    }

    /// One WHERE clause for a scope, a type and a search. A nil `probe` always
    /// uses the single scan plan, which suits counting every match.
    private func conditions(_ query: String, filter: Filter, board: UUID?, previewMatches: [UUID],
                            probe limit: Int?) throws -> (predicates: [String], args: [Any]) {
        var predicates = [String]()
        var args = [Any]()
        if let kinds = filter.kinds {
            let parameters = Array(repeating: "?", count: kinds.count).joined(separator: ",")
            predicates.append("json_extract(CAST(data AS TEXT), '$.kind') IN (\(parameters))")
            args.append(contentsOf: kinds.map(\.rawValue))
        }
        func matchBoard(_ id: UUID) {
            predicates.append("pinned=1 AND EXISTS (SELECT 1 FROM json_each(CAST(entries.data AS TEXT), '$.boards') WHERE value=?)")
            args.append(id.uuidString)
        }
        switch filter {
        case .favorites: predicates.append("json_extract(CAST(data AS TEXT), '$.favorite')=1")
        case .ocr: predicates.append("json_extract(CAST(data AS TEXT), '$.ocr')!=''")
        case .source(let name):
            predicates.append("json_extract(CAST(data AS TEXT), '$.source')=?")
            args.append(name)
        case .smart(let rule):
            let conditions = smartConditions(rule)
            predicates.append(conditions.sql)
            args += conditions.arguments
        case .board(let id): matchBoard(id)
        default: break
        }
        if let board, filter != .board(board) { matchBoard(board) }
        func matchSearch(_ term: String) throws {
            let ids = Array(repeating: "?", count: previewMatches.count).joined(separator: ",")
            let preview = ids.isEmpty ? "" : " OR entries.id IN (\(ids))"
            // FTS5 parses a NUL-terminated expression. Match the complete UTF-8
            // sequence literally when the user pastes a string containing NUL.
            if term.utf8.contains(0) {
                predicates.append("(rowid IN (SELECT rowid FROM search WHERE instr(CAST(body AS BLOB), ?) > 0)\(preview))")
                args.append(Data(term.utf8))
                return
            }
            let tokens = "SELECT rowid FROM search WHERE search MATCH ?"
            // Sample one Shelf page to choose a plan. It never limits the results.
            // A filtered search already has an indexed set of candidate entries.
            var probeEachRow = limit != nil && !predicates.isEmpty
            if !probeEachRow, let limit, limit != 0 {
                try run("""
                    SELECT 1 FROM (SELECT rowid AS id FROM entries ORDER BY stamp DESC LIMIT 100) recent
                    CROSS JOIN search WHERE search.rowid=recent.id AND instr(body,?) > 0 LIMIT 1
                    """, [term]) { _ in probeEachRow = true }
            }
            if probeEachRow {
                // Stop as soon as common matches fill the page in date order.
                predicates.append("""
                    (rowid IN (\(tokens)) OR EXISTS (
                        SELECT 1 FROM search WHERE search.rowid=entries.rowid AND instr(body,?) > 0
                    )\(preview))
                    """)
            } else {
                // Scan the text once for rare or missing infixes instead of doing
                // a separate FTS lookup for every entry. IN removes duplicates.
                predicates.append("""
                    (rowid IN (\(tokens) UNION ALL SELECT rowid FROM search WHERE instr(body,?) > 0)\(preview))
                    """)
            }
            let literal = "\"" + term.replacingOccurrences(of: "\"", with: "\"\"") + "\"*"
            args += [literal, term]
        }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !term.isEmpty {
            try matchSearch(term)
            args.append(contentsOf: previewMatches.map(\.uuidString))
        }
        return (predicates, args)
    }

    func list(_ query: String = "", limit: Int = 200, filter: Filter = .all, board: UUID? = nil,
              previewMatches: [UUID] = []) throws -> [Entry] {
        let (predicates, args) = try conditions(query, filter: filter, board: board,
                                                previewMatches: previewMatches, probe: limit)
        let clause = predicates.isEmpty ? "" : " WHERE " + predicates.joined(separator: " AND ")
        let sql = "SELECT data, rowid FROM entries" + clause + " ORDER BY stamp DESC, rowid ASC LIMIT ?"
        // Consecutive keystrokes often return hundreds of the same rows.
        // Always query SQLite for order and membership. A rowid can be reused
        // after deletion, so only reuse the decoded value for identical bytes.
        var rows = [Entry]()
        var next = [Int64: (bytes: Data, entry: Entry)]()
        var byteBudget = 2 * 1024 * 1024
        try run(sql, args + [limit]) { stmt in
            guard let bytes = sqlite3_column_blob(stmt, 0) else { throw self.error }
            let id = sqlite3_column_int64(stmt, 1)
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0)))
            let entry: Entry
            if let previous = self.previousPage[id], previous.bytes == data {
                entry = previous.entry
            } else {
                entry = try self.decoder.decode(Entry.self, from: data)
            }
            rows.append(entry)
            if next.count < 512, data.count <= byteBudget {
                next[id] = (data, entry)
                byteBudget -= data.count
            }
        }
        previousPage = next
        return rows
    }

    /// Totals for each Shelf type within one pinboard and search, in a single grouped query.
    func scopedCounts(_ query: String, board: UUID?, previewMatches: [UUID] = []) throws -> [Filter: Int] {
        let (predicates, args) = try conditions(query, filter: .all, board: board,
                                                previewMatches: previewMatches, probe: nil)
        let clause = predicates.isEmpty ? "" : " WHERE " + predicates.joined(separator: " AND ")
        var kinds = [Kind: Int]()
        var favorites = 0, recognized = 0
        try run("""
            SELECT json_extract(CAST(data AS TEXT),'$.kind'), count(*),
                   total(json_extract(CAST(data AS TEXT),'$.favorite')=1),
                   total(json_extract(CAST(data AS TEXT),'$.ocr')!='')
            FROM entries
            """ + clause + " GROUP BY 1", args) { row in
            guard let text = sqlite3_column_text(row, 0), let kind = Kind(rawValue: String(cString: text)) else { return }
            kinds[kind] = Int(sqlite3_column_int64(row, 1))
            favorites += Int(sqlite3_column_int64(row, 2))
            recognized += Int(sqlite3_column_int64(row, 3))
        }
        var values = Filter.totals(kinds)
        if favorites > 0 { values[.favorites] = favorites }
        if recognized > 0 { values[.ocr] = recognized }
        return values
    }

    func directory(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }
    func url(_ e: Entry, _ name: String? = nil) -> URL {
        directory(e.id).appendingPathComponent(name ?? e.displayFile)
    }

    // Keep repeated grid layouts off disk. Edits and downloads install media through
    // importMedia, which invalidates the previous image only after commit.
    func thumbnail(for entry: Entry) -> NSImage? {
        let key = entry.id as NSUUID
        if let image = thumbnails.object(forKey: key) { return image }
        guard let image = NSImage(contentsOf: url(entry, "thumb.png")) else { return nil }
        if let rep = image.representations.first, (1...1024).contains(rep.pixelsWide),
           (1...1024).contains(rep.pixelsHigh) {
            thumbnails.setObject(image, forKey: key, cost: rep.pixelsWide * rep.pixelsHigh * 4)
        }
        return image
    }

    static func digest(_ entry: Entry, payload: Data?) -> String {
        var hash = SHA256()
        for field in [entry.kind.rawValue, entry.text, entry.original] {
            hash.update(data: Data(field.utf8))
            hash.update(data: Data([0]))
        }
        if let payload { hash.update(data: payload) }
        return Data(hash.finalize()).base64EncodedString()
    }

    @discardableResult
    func insert(_ entry: Entry, payload: Data? = nil, movie: URL? = nil, thumbnail: Data? = nil,
                deduplicate: Bool = true) throws -> Entry {
        let fingerprint = Self.digest(entry, payload: payload)
        // An annotation keeps the original digest but pastes its rendered
        // pixels. Exclude these rows before LIMIT, including in older libraries.
        if deduplicate, !entry.kind.isCapture, !entry.edited, var existing: Entry = try fetch("""
            SELECT data FROM entries WHERE digest=? AND json_extract(CAST(data AS TEXT),'$.edited')=0
            ORDER BY stamp DESC, rowid ASC LIMIT 1
            """, [fingerprint]).first {
            existing.date = entry.date
            existing.source = entry.source
            if entry.kind == .link, !entry.detail.isEmpty { existing.detail = entry.detail }
            try update(existing)
            return existing
        }
        let dir = directory(entry.id)
        if payload != nil || movie != nil || thumbnail != nil {
            // Never overwrite an existing item's files before a duplicate primary key is detected.
            guard !files.fileExists(atPath: dir.path) else { throw CocoaError(.fileWriteFileExists) }
            try files.createDirectory(at: dir, withIntermediateDirectories: false)
        }
        do {
            try payload?.write(to: url(entry), options: .atomic)
            if let movie { try files.copyItem(at: movie, to: url(entry)) }
            try thumbnail?.write(to: url(entry, "thumb.png"), options: .atomic)
            try transaction { try insertRow(entry, fingerprint: fingerprint) }
        } catch {
            if payload != nil || movie != nil || thumbnail != nil { try? files.removeItem(at: dir) }
            throw error
        }
        return entry
    }

    private func insertRow(_ entry: Entry, fingerprint: String) throws {
        try run("INSERT INTO entries VALUES(?,?,?,?,?)",
                [entry.id.uuidString, entry.date.timeIntervalSince1970, fingerprint, try encoder.encode(entry), Self.isProtected(entry) ? 1 : 0])
        try run("INSERT INTO search(rowid,body) VALUES(?,?)", [Int(sqlite3_last_insert_rowid(db)), entry.search])
    }

    private func replace(_ entry: Entry) throws {
        let id = entry.id.uuidString
        try run("UPDATE entries SET stamp=?,data=?,pinned=? WHERE id=?",
                [entry.date.timeIntervalSince1970, try encoder.encode(entry), Self.isProtected(entry) ? 1 : 0, id])
        if try run("UPDATE search SET body=?1 WHERE rowid=(SELECT rowid FROM entries WHERE id=?2) AND body IS NOT ?1",
                   [entry.search, id]) > 0 { needsCheckpoint = true }
    }

    func update(_ entry: Entry) throws { try transaction { try replace(entry) } }
    /// Saves every change or none of them.
    func update(_ entries: [Entry]) throws { try transaction { for entry in entries { try replace(entry) } } }

    // Share the exact WHERE clause between sidebar totals and paginated results.
    private func smartConditions(_ rule: SmartFilter) -> (sql: String, arguments: [Any]) {
        var parts = [String](), arguments = [Any]()
        if let source = rule.source {
            parts.append("json_extract(CAST(data AS TEXT), '$.source')=?")
            arguments.append(source)
        }
        if let kind = rule.kind {
            parts.append("json_extract(CAST(data AS TEXT), '$.kind')=?")
            arguments.append(kind.rawValue)
        }
        if rule.requiresOCR { parts.append("json_extract(CAST(data AS TEXT), '$.ocr')!=''") }
        if rule.favoritesOnly { parts.append("json_extract(CAST(data AS TEXT), '$.favorite')=1") }
        return (parts.isEmpty ? "0" : parts.joined(separator: " AND "), arguments)
    }

    func smartFilters() throws -> [SmartFilter] {
        try fetch("SELECT data FROM smart_filters ORDER BY rowid")
    }

    @discardableResult
    func saveFilter(_ draft: SmartFilter) throws -> SmartFilter {
        let rule = try draft.validated(against: smartFilters())
        try run("""
            INSERT INTO smart_filters(id,data) VALUES(?,?)
            ON CONFLICT(id) DO UPDATE SET data=excluded.data
            """, [rule.id.uuidString, try encoder.encode(rule)])
        return rule
    }

    func removeFilter(_ id: UUID) throws {
        try run("DELETE FROM smart_filters WHERE id=?", [id.uuidString])
    }

    /// Versions through beta.8 saved sources as a newline-separated preference.
    /// Keep it until commit and tolerate a crash between commit and removal.
    func importSourceFilters(_ defaults: UserDefaults) throws {
        guard let old = defaults.string(forKey: "smartSources") else { return }
        try transaction {
            var existing = try smartFilters()
            for source in old.split(whereSeparator: \.isNewline).map(String.init) {
                var rule = SmartFilter.from(source)
                guard !existing.contains(where: { $0.source == source && $0.kind == nil && !$0.requiresOCR && !$0.favoritesOnly })
                else { continue }
                let title = rule.name
                var number = 2
                while existing.contains(where: { $0.name.localizedCaseInsensitiveCompare(rule.name) == .orderedSame }) {
                    rule.name = "\(title) (\(number))"
                    number += 1
                }
                existing.append(try saveFilter(rule))
            }
        }
        defaults.removeObject(forKey: "smartSources")
    }

    func boards() throws -> [Board] { try fetch("SELECT data FROM boards ORDER BY rowid") }
    func save(_ board: Board, pinning entryID: UUID? = nil) throws {
        try save(board, pinning: entryID.map { [$0] } ?? [])
    }
    /// Saves the board and adds every listed item to it, or changes nothing.
    func save(_ board: Board, pinning entryIDs: [UUID]) throws {
        try transaction {
            try run("INSERT INTO boards(id,data) VALUES(?,?) ON CONFLICT(id) DO UPDATE SET data=excluded.data", [board.id.uuidString, try encoder.encode(board)])
            for entryID in entryIDs {
                guard var entry = try item(entryID) else {
                    throw StorageError(L("This item is no longer available.", "此条目已被删除。"))
                }
                entry.boards.insert(board.id)
                try replace(entry)
            }
        }
    }

    func removeBoard(_ id: UUID) throws {
        try transaction {
            let pinned: [Entry] = try fetch("SELECT data FROM entries WHERE pinned=1")
            for var entry in pinned where entry.boards.contains(id) {
                entry.boards.remove(id)
                try replace(entry)
            }
            try run("DELETE FROM boards WHERE id=?", [id.uuidString])
        }
    }

    /// Items that are only on this pinboard and not favorites. Deleting the board
    /// leaves them to history retention, so the UI should say how many.
    func unprotectedCount(removingBoard id: UUID) throws -> Int {
        var count = 0
        try run("""
            SELECT count(*) FROM entries WHERE pinned=1
            AND json_extract(CAST(data AS TEXT), '$.favorite') IS NOT 1
            AND json_array_length(CAST(data AS TEXT), '$.boards')=1
            AND EXISTS (SELECT 1 FROM json_each(CAST(entries.data AS TEXT), '$.boards') WHERE value=?)
            """, [id.uuidString]) { count = Int(sqlite3_column_int64($0, 0)) }
        return count
    }

    private var pendingImports: URL { root.appendingPathComponent(".pending-import", isDirectory: true) }

    /// Missing or unreadable annotations must not silently reopen an unredacted original.
    func editLayers(for entry: Entry) throws -> Data? {
        try checkStagingDirectory(directory(entry.id))
        let original = url(entry, entry.filename)
        guard try files.attributesOfItem(atPath: original.path)[.type] as? FileAttributeType == .typeRegular
        else { throw CocoaError(.fileReadCorruptFile) }
        guard entry.edited else { return nil }
        let layers = url(entry, "layers.json")
        guard try files.attributesOfItem(atPath: layers.path)[.type] as? FileAttributeType == .typeRegular
        else { throw CocoaError(.fileReadCorruptFile) }
        return try Data(contentsOf: layers)
    }

    /// Install one complete revision. Preserve immutable files without duplicating their bytes.
    /// The editor may outlive the item or another editor's save, so check the base layers again.
    func saveEdit(_ id: UUID, replacing expected: Data?, rendered: Data, layers: Data,
                  thumbnail: Data, detail: String) throws -> Entry {
        guard let current = try item(id), current.kind.isPicture else {
            throw StorageError(L("Original deleted", "原图已删除"))
        }
        guard !rendered.isEmpty, !layers.isEmpty, !thumbnail.isEmpty else { throw CocoaError(.fileWriteUnknown) }
        var updated = current
        updated.edited = true
        updated.ocr = ""
        updated.date = Date()
        updated.detail = detail
        try importMedia(updated) { next in
            guard try editLayers(for: current) == expected else {
                throw StorageError(L("A newer edit exists. Export your draft before reopening.",
                                     "已有更新的标注版本，请先导出当前草稿再重新打开。"))
            }
            let outputs = ["rendered.png": rendered, "layers.json": layers, "thumb.png": thumbnail]
            for source in try files.contentsOfDirectory(at: directory(id), includingPropertiesForKeys: nil)
            where outputs[source.lastPathComponent] == nil {
                guard try files.attributesOfItem(atPath: source.path)[.type] as? FileAttributeType == .typeRegular
                else { throw CocoaError(.fileReadCorruptFile) }
                try files.linkItem(at: source, to: next.appendingPathComponent(source.lastPathComponent))
            }
            for (name, bytes) in outputs {
                try bytes.write(to: next.appendingPathComponent(name), options: .withoutOverwriting)
            }
        }
        return updated
    }

    /// The old directory and the new row cannot be switched by one filesystem operation.
    /// Store the commit marker in the same SQLite transaction as the metadata and search index.
    func importMedia(_ entry: Entry, stageFiles: (URL) throws -> Void) throws {
        let key = entry.id.uuidString
        let stage = pendingImports.appendingPathComponent(key)
        let next = stage.appendingPathComponent("next")
        let target = directory(entry.id)
        if files.fileExists(atPath: stage.path) { try recoverImports() }
        do {
            try transaction {
                try files.createDirectory(at: pendingImports, withIntermediateDirectories: true,
                                          attributes: [.posixPermissions: 0o700])
                try checkStagingDirectory(pendingImports)
                try files.createDirectory(at: stage, withIntermediateDirectories: false)
                try files.createDirectory(at: next, withIntermediateDirectories: false)
                try stageFiles(next)
                if files.fileExists(atPath: target.path) {
                    try files.moveItem(at: target, to: stage.appendingPathComponent("old"))
                } else {
                    // Distinguish a new item from a crash before the old one was moved.
                    try Data().write(to: stage.appendingPathComponent("new"))
                }
                try files.moveItem(at: next, to: target)
                if try item(entry.id) != nil {
                    try replace(entry)
                } else {
                    try insertRow(entry, fingerprint: Self.digest(entry, payload: nil))
                }
                try run("INSERT INTO committed_imports(id) VALUES(?)", [key])
            }
        } catch {
            try recoverImports()
            throw error
        }
        thumbnails.removeObject(forKey: entry.id as NSUUID)
        try recoverImports()
    }

    private func recoverImports() throws {
        guard files.fileExists(atPath: pendingImports.path) else { return }
        try transaction {
            try checkStagingDirectory(pendingImports)
            var committed = Set<String>()
            try run("SELECT id FROM committed_imports") { statement in
                committed.insert(String(cString: sqlite3_column_text(statement, 0)))
            }
            for stage in try files.contentsOfDirectory(at: pendingImports, includingPropertiesForKeys: nil) {
                let key = stage.lastPathComponent
                guard let id = UUID(uuidString: key), id.uuidString == key else { continue }
                try checkStagingDirectory(stage)
                let target = directory(id)
                let previous = stage.appendingPathComponent("old")
                let replacing = files.fileExists(atPath: previous.path)
                if !committed.contains(key), replacing || files.fileExists(atPath: stage.appendingPathComponent("new").path) {
                    if files.fileExists(atPath: target.path) { try files.removeItem(at: target) }
                    if replacing { try files.moveItem(at: previous, to: target) }
                }
                try files.removeItem(at: stage)
            }
            try run("DELETE FROM committed_imports")
        }
    }

    private var pendingDeletion: URL { root.appendingPathComponent(".pending-delete", isDirectory: true) }

    private func checkStagingDirectory(_ directory: URL) throws {
        let attributes = try files.attributesOfItem(atPath: directory.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory else {
            throw CocoaError(.fileWriteFileExists)
        }
    }

    // The SQLite row is the commit marker. If interrupted before COMMIT, restore the
    // staged directory. If interrupted afterwards, retry removal on the next launch.
    private func recoverMedia() throws {
        guard files.fileExists(atPath: pendingDeletion.path) else { return }
        try transaction {
            try checkStagingDirectory(pendingDeletion)
            let pending = try files.contentsOfDirectory(at: pendingDeletion, includingPropertiesForKeys: nil)
            for path in pending {
                guard let id = UUID(uuidString: path.lastPathComponent), id.uuidString == path.lastPathComponent else { continue }
                if try item(id) != nil, !files.fileExists(atPath: directory(id).path) {
                    try files.moveItem(at: path, to: directory(id))
                } else {
                    // A locked file must not prevent the rest of the library from opening.
                    try? files.removeItem(at: path)
                }
            }
        }
    }

    func delete(_ ids: Set<UUID>) throws {
        var staged = [URL]()
        do {
            try transaction {
                for id in ids {
                    let source = directory(id)
                    if files.fileExists(atPath: source.path) {
                        if staged.isEmpty {
                            try files.createDirectory(at: pendingDeletion, withIntermediateDirectories: true,
                                                      attributes: [.posixPermissions: 0o700])
                            try checkStagingDirectory(pendingDeletion)
                        }
                        let target = pendingDeletion.appendingPathComponent(id.uuidString)
                        try files.moveItem(at: source, to: target)
                        staged.append(target)
                    }
                    try run("DELETE FROM search WHERE rowid=(SELECT rowid FROM entries WHERE id=?)", [id.uuidString])
                    if try run("DELETE FROM entries WHERE id=?", [id.uuidString]) > 0 { needsCheckpoint = true }
                }
            }
        } catch {
            if !staged.isEmpty { try recoverMedia() }
            throw error
        }
        for id in ids { thumbnails.removeObject(forKey: id as NSUUID) }
        didDelete?(ids)
        // Never stop cleaning other entries because one directory is temporarily locked.
        for path in staged { try? files.removeItem(at: path) }
    }

    /// How many items `clean(before:)` would delete.
    func expiredCount(before date: Date) throws -> Int {
        var count = 0
        try run("SELECT count(*) FROM entries WHERE stamp < ? AND " + Self.expiring, [date.timeIntervalSince1970]) {
            count = Int(sqlite3_column_int64($0, 0))
        }
        return count
    }

    func clean(before date: Date) throws {
        var ids = Set<UUID>()
        try run("SELECT id FROM entries WHERE stamp < ? AND " + Self.expiring, [date.timeIntervalSince1970]) { s in
            if let id = UUID(uuidString: String(cString: sqlite3_column_text(s, 0))) { ids.insert(id) }
        }
        if !ids.isEmpty { try delete(ids) }
    }
}
