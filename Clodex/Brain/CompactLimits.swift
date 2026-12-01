import Foundation

/// When Claude Code and Codex sessions compact their context (owner 01.12.2026: «a setting in Settings for the sessions'
/// limit, for Claude and for Codex, that Clodex can change too, applied at once»). Clodex keeps no copy: the value
/// lives in the agents' own settings, so a change made there by hand shows here too.
///
/// Claude: `autoCompactWindow` in ~/.claude/settings.json — the window a conversation compacts in, in tokens (at least
/// 100 000; Claude Code compacts about 33 000 before it, keeping room for the summary). A session takes it when its
/// Claude Code starts: a new chat, or one Claude Desktop starts again (checked 01.12.2026: a fresh `claude -p /context`
/// showed «29.5k / 300k», while a chat running since 30.11 went on to 383 000 uncompacted). Setting it also takes out what would move the
/// point elsewhere in the same file: CLAUDE_AUTOCOMPACT_PCT_OVERRIDE in `env` (a percentage of the window: with 50 a
/// 350 000 window would compact at 175 000) and the per-model windows `/autocompact` saves in `modelSettings`.
/// Checked against Claude Code 2.1.330's settings schema.
///
/// Codex: `model_auto_compact_token_limit` in ~/.codex/config.toml — the tokens at which a thread compacts. Codex reads
/// its config when its process starts: the Codex app's app-server keeps the old limit for its threads until the app is
/// started again (01.12.2026: a thread of the owner's went past 330 000 with 300 000 set, the app's server running since
/// 29.11), while a Codex job Clodex starts reads it at once.
enum CompactLimits {
    static let CLAUDE_MIN = 100_000
    static let CODEX_MIN = 10_000
    static let MAX = 10_000_000
    static let PCT = "CLAUDE_AUTOCOMPACT_PCT_OVERRIDE"
    static let CLAUDE_KEY = "autoCompactWindow"
    static let CODEX_KEY = "model_auto_compact_token_limit"

    struct Failure: Error, CustomStringConvertible { let description: String }

    static var claudeFile: URL { Executors.claudeHome.appendingPathComponent("settings.json") }
    static var codexFile: URL { Executors.codexHome.appendingPathComponent("config.toml") }

    /// The file an agent's limit is in, as the owner sees it.
    static func file(_ agent: String) -> String { agent == "claude" ? "~/.claude/settings.json" : "~/.codex/config.toml" }

    static func minimum(_ agent: String) -> Int { agent == "claude" ? CLAUDE_MIN : CODEX_MIN }

