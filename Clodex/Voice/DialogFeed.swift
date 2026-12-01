import AppKit
import Combine
import QuartzCore
import SwiftUI

/// The dialog's lines from the database (owner 28.11.2026: the whole history, scrolled back): the last PAGE at first,
/// an earlier PAGE each time the top is reached; new lines are added as they are written. Owner 30.11.2026: fewer lines
/// shown, the dialog was slow — the panel measures the whole list (its height), so every line is laid out and drawn
/// with its glass however lazy the stack: PAGE is 50 (200 before; «30 is too few, at least 50 and paging»), and the
/// lines go back to the last PAGE (trim) each time the dialog is hidden or shown, and every TRIM_S while the pointer is
/// not on it.
final class DialogFeed: ObservableObject {
    static let shared = DialogFeed()
    static let PAGE = 50
    static let TRIM_S = 60.0
    /// The pointer on the dialog (FloatingUI.dialogHover): reading, the lines scrolled back stay.
    var reading = false
    private var trimmer: Timer?
    /// session — the agent session the line is about (SessionLink), nil for none.
    /// title — the text block's (TextBlock), on Clodex's lines with a detail.
    struct Line: Identifiable, Equatable { let id: Int64; let who: Message.Who; let text: String; var session: String? = nil; var detail = ""; var title = "" }
    @Published private(set) var lines: [Line] = []
    /// A shown line by its id (the question with answers to click, mostly the last one).
    func line(_ id: Int64) -> Line? { id > 0 ? lines.last { $0.id == id } : nil }
    /// Whether earlier lines are in the database.
    @Published private(set) var more = false
    /// The lines opened by a click (a tool line's detail, a text block). Kept here, not in the line's view: the dialog's
    /// views go each time it hides, and the lazy list drops a line scrolled out of view (owner 30.11.2026: «the blocks
    /// often open wrongly» — a block opened closed again by itself at the next show).
    @Published private(set) var opened: Set<Int64> = []
    /// The line last opened or closed, and when: the size change that follows keeps it in place (HistoryView).
    private(set) var toggled: (id: Int64, at: Date) = (0, .distantPast)

    /// Opens or closes a line; true — opened.
    @discardableResult
    func toggle(_ id: Int64) -> Bool {
        toggled = (id, Date())
        if opened.remove(id) != nil { return false }
        opened.insert(id)
        return true
    }

    private init() {
        reload()
        trimmer = Timer.scheduledTimer(withTimeInterval: Self.TRIM_S, repeats: true) { [weak self] _ in
            guard let self, !self.reading else { return }
            self.trim()
        }
    }

    private static func rows(_ sql: String, _ args: [Any?]) -> [Line] {
        Database.shared.query(sql, args).compactMap { row in
            guard let id = row["id"] as? Int64, let text = row["text"] as? String else { return nil }
            let kind = row["kind"] as? String
            return Line(id: id, who: kind == "user" ? .me : kind == "assistant" ? .clodex : .tool, text: text,
                        session: SessionLink.valid(row["session"] as? String), detail: row["detail"] as? String ?? "",
                        title: row["name"] as? String ?? "")
        }
    }

    /// The last page again (after a start or a deletion).
    func reload() {
        let page = Self.rows("SELECT id, kind, name, text, session, detail FROM dialog ORDER BY id DESC LIMIT ?", [Int64(Self.PAGE)])
        lines = page.reversed()
        more = page.count == Self.PAGE
    }

    /// The lines written since the newest shown.
    func refresh() {
        let new = Self.rows("SELECT id, kind, name, text, session, detail FROM dialog WHERE id > ? ORDER BY id", [lines.last?.id ?? 0])
        if !new.isEmpty { lines += new }
    }

    /// Only the last PAGE lines, the earlier ones left to scrolling back.
    func trim() {
        guard lines.count > Self.PAGE else { return }
        lines.removeFirst(lines.count - Self.PAGE)
        more = true
    }

    private var paging = false

    /// The earlier page on the next turn of the run loop; one at a time. Owner 30.11.2026: paging back was slow — a
    /// page takes about 1 ms to read and 30–65 ms to lay out (`--stack-bench`); the 0.4 s held for the spinner was
    /// the slowness, so none is held now.
    func loadEarlierSoon() {
        guard more, !paging else { return }
        paging = true
        DispatchQueue.main.async { [self] in
            paging = false
            loadEarlier()
        }
    }

