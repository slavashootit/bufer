import Foundation
import SQLite3
import os

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
private let log = Logger(subsystem: "com.slava.bufer", category: "store")

public enum ClipKind: Int, Sendable {
    case text = 0
    case image = 1
    case files = 2
}

/// What the sidebar groups by. Links and colors are text with a recognizable shape.
public enum ClipCategory: Int, CaseIterable, Sendable {
    case text = 0
    case link = 1
    case image = 2
    case files = 3
    case color = 4

    public var title: String {
        switch self {
        case .text: return "Текст"
        case .link: return "Посилання"
        case .image: return "Картинки"
        case .files: return "Файли"
        case .color: return "Кольори"
        }
    }

    public var symbol: String {
        switch self {
        case .text: return "text.alignleft"
        case .link: return "link"
        case .image: return "photo"
        case .files: return "doc.on.doc"
        case .color: return "paintpalette"
        }
    }

    public static func of(text: String) -> ClipCategory {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if HexColor.parse(t) != nil { return .color }
        if !t.contains(where: { $0.isWhitespace }),
           let url = URL(string: t), let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https", url.host != nil {
            return .link
        }
        return .text
    }
}

/// `#RGB`, `#RRGGBB` or `#RRGGBBAA`.
public enum HexColor {
    public static func parse(_ string: String) -> (r: Double, g: Double, b: Double, a: Double)? {
        let s = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.hasPrefix("#") else { return nil }
        var hex = String(s.dropFirst())
        guard [3, 6, 8].contains(hex.count), hex.allSatisfy({ $0.isHexDigit }) else { return nil }
        if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
        guard let value = UInt64(hex, radix: 16) else { return nil }
        if hex.count == 8 {
            return (Double((value >> 24) & 0xFF) / 255, Double((value >> 16) & 0xFF) / 255,
                    Double((value >> 8) & 0xFF) / 255, Double(value & 0xFF) / 255)
        }
        return (Double((value >> 16) & 0xFF) / 255, Double((value >> 8) & 0xFF) / 255,
                Double(value & 0xFF) / 255, 1)
    }
}

/// Sidebar selection.
public enum ClipScope: Hashable, Sendable {
    case all
    case pinned
    case snippets
    case category(ClipCategory)
    case app(String)
}

public struct AppGroup: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let count: Int
}

/// Fresh clipboard content read by the monitor, not yet stored.
public struct Capture: Sendable {
    public let kind: ClipKind
    public let category: ClipCategory
    public var text: String?
    public var rtf: Data?
    public var html: Data?
    /// PNG bytes to store, unless `imageClone` gives a PNG file to clone instead.
    public var imageData: Data?
    /// A PNG file that already holds this image (Kadr's saved screenshot). Stored as an APFS clone:
    /// no extra disk space while both exist, and either can be deleted without breaking the other.
    public var imageClone: URL?
    public var files: [String]
    public let appID: String?
    public let appName: String?
    public let hash: String

    public init(kind: ClipKind, category: ClipCategory, text: String? = nil, rtf: Data? = nil, html: Data? = nil,
                imageData: Data? = nil, imageClone: URL? = nil, files: [String] = [],
                appID: String?, appName: String?, hash: String) {
        self.kind = kind
        self.category = category
        self.text = text
        self.rtf = rtf
        self.html = html
        self.imageData = imageData
        self.imageClone = imageClone
        self.files = files
        self.appID = appID
        self.appName = appName
        self.hash = hash
    }
}

public struct SaveResult: Sendable {
    public let id: Int64
    public let isNew: Bool
    public let imagePath: String?
}

/// Stored history row. Rich text data is loaded only when pasting.
public struct ClipItem: Identifiable, Sendable, Equatable {
    public let id: Int64
    public let kind: ClipKind
    public let category: ClipCategory
    public let text: String?
    public let imagePath: String?
    public let files: [String]
    public let appID: String?
    public let appName: String?
    public let created: Date
    public let pinned: Bool
    public let linkTitle: String?
    public let ocr: String?
    public let hasRichText: Bool
    /// Templates: kept forever, shown under «Шаблони», placeholders filled in when pasted.
    public let isSnippet: Bool
    public let title: String?

