import CryptoKit
import Foundation

/// Downloads of speech models and voices: every file of a model's CPU build from its address
/// (its mirror, when the catalog gives one and the source fails), checked by size and sha256, a .tar.bz2 archive unpacked flat
/// keeping the files the model names; the model appears in asr/<id>/ only when all is there. The same for the app's own
/// voices (tts/<id>/), their pronunciation packs and RUAccent's files (files(): a set into a folder with the "ok"
/// mark). Downloads run side by side, each reports its progress by key, Cancel stops one. Shared with Clodex for the
/// Mac (Clodex for Mac's project.yml), the voices' parts too since 27.11.2026.
final class ModelDownloads: NSObject, URLSessionDownloadDelegate {
    static let shared = ModelDownloads()
    struct Progress { let key: String; let text: String; let done: Int64; let total: Int64; let failed: Bool; let finished: Bool }
    static let changed = Notification.Name("SpeechDownloadChanged")
    static let LINK = "link"
    static let VOICE_LINK = "voice-link"

    private(set) var progress: [String: Progress] = [:]
    private var posted: [String: Date] = [:]
    static let POST_S = 0.5
    private var tasks: [String: Task<Void, Never>] = [:]
    private var running: [Int: (key: String, before: Int64, total: Int64, title: String)] = [:]
    /// One session, made at once: a lazy var made from two threads (the packs of two languages fetched side by side)
    /// gave two sessions whose task ids collide in running and waiting, and one download never ended.
    private var session: URLSession!
    private let lock = NSLock()

    override init() {
        super.init()
        session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
    }

    static func key(_ model: SpeechModel) -> String { "model:" + model.id }
    static func key(_ voice: VoicePack) -> String { "voice:" + voice.id }
    func busy(_ key: String) -> Bool { lock.withLock { tasks[key] != nil } }

    func cancel(_ key: String) {
        lock.withLock { tasks[key] }?.cancel()
    }

    /// A catalog model: downloaded, unpacked, its model.json written; done(the model or nil).
    func install(_ model: SpeechModel, json: [String: Any], done: @escaping (SpeechModel?) -> Void) {
        start(Self.key(model), model.name) {
            try await self.fetchModel(model, json: json, key: Self.key(model))
            return model
        } done: { done($0) }
    }

    /// A model by a link to its model.json («Add by link»); archives by a link come with the engine.
    func add(link: String, done: @escaping (SpeechModel?) -> Void) {
        start(Self.LINK, "Model") {
            guard link.hasPrefix("https://"), let url = URL(string: link) else { throw Failure("Paste an https:// link.") }
            guard url.path.hasSuffix(".json") else { throw Failure("Paste a link to a model.json.") }
            let (data, _) = try await URLSession.shared.data(from: url)
            guard let json = JSON.object(data), let model = SpeechModel(json) else { throw Failure("Not a model.json.") }
            try await self.fetchModel(model, json: json, key: Self.LINK)
            return model
        } done: { done($0) }
    }

    struct Failure: Error, CustomStringConvertible { let description: String; init(_ d: String) { description = d } }

    /// A set of files into dir, keeping their folders (RUAccent's files, a G2P language pack), with the "ok" mark
    /// holding the set's mark; done(true) when ready.
    func files(_ key: String, _ title: String, dir: URL, set: FileSet, done: @escaping (Bool) -> Void) {
        start(key, title) {
            try await self.fetchSet(set, into: dir, key: key, title: title)
            return true
        } done: { done($0 == true) }
    }

    /// A voice of the app's own by a link to its model.json («Add by link» of More voices).
    func voice(link: String, done: @escaping (VoicePack?) -> Void) {
        start(Self.VOICE_LINK, "Voice") {
            guard link.hasPrefix("https://"), let url = URL(string: link) else { throw Failure("Paste an https:// link.") }
            guard url.path.hasSuffix(".json") else { throw Failure("Paste a link to a voice's model.json.") }
            let (data, _) = try await URLSession.shared.data(from: url)
            guard let json = JSON.object(data) else { throw Failure("Not a model.json.") }
            let pack = try VoicePack.parse(json)
            try await self.fetchVoice(pack, key: Self.VOICE_LINK)
            return pack
        } done: { done($0) }
    }

