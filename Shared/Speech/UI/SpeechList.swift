import AVFoundation
import SwiftUI

/// The rows of the speech lists shared by the Mac app and the iPhone app (owner 30.11.2026: the recognizers' and the
/// voices' lists are the same on both, one component for them): a model or voice on the device (chosen by a click,
/// its links), one offered for download (its sample before downloading, Download / Update / Cancel as links, the
/// progress under it), the link field (Add by link). Each app keeps its own frame around them (the Mac's grouped Form,
/// the iPhone's cards) and gives its look through SpeechListStyle.
struct SpeechListStyle {
    var title: Font = .body
    var detail: Font = .caption
    var link: Font = .body
    var ink: Color = .primary
    var muted: Color = .secondary
    /// Download, Listen; Delete takes destructive.
    var action: Color = .accentColor
    var destructive: Color = .accentColor
    var failure: Color = .red
    var radio: Color = .accentColor
    var radioSize: CGFloat? = nil
    /// A row's ground and outline (nil: none, as in the Mac's Form), a chosen row's.
    var ground: Color? = nil
    var chosenGround: Color? = nil
    var outline: Color? = nil
    var chosenOutline: Color? = nil
    var minRowHeight: CGFloat = 0
    /// Inside a row's ground, before its minimum height (the iPhone: 4 above and below, 8 at the end).
    var rowPadding = EdgeInsets()
    /// The radio's column (nil: as wide as the radio) and the gap between a row's parts.
    var radioWidth: CGFloat? = nil
    var rowSpacing: CGFloat = 8
    /// Add by link's text field: its font and, on the iPhone, its ground and outline (nil: the platform's field).
    var fieldFont: Font = .body
    var fieldGround: Color? = nil
    var fieldOutline: Color? = nil
    /// The sample's link while it is still and while it plays.
    var listen = "Listen"
    var stop = "Stop"
}

private struct SpeechListStyleKey: EnvironmentKey { static let defaultValue = SpeechListStyle() }

extension EnvironmentValues {
    var speechListStyle: SpeechListStyle {
        get { self[SpeechListStyleKey.self] }
        set { self[SpeechListStyleKey.self] = newValue }
    }
}

/// A link: Download, Cancel, Update, Listen, Delete (owner 30.11.2026: Download a link, as Delete and Listen are).
struct SpeechLink: View {
    @Environment(\.speechListStyle) private var style
    let label: String
    var destructive = false
    let action: () -> Void

    init(_ label: String, destructive: Bool = false, action: @escaping () -> Void) {
        self.label = label
        self.destructive = destructive
        self.action = action
    }

    var body: some View {
        #if os(macOS)
        Button(label, action: action).buttonStyle(.link).font(style.link)
        #else
        Button(action: action) {
            Text(label).font(style.link).foregroundColor(destructive ? style.destructive : style.action)
                .padding(.horizontal, 8).frame(minHeight: 44)
        }
        .buttonStyle(.plain)
        #endif
    }
}

/// A model or voice on the device: the radio, its name, details and a warning; a click chooses it; its links at the end.
struct SpeechChoiceRow<Trailing: View>: View {
    @Environment(\.speechListStyle) private var style
    let title: String
    let details: [String]
    var warning: String? = nil
    let selected: Bool
    let choose: () -> Void
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .center, spacing: style.rowSpacing) {
            Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                .font(style.radioSize.map { .system(size: $0) } ?? .body)
                .foregroundColor(selected ? style.radio : style.muted)
                .frame(width: style.radioWidth)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(style.title).foregroundColor(style.ink)
                ForEach(details.filter { !$0.isEmpty }, id: \.self) { Text($0).font(style.detail).foregroundColor(style.muted) }
                if let warning { Text(warning).font(style.detail).foregroundColor(style.failure) }
            }
            Spacer(minLength: 0)
            trailing()
        }
        .padding(style.rowPadding)
        .frame(minHeight: style.minRowHeight)
        .background(RoundedRectangle(cornerRadius: 9).fill((selected ? style.chosenGround : style.ground) ?? .clear))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke((selected ? style.chosenOutline : style.outline) ?? .clear))
        .contentShape(Rectangle())
        .onTapGesture { if !selected { choose() } }
    }
}

/// A model or voice to download: its name and details, its sample (a voice's recording, played before downloading),
/// the download's link and its progress under it.
struct SpeechOfferRow: View {
    @Environment(\.speechListStyle) private var style
    let title: String
    let details: [String]
    var sample: SpeechModel.File? = nil
    /// The progress key (ModelDownloads.key): Cancel while it runs.
    let key: String
    /// Download, or Update when an older build of it is on the device.
    var label = "Download"
    var enabled = true
    let download: () -> Void

