import AppKit
import Combine
import QuartzCore
import SwiftUI

/// The dialog's look (owner 27.11.2026, variant A «Glass» of five mock-ups): macOS's frosted glass with a light tint of
/// the icon's two colors — Clodex's cyan, the user's orange — and a thin bar of that color on the speaker's side, so the
/// bubbles stand apart from white windows without being dark.
enum BubbleColor {
    static let cyan = Color(red: 0.18, green: 0.78, blue: 0.88)          // the bar, the edge
    static let accent = Color(red: 0.04, green: 0.61, blue: 0.71)        // text in cyan: the phrase being heard, Correct
    static let user = Color(red: 1, green: 0.55, blue: 0.2)               // the user's bar, Send
    static let text = Color(red: 0.06, green: 0.15, blue: 0.18)
    static let userText = Color(red: 0.29, green: 0.14, blue: 0.02)
    static let clodexTint = Color(red: 0.90, green: 0.96, blue: 0.98).opacity(0.55)
    static let speakingTint = Color(red: 0.84, green: 0.94, blue: 0.97).opacity(0.65)
    static let userTint = Color(red: 1, green: 0.93, blue: 0.87).opacity(0.7)
}

/// macOS's frosted glass behind a view: it blurs what is behind the window (the panels are never key, so it stays active).
struct Glass: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .popover
        v.blendingMode = .behindWindow
        v.state = .active
        v.appearance = NSAppearance(named: .aqua)
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

extension View {
    /// A glass bubble: blur, the speaker's tint, a thin bar on the speaker's side, a hairline edge and a soft shadow.
    func glassBubble(radius: CGFloat = 14, tint: Color, bar: Color, barOnRight: Bool = false, shadow: Bool = true) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(
            ZStack(alignment: barOnRight ? .trailing : .leading) {
                Glass()
                tint
                bar.frame(width: 3)
            }
            .clipShape(shape)
            .overlay(shape.stroke(Color.black.opacity(0.16), lineWidth: 0.5))
            .shadow(color: .black.opacity(shadow ? 0.18 : 0), radius: 9, y: 4)
        )
    }
}

/// The subtitles bubble: the draft (editable, owner 27.11.2026), what Clodex says, or a notice.
struct BubbleView: View {
    @EnvironmentObject var talk: Conversation
    @EnvironmentObject var stack: StackModel
    @ObservedObject private var settings = Settings.shared
    /// The window's scale (DialogScale): the bubble's text grows with it (owner 30.11.2026).
    private var k: CGFloat { stack.scale }
    @ObservedObject private var speaker = Speaker.shared

    var body: some View {
        if let notice = talk.notice, !talk.active { noticeBody(notice) } else { talkBody }
    }

