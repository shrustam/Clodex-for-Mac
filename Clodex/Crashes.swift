import AppKit
import Foundation

/// Clodex must not die silently (owner 28.11.2026: «the program must not crash under any circumstances; better it
/// writes a message»). What can be kept alive is: AppKit's exceptions in event handling are logged and the app goes on
/// (NSApplicationCrashOnExceptions off). What cannot — an Objective-C exception elsewhere, a Swift runtime error, a
/// signal — writes its cause into the log and a marker file before the app ends; the next launch tells the owner in
/// the conversation and offers to hand the fix to their agent (Brain.problem), with the top of macOS's crash report.
enum Crashes {
    static var marker: URL { Paths.root.appendingPathComponent("last-crash.txt") }
    static let SEEN_KEY = "crash_report_seen_at"
    static let SIGNALS: [Int32] = [SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGABRT, SIGFPE]

    static func install() {
        UserDefaults.standard.set(false, forKey: "NSApplicationCrashOnExceptions")
        NSSetUncaughtExceptionHandler { exception in
            let stack = exception.callStackSymbols.prefix(12).joined(separator: "\n")
            let text = "exception \(exception.name.rawValue): \(exception.reason ?? "")\n\(stack)\n"
            AppLog.write("E crash: uncaught exception name=\(exception.name.rawValue) reason=\(exception.reason ?? "")")
            try? text.write(to: Crashes.marker, atomically: true, encoding: .utf8)
        }
        crashFD = open(marker.path + ".signal", O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        for s in SIGNALS {
            signal(s) { sig in
                // only async-signal-safe calls here: the signal's number into the opened file, then the default end
                if crashFD >= 0 {
                    var digits: (UInt8, UInt8, UInt8) = (UInt8(ascii: "0") + UInt8(sig / 10 % 10), UInt8(ascii: "0") + UInt8(sig % 10), 10)
                    _ = withUnsafeBytes(of: &digits) { write(crashFD, $0.baseAddress, 3) }
                }
                signal(sig, SIG_DFL)
                raise(sig)
            }
        }
    }

    /// At launch, after install(): the previous run's end, if it crashed — told once.
    static func reportPrevious() {
        var cause = (try? String(contentsOf: marker, encoding: .utf8)) ?? ""
        if let raw = try? String(contentsOf: URL(fileURLWithPath: marker.path + ".signal.prev"), encoding: .utf8),
           let n = Int32(raw.trimmingCharacters(in: .whitespacesAndNewlines)), n > 0 {
            cause += (cause.isEmpty ? "" : "\n") + "signal \(n) (\(String(cString: strsignal(n))))"
        }
        try? FileManager.default.removeItem(at: marker)
        try? FileManager.default.removeItem(atPath: marker.path + ".signal.prev")
        let report = newestReport()
        guard !cause.isEmpty || report != nil else { return }
        var text = cause.split(separator: "\n").prefix(3).joined(separator: "; ")
        if let report { text += (text.isEmpty ? "" : "; ") + report }
        AppLog.write("W crash: the previous run crashed cause=\(text.prefix(600))")
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            Conversation.shared.note("⚠︎ Clodex stopped unexpectedly last time: \(text.prefix(200))")
            Brain.shared.problem("crash", "Clodex itself crashed in its previous run: \(text.prefix(1500))")
        }
    }

    /// The signal file of the run before: this run's install() truncates the file, so it is moved aside first.
    static func keepPreviousSignal() {
        let path = marker.path + ".signal"
        try? FileManager.default.removeItem(atPath: path + ".prev")
        if let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int, size > 0 {
            try? FileManager.default.moveItem(atPath: path, toPath: path + ".prev")
        }
    }

    /// macOS's newest crash report of Clodex not told yet: its exception and the top frames of Clodex's own code.
    /// The first launch with this only remembers the time (older reports are not news).
    private static func newestReport() -> String? {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports")
        let seen = UserDefaults.standard.double(forKey: SEEN_KEY)
        let now = Date().timeIntervalSince1970
        UserDefaults.standard.set(now, forKey: SEEN_KEY)
        guard seen > 0, let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return nil }
        let reports = files.filter { $0.lastPathComponent.hasPrefix("Clodex-") && $0.pathExtension == "ips" }
            .compactMap { url -> (URL, Double)? in
                guard let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return nil }
                return (url, date.timeIntervalSince1970)
            }
            .filter { $0.1 > seen }
            .sorted { $0.1 > $1.1 }
        // the app's own crashes only: a copy started from a shell (a command line run, its parent not launchd) is not
        // the running Clodex (29.11.2026: such a copy's crash was told to the owner as Clodex's)
        let found = reports.lazy.compactMap { (url, _) -> (URL, [String: Any]?)? in
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            let parts = text.split(separator: "\n", maxSplits: 1).map(String.init)
            let body = parts.count == 2 ? try? JSONSerialization.jsonObject(with: Data(parts[1].utf8)) as? [String: Any] : nil
            if let parent = body?["parentProc"] as? String, parent != "launchd" { return nil }
            return (url, body)
        }.first
        guard let (url, parsed) = found else { return nil }
        guard let body = parsed else { return url.lastPathComponent }
        let exception = body["exception"] as? [String: Any]
        let images = body["usedImages"] as? [[String: Any]] ?? []
        let threads = body["threads"] as? [[String: Any]] ?? []
        let faulting = body["faultingThread"] as? Int ?? 0
        let frames = body["lastExceptionBacktrace"] as? [[String: Any]]
            ?? (threads.indices.contains(faulting) ? threads[faulting]["frames"] as? [[String: Any]] : nil) ?? []
        let names = frames.prefix(25).compactMap { frame -> String? in
            guard let symbol = frame["symbol"] as? String else { return nil }
            let image = (frame["imageIndex"] as? Int).flatMap { images.indices.contains($0) ? images[$0]["name"] as? String : nil } ?? ""
            return image == "Clodex" || image.isEmpty ? symbol : nil
        }
        let kind = [exception?["type"] as? String, exception?["signal"] as? String].compactMap { $0 }.joined(separator: " ")
        return "\(url.lastPathComponent): \(kind)" + (names.isEmpty ? "" : " in " + names.prefix(4).joined(separator: " ← "))
    }
}

/// The signal file's descriptor, opened before any crash (a signal handler may not open files).
nonisolated(unsafe) var crashFD: Int32 = -1
