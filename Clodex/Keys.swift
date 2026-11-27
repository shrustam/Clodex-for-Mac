import Foundation
import Security

/// The app's secrets in the login Keychain (service "Clodex"): the ChatGPT session, the Claude token. Only the app reads
/// them; an extension's child process gets a token from the app, not from the Keychain.
enum Keys {
    static let service = "Clodex"

    static func get(_ name: String) -> String? {
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: name,
                                      kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        let value = String(decoding: data, as: UTF8.self)
        return value.isEmpty ? nil : value
    }

    static func set(_ name: String, _ value: String) {
        let base: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: name]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return }
        var add = base
        add[kSecValueData] = Data(value.utf8)
        add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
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
