import AppKit
import Foundation

/// How Clodex reaches Claude, by Anthropic's rules (owner 30.11.2026; code.claude.com/docs/en/legal-and-compliance,
/// «Authentication and credential use»): an app may not collect, store or pass on Claude.ai credentials, and sign-in
/// must complete through Anthropic's own flow; a user may sign in to the unmodified Claude Code with their own plan.
/// So there are two ways, both through the Claude Code CLI the Claude app installed:
/// - the subscription: the CLI's own `claude auth login`, in a config folder of Clodex's own (CLAUDE_CONFIG_DIR, which
///   also keys the CLI's Keychain entry, so it is apart from the user's own Claude Code sign-in). The CLI keeps the
///   credentials; Clodex never sees them and asks only `claude auth status`.
/// - an Anthropic API key from Claude Console (the user's own, billed to them), kept in the encrypted secrets file and
///   given to the CLI as ANTHROPIC_API_KEY; used only while the subscription is not signed in (no surprise charges).
/// The former `claude setup-token` token Clodex kept is removed at the first launch.
final class ClaudeSignIn: ObservableObject {
    static let shared = ClaudeSignIn()
    static let KEY = "anthropic_api_key"
    @Published var running = false
    @Published var failure: String?
    /// The CLI's own sign-in in Clodex's config folder, as `claude auth status` said last (kept between launches, so the
    /// first request does not wait for it).
    @Published private(set) var loggedIn = UserDefaults.standard.bool(forKey: "claude_logged_in")
    @Published private(set) var email = UserDefaults.standard.string(forKey: "claude_email") ?? ""
    /// Set when the CLI cannot get the browser's answer by itself: the sign-in goes on in Terminal.
    @Published var needsTerminal = false
    private var process: Process?
    private var watch: Timer?

    private init() {
        if Keys.get("claude_token") != nil { Keys.set("claude_token", "") }   // the setup-token way is gone
        refresh()
    }

    var apiKey: String? { Keys.get(Self.KEY).flatMap { $0.isEmpty ? nil : $0 } }
    var signedIn: Bool { loggedIn || apiKey != nil }
    var usesKey: Bool { !loggedIn && apiKey != nil }
    /// What a CLI process was started with: another way or another key needs a new one.
    var credential: String { loggedIn ? "login:" + email : apiKey.map { "key:" + ClaudeCli.sha([$0]) } ?? "" }

    /// The Clodex config folder of the CLI: its sign-in, its .claude.json; none of the user's own Claude Code state.
    static var configFolder: URL { Paths.folder("claude/config") }

    static func cli() -> String? {
        let base = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Claude/claude-code")
        let versions = (try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? []
        func key(_ v: String) -> [Int] { v.split(separator: ".").compactMap { Int($0) } }
        for version in versions.sorted(by: { key($0).lexicographicallyPrecedes(key($1)) }).reversed() {
            let dir = base.appendingPathComponent(version)
            for build in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] {
                let path = dir.appendingPathComponent(build).appendingPathComponent("claude.app/Contents/MacOS/claude").path
                if FileManager.default.isExecutableFile(atPath: path) { return path }
            }
        }
        return nil
    }

    /// Every CLI process's environment: none of Clodex's own Claude variables (a build started from a Claude session
    /// has them), Clodex's config folder, no telemetry, error reports or update checks; the API key only for requests
    /// (`withKey`) and only while the subscription is not signed in.
    func environment(withKey: Bool = false) -> [String: String] {
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("CLAUDE") && !$0.key.hasPrefix("ANTHROPIC") }
        env["CLAUDE_CONFIG_DIR"] = Self.configFolder.path
        env["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] = "1"
        env["DISABLE_AUTOUPDATER"] = "1"
        if withKey, usesKey, let key = apiKey { env["ANTHROPIC_API_KEY"] = key }
        return env
    }

