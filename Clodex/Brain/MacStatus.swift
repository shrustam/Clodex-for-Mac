import CoreWLAN
import Foundation

/// The tool mac_status (owner 30.11.2026: «something like htop: the load of the disks, Wi-Fi, the processor, the
/// memory, by process»): what the Mac's resources do now, read only — macOS's own read commands (top, vm stats,
/// iostat, netstat, df, pmset) and CoreWLAN for Wi-Fi; nothing is stopped or changed.
enum MacStatus {
    static let SECTIONS = ["cpu", "memory", "disk", "network", "power"]
    static let TOOL: [String: Any] = [
        "type": "function", "name": "mac_status",
        "description": "What this Mac's resources do now, like htop, read only: cpu — the load and the processes using the processor most; memory — used, compressed, swap, pressure and the processes holding the most; disk — free space and reads and writes per second; network — traffic per second and Wi-Fi (network, signal, noise, rate, channel); power — battery and heat warnings. Without sections — all of them. It stops and changes nothing.",
        "parameters": ["type": "object", "additionalProperties": false, "properties": [
            "sections": ["type": "array", "items": ["type": "string", "enum": SECTIONS], "description": "Which parts; empty — all."],
            "processes": ["type": "integer", "description": "How many processes in each list, at most 25 (default 10)."]]]]

    static let TOP_MAX = 25

    static func tool(_ args: [String: Any]) -> String {
        let asked = (args["sections"] as? [String] ?? []).filter(SECTIONS.contains)
        let sections = asked.isEmpty ? SECTIONS : asked
        let n = min(TOP_MAX, max(1, (args["processes"] as? Int) ?? (args["processes"] as? Double).map { Int($0) } ?? 10))
        // the samples that take a second run side by side
        var parts: [String: String] = [:]
        let lock = NSLock()
        let jobs: [(String, () -> String)] = [
            ("cpu", { cpu(n) }), ("memory", { memory(n) }), ("disk", { disk() }), ("network", { network() }), ("power", { power() }),
        ].filter { sections.contains($0.0) }
        DispatchQueue.concurrentPerform(iterations: jobs.count) { i in
            let text = jobs[i].1()
            lock.withLock { parts[jobs[i].0] = text }
        }
        return "This Mac now (\(Times.local(Int64(Date().timeIntervalSince1970 * 1000), "HH:mm:ss"))):\n\n"
            + sections.compactMap { parts[$0] }.joined(separator: "\n\n")
    }

    private static func run(_ tool: String, _ args: [String], timeout: Double = 10) -> String {
        let (code, text) = CodeHistory.run(tool, args, env: ["LC_ALL": "en_US.UTF-8"], timeout: timeout)
        return code == 0 ? text : ""
    }

    /// top's second sample (the first gives no rates): its head lines and the process rows.
    private static func top(_ order: String, _ n: Int, samples: Int) -> (head: [String], rows: [String]) {
        let text = run("/usr/bin/top", ["-l", "\(samples)", "-s", "1", "-o", order, "-n", "\(n)", "-stats", "pid,command,cpu,mem,threads"], timeout: 15)
        let blocks = text.components(separatedBy: "Processes:")
        guard let last = blocks.last, blocks.count > 1 else { return ([], []) }
        let lines = ("Processes:" + last).split(separator: "\n").map(String.init)
        guard let header = lines.firstIndex(where: { $0.hasPrefix("PID") }) else { return (lines, []) }
        return (Array(lines[..<header]), Array(lines[header...].prefix(n + 1)))
    }

    static func cpu(_ n: Int) -> String {
        let (head, rows) = top("cpu", n, samples: 2)
        let keep = head.filter { $0.hasPrefix("Load Avg") || $0.hasPrefix("CPU usage") || $0.hasPrefix("Processes") }
        let cores = ProcessInfo.processInfo.activeProcessorCount
        return "CPU (\(cores) cores; a process's % is of one core):\n" + (keep + rows).joined(separator: "\n")
    }

    static func memory(_ n: Int) -> String {
        let (head, rows) = top("mem", n, samples: 1)
        let total = ProcessInfo.processInfo.physicalMemory / 1_073_741_824
        var out = "Memory (\(total) GB):\n" + head.filter { $0.hasPrefix("PhysMem") || $0.hasPrefix("VM") }.joined(separator: "\n")
        let swap = run("/usr/sbin/sysctl", ["-n", "vm.swapusage"]).trimmingCharacters(in: .whitespacesAndNewlines)
        if !swap.isEmpty { out += "\nSwap: " + swap }
        if let pressure = run("/usr/bin/memory_pressure", ["-Q"]).split(separator: "\n").last(where: { $0.contains("free percentage") }) {
            out += "\n" + pressure
        }
        return out + "\n" + rows.joined(separator: "\n")
    }