    /// A voice of the catalog (VoiceStore.catalog); it replaces an installed voice with its id.
    func install(_ voice: VoicePack, done: @escaping (VoicePack?) -> Void) {
        start(Self.key(voice), voice.name) {
            try await self.fetchVoice(voice, key: Self.key(voice))
            return voice
        } done: { done($0) }
    }

    private func start<T>(_ key: String, _ title: String, work: @escaping () async throws -> T,
                          done: @escaping (T?) -> Void) {
        let task = Task.detached { [self] in
            var got: T?
            do {
                got = try await work()
                report(key, "\(title) ready", 1, 1, finished: true)
                Log.info("speech", "download ready", ["what": title])
            } catch is CancellationError {
                report(key, "Cancelled", 0, 0, finished: true)
                Log.info("speech", "download cancelled", ["what": title])
            } catch let error as URLError where error.code == .cancelled {
                report(key, "Cancelled", 0, 0, finished: true)
            } catch {
                report(key, "\(title): \(error)", 0, 0, failed: true, finished: true)
                Log.warn("speech", "download failed", ["what": title, "error": "\(error)"])
            }
            lock.withLock { tasks[key] = nil }
            let result = got
            SpeechStore.forget()
            VoiceStore.forget()
            await MainActor.run {
                done(result)
                NotificationCenter.default.post(name: SpeechStore.changed, object: nil)
                NotificationCenter.default.post(name: Self.changed, object: key)
            }
        }
        lock.withLock { tasks[key] = task }
        report(key, "\(title): starting…", 0, 0)
    }

    private func report(_ key: String, _ text: String, _ done: Int64, _ total: Int64, failed: Bool = false, finished: Bool = false) {
        // a page redrawn for every received piece stutters: at most POST_S apart, the end always
        let post: Bool = lock.withLock {
            progress[key] = Progress(key: key, text: text, done: done, total: total, failed: failed, finished: finished)
            guard finished || Date().timeIntervalSince(posted[key] ?? .distantPast) >= Self.POST_S else { return false }
            posted[key] = Date()
            return true
        }
        if post { DispatchQueue.main.async { NotificationCenter.default.post(name: Self.changed, object: key) } }
    }

