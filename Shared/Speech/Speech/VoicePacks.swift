import CryptoKit
import Foundation

/// A voice of the app's own, downloaded from the catalog or by a link (Settings → Speech → More voices).
/// Its description is model.json: {"id", "name", "language" (a language code: "ru"), "license",
/// "attribution", "type": "vits" (a Piper voice run by ONNX Runtime, PiperVoice), "files": [{"url", "sha256", "size"}]},
/// and, optional: "region" ("GB": English (United Kingdom)), "quality" (Piper's: low, medium, high),
/// "sample" (a file: a recording of the voice, ▶ before downloading), "gender" ("male" or "female": the grammatical
/// gender Clodex uses for itself in this voice), "languages" (every language the voice speaks, its main "language"
/// first: ["ru", "en"]; none — only "language"). A Piper voice needs a *.onnx model and its *.onnx.json; each of its
/// languages needs a pronunciation pack (G2pPacks).
struct VoicePack: Equatable {
    let id: String
    let name: String
    let language: String
    let license: String
    let attribution: String
    let type: String
    let files: [SpeechModel.File]
    var region = ""
    var quality = ""
    var sample: SpeechModel.File?
    /// "male", "female" or "" (not known: no gender is asked of the model).
    var gender = ""
    /// Every language it speaks, `language` first (owner 02.12.2026: a voice speaking Russian and English is shown
    /// with both, offered for either, and gets the pronunciation packs of both).
    var languages: [String] = []

    /// `languages`, never empty: `language` first.
    var spoken: [String] { languages.first == language ? languages : [language] + languages.filter { $0 != language } }

    static func == (a: VoicePack, b: VoicePack) -> Bool { a.id == b.id && a.files == b.files }

    /// model.json as the catalog writes it.
    var json: [String: Any] {
        func file(_ f: SpeechModel.File) -> [String: Any] {
            ["url": f.url, "sha256": f.sha256, "size": NSNumber(value: f.size)]
        }
        var out: [String: Any] = ["format": 1, "id": id, "name": name, "language": language, "license": license,
                                  "attribution": attribution, "type": type, "files": files.map(file)]
        if !region.isEmpty { out["region"] = region }
        if !quality.isEmpty { out["quality"] = quality }
        if let sample { out["sample"] = file(sample) }
        if !gender.isEmpty { out["gender"] = gender }
        if spoken.count > 1 { out["languages"] = spoken }
        return out
    }

    /// "English (United Kingdom)", "Russian": the language with its region; a voice of several languages names them
    /// all, without the region ("Russian, English").
    var title: String {
        let en = Locale(identifier: "en")
        if spoken.count > 1 { return spoken.map { en.localizedString(forLanguageCode: $0) ?? $0 }.joined(separator: ", ") }
        return en.localizedString(forIdentifier: region.isEmpty ? language : language + "_" + region) ?? language
    }

    /// Speaks this language (any of its languages).
    func speaks(_ lang: String) -> Bool { spoken.contains(lang) }

    /// The bytes the files take (what a download brings).
    var bytes: Int64 { files.reduce(0) { $0 + $1.size } }

    /// The same voice and the same files: an installed voice the catalog no longer has to offer.
    func sameFiles(_ other: VoicePack) -> Bool { id == other.id && Set(files.map(\.sha256)) == Set(other.files.map(\.sha256)) }

    struct Failure: Error, CustomStringConvertible { let description: String; init(_ d: String) { description = d } }

    private static let ID = re("^[a-z0-9][a-z0-9._-]{0,63}$")

