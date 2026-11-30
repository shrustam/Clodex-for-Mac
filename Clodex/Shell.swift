import Foundation

/// A program run to its end and its output taken: the one way Clodex runs a short command and waits for it. No shell:
/// the arguments go as they are. The output is read as it comes, so a full pipe never holds the program, and a helper
/// holding the pipe after the program ended does not hold the caller. A program that runs past `timeout` is not killed
/// (owner 29.11.2026: no process is killed): it is no longer waited for, its output still drained, and the caller
/// gets TIMED_OUT. Not on the main thread when the program may take long.
enum Shell {
    /// The status when the program did not start (the output is why), and when it did not end within the timeout.
    static let NOT_STARTED: Int32 = -1, TIMED_OUT: Int32 = -2

    /// `env`: set over the environment (`environment`, else Clodex's own); `dir`: the working folder; `errors`: the
    /// error output in the output too (else dropped); `limit`: the bytes kept, the rest read and dropped; `what`: the
    /// program as the log names it (the tool and its first arguments by default — never a secret in them).
    @discardableResult
    static func run(_ tool: String, _ args: [String], env: [String: String] = [:], environment: [String: String]? = nil,
                    in dir: URL? = nil, errors: Bool = false, limit: Int = 16 << 20, timeout: TimeInterval = 30,
                    what: String? = nil, log: String = "shell") -> (status: Int32, out: String) {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        if environment != nil || !env.isEmpty { p.environment = (environment ?? ProcessInfo.processInfo.environment).merging(env) { $1 } }
        if let dir { p.currentDirectoryURL = dir }
        p.standardOutput = pipe
        p.standardError = errors ? pipe : FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        let lock = NSLock(), exited = DispatchSemaphore(value: 0), eof = DispatchSemaphore(value: 0)
        var data = Data()
        pipe.fileHandleForReading.readabilityHandler = { h in
            let chunk = h.availableData
            if chunk.isEmpty { h.readabilityHandler = nil; eof.signal(); return }
            lock.withLock { if data.count < limit { data.append(chunk.prefix(limit - data.count)) } }
        }
        p.terminationHandler = { _ in exited.signal() }
        do { try p.run() } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            return (NOT_STARTED, error.localizedDescription)
        }
        guard exited.wait(timeout: .now() + timeout) == .success else {
            let name = what ?? ([(tool as NSString).lastPathComponent] + args.prefix(2)).joined(separator: " ")
            Log.warn(log, "\((tool as NSString).lastPathComponent) did not finish: no longer waited for", ["what": name, "s": Int(timeout)])
            return (TIMED_OUT, "\((tool as NSString).lastPathComponent) did not finish within \(Int(timeout)) s")
        }
        _ = eof.wait(timeout: .now() + 2)
        return (p.terminationStatus, lock.withLock { String(decoding: data, as: UTF8.self) })
    }
}