    private func fetchModel(_ model: SpeechModel, json: [String: Any], key: String) async throws {
        let fm = FileManager.default
        let total = model.downloadBytes
        let free = (try? Paths.root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? Int64.max
        let need = model.files.reduce(Int64(50_000_000)) { $0 + ($1.archive ? $1.size * 2 : $1.size) }
        guard free >= need else { throw Failure("Not enough free space: \(SpeechStore.mb(need)) needed, \(SpeechStore.mb(free)) free.") }
        let staging = SpeechStore.root.appendingPathComponent(".staging-\(model.id)", isDirectory: true)
        try? fm.removeItem(at: staging)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        var before: Int64 = 0
        for file in model.files {
            try Task.checkCancellation()
            let part = try await fetch(file, key: key, title: model.name, before: before, total: total)
            defer { try? fm.removeItem(at: part) }
            if file.archive {
                report(key, "\(model.name): unpacking", before, total)
                try Untar.bz2(part, into: staging, keep: Set(model.names))
            } else {
                try fm.moveItem(at: part, to: staging.appendingPathComponent(file.name))
            }
            before += file.size
        }
        let missing = model.names.filter { !fm.fileExists(atPath: staging.appendingPathComponent($0).path) }
        guard missing.isEmpty else { throw Failure("The download has no \(missing.joined(separator: ", ")).") }
        try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted]).write(to: staging.appendingPathComponent("model.json"))
        let target = SpeechStore.dir(model)
        try? fm.removeItem(at: target)
        try fm.moveItem(at: staging, to: target)
    }

    private func roomFor(_ files: [SpeechModel.File]) throws {
        let free = (try? Paths.root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? Int64.max
        let need = files.reduce(Int64(50_000_000)) { $0 + $1.size }
        guard free >= need else { throw Failure("Not enough free space: \(SpeechStore.mb(need)) needed, \(SpeechStore.mb(free)) free.") }
    }

    private func fetchSet(_ set: FileSet, into dir: URL, key: String, title: String) async throws {
        let fm = FileManager.default
        try roomFor(set.files.map(\.file))
        let root = dir.deletingLastPathComponent()
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let staging = root.appendingPathComponent(".staging-" + dir.lastPathComponent.trimmingCharacters(in: CharacterSet(charactersIn: ".")), isDirectory: true)
        try? fm.removeItem(at: staging)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        let total = set.files.reduce(Int64(0)) { $0 + $1.file.size }
        var before: Int64 = 0
        for f in set.files {
            try Task.checkCancellation()
            let part = try await fetch(f.file, key: key, title: title, before: before, total: total)
            defer { try? fm.removeItem(at: part) }
            let target = staging.appendingPathComponent(f.path)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: part, to: target)
            before += f.file.size
        }
        try Task.checkCancellation()
        try Data(set.mark.utf8).write(to: staging.appendingPathComponent(VoiceStore.OK))
        try? fm.removeItem(at: dir)
        try fm.moveItem(at: staging, to: dir)
    }

    private func fetchVoice(_ pack: VoicePack, key: String) async throws {
        guard G2pPacks.supported(pack.language) else {
            throw Failure("\(pack.title) cannot be read aloud yet: no pronunciation pack for it.")
        }
        guard !pack.files.contains(where: \.archive) else { throw Failure("A voice comes as its own files, not an archive.") }
        let fm = FileManager.default
        try roomFor(pack.files)
        let staging = VoiceStore.root.appendingPathComponent(".staging-voice-\(pack.id)", isDirectory: true)
        try? fm.removeItem(at: staging)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        let total = pack.bytes
        var before: Int64 = 0
        for file in pack.files {
            try Task.checkCancellation()
            let part = try await fetch(file, key: key, title: pack.name, before: before, total: total)
            defer { try? fm.removeItem(at: part) }
            try fm.moveItem(at: part, to: staging.appendingPathComponent(file.name))
            before += file.size
        }
        guard PiperVoice.piperModel(staging) != nil else { throw Failure("The voice has no .onnx model with its .onnx.json.") }
        try Task.checkCancellation()
        try JSONSerialization.data(withJSONObject: pack.json, options: [.prettyPrinted, .sortedKeys]).write(to: staging.appendingPathComponent("model.json"))
        try Data("ok".utf8).write(to: staging.appendingPathComponent(VoiceStore.OK))
        let target = VoiceStore.dir(pack)
        try? fm.removeItem(at: target)
        try fm.moveItem(at: staging, to: target)
        Log.info("voice", "voice installed", ["voice": pack.id])
    }

    /// One file, from its address or its mirror; checked by size and sha256.
    private func fetch(_ file: SpeechModel.File, key: String, title: String, before: Int64, total: Int64) async throws -> URL {
        var lastError: Error = Failure("no address")
        for address in [file.url, file.mirror].compactMap({ $0 }) {
            guard let url = URL(string: address) else { continue }
            do {
                let task = session.downloadTask(with: url)
                lock.withLock { running[task.taskIdentifier] = (key, before, total, title) }
                let part: URL = try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { continuation in
                        lock.withLock { waiting[task.taskIdentifier] = continuation }
                        task.resume()
                    }
                } onCancel: { task.cancel() }
                try check(part, file)
                return part
            } catch is CancellationError { throw CancellationError() } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch {
                lastError = error
                Log.warn("speech", "download source failed", ["url": address, "error": "\(error)"])
            }
        }
        throw lastError
    }

    private func check(_ part: URL, _ file: SpeechModel.File) throws {
        let size = (try? FileManager.default.attributesOfItem(atPath: part.path)[.size] as? NSNumber)?.int64Value ?? 0
        if file.size > 0 && size != file.size { throw Failure("\(file.name): \(size) bytes instead of \(file.size).") }
        guard !file.sha256.isEmpty else { return }
        let handle = try FileHandle(forReadingFrom: part)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty { hash.update(data: chunk) }
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        if digest != file.sha256 { throw Failure("\(file.name): wrong checksum.") }
    }

    private var waiting: [Int: CheckedContinuation<URL, Error>] = [:]

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard let job = lock.withLock({ running[downloadTask.taskIdentifier] }) else { return }
        let done = job.before + totalBytesWritten
        let total = max(job.total, done)
        report(job.key, "\(job.title): \(SpeechStore.mb(done)) of \(SpeechStore.mb(total))", done, total)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // the file is gone when this returns: kept as a .part beside the models
        let part = SpeechStore.root.appendingPathComponent(".part-\(downloadTask.taskIdentifier)-\(UUID().uuidString)")
        let moved = Result { try FileManager.default.moveItem(at: location, to: part) }
        let code = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        let continuation = lock.withLock { () -> CheckedContinuation<URL, Error>? in
            running[downloadTask.taskIdentifier] = nil
            return waiting.removeValue(forKey: downloadTask.taskIdentifier)
        }
        switch moved {
        case .success where (200..<300).contains(code): continuation?.resume(returning: part)
        case .success:
            try? FileManager.default.removeItem(at: part)
            continuation?.resume(throwing: Failure("HTTP \(code)"))
        case .failure(let error): continuation?.resume(throwing: error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        let continuation = lock.withLock { () -> CheckedContinuation<URL, Error>? in
            running[task.taskIdentifier] = nil
            return waiting.removeValue(forKey: task.taskIdentifier)
        }
        continuation?.resume(throwing: error)
    }
}

