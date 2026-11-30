import CryptoKit
import Foundation
import Security

/// The app's secrets (the ChatGPT session, the Claude token, MCP keys): one encrypted file, never the Keychain (owner
/// 29.11.2026: the Keychain asked for the Mac's password after every update; «keys in these files encrypted, not lying
/// on disk in plain view»). Only the app reads them; an extension's child process gets a token from the app.
///
/// Secrets/secrets.sealed (0600 in a 0700 folder) is AES-GCM with a key that never lies on disk: Secrets/key.json keeps
/// a Secure Enclave key's blob (only this Mac's Secure Enclave can use it) and the public half of a one-time key; their
/// ECDH and HKDF-SHA256 give the AES key. A copy of the folder (a backup, another Mac, Migration Assistant) cannot be
/// read: there the user signs in again. A Mac without a Secure Enclave keeps a random key in key.json instead. Any
/// process running as the user on this Mac can still have them decrypted, as the plain file could be read before.
/// What cannot be decrypted is never overwritten silently: it is set aside (".unreadable") at the next save.
enum Keys {
    private static let lock = NSLock()
    /// nil until the file is read, once a process.
    private static var cache: [String: String]?
    private static var key: SymmetricKey?
    /// Why the saved secrets could not be read in this launch, nil when they were (Settings → AI → Sign-ins).
    private(set) static var unreadable: String?
    private static let INFO = Data("Clodex secrets v1".utf8)
    /// The former settings: true — the secrets were in the plain file; false or absent — in the Keychain.
    static let LEGACY_KEY = "secrets_in_file", MOVED_KEY = "secrets_sealed"

    static func get(_ name: String) -> String? { lock.withLock { load()[name] } }

    static func set(_ name: String, _ value: String) {
        lock.withLock {
            var all = load()
            all[name] = value.isEmpty ? nil : value
            save(all)
        }
    }

    static func move(_ names: [(from: String, to: String?)]) {
        guard !names.isEmpty else { return }
        lock.withLock {
            var all = load()
            let original = all
            for (from, to) in names {
                guard let value = all.removeValue(forKey: from) else { continue }
                if let to, all[to] == nil { all[to] = value }
            }
            if all != original { save(all) }
        }
    }

    /// "Secure Enclave", "a key file" (a Mac without a Secure Enclave) or "" (nothing saved yet).
    static var scheme: String {
        guard let k = keyFile() else { return "" }
        return k["scheme"] as? String == "enclave" ? "Secure Enclave" : "a key file"
    }

    // MARK: the files

