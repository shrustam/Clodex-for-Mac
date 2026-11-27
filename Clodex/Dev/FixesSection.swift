import SwiftUI

/// Executors → Clodex fixes (owner 27.11.2026; moved from General 28.11.2026): the switch and, while it is on, the agent session that takes
/// Clodex's fixes. The wording explains the idea, which is Clodex's own.
struct FixesSection: View {
    @ObservedObject private var settings = Settings.shared
    @State private var sessions: [AgentSession] = []
    @State private var loading = false

    var body: some View {
        Section("Clodex fixes") {
            Toggle("Offer fixes when something goes wrong", isOn: $settings.executorEnabled)
            Text("When Clodex sees that something of its own does not work, it offers to hand the fix to an AI agent session of yours (Claude or Codex). With your yes the agent fixes Clodex's code, checks it and, after asking you, sends a pull request to the project — so everyone's Clodex gets better.")
                .font(.caption).foregroundStyle(.secondary)
            if settings.executorEnabled {
                Picker("Agent session", selection: $settings.executorId) {
                    Text("Choose a session…").tag("")
                    ForEach(sessions) { s in Text(s.label).tag(s.id) }
                }
                if let s = sessions.first(where: { $0.id == settings.executorId }) {
                    Text(note(s)).font(.caption).foregroundStyle(s.strong ? Color.secondary : Color.red)
                } else if let best = sessions.first, best.strong {
                    HStack {
                        Text("Suggested: \(best.title)" + (best.reason.isEmpty ? "" : " — \(best.reason)")).font(.caption)
                        Spacer()
                        Button("Use it") { settings.executorId = best.id }
                    }
                } else if loading {
                    Text("Looking for this Mac's agent sessions…").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("No session with Opus or a stronger model yet: open one in Claude Desktop or Codex, then Refresh.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Refresh") { refresh() }
                    if loading { ProgressView().controlSize(.small) }
                }
            }
        }
        .highlighted("fixes")
        .onAppear { refresh() }
    }

    /// The sessions are found off the main thread: reading the transcripts takes seconds (27.11.2026: 18 s at every
    /// launch, the window and double Shift stalled meanwhile).
    private func refresh() {
        guard !loading else { return }
        loading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let all = Executors.list()
            DispatchQueue.main.async { sessions = all; loading = false }
        }
    }

    private func note(_ s: AgentSession) -> String {
        if !s.strong { return "\(s.title) runs \(Executors.short(s.model)): fixes need Opus or stronger — choose another session." }
        var text = s.kind == .claude ? "A Claude Desktop chat: Clodex writes into it while it is open." : "A Codex thread: Clodex continues it."
        if s.kind == .claude && !s.open { text += " It is not open now — open it in Claude Desktop before a fix is sent." }
        return text
    }
}

/// Clodex can point at a settings section (owner 27.11.2026): it opens the window on it and the section blinks with a
/// red fill for a few seconds.
final class Highlight: ObservableObject {
    static let shared = Highlight()
    @Published private(set) var section: String?

    func show(_ section: String) {
        self.section = section
        UserDefaults.standard.set("Executors", forKey: "settings_tab")   // its agents are on the Executors tab
        Delegate.showMain()
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in if self?.section == section { self?.section = nil } }
    }
}

private struct HighlightModifier: ViewModifier {
    let id: String
    @ObservedObject private var highlight = Highlight.shared
    @State private var on = false

    func body(content: Content) -> some View {
        content
            .listRowBackground(Color.red.opacity(highlight.section == id && on ? 0.35 : 0))
            .onChange(of: highlight.section) { _, now in
                guard now == id else { on = false; return }
                withAnimation(.easeInOut(duration: 0.5).repeatCount(7, autoreverses: true)) { on = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.6) { withAnimation { on = false } }
            }
    }
}

extension View {
    func highlighted(_ id: String) -> some View { modifier(HighlightModifier(id: id)) }
}