    public init(id: Int64, kind: ClipKind, category: ClipCategory, text: String?, imagePath: String?,
                files: [String], appID: String?, appName: String?, created: Date, pinned: Bool,
                linkTitle: String?, ocr: String?, hasRichText: Bool, isSnippet: Bool = false, title: String? = nil) {
        self.id = id
        self.kind = kind
        self.category = category
        self.text = text
        self.imagePath = imagePath
        self.files = files
        self.appID = appID
        self.appName = appName
        self.created = created
        self.pinned = pinned
        self.linkTitle = linkTitle
        self.ocr = ocr
        self.hasRichText = hasRichText
        self.isSnippet = isSnippet
        self.title = title
    }

    public var preview: String {
        switch kind {
        case .text:
            return String((text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(400))
        case .image:
            return "Картинка"
        case .files:
            return files.map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: ", ")
        }
    }
}

/// A row taken out of the history, kept so «Повернути» can put it back exactly as it was.
public struct RemovedItem: Sendable {
    fileprivate let columns: [String]
    fileprivate let values: [SQLValue]
    fileprivate let imageName: String?
}

fileprivate enum SQLValue: Sendable {
    case null
    case int(Int64)
    case real(Double)
    case text(String)
    case blob(Data)
}

public enum StoreError: Error {
    case sqlite(String)
}

/// SQLite-backed history, by default in ~/Library/Application Support/Bufer.
/// Images live as PNG files next to the database; rows keep only the file name.
/// Not thread-safe: use one Store from one thread (the main one in the app).
public final class Store {
    public let baseURL: URL
    public let imagesURL: URL
    /// Deleted images wait here while «Повернути» is offered; emptied at launch.
    let trashURL: URL
    private var db: OpaquePointer?

    /// Data folder: `BUFER_HOME` when set (tests and test builds), else Application Support/Bufer.
    public static var defaultBaseURL: URL {
        if let home = ProcessInfo.processInfo.environment["BUFER_HOME"], !home.isEmpty {
            return URL(fileURLWithPath: home, isDirectory: true)
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("Bufer", isDirectory: true)
    }

    public init(baseURL: URL = Store.defaultBaseURL) throws {
        self.baseURL = baseURL
        imagesURL = baseURL.appendingPathComponent("images", isDirectory: true)
        trashURL = baseURL.appendingPathComponent("removed", isDirectory: true)
        try FileManager.default.createDirectory(at: imagesURL, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: trashURL)

        let path = baseURL.appendingPathComponent("history.sqlite").path
        guard sqlite3_open(path, &db) == SQLITE_OK else {
            throw StoreError.sqlite(String(cString: sqlite3_errmsg(db)))
        }
        try exec("PRAGMA journal_mode=WAL;")
        // `search` is a lowercased copy of all searchable text: SQLite's own
        // case folding is ASCII-only, Swift's lowercased() handles Cyrillic.
        try exec("""
            CREATE TABLE IF NOT EXISTS items (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                kind INTEGER NOT NULL,
                text TEXT,
                image TEXT,
                files TEXT,
                app_id TEXT,
                app_name TEXT,
                search TEXT NOT NULL DEFAULT '',
                created REAL NOT NULL,
                pinned INTEGER NOT NULL DEFAULT 0,
                hash TEXT NOT NULL UNIQUE
            );
            CREATE INDEX IF NOT EXISTS items_created ON items(created);
            """)
        try migrate()
    }

    deinit {
        sqlite3_close(db)
    }

    /// Adds columns introduced after 0.1 to existing databases.
    private func migrate() throws {
        let existing = columns()
        if !existing.contains("category") {
            try exec("ALTER TABLE items ADD COLUMN category INTEGER NOT NULL DEFAULT 0;")
            try exec("""
                UPDATE items SET category = 2 WHERE kind = 1;
                UPDATE items SET category = 3 WHERE kind = 2;
                UPDATE items SET category = 1 WHERE kind = 0
                    AND (text LIKE 'http://%' OR text LIKE 'https://%')
                    AND instr(text, ' ') = 0 AND instr(text, char(10)) = 0;
                """)
        }
        for (name, type) in [("rtf", "BLOB"), ("html", "BLOB"), ("ocr", "TEXT"), ("link_title", "TEXT"),
                             ("snippet", "INTEGER NOT NULL DEFAULT 0"), ("title", "TEXT")]
        where !existing.contains(name) {
            try exec("ALTER TABLE items ADD COLUMN \(name) \(type);")
        }
        try exec("CREATE INDEX IF NOT EXISTS items_app ON items(app_id);")
    }

    private func columns() -> Set<String> {
        guard let stmt = try? prepare("PRAGMA table_info(items)") else { return [] }
        defer { sqlite3_finalize(stmt) }
        var names: Set<String> = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let name = columnText(stmt, 1) { names.insert(name) }
        }
        return names
    }