    static func file(_ json: [String: Any]) throws -> SpeechModel.File {
        let url = (json["url"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        guard url.hasPrefix("https://") else { throw Failure("model.json: file URLs must start with https:// (got \"\(url)\").") }
        let sha = (json["sha256"] as? String ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        guard sha.count == 64, sha.allSatisfy(\.isHexDigit) else { throw Failure("model.json: each file needs its sha256.") }
        let size = (json["size"] as? NSNumber)?.int64Value ?? 0
        guard size > 0 else { throw Failure("model.json: each file needs its size in bytes.") }
        return SpeechModel.File(url: url, sha256: sha, size: size)
    }

    static func parse(_ json: [String: Any]) throws -> VoicePack {
        func text(_ key: String) -> String { (json[key] as? String ?? "").trimmingCharacters(in: .whitespaces) }
        let id = text("id")
        guard ID.has(id) else { throw Failure("model.json: \"id\" must be lowercase letters, digits, dots, dashes (got \"\(id)\").") }
        let type = text("type").isEmpty ? "vits" : text("type")
        guard type == "vits" else { throw Failure("model.json: only Piper voices run (\"type\": \"vits\"), not \"\(type)\".") }
        let language = text("language").lowercased()
        guard re("^[a-z]{2,3}$").has(language) else { throw Failure("model.json: \"language\" must be a language code like \"en\".") }
        let files = try (json["files"] as? [[String: Any]] ?? []).map(file)
        guard !files.isEmpty else { throw Failure("model.json: no \"files\".") }
        // the other languages it speaks: language codes a locale knows, each once, the main one first; others dropped
        let known = Set(Locale.LanguageCode.isoLanguageCodes.map(\.identifier))
        var languages = [language]
        for case let code as String in json["languages"] as? [Any] ?? [] {
            let lang = code.trimmingCharacters(in: .whitespaces).lowercased()
            if re("^[a-z]{2,3}$").has(lang) && known.contains(lang) && !languages.contains(lang) { languages.append(lang) }
        }
        let region = text("region").uppercased()
        guard region.isEmpty || re("^[A-Z]{2}$").has(region) else { throw Failure("model.json: \"region\" must be a country code like \"GB\".") }
        return VoicePack(id: id, name: text("name").isEmpty ? id : text("name"), language: language, license: text("license"),
                         attribution: text("attribution"), type: type, files: files, region: region, quality: text("quality"),
                         sample: try (json["sample"] as? [String: Any]).map(file),
                         gender: ["male", "female"].contains(text("gender").lowercased()) ? text("gender").lowercased() : "",
                         languages: languages)
    }
}

extension VoicePack {
    /// "languages" read, kept and offered (run by --voice-pack-test).
    static func selfTest() -> [String] {
        var failed: [String] = []
        func expect(_ ok: Bool, _ what: String) { if !ok { failed.append("voice pack: " + what) } }
        let file: [String: Any] = ["url": "https://example.org/v.onnx", "sha256": String(repeating: "a", count: 64), "size": 1]
        func pack(_ extra: [String: Any]) -> VoicePack? {
            try? parse(["id": "v", "name": "V", "language": "ru", "files": [file]].merging(extra) { $1 })
        }
        let both = pack(["languages": ["ru", "EN", "en", "xx", "english", 7]])
        expect(both?.spoken == ["ru", "en"], "languages: the main first, known codes once, others dropped (\(both?.spoken ?? []))")
        expect(pack([:])?.spoken == ["ru"], "no languages: only the main one")
        expect(pack(["languages": ["en"]])?.spoken == ["ru", "en"], "the main language put first when missing")
        expect(both?.title == "Russian, English", "a title naming both (\(both?.title ?? ""))")
        expect(pack(["region": "RU"])?.title == "Russian (Russia)", "one language keeps its region")
        expect((both?.json["languages"] as? [String]) == ["ru", "en"] && pack([:])?.json["languages"] == nil, "model.json keeps languages")
        if let both, let again = try? parse(both.json) { expect(again.spoken == ["ru", "en"], "written and read back") }
        else { expect(false, "written and read back") }
        expect(both?.speaks("en") == true && both?.speaks("de") == false, "speaks any of its languages")
        expect(Set(G2pPacks.needed(["ru", "en"])) == Set(["ru", "en"].filter(G2pPacks.supported)), "the packs of all its languages")
        return failed
    }
}

/// The app's own voices: Application Support/<app>/tts/<id>/ with model.json, the voice files and the "ok" mark written
/// after the download was checked (ModelDownloads.install / voice).
enum VoiceStore {
    static let OK = "ok"
    static let root = Paths.folder("tts")

    static func dir(_ pack: VoicePack) -> URL { root.appendingPathComponent(pack.id, isDirectory: true) }

    /// The voices offered for download (More voices), in the order shown within a language: the catalog
    /// (Catalogs: Resources/shared/tts_catalog.json or a newer one from the repository).
    static var catalog: [VoicePack] {
        Catalogs.memo("tts_catalog") { json in
            (json?["voices"] as? [[String: Any]] ?? []).compactMap { v in
                do { return try VoicePack.parse(v) } catch { Log.warn("voice", "catalog entry skipped", ["error": "\(error)"]); return nil }
            }
        }
    }

    static func all() -> [VoicePack] { installed.get() }
    private static let installed = Cached(2) { scan() }
    /// Forgets the installed voices read (one installed or deleted).
    static func forget() { installed.reset() }

    private static func scan() -> [VoicePack] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return folders.sorted { $0.lastPathComponent < $1.lastPathComponent }.compactMap { folder in
            guard !folder.lastPathComponent.hasPrefix("."),
                  FileManager.default.fileExists(atPath: folder.appendingPathComponent(OK).path),
                  let data = try? Data(contentsOf: folder.appendingPathComponent("model.json")),
                  let json = JSON.object(data) else { return nil }
            return try? VoicePack.parse(json)
        }
    }

    static func find(_ id: String) -> VoicePack? { all().first { $0.id == id } }

    /// The catalog's voices of these languages not installed with the same files; an installed one with other files
    /// is offered as an update.
    static func offered(_ languages: [String], installed: [VoicePack] = all()) -> [VoicePack] {
        catalog.filter { voice in voice.spoken.contains(where: languages.contains) && !installed.contains { $0.sameFiles(voice) } }
    }

    /// An installed voice that this catalog voice replaces (the same id, other files).
    static func update(_ voice: VoicePack, installed: [VoicePack]) -> VoicePack? {
        installed.first { $0.id == voice.id && !$0.sameFiles(voice) }
    }

    static func bytes(_ pack: VoicePack) -> Int64 { folderBytes(dir(pack)) }

    static func folderBytes(_ dir: URL) -> Int64 {
        let files = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey])
        var total: Int64 = 0
        while let file = files?.nextObject() as? URL { total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        return total
    }

    static func delete(_ pack: VoicePack) {
        try? FileManager.default.removeItem(at: dir(pack))
        forget()
        Log.info("voice", "voice deleted", ["voice": pack.id])
    }
}

/// A set of files to download into one folder, keeping their paths (a G2P language pack, RUAccent's files):
/// {"license", "attribution", "files": [{"path", "url", "sha256", "size"}]}. Its mark, the sha256 of its
/// files' sha256s, is what the folder's "ok" holds once all is there (a new set downloads again).
struct FileSet {
    let license: String
    let attribution: String
    let files: [(path: String, file: SpeechModel.File)]

