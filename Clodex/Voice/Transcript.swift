import Foundation

/// What was heard and said, kept in database.db as the iPhone app keeps it (owner 28.11.2026: the history in SQLite with
/// a search, the same schema): `phrases` — every phrase the conversation heard (kind talk, request — the one whose stop
/// word sent the draft — or echo, Clodex's own voice coming back), `dialog` — the conversation's lines (kind user — a
/// request as sent, assistant — Clodex's answer, tool — what Clodex did). Times are unix ms. The conversation's last lines
/// are read back from it after a restart (Conversation.history); it is the archive transcript_search reads.
enum Transcript {
    static func phrase(_ text: String, kind: String, start: Double, end: Double) {
        Database.shared.run("INSERT INTO phrases (at, end_at, text, kind, words) VALUES (?, ?, ?, ?, '[]')",
                            [Int64(start * 1000), Int64(end * 1000), text, kind])
    }

    /// session — the agent session the line is about (SessionLink), empty for none.
    static func line(_ kind: String, _ text: String, name: String = "", session: String = "", detail: String = "") {
        Database.shared.run("INSERT INTO dialog (at, kind, name, text, phrase_at, session, detail) VALUES (?, ?, ?, ?, '[]', ?, ?)",
                            [Int64(Date().timeIntervalSince1970 * 1000), kind, name, text, session, detail])
        // the answers to click belong to the question: a later line ends them (Conversation.lineAdded)
        let id = lastId()
        DispatchQueue.main.async { Conversation.shared.lineAdded(id, kind: kind) }
        // the owner's words may settle an open question or notice (read once the conversation is quiet)
        if kind == "user" { SessionWatch.shared.ownerSaid() }
    }

    /// The dialog's last line's id (0: none).
    static func lastId() -> Int64 {
        Database.shared.query("SELECT coalesce(max(id), 0) AS m FROM dialog").first?["m"] as? Int64 ?? 0
    }
}

/// The tool transcript_search, the iPhone app's algorithm: the
/// query's words (each also inside longer words, the letters Words.fold joins as one, Latin accents dropped), an excerpt is a matching line with up
/// to CONTEXT_LINES lines each side no more than CONTEXT_MS away; more different words, then more occurrences, then
/// newer rank higher; overlapping excerpts are one; excerpts stay within a local day. The lines are the dialog's: on the
/// Mac every heard piece goes into the draft, so the request as sent holds them (the phrases would repeat it).
enum History {
    static let CONTEXT_LINES = 3, CONTEXT_MS: Int64 = 30_000, MAX_RESULTS = 50
    static let KINDS = ["user", "assistant"]
    /// detail, title — the text block shown under Clodex's answer (TextBlock): searched too, so «copy that prompt
    /// again» finds it; given whole with the matching line only.
    struct Line { let start: Int64; let source: String; let text: String; var detail = ""; var title = "" }
    static let BLOCK_MAX = 12_000
    /// The excerpts given at most this long, best first; the first always (owner 02.12.2026: one search of 41k
    /// characters was a third of Clodex's context until its summary, and every answer slower for it).
    static let OUT_MAX = 12_000
    struct Failure: Error, CustomStringConvertible { let description: String }

    static let TOOL: [String: Any] = [
        "type": "function", "name": "transcript_search",
        "description": "What was said before: the owner's requests and your answers in past conversations — excerpts with the lines around them and their times, best first. query — a few telling words; each is found inside longer words too, so give a stem for other forms; more different words found ranks higher. Nothing useful — fewer words or another spelling in the same period; an empty query with from_local/to_local gives everything in the period (both ends included). Read a match by the lines around it; name the date and time when it helps.",
        "parameters": ["type": "object", "additionalProperties": false, "properties": [
            "query": ["type": "string"],
            "from_local": ["type": "string", "description": "YYYY-MM-DD HH:MM by the Mac's clock, a date, or HH:MM today"],
            "to_local": ["type": "string", "description": "the same forms; the period's end"]]]]

    static func fold(_ text: String) -> String {
        var out = ""
        for ch in text.lowercased() {
            if ch.unicodeScalars.first.map({ $0.value < 0x0250 }) == true, let plain = String(ch).applyingTransform(.stripDiacritics, reverse: false) {
                out += plain
            } else { out.append(ch) }
        }
        return Words.fold(out)
    }

