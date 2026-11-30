import Foundation
import SQLite3

// The few things of the iPhone app that its speech files (shared by path, project.yml: ML/Ort.swift,
// ML/Transducer.swift, ML/OnnxSpeech.swift, Speech/SpeechStore.swift, Speech/ModelDownloads.swift) need, under the
// iPhone's names: small Mac versions, not copies.

/// Where Clodex keeps its files: ~/Library/Application Support/Clodex (the speech models in asr/<id>/, as the iPhone's).
enum Paths {
    static let root: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = base.appendingPathComponent("Clodex", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    static func folder(_ name: String) -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

/// The iPhone's journal calls, into the app's own journal (AppLog), one line each.
enum Log {
    private static let queue = DispatchQueue(label: "clodex.log", qos: .utility)
    static func info(_ where_: String, _ message: String, _ fields: [String: Any] = [:]) { write("I", where_, message, fields) }
    static func warn(_ where_: String, _ message: String, _ fields: [String: Any] = [:]) { write("W", where_, message, fields) }
    static func error(_ where_: String, _ message: String, _ fields: [String: Any] = [:]) { write("E", where_, message, fields) }

    static func write(_ level: String, _ where_: String, _ message: String, _ fields: [String: Any]) {
        let tail = fields.keys.sorted().map { "\($0)=\(fields[$0]!)" }.joined(separator: " ")
        let line = "\(level) \(where_): \(message)" + (tail.isEmpty ? "" : " " + tail)
        queue.async { AppLog.write(line) }
    }
}

/// The iPhone's database for the Mac: its settings are the app's defaults (speech_model — empty is the built-in engine,
/// macOS dictation — the same keys as the iPhone's); its tables (model_usage, phrases and dialog — the same schema as the
/// owner's other assistants: owner 24.11.2026) live in ~/Library/Application Support/Clodex/database.db.
final class Database {
    static let shared = Database()
    private var db: OpaquePointer?
    private let lock = NSLock()

    func setting(_ key: String) -> String? { UserDefaults.standard.string(forKey: key) }
    func setSetting(_ key: String, _ value: String) { UserDefaults.standard.set(value, forKey: key) }

    private init() {
        let path = Paths.root.appendingPathComponent("database.db").path
        guard sqlite3_open(path, &db) == SQLITE_OK else { Log.error("database", "not opened", ["path": path]); return }
        sqlite3_exec(db, """
            PRAGMA journal_mode = WAL;
            CREATE TABLE IF NOT EXISTS model_usage (
                id INTEGER PRIMARY KEY, at INTEGER NOT NULL, end_at INTEGER NOT NULL, source TEXT NOT NULL, provider TEXT NOT NULL,
                model TEXT NOT NULL DEFAULT '', service_tier TEXT NOT NULL DEFAULT '', input_tokens INTEGER NOT NULL DEFAULT 0,
                cached_input_tokens INTEGER NOT NULL DEFAULT 0, cache_write_tokens INTEGER NOT NULL DEFAULT 0,
                output_tokens INTEGER NOT NULL DEFAULT 0, web_search_calls INTEGER NOT NULL DEFAULT 0, cost_usd REAL,
                estimated INTEGER NOT NULL DEFAULT 0, error TEXT NOT NULL DEFAULT '');
            CREATE INDEX IF NOT EXISTS model_usage_at ON model_usage(at);
            CREATE TABLE IF NOT EXISTS phrases (
                id INTEGER PRIMARY KEY, at INTEGER NOT NULL, end_at INTEGER NOT NULL, text TEXT NOT NULL, kind TEXT NOT NULL,
                words TEXT NOT NULL DEFAULT '[]');
            CREATE INDEX IF NOT EXISTS phrases_at ON phrases(at);
            CREATE TABLE IF NOT EXISTS dialog (
                id INTEGER PRIMARY KEY, at INTEGER NOT NULL, kind TEXT NOT NULL, name TEXT NOT NULL DEFAULT '', text TEXT NOT NULL,
                phrase_at TEXT NOT NULL DEFAULT '[]');
            CREATE INDEX IF NOT EXISTS dialog_at ON dialog(at);
            CREATE TABLE IF NOT EXISTS notices (
                id INTEGER PRIMARY KEY, at INTEGER NOT NULL, cause TEXT NOT NULL, text TEXT NOT NULL, told_at INTEGER,
                session TEXT NOT NULL DEFAULT '', priority INTEGER NOT NULL DEFAULT 1);
            CREATE TABLE IF NOT EXISTS questions (
                id INTEGER PRIMARY KEY, at INTEGER NOT NULL, session TEXT NOT NULL, title TEXT NOT NULL DEFAULT '',
                agent TEXT NOT NULL DEFAULT '', project TEXT NOT NULL DEFAULT '', text TEXT NOT NULL, options TEXT NOT NULL DEFAULT '[]',
                priority INTEGER NOT NULL DEFAULT 0, state TEXT NOT NULL DEFAULT 'open', later_until INTEGER NOT NULL DEFAULT 0,
                answer TEXT, answered_at INTEGER, message TEXT, context TEXT NOT NULL DEFAULT '');
            CREATE TABLE IF NOT EXISTS question_scan (
                session TEXT PRIMARY KEY, updated INTEGER NOT NULL, owner_at INTEGER NOT NULL DEFAULT 0, until INTEGER NOT NULL DEFAULT 0);
            CREATE TABLE IF NOT EXISTS corrections (
                id INTEGER PRIMARY KEY, at INTEGER NOT NULL, source TEXT NOT NULL, original TEXT NOT NULL, corrected TEXT NOT NULL,
                ms INTEGER NOT NULL DEFAULT 0, error TEXT NOT NULL DEFAULT '');
            CREATE INDEX IF NOT EXISTS corrections_at ON corrections(at);
            CREATE TABLE IF NOT EXISTS outbox (
                id INTEGER PRIMARY KEY, at INTEGER NOT NULL, session TEXT NOT NULL, title TEXT NOT NULL DEFAULT '',
                message TEXT NOT NULL, sent_at INTEGER);
            CREATE TABLE IF NOT EXISTS confirmations (
                tool TEXT PRIMARY KEY, ids TEXT NOT NULL, asked_at INTEGER NOT NULL);
            """, nil, nil, nil)
        // the shadow routing's trial and the folders' writers (owner 29.11.2026)
        sqlite3_exec(db, RoutingShadow.TABLE + AreaClaims.TABLE, nil, nil, nil)
        // the shadow rows' reach, added after the table was made (owner 29.11.2026)
        var shadowColumns: [String] = []
        var shadowInfo: OpaquePointer?
        if sqlite3_prepare_v2(db, "PRAGMA table_info(routing_shadow)", -1, &shadowInfo, nil) == SQLITE_OK {
            while sqlite3_step(shadowInfo) == SQLITE_ROW { if let name = sqlite3_column_text(shadowInfo, 1) { shadowColumns.append(String(cString: name)) } }
        }
        sqlite3_finalize(shadowInfo)
        for c in RoutingShadow.COLUMNS where !shadowColumns.contains(c) {
            sqlite3_exec(db, "ALTER TABLE routing_shadow ADD COLUMN \(c) TEXT NOT NULL DEFAULT ''", nil, nil, nil)
        }
        // a column added after the table was made (owner 28.11.2026: a notice keeps the session it came from)
        var columns: [String] = []
        var statement: OpaquePointer?
        if sqlite3_prepare_v2(db, "PRAGMA table_info(notices)", -1, &statement, nil) == SQLITE_OK {
            while sqlite3_step(statement) == SQLITE_ROW { if let name = sqlite3_column_text(statement, 1) { columns.append(String(cString: name)) } }
        }
        sqlite3_finalize(statement)
        if !columns.contains("session") { sqlite3_exec(db, "ALTER TABLE notices ADD COLUMN session TEXT NOT NULL DEFAULT ''", nil, nil, nil) }
        if !columns.contains("priority") { sqlite3_exec(db, "ALTER TABLE notices ADD COLUMN priority INTEGER NOT NULL DEFAULT 1", nil, nil, nil) }
        // the session the dialog's line of a told notice opens (owner 29.11.2026): a Codex job's thread too, which
        // `session` leaves empty so the notice is not checked there
        if !columns.contains("link") {
            sqlite3_exec(db, "ALTER TABLE notices ADD COLUMN link TEXT NOT NULL DEFAULT ''; UPDATE notices SET link = session", nil, nil, nil)
        }
        // the check that an old notice is still worth telling (owner 29.11.2026, QuestionReview.vet)
        for (c, type) in QuestionReview.NOTICE_COLUMNS where !columns.contains(c) {
            sqlite3_exec(db, "ALTER TABLE notices ADD COLUMN \(c) \(type)", nil, nil, nil)
        }
        // the session a dialog's line is about, opened by its button (owner 29.11.2026); empty for the older lines
        columns = []
        if sqlite3_prepare_v2(db, "PRAGMA table_info(dialog)", -1, &statement, nil) == SQLITE_OK {
            while sqlite3_step(statement) == SQLITE_ROW { if let name = sqlite3_column_text(statement, 1) { columns.append(String(cString: name)) } }
        }
        sqlite3_finalize(statement)
        if !columns.contains("session") { sqlite3_exec(db, "ALTER TABLE dialog ADD COLUMN session TEXT NOT NULL DEFAULT ''", nil, nil, nil) }
        // what a tool line shows when clicked: the message sent to an executor (owner 30.11.2026)
        if !columns.contains("detail") { sqlite3_exec(db, "ALTER TABLE dialog ADD COLUMN detail TEXT NOT NULL DEFAULT ''", nil, nil, nil) }
        // the answer as it goes to the session, kept while it cannot go (owner 28.11.2026)
        columns = []
        if sqlite3_prepare_v2(db, "PRAGMA table_info(questions)", -1, &statement, nil) == SQLITE_OK {
            while sqlite3_step(statement) == SQLITE_ROW { if let name = sqlite3_column_text(statement, 1) { columns.append(String(cString: name)) } }
        }
        sqlite3_finalize(statement)
        if !columns.contains("message") { sqlite3_exec(db, "ALTER TABLE questions ADD COLUMN message TEXT", nil, nil, nil) }
        // what a question is about, for the owner who has not read its session (owner 28.11.2026)
        if !columns.contains("context") { sqlite3_exec(db, "ALTER TABLE questions ADD COLUMN context TEXT NOT NULL DEFAULT ''", nil, nil, nil) }
        // the review's last verdict and how far it read the session (owner 29.11.2026, QuestionReview)
        for (c, type) in QuestionReview.COLUMNS where !columns.contains(c) {
            sqlite3_exec(db, "ALTER TABLE questions ADD COLUMN \(c) \(type)", nil, nil, nil)
        }
    }

    /// The rows of a query, column name to value (Int64, Double, String, Data or NSNull).
    func query(_ sql: String, _ args: [Any?] = []) -> [[String: Any]] {
        lock.lock(); defer { lock.unlock() }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            Log.error("database", "bad statement", ["error": String(cString: sqlite3_errmsg(db))]); return []
        }
        defer { sqlite3_finalize(statement) }
        bind(statement, args)
        var rows: [[String: Any]] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            var row: [String: Any] = [:]
            for i in 0..<sqlite3_column_count(statement) {
                let name = String(cString: sqlite3_column_name(statement, i))
                switch sqlite3_column_type(statement, i) {
                case SQLITE_INTEGER: row[name] = sqlite3_column_int64(statement, i)
                case SQLITE_FLOAT: row[name] = sqlite3_column_double(statement, i)
                case SQLITE_TEXT: row[name] = String(cString: sqlite3_column_text(statement, i))
                case SQLITE_BLOB:
                    let count = Int(sqlite3_column_bytes(statement, i))
                    row[name] = count > 0 ? Data(bytes: sqlite3_column_blob(statement, i), count: count) : Data()
                default: row[name] = NSNull()
                }
            }
            rows.append(row)
        }
        return rows
    }

