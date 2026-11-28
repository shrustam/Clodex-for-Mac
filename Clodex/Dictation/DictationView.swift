import ApplicationServices
import AVFoundation
import SwiftUI

/// The Dictation tab (owner 27.11.2026: the GigaAM recognition's settings and On/Off in Clodex for Mac): the switch
/// (off: 🎤 is macOS dictation's), and only while it is on — the model (a downloaded one, the iPhone's Settings → Speech
/// model card with More models) and the permissions it needs; the licenses. The phrase pause is not set here: one for all
/// the devices (OnnxSpeech.END_SILENCE_S, owner 27.11.2026).
struct DictationView: View {
    @ObservedObject private var dictation = Dictation.shared
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var talk = Conversation.shared
    @ObservedObject private var keyboard = KeyboardSwitch.shared
    @State private var tick = 0
    @State private var link = ""
    @State private var askDelete: SpeechModel?
    /// More models open: nil — open only while no model is downloaded; the user's click wins (owner 28.11.2026: with
    /// no model it could not be closed)
    @State private var more: Bool?
    private let refresh = NotificationCenter.default.publisher(for: SpeechStore.changed)
    private let downloads = NotificationCenter.default.publisher(for: ModelDownloads.changed)
    /// Offered first: the model of the Mac's own language (Defaults), marked so (owner 28.11.2026: «recommended» read as
    /// Russian assumed)
    static var DEFAULT: String { Defaults.speechModel }