    /// `claude auth status` in Clodex's config folder: signed in or not, and the account's e-mail.
    func refresh(then: (() -> Void)? = nil) {
        guard let cli = ClaudeCli.binary else { set(false, ""); then?(); return }
        let env = environment()
        DispatchQueue.global(qos: .utility).async { [self] in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: cli)
            p.arguments = ["auth", "status", "--json"]
            p.environment = env
            p.currentDirectoryURL = Paths.folder("claude")
            let out = Pipe()
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { DispatchQueue.main.async { then?() }; return }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let status = JSON.object(data) ?? [:]
            let signed = status["loggedIn"] as? Bool ?? false
            DispatchQueue.main.async {
                self.set(signed, signed ? status["email"] as? String ?? "" : "")
                then?()
            }
        }
    }

    private func set(_ signed: Bool, _ mail: String) {
        if signed != loggedIn || mail != email { ClaudeDialogReset.now() }
        loggedIn = signed
        email = mail
        UserDefaults.standard.set(signed, forKey: "claude_logged_in")
        UserDefaults.standard.set(mail, forKey: "claude_email")
    }

    /// The CLI's own `claude auth login`: it opens the browser and takes the answer on its own loopback listener.
    /// Its output is only looked at for its own words that the browser cannot return the sign-in: then the sign-in
    /// goes on in Terminal, where the user pastes the code into the CLI themselves (never through Clodex).
    func start(finished: @escaping (String?) -> Void) {
        guard let cli = ClaudeCli.binary else { finished("Claude Code CLI not found: open the Claude app once."); return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/script")       // a pseudo-terminal: the CLI wants one
        p.arguments = ["-q", "/dev/null", cli, "auth", "login", "--claudeai"]
        var env = environment()
        env["TERM"] = "xterm-256color"
        p.environment = env
        p.currentDirectoryURL = Paths.folder("claude")
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        p.standardInput = Pipe()                                         // nothing is ever written to it
        failure = nil
        needsTerminal = false
        running = true
        var seen = ""
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let chunk = String(decoding: h.availableData, as: UTF8.self)
            guard !chunk.isEmpty else { return }
            seen = String((seen + chunk).suffix(4000))
            if seen.contains("can't return the sign-in") {
                DispatchQueue.main.async { self?.needsTerminal = true }
            }
        }
        p.terminationHandler = { [weak self] proc in
            out.fileHandleForReading.readabilityHandler = nil
            DispatchQueue.main.async {
                guard let self, self.running, self.process === proc else { return }
                self.refresh {
                    self.finish(self.loggedIn ? nil : "Claude sign-in did not finish (exit \(proc.terminationStatus)).", finished)
                }
            }
        }
        do { try p.run(); process = p } catch { finish("Could not start Claude sign-in: \(error)", finished) }
    }

    /// The same `claude auth login` in Terminal, for a browser that cannot return the sign-in by itself: the user pastes
    /// the code into the CLI there. Clodex then looks at `claude auth status` every few seconds for ten minutes.
    func signInInTerminal(finished: @escaping (String?) -> Void) {
        guard let cli = ClaudeCli.binary else { finished("Claude Code CLI not found: open the Claude app once."); return }
        cancel()
        let script = Paths.folder("claude").appendingPathComponent("sign-in.command")
        func quoted(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let text = """
            #!/bin/sh
            unset ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN CLAUDE_CODE_OAUTH_TOKEN
            export CLAUDE_CONFIG_DIR=\(quoted(Self.configFolder.path))
            export CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 DISABLE_AUTOUPDATER=1
            \(quoted(cli)) auth login --claudeai
            echo
            echo "Clodex: you can close this window."

            """
        do {
            try text.write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        } catch { finished("Could not prepare the sign-in: \(error)"); return }
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            finished("Terminal not found."); return
        }
        NSWorkspace.shared.open([script], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
        running = true
        needsTerminal = false
        failure = nil
        let until = Date().addingTimeInterval(600)
        watch?.invalidate()
        // the next look only after the last `claude auth status` answered (a Node CLI each: not one every 3 s over 10 min)
        func look() {
            watch = Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { [weak self] _ in
                guard let self, self.running else { return }
                self.refresh {
                    guard self.running else { return }
                    if self.loggedIn { self.finish(nil, finished) }
                    else if Date() > until { self.finish("Claude sign-in in Terminal did not finish.", finished) }
                    else { look() }
                }
            }
        }
        look()
    }

    func cancel() {
        watch?.invalidate()
        watch = nil
        let p = process
        process = nil
        p?.terminate()
        running = false
        needsTerminal = false
    }

    /// The CLI's own `claude auth logout` in Clodex's config folder.
    func signOut(then: (() -> Void)? = nil) {
        guard let cli = ClaudeCli.binary else { set(false, ""); then?(); return }
        let env = environment()
        DispatchQueue.global(qos: .utility).async { [self] in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: cli)
            p.arguments = ["auth", "logout"]
            p.environment = env
            p.currentDirectoryURL = Paths.folder("claude")
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try? p.run()
            p.waitUntilExit()
            refresh(then: then)
        }
    }

    /// The same sign-out, waited for (the app moved to the Trash quits right after it).
    func signOutNow() {
        guard let cli = ClaudeCli.binary else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: cli)
        p.arguments = ["auth", "logout"]
        p.environment = environment()
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
        UserDefaults.standard.set(false, forKey: "claude_logged_in")
    }

    /// The user's own Anthropic API key (Claude Console, «sk-ant-api…»); nil when kept, else why not.
    func save(key: String) -> String? {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard k.range(of: #"^sk-ant-api[0-9]{2}-[0-9A-Za-z_\-]{20,}$"#, options: .regularExpression) != nil else {
            return "This does not look like an Anthropic API key (sk-ant-api…)."
        }
        Keys.set(Self.KEY, k)
        ClaudeDialogReset.now()
        objectWillChange.send()
        return nil
    }

    func removeKey() {
        Keys.set(Self.KEY, "")
        ClaudeDialogReset.now()
        objectWillChange.send()
    }

    private func finish(_ reason: String?, _ finished: (String?) -> Void) {
        guard running else { return }
        running = false
        needsTerminal = false
        failure = reason
        let p = process
        process = nil
        p?.terminate()
        finished(reason)
    }
}

/// A sign-in, a sign-out or a key changed: the running CLI processes were started with the former way.
enum ClaudeDialogReset {
    static func now() {
        Task.detached(priority: .utility) {
            await ClaudeDialog.shared.stop()
            await ClaudeSpare.shared.stop()
        }
    }
}