    // MARK: - Writes

    /// Inserts a new item, or bumps an existing duplicate to the top.
    @discardableResult
    public func save(_ c: Capture, at date: Date = Date()) -> SaveResult? {
        let now = date.timeIntervalSince1970
        do {
            if let existing = try existingID(hash: c.hash) {
                let upd = try prepare("UPDATE items SET created = ?, app_id = ?, app_name = ? WHERE id = ?")
                defer { sqlite3_finalize(upd) }
                sqlite3_bind_double(upd, 1, now)
                bind(upd, 2, c.appID)
                bind(upd, 3, c.appName)
                sqlite3_bind_int64(upd, 4, existing)
                sqlite3_step(upd)
                return SaveResult(id: existing, isNew: false, imagePath: nil)
            }

            var imageName: String?
            if c.imageData != nil || c.imageClone != nil {
                let name = "\(c.hash).png"
                let dest = imagesURL.appendingPathComponent(name)
                try? FileManager.default.removeItem(at: dest)
                if let source = c.imageClone, Self.clone(source, to: dest) {
                    imageName = name
                } else if let data = c.imageData ?? c.imageClone.flatMap({ try? Data(contentsOf: $0) }) {
                    try data.write(to: dest, options: .atomic)
                    imageName = name
                }
            }
            let search = [c.text ?? "", c.files.joined(separator: " "), c.appName ?? ""]
                .joined(separator: " ")
                .lowercased()

            let ins = try prepare("""
                INSERT INTO items (kind, category, text, rtf, html, image, files, app_id, app_name,
                                   search, created, hash)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """)
            defer { sqlite3_finalize(ins) }
            sqlite3_bind_int(ins, 1, Int32(c.kind.rawValue))
            sqlite3_bind_int(ins, 2, Int32(c.category.rawValue))
            bind(ins, 3, c.text)
            bind(ins, 4, c.rtf)
            bind(ins, 5, c.html)
            bind(ins, 6, imageName)
            bind(ins, 7, c.files.isEmpty ? nil : c.files.joined(separator: "\n"))
            bind(ins, 8, c.appID)
            bind(ins, 9, c.appName)
            bind(ins, 10, search)
            sqlite3_bind_double(ins, 11, now)
            bind(ins, 12, c.hash)
            guard sqlite3_step(ins) == SQLITE_DONE else {
                log.notice("insert failed: \(String(cString: sqlite3_errmsg(self.db)), privacy: .public)")
                return nil
            }
            return SaveResult(id: sqlite3_last_insert_rowid(db), isNew: true,
                              imagePath: imageName.map { imagesURL.appendingPathComponent($0).path })
        } catch {
            log.notice("save failed: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// APFS clone: shares the disk blocks until one copy changes. Fails across volumes.
    private static func clone(_ source: URL, to dest: URL) -> Bool {
        source.withUnsafeFileSystemRepresentation { src in
            dest.withUnsafeFileSystemRepresentation { dst in
                guard let src, let dst else { return false }
                return clonefile(src, dst, 0) == 0
            }
        }
    }

    /// A new template. Placeholders such as {дата} are filled in when it is pasted.
    @discardableResult
    public func addSnippet(title: String, text: String) -> Int64? {
        let sql = """
            INSERT INTO items (kind, category, text, search, created, hash, snippet, title)
            VALUES (0, 0, ?, ?, ?, ?, 1, ?)
            """
        guard let stmt = try? prepare(sql) else { return nil }
        defer { sqlite3_finalize(stmt) }
        bind(stmt, 1, text)
        bind(stmt, 2, (title + " " + text).lowercased())
        sqlite3_bind_double(stmt, 3, Date().timeIntervalSince1970)
        bind(stmt, 4, "s:" + UUID().uuidString)
        bind(stmt, 5, title)
        guard sqlite3_step(stmt) == SQLITE_DONE else { return nil }
        return sqlite3_last_insert_rowid(db)
    }

    public func updateSnippet(_ id: Int64, title: String, text: String) {
        let sql = "UPDATE items SET title = ?, text = ?, search = ? WHERE id = ? AND snippet = 1"
        guard let stmt = try? prepare(sql) else { return }
        defer { sqlite3_finalize(stmt) }
        bind(stmt, 1, title)
        bind(stmt, 2, text)
        bind(stmt, 3, (title + " " + text).lowercased())
        sqlite3_bind_int64(stmt, 4, id)
        sqlite3_step(stmt)
    }

    /// Moves an item to the top of the history. Templates keep their place.
    public func touch(_ id: Int64) {
        guard let stmt = try? prepare("UPDATE items SET created = ? WHERE id = ? AND snippet = 0") else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, Date().timeIntervalSince1970)
        sqlite3_bind_int64(stmt, 2, id)
        sqlite3_step(stmt)
    }

    public func setPinned(_ id: Int64, _ pinned: Bool) {
        guard let stmt = try? prepare("UPDATE items SET pinned = ? WHERE id = ?") else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, pinned ? 1 : 0)
        sqlite3_bind_int64(stmt, 2, id)
        sqlite3_step(stmt)
    }

    /// Text found on an image; also becomes searchable.
    public func setOCR(_ id: Int64, _ text: String) {
        setExtra(column: "ocr", id: id, value: text)
    }

    /// Page title of a link; also becomes searchable.
    public func setLinkTitle(_ id: Int64, _ title: String) {
        setExtra(column: "link_title", id: id, value: title)
    }

    private func setExtra(column: String, id: Int64, value: String) {
        let sql = "UPDATE items SET \(column) = ?, search = search || ' ' || ? WHERE id = ?"
        guard let stmt = try? prepare(sql) else { return }
        defer { sqlite3_finalize(stmt) }
        bind(stmt, 1, value)
        bind(stmt, 2, value.lowercased())
        sqlite3_bind_int64(stmt, 3, id)
        sqlite3_step(stmt)
    }

    public func delete(_ id: Int64) {
        removeRows(selecting: "SELECT id, image FROM items WHERE id = ?", bindInt: id)
    }

    /// Takes a row out but keeps everything needed to put it back with `putBack`.
    public func takeOut(_ id: Int64) -> RemovedItem? {
        guard let stmt = try? prepare("SELECT * FROM items WHERE id = ?") else { return nil }
        sqlite3_bind_int64(stmt, 1, id)
        guard sqlite3_step(stmt) == SQLITE_ROW else {
            sqlite3_finalize(stmt)
            return nil
        }
        var names: [String] = []
        var values: [SQLValue] = []
        var imageName: String?
        for i in 0..<sqlite3_column_count(stmt) {
            let name = String(cString: sqlite3_column_name(stmt, i))
            names.append(name)
            switch sqlite3_column_type(stmt, i) {
            case SQLITE_INTEGER: values.append(.int(sqlite3_column_int64(stmt, i)))
            case SQLITE_FLOAT: values.append(.real(sqlite3_column_double(stmt, i)))
            case SQLITE_TEXT:
                let text = columnText(stmt, i) ?? ""
                if name == "image" { imageName = text }
                values.append(.text(text))
            case SQLITE_BLOB: values.append(.blob(columnData(stmt, i) ?? Data()))
            default: values.append(.null)
            }
        }
        sqlite3_finalize(stmt)

        if let imageName {
            try? FileManager.default.createDirectory(at: trashURL, withIntermediateDirectories: true)
            let dest = trashURL.appendingPathComponent(imageName)
            try? FileManager.default.removeItem(at: dest)
            try? FileManager.default.moveItem(at: imagesURL.appendingPathComponent(imageName), to: dest)
        }
        guard let del = try? prepare("DELETE FROM items WHERE id = ?") else { return nil }
        defer { sqlite3_finalize(del) }
        sqlite3_bind_int64(del, 1, id)
        sqlite3_step(del)
        return RemovedItem(columns: names, values: values, imageName: imageName)
    }

    /// Restores a row removed by `takeOut`, with its id and image.
    public func putBack(_ removed: RemovedItem) {
        if let name = removed.imageName {
            let dest = imagesURL.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: dest.path) {
                // Copied again meanwhile: that copy already has the file.
                try? FileManager.default.removeItem(at: trashURL.appendingPathComponent(name))
            } else {
                try? FileManager.default.moveItem(at: trashURL.appendingPathComponent(name), to: dest)
            }
        }
        let list = removed.columns.joined(separator: ", ")
        let marks = Array(repeating: "?", count: removed.columns.count).joined(separator: ", ")
        // OR REPLACE: the same content may have been copied again meanwhile (unique hash).
        guard let stmt = try? prepare("INSERT OR REPLACE INTO items (\(list)) VALUES (\(marks))") else { return }
        defer { sqlite3_finalize(stmt) }
        for (i, value) in removed.values.enumerated() {
            let index = Int32(i + 1)
            switch value {
            case .null: sqlite3_bind_null(stmt, index)
            case .int(let v): sqlite3_bind_int64(stmt, index, v)
            case .real(let v): sqlite3_bind_double(stmt, index, v)
            case .text(let v): bind(stmt, index, v)
            case .blob(let v): bind(stmt, index, v)
            }
        }
        if sqlite3_step(stmt) != SQLITE_DONE {
            log.notice("put back failed: \(String(cString: sqlite3_errmsg(self.db)), privacy: .public)")
        }
    }

