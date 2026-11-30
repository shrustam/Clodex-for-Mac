import Carbon
import Foundation

/// The keyboard layouts the user turned on, and what each key types in them (macOS's own UCKeyTranslate, so any pair
/// of languages works: no table of a particular language in the code). Retyping text in the other layout is a key-by-key
/// mirror: the character a key gives in one layout becomes the one the same key gives in the other.
struct Layout {
    let id: String
    let name: String
    let source: TISInputSource
    /// What each key types: [keycode * 2 + shift] = character.
    let keys: [Int: Character]
    let chars: Set<Character>
}

enum Layouts {
    /// macOS's own keyboard settings this reads: the HIToolbox domain and its keys.
    enum Key {
        static let hiToolbox = "com.apple.HIToolbox"
        static let globalInput = "AppleGlobalTextInputProperties"
    }

    /// The enabled, selectable layouts with key data (an input method without its own layout is left out).
    static func enabled() -> [Layout] {
        let filter = [kTISPropertyInputSourceCategory: kTISCategoryKeyboardInputSource as CFString,
                      kTISPropertyInputSourceIsSelectCapable: true] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource] else { return [] }
        return list.compactMap(layout)
    }

    /// The enabled layouts' languages ("en", "ru"), in their order, once each (Speech to text → Language).
    static func languages() -> [String] {
        let filter = [kTISPropertyInputSourceCategory: kTISCategoryKeyboardInputSource as CFString,
                      kTISPropertyInputSourceIsSelectCapable: true] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource] else { return [] }
        var seen = Set<String>()
        return list.compactMap { source -> String? in
            guard let ptr = TISGetInputSourceProperty(source, kTISPropertyInputSourceLanguages),
                  let first = (Unmanaged<CFArray>.fromOpaque(ptr).takeUnretainedValue() as? [String])?.first else { return nil }
            let code = String(first.prefix(2)).lowercased()
            return seen.insert(code).inserted ? code : nil
        }
    }

    /// Any installed layout by its id, on or not (the checks).
    static func installed(_ id: String) -> Layout? {
        let filter = [kTISPropertyInputSourceID: id] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource] else { return nil }
        return list.compactMap(layout).first
    }

    /// macOS's «Automatically switch to a document's input source» (the journal: the app in front may undo a switch).
    static var perDocument: Bool {
        let global = UserDefaults(suiteName: Key.hiToolbox)?.dictionary(forKey: Key.globalInput)
        return (global?["TextInputGlobalPropertyPerContextInput"] as? Int ?? 0) != 0
    }

    /// The current layout's language ("en", "ru"): read on the main thread, kept for the others (macOS's recognizer
    /// follows the layout, as macOS's dictation does — owner 28.11.2026).
    static var language: String? {
        if Thread.isMainThread, let s = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
           let ptr = TISGetInputSourceProperty(s, kTISPropertyInputSourceLanguages),
           let first = (Unmanaged<CFArray>.fromOpaque(ptr).takeUnretainedValue() as? [String])?.first {
            languageLock.withLock { lastLanguage = String(first.prefix(2)).lowercased() }
        }
        return languageLock.withLock { lastLanguage }
    }
    private static var lastLanguage: String?
    private static let languageLock = NSLock()

    static var current: Layout? {
        if let s = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(), let l = layout(s) { return l }
        return TISCopyCurrentKeyboardLayoutInputSource().flatMap { layout($0.takeRetainedValue()) }
    }

    static func layout(_ source: TISInputSource) -> Layout? {
        guard let id = string(source, kTISPropertyInputSourceID),
              let ptr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return nil }
        let keyboard = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        var keys: [Int: Character] = [:]
        for code in 0..<128 {
            for shift in 0...1 {
                var dead: UInt32 = 0, length = 0
                var out = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(keyboard, UInt16(code), UInt16(kUCKeyActionDown), UInt32(shift == 1 ? 2 : 0),
                                            UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask),
                                            &dead, out.count, &length, &out)
                guard status == noErr, length == 1, let scalar = Unicode.Scalar(out[0]),
                      scalar.value >= 0x20, scalar.value != 0x7F, !(0xE000...0xF8FF).contains(scalar.value) else { continue }
                keys[code * 2 + shift] = Character(scalar)
            }
        }
        guard !keys.isEmpty else { return nil }
        return Layout(id: id, name: string(source, kTISPropertyLocalizedName) ?? id, source: source, keys: keys,
                      chars: Set(keys.values))
    }

    private static func string(_ source: TISInputSource, _ key: CFString) -> String? {
        guard let ptr = TISGetInputSourceProperty(source, key) else { return nil }
        return Unmanaged<CFString>.fromOpaque(ptr).takeUnretainedValue() as String
    }

    /// On the main thread. The previous layout is kept here at once: macOS's notice of the change reaches Clodex late
    /// while another app is active (owner 28.11.2026: Fn tapped again chose the same layout, «it switches crookedly»).
    static func select(_ layout: Layout) {
        let before = current?.id
        TISSelectInputSource(layout.source)
        if let before, before != layout.id { previousId = before; lastId = layout.id }
    }

    // ---------------------------------------------------------------- the other layout

    /// The layout used before the current one (watched since launch); the first other enabled layout until then.
    private(set) static var previousId: String?
    private static var lastId: String?

    static func watch() {
        lastId = current?.id
        DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil, queue: .main
        ) { _ in
            let now = current?.id
            if let now, now != lastId { previousId = lastId; lastId = now }
        }
    }

    /// The current layout and the one to retype into.
    static func pair() -> (Layout, Layout)? {
        guard let now = current else { return nil }
        let others = enabled().filter { $0.id != now.id && $0.chars != now.chars }
        guard let other = others.first(where: { $0.id == previousId }) ?? others.first else { return nil }
        return (now, other)
    }

    // ---------------------------------------------------------------- the mirror

    /// Text retyped key by key between two layouts: the direction is the one most letters need (letters only the
    /// first layout types go to the second, and back); a letter of the other side goes its own way ("Chfdyb с Ыщд"
    /// with ABC and Russian -> "Сравни c Sol"); digits stay. Returns the text and the layout its last retyped letter
    /// is in now, or nil without a letter to retype.
    static func mirror(_ text: String, _ a: Layout, _ b: Layout) -> (String, Layout)? {
        let ab = map(a, b), ba = map(b, a)
        let onlyA = { (c: Character) in c.isLetter && a.chars.contains(c) && !b.chars.contains(c) }
        let onlyB = { (c: Character) in c.isLetter && b.chars.contains(c) && !a.chars.contains(c) }
        let countA = text.filter(onlyA).count, countB = text.filter(onlyB).count
        guard countA + countB > 0 else { return nil }
        let forward = countA >= countB
        var out = "", lastTo: Layout?
        for c in text {
            if c.isNumber { out.append(c); continue }
            let toA = forward ? onlyB(c) : !onlyA(c)
            let mapped = (toA ? ba[c] : ab[c]) ?? c
            if c.isLetter, mapped != c { lastTo = toA ? a : b }
            out.append(mapped)
        }
        guard out != text, let lastTo else { return nil }
        return (out, lastTo)
    }

    /// The character each key gives in `from` -> the one it gives in `to`. The first key wins: the main keys without
    /// Shift, then with it, then the keypad (Russian "," is Shift+/ -> "?", not the keypad's decimal key -> ".").
    static func map(_ from: Layout, _ to: Layout) -> [Character: Character] {
        let order = { (i: Int) in [(65...92).contains(i / 2) ? 1 : 0, i % 2, i / 2] }
        var result: [Character: Character] = [:]
        for index in from.keys.keys.sorted(by: { order($0).lexicographicallyPrecedes(order($1)) }) {
            guard let c = from.keys[index], result[c] == nil, let d = to.keys[index] else { continue }
            result[c] = d
        }
        return result
    }

    /// The mirror's checks (--keyboard-test) on macOS's own ABC and Russian – PC layouts.
    static func selfTest() -> [String] {
        guard let abc = installed("com.apple.keylayout.ABC"), let ru = installed("com.apple.keylayout.RussianWin") else {
            return ["no ABC or Russian – PC layout installed"]
        }
        var failed: [String] = []
        for (input, want) in [("ghbdtn", "привет"), ("Ghbdtn", "Привет"), ("руддщ", "hello"), ("ьь2024", "mm2024"),
                              ("Chfdyb с Ыщд", "Сравни c Sol"), ("ghbdtn vbh", "привет мир"), ("123", nil)] as [(String, String?)] {
            let got = mirror(input, abc, ru)?.0
            if got != want { failed.append("mirror \(input): \(got ?? "nil") ≠ \(want ?? "nil")") }
        }
        if mirror("ghbdtn", abc, ru)?.1.id != ru.id { failed.append("ghbdtn should switch to Russian") }
        if mirror("руддщ", abc, ru)?.1.id != abc.id { failed.append("руддщ should switch to ABC") }
        for (before, start) in [("hello ghbdtn", 6), ("ghbdtn  ", 0), ("a\tb", 2), ("", -1), ("   ", -1)] {
            let got = Field.lastWord(before)?.location ?? -1
            if got != start { failed.append("lastWord \(before): \(got) ≠ \(start)") }
        }
        return failed
    }
}
