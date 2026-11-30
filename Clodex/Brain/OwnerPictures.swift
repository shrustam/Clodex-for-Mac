import Foundation

/// The pictures the owner gave in this conversation, so a task passed on can carry them (30.11.2026: a screenshot the
/// owner asked to attach reached the model only as an image of its request, and the executor got just its description).
/// The last few of the last half hour stay in memory; a task that asks for them gets them as PNG files under
/// Application Support/Clodex/pictures, which Claude reads and Codex views. Files older than three days are removed.
enum OwnerPictures {
    static let KEEP = 5
    static let FRESH: TimeInterval = 30 * 60
    static let STALE: TimeInterval = 3 * 24 * 3600

    private static let lock = NSLock()
    nonisolated(unsafe) private static var recent: [(at: Date, data: Data)] = []

    static func add(_ pictures: [Data], at: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        recent = Array((recent + pictures.map { (at, $0) }).suffix(KEEP))
    }

    /// The fresh pictures saved as files: their paths, oldest first; none when none are fresh or saving failed.
    static func saved(now: Date = Date()) -> [String] {
        lock.lock()
        let fresh = recent.filter { now.timeIntervalSince($0.at) <= FRESH }
        lock.unlock()
        guard !fresh.isEmpty else { return [] }
        let folder = Paths.folder("pictures")
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        clean(folder, now: now)
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        var paths: [String] = []
        for (n, p) in fresh.enumerated() {
            let url = folder.appendingPathComponent("\(stamp.string(from: p.at))-\(n + 1).png")
            do {
                try p.data.write(to: url, options: .atomic)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                paths.append(url.path)
            } catch {
                Log.warn("brain", "picture not saved", ["error": "\(error)"])
            }
        }
        return paths
    }

    /// The line a task's details get, or "" when there is nothing to attach.
    static func line(now: Date = Date()) -> String {
        let paths = saved(now: now)
        Log.info("brain", "pictures attached", ["count": paths.count])
        return paths.isEmpty ? "" : "\n\nPictures from the owner (open them): " + paths.joined(separator: ", ")
    }

    private static func clean(_ folder: URL, now: Date) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for f in files {
            let at = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? now
            if now.timeIntervalSince(at) > STALE { try? fm.removeItem(at: f) }
        }
    }
}
