import Foundation

/// Real routing of the general executor's tasks (owner 30.11.2026, variant D of the shadow routing's trial): a
/// give_task with no session named whose route leads to the general chat («Your tasks») may go instead to a Claude chat
/// made for that kind of request. The trial showed the choice worse than the fixed executors for a project's task and
/// clearly better where the general chat decides today, so only that path changes; every other path keeps its fixed
/// route and is still only shadowed in Developer Mode.
///
/// The decision is taken off the main thread before giveTask, within ROUTE_S: the candidates are Claude chats only
/// (no Codex thread), the blocked ones (refusing, held by a question form or an approval, archived) dropped before the
/// list is cut to MAX, and the general chat always among them as «keep it in Your tasks». The quick model chooses. The
/// route changes only to a chat that is not the general one, shares words with the task (`fit` > 0) and whose folder no
/// other session holds (AreaClaims: one writer per folder). A timeout, a failure, an answer not understood or no
/// candidate leave the task in the general chat: never «the most recent session». Every decision, applied or not, is a
/// routing_shadow row with `applied` set.
extension RoutingShadow {
    /// The whole decision's limit (the candidates' reads and the model's answer), in seconds.
    static let ROUTE_S = 9.0
    static let ROUTE_PROMPT = "A task of the user's would go to his general chat («Your tasks»), which takes anything no project's executor leads. Choose the session that should take it instead: one made for this kind of request, or one whose work the task continues, judged by its title and the user's requests in it. When none clearly fits, keep it in the general chat. Answer in one line: the session's number, then a short reason."

    /// The real routing's decision for one task.
    struct Route {
        var chosen: Candidate?        // the model's pick, the general chat included; nil: none
        var applied = false           // the task goes to `chosen` instead of the general chat
        var reason: String            // the whole reason, kept in the row
        var why = ""                  // the short reason for the dialog and the model
        var area: [String] = []
        var candidates = "[]"
        var holders: [AreaClaims.Holder] = []
        var reach: Reach? = nil       // the chosen chat's, from the probe
        var at = Date()
        var ms = 0
    }

