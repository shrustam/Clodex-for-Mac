import SwiftUI
import AppKit
import Foundation

/// Clodex reads and changes his own settings by voice (owner 28.11.2026: read_settings and
/// change_settings): a white list, each with its label, its value and how it is set. Changed only on a clear request of
/// the last phrase; macOS's dictation, the agents' hook, macOS's Fn and the Assistant Prompt require the user's yes.
/// Sign-ins, keys and MCP configuration are managed in Settings; an MCP server is turned on or off by voice too
/// (owner 02.12.2026), but after outside text only with the user's yes.
enum SelfSettings {
    struct Item {
        let id: String
        let label: String
        let confirm: Bool
        let get: () -> Any
        let set: (Any) throws -> Any   // the value as it now is
    }

    struct Failure: Error, CustomStringConvertible { let description: String }

    static func bool(_ v: Any) throws -> Bool {
        if let b = v as? Bool { return b }
        switch "\(v)".lowercased() {
        case "1", "true", "on", "yes": return true
        case "0", "false", "off", "no": return false
        default: throw Failure(description: "expected true or false")
        }
    }

    /// A switch that needs macOS's Accessibility access, turned on by voice without it: the user sees what to allow
    /// (KeyboardSwitch.allowed); the switch stays off until the access comes, then turnOn turns it on.
    static func access(_ on: Bool, _ feature: String, turnOn: @escaping () -> Void) throws -> Bool {
        if on && !KeyboardSwitch.allowed(feature, turnOn: turnOn) {
            throw Failure(description: "needs macOS's Accessibility access: a note with the steps is shown to the user; the switch turns on by itself once the user allows it")
        }
        return on
    }