    /// Drops images of rows removed with `takeOut` that can no longer come back.
    public func emptyTrash() {
        try? FileManager.default.removeItem(at: trashURL)
    }

    /// Removes everything except pinned items and templates.
    public func clearUnpinned() {
        removeRows(selecting: "SELECT id, image FROM items WHERE pinned = 0 AND snippet = 0")
    }

    /// Removes unpinned pictures only.
    public func clearImages() {
        removeRows(selecting: "SELECT id, image FROM items WHERE pinned = 0 AND kind = 1")
    }

    /// Keeps the newest `keep` unpinned items, removes older ones.
    public func prune(keep: Int) {
        removeRows(
            selecting: """
                SELECT id, image FROM items WHERE pinned = 0 AND snippet = 0
                ORDER BY created DESC LIMIT -1 OFFSET ?
                """,
            bindInt: Int64(keep)
        )
    }

    /// Removes unpinned items copied before `date`.
    public func prune(olderThan date: Date) {
        removeRows(
            selecting: "SELECT id, image FROM items WHERE pinned = 0 AND snippet = 0 AND created < ?",
            bindInt: Int64(date.timeIntervalSince1970)
        )
    }

    /// Removes unpinned pictures copied before `date`; text stays.
    public func pruneImages(olderThan date: Date) {
        removeRows(
            selecting: "SELECT id, image FROM items WHERE pinned = 0 AND kind = 1 AND created < ?",
            bindInt: Int64(date.timeIntervalSince1970)
        )
    }

