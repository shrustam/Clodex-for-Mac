import SwiftUI
import AppKit
import Foundation

/// Clodex reads and changes his own settings by voice (owner 28.11.2026: read_settings and
/// change_settings): a white list, each with its label, its value and how it is set. Changed only on a clear request of
/// the last phrase; the ones that change macOS or what Clodex may reach (macOS's dictation, the agents' hook, macOS's Fn,
/// the MCP servers) and, after a turn read outside text, the Assistant Prompt — only with confirmed true after the user's
/// yes. Sign-ins and keys are never here.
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
            Item(id: "corrector_prompt", label: "The corrector's prompt, rewritten whole", confirm: false,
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
            Item(id: "right_shift_retype", label: "Right Shift twice retypes in the other layout", confirm: false,
                 get: { s.doubleShift }, set: { s.doubleShift = try access(bool($0), "Switching the layout with Shift") { s.doubleShift = true }; return s.doubleShift }),
            Item(id: "left_shift_fix", label: "Left Shift twice has the corrector fix the text", confirm: false,
                 get: { s.tripleShift }, set: { s.tripleShift = try access(bool($0), "Fixing mistakes with Shift") { s.tripleShift = true }; return s.tripleShift }),
            Item(id: "use_custom_recognizer", label: "The recognizer for conversations and the dictation: true — a speech model on this Mac, false — macOS's own", confirm: false,
                 get: { d.enabled }, set: { d.enabled = try bool($0); return d.enabled }),
            Item(id: "recognition_language", label: "The language macOS's recognizer hears: \"\" — the keyboard layout's (switches with it), or one of " + Layouts.languages().joined(separator: ", "),
                 confirm: false, get: { d.recognitionLanguage },
                 set: { v in
                     let code = "\(v)".lowercased()
                     guard code.isEmpty || Layouts.languages().contains(code) else {
                         throw Failure(description: "\"\" or one of " + Layouts.languages().joined(separator: ", "))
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
            Item(id: "assistant_prompt", label: "Your Assistant Prompt: the user's standing instructions, rewritten whole (up to \(AssistantPrompt.MAX) characters)",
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
            Item(id: "executors_hook", label: "The executors' hook in Claude's and Codex's settings", confirm: true,
                 get: { s.executorsHook }, set: { s.executorsHook = try bool($0); return s.executorsHook }),
            Item(id: "mcp_servers", label: "MCP servers, the whole list: [{id, url, off: [tool names]}] (a new one without id; keys are entered in Settings)",
                 confirm: true,
                 get: { McpServer.all().map { ["id": $0.id, "url": $0.url, "name": $0.name, "off": $0.off] } },
                 set: { v in
                     guard let list = v as? [[String: Any]] else { throw Failure(description: "mcp_servers: a list of {id, url, off}") }
                     let old = McpServer.all()
                     let new = try list.map { row -> McpServer in
                         guard let url = row["url"] as? String, url.hasPrefix("https://") else { throw Failure(description: "each server needs an https url") }
                         let id = row["id"] as? String ?? UUID().uuidString.lowercased().prefix(8).description
                         var server = old.first { $0.id == id } ?? McpServer(id: id, url: url)
                         server.url = url
                         server.off = row["off"] as? [String] ?? server.off
                         return server
                     }
                     for gone in old where !new.contains(where: { $0.id == gone.id }) { Keys.set("mcp:" + gone.id, "") }
                     McpServer.save(new)
                     return new.map { ["id": $0.id, "url": $0.url, "off": $0.off] }
                 }),
        ]
    }

    @MainActor static func read() -> String {
        let rows = items.map { ["id": $0.id, "label": $0.label, "value": $0.get(), "needs_yes": $0.confirm] as [String: Any] }
        return String(decoding: (try? JSONSerialization.data(withJSONObject: rows, options: [.sortedKeys])) ?? Data(), as: UTF8.self)
    }

    /// changes: {id: value}; confirmed: the user said yes to exactly these changes. outside: this turn read web or MCP text.
    @MainActor static func change(_ changes: [String: Any], confirmed: Bool, outside: Bool) -> String {
        let all = items
        var done: [String: Any] = [:], errors: [String] = [], waiting: [String] = []
        for (id, value) in changes {
            guard let item = all.first(where: { $0.id == id }) else { errors.append("no setting \(id)"); continue }
            if (item.confirm || (id == "assistant_prompt" && outside)) && !confirmed { waiting.append(id); continue }
            do { done[id] = try item.set(value) } catch { errors.append("\(id): \(error)") }
        }
        if !done.isEmpty { Log.info("settings", "changed by voice", ["ids": done.keys.sorted().joined(separator: ",")]) }
        var out: [String: Any] = ["changed": done]
        if !errors.isEmpty { out["errors"] = errors }
        if !waiting.isEmpty {
            out["needs_confirmation"] = waiting
            out["note"] = "Ask the user a clear yes for exactly these, then call again with confirmed true."
        }
        return String(decoding: (try? JSONSerialization.data(withJSONObject: out, options: [.sortedKeys])) ?? Data(), as: UTF8.self)
    }
}

/// The Assistant Prompt: the user's standing instructions to Clodex's model, kept in
/// Application Support/Clodex/assistant.md, edited in Settings → AI or rewritten whole by the model on request.
enum AssistantPrompt {
    static let MAX = 8000
    static var url: URL { Paths.root.appendingPathComponent("assistant.md") }
    /// The prompt every user starts with (owner 28.11.2026), from the app's resources: in force until the user
    /// changes it, and updated with the app while unchanged.
    static let DEFAULT: String = Bundle.main.url(forResource: "assistant_default", withExtension: "md", subdirectory: "shared")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    /// The user's own prompt is saved; none — the default.
    static var custom: Bool { FileManager.default.fileExists(atPath: url.path) }
    static var text: String { custom ? (try? String(contentsOf: url, encoding: .utf8)) ?? "" : DEFAULT }

    static func save(_ text: String) throws {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count <= MAX else { throw SelfSettings.Failure(description: "the Assistant Prompt is at most \(MAX) characters: merge and shorten it") }
        Log.info("settings", "assistant prompt", ["chars_before": self.text.count, "chars": clean.count])
        // the default again: no file of the user's, so the app's next default applies
        if clean == DEFAULT { try? FileManager.default.removeItem(at: url); return }
        try clean.write(to: url, atomically: true, encoding: .utf8)
    }
}


/// Settings → AI → Assistant Prompt (owner 28.11.2026: «I don't see the assistant prompt in the settings»): the
/// user's standing instructions to Clodex, which Clodex also rewrites on request; saved as typed.
struct AssistantPromptSection: View {
    @State private var text = AssistantPrompt.text
    @State private var error: String?

    var body: some View {
        LitSection("Assistant Prompt") {
            TextEditor(text: $text)
                .font(.callout)
                .frame(minHeight: 90)
                .onChange(of: text) { _, now in
                    do { try AssistantPrompt.save(now); error = nil } catch { self.error = "\(error)" }
                }
            Text(error ?? "Your standing instructions to Clodex: how to speak, what to call you, what to remember. Clodex reads them before every answer and rewrites them itself when you ask for a lasting change («answer shorter»). \(text.count) of \(AssistantPrompt.MAX) characters." + (text == AssistantPrompt.DEFAULT ? " This is the default prompt." : ""))
                .font(.caption).foregroundStyle(error == nil ? Color.secondary : Color.red)
            if text != AssistantPrompt.DEFAULT {
                Button("Restore the default prompt") { text = AssistantPrompt.DEFAULT }
            }
        }
        .onAppear { text = AssistantPrompt.text }
    }
}