/// A .tar.bz2 archive unpacked flat (libbz2 of iOS): only the files whose last path part is in keep.
enum Untar {
    static func bz2(_ archive: URL, into dir: URL, keep: Set<String>) throws {
        guard let file = fopen(archive.path, "rb") else { throw ModelDownloads.Failure("cannot open the archive") }
        defer { fclose(file) }
        var error: Int32 = 0
        guard let bz = BZ2_bzReadOpen(&error, file, 0, 0, nil, 0), error == BZ_OK else { throw ModelDownloads.Failure("not a bzip2 archive") }
        defer { BZ2_bzReadClose(&error, bz) }
        var finished = false
        func read(_ count: Int) throws -> Data {
            var out = Data(capacity: count)
            var buffer = [UInt8](repeating: 0, count: min(count, 1 << 20))
            while out.count < count && !finished {
                let want = Int32(min(buffer.count, count - out.count))
                let got = BZ2_bzRead(&error, bz, &buffer, want)
                if error != BZ_OK && error != BZ_STREAM_END { throw ModelDownloads.Failure("the archive is broken (\(error))") }
                if got > 0 { out.append(buffer, count: Int(got)) }
                if error == BZ_STREAM_END { finished = true }
            }
            return out
        }
        var longName: String?
        while true {
            try Task.checkCancellation()
            let header = try read(512)
            if header.count < 512 || header.allSatisfy({ $0 == 0 }) { break }
            func field(_ from: Int, _ length: Int) -> String {
                String(decoding: header[from..<(from + length)].prefix { $0 != 0 }, as: UTF8.self)
            }
            let size = Int(field(124, 12).trimmingCharacters(in: .whitespaces), radix: 8) ?? 0
            let kind = header[156]
            var name = field(0, 100)
            let prefix = field(345, 155)
            if !prefix.isEmpty { name = prefix + "/" + name }
            if let long = longName { name = long; longName = nil }
            let padded = (size + 511) / 512 * 512
            if kind == UInt8(ascii: "L") {   // GNU long name: the next entry's name
                longName = String(decoding: try read(padded).prefix(size).prefix { $0 != 0 }, as: UTF8.self)
                continue
            }
            let base = String(name.split(separator: "/").last ?? "")
            if (kind == 0 || kind == UInt8(ascii: "0")) && keep.contains(base) {
                let target = dir.appendingPathComponent(base)
                FileManager.default.createFile(atPath: target.path, contents: nil)
                let out = try FileHandle(forWritingTo: target)
                var left = size
                while left > 0 {
                    let chunk = try read(min(left, 4 << 20))
                    if chunk.isEmpty { break }
                    out.write(chunk)
                    left -= chunk.count
                }
                try out.close()
                _ = try read(padded - size)
            } else {
                var left = padded
                while left > 0 { let chunk = try read(min(left, 4 << 20)); if chunk.isEmpty { break }; left -= chunk.count }
            }
            if finished { break }
        }
    }
}