    static func words(_ query: String) -> [String] {
        var seen = Set<String>()
        return query.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    static func occurrences(_ text: String, _ word: String) -> Int { max(0, text.components(separatedBy: word).count - 1) }

    static func lines(since: Int64?, until: Int64?) -> [Line] {
        let a = since ?? Int64.min / 2, b = until ?? Int64.max / 2
        return Database.shared.query("SELECT at, kind, name, text, detail FROM dialog WHERE kind IN ('user', 'assistant') AND at >= ? AND at < ? ORDER BY at", [a, b])
            .map { Line(start: $0["at"] as? Int64 ?? 0, source: $0["kind"] as? String == "user" ? "owner" : "clodex", text: $0["text"] as? String ?? "",
                        detail: $0["kind"] as? String == "assistant" ? $0["detail"] as? String ?? "" : "", title: $0["name"] as? String ?? "") }
    }

    /// given — these lines instead of the dialog's (a check without the database).
    static func search(_ query: String, since: Int64?, until: Int64?, before: Int64?, given: [Line]? = nil) throws -> [String: Any] {
        let wanted = words(fold(query))
        if wanted.isEmpty && since == nil && until == nil { throw Failure(description: "give query words or a period from_local/to_local") }
        if let since, let until, since >= until { throw Failure(description: "from_local must be before to_local") }
        var until = until
        if let before { until = until.map { min($0, before) } ?? before }
        var days: [String: [Line]] = [:]
        for line in given ?? lines(since: since, until: until) { days[Times.local(line.start, "yyyy-MM-dd"), default: []].append(line) }
        typealias Group = (index: Int, rank: (Int, Int, Int64), first: Int, last: Int)
        var kept: [(String, [Line], Group)] = []
        func greater(_ a: (Int, Int, Int64), _ b: (Int, Int, Int64)) -> Bool { a > b }
        for name in days.keys.sorted() {
            let rows = days[name]!
            let counts = rows.map { line in wanted.map { occurrences(fold(line.detail.isEmpty ? line.text : line.text + "\n" + line.title + "\n" + line.detail), $0) } }
            var matches: [Group] = []
            for (index, line) in rows.enumerated() {
                if !wanted.isEmpty && !counts[index].contains(where: { $0 > 0 }) { continue }
                let nearby = (max(0, index - CONTEXT_LINES)..<min(rows.count, index + CONTEXT_LINES + 1)).filter { abs(rows[$0].start - line.start) <= CONTEXT_MS }
                let present = (0..<wanted.count).filter { w in nearby.contains { counts[$0][w] > 0 } }.count
                let total = nearby.reduce(0) { $0 + counts[$1].reduce(0, +) }
                matches.append((index, (present, total, line.start), nearby.first!, nearby.last!))
            }
            var group: Group?
            for match in matches {
                guard let prior = group else { group = match; continue }
                if match.first > prior.last {
                    kept.append((name, rows, prior)); group = match
                } else if rows[match.last].start - rows[prior.first].start <= 2 * CONTEXT_MS {
                    let best = greater(match.rank, prior.rank) ? match : prior
                    group = (best.index, best.rank, prior.first, max(prior.last, match.last))
                } else if match.index <= prior.last {
                    group = greater(match.rank, prior.rank) ? (match.index, match.rank, prior.first, prior.last) : prior
                } else {
                    kept.append((name, rows, prior)); group = (match.index, match.rank, prior.last + 1, match.last)
                }
            }
            if let group { kept.append((name, rows, group)) }
        }
        let found = kept.count
        kept.sort { greater($0.2.rank, $1.2.rank) }
        let all: [[String: Any]] = kept.prefix(MAX_RESULTS).map { name, rows, g in
            // one block given whole: the matching line's, else the first whose own words were asked for (02.12.2026:
            // «find that prompt» matched the owner's request beside it, the prompt came as a count of characters, and
            // Clodex said its text was not kept)
            let whole = rows[g.index].detail.isEmpty
                ? (g.first...g.last).first { i in !rows[i].detail.isEmpty && wanted.contains { occurrences(fold(rows[i].title + "\n" + rows[i].detail), $0) > 0 } }
                : g.index
            return ["day": name, "time": Times.local(rows[g.index].start, "HH:mm:ss"), "start_ms": rows[g.index].start,
             "lines": (g.first...g.last).map { i -> [String: Any] in
                 var line: [String: Any] = ["time": Times.local(rows[i].start, "HH:mm:ss"),
                                            "source": rows[i].source, "text": rows[i].text, "match": i == g.index]
                 if !rows[i].detail.isEmpty {
                     line["block"] = i == whole
                         ? ["title": rows[i].title, "text": String(rows[i].detail.prefix(BLOCK_MAX))] as [String: Any]
                         : ["title": rows[i].title, "chars": rows[i].detail.count] as [String: Any]
                 }
                 return line
             }]
        }
        var excerpts: [[String: Any]] = [], size = 0
        for excerpt in all {
            let chars = JSON.data(excerpt).count
            if !excerpts.isEmpty && size + chars > OUT_MAX { break }
            excerpts.append(excerpt); size += chars
        }
        var result: [String: Any] = ["found": found, "excerpts": excerpts]
        if found > excerpts.count {
            result["more"] = "\(found - excerpts.count) more not shown: add a word or narrow the period to see others"
        }
        return result
    }

    /// The model's call; `before` — the current request's time: it never finds itself.
    static func tool(_ args: [String: Any], before: Int64?) -> String {
        do {
            let result = try search(args["query"] as? String ?? "", since: Times.ms(args["from_local"]),
                                    until: Times.ms(args["to_local"], end: true), before: before)
            return String(decoding: JSON.data(result), as: UTF8.self)
        } catch {
            return "Error: \(error)"
        }
    }
}

/// Unix ms of a time argument: «YYYY-MM-DD HH:MM» by the Mac's clock, a date alone,
/// «HH:MM» (today), a «T», an offset or Z, unix seconds or ms; nil for nil or blank. end: the end of a period,
/// exclusive — a date alone up to its end, a time to the minute up to the minute's end.
enum Times {
    struct Bad: Error, CustomStringConvertible { let description: String }