    /// A notice whole (owner 30.11.2026: «texts in the bubble are not to be cut»): as wide as its words up to the
    /// window's room, then taller.
    private func noticeBody(_ text: String) -> some View {
        let w = Self.width(text, scale: k, room: max(100, DialogScale.width - FloatingUI.SIZE - FloatingUI.SIDE_GAP - 39))
        return HStack(spacing: 7) {
            Circle().fill(Color.orange).frame(width: 8, height: 8)
            Text(text).font(.system(size: 13 * k)).fixedSize(horizontal: false, vertical: true).frame(width: w, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .frame(height: FloatingUI.SIZE + stack.bubbleExtra)
        .foregroundStyle(BubbleColor.text)
        .glassBubble(tint: BubbleColor.clodexTint, bar: .orange)
        .padding(.vertical, 10)
        .fixedSize(horizontal: true, vertical: false)
        .environment(\.colorScheme, .light)
        .onChange(of: text + " \(k) \(w)", initial: true) { _, _ in
            FloatingUI.shared.fitBubble(Self.extra(text, width: w, scale: k))
        }
    }

    // owner 28.11.2026: the empty draft says both ways in — typing and talking
    private var placeholder: String { talk.active ? "Listening…" : "Type a request, or click the round button to talk…" }

    /// The text part's width: the text's own width on one line (owner 30.11.2026: «bounded only by the text in it»,
    /// no 160 pt at least), at most what the window leaves beside the button and the bubble's buttons («the bubble
    /// no wider than the window»).
    private func width(_ text: String) -> CGFloat { Self.width(text, scale: k, room: room) }

    static func width(_ text: String, scale k: CGFloat, room: CGFloat) -> CGFloat {
        let w = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 14 * k)]).width + 24
        return min(room, w)
    }

    /// The text's room in the window: its width less the button and its gap, the bubble's padding and what stands
    /// beside the text (pictures, the bubble's buttons).
    private var room: CGFloat { room(buttons: talk.state == .listening && drafted ? (column ? 38 : 3 * 38) : 0) }

    private func room(buttons: CGFloat) -> CGFloat {
        let listening = talk.state == .listening
        let pictures = listening ? CGFloat(talk.images.count) * 52 : 0
        return max(100, DialogScale.width - FloatingUI.SIZE - FloatingUI.SIDE_GAP - 24 - pictures - buttons)
    }

    /// The draft's three buttons one above the other in the bubble's bottom corner, once the bubble is tall enough
    /// for them (owner 30.11.2026: «in a tall bubble the row of buttons takes too much room; in a wide one it looks
    /// good»). Judged by the height the draft needs with the buttons in a column, so the wider text it gets then
    /// cannot bring the row back.
    private var column: Bool {
        guard talk.state == .listening && drafted else { return false }
        let w = Self.width(fitted, scale: k, room: room(buttons: 38))
        return FloatingUI.SIZE + Self.extra(fitted, width: w, scale: k) >= Self.COLUMN
    }

    /// The bubble's height the column of three buttons needs: their 26 pt each, two gaps of 6 and 8 pt above and below.
    static let COLUMN: CGFloat = 106

    /// The draft's three buttons (clear, correct, send) by one rule (owner 30.11.2026: «all three only when there is
    /// text»): words in the draft other than spaces and the stop word, a pasted picture (cleared or sent alone),
    /// or a correction running (its spinner cancels it).
    private var drafted: Bool {
        !StopWords.strip(talk.pending + talk.partial).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !talk.images.isEmpty || talk.correcting
    }

    @ViewBuilder private var talkBody: some View {
        let listening = talk.state == .listening
        HStack(spacing: 8) {
            if listening && !talk.images.isEmpty {
                ForEach(Array(talk.images.enumerated()), id: \.offset) { i, image in PictureChip(image: image) { talk.detach(i) } }
            }
            VStack(alignment: .leading, spacing: 2) {
                switch talk.state {
                case .listening:
                    // an empty draft shows a hint in a paler color (owner 27.11.2026: an empty bubble said nothing)
                    let empty = talk.pending.isEmpty && talk.partial.isEmpty
                    DraftEditor(talk: talk, size: 14 * k).frame(width: width(empty ? placeholder : talk.pending + talk.partial), height: Self.textRoom(stack.bubbleExtra, scale: k))
                        .overlay(alignment: .topLeading) {
                            if empty {
                                Text(placeholder).font(.system(size: 14 * k)).foregroundStyle(BubbleColor.accent.opacity(0.7))
                                    .lineLimit(2).allowsHitTesting(false)
                            }
                        }
                    // owner 29.11.2026: the button's hint lives here, not in a tooltip over the dialog
                    Text(talk.active ? "say «\(StopWords.first)» to send"
                                     : "⌘V adds a picture · right click the button — menu · drag it — move")
                        .font(.system(size: 10.5 * k)).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                        .frame(minWidth: width(empty ? placeholder : talk.pending + talk.partial), alignment: .leading)
                case .thinking:
                    Text(talk.asked).font(.system(size: 14 * k)).fixedSize(horizontal: false, vertical: true)
                        .frame(width: width(talk.asked), alignment: .leading)
                    Text("thinking…").font(.system(size: 10.5 * k)).foregroundStyle(.secondary)
                case .speaking:
                    // the piece being said, as subtitles (owner 28.11.2026), not the whole answer cut at its head
                    let line = speaker.subtitle.isEmpty ? talk.reply : speaker.subtitle
                    // owner 30.11.2026: no words cut — wider first (up to 560 pt), then taller, as the draft grows
                    Text(Linked.text(line)).font(.system(size: 14 * k)).fixedSize(horizontal: false, vertical: true)
                        .frame(width: width(line), alignment: .leading)
                    // owner 29.11.2026: a notice or a question told shows when it came, in the hint's dress (shown, not
                    // said), in the bottom corner on the button's side: the bubble's other edge moves as the words go by
                    // owner 30.11.2026: the bell or the question's icon stands by that time, not at the bubble's left
                    // where it took the words' room
                    if let received = talk.received {
                        HStack(spacing: 4) {
                            if let icon = talk.receivedIcon {
                                Image(systemName: icon).font(.system(size: 10.5 * k)).foregroundStyle(BubbleColor.cyan)
                            }
                            Text(received).foregroundStyle(.secondary)
                        }
                        .font(.system(size: 10.5 * k)).lineLimit(1).fixedSize()
                        // owner 30.11.2026: in the bottom right corner, whichever side the button is on
                        .frame(minWidth: width(line), alignment: .trailing)
                    }
                }
            }
            if listening && drafted {   // the three by one rule: drafted
                if column {
                    VStack(spacing: 6) { draftButtons }.frame(maxHeight: .infinity, alignment: .bottom).padding(.vertical, 8)
                } else {
                    HStack(spacing: 8) { draftButtons }
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: FloatingUI.SIZE + stack.bubbleExtra)
        .foregroundStyle(BubbleColor.text)
        .glassBubble(tint: talk.state == .speaking ? BubbleColor.speakingTint : BubbleColor.clodexTint, bar: BubbleColor.cyan)
        .padding(.vertical, 10)
        .fixedSize(horizontal: true, vertical: false)
        .environment(\.colorScheme, .light)
        .onHover { FloatingUI.shared.bubbleHover($0) }
        .onChange(of: fitted + (talk.state == .speaking && talk.received != nil ? "\u{1}" : "") + "\(k) \(room)", initial: true) { _, _ in
            // a notice's «when it came» line under the words while it is said
            let received: CGFloat = talk.state == .speaking && talk.received != nil ? 15 * k : 0
            FloatingUI.shared.fitBubble(Self.extra(fitted, width: width(fitted), scale: k) + received)
        }
    }

    /// Clear, correct and send, in a row or in a column (column).
    @ViewBuilder private var draftButtons: some View {
        IconButton(symbol: "xmark", title: "Clear the draft", enabled: true, primary: false) { talk.clearDraft() }
        // owner 30.11.2026: a click turns auto-correct on or off (lit while on); a right click (and ⇧↩) is what
        // the click was — correct now (27.11.2026: a spinner while the corrector works, pressed — cancels; then
        // it gives the draft back)
        IconButton(symbol: talk.beforeCorrection == nil ? "wand.and.stars" : "arrow.uturn.backward",
                   title: "Auto-correct " + (settings.autoCorrect ? "on" : "off") + ": click to turn it " + (settings.autoCorrect ? "off" : "on")
                       + " · right click — " + (talk.correcting ? "cancel the correction" : talk.beforeCorrection == nil ? "correct now" : "undo the correction") + "  ⇧↩",
                   enabled: true, primary: false, busy: talk.correcting, lit: settings.autoCorrect,
                   secondary: talk.correcting || talk.canCorrect || talk.beforeCorrection != nil ? { talk.correct() } : nil) {
            settings.autoCorrect.toggle()
            Log.info("bubble", "auto-correct", ["on": settings.autoCorrect])
        }
        IconButton(symbol: "arrow.right", title: "Send  ↩", enabled: true, primary: true) { talk.send() }
    }

    /// The text the bubble's height is fitted to: the draft while listening, the request while thinking, the piece
    /// being said while speaking (owner 30.11.2026: its words were cut at two lines).
    private var fitted: String {
        switch talk.state {
        case .listening: talk.pending + talk.partial
        case .thinking: talk.asked
        case .speaking: speaker.subtitle.isEmpty ? talk.reply : speaker.subtitle
        }
    }

    /// What the button's height holds at the normal size: two lines and the hint under them; the hint's own height.
    static let ROOM: CGFloat = 51, HINT: CGFloat = 15

    /// The height a text needs beyond the button's at the width it is shown with: one line at least and the hint under
    /// it (owner 30.11.2026: room for a second line made the empty draft taller than the button), scaled with the window.
    static func extra(_ text: String, width: CGFloat, scale k: CGFloat = 1) -> CGFloat {
        var box = 18 * k
        if !text.isEmpty {
            let r = (text as NSString).boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude),
                                                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                    attributes: [.font: NSFont.systemFont(ofSize: 14 * k)])
            box = max(box, ceil(r.height) + 2)
        }
        return max(0, box + HINT * k - ROOM)
    }

    /// The text's height in a bubble that is `extra` taller than the button: all of it but the hint.
    static func textRoom(_ extra: CGFloat, scale k: CGFloat) -> CGFloat { ROOM + extra - HINT * k }
}