    var body: some View {
        let _ = tick
        let chosen = SpeechStore.chosen()
        Form {
            // owner 28.11.2026 (variant A of the mockups): Dictation first, then Speech to text and Text to speech, each
            // chosen the same way — macOS | Custom, the models or voices on this Mac, More models with
            // Add by link inside; stop words and the metronome went to General
            LitSection("Dictation") {
                // owner 28.11.2026: replacing macOS's dictation is a setting of its own; it uses Speech to text below
                Toggle("Replace macOS dictation", isOn: Binding(
                    get: { dictation.replaceSystem && keyboard.trusted },
                    set: { on in
                        if on && !KeyboardSwitch.allowed("Replacing macOS dictation") { return }
                        dictation.replaceSystem = on
                    }))
                let taken = DictationShortcut.taken
                Text(dictation.replaceSystem && !dictation.engineReady
                     ? "Not working yet: Speech to text below cannot recognize, so your dictation keys stay macOS's."
                     : dictation.replaceSystem
                     ? "Your dictation keys start Clodex's dictation with Speech to text below: each phrase is pasted where the cursor is; the same key again stops it, or silence. Clodex takes from macOS:\n" + taken.map { "• " + $0 }.joined(separator: "\n")
                       + (DictationShortcut.fnTaken ? "\nmacOS's shortcut Fn twice is off meanwhile and does not dictate: a Fn tap switches the layout (Keyboard tab)." : "")
                     : "Off: macOS's dictation and its keys (\(taken.isEmpty ? "🎤" : taken.map { String($0.split(separator: " —").first ?? "") }.joined(separator: ", "))) stay as they are.")
                    .font(.caption).foregroundStyle(.secondary)
                if dictation.replaceSystem {
                    // owner 28.11.2026: how long the dictation waits in silence
                    Picker("Stop after silence", selection: $dictation.quietStopS) {
                        ForEach(Dictation.QUIET_STOP_CHOICES, id: \.self) { s in Text(s == 0 ? "Infinite" : s < 60 ? "\(s) s" : "\(s / 60) min").tag(s) }
                    }
                    Toggle(isOn: $dictation.colorPointer) {
                      HStack(spacing: 10) {
                        Text("Color the pointer while dictating")
                        // owner 28.11.2026: show how it looks
                        if let image = PointerColors.preview() {
                            Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit).frame(height: 20)
                                .help("The pointer while Clodex dictates")
                        }
                      }
                    }
                }
                HStack {
                    if dictation.replaceSystem {
                        if let p = dictation.problem ?? (dictation.engineReady ? nil : state(chosen)) {
                            Text(p).font(.callout).foregroundStyle(.red)
                        } else { Text(state(chosen)).font(.callout) }
                    }
                    Spacer()
                    // owner 28.11.2026: where macOS's own dictation (its keys, language, microphone) is set
                    Link("macOS's dictation settings…",
                         destination: URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension?Dictation")!)
                        .font(.callout)
                }
            }
            LitSection("Speech to text") {
                // owner 28.11.2026: «macOS | Custom», as Text to speech; Custom without a model still hears with macOS's
                Picker("Recognizer", selection: $dictation.enabled) {
                    Text("macOS").tag(false)
                    Text("Custom").tag(true)
                }
                .pickerStyle(.segmented)
                Text(dictation.enabled
                     ? (SpeechStore.downloaded().isEmpty
                        ? (Conversation.systemRecognizer != nil
                           ? "No model on this Mac yet: download one in More models. Until then conversations and the dictation use macOS's recognizer."
                           : "No model on this Mac yet: download one in More models.")
                        : "Conversations and the dictation are recognized on this Mac by the model chosen below.")
                     : Conversation.systemRecognizer != nil
                        ? "macOS's own on-device recognizer, in the language of your keyboard layout (else your system's), for conversations and the dictation."
                        : "macOS has no on-device recognizer for your language: a conversation downloads a model, and the dictation needs Custom.")
                    .font(.caption).foregroundStyle(.secondary)
                if let p = talk.problem { Text(p).font(.callout).foregroundStyle(.red) }
                let models = SpeechStore.downloaded()
                if dictation.enabled {
                    ForEach(models, id: \.id) { model in engineRow(model, selected: model.id == chosen.id) }
                    // owner 28.11.2026: More models only with Custom, where they are used
                    DisclosureGroup(isExpanded: Binding(get: { more ?? models.isEmpty }, set: { more = $0 })) { moreModels() }
                        label: {
                            // the whole row opens it, not only the small arrow (owner 27.11.2026)
                            Text("More models").font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle()).onTapGesture { withAnimation { more = !(more ?? models.isEmpty) } }
                        }
                } else {
                    // owner 28.11.2026: with macOS chosen, where macOS's own is set (its languages come from the dictation's)
                    HStack {
                        Spacer()
                        Link("Languages in macOS's dictation settings…",
                             destination: URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension?Dictation")!)
                            .font(.callout)
                    }
                }
            }
            VoiceSection()
            // owner 27.11.2026: the licenses of what is in use only — a downloaded recognizer's model, a Piper voice
            // (macOS's own recognizer and voices need none here)
            let licenses = licenseLines(chosen)
            if !licenses.isEmpty {
                LitSection("Licenses") {
                    ForEach(licenses, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                }
            }
        }
        .formStyle(.grouped)
        .textSelection(.enabled)   // owner 27.11.2026: settings texts can be selected and copied
        .onReceive(refresh) { _ in tick += 1; pickModel() }
        .onChange(of: dictation.enabled) { _, _ in pickModel() }
        .onReceive(downloads) { _ in tick += 1 }
        .onAppear { pickModel() }
        .alert(item: Binding(get: { askDelete.map { Identified(model: $0) } }, set: { askDelete = $0?.model })) { item in
            Alert(title: Text("Delete \(item.model.name)?"), message: Text("Its files are removed from this Mac."),
                  primaryButton: .destructive(Text("Delete")) { SpeechStore.delete(item.model) }, secondaryButton: .cancel())
        }
    }

    /// A line per thing in use that carries a license: the recognizer's model while it recognizes, the Piper voice while
    /// Clodex speaks with it (its attribution too: CC BY asks for it).
    private func licenseLines(_ chosen: SpeechModel) -> [String] {
        var lines: [String] = []
        if !chosen.builtIn && (dictation.enabled || Conversation.systemRecognizer == nil) {
            lines.append("Recognition — \(chosen.name): \(chosen.license); its ONNX build by the sherpa-onnx project (k2-fsa, "
                         + "Apache-2.0); ONNX Runtime by Microsoft (MIT); Silero VAD (MIT).")
        }
        let speaker = Speaker.shared
        if settings.customSynthesis && speaker.canSpeak, let voice = speaker.chosen {
            let attribution = voice.attribution.isEmpty ? "" : " " + voice.attribution
            lines.append("Voice — \(voice.name): \(voice.license.isEmpty ? "its author's license" : voice.license).\(attribution) "
                         + "Run by Piper (MIT) with ONNX Runtime (MIT).")
            // the language files it speaks with: pronunciation packs and, for Russian, RUAccent's stress
            var files = G2pPacks.needed([voice.language]).compactMap { lang in
                G2pPacks.catalog[lang].map { "Pronunciation (\(lang)): \($0.license). \($0.attribution)" }
            }
            if voice.language == "ru" && RuStress.SPEAKS, let stress = FileSet.load("tts_ruaccent").flatMap(FileSet.init) {
                files.append("Russian stress: \(stress.license). \(stress.attribution)")
            }
            lines += files
        }
        return lines
    }

    /// What the person needs to know now, in plain words.
    /// The dictation's keys by name (owner 28.11.2026: «press a key below» named none): Control twice, 🎤 (F5).
    private var keys: String {
        let names = DictationShortcut.taken.map { String($0.split(separator: " —").first ?? "") }.filter { !$0.isEmpty }
        return names.isEmpty ? "🎤" : names.joined(separator: " or ")
    }

    private func state(_ chosen: SpeechModel) -> String {
        if !dictation.enabled {
            if Conversation.systemRecognizer == nil { return "macOS has no on-device recognizer for your language: switch on Use Custom Recognizer." }
            return dictation.recording ? "● Listening…" : "Ready: press \(keys) and speak."
        }
        // owner 28.11.2026: «Download a model below» was wrong — the models are above, and the keys stayed macOS's
        if chosen.builtIn && !dictation.engineReady {
            return "No speech model on this Mac, and macOS has no on-device recognizer for your language: download a model in Recognizer → More models above."
        }
        if dictation.recording { return "● Listening…" }
        return "Ready: press \(keys) and speak."
    }

    /// On with macOS dictation still chosen (or the chosen model deleted): the recommended or the first downloaded model.
    private func pickModel() {
        guard dictation.enabled, SpeechStore.chosen().builtIn else { return }
        let models = SpeechStore.downloaded()
        if let m = models.first(where: { $0.id == Self.DEFAULT }) ?? models.first { SpeechStore.choose(m.id) }
    }

    private struct Identified: Identifiable { let model: SpeechModel; var id: String { model.id } }

    private func engineRow(_ model: SpeechModel, selected: Bool) -> some View {
        let title = model.name + " · " + model.language
        let details = [SpeechStore.mb(SpeechStore.size(model)), model.license]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        return HStack(alignment: .firstTextBaseline) {
            Image(systemName: selected ? "largecircle.fill.circle" : "circle").foregroundStyle(selected ? Color.accentColor : .secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text(details).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Delete") { askDelete = model }.buttonStyle(.link)
        }
        .contentShape(Rectangle())
        .onTapGesture { if !selected { SpeechStore.choose(model.id) } }
    }

    @ViewBuilder private func moreModels() -> some View {
        let installed = Set(SpeechStore.downloaded().map(\.id))
        let catalog = SpeechStore.catalog.filter { $0.id == Self.DEFAULT } + SpeechStore.catalog.filter { $0.id != Self.DEFAULT }
        let offered = catalog.filter { !installed.contains($0.id) }
        ForEach(offered, id: \.id) { model in catalogRow(model) }
        if !offered.isEmpty {
            Text("Open models from GitHub (sherpa-onnx) and Hugging Face. Each file is checked by its SHA-256.")
                .font(.caption).foregroundStyle(.secondary)
        }
        HStack {
            TextField("Add by link", text: $link, prompt: Text("https://… model.json"))
            Button(ModelDownloads.shared.busy(ModelDownloads.LINK) ? "Cancel" : "Download") {
                if ModelDownloads.shared.busy(ModelDownloads.LINK) { ModelDownloads.shared.cancel(ModelDownloads.LINK); return }
                ModelDownloads.shared.add(link: link.trimmingCharacters(in: .whitespaces)) { got in
                    if let got { SpeechStore.choose(got.id); Dictation.shared.enabled = true; link = "" }
                }
            }
        }
        progress(ModelDownloads.LINK)
    }

    private func catalogRow(_ model: SpeechModel) -> some View {
        let key = ModelDownloads.key(model)
        let busy = ModelDownloads.shared.busy(key)
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.name + " · " + model.language)
                    Text("\(SpeechStore.mb(model.downloadBytes)) · \(model.license)" + (model.id == Self.DEFAULT ? " · matches your Mac's language" : ""))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(busy ? "Cancel" : "Download") {
                    if busy { ModelDownloads.shared.cancel(key); return }
                    guard let json = Cli.catalogJson(model.id) else { return }
                    ModelDownloads.shared.install(model, json: json) { got in if let got { SpeechStore.choose(got.id); Dictation.shared.enabled = true } }
                }
            }
            progress(key)
        }
    }

    @ViewBuilder private func progress(_ key: String) -> some View {
        if let p = ModelDownloads.shared.progress[key], !(p.finished && !p.failed && p.text.hasSuffix("ready")) || ModelDownloads.shared.busy(key) {
            VStack(alignment: .leading, spacing: 2) {
                if ModelDownloads.shared.busy(key) && p.total > 0 { ProgressView(value: Double(p.done), total: Double(max(p.total, 1))) }
                Text(p.text).font(.caption).foregroundStyle(p.failed ? .red : .secondary)
            }
        }
    }
}