    static func ms(_ value: Any?, end: Bool = false, now: Date = Date()) throws -> Int64? {
        switch value {
        case nil, is NSNull: return nil
        case let n as NSNumber where CFGetTypeID(n) != CFBooleanGetTypeID(): return epoch(n.doubleValue)
        case let s as String:
            let text = s.trimmingCharacters(in: .whitespaces)
            if text.isEmpty { return nil }
            if let n = Double(text) { return epoch(n) }
            var iso = text.replacingOccurrences(of: "T", with: " ").replacingOccurrences(of: "t", with: " ")
            if iso.hasSuffix("Z") || iso.hasSuffix("z") { iso = String(iso.dropLast()) + "+00:00" }
            let calendar = Calendar.current
            if let m = iso.range(of: "^(\\d{1,2}):(\\d{2})(?::(\\d{2}))?$", options: .regularExpression) {
                let parts = iso[m].split(separator: ":").map { Int($0) ?? 0 }
                var c = calendar.dateComponents([.year, .month, .day], from: now)
                c.hour = parts[0]; c.minute = parts[1]; c.second = parts.count > 2 ? parts[2] : 0
                guard let date = calendar.date(from: c) else { throw Bad(description: "time: «\(text)»") }
                let ms = Int64(date.timeIntervalSince1970 * 1000)
                return end && parts.count == 2 ? ms + 60_000 : ms
            }
            for (format, span) in [("yyyy-MM-dd HH:mm:ssXXXXX", 0), ("yyyy-MM-dd HH:mmXXXXX", 0), ("yyyy-MM-dd HH:mm:ss", 0),
                                   ("yyyy-MM-dd HH:mm", 60_000), ("yyyy-MM-dd", 86_400_000)] as [(String, Int64)] {
                let f = DateFormatter()
                f.locale = Locale(identifier: "en_US_POSIX")
                f.dateFormat = format
                if let date = f.date(from: iso) {
                    let ms = Int64(date.timeIntervalSince1970 * 1000)
                    if end && span == 86_400_000 {
                        return Int64((calendar.date(byAdding: .day, value: 1, to: date) ?? date).timeIntervalSince1970 * 1000)
                    }
                    return end ? ms + span : ms
                }
            }
            throw Bad(description: "time «\(text)»: give «YYYY-MM-DD HH:MM»")
        default:
            throw Bad(description: "time: «\(value!)»")
        }
    }

    private static func epoch(_ n: Double) -> Int64 { n > 1e11 ? Int64(n) : Int64(n * 1000) }

