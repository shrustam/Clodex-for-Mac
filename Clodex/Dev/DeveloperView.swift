import AppKit
import SwiftUI

/// Settings → Developer (owner 29.11.2026): Developer Mode, the steps that unlock it and the user's pull requests as
/// achievements (owner 01.12.2026: no developer session here any more: the dispatcher chooses where a fix goes). Watching moved to the menu, for everyone (owner 30.11.2026: WatchMenuRow).
struct DeveloperView: View {
    @ObservedObject private var dev = DevMode.shared
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var contributions = Contributions.shared

    var body: some View {
        Form {
            LitSection("Developer Mode") {
                Toggle(isOn: $dev.on) { Text("Let Clodex improve itself") }
                    .disabled(!dev.ready && !dev.on)
                Text("Clodex learns to change its own code, with you in the loop. It notices what goes wrong and fixes it, changes how it behaves when you ask, and offers to build your new ideas. With your yes, it sends each improvement as a pull request, so everyone's Clodex gets better too.")
                    .font(.caption).foregroundStyle(.secondary)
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
        }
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