    @MainActor static var items: [Item] {
        let s = Settings.shared, d = Dictation.shared
        return [
            Item(id: "stop_words", label: "Stop words, «;» between variants (the first shows in the bubble)", confirm: false,
                 get: { s.stopWords }, set: { s.stopWords = "\($0)"; return s.stopWords }),
            Item(id: "metronome", label: "Metronome while thinking", confirm: false,
                 get: { s.metronome }, set: { s.metronome = try bool($0); return s.metronome }),
            Item(id: "auto_correct", label: "Correct every request before sending", confirm: false,
                 get: { s.autoCorrect }, set: { s.autoCorrect = try bool($0); return s.autoCorrect }),
            Item(id: "corrector_prompt", label: "The corrector's notes (the user's own, read after the built-in rules), rewritten whole" + PRIVATE_ONLY, confirm: false,
                 get: { Corrector.prompt }, set: { try "\($0)".write(to: Corrector.url, atomically: true, encoding: .utf8); return Corrector.prompt }),
            Item(id: "custom_synthesis", label: "Clodex's own Piper voice (off: macOS's voice)", confirm: false,
                 get: { s.customSynthesis }, set: { v in
                     let on = try bool(v)
                     if on && !Speaker.synthesisPossible { throw Failure(description: "not available in this build: no pronunciation packs for Piper's voices; macOS's voice speaks") }
                     s.customSynthesis = on; return s.customSynthesis }),
            Item(id: "voice", label: "Piper voice id: " + VoiceStore.catalog.map(\.id).joined(separator: ", "), confirm: false,
                 get: { s.voice },
                 set: { v in
                     let id = "\(v)"
                     guard VoiceStore.find(id) != nil || VoiceStore.catalog.contains(where: { $0.id == id }) else { throw Failure(description: "no voice \(id)") }
                     s.voice = id; Speaker.shared.voiceChanged(); return id
                 }),
            // owner 28.11.2026: the user changes Clodex's speech speed by voice too
            // a step "+0.2" / "-0.2" from the current speed too (owner 28.11.2026: «can you speak faster?» did nothing)
            Item(id: "speech_rate", label: "Clodex's speech speed, macOS's voice and Piper alike: 0.5–2 (1 normal, 1.5 — 50% faster); \"+0.2\" / \"-0.2\" — a step from the current", confirm: false,
                 get: { s.speechRate }, set: { v in
                     let text = "\(v)".trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
                         .replacingOccurrences(of: "−", with: "-")
                     guard let n = (v as? Double) ?? (v as? Int).map(Double.init) ?? Double(text) else {
                         throw Failure(description: "speech_rate: a number from 0.5 to 2, or a step like \"+0.2\"") }
                     let step = v is String && (text.hasPrefix("+") || text.hasPrefix("-"))
                     let x = step ? min(max(s.speechRate + n, Settings.speechRates.lowerBound), Settings.speechRates.upperBound) : n
                     guard Settings.speechRates.contains(x) else { throw Failure(description: "speech_rate: a number from 0.5 to 2") }
                     s.speechRate = (x * 10).rounded() / 10; return s.speechRate }),
            // owner 30.11.2026: «make the text bigger» — the dialog's window and its text together
            Item(id: "dialog_scale", label: "The size of Clodex's window (the bubble and the dialog), its width and its text together: 0.5–4 (1 normal; no wider than the screen); \"+0.1\" / \"-0.1\" — a step from the current", confirm: false,
                 get: { Double(DialogScale.value) }, set: { v in
                     let text = "\(v)".trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "−", with: "-")
                     guard let n = (v as? Double) ?? (v as? Int).map(Double.init) ?? Double(text) else {
                         throw Failure(description: "dialog_scale: a number from 0.5 to 4, or a step like \"+0.1\"") }
                     let step = v is String && (text.hasPrefix("+") || text.hasPrefix("-"))
                     return Double(DialogScale.set(step ? DialogScale.shown + n : n, why: "voice")) }),
            // owner 30.11.2026: the bubble and the dialog one window, its height set by hand
            Item(id: "dialog_height", label: "The height of Clodex's window (the bubble and the dialog) in points, at least 200; 0 — the default, 40% of the screen", confirm: false,
                 get: { Double(DialogScale.height) }, set: { v in
                     guard let n = (v as? Double) ?? (v as? Int).map(Double.init) ?? Double("\(v)".trimmingCharacters(in: .whitespaces)) else {
                         throw Failure(description: "dialog_height: a number of points, 0 for the default") }
                     return Double(DialogScale.setHeight(CGFloat(n), why: "voice")) }),
            Item(id: "right_shift_retype", label: "Right Shift twice retypes in the other layout", confirm: false,
                 get: { s.doubleShift }, set: { s.doubleShift = try access(bool($0), "Switching the layout with Shift") { s.doubleShift = true }; return s.doubleShift }),
            Item(id: "left_shift_fix", label: "Left Shift twice has the corrector fix the text", confirm: false,
                 get: { s.tripleShift }, set: { s.tripleShift = try access(bool($0), "Fixing mistakes with Shift") { s.tripleShift = true }; return s.tripleShift }),
            Item(id: "use_custom_recognizer", label: "The recognizer for conversations and the dictation: true — a speech model on this Mac, false — macOS's own", confirm: false,
                 get: { d.enabled }, set: { d.enabled = try bool($0); return d.enabled }),
            Item(id: "recognition_language", label: "The language macOS's recognizer hears: \"system\" (default), \"\" to follow the keyboard layout, or one of " + Layouts.languages().joined(separator: ", "),
                 confirm: false, get: { d.recognitionLanguage },
                 set: { v in
                     let code = "\(v)".lowercased()
                     guard code == Dictation.defaultRecognitionLanguage || code.isEmpty || Layouts.languages().contains(code) else {
                         throw Failure(description: "\"system\", \"\" or one of " + Layouts.languages().joined(separator: ", "))
                     }
                     d.recognitionLanguage = code; return code
                 }),
            Item(id: "speech_model", label: "Speech model id: " + SpeechStore.downloaded().map(\.id).joined(separator: ", "), confirm: false,
                 get: { SpeechStore.chosen().id },
                 set: { v in
                     let id = "\(v)"
                     guard SpeechStore.downloaded().contains(where: { $0.id == id }) else { throw Failure(description: "not downloaded: \(id)") }
                     SpeechStore.choose(id); return id
                 }),
            // owner 28.11.2026: it was changed on a remark, not a request — now only after the owner's yes to the text
            Item(id: "assistant_prompt", label: "Your Assistant Prompt: the user's standing instructions, rewritten whole (up to \(AssistantPrompt.MAX) characters)" + PRIVATE_ONLY,
                 confirm: true, get: { AssistantPrompt.text },
                 set: { v in try AssistantPrompt.save("\(v)"); return AssistantPrompt.text }),
            Item(id: "dictation_silence_s", label: "Seconds of silence that stop the dictation (0: never): " + Dictation.QUIET_STOP_CHOICES.map(String.init).joined(separator: ", "),
                 confirm: false, get: { d.quietStopS },
                 set: { v in
                     guard let n = Int("\(v)"), Dictation.QUIET_STOP_CHOICES.contains(n) else {
                         throw Failure(description: "one of " + Dictation.QUIET_STOP_CHOICES.map(String.init).joined(separator: ", "))
                     }
                     d.quietStopS = n; return n
                 }),
            Item(id: "replace_macos_dictation", label: "Replace macOS dictation: Clodex takes the 🎤 key and macOS's dictation shortcut", confirm: true,
                 get: { d.replaceSystem }, set: { d.replaceSystem = try access(bool($0), "Replacing macOS dictation") { d.replaceSystem = true }; return d.replaceSystem }),
            Item(id: "fn_switch", label: "A Fn tap switches the layout (macOS's own Fn use goes to Do Nothing)", confirm: true,
                 get: { s.fnSwitch }, set: { v in
                     let on = try access(bool(v), "Switching the layout with Fn") { if KeyboardSwitch.fnAllowed() { s.fnSwitch = true } }
                     if on && !KeyboardSwitch.fnAllowed() {
                         throw Failure(description: "macOS's «Automatically switch to a document's input source» is on: a note asks the user to turn it off first; the switch stays off")
                     }
                     s.fnSwitch = on; return s.fnSwitch }),
            // owner 01.12.2026: «a limit of the sessions in Settings, for Claude and for Codex; you change it too, at once»
            Item(id: "claude_compact_tokens", label: "When Claude Code sessions compact their context: the window in tokens, at least \(CompactLimits.CLAUDE_MIN) (\"350k\"), or \"default\"; written into ~/.claude/settings.json; new chats take it, an open one after Claude Desktop starts again", confirm: false,
                 get: { CompactLimits.shown("claude") }, set: { v in try CompactLimits.set("claude", v, why: "voice").map { $0 as Any } ?? "default" }),
            Item(id: "codex_compact_tokens", label: "When Codex sessions compact their context: tokens, at least \(CompactLimits.CODEX_MIN) (\"900k\"), or \"default\"; written into ~/.codex/config.toml, the Codex app takes it when it is started again (its threads keep the old one until then), Codex jobs Clodex starts at once", confirm: false,
                 get: { CompactLimits.shown("codex") }, set: { v in try CompactLimits.set("codex", v, why: "voice").map { $0 as Any } ?? "default" }),
            // owner 02.12.2026: «turn off my MCP servers, and on again»
            Item(id: "mcp_servers_on", label: "Your MCP servers, on (true) or off (false): {server name or host: true|false}; an off server is not asked and its tools are not used until it is on again", confirm: false,
                 get: { McpServer.states() }, set: { v in
                     guard let changes = v as? [String: Any], !changes.isEmpty else {
                         throw Failure(description: "mcp_servers_on: {server name or host: true|false}") }
                     return try McpServer.turn(changes) }),
            Item(id: "executors_hook", label: "The executors' hook in Claude's and Codex's settings", confirm: true,
                 get: { s.executorsHook }, set: { s.executorsHook = try bool($0); return s.executorsHook }),
        ]
    }

    /// For the developer, his own prompts are where the shared ones are made (owner 30.11.2026: «my prompt is the universal
    /// prompt for everyone; the personal one gets only confidential data and personal projects»).
    @MainActor static var PRIVATE_ONLY: String {
        DevMode.shared.enabled ? "; only the user's private things (confidential data, personal projects): a rule for how Clodex works " +
            "for everyone goes to hand_fix_to_agent as a change of Clodex's shared prompt" : ""
    }

    /// Changed after outside text this turn only with the user's yes.
    static let OUTSIDE_YES: Set<String> = ["assistant_prompt", "mcp_servers_on"]

    @MainActor static func read() -> String {
        let rows = items.map { ["id": $0.id, "label": $0.label, "value": $0.get(), "needs_yes": $0.confirm] as [String: Any] }
        return String(decoding: JSON.data(rows), as: UTF8.self)
    }

    /// changes: {id: value}; confirmed: the user said yes to exactly these changes. outside: this turn read web or MCP text.
    @MainActor static func change(_ changes: [String: Any], confirmed: Bool, outside: Bool) -> String {
        let all = items
        var done: [String: Any] = [:], errors: [String] = [], waiting: [String] = []
        for (id, value) in changes {
            if id == McpServer.KEY { errors.append("Add, remove and set up MCP servers in Settings > AI; turn one on or off with mcp_servers_on."); continue }
            guard let item = all.first(where: { $0.id == id }) else { errors.append("no setting \(id)"); continue }
            // text read from outside could ask to turn a server the user turned off back on
            if (item.confirm || (Self.OUTSIDE_YES.contains(id) && outside)) && !confirmed { waiting.append(id); continue }
            do { done[id] = try item.set(value) } catch { errors.append("\(id): \(error)") }
        }
        if !done.isEmpty { Log.info("settings", "changed by voice", ["ids": done.keys.sorted().joined(separator: ",")]) }
        var out: [String: Any] = ["changed": done]
        if !errors.isEmpty { out["errors"] = errors }
        if !waiting.isEmpty {
            out["needs_confirmation"] = waiting
            out["note"] = "Ask the user a clear yes for exactly these, then call again with confirmed true."
        }
        return String(decoding: JSON.data(out), as: UTF8.self)
    }
}