/// The answers the model offered (offer_choices) as small buttons: a click sends one as the owner's answer (owner
/// 30.11.2026; first in the bubble, then in a footer under the dialog, then under their question in the dialog's own
/// list while it is the last line, the dialog hidden shrunk to it: HistoryView, FloatingUI.choicesLine).
/// Buttons that do not fit side by side go on to the next row (owner 30.11.2026: «several buttons, or a long text on
/// one, go on to the next line»), counted here by the labels' widths, so the panel knows the height before drawing.
struct ChoiceRow: View {
    static let ROW: CGFloat = 28, GAP: CGFloat = 6, PAD: CGFloat = 6
    static let font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
    @ObservedObject var talk: Conversation
    let width: CGFloat

    /// The room for the buttons in a bar `bar` wide (its sides' padding off).
    static func room(_ bar: CGFloat) -> CGFloat { bar - 24 }
    static func buttonWidth(_ option: String) -> CGFloat {
        ceil((option as NSString).size(withAttributes: [.font: font]).width) + 20
    }
    /// The answers in rows that fit `width`; a button wider than a row has a row of its own (its label cut).
    static func rows(_ options: [String], width: CGFloat) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], used: CGFloat = 0
        for o in options {
            let w = min(buttonWidth(o), width)
            if !row.isEmpty, used + GAP + w > width { rows.append(row); row = []; used = 0 }
            used += (row.isEmpty ? 0 : GAP) + w
            row.append(o)
        }
        if !row.isEmpty { rows.append(row) }
        return rows
    }
    static func height(_ options: [String], width: CGFloat) -> CGFloat {
        let n = rows(options, width: width).count
        return n == 0 ? 0 : CGFloat(n) * ROW + CGFloat(n - 1) * 4 + PAD
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(Self.rows(talk.choices, width: width).enumerated()), id: \.offset) { _, row in
                HStack(spacing: Self.GAP) {
                    ForEach(row, id: \.self) { option in
                        Button { talk.choose(option) } label: {
                            Text(option).font(Font(Self.font)).lineLimit(1).truncationMode(.tail)
                                .padding(.horizontal, 10).frame(height: Self.ROW - 4)
                                .foregroundStyle(option == talk.choices.first ? Color.white : BubbleColor.accent)
                                // owner 30.11.2026: an opaque face (the light one was see-through, lost on the screen behind),
                                // an edge and a shadow, as the bubbles have
                                .background(Capsule().fill(option == talk.choices.first ? BubbleColor.accent : Color.white))
                                .overlay(Capsule().strokeBorder(BubbleColor.cyan, lineWidth: option == talk.choices.first ? 0 : 1.2))
                                .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .frame(maxWidth: width, alignment: .leading)
                        .fixedSize(horizontal: Self.buttonWidth(option) <= width, vertical: true)
                        .accessibilityLabel(option)
                    }
                }
                .frame(height: Self.ROW)
            }
        }
    }
}

