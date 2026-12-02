import AppKit
import SwiftUI

/// Settings → AI → Dispatcher (owner 01.12.2026: in place of the Executors tab — «only the dispatcher chooses and
/// distributes»; then «move the dispatcher to the AI tab, beside the provider»): the chat that chooses where each task
/// and fix goes.
struct DispatcherSection: View {
    @ObservedObject private var settings = Settings.shared
    @State private var sessions: [AgentSession] = []
    @State private var created = ""

    var body: some View {
        LitSection("Dispatcher") {
            SessionPicker(label: "Dispatcher", sessions: sessions.filter { $0.kind == .claude || $0.id == settings.dispatcherId },
                          selection: $settings.dispatcherId,
                          strongOnly: true, none: "None")
            // one caption, as every section's (owner 02.12.2026: «every tab alike, every text clear»)
            Text("The session that chooses which of your sessions gets each task and fix; Clodex then sends it there. Its rules: Prompts → Dispatcher Prompt.")
                .font(.caption).foregroundStyle(.secondary)
            if !Dispatcher.settingsHint.isEmpty {
                Text(Dispatcher.settingsHint)
                    .font(.caption).foregroundStyle(Dispatcher.settingsHintWarns ? Color.orange : Color.secondary)
            }
            if settings.dispatcherId.isEmpty {
                HStack {
                    if Dispatcher.claudeHere {
                        Button("Create in Claude") { created = Dispatcher.create("claude") }
                    }
                    if CodexJobs.binary != nil {
                        Button("Create in Codex") { created = Dispatcher.create("codex") }
                    }
                }
                if !created.isEmpty { Text(created.components(separatedBy: " Tell ").first ?? created).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .onAppear {
            DispatchQueue.global(qos: .userInitiated).async {
                let all = Executors.quickList()
                DispatchQueue.main.async { sessions = all }
            }
        }
    }
}

/// Settings → AI → Agents' hook (owner 01.12.2026: on its own tab, then «move it to the AI tab too»), after the
/// dispatcher: the hook is installed only while one is set.
struct AgentsHookSection: View {
    @ObservedObject private var settings = Settings.shared

    var body: some View {
        LitSection("Agents' hook") {
            Toggle("Tell Claude and Codex sessions about Clodex", isOn: $settings.executorsHook)
            Text("While a dispatcher is set, every Claude and Codex session learns at its start its own id for Clodex, so it can ask you questions and report back through Clodex, and whom to ask which session leads another project. With no dispatcher Clodex takes its hook out.")
                .font(.caption).foregroundStyle(.secondary)
            Text("How: one SessionStart hook in ~/.claude/settings.json and ~/.codex/hooks.json gives those lines at every session's start, resume, /clear and compaction; a PostToolUse hook in Claude's settings notes which session edits files in which folder (the path and the time only, kept on this Mac). Your other hooks stay as they are; switching this off or moving Clodex to the Trash takes out only Clodex's own entry.")
                .font(.caption).foregroundStyle(.secondary)
            if !HookInstaller.installedApp {
                Text("This copy of Clodex is not in Applications, so it does not change the agents' settings.")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }
}