    /// A spoken or typed limit: 350000, "350000", "350 000", "350k", "0.35m"; 0, "", "default" or "auto" — the agent's
    /// own default (nil).
    static func parse(_ v: Any, agent: String) throws -> Int? {
        if let n = v as? Int { return try check(n, agent) }
        if let d = v as? Double { return try check(Int(d.rounded()), agent) }
        var t = "\(v)".lowercased().trimmingCharacters(in: .whitespaces)
        if ["", "0", "default", "auto", "none"].contains(t) { return nil }
        t = t.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "\u{00A0}", with: "").replacingOccurrences(of: ",", with: ".")
        var mult = 1.0
        if t.hasSuffix("k") { mult = 1_000; t.removeLast() } else if t.hasSuffix("m") { mult = 1_000_000; t.removeLast() }
        guard let x = Double(t), x.isFinite else { throw Failure(description: "a number of tokens like 350000 or \"350k\", or \"default\"") }
        return try check(Int((x * mult).rounded()), agent)
    }

    private static func check(_ n: Int, _ agent: String) throws -> Int? {
        if n == 0 { return nil }
        guard n >= minimum(agent), n <= MAX else {
            throw Failure(description: "\(agent): from \(minimum(agent)) to \(MAX) tokens, or \"default\"")
        }
        return n
    }

    // MARK: Claude (JSON)

    static func claude(in root: [String: Any]) -> Int? {
        if let n = root[CLAUDE_KEY] as? Int { return n }
        if let s = root[CLAUDE_KEY] as? String { return Int(s) }
        return nil
    }

    /// The limit put into a Claude settings object; nil takes it out (Claude Code's default).
    static func setClaude(_ tokens: Int?, in root: inout [String: Any]) {
        if let tokens { root[CLAUDE_KEY] = tokens } else { root.removeValue(forKey: CLAUDE_KEY) }
        if var env = root["env"] as? [String: Any], env[PCT] != nil {
            env.removeValue(forKey: PCT)
            if env.isEmpty { root.removeValue(forKey: "env") } else { root["env"] = env }
        }
        if var models = root["modelSettings"] as? [String: Any] {
            for (name, value) in models {
                guard var m = value as? [String: Any], m[CLAUDE_KEY] != nil else { continue }
                m.removeValue(forKey: CLAUDE_KEY)
                if m.isEmpty { models.removeValue(forKey: name) } else { models[name] = m }
            }
            if models.isEmpty { root.removeValue(forKey: "modelSettings") } else { root["modelSettings"] = models }
        }
    }

    // MARK: Codex (TOML, top-level keys only: before the first [table])

    private static func topEnd(_ lines: [String]) -> Int {
        lines.firstIndex { $0.trimmingCharacters(in: .whitespaces).hasPrefix("[") } ?? lines.count
    }

    private static func isKey(_ line: String) -> Bool {
        line.range(of: #"^\s*"# + CODEX_KEY + #"\s*="#, options: .regularExpression) != nil
    }

    static func codex(in toml: String) -> Int? {
        let lines = toml.components(separatedBy: "\n")
        for line in lines[..<topEnd(lines)] where isKey(line) {
            let value = line.split(separator: "=", maxSplits: 1).last.map(String.init) ?? ""
            let digits = value.split(separator: "#").first.map { $0.filter { $0.isNumber } } ?? ""
            return Int(digits)
        }
        return nil
    }

    /// The config with the limit set; nil takes the line out (Codex's default for the model).
    static func setCodex(_ tokens: Int?, in toml: String) -> String {
        var lines = toml.components(separatedBy: "\n")
        let end = topEnd(lines)
        let new = tokens.map { "\(CODEX_KEY) = \($0)" }
        if let i = lines[..<end].firstIndex(where: isKey) {
            if let new { lines[i] = new } else { lines.remove(at: i) }
        } else if let new {
            // after the last top-level line, before the blank lines that lead to the first table
            var at = end
            while at > 0 && lines[at - 1].trimmingCharacters(in: .whitespaces).isEmpty { at -= 1 }
            lines.insert(new, at: at)
        }
        return lines.joined(separator: "\n")
    }

    // MARK: files

    static func read(_ agent: String) -> Int? {
        if agent == "claude" {
            guard let data = try? Data(contentsOf: claudeFile), let root = JSON.object(data) else { return nil }
            return claude(in: root)
        }
        guard let toml = try? String(contentsOf: codexFile, encoding: .utf8) else { return nil }
        return codex(in: toml)
    }

    /// Sets an agent's limit in its own settings file (written only on a change); the limit as it now is.
    @discardableResult
    static func set(_ agent: String, _ value: Any, why: String) throws -> Int? {
        guard agent == "claude" || agent == "codex" else { throw Failure(description: "agent: claude or codex") }
        let tokens = try parse(value, agent: agent)
        let fm = FileManager.default
        if agent == "claude" {
            var root: [String: Any] = [:]
            if fm.fileExists(atPath: claudeFile.path) {
                guard let data = try? Data(contentsOf: claudeFile), let json = JSON.object(data) else {
                    throw Failure(description: "~/.claude/settings.json is not readable JSON: not changed")
                }
                root = json
            }
            var next = root
            setClaude(tokens, in: &next)
            guard !NSDictionary(dictionary: next).isEqual(to: root) else { return tokens }
            let data = JSON.data(next, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            guard !data.isEmpty else { throw Failure(description: "could not write Claude's settings") }
            try fm.createDirectory(at: claudeFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: claudeFile, options: .atomic)
        } else {
            let toml = (try? String(contentsOf: codexFile, encoding: .utf8)) ?? ""
            let next = setCodex(tokens, in: toml)
            guard next != toml else { return tokens }
            try fm.createDirectory(at: codexFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try next.write(to: codexFile, atomically: true, encoding: .utf8)
        }
        Log.info("compact", "limit set", ["agent": agent, "tokens": tokens.map(String.init) ?? "default", "why": why])
        return tokens
    }

    /// For the settings list: the limit, or what the default is.
    static func shown(_ agent: String) -> Any { read(agent).map { $0 as Any } ?? "default" }

    // MARK: checks

    static func selfTest() -> [String] {
        var failed: [String] = []
        func expect(_ ok: Bool, _ what: String) { if !ok { failed.append(what) } }
        expect((try? parse("350k", agent: "claude")) == 350_000, "350k")
        expect((try? parse("350 000", agent: "claude")) == 350_000, "350 000")
        expect((try? parse(350_000, agent: "claude")) == 350_000, "Int")
        expect((try? parse("0.9m", agent: "codex")) == 900_000, "0.9m")
        expect((try? parse("default", agent: "claude")) == .some(nil), "default")
        expect((try? parse(0, agent: "codex")) == .some(nil), "0 → default")
        expect((try? parse("50k", agent: "claude")) == nil, "Claude below 100k refused")
        expect((try? parse("50k", agent: "codex")) == 50_000, "Codex 50k")
        expect((try? parse("lots", agent: "codex")) == nil, "words refused")

        var root: [String: Any] = ["model": "opus", "env": ["\(PCT)": "50", "HGUSER": "x"],
                                   "modelSettings": ["claude-opus-5-5": ["autoCompactWindow": 500_000, "effortLevel": "high"],
                                                     "claude-sonnet-5-5": ["autoCompactWindow": "auto"]]]
        setClaude(350_000, in: &root)
        expect(claude(in: root) == 350_000, "Claude set")
        expect((root["env"] as? [String: Any])?[PCT] == nil && (root["env"] as? [String: Any])?["HGUSER"] as? String == "x", "PCT out, other env kept")
        let models = root["modelSettings"] as? [String: Any]
        expect((models?["claude-opus-5-5"] as? [String: Any])?["autoCompactWindow"] == nil
               && (models?["claude-opus-5-5"] as? [String: Any])?["effortLevel"] as? String == "high"
               && models?["claude-sonnet-5-5"] == nil, "per-model windows out, other per-model settings kept")
        expect(root["model"] as? String == "opus", "other keys kept")
        setClaude(nil, in: &root)
        expect(claude(in: root) == nil, "Claude default")

        let toml = "model = \"gpt\"\nmodel_auto_compact_token_limit = 900000 # mine\nverbosity = \"high\"\n\n[desktop]\nmodel_auto_compact_token_limit = 5\n"
        expect(codex(in: toml) == 900_000, "Codex read, comment ignored, tables ignored")
        let set = setCodex(400_000, in: toml)
        expect(codex(in: set) == 400_000 && set.contains("[desktop]\nmodel_auto_compact_token_limit = 5"), "Codex set, table untouched")
        let none = setCodex(nil, in: toml)
        expect(codex(in: none) == nil && none.contains("[desktop]"), "Codex default")
        let added = setCodex(300_000, in: "model = \"gpt\"\n\n[desktop]\nx = 1\n")
        expect(added == "model = \"gpt\"\nmodel_auto_compact_token_limit = 300000\n\n[desktop]\nx = 1\n", "Codex added before the first table")
        expect(CompactRow.typed("300") == "300k" && CompactRow.typed("300k") == "300k" && CompactRow.typed("300000") == "300000"
               && CompactRow.typed("") == "default", "the Settings field's units")
        expect(setCodex(200_000, in: "") == "model_auto_compact_token_limit = 200000\n" || codex(in: setCodex(200_000, in: "")) == 200_000, "Codex into an empty file")
        return failed
    }
}
