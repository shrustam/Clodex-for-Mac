import AppKit
import CryptoKit
import Foundation

/// Updates from GitHub releases (owner 27.11.2026: Clodex updates itself; a critic's choice of three: from
/// the source, not a prebuilt app — it keeps the user's own signature, so macOS keeps the Microphone and Accessibility
/// permissions, and the user's Local.xcconfig and Private/ extensions; Gatekeeper is not involved).
/// A release is a git tag vX.Y.Z on main with a GitHub release. Every CHECK_S the app asks GitHub for the latest
/// release (no drafts, no pre-releases); a newer version than its own, with auto-update on, runs tools/update.sh in the
/// folder it was built from (ClodexSource, recorded by the build): the tag fast-forwarded into the clean checkout,
/// ./run.sh builds before it touches the installed app, a failed build puts the checkout back, a new app that does
/// not start is replaced by the previous one. A tag that failed is not tried again. A ready-made app (installed from
/// a release's zip, without Xcode) takes the release's zip instead (installReady).
final class Updater: ObservableObject {
    static let shared = Updater()
    static let CHECK_S = 6 * 3600.0
    static let REPO = "shrustam/Clodex-for-Mac"

    @Published private(set) var status = ""
    @Published var auto: Bool { didSet { UserDefaults.standard.set(auto, forKey: "auto_update") } }
    private var timer: Timer?
    private var etag: String?

