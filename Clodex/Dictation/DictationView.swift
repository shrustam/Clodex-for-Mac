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
            // owner 27.11.2026: the conversation first, then the recognizer and the voice
            LitSection("Conversation") {
                TextField("Stop words", text: $settings.stopWords, prompt: Text(StopWords.DEFAULT))
                Text("Said at the end of a phrase, a stop word sends what you said to Clodex. Variants separated by «;»; the first one shows in the bubble.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Metronome while Clodex thinks", isOn: $settings.metronome)
                if let p = talk.problem { Text(p).font(.callout).foregroundStyle(.red) }
            }
            // owner 27.11.2026: the switch and its model in one section — they are one setting
            LitSection("Recognizer") {
                // owner 28.11.2026: macOS's own recognizer or a model on this Mac, for conversations and the
                // dictation alike; the models are chosen only on the model's side
                // owner 28.11.2026: a switch as Use Custom Synthesis; off — macOS's own recognizer, and no models shown
                Toggle("Use Custom Recognizer", isOn: $dictation.enabled)
                Text(dictation.enabled
                     ? "Conversations and the dictation are recognized on this Mac by the model below."
                     : Conversation.systemRecognizer != nil
                        ? "Off: macOS's own on-device recognizer, in the language of your keyboard layout (else your system's), for conversations and the dictation."
                        : "Off: macOS has no on-device recognizer for your language — a conversation downloads a model, and the dictation needs this switch on.")
                    .font(.callout).foregroundStyle(.secondary)
                if dictation.enabled {
                    let models = SpeechStore.downloaded()
                    if models.isEmpty {
                        Text(Conversation.systemRecognizer != nil
                             ? "No model on this Mac yet: download one below. Until then conversations and the dictation use macOS's recognizer."
                             : "No model on this Mac yet: download one below.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    ForEach(models, id: \.id) { model in engineRow(model, selected: model.id == chosen.id) }
                    DisclosureGroup(isExpanded: Binding(get: { more ?? models.isEmpty }, set: { more = $0 })) { moreModels() }
                        label: {
                            // the whole row opens it, not only the small arrow (owner 27.11.2026)
                            Text("More models").font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle()).onTapGesture { withAnimation { more = !(more ?? models.isEmpty) } }
                        }
                }
            }
            LitSection("Dictation") {
                // owner 28.11.2026: replacing macOS's dictation is a setting of its own; it uses the recognizer above
                Toggle("Replace macOS dictation", isOn: Binding(
                    get: { dictation.replaceSystem && keyboard.trusted },
                    set: { on in
                        if on && !KeyboardSwitch.allowed("Replacing macOS dictation") { return }
                        dictation.replaceSystem = on
                    }))
                // owner 28.11.2026: where macOS's own dictation (its keys, language, microphone) is set
                Link("macOS's dictation settings: System Settings → Keyboard → Dictation",
                     destination: URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension?Dictation")!)
                    .font(.caption)
                let taken = DictationShortcut.taken
                Text(dictation.replaceSystem && !dictation.engineReady
                     ? "Not working yet: the recognizer above cannot recognize, so your dictation keys stay macOS's."
                     : dictation.replaceSystem
                     ? "Your dictation keys start Clodex's dictation with the recognizer above: each phrase is pasted where the cursor is; the same key again stops it, or silence (below). Clodex takes from macOS:\n" + taken.map { "• " + $0 }.joined(separator: "\n")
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
                    if let p = dictation.problem ?? (dictation.engineReady ? nil : state(chosen)) {
                        Text(p).font(.callout).foregroundStyle(.red)
                    } else { Text(state(chosen)).font(.callout) }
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
        let title = model.name
        let details = [model.language, "on this Mac", SpeechStore.mb(SpeechStore.size(model)), model.license]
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
                    if let got { SpeechStore.choose(got.id); link = "" }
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
                    Text(model.language + (model.id == Self.DEFAULT ? " — matches your Mac's language" : "")).bold()
                    Text("\(model.name) · \(SpeechStore.mb(model.downloadBytes)) · \(model.license)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(busy ? "Cancel" : "Download") {
                    if busy { ModelDownloads.shared.cancel(key); return }
                    guard let json = Cli.catalogJson(model.id) else { return }
                    ModelDownloads.shared.install(model, json: json) { got in if let got { SpeechStore.choose(got.id) } }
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

/// Speech → Use Custom Synthesis (owner 27.11.2026): Clodex's own Piper voice,
/// chosen from the catalog, downloaded with its pronunciation pack and stress files; off — macOS's own voice.
struct VoiceSection: View {
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var speaker = Speaker.shared
    @State private var link = ""
    @State private var linkNote = ""

    /// The installed voices (the catalog's and ones added by link) and the catalog's others.
    private var voices: [VoicePack] {
        let installed = VoiceStore.all()
        return installed + VoiceStore.catalog.filter { c in !installed.contains { $0.id == c.id } }
    }

    var body: some View {
        LitSection("Voice") {
            Toggle("Use Custom Synthesis", isOn: Binding(get: { settings.customSynthesis && Speaker.synthesisPossible },
                                                        set: { settings.customSynthesis = $0 && Speaker.synthesisPossible }))
                .disabled(!Speaker.synthesisPossible)
            if !Speaker.synthesisPossible {
                Text("Not available in this build yet: Piper's voices need pronunciation packs, which have no public download yet. macOS's voice speaks.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            // owner 28.11.2026: one speed for macOS's voice and Piper, here rather than in System Settings
            LabeledContent("Speed") {
                HStack {
                    Slider(value: $settings.speechRate, in: Settings.speechRates, step: 0.1)
                    Text(String(format: "%.1f×", settings.speechRate)).monospacedDigit().frame(width: 36, alignment: .trailing)
                }
            }
            if settings.customSynthesis {
                Picker("Voice", selection: $settings.voice) {
                    ForEach(voices, id: \.id) { v in
                        Text("\(v.name) · \(Locale.current.localizedString(forLanguageCode: v.language) ?? v.language)").tag(v.id)
                    }
                }
                HStack {
                    Text(speaker.ready ? "Ready on this Mac." : (speaker.status.isEmpty ? "Downloads the first time Clodex speaks." : speaker.status))
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if !speaker.ready { Button("Download") { speaker.prepare() } }
                    // owner 27.11.2026: pressed again, it stops the sample
                    Button(speaker.speaking ? "■ Stop" : "▶ Listen") {
                        if speaker.speaking { speaker.stop() } else { speaker.speak(Self.sample(settings.voice)) {} }
                    }
                }
                HStack {
                    TextField("Add by link", text: $link, prompt: Text("https://… model.json"))
                    Button("Add") {
                        linkNote = "Downloading…"
                        ModelDownloads.shared.voice(link: link.trimmingCharacters(in: .whitespaces)) { got in
                            if let got {
                                settings.voice = got.id
                                PiperVoice.downloadLanguageFiles(got.language)
                                linkNote = "Added: \(got.name)."
                                link = ""
                            } else { linkNote = ModelDownloads.shared.progress[ModelDownloads.VOICE_LINK]?.text ?? "Not added." }
                        }
                    }
                    .disabled(!link.hasPrefix("https://"))
                }
                if !linkNote.isEmpty { Text(linkNote).font(.caption).foregroundStyle(.secondary) }
                Text("Clodex's own voice (Piper), on this Mac. A voice of your own: its model.json link. Until a voice is ready, and wherever a language has no pronunciation pack, macOS's voice speaks.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                // owner 27.11.2026: without Custom Synthesis, a choice of macOS's own voices
                Picker("macOS voice", selection: $settings.systemVoice) {
                    Text("The system's default for the language").tag("")
                    ForEach(Self.systemVoices, id: \.identifier) { v in
                        Text("\(v.name) · \(Locale.current.localizedString(forIdentifier: v.language) ?? v.language)\(v.quality == .enhanced || v.quality == .premium ? " · enhanced" : "")")
                            .tag(v.identifier)
                    }
                }
                HStack {
                    Text("More voices: System Settings → Accessibility → Spoken Content → System voice → Manage Voices.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(speaker.speaking ? "■ Stop" : "▶ Listen") {
                        if speaker.speaking { speaker.stop(); return }
                        let voice = AVSpeechSynthesisVoice(identifier: settings.systemVoice)
                        speaker.speak(Greeting.text(for: voice?.language ?? Defaults.language)) {}
                    }
                }
            }
        }
        .onChange(of: settings.voice) { _, _ in speaker.voiceChanged() }
        .onAppear { if settings.customSynthesis && !Speaker.synthesisPossible { settings.customSynthesis = false } }
    }

    static let systemVoices = AVSpeechSynthesisVoice.speechVoices()
        .sorted { ($0.language, $0.name) < ($1.language, $1.name) }

    /// The Listen sample: the greeting in the voice's language.
    static func sample(_ voice: String) -> String {
        Greeting.text(for: VoiceStore.catalog.first { $0.id == voice }?.language ?? Defaults.language)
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
