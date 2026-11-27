import Foundation
import Speech

/// A speech recognition model as the phone app's SpeechModel: the built-in ones are Apple's on-device recognizers (owner
/// 25.11.2026: the built-in voices and recognition by default, so the app stays light), the others come from the phone app's
/// catalog (Resources/shared/asr_catalog.json) or a link and live in Application Support/the assistant/asr/<id>/.
struct SpeechModel: Equatable {
    struct File: Equatable { let url: String; let sha256: String; let size: Int64; let mirror: String?
        var archive: Bool { url.hasSuffix(".tar.bz2") }
        var name: String { String(url.split(separator: "/").last ?? "") }
    }
    let id: String
    let name: String
    let language: String
    let languages: String
    let type: String
    let license: String
    let attribution: String
    /// the CPU build's files to fetch and the names it needs (encoder, decoder, joiner, tokens)
    let files: [File]
    let names: [String]
    /// the built-in Apple recognizer's locale (nil for a downloaded model)
    let locale: String?
    var builtIn: Bool { locale != nil }
    var downloadBytes: Int64 { files.reduce(0) { $0 + $1.size } }

    init?(_ json: [String: Any]) {
        guard let id = json["id"] as? String, let cpu = json["cpu"] as? [String: Any] else { return nil }
        self.id = id
        name = json["name"] as? String ?? id
        language = json["language"] as? String ?? ""
        languages = json["languages"] as? String ?? ""
        type = json["type"] as? String ?? ""
        license = json["license"] as? String ?? ""
        attribution = json["attribution"] as? String ?? ""
        files = (cpu["files"] as? [[String: Any]] ?? []).compactMap { f in
            guard let url = f["url"] as? String else { return nil }
            return File(url: url, sha256: f["sha256"] as? String ?? "", size: (f["size"] as? NSNumber)?.int64Value ?? 0,
                        mirror: f["mirror"] as? String)
        }
        names = ["encoder", "decoder", "joiner", "tokens"].compactMap { cpu[$0] as? String }
        locale = nil
    }

    init(apple locale: String, language: String) {
        id = "apple-" + locale
        name = "Apple Speech"
        self.language = language
        languages = ""
        type = "apple"
        license = "iOS"
        attribution = "Apple's on-device speech recognition (iOS)."
        files = []
        names = []
        self.locale = locale
    }
}

/// A value kept for TTL seconds: Settings → Speech draws its whole page again on every change, and the disk reads,
/// recognizers and folder walks behind it made scrolling stutter (owner 26.11.2026).
final class Cached<T> {
    private var value: T?, at = Date.distantPast
    private let ttl: Double, make: () -> T
    private let lock = NSLock()
    init(_ ttl: Double, _ make: @escaping () -> T) { self.ttl = ttl; self.make = make }
    func get() -> T {
        lock.withLock {
            if let value, Date().timeIntervalSince(at) < ttl { return value }
            let fresh = make()
            value = fresh; at = Date()
            return fresh
        }
    }
    func reset() { lock.withLock { value = nil } }
}

/// The installed and offered speech models and the chosen one (the phone app's SpeechStore). The choice is the setting
/// speech_model of the assistant's database (the phone app's id): empty is the built-in recognizer of the phone's language.
enum SpeechStore {
    static let root = Paths.folder("asr")
    #if os(macOS)
    /// Clodex for the Mac (its project.yml shares this file): the one built-in engine is macOS's own dictation —
    /// Clodex catches nothing then (owner 27.11.2026).
    static let builtIns = [SpeechModel(apple: "macos-dictation", language: "macOS dictation")]
    #else
    /// Apple's recognizers the assistant offers built in: Russian (the assistant speaks Russian) and English.
    static let builtIns = [SpeechModel(apple: "ru-RU", language: "Russian"), SpeechModel(apple: "en-US", language: "English")]
    #endif

    static let catalog: [SpeechModel] = {
        guard let url = Bundle.main.url(forResource: "asr_catalog", withExtension: "json", subdirectory: "shared"),
              let data = try? Data(contentsOf: url), let json = JSON.object(data),
              let models = json["models"] as? [[String: Any]] else { return [] }
        return models.compactMap(SpeechModel.init)
    }()