    var body: some View {
        let busy = ModelDownloads.shared.busy(key)
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(style.title).foregroundColor(style.ink)
                    ForEach(details.filter { !$0.isEmpty }, id: \.self) { Text($0).font(style.detail).foregroundColor(style.muted) }
                }
                Spacer(minLength: 0)
                if let sample {
                    SpeechLink(SamplePlayer.playing == sample.url ? style.stop : style.listen) { SamplePlayer.toggle(sample) }
                }
                SpeechLink(busy ? "Cancel" : label) {
                    if busy { ModelDownloads.shared.cancel(key) } else { download() }
                }
                .disabled(!enabled && !busy)
            }
            SpeechProgress(key: key)
        }
    }
}

/// A download's progress: the bar while it runs, its line (a failure in red) until it ends well.
struct SpeechProgress: View {
    @Environment(\.speechListStyle) private var style
    let key: String

    var body: some View {
        let busy = ModelDownloads.shared.busy(key)
        if let p = ModelDownloads.shared.progress[key], busy || !(p.finished && !p.failed && p.text.hasSuffix("ready")) {
            VStack(alignment: .leading, spacing: 2) {
                if busy && p.total > 0 { ProgressView(value: Double(p.done), total: Double(max(p.total, 1))).tint(style.action) }
                Text(p.text).font(style.detail).foregroundColor(p.failed ? style.failure : style.muted)
            }
        }
    }
}

/// Add by link: a model.json's address and its Download link (Cancel while it runs), the progress under it.
struct SpeechLinkField: View {
    @Environment(\.speechListStyle) private var style
    let hint: String
    @Binding var text: String
    /// ModelDownloads.LINK or VOICE_LINK.
    let key: String
    let download: (String) -> Void

    var body: some View {
        let busy = ModelDownloads.shared.busy(key)
        let link = text.trimmingCharacters(in: .whitespaces)
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                field
                SpeechLink(busy ? "Cancel" : "Download") {
                    if busy { ModelDownloads.shared.cancel(key) } else { download(link) }
                }
                .disabled(!busy && !link.hasPrefix("https://"))
            }
            SpeechProgress(key: key)
        }
    }
}

extension SpeechLinkField {
    /// A URL field: never capitalized or corrected on the iPhone, with the app's ground and outline when it gives them.
    @ViewBuilder var field: some View {
        let plain = TextField("Add by link", text: $text, prompt: Text(hint)).font(style.fieldFont).foregroundColor(style.ink)
        #if os(iOS)
        let url = plain.textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
        #else
        let url = plain
        #endif
        if style.fieldGround != nil || style.fieldOutline != nil {
            url.textFieldStyle(.plain)
                .padding(.horizontal, 10).frame(minHeight: 44)
                .background(RoundedRectangle(cornerRadius: 8).fill(style.fieldGround ?? .clear))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(style.fieldOutline ?? .clear))
        } else {
            url
        }
    }
}

/// The line under More models / More voices: the download running, or how many are offered.
enum SpeechOffers {
    static func summary(_ keys: [String], one: String, many: String, place: String) -> String {
        let running = keys.filter { ModelDownloads.shared.busy($0) }
        if running.count == 1 { return ModelDownloads.shared.progress[running[0]]?.text ?? "Downloading…" }
        if running.count > 1 { return "Downloading \(running.count) \(many)…" }
        if keys.isEmpty { return "Add one by a link" }
        return "\(keys.count) \(keys.count == 1 ? one : many)\(place), or add one by a link"
    }
}

/// A catalog voice's recording, streamed (its mirror when the source does not play): heard before the voice is
/// downloaded. SpeechStore.changed tells the lists to draw the link again.
enum SamplePlayer {
    /// Set by the app: what to do before a sample plays (the iPhone: the sound route, the app's own speech stopped).
    static var before: () -> Void = {}
    static var volume: () -> Float = { 1 }
    private static var player: AVPlayer?
    private static var observers: [NSObjectProtocol] = []
    private(set) static var playing: String?

    static func toggle(_ file: SpeechModel.File) {
        let again = playing == file.url
        stop()
        if again { return }
        before()
        playing = file.url
        play([file.url, file.mirror].compactMap { $0 }.compactMap(URL.init(string:)))
        NotificationCenter.default.post(name: SpeechStore.changed, object: nil)
    }

    private static func play(_ sources: [URL]) {
        guard let url = sources.first else { stop(); return }
        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        player.volume = volume()
        Self.player = player
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = [
            NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { _ in stop() },
            NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { _ in
                if Self.player === player { play(Array(sources.dropFirst())) }
            },
        ]
        player.play()
    }

    static func stop() {
        guard player != nil || playing != nil else { return }
        player?.pause()
        player = nil
        playing = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        NotificationCenter.default.post(name: SpeechStore.changed, object: nil)
    }
}