/// The draft as an editable text: typing changes it, the cursor's place is where new speech goes in.
struct DraftEditor: NSViewRepresentable {
    @ObservedObject var talk: Conversation
    /// The font's size: the window's scale (DialogScale).
    var size: CGFloat = 14

    func makeCoordinator() -> Coordinator { Coordinator(talk) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.borderType = .noBorder
        let text = DraftTextView()
        text.talk = talk
        text.font = .systemFont(ofSize: size)
        text.textColor = NSColor(BubbleColor.text)
        text.insertionPointColor = NSColor(BubbleColor.accent)
        text.drawsBackground = false
        text.isRichText = false
        text.allowsUndo = true
        text.textContainerInset = .zero
        text.textContainer?.lineFragmentPadding = 0
        text.textContainer?.widthTracksTextView = true
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.delegate = context.coordinator
        text.string = talk.pending
        scroll.documentView = text
        return scroll
    }

    /// The draft with the phrase still being said shown in its place (owner 27.11.2026: in the text itself, as before,
    /// not on a line below): where the next piece goes in — the selection (it looks replaced), the cursor, or the end —
    /// in cyan; the owner's selection is kept as it was and typing waits for the phrase.
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let text = scroll.documentView as? NSTextView else { return }
        let c = context.coordinator
        let focused = text.window?.firstResponder === text
        let shown = (talk.pending, talk.partial, focused ? talk.selection : nil)
        if c.size != size {   // the window scaled: the text drawn again at the new size
            c.size = size
            c.last = nil
            text.font = .systemFont(ofSize: size)
            text.textStorage?.setAttributedString(NSAttributedString(string: ""))
        }
        guard c.last.map({ $0 != shown }) ?? true else { return }
        c.last = shown
        c.rendering = true
        defer { c.rendering = false }
        let pending = talk.pending as NSString
        let font = NSFont.systemFont(ofSize: size)
        let plain: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor(BubbleColor.text)]

        if talk.partial.isEmpty {
            if text.string != talk.pending || text.textStorage?.length != pending.length {
                text.textStorage?.setAttributedString(NSAttributedString(string: talk.pending, attributes: plain))
            }
            if let r = shown.2 {
                let at = min(r.location, pending.length)
                text.setSelectedRange(NSRange(location: at, length: min(r.length, pending.length - at)))
            } else {
                text.scrollToEndOfDocument(nil)
            }
            return
        }
        var r = shown.2 ?? NSRange(location: pending.length, length: 0)
        if NSMaxRange(r) > pending.length { r = NSRange(location: pending.length, length: 0) }
        let before = pending.substring(to: r.location), after = pending.substring(from: NSMaxRange(r))
        let lead = before.isEmpty || before.hasSuffix(" ") ? "" : " "
        let trail = after.isEmpty || after.hasPrefix(" ") ? "" : " "
        let heard = NSMutableAttributedString(string: before + lead, attributes: plain)
        heard.append(NSAttributedString(string: talk.partial, attributes: [.font: font, .foregroundColor: NSColor(BubbleColor.accent)]))
        heard.append(NSAttributedString(string: trail + after, attributes: plain))
        text.textStorage?.setAttributedString(heard)
        let end = (before + lead + talk.partial as NSString).length
        text.scrollRangeToVisible(NSRange(location: end, length: 0))
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        let talk: Conversation
        /// What the text view shows (draft, phrase being said, selection) and whether this view is changing it.
        var last: (String, String, NSRange?)?
        var size: CGFloat = 0
        var rendering = false
        init(_ talk: Conversation) { self.talk = talk }
        func textDidChange(_ note: Notification) {
            guard !rendering, talk.partial.isEmpty, let text = note.object as? NSTextView else { return }
            talk.pending = text.string
            talk.selection = text.selectedRange()
            last = (talk.pending, "", talk.selection)
        }
        func textViewDidChangeSelection(_ note: Notification) {
            guard !rendering, talk.partial.isEmpty, let text = note.object as? NSTextView, text.window?.firstResponder === text else { return }
            talk.selection = text.selectedRange()
            last = (talk.pending, "", talk.selection)
        }
        func textDidEndEditing(_ note: Notification) { talk.selection = nil }
        // Return sends, as Send does; Shift-Return is Correct (owner 27.11.2026: again — undo, while it works — cancel);
        // Option-Return makes a new line
        func textView(_ text: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
            if NSEvent.modifierFlags.contains(.shift) { talk.correct() } else { talk.send() }
            return true
        }
    }
}