    // on by default (owner 29.11.2026, checking a new user's defaults; it was off after the security audit of
    // 28.11.2026): the user turns it off in General → Updates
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
                if self.auto || install { self.install(tag, release: json) } else { self.status = "Clodex \(tag) is available" }
            }
        }.resume()
    }

    private func install(_ tag: String, release: [String: Any]) {
        guard let source = Self.source else { installReady(tag, release: release); return }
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
                if proc.terminationStatus == 11 {
                    // the user's own changes and the release touch the same lines: the agent merges them by hand
                    UserDefaults.standard.set(tag, forKey: "update_failed_tag")
                    Updater.shared.status = "Clodex \(tag) conflicts with your own changes: this version stays"
                    Brain.shared.problem("update", "the release \(tag) conflicts with the user's own changes to Clodex in \(source); Clodex keeps its version. Offer to hand merging the release into their changes (and building it) to their fix agent")
                    Log.warn("update", "conflicts with the user's changes", ["tag": tag])
                } else if proc.terminationStatus != 0 {
                    UserDefaults.standard.set(tag, forKey: "update_failed_tag")
                    Updater.shared.status = "Update \(tag) failed: see ~/Library/Logs/Clodex/update.log"
                    Brain.shared.problem("update", "the update to \(tag) failed (exit \(proc.terminationStatus)); its log is ~/Library/Logs/Clodex/update.log")
                    Log.warn("update", "failed", ["tag": tag, "status": proc.terminationStatus])
                }
            }
        }
        do { try p.run() } catch { status = "Update did not start: \(error)" }
    }

    // MARK: a ready-made app (installed from a release's zip, without Xcode)

    /// The release's zip (Clodex-X.Y.Z-macOS-arm64.zip), checked by the SHA-256 its notes give, unpacked and checked
    /// by codesign; a small script then swaps the app in /Applications once this one has quit, starts the new one and
    /// puts the previous one back if the new one does not start within 30 s.
    private func installReady(_ tag: String, release: [String: Any]) {
        let assets = release["assets"] as? [[String: Any]] ?? []
        guard let asset = assets.first(where: { ($0["name"] as? String ?? "").hasSuffix("-macOS-arm64.zip") }),
              let link = asset["browser_download_url"] as? String, let url = URL(string: link) else {
            status = "Clodex \(tag) is available, without a ready app: update by hand"; return
        }
        let body = release["body"] as? String ?? ""
        guard let range = body.range(of: "SHA-256 [0-9a-f]{64}", options: .regularExpression) else {
            status = "Clodex \(tag): its notes give no SHA-256, not installed"; return
        }
        let expected = String(body[range].suffix(64))
        status = "Downloading Clodex \(tag)…"
        Log.info("update", "downloading the ready app", ["tag": tag, "url": link])
        URLSession.shared.downloadTask(with: url) { [weak self] file, _, error in
            guard let self else { return }
            let fail = { (why: String) in
                DispatchQueue.main.async {
                    UserDefaults.standard.set(tag, forKey: "update_failed_tag")
                    self.status = "Update \(tag) failed: \(why)"
                    Log.warn("update", "ready app failed", ["tag": tag, "why": why])
                }
            }
            guard let file, let data = try? Data(contentsOf: file) else { fail("download: \(error.map { "\($0)" } ?? "no file")"); return }
            let sum = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard sum == expected else { fail("SHA-256 mismatch"); return }
            let dir = Paths.folder("update").appendingPathComponent(tag, isDirectory: true)
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let zip = dir.appendingPathComponent("Clodex.zip")
            do { try data.write(to: zip) } catch { fail("\(error)"); return }
            guard Self.run("/usr/bin/ditto", ["-x", "-k", zip.path, dir.path]) == 0 else { fail("unzip"); return }
            let app = dir.appendingPathComponent("Clodex.app")
            guard Self.run("/usr/bin/codesign", ["--verify", "--deep", app.path]) == 0 else { fail("codesign check"); return }
            DispatchQueue.main.async { self.swap(to: app, tag: tag) }
        }.resume()
    }

    private func swap(to app: URL, tag: String) {
        let installed = Bundle.main.bundleURL.resolvingSymlinksInPath()
        let script = """
            pid=$1; new=$2; dest=$3; previous="${TMPDIR:-/tmp}/Clodex-previous.app"
            while kill -0 $pid 2>/dev/null; do sleep 0.5; done
            rm -rf "$previous"; mv "$dest" "$previous" && mv "$new" "$dest" && open -g "$dest"
            sleep 30
            if ! pgrep -xq Clodex; then echo "the new app did not start: the previous one is back"; rm -rf "$dest"; mv "$previous" "$dest"; open -g "$dest"; exit 1; fi
            echo "updated: $dest"
            """
        let log = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Clodex/update.log")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-c", script + " >> \"$4\" 2>&1", "update", "\(ProcessInfo.processInfo.processIdentifier)", app.path, installed.path, log.path]
        do {
            try p.run()
            Log.info("update", "swapping to the ready app", ["tag": tag])
            status = "Restarting into \(tag)…"
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) }
        } catch { status = "Update did not start: \(error)" }
    }

    // MARK: a ready-made app made editable (owner 28.11.2026: users improve their own Clodex)

    static let EDITABLE = "~/Developer/Clodex-for-Mac"
    @Published private(set) var converting = false

    /// The source cloned into EDITABLE at this version's tag on the branch «mine», built by ./run.sh, which replaces
    /// this app and starts the build (ClodexSource then points there: updates come as source, merged into the user's
    /// changes). Needs Xcode and XcodeGen (installed with Homebrew when missing); asked first.
    func makeEditable() {
        let xcode = FileManager.default.fileExists(atPath: "/Applications/Xcode.app")
        guard xcode else {
            status = "Clodex builds with Xcode: install it from the App Store, open it once, then press again."
            NSWorkspace.shared.open(URL(string: "macappstore://apps.apple.com/app/xcode/id497799835")!)
            return
        }
        let alert = NSAlert()
        alert.messageText = "Make Clodex editable?"
        alert.informativeText = "Clodex downloads its source code to \(Self.EDITABLE), builds itself there with Xcode and "
            + "restarts as that build. Then you and your AI agents can change Clodex, and updates come as source, merged "
            + "into your changes.\n\nXcodeGen is installed with Homebrew if it is missing. The build takes a few minutes; "
            + "macOS may ask for the microphone and Accessibility again."
        alert.addButton(withTitle: "Make Editable")
        alert.addButton(withTitle: "Cancel")
        Ask.show(alert) { [weak self] answer in if answer == 0 { self?.convertToEditable() } }
    }

    private func convertToEditable() {
        converting = true
        status = "Downloading the source and building (a few minutes; Clodex restarts by itself)…"
        let log = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Clodex/update.log")
        try? FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: log.path) { FileManager.default.createFile(atPath: log.path, contents: nil) }
        let script = """
            set -u
            say() { print -r -- "$(date -u +%Y-%m-%dT%H:%M:%SZ) editable: $*"; }
            dir=$1; tag=$2
            export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
            if ! command -v xcodegen >/dev/null; then
              command -v brew >/dev/null || { say "no XcodeGen and no Homebrew (brew.sh)"; exit 21; }
              say "installing XcodeGen"; brew install xcodegen || { say "brew install xcodegen failed"; exit 22; }
            fi
            if [[ -d $dir/.git ]]; then
              say "using $dir"; git -C $dir fetch --tags origin || exit 23
            elif [[ -e $dir ]]; then
              say "$dir exists and is not a git checkout"; exit 24
            else
              mkdir -p ${dir:h}; git clone https://github.com/\(Self.REPO).git $dir || { say "clone failed"; exit 23; }
            fi
            cd $dir
            git rev-parse -q --verify "refs/tags/$tag" >/dev/null && start=$tag || start=origin/main
            git switch mine 2>/dev/null || git switch -c mine $start || exit 25
            git config core.hooksPath .githooks
            say "building $dir at $(git rev-parse --short HEAD)"
            ./run.sh || { say "the build failed"; exit 26; }
            """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-l", "-c", "{\n" + script + "\n} >> \"$3\" 2>&1", "editable", (Self.EDITABLE as NSString).expandingTildeInPath, "v" + Self.version, log.path]
        p.terminationHandler = { proc in
            DispatchQueue.main.async {
                // reached only when run.sh did not replace this app
                Updater.shared.converting = false
                guard proc.terminationStatus != 0 else { return }
                let why = [21: "Homebrew is needed for XcodeGen (brew.sh)", 22: "XcodeGen did not install",
                           23: "the source did not download", 24: "\(Self.EDITABLE) exists and is not Clodex's source",
                           25: "the branch «mine» was not made", 26: "the build failed"][Int(proc.terminationStatus)] ?? "it failed"
                Updater.shared.status = "Not made editable: \(why). See ~/Library/Logs/Clodex/update.log"
                Log.warn("update", "make editable failed", ["status": proc.terminationStatus])
                if proc.terminationStatus == 26 { Brain.shared.problem("update", "building Clodex from the source in \(Self.EDITABLE) failed; the log is ~/Library/Logs/Clodex/update.log") }
            }
        }
        do { try p.run(); Log.info("update", "making editable", ["dir": Self.EDITABLE]) } catch {
            converting = false; status = "Did not start: \(error)"
        }
    }

    @discardableResult
    static func run(_ tool: String, _ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run(); p.waitUntilExit(); return p.terminationStatus } catch { return -1 }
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