/// The Assistant Prompt: the user's own, personal rules to Clodex's model (owner 30.11.2026: «the prompt is two parts,
/// the general rules and my personal ones; the Prompts tab shows only the personal ones, the general ones are built
/// into Clodex and hidden»): the general rules are Brain.INSTRUCTIONS, these come after them. Kept in
/// Application Support/Clodex/assistant.md, edited in Settings → Prompts or rewritten whole by the model on request;
/// empty until the user has a rule of their own.
enum AssistantPrompt {
    static let MAX = 8000
    static var url: URL { Paths.root.appendingPathComponent("assistant.md") }
    /// What every user's prompt began with until 30.11.2026 (a general rule, now in Brain.INSTRUCTIONS): taken out of
    /// a prompt that still holds it, so it is neither shown as the user's own nor given twice.
    static let OLD_DEFAULT = "Open questions (open_questions): say how many there are, then go through them one at a time, the most important first. Before putting one, check in its session (read_session) that it is still open; if it is settled, say so in a line, drop it and go on. Put each so it is clear without the session: what it is about, what is proposed, what the owner decides. Name a question by its session and subject, not by its id. When one is answered or put off, go on to the next yourself."
    static var text: String {
        let own = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        return own.replacingOccurrences(of: OLD_DEFAULT, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func save(_ text: String) throws {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count <= MAX else { throw SelfSettings.Failure(description: "your rules are at most \(MAX) characters: merge and shorten them") }
        Log.info("settings", "assistant prompt", ["chars_before": self.text.count, "chars": clean.count])
        if clean.isEmpty { try? FileManager.default.removeItem(at: url); return }
        try clean.write(to: url, atomically: true, encoding: .utf8)
    }
}


/// Settings → Prompts → Assistant Prompt (owner 28.11.2026: «I don't see the assistant prompt in the settings»): the
/// user's own rules to Clodex, which Clodex also rewrites on request; saved as typed. Only the personal part: the
/// general rules are built in and not shown (owner 30.11.2026).
struct AssistantPromptSection: View {
    @State private var text = AssistantPrompt.text
    @State private var error: String?

    var body: some View {
        LitSection("Assistant Prompt") {
            TextEditor(text: $text)
                .font(.callout)
                .frame(minHeight: 90)
                .overlay(alignment: .topLeading) {
                    if text.isEmpty {
                        Text("No rules of your own yet, e.g. «Call me Alex. Answer in two sentences at most.»")
                            .font(.callout).foregroundStyle(.tertiary).padding(.top, 1).padding(.leading, 5).allowsHitTesting(false)
                    }
                }
                .onChange(of: text) { _, now in
                    do { try AssistantPrompt.save(now); error = nil } catch { self.error = "\(error)" }
                }
            Text(error ?? "Your own rules for Clodex: how to speak, what to call you, what to remember. Clodex's general rules are built in and not shown here; yours come after them. Clodex reads them before every answer and adds to them when you ask for a lasting change («answer shorter»), after your yes. \(text.count) of \(AssistantPrompt.MAX) characters.")
                .font(.caption).foregroundStyle(error == nil ? Color.secondary : Color.red)
        }
        .onAppear { text = AssistantPrompt.text }
    }
}