    /// Whether give_task's route leads to the general executor: no session named, the general key or one no executor
    /// has, and no executor offer for the folder (ExecutorProposal.decide's quick exits, without its reads of the
    /// sessions' transcripts; an offer, or a choice that makes an executor or a Codex session, is not routed).
    static func mayRoute(key: String, folder: String, choice: String, named: String, list: [Executor],
                         resolve: (String) -> String? = { ExecutorProposal.folder($0) }) -> Bool {
        guard named.isEmpty else { return false }
        if key != ExecutorMap.GENERAL && list.contains(where: { $0.key == key }) { return false }
        guard !folder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return true }
        if choice == "session" || choice == "codex" { return false }
        if !choice.isEmpty { return true }
        guard let path = resolve(folder) else { return true }
        if let owner = ExecutorMap.owner(of: path, in: list.filter { !$0.session.isEmpty }), owner.key != ExecutorMap.GENERAL { return true }
        return (UserDefaults.standard.stringArray(forKey: ExecutorProposal.DECLINED) ?? []).contains(path)
    }

    /// The decision within ROUTE_S; past it, the task stays in the general chat.
    static func route(task: String, folder: String, probe: Probe) async -> Route {
        let started = Date()
        if var r = await within(ROUTE_S, { await decide(task: task, folder: folder, probe: probe, started: started) }) {
            r.ms = Int(Date().timeIntervalSince(started) * 1000)
            return r
        }
        Log.warn("routing", "route timed out", ["s": ROUTE_S])
        return Route(reason: "no decision within \(Int(ROUTE_S)) s: stays in «Your tasks»", at: started, ms: Int(ROUTE_S * 1000))
    }

    /// The value of `work`, or nil when it takes longer than `seconds` (the work is not stopped: its result is dropped).
    static func within<T>(_ seconds: Double, _ work: @escaping () async -> T) async -> T? {
        let once = Once()
        return await withCheckedContinuation { (k: CheckedContinuation<T?, Never>) in
            Task.detached(priority: .userInitiated) {
                let v = await work()
                if once.claim() { k.resume(returning: v) }
            }
            Task.detached {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                if once.claim() { k.resume(returning: nil) }
            }
        }
    }

    /// The first of two racing ends claims the continuation.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func claim() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
    }

    private static func decide(task: String, folder: String, probe: Probe, started: Date) async -> Route {
        let generalExecutor = ExecutorMap.load().first { $0.key == ExecutorMap.GENERAL }
        let area = Self.area(tool: "give_task", folder: folder, routed: Routed(id: "", title: "", paths: generalExecutor?.paths ?? []))
        let holders = AreaClaims.holders(of: area, jobs: probe.jobs)
        let held = Set(holders.map(\.session)), general = Self.general
        let all = ordered(claude(area: area, also: held.union(general.map { [$0] } ?? []), task: task, now: started), held: held)
        var reaches: [String: Reach] = [:]
        func state(_ id: String) -> Reach {
            if let r = reaches[id] { return r }
            let r = reach(id, probe)
            reaches[id] = r
            return r
        }
        var list = pool(all, general: general, held: held) { skip(state($0.id)) }
        // the general chat: as found among the chats, by its record, or (a Codex thread) as the plain option
        var g = all.first { $0.id == general } ?? general.flatMap { claudeCandidate($0, probe) }
            ?? Candidate(kind: generalExecutor?.agent == "codex" ? .codex : .claude, id: generalExecutor?.session ?? "general", cli: "",
                         title: "Your tasks", cwd: "~", model: "", updated: started, live: false)
        g.general = true
        list.append(g)
        let shown = list.map { c -> [String: Any] in
            ["id": c.id, "title": c.title, "agent": c.kind.rawValue, "model": c.model, "cwd": ExecutorMap.tilde(c.cwd), "live": c.live,
             "reach": reaches[c.id]?.short ?? "", "general": c.general, "fit": c.fit]
        }
        var r = Route(reason: "", area: area, candidates: String(decoding: JSON.data(shown), as: UTF8.self), holders: holders, at: started)
        // none could move it (fit 0 everywhere): no model call
        guard list.contains(where: { !$0.general && $0.fit > 0 }) else {
            r.chosen = g
            r.reason = list.count == 1 ? "no other chat can take it now: stays in «Your tasks»" : "no other chat shares a word with the task: stays in «Your tasks»"
            return r
        }
        var marks: [String: String] = [:]
        for h in holders where list.contains(where: { $0.id == h.session }) { marks[h.session] = "holds this folder: edits there now" }
        let text = prompt(task: task, area: area, list, reaches: reaches, marks: marks)
        let left = max(1, ROUTE_S - Date().timeIntervalSince(started) - 0.5)
        let answer: Result<String, Error>
        do { answer = .success(try await QuickModel.text(system: ROUTE_PROMPT, user: text, source: "routing", timeout: left)) } catch { answer = .failure(error) }
        let (chosen, why) = choice(answer, list)
        r.chosen = chosen
        guard let c = chosen else {
            if case .failure(let e) = answer { Log.warn("routing", "route model failed", ["error": "\(e)"]) }
            r.reason = why + ": stays in «Your tasks»"
            return r
        }
        r.reach = state(c.id)
        let theirs = c.general || AreaClaims.tooWide(ExecutorMap.expand(c.cwd)) ? [] : AreaClaims.holders(of: [ExecutorMap.expand(c.cwd)], jobs: probe.jobs)
        if let stays = keeps(c, task: task, holders: theirs) {
            r.reason = "model: \(why); stays in «Your tasks»: \(stays)"
        } else {
            r.applied = true
            r.reason = "model: " + why
            r.why = why.isEmpty ? "made for this kind of request" : (why.count > 90 ? String(why.prefix(90)) + "…" : why)
        }
        return r
    }

    /// The candidates the model sees besides the general chat: Claude chats only, none another session began that the
    /// owner never wrote in (unless it holds the folder), the blocked ones dropped BEFORE the list is cut to MAX - 1
    /// (the shadow cut first, and refusing chats crowded the good ones out).
    static func pool(_ all: [Candidate], general: String?, held: Set<String>, blocked: (Candidate) -> Bool) -> [Candidate] {
        var out: [Candidate] = []
        for c in all where c.kind == .claude && c.id != general {
            if c.elsewhere && c.requests.isEmpty && !held.contains(c.id) { continue }
            if blocked(c) { continue }
            out.append(c)
            if out.count == MAX - 1 { break }
        }
        return out
    }

    /// The model's answer as a pick; nil with the reason on a failure or an answer not understood (never the newest
    /// one in its place).
    static func choice(_ answer: Result<String, Error>, _ list: [Candidate]) -> (Candidate?, String) {
        switch answer {
        case .failure: return (nil, "the model failed")
        case .success(let text):
            guard let (n, why) = parse(text, count: list.count) else { return (nil, "the model's answer not understood: " + String(text.prefix(80))) }
            return (list[n - 1], why)
        }
    }

    /// Why the task stays in the general chat although the model chose `c`; nil: it goes to `c`. `holders`: those of
    /// its folder.
    static func keeps(_ c: Candidate, task: String, holders: [AreaClaims.Holder]) -> String? {
        if c.general { return "the model kept it there" }
        if c.kind != .claude { return "not a Claude chat" }
        if c.fit <= 0 { return "its title and requests share no word with the task" }
        // one writer per folder holds for a chat that works there; a chat made for this kind of request by its title
        // (a daily report, «what did we do») joins wherever it sits (owner 01.12.2026: every such chat sat in the
        // projects' folder, held by an executor's edits, and no task ever reached it)
        if madeFor(fit(task: task, title: c.title, requests: [])) { return nil }
        if let h = holders.first(where: { $0.session != c.id }) { return "\(h.session) holds its folder (\(h.why))" }
        return nil
    }

    /// Why the chosen chat cannot take the task now, checked again on the main thread just before sending: refusing,
    /// archived, held by its question form. nil: it can (a closed one goes through the outbox).
    @MainActor static func blockedNow(_ id: String) -> String? {
        if let b = SessionState.Blocked.of(claude: id) { return b.short }
        guard let r = ClaudeDesktop.record(id) else { return "no Claude Desktop record of it" }
        if r["isArchived"] as? Bool == true { return "archived" }
        if SessionState.open(host: id)?.kind == .form { return "held by its question form" }
        return nil
    }

    /// The decision's row (applied or not), for every user: the row's reach of the session the task went to is read
    /// off the main thread.
    static func record(route r: Route, task: String, routed: Routed?, result: String, probe: Probe) {
        let dev = DevMode.shared.enabled
        Task.detached(priority: .utility) {
            Database.shared.run("INSERT INTO routing_shadow (at, tool, task, area, actual, chosen, reason, candidates, conflict, reachable, reach_state, reach_why, actual_reach, applied) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                                [Int64(r.at.timeIntervalSince1970 * 1000), "give_task", String(task.prefix(300)),
                                 r.area.map(ExecutorMap.tilde).joined(separator: ", "),
                                 routed.map { "\($0.id) «\($0.title)»" } ?? "not sent: " + String(result.prefix(80)),
                                 r.chosen.map { "\($0.id) «\($0.title)»" } ?? "", r.reason, r.candidates,
                                 routed.map { a in conflict(actual: a.id, holders: r.holders) { $0 } } ?? "",
                                 r.reach?.reachable ?? "", r.reach?.state ?? "", r.reach?.why ?? "",
                                 routed.map { reach($0.id, probe).line } ?? "", r.applied ? "yes" : "no"])
            Log.info("routing", "route", ["applied": r.applied, "chosen": r.chosen.map { $0.general ? "general" : $0.id } ?? "none",
                                          "ms": r.ms, "sent": routed != nil])
            if dev { judge(redo: false) }
        }
    }

    /// Checks (--routing-test) of the real routing's rules, without a model and without the agents' files.
    static func routeSelfTest() -> [String] {
        var failed: [String] = []
        func check(_ ok: Bool, _ what: String) { if !ok { failed.append("route: " + what) } }
        let now = Date(), home = NSHomeDirectory()
        let list = [Executor(key: ExecutorMap.GENERAL, title: "Your tasks", about: "", paths: ["~"], agent: "claude", session: "local_g"),
                    Executor(key: "site", title: "Site", about: "", paths: ["~/Projects/Site"], agent: "claude", session: "local_s")]
        let none: (String) -> String? = { _ in nil }
        // the scope: only the general executor's path is routed
        check(!mayRoute(key: "site", folder: "", choice: "", named: "", list: list, resolve: none), "an executor's key is not routed")
        check(mayRoute(key: ExecutorMap.GENERAL, folder: "", choice: "", named: "", list: list, resolve: none), "the general key is routed")
        check(mayRoute(key: "unknown", folder: "", choice: "", named: "", list: list, resolve: none), "an unknown key with no folder is routed")
        check(!mayRoute(key: ExecutorMap.GENERAL, folder: "", choice: "", named: "Daily", list: list, resolve: none), "a named session is not routed")
        check(!mayRoute(key: ExecutorMap.GENERAL, folder: "~/Projects/New", choice: "codex", named: "", list: list, resolve: none)
              && !mayRoute(key: ExecutorMap.GENERAL, folder: "~/Projects/New", choice: "session", named: "", list: list, resolve: none),
              "a choice that makes an executor or a Codex session is not routed")
        check(mayRoute(key: ExecutorMap.GENERAL, folder: "~/Projects/New", choice: "no", named: "", list: list, resolve: none), "a declined offer is routed")
        check(mayRoute(key: ExecutorMap.GENERAL, folder: "nowhere", choice: "", named: "", list: list, resolve: none), "a folder that is no project is routed")
        check(mayRoute(key: ExecutorMap.GENERAL, folder: "~/Projects/Site", choice: "", named: "", list: list, resolve: { _ in home + "/Projects/Site" }),
              "a folder an executor leads (no offer) is routed")
        check(!mayRoute(key: ExecutorMap.GENERAL, folder: "~/Projects/New", choice: "", named: "", list: list, resolve: { _ in home + "/Projects/New-\(getpid())" }),
              "a folder with an executor offer is not routed")

        func c(_ id: String, _ kind: AgentSession.Kind = .claude, fit: Int = 1) -> Candidate {
            var x = Candidate(kind: kind, id: id, cli: id, title: id, cwd: home + "/Projects/Site", model: "", updated: now, live: false)
            x.fit = fit
            return x
        }
        // the blocked ones drop out before the cut, Codex threads never come in, the general chat is the caller's
        let blocked: Set<String> = ["b1", "b2", "b3", "b4", "b5"]
        let all = ["b1", "b2", "b3", "b4", "b5", "ok1", "ok2"].map { c($0) } + [c("x1", .codex), c("local_g")]
        let p = pool(all, general: "local_g", held: []) { blocked.contains($0.id) }
        check(p.map(\.id) == ["ok1", "ok2"], "blocked chats dropped before the cut to MAX")
        check(pool((1...9).map { c("ok\($0)") }, general: nil, held: []) { _ in false }.count == MAX - 1, "cut to MAX - 1, room for the general chat")
        check(!pool([c("x1", .codex), c("x2", .codex)], general: nil, held: []) { _ in false }.contains { $0.kind == .codex }, "no Codex candidates")
        var elsewhere = c("e")
        elsewhere.elsewhere = true
        check(pool([elsewhere], general: nil, held: []) { _ in false }.isEmpty && pool([elsewhere], general: nil, held: ["e"]) { _ in false }.count == 1,
              "a chat another session began, unless it holds the folder")

        // the model's answer: a failure or nonsense stays in the general chat, never the newest one
        struct Failed: Error {}
        let two = [c("a"), c("b")]
        check(choice(.failure(Failed()), two).0 == nil, "a failed model keeps the general chat")
        check(choice(.success("none fits"), two).0 == nil && choice(.success("7"), two).0 == nil, "an answer not understood keeps the general chat")
        check(choice(.success("2 — the daily report"), two).0?.id == "b", "the model's pick")

        // the route changes only to a fitting chat whose folder nobody else holds
        var g = c("local_g")
        g.general = true
        let t = Int64(now.timeIntervalSince1970 * 1000)
        let other = AreaClaims.Holder(session: "z", agent: "claude", last: t, files: [], dirty: true, job: nil)
        let itself = AreaClaims.Holder(session: "a", agent: "claude", last: t, files: [], dirty: true, job: nil)
        check(keeps(c("a"), task: "x", holders: []) == nil, "a fitting chat takes it")
        check(keeps(c("a", fit: 0), task: "x", holders: []) != nil, "fit 0 stays in the general chat")
        check(keeps(g, task: "x", holders: []) != nil, "the general chat chosen: no change")
        check(keeps(c("a", .codex), task: "x", holders: []) != nil, "a Codex thread is never routed to")
        check(keeps(c("a"), task: "x", holders: [other]) != nil && keeps(c("a"), task: "x", holders: [itself]) == nil, "another session holds its folder; its own hold")
        var daily = c("daily")
        daily = Candidate(kind: .claude, id: "d", cli: "d", title: "Daily report", cwd: daily.cwd, model: "", updated: now, live: false)
        daily.fit = 1
        check(keeps(daily, task: "the daily report for today", holders: [other]) == nil, "a chat made for the request takes it though another session holds its folder")

        // the time limit: a slow decision gives way to the general chat
        final class Box: @unchecked Sendable { var late: Int? = 0; var fast: Int? }
        let box = Box(), done = DispatchSemaphore(value: 0)
        Task.detached {
            box.late = await within(0.05) { try? await Task.sleep(nanoseconds: 2_000_000_000); return 1 }
            box.fast = await within(2) { 2 }
            done.signal()
        }
        if done.wait(timeout: .now() + 5) == .timedOut { failed.append("route: the time limit's check hung") }
        check(box.late == nil && box.fast == 2, "past the limit no decision; within it the decision")
        return failed
    }
}