/// The draft's text view: ⌘V of a picture (a screenshot, a copied image) attaches it to the next request instead of
/// pasting text (owner 27.11.2026).
final class DraftTextView: NSTextView {
    weak var talk: Conversation?


    /// Clodex lives in the menu bar and has no Edit menu, so ⌘V, ⌘C, ⌘X, ⌘A and ⌘Z never reached the draft
    /// (27.11.2026: a pasted picture did nothing): the text view answers them itself.
    /// The panel never activates the app, so a ⌘ key comes to keyDown as a plain key rather than as a key equivalent
    /// (27.11.2026: ⌘V still did nothing after performKeyEquivalent alone): both paths take the shortcuts.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, edit(event, via: "key equivalent") else { return super.performKeyEquivalent(with: event) }
        return true
    }

    override func keyDown(with event: NSEvent) {
        FloatingUI.shared.typed()
        if !edit(event, via: "key down") { super.keyDown(with: event) }
    }

    private func edit(_ event: NSEvent, via: String) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        guard flags == .command || flags == [.command, .shift] else { return false }
        // by the key's code, so it works in any keyboard layout (⌘V on a Cyrillic layout gives another letter)
        switch (event.keyCode, flags.contains(.shift)) {
        case (9, false): paste(nil)
        case (8, false): copy(nil)
        case (7, false): cut(nil)
        case (0, false): selectAll(nil)
        case (6, false): undoManager?.undo()
        case (6, true): undoManager?.redo()
        // owner 30.11.2026: ⌘+ (⌘= too) and ⌘− make the dialog and its text bigger or smaller, ⌘0 back to normal
        case (24, _): DialogScale.step(DialogScale.STEP, why: "key")
        case (27, false): DialogScale.step(-DialogScale.STEP, why: "key")
        case (29, false): DialogScale.reset(why: "key")
        default: return false
        }
        Log.info("conversation", "draft shortcut", ["key": event.keyCode, "via": via])
        return true
    }

    override func paste(_ sender: Any?) {
        let board = NSPasteboard.general
        let types = board.types ?? []
        let hasImage = types.contains(.png) || types.contains(.tiff) || types.contains(.fileURL) && NSImage(pasteboard: board) != nil
        let text = board.string(forType: .string) ?? ""
        // a copied file or a picture; a web image comes with its address as text, which is not wanted here
        if hasImage, let image = NSImage(pasteboard: board), text.isEmpty || text.hasPrefix("http") || text.hasPrefix("file:") {
            talk?.attach(image)
            return
        }
        super.paste(sender)
    }
}

