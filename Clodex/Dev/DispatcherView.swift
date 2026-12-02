import AppKit
import SwiftUI

/// Settings → AI → Agents' hook (owner 01.12.2026: on its own tab, then «move it to the AI tab too»): the hook is
/// installed only while a dispatcher is set. No dispatcher section above it (owner 03.12.2026: «no session choice in
/// Settings, as the watching has none»): Clodex finds, offers and makes the dispatcher itself.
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
