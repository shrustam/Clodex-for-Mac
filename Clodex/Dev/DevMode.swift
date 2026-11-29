import AppKit
import Foundation

/// Developer Mode (owner 29.11.2026, Settings → Developer): Clodex changes its own code, with the user in the loop — its
/// faults handed to the developer session, the watching, the user's ideas built. It turns on only after three steps:
/// the Command Line Tools (git and swiftc; Xcode is not needed, tools/build-clt.sh builds without it), Clodex's source
/// (cloned by Download into ~/Developer/Clodex-for-Mac, or a clone the user already has) and «Run Clodex from its
/// source» (built there by ./run.sh, which replaces this app: ClodexSource then names that folder). GitHub sign-in is
/// not a step: the session asks for it when it first sends a pull request.
final class DevMode: ObservableObject {
    static let shared = DevMode()
    static let ON = "dev_mode", SOURCE = "dev_source"

    /// The user's switch; the rest of Clodex checks `enabled` (on, and every step done).
    @Published var on: Bool {
        didSet {
            UserDefaults.standard.set(on, forKey: Self.ON)
            if !on { Watch.stop("Developer Mode off") }
            Log.info("dev", on ? "developer mode on" : "developer mode off")
        }
    }
    /// The Command Line Tools found: «Command Line Tools · git 2.50.1»; nil: not installed.
    @Published private(set) var tools: String?
    /// The folder with Clodex's source (a git clone of it).
    @Published private(set) var clone: String?
    /// What runs now («Downloading the source…»), nil when nothing.
    @Published private(set) var busy: String?
    @Published var failure: String?
    private var poll: Timer?

    private init() {
        let d = UserDefaults.standard
        if d.object(forKey: Self.ON) == nil {
            // a developer before this tab (built from the source, a fixes session chosen) keeps the fixes and watching
            on = Updater.source != nil && !(d.string(forKey: "executor_id") ?? "").isEmpty
            d.set(on, forKey: Self.ON)
        } else {
            on = d.bool(forKey: Self.ON)
        }
        // no process here (xcode-select, git): waiting for one turns the main run loop, and a view drawn meanwhile
        // that reads DevMode.shared would find it still being made (a crash); the git version comes with refresh()
        tools = Self.findTools(version: false)
        clone = Self.findClone()
    }

    var fromSource: Bool { Updater.source != nil }
    var done: Int { [tools != nil, clone != nil, fromSource].filter { $0 }.count }
    var ready: Bool { done == 3 }
    var enabled: Bool { on && ready }

    func refresh() {
        DispatchQueue.global(qos: .userInitiated).async {
            let tools = Self.findTools(version: true), clone = Self.findClone()
            DispatchQueue.main.async {
                self.tools = tools
                self.clone = clone
                if tools != nil, self.busy == Self.INSTALLING { self.busy = nil; self.poll?.invalidate() }
            }
        }
    }

    // MARK: the steps

    static let INSTALLING = "Finish the installer macOS opened; this row turns green by itself."

