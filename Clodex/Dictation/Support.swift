import Foundation
import SQLite3

// The few things of the assistant on the iPhone that its speech files (shared by path, project.yml: ML/Ort.swift,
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
/// macOS dictation — the same keys as the iPhone's and the phone app's); its tables (model_usage, the same schema as the assistant's,
/// the phone app's and the reference: owner 24.11.2026) live in ~/Library/Application Support/Clodex/database.db.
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
            """, nil, nil, nil)
    }

    /// A statement with its arguments (nil, Int, Int64, Double, String); the last inserted row's id.
    @discardableResult func run(_ sql: String, _ args: [Any?] = []) -> Int64 {
        lock.lock(); defer { lock.unlock() }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            Log.error("database", "bad statement", ["error": String(cString: sqlite3_errmsg(db))]); return 0
        }
        defer { sqlite3_finalize(statement) }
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
