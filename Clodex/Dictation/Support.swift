import Foundation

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

/// The iPhone's settings table, here the app's defaults: speech_model (empty = the built-in engine, macOS dictation),
/// the same key as the iPhone's and the phone app's.
final class Database {
    static let shared = Database()
    func setting(_ key: String) -> String? { UserDefaults.standard.string(forKey: key) }
    func setSetting(_ key: String, _ value: String) { UserDefaults.standard.set(value, forKey: key) }
}

/// A phrase heard (OnnxSpeech's onPhrase), the iPhone's Voice/Listener.swift type.
struct Phrase { let text: String; let start: Double; let end: Double
    var startExact = false
    var audio: [Float] = [] }