/// Speech → Text to speech (owner 28.11.2026, variant A, then his remarks): Speed first (it is every voice's), then
/// «macOS | Custom». macOS: macOS's voices installed on this Mac and his Personal Voice, with links to System Settings
/// where voices are downloaded and a Personal Voice is made. Custom: Clodex's own Piper voices on this Mac and More models
/// (Add by link inside); Custom speaks only once a voice is downloaded and can speak, until then macOS's voice does.
struct VoiceSection: View {
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var speaker = Speaker.shared
    private var downloads: ModelDownloads { .shared }
    @State private var tick = 0   // a download's progress, a voice deleted, Personal Voice allowed: drawn again
    @State private var link = ""
    @State private var linkNote = ""
    @State private var more: Bool?
    @State private var askDelete: VoicePack?
    /// The Custom tab shown though no voice can speak yet (to download one); nil — as the setting is.
    @State private var customTab: Bool?
    @State private var personal = AVSpeechSynthesizer.personalVoiceAuthorizationStatus

    /// Downloaded voices that can speak here (a pronunciation pack for their language).
    private var speakable: [VoicePack] { VoiceStore.all().filter { G2pPacks.supported($0.language) } }
    private var customAvailable: Bool { Speaker.synthesisPossible && !speakable.isEmpty }