    /// Apple's installer of the Command Line Tools (its own window); the row is looked at again every 5 s meanwhile.
    func installTools() {
        failure = nil
        guard Updater.run("/usr/bin/xcode-select", ["--install"]) >= 0 else { failure = "xcode-select did not start."; return }
        busy = Self.INSTALLING
        Log.info("dev", "command line tools: installer asked")
        poll?.invalidate()
        var left = 360   // 30 minutes
        poll = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] t in
            left -= 1
            if left <= 0 { t.invalidate(); self?.busy = nil }
            self?.refresh()
        }
    }

    /// Clones the source into ~/Developer/Clodex-for-Mac on the branch «mine» from origin/main; nothing is built. Not
    /// this version's tag (owner 29.11.2026): a build made between releases is newer than its tag, which may lack this
    /// tab and the build without Xcode; main gets only what CI built both ways (its required checks app and clt).
    func download() {
        let dir = (Updater.EDITABLE as NSString).expandingTildeInPath
        run("Downloading the source…", name: "source", script: """
            dir=$1
            if [[ -e $dir ]]; then say "$dir already exists"; exit 24; fi
            mkdir -p ${dir:h}
            git clone --quiet https://github.com/\(Updater.REPO).git $dir || { say "clone failed"; exit 23; }
            cd $dir
            git switch -q -c mine origin/main || exit 25
            git config core.hooksPath .githooks
            say "cloned into $dir at $(git rev-parse --short HEAD)"
            """, args: [dir], why: [
                23: "the source did not download (no network, or GitHub did not answer)",
                24: "\(Updater.EDITABLE) already exists and is not Clodex's source: move it away, or choose your own clone",
                25: "the branch «mine» was not made"]) { [weak self] ok in
            if ok { UserDefaults.standard.set(dir, forKey: Self.SOURCE) }
            self?.refresh()
        }
    }

    /// A clone the user already has: any folder with Clodex's source under git.
    func chooseClone() {
        failure = nil
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Use This Clone"
        panel.message = "Choose your clone of Clodex-for-Mac"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard Self.isClone(url.path) else {
            failure = "\(ExecutorMap.tilde(url.path)) is not a clone of Clodex-for-Mac: it needs .git, run.sh and Clodex/App.swift."
            return
        }
        UserDefaults.standard.set(url.path, forKey: Self.SOURCE)
        Log.info("dev", "source chosen", ["dir": url.path])
        refresh()
    }

    func showClone() {
        guard let clone else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: clone)])
    }

    /// Builds the clone on the branch «mine» with ./run.sh, which replaces this app and starts the build; asked first.
    func buildAndRestart() {
        guard let clone else { return }
        let alert = NSAlert()
        alert.messageText = "Run Clodex from its source?"
        alert.informativeText = "Clodex builds itself in \(ExecutorMap.tilde(clone)) on the branch «mine» and restarts as "
            + "that build. From then on you and your developer session can change Clodex, and updates come as source, "
            + "merged into your changes.\n\nThe build takes a few minutes; macOS may ask for the microphone and "
            + "Accessibility again."
        alert.addButton(withTitle: "Build and Restart")
        alert.addButton(withTitle: "Cancel")
        Ask.show(alert) { [weak self] answer in
            guard answer == 0, let self else { return }
            self.run("Building (a few minutes; Clodex restarts by itself)…", name: "build", script: """
                cd $1
                git switch -q mine 2>/dev/null || git switch -q -c mine || exit 25
                git config core.hooksPath .githooks
                say "building $1 at $(git rev-parse --short HEAD)"
                ./run.sh || { say "the build failed"; exit 26; }
                """, args: [clone], why: [
                    25: "the branch «mine» could not be switched to: commit or put aside the changes in the clone",
                    26: "the build failed"]) { ok in
                if !ok { Brain.shared.problem("build", "building Clodex from the source in \(clone) failed; the log is ~/Library/Logs/Clodex/update.log") }
            }
        }
    }

    /// A step's script in a login shell (Homebrew's PATH, as in Terminal), its lines into update.log; `why` names its
    /// exit codes. Reached at the end only when the script did not replace this app.
    private func run(_ doing: String, name: String, script: String, args: [String], why: [Int32: String], done: @escaping (Bool) -> Void) {
        failure = nil
        busy = doing
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        let body = "set -u\nsay() { print -r -- \"$(date -u +%Y-%m-%dT%H:%M:%SZ) \(name): $*\"; }\n" + script
        p.arguments = ["-l", "-c", "{\n" + body + "\n} >> \"$0\" 2>&1", Updater.log.path] + args
        p.terminationHandler = { proc in
            DispatchQueue.main.async {
                self.busy = nil
                let ok = proc.terminationStatus == 0
                if !ok { self.failure = (why[proc.terminationStatus] ?? "it failed") + ". See ~/Library/Logs/Clodex/update.log" }
                Log.info("dev", "\(name) ended", ["status": proc.terminationStatus])
                done(ok)
            }
        }
        do { try p.run(); Log.info("dev", "\(name) started") } catch { busy = nil; failure = "Did not start: \(error)" }
    }

    // MARK: looking

    /// The developer tools macOS has selected (xcode-select's link, else where it looks by itself), when git is among
    /// them; never runs /usr/bin/git itself (without the tools it opens Apple's installer). version: git's, from a
    /// process — not on the main thread.
    static func findTools(version: Bool) -> String? {
        let fm = FileManager.default
        let selected = (try? fm.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link"))
        let dir = [selected, "/Applications/Xcode.app/Contents/Developer", "/Library/Developer/CommandLineTools"].compactMap { $0 }
            .first { fm.isExecutableFile(atPath: $0 + "/usr/bin/git") }
        guard let dir else { return nil }
        let kind = dir.contains(".app/") ? "Xcode" : "Command Line Tools"
        guard version else { return kind }
        return kind + (output(dir + "/usr/bin/git", ["--version"]).1.split(separator: " ").dropFirst(2).first.map { " · git \($0)" } ?? "")
    }

    /// The source: the folder this app was built from, else the clone chosen or downloaded.
    static func findClone() -> String? {
        if let source = Updater.source { return source }
        let chosen = UserDefaults.standard.string(forKey: SOURCE)
        return [chosen, (Updater.EDITABLE as NSString).expandingTildeInPath].compactMap { $0 }.first(where: isClone)
    }

    static func isClone(_ path: String) -> Bool {
        let fm = FileManager.default
        return ["/.git", "/run.sh", "/Clodex/App.swift"].allSatisfy { fm.fileExists(atPath: path + $0) }
    }

    static func output(_ tool: String, _ args: [String]) -> (Int32, String) {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return (-1, "") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