    // MARK: - Reads

    /// Every whitespace-separated word of `query` must occur somewhere in the item,
    /// including text recognized on images and link titles. Pages with `offset`.
    public func fetch(query: String, scope: ClipScope, limit: Int = 300, offset: Int = 0) -> [ClipItem] {
        let tokens = query.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
        var conditions: [String] = []
        var binds: [String] = []
        switch scope {
        case .all:
            // Templates have their own section; a search still finds them.
            if tokens.isEmpty { conditions.append("snippet = 0") }
        case .pinned:
            conditions.append("pinned = 1")
        case .snippets:
            conditions.append("snippet = 1")
        case .category(let category):
            conditions.append("category = \(category.rawValue) AND snippet = 0")
        case .app(let id):
            conditions.append("app_id = ?")
            binds.append(id)
        }
        for token in tokens {
            conditions.append("instr(search, ?) > 0")
            binds.append(token)
        }
        let whereSQL = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")
        let order = scope == .snippets ? "title COLLATE NOCASE, created DESC" : "created DESC"
        let sql = """
            SELECT id, kind, category, text, image, files, app_id, app_name, created, pinned,
                   link_title, ocr, (rtf IS NOT NULL OR html IS NOT NULL), snippet, title
            FROM items \(whereSQL) ORDER BY \(order) LIMIT \(limit) OFFSET \(max(0, offset))
            """
        guard let stmt = try? prepare(sql) else { return [] }
        defer { sqlite3_finalize(stmt) }
        for (i, value) in binds.enumerated() {
            bind(stmt, Int32(i + 1), value)
        }

        var items: [ClipItem] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let imageName = columnText(stmt, 4)
            items.append(ClipItem(
                id: sqlite3_column_int64(stmt, 0),
                kind: ClipKind(rawValue: Int(sqlite3_column_int(stmt, 1))) ?? .text,
                category: ClipCategory(rawValue: Int(sqlite3_column_int(stmt, 2))) ?? .text,
                text: columnText(stmt, 3),
                imagePath: imageName.map { imagesURL.appendingPathComponent($0).path },
                files: columnText(stmt, 5)?.components(separatedBy: "\n") ?? [],
                appID: columnText(stmt, 6),
                appName: columnText(stmt, 7),
                created: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 8)),
                pinned: sqlite3_column_int(stmt, 9) != 0,
                linkTitle: columnText(stmt, 10),
                ocr: columnText(stmt, 11),
                hasRichText: sqlite3_column_int(stmt, 12) != 0,
                isSnippet: sqlite3_column_int(stmt, 13) != 0,
                title: columnText(stmt, 14)
            ))
        }
        return items
    }

    /// Formatting kept from the original copy, for pasting "as it was".
    public func richText(_ id: Int64) -> (rtf: Data?, html: Data?) {
        guard let stmt = try? prepare("SELECT rtf, html FROM items WHERE id = ?") else { return (nil, nil) }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, id)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return (nil, nil) }
        return (columnData(stmt, 0), columnData(stmt, 1))
    }

    /// Source apps, most recently used first.
    public func apps(limit: Int = 25) -> [AppGroup] {
        let sql = """
            SELECT app_id, MAX(app_name), COUNT(*) FROM items WHERE app_id IS NOT NULL AND snippet = 0
            GROUP BY app_id ORDER BY MAX(created) DESC LIMIT \(limit)
            """
        guard let stmt = try? prepare(sql) else { return [] }
        defer { sqlite3_finalize(stmt) }
        var groups: [AppGroup] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let id = columnText(stmt, 0) else { continue }
            groups.append(AppGroup(id: id, name: columnText(stmt, 1) ?? id,
                                   count: Int(sqlite3_column_int(stmt, 2))))
        }
        return groups
    }

    public func categoryCounts() -> [ClipCategory: Int] {
        let sql = "SELECT category, COUNT(*) FROM items WHERE snippet = 0 GROUP BY category"
        guard let stmt = try? prepare(sql) else { return [:] }
        defer { sqlite3_finalize(stmt) }
        var counts: [ClipCategory: Int] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let category = ClipCategory(rawValue: Int(sqlite3_column_int(stmt, 0))) {
                counts[category] = Int(sqlite3_column_int(stmt, 1))
            }
        }
        return counts
    }

    public func pinnedCount() -> Int { count("pinned = 1") }
    public func snippetCount() -> Int { count("snippet = 1") }
    public func totalCount() -> Int { count("snippet = 0") }

    /// Oldest history item: how far back the history really goes.
    public func oldestDate() -> Date? {
        guard let stmt = try? prepare("SELECT MIN(created) FROM items WHERE snippet = 0") else { return nil }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW, sqlite3_column_type(stmt, 0) != SQLITE_NULL else { return nil }
        return Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0))
    }

    private func count(_ condition: String) -> Int {
        guard let stmt = try? prepare("SELECT COUNT(*) FROM items WHERE \(condition)") else { return 0 }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int(stmt, 0)) : 0
    }

    /// Bytes on disk: pictures (clones of Kadr's files count in full here) and the database.
    public func storageBytes() -> (images: Int64, database: Int64) {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        var images: Int64 = 0
        if let walker = FileManager.default.enumerator(at: imagesURL, includingPropertiesForKeys: keys) {
            for case let file as URL in walker {
                let values = try? file.resourceValues(forKeys: Set(keys))
                if values?.isRegularFile == true { images += Int64(values?.totalFileAllocatedSize ?? 0) }
            }
        }
        var database: Int64 = 0
        for suffix in ["", "-wal", "-shm"] {
            let path = baseURL.appendingPathComponent("history.sqlite" + suffix).path
            database += ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.int64Value ?? 0
        }
        return (images, database)
    }

    // MARK: - SQLite helpers

    private func existingID(hash: String) throws -> Int64? {
        let stmt = try prepare("SELECT id FROM items WHERE hash = ?")
        defer { sqlite3_finalize(stmt) }
        bind(stmt, 1, hash)
        return sqlite3_step(stmt) == SQLITE_ROW ? sqlite3_column_int64(stmt, 0) : nil
    }

    private func exec(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            let message = err.map { String(cString: $0) } ?? "unknown error"
            sqlite3_free(err)
            throw StoreError.sqlite(message)
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let s = stmt else {
            throw StoreError.sqlite(String(cString: sqlite3_errmsg(db)))
        }
        return s
    }

    private func bind(_ stmt: OpaquePointer, _ index: Int32, _ value: String?) {
        if let value {
            sqlite3_bind_text(stmt, index, value, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func bind(_ stmt: OpaquePointer, _ index: Int32, _ data: Data?) {
        guard let data, !data.isEmpty else {
            sqlite3_bind_null(stmt, index)
            return
        }
        data.withUnsafeBytes { raw in
            _ = sqlite3_bind_blob(stmt, index, raw.baseAddress, Int32(data.count), SQLITE_TRANSIENT)
        }
    }

    private func columnText(_ stmt: OpaquePointer, _ column: Int32) -> String? {
        guard let c = sqlite3_column_text(stmt, column) else { return nil }
        return String(cString: c)
    }

    private func columnData(_ stmt: OpaquePointer, _ column: Int32) -> Data? {
        guard let bytes = sqlite3_column_blob(stmt, column) else { return nil }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, column)))
    }

    /// Deletes rows returned by a `SELECT id, image ...` query, with their image files.
    private func removeRows(selecting sql: String, bindInt: Int64? = nil) {
        guard let stmt = try? prepare(sql) else { return }
        if let bindInt { sqlite3_bind_int64(stmt, 1, bindInt) }
        var ids: [Int64] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            ids.append(sqlite3_column_int64(stmt, 0))
            if let name = columnText(stmt, 1) {
                try? FileManager.default.removeItem(at: imagesURL.appendingPathComponent(name))
            }
        }
        sqlite3_finalize(stmt)

        guard !ids.isEmpty, let del = try? prepare("DELETE FROM items WHERE id = ?") else { return }
        defer { sqlite3_finalize(del) }
        try? exec("BEGIN")
        for id in ids {
            sqlite3_reset(del)
            sqlite3_bind_int64(del, 1, id)
            sqlite3_step(del)
        }
        try? exec("COMMIT")
    }
}