    func loadEarlier() {
        guard more, let first = lines.first?.id else { return }
        let page = Self.rows("SELECT id, kind, name, text, session, detail FROM dialog WHERE id < ? ORDER BY id DESC LIMIT ?", [first, Int64(Self.PAGE)])
        more = page.count == Self.PAGE
        if !page.isEmpty { lines.insert(contentsOf: page.reversed(), at: 0) }
    }
}


/// The agent session a dialog's line is about (owner 29.11.2026: «messages come from sessions; a button that takes me to
/// that session»): a Claude Desktop chat by its id (local_…), opened with Claude Desktop's claude:// link, or a Codex
/// thread by its id, opened in the Codex app. Only these two forms are kept and opened.
enum SessionLink {
    static func claude(_ id: String) -> Bool { id.range(of: #"^local_[A-Za-z0-9-]{1,64}$"#, options: .regularExpression) != nil }
    static func codex(_ id: String) -> Bool {
        id.range(of: "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$", options: .regularExpression) != nil
    }
    /// The id when it is a Claude chat's or a Codex thread's, else nil (empty, a test session, anything else).
    static func valid(_ id: String?) -> String? {
        guard let id, claude(id) || codex(id) else { return nil }
        return id
    }

    /// The owner's click: the chat or the thread is brought up.
    static func open(_ id: String) {
        if claude(id), let url = URL(string: "claude://code/continue?session=" + id) { NSWorkspace.shared.open(url) }
        else if codex(id) { CodexApp.show(id) }
        else { return }
        Log.info("dialog", "session opened", ["agent": claude(id) ? "claude" : "codex"])
    }

    /// Checks (--session-link-test): the ids kept and refused, and a dialog line keeping its session in the database.
    static func selfTest() -> [String] {
        var failed: [String] = []
        let cases: [(String?, Bool)] = [
            ("local_0a1b2c3d-4e5f-6789-abcd-ef0123456789", true), ("019a3f2e-7c1d-7b2a-9e4f-0123456789ab", true),
            (nil, false), ("", false), ("test", false), ("local_", false), ("local_a b", false), ("local_x;rm", false),
            ("019A3F2E-7C1D-7B2A-9E4F-0123456789AB", false), ("019a3f2e-7c1d-7b2a-9e4f-0123456789ab/../x", false),
            ("https://example.com", false), ("claude://code/continue?session=local_x", false),
        ]
        for (id, ok) in cases where (valid(id) != nil) != ok { failed.append("valid(\(id ?? "nil")) should be \(ok)") }
        // the table keeps it: a line written with a session reads back with it, one without reads back nil
        let db = Database.shared, mark = "session-link-test \(UUID().uuidString)", id = "local_selftest-0001"
        Transcript.line("tool", mark, session: id)
        Transcript.line("tool", mark)
        let rows = db.query("SELECT session FROM dialog WHERE text = ? ORDER BY id", [mark]).map { $0["session"] as? String ?? "?" }
        if rows != [id, ""] { failed.append("dialog rows' sessions: \(rows)") }
        db.run("DELETE FROM dialog WHERE text = ?", [mark])
        // the history file's messages: one kept before the session existed still decodes
        let old = #"[{"id":"6B1D3C2A-1111-2222-3333-444455556666","who":"clodex","text":"hi"}]"#
        let decoded = try? JSONDecoder().decode([Message].self, from: Data(old.utf8))
        if decoded?.first?.session != nil || decoded?.first?.text != "hi" { failed.append("an old history message did not decode") }
        let new = Message(who: .tool, text: "x", session: id)
        if let data = try? JSONEncoder().encode([new]), (try? JSONDecoder().decode([Message].self, from: data))?.first?.session != id {
            failed.append("a message's session did not survive the history file")
        }
        return failed
    }
}

/// Web addresses in the dialog and the bubble are links: a click opens them in the browser (owner 29.11.2026: «are
/// the links clickable?» — they were plain text). Found once per text and kept.
enum Linked {
    private static var made: [String: AttributedString] = [:]
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// A local address written without its scheme (29.11.2026: «localhost:8767/some-page» showed as plain text).
    private static let local = try? NSRegularExpression(pattern: #"\b(?:https?://)?(?:localhost|127\.0\.0\.1)(?::\d{2,5})?(?:/[^\s«»"'<>]*)?"#)

    /// The links in a text: what the detector finds as http(s), and local addresses.
    static func links(_ s: String) -> [(range: Range<String.Index>, url: URL)] {
        let all = NSRange(location: 0, length: (s as NSString).length)
        var found: [(Range<String.Index>, URL)] = []
        for m in detector?.matches(in: s, range: all) ?? [] {
            guard let url = m.url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let r = Range(m.range, in: s) else { continue }
            found.append((r, url))
        }
        for m in local?.matches(in: s, range: all) ?? [] {
            guard var r = Range(m.range, in: s), !found.contains(where: { $0.0.overlaps(r) }) else { continue }
            while r.upperBound > r.lowerBound, ".,;:!?)".contains(s[s.index(before: r.upperBound)]) { r = r.lowerBound..<s.index(before: r.upperBound) }
            let text = String(s[r])
            guard let url = URL(string: text.hasPrefix("http") ? text : "http://" + text) else { continue }
            found.append((r, url))
        }
        return found
    }

    /// A markdown link «[label](url)»: the built-in web search cites its pages so (01.12.2026: «([python.org](https://www.python.org/?…utm_source=openai))»
    /// showed raw in the dialog).
    private static let markdown = try? NSRegularExpression(pattern: #"\[([^\]\n]+)\]\((https?://[^)\s]+)\)"#)

    /// The text as shown: each markdown link replaced by its label, which keeps the link.
    static func shown(_ s: String) -> (text: String, labels: [(range: Range<String.Index>, url: URL)]) {
        let ns = s as NSString
        let matches = markdown?.matches(in: s, range: NSRange(location: 0, length: ns.length)) ?? []
        guard !matches.isEmpty else { return (s, []) }
        var out = ""
        var spans: [(lo: Int, hi: Int, url: URL)] = []   // in the output's UTF-16
        var at = 0
        for m in matches {
            out += ns.substring(with: NSRange(location: at, length: m.range.location - at))
            let label = ns.substring(with: m.range(at: 1)), target = ns.substring(with: m.range(at: 2))
            at = NSMaxRange(m.range)
            guard let url = URL(string: target) else { out += ns.substring(with: m.range); continue }
            let lo = (out as NSString).length
            out += label
            spans.append((lo, lo + (label as NSString).length, clean(url)))
        }
        out += ns.substring(from: at)
        let labels = spans.compactMap { span -> (range: Range<String.Index>, url: URL)? in
            Range(NSRange(location: span.lo, length: span.hi - span.lo), in: out).map { ($0, span.url) }
        }
        return (out, labels)
    }

    /// A link without its tracking parameters (utm_…), which the web search adds.
    static func clean(_ url: URL) -> URL {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false), let items = parts.queryItems else { return url }
        let kept = items.filter { !$0.name.lowercased().hasPrefix("utm_") }
        guard kept.count != items.count else { return url }
        parts.queryItems = kept.isEmpty ? nil : kept
        return parts.url ?? url
    }

    static func text(_ s: String) -> AttributedString {
        if let done = made[s] { return done }
        let (plain, labels) = Self.shown(s)
        var out = AttributedString(plain)
        let bare = links(plain).filter { link in !labels.contains { $0.range.overlaps(link.range) } }
        for (r, url) in labels + bare {
            guard let a = Range(r, in: out) else { continue }
            out[a].link = url
            out[a].underlineStyle = .single
        }
        if made.count > 500 { made.removeAll() }
        made[s] = out
        return out
    }

    /// The text to say: its links left out, they are shown, not read (owner 29.11.2026: «a link read aloud is pointless»);
    /// a markdown link's label stays: it names the source.
    static func spoken(_ s: String) -> String {
        let (plain, labels) = Self.shown(s)
        var out = plain
        let bare = links(plain).filter { link in !labels.contains { $0.range.overlaps(link.range) } }
        for (r, _) in bare.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) { out.removeSubrange(r) }
        guard out.count != s.count else { return s }
        return out.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+([.,;:!?)])"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"\(\s*\)"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
