import AppKit
import CoreGraphics

/// `Clodex --ui-check`: the running Clodex's floating windows against its journal (02.12.2026: the journal said the
/// bubble and the dialog were shown while neither was on the screen, for minutes after a restart). The button must be
/// on screen; when the journal's last word on the bubble or the dialog is that it shows, the panel that holds them must
/// be on screen too, with a frame and some opacity — on the window server's word, not the app's.
enum UiCheck {
    struct Window { let number: Int; let on: Bool; let alpha: Double; let frame: CGRect }

    /// Clodex's floating windows (the level the panels float at) as the window server has them.
    static func windows(owner pid: pid_t? = nil) -> [Window] {
        let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { w in
            guard (w[kCGWindowOwnerName as String] as? String) == "Clodex",
                  (w[kCGWindowLayer as String] as? Int) == Int(CGWindowLevelForKey(.floatingWindow)),
                  let b = w[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: b as CFDictionary) else { return nil }
            if let pid, (w[kCGWindowOwnerPID as String] as? Int).map(pid_t.init) != pid { return nil }
            return Window(number: w[kCGWindowNumber as String] as? Int ?? 0, on: (w[kCGWindowIsOnscreen as String] as? Bool) == true,
                          alpha: w[kCGWindowAlpha as String] as? Double ?? 1, frame: rect)
        }
    }

    /// The journal's last «shown why=…» of the bubble and of the dialog: nil when it says hidden.
    static func lastShown(_ journal: String) -> (bubble: String?, dialog: String?) {
        var bubble: String?, dialog: String?
        var seenBubble = false, seenDialog = false
        for line in journal.split(separator: "\n").reversed() {
            if !seenBubble, let r = line.range(of: " bubble: shown why=") {
                seenBubble = true
                let why = String(line[r.upperBound...])
                bubble = why.hasPrefix("hidden") ? nil : why
            }
            if !seenDialog, let r = line.range(of: " dialog: shown why=") {
                seenDialog = true
                let why = String(line[r.upperBound...])
                // shrunk to its last question with answers: the panel shows that question
                dialog = why.hasPrefix("hidden") ? nil : why
            }
            if line.contains("launched, open window") || (seenBubble && seenDialog) { break }
        }
        return (bubble, dialog)
    }

    /// What is wrong on the screen now; empty when it matches the journal.
    static func problems(windows: [Window], shown: (bubble: String?, dialog: String?)) -> [String] {
        var out: [String] = []
        let button = windows.first { abs($0.frame.width - $0.frame.height) < 1 && $0.frame.width >= 40 && $0.frame.width <= 140 && $0.on }
        if button == nil { out.append("the button is not on screen") }
        if shown.bubble != nil || shown.dialog != nil {
            let what = [shown.bubble.map { "the bubble (\($0))" }, shown.dialog.map { "the dialog (\($0))" }].compactMap { $0 }.joined(separator: " and ")
            let panel = windows.first { $0.on && $0.alpha > 0.05 && $0.frame.width >= 140 && $0.frame.height >= 20 }
            if panel == nil { out.append("the journal says \(what) shows, but no panel of Clodex is on screen") }
        }
        return out
    }

    static func run(journal path: URL) -> [String] {
        let journal = (try? String(contentsOf: path, encoding: .utf8)).map { String($0.suffix(200_000)) } ?? ""
        let pid = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .first { $0.processIdentifier != getpid() }?.processIdentifier
        guard let pid else { return ["Clodex is not running"] }
        return problems(windows: windows(owner: pid), shown: lastShown(journal))
    }

    /// The parts that need no screen (run by --ui-check too).
    static func selfTest() -> [String] {
        var failed: [String] = []
        func expect(_ ok: Bool, _ what: String) { if !ok { failed.append("ui: " + what) } }
        let j = """
        2026-12-01T21:12:52Z launched, open window: false
        2026-12-01T21:13:13Z I bubble: shown why=talk
        2026-12-01T21:13:14Z I dialog: shown why=hover
        """
        let s = lastShown(j)
        expect(s.bubble == "talk" && s.dialog == "hover", "the journal's last shows read")
        expect(lastShown(j + "\n2026-12-01T21:13:20Z I bubble: shown why=hidden").bubble == nil, "a later hide read")
        expect(lastShown("x I dialog: shown why=hover\nx launched, open window: false\n").dialog == nil, "nothing from before the launch")
        let button = Window(number: 1, on: true, alpha: 1, frame: CGRect(x: 9, y: 1031, width: 80, height: 80))
        let off = Window(number: 2, on: false, alpha: 1, frame: CGRect(x: 17, y: 503, width: 441, height: 528))
        let on = Window(number: 2, on: true, alpha: 1, frame: CGRect(x: 17, y: 503, width: 441, height: 528))
        expect(problems(windows: [button, off], shown: (nil, nil)).isEmpty, "nothing shown, nothing wrong")
        expect(problems(windows: [button, off], shown: ("talk", nil)).count == 1, "the bubble said shown and off screen is caught")
        expect(problems(windows: [button, on], shown: ("talk", "hover")).isEmpty, "shown and on screen passes")
        expect(problems(windows: [off], shown: (nil, nil)) == ["the button is not on screen"], "a missing button is caught")
        expect(problems(windows: [button, Window(number: 3, on: true, alpha: 0, frame: on.frame)], shown: (nil, "hover")).count == 1,
               "a panel faded out is not shown")
        return failed
    }
}
