import Foundation

/// Clodex's own model use, from its table model_usage (owner 29.11.2026: «a tool that gives the number of requests,
/// the input tokens and the share from the cache»): the dialog, the corrector, the summaries, the routing trial. The
/// agent sessions' use (Claude, Codex) is not in it.
enum Usage {
    static let TOOL: [String: Any] = [
        "type": "function", "name": "usage",
        "description": "Your own model use (this conversation, the corrector, summaries; not the agent sessions'): requests, input tokens and the share read from the cache, output tokens and the cost recorded, in total and by source.",
        "parameters": ["type": "object", "additionalProperties": false, "properties": [
            "days": ["type": "integer", "description": "1 — today since midnight (the default); N — today and the N−1 days before."]]]]

    static func tool(_ args: [String: Any]) -> String {
        let days = max(1, args["days"] as? Int ?? 1)
        let midnight = Calendar.current.startOfDay(for: Date())
        let since = Calendar.current.date(byAdding: .day, value: -(days - 1), to: midnight) ?? midnight
        let rows = Database.shared.query("""
            SELECT source, provider, model, COUNT(*) AS n, SUM(input_tokens) AS input, SUM(cached_input_tokens) AS cached,
                   SUM(output_tokens) AS output, SUM(COALESCE(cost_usd, 0)) AS cost
            FROM model_usage WHERE at >= ? GROUP BY source, provider, model ORDER BY input DESC
            """, [Int64(since.timeIntervalSince1970 * 1000)])
        guard !rows.isEmpty else { return "No requests since \(Times.local(Int64(since.timeIntervalSince1970 * 1000), "dd.MM HH:mm"))." }
        func int(_ r: [String: Any], _ k: String) -> Int64 { r[k] as? Int64 ?? 0 }
        func line(_ name: String, n: Int64, input: Int64, cached: Int64, output: Int64, cost: Double) -> String {
            let share = input > 0 ? Int((Double(cached) / Double(input) * 100).rounded()) : 0
            return "\(name): \(n) requests, input \(input) tokens (\(share)% from the cache), output \(output), cost $"
                + String(format: "%.2f", cost)
        }
        let total = line("Total", n: rows.reduce(0) { $0 + int($1, "n") }, input: rows.reduce(0) { $0 + int($1, "input") },
                         cached: rows.reduce(0) { $0 + int($1, "cached") }, output: rows.reduce(0) { $0 + int($1, "output") },
                         cost: rows.reduce(0) { $0 + ($1["cost"] as? Double ?? 0) })
        let by = rows.map { r in
            line("\(r["source"] as? String ?? "") (\(r["provider"] as? String ?? ""), \(r["model"] as? String ?? ""))",
                 n: int(r, "n"), input: int(r, "input"), cached: int(r, "cached"), output: int(r, "output"),
                 cost: r["cost"] as? Double ?? 0)
        }
        return "Since \(Times.local(Int64(since.timeIntervalSince1970 * 1000), "dd.MM HH:mm")). A subscription's requests cost $0 here.\n"
            + ([total] + by).joined(separator: "\n")
    }
}