    var body: some View {
        let _ = tick
        let installed = VoiceStore.all()
        let offered = VoiceStore.catalog.filter { c in !installed.contains { $0.sameFiles(c) } }
        let speaks = settings.customSynthesis && customAvailable
        let custom = customTab ?? speaks
        LitSection("Text to speech") {
            // owner 28.11.2026: one speed for macOS's voice and Piper, above the choice of voice
            LabeledContent("Speed") {
                HStack {
                    Slider(value: $settings.speechRate, in: Settings.speechRates, step: 0.1)
                    Text(String(format: "%.1f×", settings.speechRate)).monospacedDigit().frame(width: 36, alignment: .trailing)
                }
            }
            Picker("Voice", selection: Binding(get: { custom }, set: { on in
                customTab = on
                // owner 28.11.2026: Custom speaks only with a voice downloaded that can speak
                if on && customAvailable {
                    if VoiceStore.find(settings.voice) == nil, let first = speakable.first { settings.voice = first.id }
                    settings.customSynthesis = true
                } else { settings.customSynthesis = false }
            })) {
                Text("macOS").tag(false)
                Text("Custom").tag(true)
            }
            .pickerStyle(.segmented)
            if custom {
                if !Speaker.synthesisPossible {
                    Text("Custom is not available in this build: Piper's voices need pronunciation packs, which have no public download yet. macOS's voice speaks.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    if speakable.isEmpty {
                        Text("No voice on this Mac yet: download one in More models. Until then macOS's voice speaks.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(installed, id: \.id) { voice in installedRow(voice) }
                    if !speaker.status.isEmpty { Text(speaker.status).font(.caption).foregroundStyle(.secondary) }
                    DisclosureGroup(isExpanded: Binding(get: { more ?? speakable.isEmpty }, set: { more = $0 })) {
                        moreModels(offered)
                    } label: {
                        Text("More models").font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle()).onTapGesture { withAnimation { more = !(more ?? speakable.isEmpty) } }
                    }
                }
            } else {
                systemVoices()
            }
        }
        .onChange(of: settings.voice) { _, _ in speaker.voiceChanged() }
        .onAppear {
            if settings.customSynthesis && !customAvailable { settings.customSynthesis = false }
            personal = AVSpeechSynthesizer.personalVoiceAuthorizationStatus
        }
        .onReceive(NotificationCenter.default.publisher(for: ModelDownloads.changed)) { _ in tick += 1 }
        .alert(item: Binding(get: { askDelete.map { IdentifiedVoice(voice: $0) } }, set: { askDelete = $0?.voice })) { item in
            Alert(title: Text("Delete \(item.voice.name)?"), message: Text("Its files are removed from this Mac."),
                  primaryButton: .destructive(Text("Delete")) {
                      VoiceStore.delete(item.voice)
                      if item.voice.id == settings.voice { speaker.voiceChanged() }
                      if !customAvailable { settings.customSynthesis = false }
                      tick += 1
                  }, secondaryButton: .cancel())
        }
    }

    /// macOS's voices: the installed ones by language (his languages first), his Personal Voice, the links to System
    /// Settings.
    @ViewBuilder private func systemVoices() -> some View {
        let voices = Self.installedSystemVoices()
        let mine = voices.filter { $0.voiceTraits.contains(.isPersonalVoice) }
        let groups = Self.byLanguage(voices.filter { !$0.voiceTraits.contains(.isPersonalVoice) })
        HStack {
            Picker("macOS voice", selection: $settings.systemVoice) {
                Text("The system's default for the language").tag("")
                if !mine.isEmpty {
                    Section("Personal Voice") {
                        ForEach(mine, id: \.identifier) { v in Text("\(v.name) · \(Self.languageName(v.language))").tag(v.identifier) }
                    }
                }
                ForEach(groups, id: \.language) { group in
                    Section(Self.languageName(group.language)) {
                        ForEach(group.voices, id: \.identifier) { v in
                            Text(v.name + (v.quality == .premium ? " · premium" : v.quality == .enhanced ? " · enhanced" : "")).tag(v.identifier)
                        }
                    }
                }
            }
            Button(speaker.speaking ? "Stop" : "Listen") {
                if speaker.speaking { speaker.stop(); return }
                let voice = AVSpeechSynthesisVoice(identifier: settings.systemVoice)
                speaker.speak(Greeting.text(for: voice?.language ?? Defaults.language)) {}
            }
        }
        // owner 28.11.2026: where macOS's voices are downloaded
        HStack {
            Text("More voices are downloaded in System Settings → Accessibility → Spoken Content → System voice → Manage Voices.")
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
            Link("Spoken Content…", destination: URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?SpokenContent")!)
                .font(.callout)
        }
        // owner 28.11.2026: a voice of his own — macOS's Personal Voice, made in System Settings
        HStack {
            Text(personalNote(found: !mine.isEmpty)).font(.caption).foregroundStyle(.secondary)
            Spacer()
            if personal == .notDetermined {
                Button("Allow…") {
                    AVSpeechSynthesizer.requestPersonalVoiceAuthorization { status in
                        DispatchQueue.main.async {
                            personal = status
                            Log.info("voice", "personal voice", ["status": status.rawValue])
                            tick += 1
                        }
                    }
                }
            }
            Link("Personal Voice…", destination: URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?PersonalVoice")!)
                .font(.callout)
        }
    }

    private func personalNote(found: Bool) -> String {
        let make = "You can make a voice that sounds like you: System Settings → Accessibility → Personal Voice, reading phrases aloud for about 15 minutes; macOS then prepares it on this Mac."
        switch personal {
        case .authorized:
            return found ? "Your Personal Voice is in the list above. " + "A new one: System Settings → Accessibility → Personal Voice."
                : make + " A ready voice shows in the list above."
        case .denied:
            return make + " Clodex is not allowed to use it: in Personal Voice, turn on «Allow applications to use your Personal Voice», then allow Clodex."
        case .unsupported:
            return "Personal Voice is not supported on this Mac."
        default:
            return make + " Then Allow lets Clodex speak with it."
        }
    }

    /// The voices on this Mac: not the hidden fallback ones macOS keeps for every language (super-compact) nor the
    /// novelty ones (Bells, Bubbles…); a Personal Voice once Clodex may use it.
    static func installedSystemVoices() -> [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { !$0.identifier.contains(".super-compact.") && !$0.voiceTraits.contains(.isNoveltyVoice) }
            .sorted { ($0.language, $0.name) < ($1.language, $1.name) }
    }

    /// The voices by language: the user's languages (System Settings' and the keyboard layouts') first, then the rest.
    struct LanguageVoices { let language: String; let voices: [AVSpeechSynthesisVoice] }
    static func byLanguage(_ voices: [AVSpeechSynthesisVoice]) -> [LanguageVoices] {
        let mine = Locale.preferredLanguages.map { String($0.prefix(2)) } + [Layouts.language ?? ""]
        let groups = Dictionary(grouping: voices, by: \.language)
        return groups.keys.sorted { a, b in
            let ia = mine.firstIndex(of: String(a.prefix(2))) ?? Int.max, ib = mine.firstIndex(of: String(b.prefix(2))) ?? Int.max
            return ia != ib ? ia < ib : languageName(a) < languageName(b)
        }.map { LanguageVoices(language: $0, voices: groups[$0]!) }
    }

    /// «Russian (Russia)» in English, as the whole interface is.
    static func languageName(_ id: String) -> String { Locale(identifier: "en").localizedString(forIdentifier: id) ?? id }

    @ViewBuilder private func moreModels(_ offered: [VoicePack]) -> some View {
        ForEach(offered, id: \.id) { voice in offeredRow(voice) }
        HStack {
            TextField("Add by link", text: $link, prompt: Text("https://… model.json"))
            Button("Download") {
                linkNote = "Downloading…"
                ModelDownloads.shared.voice(link: link.trimmingCharacters(in: .whitespaces)) { got in
                    if let got {
                        settings.voice = got.id
                        PiperVoice.downloadLanguageFiles(got.language)
                        if G2pPacks.supported(got.language) { settings.customSynthesis = true }
                        linkNote = "Added: \(got.name)."
                        link = ""
                    } else { linkNote = ModelDownloads.shared.progress[ModelDownloads.VOICE_LINK]?.text ?? "Not added." }
                }
            }
            .disabled(!link.hasPrefix("https://"))
        }
        if !linkNote.isEmpty { Text(linkNote).font(.caption).foregroundStyle(.secondary) }
        Text("Clodex's own voices (Piper), on this Mac. A voice of your own: its model.json link.")
            .font(.caption).foregroundStyle(.secondary)
    }

    private struct IdentifiedVoice: Identifiable { let voice: VoicePack; var id: String { voice.id } }

    private func language(_ v: VoicePack) -> String { Locale(identifier: "en").localizedString(forLanguageCode: v.language) ?? v.language }

    /// A voice on this Mac: chosen by a click, Listen, Delete.
    private func installedRow(_ voice: VoicePack) -> some View {
        let selected = voice.id == settings.voice
        return HStack(alignment: .firstTextBaseline) {
            Image(systemName: selected ? "largecircle.fill.circle" : "circle").foregroundStyle(selected ? Color.accentColor : .secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text("\(voice.name) · \(language(voice))")
                Text("\(SpeechStore.mb(voice.bytes)) · \(voice.license.isEmpty ? "its author's license" : voice.license)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if selected {
                Button(speaker.speaking ? "Stop" : "Listen") {
                    if speaker.speaking { speaker.stop() } else { speaker.speak(Self.sample(voice.id)) {} }
                }.buttonStyle(.link)
            }
            Button("Delete") { askDelete = voice }.buttonStyle(.link)
        }
        .contentShape(Rectangle())
        .onTapGesture { if !selected { settings.voice = voice.id } }
    }

    /// A catalog voice to download, its progress under it.
    private func offeredRow(_ voice: VoicePack) -> some View {
        let key = ModelDownloads.key(voice)
        let busy = downloads.busy(key)
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(voice.name) · \(language(voice))")
                    Text("\(SpeechStore.mb(voice.bytes)) · \(voice.license)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(busy ? "Cancel" : "Download") {
                    if busy { ModelDownloads.shared.cancel(key); return }
                    ModelDownloads.shared.install(voice) { got in
                        guard let got else { return }
                        PiperVoice.downloadLanguageFiles(got.language)
                        settings.voice = got.id
                        if Speaker.synthesisPossible && G2pPacks.supported(got.language) { settings.customSynthesis = true }
                    }
                }
                .disabled(!Speaker.synthesisPossible)
            }
            if let p = downloads.progress[key], busy || p.failed {
                if busy && p.total > 0 { ProgressView(value: Double(p.done), total: Double(max(p.total, 1))) }
                Text(p.text).font(.caption).foregroundStyle(p.failed ? .red : .secondary)
            }
        }
    }

    /// The Listen sample: the greeting in the voice's language.
    static func sample(_ voice: String) -> String {
        Greeting.text(for: VoiceStore.find(voice)?.language ?? VoiceStore.catalog.first { $0.id == voice }?.language ?? Defaults.language)
    }
}

/// General → Permissions (owner 28.11.2026: moved from the Speech tab, shown always): the microphone for
/// conversations and dictation, Accessibility for the keyboard's Shift gestures, 🎤 and pasting.
struct PermissionsSection: View {
    @State private var microphone = AVCaptureDevice.authorizationStatus(for: .audio)
    @State private var accessibility = AXIsProcessTrusted()
    private let trust = DistributedNotificationCenter.default().publisher(for: .init("com.apple.accessibility.api"))
    private let active = NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)

    var body: some View {
        LitSection("Permissions") {
            permission("Microphone", ok: microphone == .authorized,
                       state: microphone == .authorized ? "allowed" : microphone == .notDetermined ? "not asked yet" : "not allowed",
                       pane: "Privacy_Microphone",
                       ask: microphone == .notDetermined ? { AVCaptureDevice.requestAccess(for: .audio) { _ in recheck() } } : nil)
            permission("Accessibility", ok: accessibility, state: accessibility ? "allowed" : "not allowed",
                       pane: "Privacy_Accessibility", ask: nil)
            Text("The microphone is used only while you talk to Clodex or dictate. Accessibility lets Clodex catch 🎤, paste with ⌘V and use the Shift gestures. "
                 + "In password fields and with Secure Keyboard Entry (Terminal) macOS hides the keys: 🎤 starts macOS dictation there.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onReceive(trust) { _ in DispatchQueue.main.asyncAfter(deadline: .now() + 1) { recheck() } }
        .onReceive(active) { _ in recheck() }
        .onAppear { recheck() }
    }

    private func recheck() {
        DispatchQueue.main.async {
            microphone = AVCaptureDevice.authorizationStatus(for: .audio)
            accessibility = AXIsProcessTrusted()
            Dictation.shared.apply()
        }
    }

    private func permission(_ name: String, ok: Bool, state: String, pane: String, ask: (() -> Void)?) -> some View {
        HStack {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle").foregroundStyle(ok ? .green : .orange)
            Text(name)
            Text(state).foregroundStyle(.secondary)
            Spacer()
            if let ask, !ok { Button("Ask…", action: ask) }
            Button("Open Settings…") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { NSWorkspace.shared.open(url) }
            }
        }
    }
}