    static func disk() -> String {
        var out = "Disks:\n"
        for (name, path) in [("System", "/"), ("Data", "/System/Volumes/Data")] {
            if let v = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]),
               let total = v.volumeTotalCapacity, let free = v.volumeAvailableCapacityForImportantUsage {
                out += "\(name) (\(path)): \(gb(Int64(total))) total, \(gb(free)) free\n"
            }
        }
        // iostat's second line: the rates over the last second, per disk (KB per transfer, transfers/s, MB/s)
        let io = run("/usr/sbin/iostat", ["-d", "-w", "1", "-c", "2"], timeout: 8).split(separator: "\n").map(String.init)
        if io.count >= 3 {
            let disks = io[0].split(separator: " ").map(String.init)
            let values = io.last!.split(separator: " ").compactMap { Double($0) }
            for (i, d) in disks.enumerated() where values.count >= (i + 1) * 3 {
                out += "\(d): \(values[i * 3 + 1]) transfers/s, \(values[i * 3 + 2]) MB/s (reads and writes)\n"
            }
        }
        return out.trimmingCharacters(in: .newlines)
    }

    /// The bytes in and out of each active interface, sampled a second apart.
    private static func bytes() -> [String: (Int64, Int64)] {
        var out: [String: (Int64, Int64)] = [:]
        for line in run("/usr/sbin/netstat", ["-ibn"]).split(separator: "\n").dropFirst() {
            let f = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            // Name Mtu Network [Address] Ipkts Ierrs Ibytes Opkts Oerrs Obytes Coll: a link row per interface
            guard f.count >= 10, f[2].hasPrefix("<Link"), out[f[0]] == nil else { continue }
            let ib = Int64(f[f.count - 5]) ?? 0, ob = Int64(f[f.count - 2]) ?? 0
            if ib > 0 || ob > 0 { out[f[0]] = (ib, ob) }
        }
        return out
    }

    static func network() -> String {
        let a = bytes()
        Thread.sleep(forTimeInterval: 1)
        let b = bytes()
        var out = "Network (the last second):\n"
        for (name, now) in b.sorted(by: { $0.key < $1.key }) {
            guard let was = a[name] else { continue }
            let inRate = now.0 - was.0, outRate = now.1 - was.1
            if inRate > 0 || outRate > 0 { out += "\(name): in \(rate(inRate)), out \(rate(outRate))\n" }
        }
        if let wifi = CWWiFiClient.shared().interface(), wifi.powerOn() {
            let channel = wifi.wlanChannel().map { "\($0.channelNumber) (\(band($0.channelBand)))" } ?? "?"
            out += "Wi-Fi \(wifi.interfaceName ?? ""): network \(wifi.ssid() ?? "(its name hidden: Location Services)"), signal \(wifi.rssiValue()) dBm, noise \(wifi.noiseMeasurement()) dBm, rate \(Int(wifi.transmitRate())) Mbit/s, channel \(channel)"
            out += wifi.rssiValue() < -70 ? " — a weak signal" : ""
        } else {
            out += "Wi-Fi: off"
        }
        return out
    }

    static func power() -> String {
        let batt = run("/usr/bin/pmset", ["-g", "batt"]).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let therm = run("/usr/bin/pmset", ["-g", "therm"]).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let state: String
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: state = "normal"
        case .fair: state = "warm"
        case .serious: state = "hot: macOS slows the processor"
        case .critical: state = "critical"
        @unknown default: state = "unknown"
        }
        return "Power:\n" + batt.joined(separator: "\n") + "\nHeat: \(state)" + (therm.isEmpty ? "" : "\n" + therm.joined(separator: "\n"))
    }

    private static func gb(_ bytes: Int64) -> String { String(format: "%.0f GB", Double(bytes) / 1e9) }
    private static func rate(_ bytes: Int64) -> String {
        bytes > 1_000_000 ? String(format: "%.1f MB/s", Double(bytes) / 1e6) : String(format: "%.0f KB/s", Double(bytes) / 1e3)
    }
    private static func band(_ b: CWChannelBand) -> String {
        switch b { case .band2GHz: return "2.4 GHz"; case .band5GHz: return "5 GHz"; case .band6GHz: return "6 GHz"; default: return "?" }
    }
}