    var mark: String { sha256Of(files.map(\.file.sha256).joined()) }

    init?(_ json: [String: Any]) {
        guard let list = json["files"] as? [[String: Any]] else { return nil }
        license = json["license"] as? String ?? ""
        attribution = json["attribution"] as? String ?? ""
        files = list.compactMap { f in
            guard let path = f["path"] as? String, let file = try? VoicePack.file(f) else { return nil }
            return (path, file)
        }
        if files.count != list.count { return nil }
    }

    var bytes: Int64 { files.reduce(0) { $0 + $1.file.size } }

    static func load(_ name: String) -> [String: Any]? { Catalogs.object(name) }

    /// Whether dir holds the set (its "ok" says the set's mark).
    func ready(_ dir: URL) -> Bool {
        (try? String(contentsOf: dir.appendingPathComponent(VoiceStore.OK), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) == mark
    }
}

func sha256Of(_ text: String) -> String { SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined() }

/// The language packs of the own G2P: text to the espeak phonemes Piper voices are trained on, without espeak-ng
/// (GPL). A Piper voice speaks only a language with a pack: Resources/shared/tts_g2p.json lists
/// them. Each is tts/.g2p/<lang>/ with the "ok" mark; it comes by itself with a voice of
/// its language (right after the voice's download, or when the voice is to speak without it).
enum G2pPacks {
    static func key(_ lang: String) -> String { "g2p:" + lang }

    /// The packs known, by language.
    static var catalog: [String: FileSet] {
        Catalogs.memo("tts_g2p") { json in (json?["packs"] as? [String: [String: Any]] ?? [:]).compactMapValues(FileSet.init) }
    }

    static func supported(_ lang: String) -> Bool { catalog[lang] != nil }

    /// The packs voices of these languages need: their own, and English for the Latin words in any text (iPhone,
    /// Telegram).
    static func needed(_ languages: [String]) -> [String] {
        if languages.isEmpty { return [] }
        var out: [String] = []
        for lang in languages + [LATIN] where supported(lang) && !out.contains(lang) { out.append(lang) }
        return out
    }
    private static let LATIN = "en"

    static func dir(_ lang: String) -> URL { VoiceStore.root.appendingPathComponent(".g2p/\(lang)", isDirectory: true) }

    static func ready(_ lang: String) -> Bool { catalog[lang]?.ready(dir(lang)) ?? false }

    /// Downloads a language's pack unless it is there, coming or unknown; done(true) once it is.
    static func download(_ lang: String, done: @escaping (Bool) -> Void = { _ in }) {
        guard let set = catalog[lang], !ready(lang), !ModelDownloads.shared.busy(key(lang)) else { return }
        Log.info("g2p", "downloading a pack", ["lang": lang])
        ModelDownloads.shared.files(key(lang), "Pronunciation (\(lang))", dir: dir(lang), set: set) { ok in
            if ok { g2p.forget() }
            done(ok)
        }
    }