/// A pasted picture in the draft: a thumbnail with × to take it out.
struct PictureChip: View {
    let image: NSImage
    let remove: () -> Void
    @State private var hover = false

    var body: some View {
        Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            .frame(width: 44, height: 44)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.black.opacity(0.15), lineWidth: 0.5))
            .overlay(alignment: .topTrailing) {
                if hover {
                    Button(action: remove) {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 14)).foregroundStyle(.white, .black.opacity(0.6))
                    }
                    .buttonStyle(.plain).offset(x: 5, y: -5)
                }
            }
            .onHover { hover = $0 }
            .accessibilityLabel("A pasted picture")
    }
}

/// An icon that shows its name while the pointer is over it (owner 27.11.2026).
struct IconButton: View {
    let symbol: String
    let title: String
    let enabled: Bool
    let primary: Bool
    var busy = false
    /// A switch's state: lit while on (Correct's auto-correct).
    var lit: Bool? = nil
    /// The right click's action, if any.
    var secondary: (() -> Void)? = nil
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: { FloatingUI.shared.buttonTip(false, title: title); action() }) {
            HStack(spacing: 5) {
                // owner 28.11.2026: the spinner stays a spinner under the pointer; pressed, it cancels
                if busy {
                    ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 14, height: 14).tint(BubbleColor.accent)
                } else {
                    Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
                }
            }
            .frame(width: 30, height: 26)
            .foregroundStyle(primary || lit == true ? .white : BubbleColor.accent)
            .background(Capsule().fill(primary ? BubbleColor.user : lit == true ? BubbleColor.accent : BubbleColor.cyan.opacity(0.16)))
        }
        .buttonStyle(.plain)
        .overlay { if let secondary { RightClick { FloatingUI.shared.buttonTip(false, title: title); secondary() } } }
        .disabled(!enabled)
        .opacity(enabled || busy ? 1 : 0.45)
        .onHover { h in hover = h; FloatingUI.shared.buttonTip(h, title: title) }
        .onChange(of: title) { _, now in if hover { FloatingUI.shared.buttonTip(true, title: now) } }
        .accessibilityLabel(title)
    }
}
