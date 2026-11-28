import AppKit
import Foundation

/// Sign-in to Claude with the owner's subscription: `claude setup-token` of the CLI the Claude app installed, run in a
/// pseudo-terminal (it wants one). It opens the browser; if it asks for a code, the window passes the pasted code to it.
/// The long-lived token it prints goes to the Keychain ("claude_token"); a child process gets it as CLAUDE_CODE_OAUTH_TOKEN.
final class ClaudeSignIn: ObservableObject {
    static let shared = ClaudeSignIn()
    @Published var running = false
    @Published var output = ""          // what the CLI says, without colours: shown while signing in
    @Published var failure: String?
    private var process: Process?
    private var input: FileHandle?

    var signedIn: Bool { Keys.get("claude_token") != nil }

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

    func start(finished: @escaping (String?) -> Void) {
        guard let cli = Self.cli() else { finished("Claude Code CLI not found: open the Claude app once."); return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/script")       // a pseudo-terminal for the CLI
        // 500 columns, so the token is printed in one row, not wrapped
        p.arguments = ["-q", "/dev/null", "/bin/sh", "-c", "stty cols 500 rows 50 2>/dev/null; exec \"$0\" setup-token", cli]
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("CLAUDE") && !$0.key.hasPrefix("ANTHROPIC") }
        env["TERM"] = "xterm-256color"
        p.environment = env
        let out = Pipe(), inp = Pipe()
        p.standardOutput = out
        p.standardError = out
        p.standardInput = inp
        input = inp.fileHandleForWriting
        output = ""
        failure = nil
        running = true
        var buffer = ""
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let chunk = String(decoding: h.availableData, as: UTF8.self)
            guard !chunk.isEmpty else { return }
            buffer += chunk
            let clean = Self.plain(buffer)
            DispatchQueue.main.async { self?.output = String(clean.suffix(2000)) }
            if let url = Self.first(#"https://claude\.(ai|com)/\S+"#, in: clean), !clean.contains("Opening") {
                _ = url   // the CLI opens the browser itself; the window shows the link if it did not
            }
            if let token = Self.streamed(in: buffer) {
                Keys.set("claude_token", token)
                DispatchQueue.main.async { self?.finish(nil, finished) }
            }
        }
        p.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async {
                guard let self, self.running else { return }
                self.finish(self.signedIn ? nil : "Claude sign-in ended without a token (exit \(proc.terminationStatus)).", finished)
            }
        }
        do { try p.run(); process = p } catch { finish("Could not start Claude sign-in: \(error)", finished) }
    }

    /// The token in the CLI's raw output. The CLI draws its screen by moving the cursor, not with spaces and line breaks,
    /// so every control sequence counts as a break (without them the next line's words stuck to the token, and the API
    /// answered 401; a parser that wanted line breaks found no token at all). The token counts once something follows
    /// it, so one still arriving is not taken cut. 80 characters at least after the prefix: a token the terminal wrapped
    /// at 80 columns would be cut, so it is not taken (Settings then offers to paste it).
    static func streamed(in raw: String) -> String? {
        let broken = raw.replacingOccurrences(of: #"\u{1B}\[[0-9;?]*[ -/]*[@-~]|\u{1B}\][^\u{07}]*\u{07}|\u{1B}."#, with: "\n",
                                              options: .regularExpression)
        return first(#"sk-ant-oat[0-9]{2}-[0-9A-Za-z_\-]{80,}(?=[^0-9A-Za-z_\-])"#, in: broken)
    }

    /// A pasted token. The pseudo-terminal is 80 columns, so the token comes wrapped over lines: the lines
    /// after it made only of token characters (frame and padding out) join it. It counts only once a blank line or a
    /// line of other text ends it: the CLI's next line «Store this token securely…» must not join it (squeezing all
    /// spaces out glued its words to the token, and the API answered 401), and a token still arriving is not taken cut.
    /// `whole`: the text is complete (a pasted token), so its end ends the token too.
    static func token(in text: String, whole: Bool = false) -> String? {
        let edge = CharacterSet(charactersIn: "│┃|╭╮╰╯─━").union(.whitespaces)
        var lines = text.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n")
        if whole { lines.append("") } else { lines.removeLast() }      // the last one may be a line still arriving
        for (i, line) in lines.enumerated() {
            guard let start = line.range(of: "sk-ant-oat") else { continue }
            var token = String(line[start.lowerBound...]).trimmingCharacters(in: edge)
            var ended = false
            for next in lines[(i + 1)...].map({ $0.trimmingCharacters(in: edge) }) {
                if next.isEmpty || next.range(of: #"^[0-9A-Za-z_\-]+$"#, options: .regularExpression) == nil { ended = true; break }
                token += next
            }
            if ended, token.range(of: #"^sk-ant-oat[0-9]{2}-[0-9A-Za-z_\-]{40,}$"#, options: .regularExpression) != nil { return token }
        }
        return nil
    }

    /// A token the owner copied from the CLI's output himself (when it was not recognised).
    func save(token: String) -> String? {
        guard let t = Self.token(in: token.trimmingCharacters(in: .whitespacesAndNewlines), whole: true) else { return "This does not look like a Claude token (sk-ant-oat…)." }
        Keys.set("claude_token", t)
        if running { cancel() }
        failure = nil
        objectWillChange.send()
        return nil
    }

    /// The code the browser shows, if the CLI asks for it.
    func send(code: String) {
        input?.write(Data((code.trimmingCharacters(in: .whitespacesAndNewlines) + "\r").utf8))
    }

    func cancel() { process?.terminate(); running = false }

    func signOut() { Keys.set("claude_token", ""); objectWillChange.send() }

    private func finish(_ reason: String?, _ finished: (String?) -> Void) {
        guard running else { return }
        running = false
        failure = reason
        process?.terminate()
        process = nil
        finished(reason)
    }

    static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: #"\u{1B}\[[0-9;?]*[ -/]*[@-~]|\u{1B}\][^\u{07}]*\u{07}|\r"#, with: "",
                                  options: .regularExpression)
    }

    static func first(_ pattern: String, in text: String) -> String? {
        guard let range = text.range(of: pattern, options: .regularExpression) else { return nil }
        return String(text[range])
    }
}
