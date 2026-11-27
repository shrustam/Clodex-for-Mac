import AppKit
import Foundation

/// Updates from GitHub releases (owner 27.11.2026: «чтобы Clodex сам обновлялся»; a critic's choice of three: from
/// the source, not a prebuilt app — it keeps the user's own signature, so macOS keeps the Microphone and Accessibility
/// permissions, and the user's Local.xcconfig and Private/ extensions; Gatekeeper is not involved).
/// A release is a git tag vX.Y.Z on main with a GitHub release. Every CHECK_S the app asks GitHub for the latest
/// release (no drafts, no pre-releases); a newer version than its own, with auto-update on, runs tools/update.sh in the
/// folder it was built from (ClodexSource, recorded by the build): the tag fast-forwarded into the clean checkout,
/// ./run.sh builds before it touches the installed app, a failed build puts the checkout back, a new app that does
/// not start is replaced by the previous one. A tag that failed is not tried again.
final class Updater: ObservableObject {
    static let shared = Updater()
    static let CHECK_S = 6 * 3600.0
    static let REPO = "shrustam/Clodex-for-Mac"

    @Published private(set) var status = ""
    @Published var auto: Bool { didSet { UserDefaults.standard.set(auto, forKey: "auto_update") } }
    private var timer: Timer?
    private var etag: String?

    private init() { auto = UserDefaults.standard.object(forKey: "auto_update") as? Bool ?? true }

    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }
    static var source: String? {
        guard let path = Bundle.main.object(forInfoDictionaryKey: "ClodexSource") as? String, !path.isEmpty else { return nil }
        let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        return FileManager.default.fileExists(atPath: real + "/.git") ? real : nil
    }

    func start() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: Self.CHECK_S, repeats: true) { [weak self] _ in self?.check() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in self?.check() }
    }

    /// Asks GitHub for the latest release; installs a newer one when auto-update is on (or `install` says so).
    func check(install: Bool = false) {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.REPO)/releases/latest")!, timeoutInterval: 30)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Clodex-for-Mac", forHTTPHeaderField: "User-Agent")
        if let etag, !install { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            let http = response as? HTTPURLResponse
            DispatchQueue.main.async {
                guard let self else { return }
                if http?.statusCode == 304 { return }
                guard http?.statusCode == 200, let data, let json = JSON.object(data), let tag = json["tag_name"] as? String else {
                    if http?.statusCode != 404 { Log.warn("update", "check failed", ["status": http?.statusCode ?? 0, "error": "\(error.map { "\($0)" } ?? "")"]) }
                    return
                }
                self.etag = http?.value(forHTTPHeaderField: "ETag")
                let latest = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
                guard Self.newer(latest, than: Self.version) else { self.status = ""; return }
                if UserDefaults.standard.string(forKey: "update_failed_tag") == tag && !install {
                    self.status = "Update \(tag) failed before: see ~/Library/Logs/Clodex/update.log"
                    return
                }
                Log.info("update", "newer release", ["tag": tag, "have": Self.version])
                if self.auto || install { self.install(tag) } else { self.status = "Clodex \(tag) is available" }
            }
        }.resume()
    }

    private func install(_ tag: String) {
        guard let source = Self.source else {
            status = "Clodex \(tag) is available: this copy was not built from a git checkout, update it by hand."
            return
        }
        let script = source + "/tools/update.sh"
        guard FileManager.default.isExecutableFile(atPath: script) else { status = "Clodex \(tag) is available"; return }
        status = "Updating to \(tag)…"
        Log.info("update", "installing", ["tag": tag, "source": source])
        let log = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Clodex/update.log")
        try? FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: log.path) { FileManager.default.createFile(atPath: log.path, contents: nil) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        // a login shell: Homebrew's PATH (xcodegen) as in Terminal; the script outlives the app it replaces
        p.arguments = ["-l", "-c", "\"$0\" \"$1\" \"$2\" >> \"$3\" 2>&1", script, source, tag, log.path]
        p.terminationHandler = { proc in
            DispatchQueue.main.async {
                // reached only when the script ended without replacing this app: its build failed
                if proc.terminationStatus != 0 {
                    UserDefaults.standard.set(tag, forKey: "update_failed_tag")
                    Updater.shared.status = "Update \(tag) failed: see ~/Library/Logs/Clodex/update.log"
                    Log.warn("update", "failed", ["tag": tag, "status": proc.terminationStatus])
                }
            }
        }
        do { try p.run() } catch { status = "Update did not start: \(error)" }
    }

    /// "0.10.1" > "0.9"
    static func newer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }
}
