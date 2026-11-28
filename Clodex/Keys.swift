import AppKit
import Foundation
import Security

/// The app's secrets (the ChatGPT session, the Claude token, MCP keys): in the login Keychain (service "Clodex") or,
/// when the user chose so, in a file only their account can read (owner 28.11.2026). Only the app reads them; an
/// extension's child process gets a token from the app, not from the store.
///
/// The Keychain gives an item only to the app that saved it, known by its signature: a build signed differently (every
/// ad hoc build) makes macOS ask for the user's password once per item. So prepare() says so before the first read of a
/// launch, and every value is read once a launch: a cancelled prompt is not asked again on every request, the item
/// counts as missing until Ask Again (the value itself stays in the Keychain).
enum Keys {
    static let service = "Clodex"
    static let FILE_KEY = "secrets_in_file"
    private static let lock = NSLock()
    private static var cache: [String: String] = [:]
    private static var read: Set<String> = []
    /// Items macOS's prompt was cancelled for in this launch.
    private(set) static var denied: Set<String> = []

    /// The secrets in a file (Application Support/Clodex/Secrets/secrets.json, 0600 in a 0700 folder) instead of the Keychain.
    static var inFile: Bool { UserDefaults.standard.bool(forKey: FILE_KEY) }

    static func get(_ name: String) -> String? {
        if let hit: String? = lock.withLock({ read.contains(name) ? .some(cache[name]) : nil }) { return hit }
        let value: String?
        if inFile { value = fileRead()[name] } else {
            let (status, v) = keychainGet(name)
            value = v
            if status == errSecUserCanceled || status == errSecAuthFailed || status == errSecInteractionNotAllowed {
                lock.withLock { _ = denied.insert(name) }
                AppLog.write("keys: macOS's prompt for \(name) was not allowed (\(status))")
            }
        }
        lock.withLock { read.insert(name); cache[name] = value }
        return value
    }

    static func set(_ name: String, _ value: String) {
        if inFile {
            var all = fileRead()
            all[name] = value.isEmpty ? nil : value
            fileWrite(all)
        } else {
            keychainSet(name, value)
        }
        lock.withLock { read.insert(name); cache[name] = value.isEmpty ? nil : value; _ = denied.remove(name) }
    }

    /// Ask Again: the denied items are read anew (macOS asks again).
    static func retry() {
        let names = lock.withLock { () -> Set<String> in let d = denied; denied = []; read.subtract(d); return d }
        names.forEach { _ = get($0) }
    }

    // MARK: before the first read

    /// Called first on launch: if macOS will ask for the password to read the Keychain items (a new signature), the
    /// user is told why first, and may keep the secrets in a file instead; then every item is read once, so the
    /// prompts come right after the note and not in the middle of a request.
    @MainActor static func prepare() {
        guard !inFile else { return }
        let names = keychainNames()
        let asks = names.filter { keychainGet($0, prompt: false).status == errSecInteractionNotAllowed }
        guard !asks.isEmpty else { return }
        AppLog.write("keys: macOS will ask for \(asks.count) of \(names.count) items")
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "macOS will ask for your Mac's password"
        alert.informativeText = """
            Clodex keeps what lets it answer you without signing in again in your Mac's Keychain: your Claude and \
            ChatGPT sign-ins and the keys of the MCP servers you added. Nothing else: no passwords, no files.

            This version of Clodex is new to macOS, so macOS asks whether it may read them: enter your Mac's login \
            password and choose Always Allow (once for each of \(asks.count == 1 ? "the item" : "the \(asks.count) items")).

            If you cancel, nothing is lost: the sign-ins stay saved, but Clodex cannot use them until you allow it \
            (Settings → AI → Ask Again).

            Keep them in a file instead, and macOS will not ask again. Any app running under your account could read that file.
            """
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Keep in a File")
        if alert.runModal() == .alertSecondButtonReturn { move(toFile: true) } else { names.forEach { _ = get($0) } }
    }

    /// Moves every secret between the Keychain and the file (Settings → AI → Keep sign-ins in a file).
    static func move(toFile: Bool) {
        guard toFile != inFile else { return }
        if toFile {
            var all: [String: String] = [:]
            for name in keychainNames() { if let v = get(name) { all[name] = v } }
            fileWrite(all)
            guard fileRead() == all else { AppLog.write("keys: the file did not keep the sign-ins; they stay in the Keychain"); return }
            UserDefaults.standard.set(true, forKey: FILE_KEY)
            for name in all.keys { keychainSet(name, "") }
        } else {
            let all = fileRead()
            for (name, v) in all { keychainSet(name, v) }
            guard all.allSatisfy({ keychainGet($0.key).value == $0.value }) else {
                AppLog.write("keys: the Keychain did not keep the sign-ins; they stay in the file"); return
            }
            UserDefaults.standard.set(false, forKey: FILE_KEY)
            try? FileManager.default.removeItem(at: file)
        }
        lock.withLock { denied = [] }
        AppLog.write("keys: kept in \(toFile ? "a file" : "the Keychain")")
    }

    // MARK: the Keychain

    private static func keychainGet(_ name: String, prompt: Bool = true) -> (status: OSStatus, value: String?) {
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: name,
                                      kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]
        var out: CFTypeRef?
        // without the prompt: errSecInteractionNotAllowed where macOS would ask (the file-based login Keychain's
        // access list); this switch is the process's, so prepare() alone uses it, before anything else reads
        if !prompt { SecKeychainSetUserInteractionAllowed(false) }
        let status = SecItemCopyMatching(query as CFDictionary, &out)
        if !prompt { SecKeychainSetUserInteractionAllowed(true) }
        guard status == errSecSuccess, let data = out as? Data else { return (status, nil) }
        let value = String(decoding: data, as: UTF8.self)
        return (status, value.isEmpty ? nil : value)
    }

    private static func keychainSet(_ name: String, _ value: String) {
        let base: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: name]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return }
        var add = base
        add[kSecValueData] = Data(value.utf8)
        add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    /// The names of Clodex's items (their attributes only: no prompt).
    private static func keychainNames() -> [String] {
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service,
                                      kSecReturnAttributes: true, kSecMatchLimit: kSecMatchLimitAll]
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let rows = out as? [[String: Any]] else { return [] }
        return rows.compactMap { $0[kSecAttrAccount as String] as? String }.filter { !$0.hasSuffix(".held") }
    }

    // MARK: the file

    static var file: URL {
        let dir = Paths.root.appendingPathComponent("Secrets", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        return dir.appendingPathComponent("secrets.json")
    }

    private static func fileRead() -> [String: String] {
        guard let data = try? Data(contentsOf: file) else { return [:] }
        return (JSON.object(data) as? [String: String]) ?? [:]
    }

    private static func fileWrite(_ all: [String: String]) {
        let url = file
        if all.isEmpty { try? FileManager.default.removeItem(at: url); return }
        do {
            try JSON.data(all).write(to: url, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch { AppLog.write("keys: the file was not written: \(error)") }
    }
}

enum JSON {
    static func object(_ data: Data) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] }
    /// Never throws: NSJSONSerialization raises an Objective-C exception (the app dies, 27.11.2026: the corrector's
    /// lone string input) for what is not JSON, so containers are checked first and a lone value goes as a fragment
    /// (as the iPhone's JSON.data).
    static func data(_ value: Any) -> Data {
        if value is [Any] || value is [String: Any] {
            guard JSONSerialization.isValidJSONObject(value) else { return Data() }
        } else if !(value is String || value is NSNumber || value is NSNull) || (value as? Double)?.isFinite == false {
            return Data()
        }
        return (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed])) ?? Data()
    }
}