    static var dir: URL {
        let dir = Paths.root.appendingPathComponent("Secrets", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        return dir
    }
    private static var sealedFile: URL { dir.appendingPathComponent("secrets.sealed") }
    private static var keyURL: URL { dir.appendingPathComponent("key.json") }

    private static func load() -> [String: String] {
        if let cache { return cache }
        var all: [String: String] = [:]
        if let box = try? Data(contentsOf: sealedFile) {
            do {
                guard let k = try existingKey() else { throw CryptoKitError.incorrectKeySize }
                let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: box), using: k)
                all = (JSON.object(plain) as? [String: String]) ?? [:]
            } catch {
                unreadable = "the saved sign-ins cannot be decrypted on this Mac (\(error)): sign in again"
                AppLog.write("keys: \(unreadable!)")
            }
        }
        cache = all
        moveLegacy()
        return cache ?? all
    }

    private static func save(_ all: [String: String]) {
        cache = all
        do {
            if unreadable != nil { aside(sealedFile); unreadable = nil }
            if all.isEmpty { try? FileManager.default.removeItem(at: sealedFile); return }
            let k = try usableKey()
            guard let sealed = try AES.GCM.seal(JSON.data(all), using: k).combined else { throw CryptoKitError.incorrectParameterSize }
            try write(sealed, to: sealedFile)
        } catch { AppLog.write("keys: the sign-ins were not saved: \(error)") }
    }

    private static func write(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// A file that cannot be used is kept beside, not deleted (a passing Secure Enclave error must not lose the sign-ins).
    private static func aside(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let to = url.appendingPathExtension("unreadable")
        try? FileManager.default.removeItem(at: to)
        try? FileManager.default.moveItem(at: url, to: to)
        AppLog.write("keys: \(url.lastPathComponent) set aside")
    }

    // MARK: the key

    private static func keyFile() -> [String: Any]? { (try? Data(contentsOf: keyURL)).flatMap(JSON.object) }

    /// The key of key.json; nil when there is none yet.
    private static func existingKey() throws -> SymmetricKey? {
        if let key { return key }
        guard let k = keyFile() else { return nil }
        func data(_ name: String) throws -> Data {
            guard let s = k[name] as? String, let d = Data(base64Encoded: s) else { throw CryptoKitError.incorrectParameterSize }
            return d
        }
        if k["scheme"] as? String == "enclave" {
            // CryptoKit stops the app (its own try!) on a blob of the wrong shape (tested 29.11.2026), so a damaged one
            // is caught by its digest first; another Mac's blob has the right shape and throws (also tested)
            let blob = try data("enclave")
            guard try data("digest") == Data(SHA256.hash(data: blob)) else { throw CryptoKitError.invalidParameter }
            let enclave = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: blob)
            let peer = try P256.KeyAgreement.PublicKey(rawRepresentation: try data("peer"))
            key = try enclave.sharedSecretFromKeyAgreement(with: peer)
                .hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(), sharedInfo: INFO, outputByteCount: 32)
        } else {
            key = SymmetricKey(data: try data("key"))
        }
        return key
    }

    /// The key to seal with: key.json's, else a new one (an unusable key.json is set aside first).
    private static func usableKey() throws -> SymmetricKey {
        if let k = try? existingKey() { return k }
        aside(keyURL)
        aside(sealedFile)
        var k: [String: String] = [:]
        if SecureEnclave.isAvailable {
            do {
                let enclave = try SecureEnclave.P256.KeyAgreement.PrivateKey()
                let once = P256.KeyAgreement.PrivateKey()
                key = try once.sharedSecretFromKeyAgreement(with: enclave.publicKey)
                    .hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(), sharedInfo: INFO, outputByteCount: 32)
                k = ["scheme": "enclave", "enclave": enclave.dataRepresentation.base64EncodedString(),
                     "digest": Data(SHA256.hash(data: enclave.dataRepresentation)).base64EncodedString(),
                     "peer": once.publicKey.rawRepresentation.base64EncodedString()]
            } catch { AppLog.write("keys: the Secure Enclave gave no key (\(error)); a key file is used") }
        }
        if k.isEmpty {
            let random = SymmetricKey(size: .bits256)
            key = random
            k = ["scheme": "file", "key": random.withUnsafeBytes { Data($0) }.base64EncodedString()]
        }
        try write(JSON.data(k), to: keyURL)
        AppLog.write("keys: a new key (\(k["scheme"]!))")
        return key!
    }

    // MARK: once: from the former places

    /// The plain file (secrets.json) and, for who kept them there, the Keychain: moved into the sealed file once and
    /// removed. The Keychain is read without macOS's prompt: an item it would ask for is left, its sign-in made anew.
    private static func moveLegacy() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: MOVED_KEY) else { return }
        var all = cache ?? [:]
        let plain = dir.appendingPathComponent("secrets.json")
        if let data = try? Data(contentsOf: plain), let old = JSON.object(data) as? [String: String] {
            all.merge(old) { now, _ in now }
        }
        var fromKeychain = 0
        if !defaults.bool(forKey: LEGACY_KEY) {
            SecKeychainSetUserInteractionAllowed(false)
            for (name, value) in Legacy.keychain() where all[name] == nil { all[name] = value; fromKeychain += 1 }
            SecKeychainSetUserInteractionAllowed(true)
        }
        if all != (cache ?? [:]) { save(all) }
        guard all.isEmpty || FileManager.default.fileExists(atPath: sealedFile.path) else { return }   // not saved: next launch
        try? FileManager.default.removeItem(at: plain)
        if !defaults.bool(forKey: LEGACY_KEY) {
            SecKeychainSetUserInteractionAllowed(false)
            Legacy.removeKeychain()
            SecKeychainSetUserInteractionAllowed(true)
        }
        defaults.set(true, forKey: MOVED_KEY)
        defaults.removeObject(forKey: LEGACY_KEY)
        AppLog.write("keys: sealed \(all.count) sign-ins (\(fromKeychain) from the Keychain)")
    }

    /// The former Keychain items (service "Clodex"): read and removed once, never written.
    private enum Legacy {
        static let base: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "Clodex"]

        static func keychain() -> [String: String] {
            var query = base
            query[kSecReturnAttributes] = true
            query[kSecMatchLimit] = kSecMatchLimitAll
            var out: CFTypeRef?
            guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let rows = out as? [[String: Any]] else { return [:] }
            var found: [String: String] = [:]
            for name in rows.compactMap({ $0[kSecAttrAccount as String] as? String }) {
                var one = base
                one[kSecAttrAccount] = name
                one[kSecReturnData] = true
                one[kSecMatchLimit] = kSecMatchLimitOne
                var data: CFTypeRef?
                if SecItemCopyMatching(one as CFDictionary, &data) == errSecSuccess, let d = data as? Data, !d.isEmpty {
                    found[name] = String(decoding: d, as: UTF8.self)
                } else { AppLog.write("keys: \(name) stays in the Keychain: macOS would ask for it") }
            }
            return found
        }

        static func removeKeychain() { SecItemDelete(base as CFDictionary) }
    }
}

enum JSON {
    static func object(_ data: Data) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] }
    /// Never throws: NSJSONSerialization raises an Objective-C exception (the app dies, 27.11.2026: the corrector's
    /// lone string input) for what is not JSON, so containers are checked first and a lone value goes as a fragment
    /// (as the iPhone's JSON.data). `options` — the writing options (sorted keys by default; a fragment is always
    /// allowed). An empty Data when the value is not JSON. The one way to write JSON outside Shared/:
    /// tools/check_public.py refuses a raw JSONSerialization.data(withJSONObject:) without an isValidJSONObject guard.
    static func data(_ value: Any, options: JSONSerialization.WritingOptions = [.sortedKeys]) -> Data {
        if value is [Any] || value is [String: Any] {
            guard JSONSerialization.isValidJSONObject(value) else { return Data() }
        } else if !(value is String || value is NSNumber || value is NSNull) || (value as? Double)?.isFinite == false {
            return Data()
        }
        return (try? JSONSerialization.data(withJSONObject: value, options: options.union(.fragmentsAllowed))) ?? Data()
    }
}