    private func bind(_ statement: OpaquePointer?, _ args: [Any?]) {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, arg) in args.enumerated() {
            let n = Int32(i + 1)
            switch arg {
            case let v as Int: sqlite3_bind_int64(statement, n, Int64(v))
            case let v as Int64: sqlite3_bind_int64(statement, n, v)
            case let v as Double: sqlite3_bind_double(statement, n, v)
            case let v as String: sqlite3_bind_text(statement, n, v, -1, transient)
            default: sqlite3_bind_null(statement, n)
            }
        }
    }

    /// A statement with its arguments (nil, Int, Int64, Double, String); the last inserted row's id.
    @discardableResult func run(_ sql: String, _ args: [Any?] = []) -> Int64 {
        lock.lock(); defer { lock.unlock() }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            Log.error("database", "bad statement", ["error": String(cString: sqlite3_errmsg(db))]); return 0
        }
        defer { sqlite3_finalize(statement) }
        bind(statement, args)
        if sqlite3_step(statement) != SQLITE_DONE { Log.warn("database", "step failed", ["error": String(cString: sqlite3_errmsg(db))]) }
        return sqlite3_last_insert_rowid(db)
    }
}

/// The iPhone's PhoneTools.voiceGain (its voice volume setting): full volume on the Mac.
enum PhoneTools {
    static var voiceGain: Float { 1 }
}

/// The iPhone's tool failure (MenuLayout.check throws it for a bad menu setting).
enum Tools {
    struct Failure: Error, CustomStringConvertible { let description: String }
}

/// A phrase heard (OnnxSpeech's onPhrase), the iPhone's Voice/Listener.swift type.
struct Phrase { let text: String; let start: Double; let end: Double
    var startExact = false
    var audio: [Float] = [] }
