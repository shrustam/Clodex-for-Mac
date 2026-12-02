import Foundation

/// The speech catalogs — the recognition models (asr_catalog), the voices (tts_catalog), the pronunciation packs
/// (tts_g2p) and RUAccent's files (tts_ruaccent): the app's own copy (Resources/shared) or a newer one from the public
/// repository's main, fetched by refresh() (owner 30.11.2026: «put our voices' list on GitHub and load it dynamically,
/// so as not to change the code in every app»). A fetched catalog is kept only when it has the format this code reads
/// (FORMATS; the app's own copy's, when it has one), parses, and every file it names is an https address on a public
/// host (github.com, huggingface.co), as tools/public_catalog.py keeps them; it holds no mirrors. The newer of the kept
/// copy and the app's own is read. An app may carry no copy of its own (owner 02.12.2026: an app whose AI needs the
/// network anyway): it reads only what it fetched, the lists empty until the first refresh.
enum Catalogs {
    static let NAMES = ["asr_catalog", "tts_catalog", "tts_g2p", "tts_ruaccent"]
    static let BASE = "https://raw.githubusercontent.com/shrustam/Clodex-for-Mac/main/Resources/shared/"
    static let PUBLIC_HOSTS = ["github.com", "huggingface.co"]
    /// The format field each catalog has in the form this code reads (none: the catalog has no such field).
    static let FORMATS: [String: Int] = ["asr_catalog": 1, "tts_catalog": 1]
    /// A refresh at most this often (each start of the app and each look at the speech settings asks for one).
    static let REFRESH_S = 3600.0

    private static let lock = NSLock()
    private static var built: [String: Any] = [:]
    private static var refreshedAt = Date.distantPast
    private static var refreshing = false

    /// A refresh is running.
    static var busy: Bool { lock.withLock { refreshing } }

    static var dir: URL { SpeechStore.root.deletingLastPathComponent().appendingPathComponent("catalogs", isDirectory: true) }
    private static func kept(_ name: String) -> URL { dir.appendingPathComponent(name + ".json") }
    private static func bundled(_ name: String) -> URL? { Bundle.main.url(forResource: name, withExtension: "json", subdirectory: "shared") }

    private static func json(_ data: Data?) -> [String: Any]? {
        data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
    }

    /// A catalog's JSON: the kept copy when it is newer than the app's own (an app built since reads its own).
    static func object(_ name: String) -> [String: Any]? {
        func date(_ url: URL?) -> Date {
            url.flatMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate } ?? .distantPast
        }
        let own = bundled(name)
        if date(kept(name)) > date(own), let fetched = json(try? Data(contentsOf: kept(name))) { return fetched }
        return json(own.flatMap { try? Data(contentsOf: $0) })
    }

    /// What make() builds of a catalog, kept until a refresh brings another one.
    static func memo<T>(_ name: String, _ make: ([String: Any]?) -> T) -> T {
        let key = name + "/" + String(describing: T.self)
        // unwrapped first: a missing key cast to an optional T would read as a kept nil
        if let stored = lock.withLock({ built[key] }), let value = stored as? T { return value }
        let value = make(object(name))
        lock.withLock { built[key] = value }
        return value
    }

    /// Fetches the catalogs from the repository's main in the background (force: even within REFRESH_S); a changed
    /// one is kept, read from then on, and ModelDownloads.changed tells the lists to draw again.
    static func refresh(force: Bool = false) {
        let go = lock.withLock { () -> Bool in
            guard !refreshing, force || Date().timeIntervalSince(refreshedAt) > REFRESH_S else { return false }
            refreshing = true
            return true
        }
        guard go else { return }
        Task.detached(priority: .utility) {
            var changed: [String] = []
            for name in NAMES {
                guard let url = URL(string: BASE + name + ".json") else { continue }
                do {
                    let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
                    let (data, response) = try await URLSession.shared.data(for: request)
                    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                    guard code == 200 else { Log.warn("catalogs", "not fetched", ["name": name, "http": code]); continue }
                    guard let fetched = json(data), let problem = Optional(check(name, fetched)), problem.isEmpty else {
                        Log.warn("catalogs", "fetched catalog refused", ["name": name, "why": json(data).map { check(name, $0) } ?? "not JSON"])
                        continue
                    }
                    if let current = object(name), NSDictionary(dictionary: current).isEqual(to: fetched) { continue }
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    try data.write(to: kept(name), options: .atomic)
                    changed.append(name)
                } catch {
                    Log.info("catalogs", "not fetched", ["name": name, "error": "\(error)"])
                }
            }
            lock.withLock {
                refreshing = false
                refreshedAt = Date()
                if !changed.isEmpty { built.removeAll() }
            }
            guard !changed.isEmpty else { return }
            Log.info("catalogs", "updated from the repository", ["names": changed.joined(separator: ", ")])
            DispatchQueue.main.async { NotificationCenter.default.post(name: ModelDownloads.changed, object: nil) }
        }
    }

    /// Why a fetched catalog is not taken ("" — it is): another format than the app's own copy's (FORMATS when the
    /// app has none), an entry the app cannot read, a file off the public hosts, a mirror.
    static func check(_ name: String, _ fetched: [String: Any]) -> String {
        let own = json(bundled(name).flatMap { try? Data(contentsOf: $0) })
        if (fetched["format"] as? Int) != wanted(name, own: own) { return "another format" }
        var urls: [String] = [], mirrors = 0
        func walk(_ node: Any) {
            if let d = node as? [String: Any] {
                for (k, v) in d {
                    if k == "mirror" { mirrors += 1 } else if k == "url", let s = v as? String { urls.append(s) } else { walk(v) }
                }
            } else if let a = node as? [Any] { a.forEach(walk) }
        }
        walk(fetched)
        if mirrors > 0 { return "has mirrors" }
        if urls.isEmpty { return "no files" }
        for u in urls {
            guard let url = URL(string: u), url.scheme == "https", let host = url.host?.lowercased(),
                  PUBLIC_HOSTS.contains(where: { host == $0 || host.hasSuffix("." + $0) }) else { return "a file off the public hosts: \(u)" }
        }
        switch name {
        case "asr_catalog":
            let models = fetched["models"] as? [[String: Any]] ?? []
            return !models.isEmpty && models.compactMap(SpeechModel.init).count == models.count ? "" : "a model it cannot read"
        case "tts_catalog":
            let voices = fetched["voices"] as? [[String: Any]] ?? []
            return !voices.isEmpty && voices.allSatisfy({ (try? VoicePack.parse($0)) != nil }) ? "" : "a voice it cannot read"
        case "tts_g2p":
            let packs = fetched["packs"] as? [String: [String: Any]] ?? [:]
            return !packs.isEmpty && packs.values.allSatisfy({ FileSet($0) != nil }) ? "" : "a pack it cannot read"
        case "tts_ruaccent":
            return FileSet(fetched) != nil ? "" : "files it cannot read"
        default:
            return "unknown catalog"
        }
    }

    /// The format a fetched catalog must have: the app's own copy's when it carries one, else FORMATS.
    static func wanted(_ name: String, own: [String: Any]?) -> Int? {
        own.map { $0["format"] as? Int } ?? FORMATS[name]
    }
}