    static func local(_ ms: Int64, _ format: String = "yyyy-MM-dd HH:mm") -> String {
        let f = DateFormatter()
        f.dateFormat = format
        return f.string(from: Date(timeIntervalSince1970: Double(ms) / 1000))
    }
}

/// Deleting by voice takes two requests: the first call only
/// asks and is remembered with its request's time (the table confirmations); a call with confirmed deletes the same
/// things only in a later request — the owner's yes in his next phrase.
enum DeleteGate {
    static let NOTE = "Nothing is deleted yet. Tell the user what will be deleted and ask them to confirm. Call again with the same arguments and confirmed true only after a clear yes in their next phrase."

    /// the time of the current turn's request: the last line the owner sent
    static var requestAt: Int64 {
        Database.shared.query("SELECT MAX(at) AS at FROM dialog WHERE kind = 'user'").first?["at"] as? Int64 ?? 0
    }

    static func allow(_ tool: String, _ ids: [String], confirmed: Bool) -> Bool {
        let key = String(decoding: JSON.data(ids.sorted(), options: []), as: UTF8.self)
        let db = Database.shared
        let now = requestAt
        let row = db.query("SELECT ids, asked_at FROM confirmations WHERE tool = ?", [tool]).first
        if confirmed, let row, row["ids"] as? String == key, (row["asked_at"] as? Int64 ?? .max) < now {
            db.run("DELETE FROM confirmations WHERE tool = ?", [tool])
            return true
        }
        db.run("INSERT INTO confirmations (tool, ids, asked_at) VALUES (?, ?, ?) ON CONFLICT(tool) DO UPDATE SET ids = excluded.ids, asked_at = excluded.asked_at",
               [tool, key, now])
        return false
    }

    static func needsConfirmation(_ wouldDelete: Any) -> [String: Any] {
        ["deleted": false, "needs_confirmation": true, "would_delete": wouldDelete, "note": NOTE]
    }
}

/// The tool transcript_delete: what was heard and said in a period leaves database.db, after the owner's yes
/// (DeleteGate). The bubble's last lines and the model's context are not touched.
enum TranscriptDelete {
    static let TOOL: [String: Any] = [
        "type": "function", "name": "transcript_delete",
        "description": "Delete what was said in a period from the kept history (what transcript_search finds): from_local and to_local as in transcript_search, both needed. The first call only says how much would go; call again with confirmed true only after the user's clear yes in their next phrase.",
        "parameters": ["type": "object", "additionalProperties": false, "required": ["from_local", "to_local"], "properties": [
            "from_local": ["type": "string"], "to_local": ["type": "string"], "confirmed": ["type": "boolean"]]]]

    static func tool(_ args: [String: Any]) -> String {
        do {
            guard let since = try Times.ms(args["from_local"]), let until = try Times.ms(args["to_local"], end: true) else {
                return "Error: give both from_local and to_local"
            }
            guard since < until else { return "Error: from_local must be before to_local" }
            let db = Database.shared
            let lines = db.query("SELECT COUNT(*) AS n FROM dialog WHERE at >= ? AND at < ?", [since, until]).first?["n"] as? Int64 ?? 0
            let phrases = db.query("SELECT COUNT(*) AS n FROM phrases WHERE at >= ? AND at < ?", [since, until]).first?["n"] as? Int64 ?? 0
            let period = ["from": Times.local(since, "yyyy-MM-dd HH:mm:ss"), "to": Times.local(until, "yyyy-MM-dd HH:mm:ss")]
            var result: [String: Any]
            if lines + phrases == 0 {
                result = ["deleted": false, "note": "Nothing was kept in that period.", "period": period]
            } else if DeleteGate.allow("transcript_delete", ["\(since)", "\(until)"], confirmed: args["confirmed"] as? Bool == true) {
                db.run("DELETE FROM dialog WHERE at >= ? AND at < ?", [since, until])
                DispatchQueue.main.async { DialogFeed.shared.reload() }
                db.run("DELETE FROM phrases WHERE at >= ? AND at < ?", [since, until])
                Log.info("transcript", "deleted", ["lines": lines, "phrases": phrases])
                result = ["deleted": true, "lines": lines, "phrases": phrases, "period": period]
            } else {
                result = DeleteGate.needsConfirmation(["lines": lines, "phrases": phrases, "period": period])
            }
            return String(decoding: JSON.data(result), as: UTF8.self)
        } catch {
            return "Error: \(error)"
        }
    }
}
