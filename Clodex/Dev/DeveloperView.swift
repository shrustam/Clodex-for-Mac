import AppKit
import SwiftUI

/// Settings → Developer (owner 29.11.2026): Developer Mode, the steps that unlock it, the developer session, watching
/// and the user's pull requests as achievements.
struct DeveloperView: View {
    @ObservedObject private var dev = DevMode.shared
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var contributions = Contributions.shared
    @State private var sessions: [AgentSession] = []
    @State private var choosing = false
    @State private var tick = 0   // the watching started or stopped: the row is drawn again

    var body: some View {
        Form {
            LitSection("Developer Mode") {
                Toggle(isOn: $dev.on) { Text("Let Clodex improve itself").bold() }
                    .disabled(!dev.ready && !dev.on)
                Text("Clodex learns to change its own code, with you in the loop. It notices what goes wrong and fixes it, changes how it behaves when you ask, and offers to build your new ideas. With your yes, it sends each improvement as a pull request, so everyone's Clodex gets better too.")
                    .font(.caption)
                if !dev.ready {
                    Text("Turns on after the three steps below. GitHub sign-in is asked by your session when it first sends a pull request.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            LitSection("Get ready · \(dev.done) of 3 done") {
                step(1, done: dev.tools != nil, title: "Command Line Tools",
                     detail: dev.tools ?? "Apple's compiler and git, about 1 GB; Xcode is not needed.") {
                    if dev.tools == nil { Button("Install…") { dev.installTools() }.disabled(dev.busy != nil) }
                }
                step(2, done: dev.clone != nil, title: "Clodex source",
                     detail: dev.clone.map(ExecutorMap.tilde) ?? "Clodex clones its source into \(Updater.EDITABLE). Opens once the Command Line Tools are installed.") {
                    if dev.clone != nil {
                        Button("Show in Finder") { dev.showClone() }
                    } else {
                        Button("Download") { dev.download() }.disabled(dev.tools == nil || dev.busy != nil)
                    }
                }
                if dev.clone == nil {
                    Button("Use a clone I already have…") { dev.chooseClone() }
                        .buttonStyle(.link).font(.caption).padding(.leading, 30).disabled(dev.busy != nil)
                }
                step(3, done: dev.fromSource, title: "Run Clodex from its source",
                     detail: dev.fromSource ? "This Clodex is built from that source: it can change itself."
                        : "Clodex builds itself there and restarts as that build. From then on it can change itself. A few minutes.") {
                    if !dev.fromSource {
                        Button("Build and Restart…") { dev.buildAndRestart() }.disabled(dev.tools == nil || dev.clone == nil || dev.busy != nil)
                    }
                }
                if let busy = dev.busy {
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text(busy).font(.caption) }
                }
                if let failure = dev.failure { Text(failure).font(.caption).foregroundStyle(.red) }
            }
            LitSection("Clodex Developer Session") {
                SessionPicker(label: "Session", sessions: sessions,
                              selection: Binding(get: { settings.executorId }, set: { choose($0) }),
                              clodex: true, strongOnly: true)
                Text("The Claude or Codex session that changes Clodex: it gets Clodex's faults, your ideas for it and the watching. Needs Sol or Astra in Codex, or Opus, Fable or Mythos in Claude.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .highlighted("fixes")
            .disabled(!dev.enabled)
            LitSection("Watch Clodex") {
                TimelineView(.periodic(from: .now, by: 20)) { _ in
                    let _ = tick
                    HStack {
                        Text(watching).foregroundStyle(Watch.on ? Color.primary : Color.secondary)
                        Spacer()
                        if Watch.on {
                            Button("Stop Watching") { Watch.stop("user"); tick += 1 }
                        } else {
                            Button("Watch for an Hour…") { choosing = true }
                        }
                    }
                }
                Text("For an hour each line of your conversation with Clodex, the corrector's fixes and Clodex's notable log lines go to a session you choose; it fixes what is clearly Clodex's.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .disabled(!dev.enabled)
            if !contributions.list.isEmpty {
                LitSection("Your contributions · \(contributions.merged) merged") {
                    Badges(list: contributions.list)
                    if let next = contributions.next {
                        Text("Next milestone: \(next) merged.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            dev.refresh()
            if dev.ready { contributions.refresh() }   // developers only: it asks GitHub (SECURITY.md)
            DispatchQueue.global(qos: .userInitiated).async {
                let all = Executors.list()
                DispatchQueue.main.async { sessions = all }
            }
        }
        .sheet(isPresented: $choosing, onDismiss: { tick += 1 }) { WatchChooser(sessions: sessions) { choosing = false } }
    }

    private var watching: String {
        guard Watch.on else { return "Off" }
        let title = Watch.session.flatMap { id in sessions.first { $0.id == id }?.title } ?? "A new Codex session"
        return "«\(title)» watches · \(Watch.minutesLeft) min left"
    }

    private func step<Action: View>(_ n: Int, done: Bool, title: String, detail: String, @ViewBuilder action: () -> Action) -> some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().fill(done ? Color.green.opacity(0.18) : Color.clear)
                Circle().strokeBorder(done ? Color.clear : Color.orange, lineWidth: 1.5)
                if done { Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.green) }
                else { Text("\(n)").font(.caption).foregroundStyle(.orange) }
            }
            .frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
            }
            Spacer()
            action()
        }
    }

    private func choose(_ id: String) {
        do { try Executors.chooseFixes(id) } catch {
            let alert = NSAlert()
            alert.messageText = "Cannot use this session for Clodex"
            alert.informativeText = String(describing: error)
            alert.addButton(withTitle: "OK")
            Ask.show(alert) { _ in }
        }
    }
}

/// Where to watch, asked each time (owner 29.11.2026): the developer session, a new Codex session, the best Claude
/// session, or another one by search; with Codex not installed, only the search. The choice changes nothing else.
/// The session that watched last time comes first and is chosen (owner 30.11.2026: the monitoring goes on in it).
struct WatchChooser: View {
    let sessions: [AgentSession]
    let done: () -> Void
    private enum Where: Hashable { case last, developer, newCodex, claude, other }
    @State private var choice: Where?
    @State private var other = ""
    @State private var failure: String?
    @AppStorage("watch_show_session") private var show = true

    private var codex: Bool { CodexJobs.binary != nil }
    private var usable: [AgentSession] { sessions.filter { $0.strong && $0.blocked.isEmpty } }
    private var developer: AgentSession? { usable.first { $0.id == Settings.shared.executorId } }
    /// The session that watched last time (Watch.LAST), when it can still watch.
    private var lastId: String { UserDefaults.standard.string(forKey: Watch.LAST) ?? "" }
    private var last: AgentSession? { lastId.isEmpty ? nil : usable.first { $0.id == lastId } }
    private let LAST_TOO = " · watched last time"
    /// The best Claude session that is not the developer session nor the last watching one, an open one first.
    private var claude: AgentSession? {
        let list = usable.filter { $0.kind == .claude && $0.id != developer?.id && $0.id != last?.id }
        return list.first { $0.open } ?? list.first
    }
    private var codexModel: String { CodexApp.defaultModel() }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Watch Clodex for an hour").font(.headline)
                Text("Each line of your conversation, the corrector's fixes and Clodex's notable log lines go to the session you choose; it fixes what is Clodex's in \(DevMode.shared.clone.map(ExecutorMap.tilde) ?? "its source").")
                    .font(.callout).foregroundStyle(.secondary).lineLimit(3).truncationMode(.middle)
            }
            if codex {
                VStack(alignment: .leading, spacing: 0) {
                    if let s = last, s.id != developer?.id { option(.last, s.title, "\(s.about)\(LAST_TOO) · \(SessionList.ago(s.updated))") }
                    if let s = developer {
                        option(.developer, s.title, "\(s.about) · your developer session\(s.id == last?.id ? LAST_TOO : "") · \(SessionList.ago(s.updated))")
                    }
                    option(.newCodex, "A new Codex session", Watch.newCodexRefusal(codexModel)
                           ?? "\(Executors.short(codexModel)), in \(DevMode.shared.clone.map(ExecutorMap.tilde) ?? "the source folder")",
                           off: Watch.newCodexRefusal(codexModel) != nil)
                    if let s = claude { option(.claude, s.title, "\(s.about)" + (s.reason.isEmpty ? "" : " · \(s.reason)") + " · \(SessionList.ago(s.updated))") }
                    HStack(alignment: .top, spacing: 8) {
                        radio(.other)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Another session")
                            SessionPicker(label: "", sessions: sessions, selection: $other, clodex: true, strongOnly: true,
                                          none: nil, prompt: "Search Claude and Codex sessions…")
                                .onChange(of: other) { _, id in if !id.isEmpty { choice = .other } }
                        }
                    }
                    .padding(8)
                }
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
            } else {
                SessionPicker(label: "Session", sessions: sessions, selection: $other, clodex: true, strongOnly: true, none: nil)
            }
            Toggle("Show session", isOn: $show)
            if let failure { Text(failure).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel", action: done).keyboardShortcut(.cancelAction)
                Button("Watch") { watch() }.keyboardShortcut(.defaultAction).disabled(target == nil)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear {
            if !codex { other = last?.id ?? developer?.id ?? claude?.id ?? "" }
            choice = last.map { $0.id == developer?.id ? .developer : .last } ?? (developer != nil ? .developer : Watch.newCodexRefusal(codexModel) == nil && codex ? .newCodex : claude != nil ? .claude : .other)
        }
    }

    /// What Watch would start: a session, or a new Codex one (nil inside); nil outside: nothing chosen yet.
    private var target: AgentSession?? {
        if !codex { return sessions.first { $0.id == other }.map { .some($0) } }
        switch choice {
        case .last: return last.map { .some($0) }
        case .developer: return developer.map { .some($0) }
        case .newCodex: return .some(nil)
        case .claude: return claude.map { .some($0) }
        case .other: return sessions.first { $0.id == other }.map { .some($0) }
        case nil: return nil
        }
    }

    private func watch() {
        guard let target else { return }
        failure = nil
        if let s = target {
            do { try Watch.start(s, show: show, failed: Self.notStarted); done() } catch { failure = String(describing: error) }
        } else {
            Watch.startNewCodex(show: show, failed: Self.notStarted)
            done()
        }
    }

    private static func notStarted(_ why: String) {
        let alert = NSAlert()
        alert.messageText = "Watching did not start"
        alert.informativeText = why
        alert.addButton(withTitle: "OK")
        Ask.show(alert) { _ in }
    }

    private func option(_ w: Where, _ title: String, _ detail: String, off: Bool = false) -> some View {
        Button { choice = w } label: {
            HStack(alignment: .top, spacing: 8) {
                radio(w)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).foregroundStyle(off ? Color.secondary : Color.primary)
                    Text(detail).font(.caption).foregroundStyle(off ? Color.orange : Color.secondary).lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .padding(8).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(off)
    }

    private func radio(_ w: Where) -> some View {
        Image(systemName: choice == w ? "largecircle.fill.circle" : "circle")
            .foregroundStyle(choice == w ? Color.accentColor : Color.secondary)
    }
}

// MARK: the user's pull requests

struct PullRequest: Identifiable {
    enum State { case merged, open, draft, closed }
    let id: Int
    let title: String
    let state: State
    let url: URL?
}

/// The user's pull requests to Clodex-for-Mac (owner 29.11.2026: «as achievements, so developers enjoy their part»),
/// from GitHub's public search, at most every 10 minutes while the tab is open. The GitHub login: gh's own record of
/// its account (only its «user:» line is read), else a fork's remote in the source folder; none — nothing is asked.
final class Contributions: ObservableObject {
    static let shared = Contributions()
    @Published private(set) var list: [PullRequest] = []
    private var fetched: Date?
    static let MILESTONES = [1, 5, 10, 25, 50, 100]

    var merged: Int { list.filter { $0.state == .merged }.count }
    var next: Int? { Self.MILESTONES.first { $0 > merged } }

    func refresh() {
        if let fetched, Date().timeIntervalSince(fetched) < 600 { return }
        fetched = Date()
        DispatchQueue.global(qos: .utility).async {
            guard let login = Self.login() else { return }
            var c = URLComponents(string: "https://api.github.com/search/issues")!
            c.queryItems = [.init(name: "q", value: "repo:\(Updater.REPO) is:pr author:\(login)"),
                            .init(name: "sort", value: "created"), .init(name: "per_page", value: "100")]
            var request = URLRequest(url: c.url!, timeoutInterval: 30)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("Clodex-for-Mac", forHTTPHeaderField: "User-Agent")
            URLSession.shared.dataTask(with: request) { data, response, _ in
                guard (response as? HTTPURLResponse)?.statusCode == 200, let data, let json = JSON.object(data),
                      let items = json["items"] as? [[String: Any]] else {
                    Log.info("dev", "pull requests not read", ["status": (response as? HTTPURLResponse)?.statusCode ?? 0])
                    return
                }
                let list: [PullRequest] = items.compactMap { i in
                    guard let n = i["number"] as? Int else { return nil }
                    let merged = (i["pull_request"] as? [String: Any])?["merged_at"] is String
                    let state: PullRequest.State = merged ? .merged : i["state"] as? String == "closed" ? .closed
                        : i["draft"] as? Bool == true ? .draft : .open
                    return PullRequest(id: n, title: i["title"] as? String ?? "#\(n)", state: state,
                                       url: (i["html_url"] as? String).flatMap(URL.init(string:)))
                }
                DispatchQueue.main.async { self.list = list }
            }.resume()
        }
    }

    static func login() -> String? {
        let valid = { (s: String) in s.range(of: "^[A-Za-z0-9](?:[A-Za-z0-9-]{0,38})$", options: .regularExpression) != nil }
        // gh: ~/.config/gh/hosts.yml, the «user:» line of github.com (the file may hold a token too: nothing else is kept)
        let gh = ProcessInfo.processInfo.environment["GH_CONFIG_DIR"] ?? NSHomeDirectory() + "/.config/gh"
        if let text = try? String(contentsOfFile: gh + "/hosts.yml", encoding: .utf8) {
            var host = ""
            for line in text.split(separator: "\n") {
                if !line.hasPrefix(" ") { host = line.trimmingCharacters(in: .whitespaces); continue }
                let l = line.trimmingCharacters(in: .whitespaces)
                if host == "github.com:", l.hasPrefix("user:") {
                    let user = l.dropFirst(5).trimmingCharacters(in: .whitespaces)
                    if valid(user) { return user }
                }
            }
        }
        // a fork: a remote github.com/<login>/Clodex-for-Mac other than the original's
        if let clone = DevMode.shared.clone, let config = try? String(contentsOfFile: clone + "/.git/config", encoding: .utf8) {
            let owner = Updater.REPO.split(separator: "/").first.map(String.init) ?? ""
            for line in config.split(separator: "\n") {
                guard let r = line.range(of: #"github\.com[:/]([A-Za-z0-9-]+)/Clodex-for-Mac"#, options: .regularExpression) else { continue }
                let user = line[r].replacingOccurrences(of: #"^github\.com[:/]"#, with: "", options: .regularExpression)
                    .replacingOccurrences(of: "/Clodex-for-Mac", with: "")
                if user.caseInsensitiveCompare(owner) != .orderedSame, valid(user) { return user }
            }
        }
        return nil
    }
}

/// The pull requests as hexagonal badges: gold — merged, blue — in review, dashed — a draft, grey — closed.
struct Badges: View {
    let list: [PullRequest]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 10)], spacing: 12) {
            ForEach(list) { pr in
                Button { if let url = pr.url { NSWorkspace.shared.open(url) } } label: {
                    VStack(spacing: 4) {
                        badge(pr.state).frame(width: 46, height: 52)
                        Text("#\(pr.id)").font(.caption.bold())
                        Text(pr.title).font(.caption2).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.center)
                    }
                    .frame(width: 84)
                }
                .buttonStyle(.plain)
                .help(pr.title)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private func badge(_ state: PullRequest.State) -> some View {
        switch state {
        case .merged:
            ZStack {
                Hexagon().fill(LinearGradient(colors: [Color(red: 1, green: 0.84, blue: 0.35), Color(red: 0.85, green: 0.6, blue: 0.1)],
                                              startPoint: .top, endPoint: .bottom))
                Hexagon().stroke(Color(red: 0.7, green: 0.48, blue: 0.05), lineWidth: 1.5)
                Image(systemName: "checkmark").font(.title3.bold()).foregroundStyle(.white)
            }
        case .open:
            ZStack {
                Hexagon().fill(LinearGradient(colors: [Color(red: 0.45, green: 0.68, blue: 1), Color(red: 0.16, green: 0.42, blue: 0.85)],
                                              startPoint: .top, endPoint: .bottom))
                Image(systemName: "eye").font(.body.bold()).foregroundStyle(.white)
            }
        case .draft:
            ZStack {
                Hexagon().stroke(Color.secondary, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                Image(systemName: "pencil").foregroundStyle(.secondary)
            }
        case .closed:
            ZStack {
                Hexagon().fill(Color.secondary.opacity(0.25))
                Image(systemName: "xmark").foregroundStyle(.secondary)
            }
        }
    }
}

struct Hexagon: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let w = r.width, h = r.height
        p.move(to: CGPoint(x: r.minX + w / 2, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY + h / 4))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY + 3 * h / 4))
        p.addLine(to: CGPoint(x: r.minX + w / 2, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + 3 * h / 4))
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + h / 4))
        p.closeSubpath()
        return p
    }
}
