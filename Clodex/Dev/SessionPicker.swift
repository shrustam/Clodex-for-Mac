import SwiftUI

/// Every session choice in Clodex (owner 29.11.2026: «replace the session pop-ups with a list with search,
/// everywhere»): a button with the chosen session that opens a searchable list in Clodex's own order
/// (Executors.rank). Sessions Clodex can never write into come apart under «Can't take messages»; where a strong model
/// is needed (the developer session, watching) a weak one stays visible, grey, with why — neither can be chosen.
struct SessionPicker: View {
    let label: String
    let sessions: [AgentSession]
    @Binding var selection: String
    /// Ranked for Clodex itself, with a «Best for Clodex» group.
    var clodex = false
    /// The sessions working in these folders first (a project's executor).
    var folders: [String] = []
    var strongOnly = false
    /// The empty choice's name; nil: none offered.
    var none: String? = "None"
    var prompt = "Choose a session…"
    @State private var open = false

    var body: some View {
        if label.isEmpty { button } else { LabeledContent(label) { button } }
    }

    private var button: some View {
        Button { open = true } label: {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                Text(current).lineLimit(1).truncationMode(.tail)
                    .foregroundStyle(selection.isEmpty ? Color.secondary : Color.primary)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(.secondary)
            }
            .frame(minWidth: 220, maxWidth: 320)
        }
        .popover(isPresented: $open, arrowEdge: .bottom) {
            SessionList(sessions: Executors.rank(sessions, clodex: clodex, folders: folders), selection: selection,
                        clodex: clodex, folders: !folders.isEmpty, strongOnly: strongOnly, none: none) { id in
                selection = id
                open = false
            }
        }
    }

    private var current: String {
        if selection.isEmpty { return none ?? prompt }
        if let s = sessions.first(where: { $0.id == selection }) { return "\(s.title) · \(s.about)" }
        return sessions.isEmpty ? "Loading…" : "A session not found"
    }
}

/// The picker's list: a search over title, folder, agent and model, then the groups.
struct SessionList: View {
    let sessions: [AgentSession]
    let selection: String
    var clodex = false
    var folders = false
    var strongOnly = false
    var none: String?
    let choose: (String) -> Void
    @State private var query = ""

    private var found: [AgentSession] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return sessions }
        return sessions.filter { s in [s.title, s.cwd, s.model, s.agent].contains { $0.localizedCaseInsensitiveContains(q) } }
    }

    /// Why this one cannot be chosen here, or nil.
    private func refusal(_ s: AgentSession) -> String? {
        if !s.blocked.isEmpty { return s.blocked }
        if strongOnly && !s.strong {
            return "too weak for Clodex: needs " + (s.kind == .claude ? "Opus, Fable or Mythos" : "Sol or Astra")
        }
        return nil
    }

    var body: some View {
        let list = found
        let open = list.filter { $0.blocked.isEmpty }, blocked = list.filter { !$0.blocked.isEmpty }
        let best = (clodex || folders) ? open.filter { $0.score > 0 && refusal($0) == nil } : []
        let rest = open.filter { s in !best.contains { $0.id == s.id } }
        VStack(alignment: .leading, spacing: 0) {
            TextField("Search by name, folder or model", text: $query)
                .textFieldStyle(.roundedBorder).padding(10)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if sessions.isEmpty { note("Looking for this Mac's sessions…") }
                    else if list.isEmpty { note("No session fits «\(query)».") }
                    group(clodex ? "BEST FOR CLODEX" : "IN THESE FOLDERS", best)
                    group(best.isEmpty ? "" : "OTHER SESSIONS", rest)
                    group("CAN'T TAKE MESSAGES", blocked)
                    if let none, query.isEmpty {
                        Divider().padding(.vertical, 4)
                        Button { choose("") } label: {
                            HStack { mark(selection.isEmpty); Text(none) }.padding(.horizontal, 12).padding(.vertical, 6)
                                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .frame(width: 440, height: 420)
    }

    @ViewBuilder private func group(_ title: String, _ items: [AgentSession]) -> some View {
        if !items.isEmpty {
            if !title.isEmpty {
                Text(title).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 2)
            }
            ForEach(items) { row($0) }
        }
    }

    private func row(_ s: AgentSession) -> some View {
        let why = refusal(s)
        return Button { choose(s.id) } label: {
            HStack(alignment: .top, spacing: 8) {
                if !s.blocked.isEmpty { Image(systemName: "lock").foregroundStyle(.secondary).frame(width: 14) } else { mark(s.id == selection) }
                VStack(alignment: .leading, spacing: 1) {
                    Text(s.title).lineLimit(1).foregroundStyle(why == nil ? Color.primary : Color.secondary)
                    Text(details(s, why)).font(.caption).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(why != nil && s.blocked.isEmpty ? Color.orange : Color.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(s.id == selection ? Color.accentColor.opacity(0.15) : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(why != nil)
        .help(s.cwd.isEmpty ? s.title : ExecutorMap.tilde(s.cwd))
    }

    private func details(_ s: AgentSession, _ why: String?) -> String {
        var parts = [s.about]
        if let why { parts.append(why) } else {
            if !s.reason.isEmpty { parts.append(s.reason) }
            if s.kind == .claude && s.open { parts.append("open") }
            parts.append(Self.ago(s.updated))
        }
        return parts.joined(separator: " · ")
    }

    private func mark(_ on: Bool) -> some View {
        Image(systemName: "checkmark").foregroundStyle(Color.accentColor).opacity(on ? 1 : 0).frame(width: 14)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).padding(12)
    }

    static func ago(_ d: Date) -> String {
        let m = Int(Date().timeIntervalSince(d) / 60)
        return m < 1 ? "just now" : m < 60 ? "\(m) min ago" : m < 1440 ? "\(m / 60) h ago" : m < 2880 ? "yesterday" : "\(m / 1440) days ago"
    }
}
