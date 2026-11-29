import AppKit
import Foundation

/// macOS's own dictation shortcut (System Settings → Keyboard → Dictation → Shortcut; owner 28.11.2026: «I start
/// dictation with Control twice, you caught only F5»): the symbolic hot key 164 of com.apple.symbolichotkeys —
/// {enabled, value: {type: "modifier", parameters: [flags, …]}} for «press a modifier twice». While Use Custom Recognizer
/// is on, Clodex takes that shortcut itself and turns macOS's off (else both would start), keeping the old entry; off,
/// it is put back. A shortcut that is not a modifier twice stays macOS's; Clodex still takes 🎤.
enum DictationShortcut {
    static let DOMAIN = "com.apple.symbolichotkeys" as CFString
    static let KEYS = "AppleSymbolicHotKeys" as CFString
    static let ID = "164"
    static let SAVED = "dictation_hotkey_before"

    private static func hotKeys() -> [String: Any] {
        CFPreferencesSynchronize(DOMAIN, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)   // System Settings may have changed it
        return CFPreferencesCopyValue(KEYS, DOMAIN, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String: Any] ?? [:]
    }

    private static func enabled(_ entry: [String: Any]?) -> Bool { (entry?["enabled"] as? NSNumber)?.boolValue ?? false }

    private static func flags(_ entry: [String: Any]?) -> NSEvent.ModifierFlags? {
        guard let value = entry?["value"] as? [String: Any], value["type"] as? String == "modifier",
              let flags = (value["parameters"] as? [NSNumber])?.first?.uintValue else { return nil }
        let m = NSEvent.ModifierFlags(rawValue: UInt(flags)).intersection([.control, .option, .command, .shift, .function])
        return m.isEmpty ? nil : m
    }

    /// The modifier pressed twice to dictate (its device-independent flags), from the kept entry or macOS's.
    static var modifier: NSEvent.ModifierFlags? {
        flags(UserDefaults.standard.dictionary(forKey: SAVED) ?? hotKeys()[ID] as? [String: Any])
    }

    /// macOS's shortcut is on again while Clodex should hold it: the owner set one in System Settings (owner 29.11.2026:
    /// Fn twice became Control twice there, Clodex kept the old Fn twice and both dictations started), or turned it on.
    static var pending: Bool {
        let live = hotKeys()[ID] as? [String: Any]
        return enabled(live) && (UserDefaults.standard.dictionary(forKey: SAVED) != nil || flags(live) != nil)
    }

    /// macOS's shortcut is Fn twice while a Fn tap switches the layout (Keyboard tab): the two would both act on one
    /// press (owner 28.11.2026: «Fn twice» was named though Fn switches his layout), so Clodex does not dictate with it.
    static var fnTaken: Bool { modifier == .function && Settings.shared.fnSwitch }

    /// The modifier Clodex catches twice to dictate: macOS's, unless Fn switches the layout.
    static var caught: NSEvent.ModifierFlags? { fnTaken ? nil : modifier }

    /// «Control twice» and the like, for the Speech tab; nil when macOS's shortcut is not a modifier twice.
    static var name: String? {
        guard let m = modifier else { return nil }
        let names: [(NSEvent.ModifierFlags, String)] = [(.control, "Control"), (.option, "Option"), (.command, "Command"),
                                                         (.shift, "Shift"), (.function, "Fn")]
        return names.filter { m.contains($0.0) }.map(\.1).joined(separator: "+") + " twice"
    }

    /// The 🎤 key (F5) starts dictation only while the top row works as special keys (not as F1, F2…): then it sends
    /// 176 and Clodex takes it; as F5 it is left alone.
    static var micKeyDictates: Bool { !UserDefaults.standard.bool(forKey: "com.apple.keyboard.fnState") }

    /// What Clodex takes from macOS while it recognizes, for the Speech tab (owner 28.11.2026: show which key it replaces).
    static var taken: [String] {
        var out: [String] = []
        if let name, !fnTaken { out.append("\(name) — macOS's dictation shortcut: System Settings shows it off meanwhile, it comes back when this is off") }
        if micKeyDictates { out.append("🎤 (F5) — the keyboard's dictation key") }
        return out
    }

    /// Clodex takes the shortcut: macOS's turns off (its entry kept), so the two do not both start. An entry on again
    /// is the owner's new choice in System Settings: it replaces the kept one.
    static func take() {
        var keys = hotKeys()
        guard var entry = keys[ID] as? [String: Any], enabled(entry) else { return }   // off: taken already, or the owner's
        let had = UserDefaults.standard.dictionary(forKey: SAVED) != nil
        guard let m = flags(entry) else {
            // a key, not a modifier twice: it stays macOS's, and the modifier kept before is no longer the shortcut
            if had { UserDefaults.standard.removeObject(forKey: SAVED); Log.info("dictation", "macOS's dictation shortcut is a key now: left to macOS") }
            return
        }
        UserDefaults.standard.set(entry, forKey: SAVED)
        entry["enabled"] = false
        keys[ID] = entry
        write(keys)
        Log.info("dictation", had ? "macOS's dictation shortcut changed in System Settings: taken anew" : "macOS's dictation shortcut taken by Clodex",
                 ["flags": m.rawValue])
    }

    /// macOS's shortcut back as it was, unless the owner set another meanwhile (it is on: it stays).
    static func giveBack() {
        guard let saved = UserDefaults.standard.dictionary(forKey: SAVED) else { return }
        var keys = hotKeys()
        if !enabled(keys[ID] as? [String: Any]) {
            keys[ID] = saved
            write(keys)
        }
        UserDefaults.standard.removeObject(forKey: SAVED)
        Log.info("dictation", "macOS's dictation shortcut given back")
    }

    private static func write(_ keys: [String: Any]) {
        CFPreferencesSetValue(KEYS, keys as CFDictionary, DOMAIN, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        CFPreferencesSynchronize(DOMAIN, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        // the hot keys are read anew by macOS after this (as System Settings does)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings")
        p.arguments = ["-u"]
        try? p.run()
        p.waitUntilExit()
    }
}
