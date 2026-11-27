import Foundation

/// What a new user gets before choosing anything (owner 27.11.2026: no language is assumed — the defaults follow the
/// system's language, English otherwise; a personal choice in Settings always wins).
enum Defaults {
    /// The system's first language, two letters ("en", "de", …).
    static var language: String { String((Locale.preferredLanguages.first ?? "en").prefix(2)).lowercased() }

    /// The speech model offered and downloaded first: one made for the system's language when the catalog has one,
    /// else Parakeet (25 European languages).
    static var speechModel: String {
        let own = SpeechStore.catalog.first { $0.id.hasSuffix("-" + language) && !$0.builtIn }
        return own?.id ?? "parakeet-tdt-0.6b-v3"
    }

    /// The voice: the catalog's first Piper voice of the system's language, else its first English one.
    static var voice: String {
        let voices = VoiceStore.catalog
        return (voices.first { $0.language == language } ?? voices.first { $0.language == "en" } ?? voices.first)?.id ?? ""
    }
}