    /// The packs of the languages downloaded, each loaded with its first word and then kept (a pack of a language
    /// in use: about 30 MB with its model).
    static let g2p = G2p(folder: { lang in G2pPacks.supported(lang) && G2pPacks.ready(lang) ? G2pPacks.dir(lang) : nil },
                         model: { try OrtG2pModel($0) })
}

/// The stress of the Russian Piper voices (RuAccent): RUAccent's files (Resources/shared/
/// tts_ruaccent.json: the tiny mode, about 59 MB, from Hugging Face by commit, a copy on the owner's server) in
/// tts/.ruaccent with the "ok" mark holding the set's mark. They come by themselves with a Russian voice of the app's
/// own. Loaded with the first Russian sentence (or the voice's preload), then kept: about 90 MB with the
/// dictionaries. Its '+' marks go to the own G2P, whose Russian model reads them.
enum RuStress {
    /// Whether the Russian voices take RUAccent's stress (off: no download, the G2P guesses the stress itself).
    static let SPEAKS = true
    static let KEY = "stress:ru"

    static var pack: FileSet? { Catalogs.memo("tts_ruaccent") { json in json.flatMap(FileSet.init) } }

    static let dir = VoiceStore.root.appendingPathComponent(".ruaccent", isDirectory: true)

    static func ready() -> Bool { pack?.ready(dir) ?? false }

    /// Downloads the files unless they are there or coming; done(true) once they are.
    static func download(done: @escaping (Bool) -> Void = { _ in }) {
        guard SPEAKS, let pack, !ready(), !ModelDownloads.shared.busy(KEY) else { return }
        Log.info("stress", "downloading RUAccent")
        ModelDownloads.shared.files(KEY, "Russian stress", dir: dir, set: pack, done: done)
    }

    private static var loaded: RuAccent?
    private static var failedAt = Date.distantPast
    private static let lock = NSLock()

    /// The loaded RUAccent, loading it now (seconds) if its files are there; nil: not downloaded or broken.
    static func get() -> RuAccent? {
        lock.withLock {
            if let loaded { return loaded }
            guard ready() else { return nil }
            // a broken file is not loaded again at every sentence: once a minute at most
            if Date().timeIntervalSince(failedAt) < 60 { return nil }
            do {
                let started = Date()
                let dictionary = try RuAccent.dictionary(dir)
                let middle = Date()
                let accent = RuAccent(try OnnxAccentModels(dir), dictionary)
                loaded = accent
                Log.info("stress", "RUAccent loaded", ["dictionaries_ms": Int(middle.timeIntervalSince(started) * 1000),
                                                      "models_ms": Int(Date().timeIntervalSince(middle) * 1000)])
                return accent
            } catch {
                failedAt = Date()
                Log.error("stress", "RUAccent did not load", ["error": "\(error)"])
                return nil
            }
        }
    }

    private static let use = NSLock()

    /// Text with RUAccent's '+' before the stressed vowels (a '+' already there wins), for the own G2P. The text as
    /// it is when RUAccent is not there.
    static func marked(_ text: String) -> String {
        guard SPEAKS, let accent = get() else { return text }
        let started = Date()
        do {
            let marked = try use.withLock { try accent.accent(text) }
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            if ms > 150 { Log.warn("stress", "slow", ["ms": ms, "characters": text.count]) }
            return marked
        } catch {
            Log.error("stress", "failed", ["error": "\(error)"])
            return text
        }
    }
}

extension PiperVoice {
    /// A voice of the app's own with the app's packs and stress (G2pPacks, RuStress).
    static func load(dir: URL) throws -> PiperVoice {
        try load(dir: dir, g2p: G2pPacks.g2p, stress: RuStress.SPEAKS ? { RuStress.marked($0) } : nil)
    }

    /// The files the voice's language needs and are missing: its pronunciation packs and, for Russian, RUAccent.
    static func languageFilesMissing(_ language: String) -> [String] { languageFilesMissing([language]) }

    /// What a voice of these languages still needs: each one's pronunciation pack, Russian's stress.
    static func languageFilesMissing(_ languages: [String]) -> [String] {
        var out = G2pPacks.needed(languages).filter { !G2pPacks.ready($0) }.map { "pronunciation (\($0))" }
        if languages.contains("ru") && RuStress.SPEAKS && !RuStress.ready() { out.append("Russian stress") }
        return out
    }

    static func downloadLanguageFiles(_ language: String, done: @escaping () -> Void = {}) { downloadLanguageFiles([language], done: done) }

    /// Downloads what languageFilesMissing names; done() after each file set that came.
    static func downloadLanguageFiles(_ languages: [String], done: @escaping () -> Void = {}) {
        for lang in G2pPacks.needed(languages) { G2pPacks.download(lang) { if $0 { done() } } }
        if languages.contains("ru") { RuStress.download { if $0 { done() } } }
    }
}
