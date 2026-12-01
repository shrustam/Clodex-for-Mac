import Foundation

/// The dispatcher's decisions as routing_shadow rows (owner 01.12.2026: the table and --routing-shadow stay as the log
/// of where the dispatcher sent each task). The real routing of 30.11.2026 (variant D: the quick model moving a task
/// from the general chat «Your tasks» to another chat) is gone with the executors' list: the dispatcher chooses.
extension RoutingShadow {
    /// One routing decision (the dispatcher's): where the task went and why.
    struct Route {
        var chosen: Candidate?        // the dispatcher's pick; nil: none
        var applied = false           // the task went to `chosen`
        var reason: String            // the whole reason, kept in the row
        var why = ""                  // the short reason for the dialog and the model
        var area: [String] = []
        var candidates = "[]"
        var holders: [AreaClaims.Holder] = []
        var reach: Reach? = nil       // the chosen chat's, from the probe
        var at = Date()
        var ms = 0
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

    /// The decision's row, for every user: the row's reach of the session the task went to is read
    /// off the main thread.
    static func record(route r: Route, tool: String = "give_task", task: String, routed: Routed?, result: String, probe: Probe) {
        let dev = DevMode.shared.enabled
        Task.detached(priority: .utility) {
            Database.shared.run("INSERT INTO routing_shadow (at, tool, task, area, actual, chosen, reason, candidates, conflict, reachable, reach_state, reach_why, actual_reach, applied) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                                [Int64(r.at.timeIntervalSince1970 * 1000), tool, String(task.prefix(300)),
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

}