    static func dir(_ model: SpeechModel) -> URL { root.appendingPathComponent(model.id, isDirectory: true) }

    /// The downloaded models: a folder with model.json whose files are all there.
    static func downloaded() -> [SpeechModel] { downloadedCache.get() }
    private static let downloadedCache = Cached(2) { scanDownloaded() }
    private static var runsCache: [String: (ok: Bool, why: String)] = [:]
    private static var sizeCache: [String: Int64] = [:]
    private static let cacheLock = NSLock()

    /// Forgets what the caches hold (a model downloaded, chosen or deleted).
    static func forget() {
        downloadedCache.reset()
        cacheLock.withLock { sizeCache = [:] }
    }

    private static func scanDownloaded() -> [SpeechModel] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return folders.filter { !$0.lastPathComponent.hasPrefix(".") }.compactMap { folder in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("model.json")),
                  let json = JSON.object(data), let model = SpeechModel(json),
                  model.names.allSatisfy({ FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) })
            else { return nil }
            return model
        }.sorted { $0.name < $1.name }
    }

    static func all() -> [SpeechModel] { builtIns + downloaded() }

    /// The built-in recognizer of the phone's language, Russian otherwise.
    static var defaultModel: SpeechModel {
        let phone = Locale.preferredLanguages.first ?? "ru"
        return builtIns.first { phone.hasPrefix(String($0.locale!.prefix(2))) } ?? builtIns[0]
    }

    static func chosen() -> SpeechModel {
        let id = Database.shared.setting("speech_model") ?? ""
        return all().first { $0.id == id } ?? defaultModel
    }

    static func choose(_ id: String) {
        Database.shared.setSetting("speech_model", id == defaultModel.id ? "" : id)
        Log.info("speech", "model chosen", ["model": id])
        forget()
        NotificationCenter.default.post(name: changed, object: nil)
    }

    static let changed = Notification.Name("AssistantSpeechModelChanged")

    /// Whether a model can transcribe now: Apple's needs its on-device recognizer; a downloaded one waits for the
    /// ONNX engine (the next step of the port), its files kept.
    static func runs(_ model: SpeechModel) -> (ok: Bool, why: String) {
        if let known = cacheLock.withLock({ runsCache[model.id] }) { return known }
        let answer = checkRuns(model)
        cacheLock.withLock { runsCache[model.id] = answer }
        return answer
    }

    private static func checkRuns(_ model: SpeechModel) -> (ok: Bool, why: String) {
        #if os(macOS)
        if model.builtIn { return (true, "macOS") }
        #endif
        if let locale = model.locale {
            guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: locale)) else { return (false, "not on this phone") }
            return recognizer.supportsOnDeviceRecognition ? (true, "on device") : (false, "needs the network")
        }
        return model.type == "nemo_transducer" ? (true, "on device · ONNX") : (false, "not running: \(model.type) is not supported yet")
    }

    static func delete(_ model: SpeechModel) {
        guard !model.builtIn else { return }
        if chosen().id == model.id { choose(defaultModel.id) }
        try? FileManager.default.removeItem(at: dir(model))
        Log.info("speech", "model deleted", ["model": model.id])
        forget()
        NotificationCenter.default.post(name: changed, object: nil)
    }

    static func size(_ model: SpeechModel) -> Int64 {
        if let known = cacheLock.withLock({ sizeCache[model.id] }) { return known }
        let bytes = folderSize(model)
        cacheLock.withLock { sizeCache[model.id] = bytes }
        return bytes
    }

    private static func folderSize(_ model: SpeechModel) -> Int64 {
        let files = FileManager.default.enumerator(at: dir(model), includingPropertiesForKeys: [.fileSizeKey])
        var total: Int64 = 0
        while let file = files?.nextObject() as? URL {
            total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }

    static func mb(_ bytes: Int64) -> String {
        bytes >= 1_000_000_000 ? String(format: "%.1f GB", Double(bytes) / 1e9) : "\(max(1, bytes / 1_000_000)) MB"
    }
}
