import AppKit
import Combine
import QuartzCore
import SwiftUI

/// Whether the dialog is kept shown (FloatingUI's), for its pin.
final class HistoryPin: ObservableObject {
    static let shared = HistoryPin()
    @Published var pinned = false
}

/// The last messages, the newest at the bottom (at the top with the button at the top, owner 28.11.2026): requests on
/// the right, Clodex on the left, tool lines as chips.
struct HistoryView: View {
    @EnvironmentObject var talk: Conversation
    @ObservedObject private var feed = DialogFeed.shared
    /// Set by the panel: its whole height up to 2/3 of the screen.
    let height: CGFloat
    /// The newest message at the top, the earlier ones below it.
    let newestFirst: Bool
    @ObservedObject private var pin = HistoryPin.shared
    @EnvironmentObject var stack: StackModel
    @State private var hover = false
    @State private var hoverLink = false
    @State private var linesHeight: CGFloat = 0
    /// Scrolled away from the newest end: the round arrow to it is shown (owner 30.11.2026).
    @State private var awayFromEnd = false
    /// A line above the newest one was just opened or closed: the dialog keeps it in place, not its newest end.
    @State private var keepPlace = false
    static let KEEP_S = 0.8

    private func report() { FloatingUI.shared.reported(dialogFull: linesHeight) }
    /// The list's room beyond its lines (padding and the pin link's row), at scale 1: the shrunk dialog's height is the
    /// last line's with it.
    static let EDGES: CGFloat = 8 + 8 + 20

    var body: some View {
        // its whole height goes to the panel, up to the limit; a longer one scrolls, its end in view (owner 28.11.2026:
        // the earlier messages are scrolled to, not left out)
        VStack(spacing: 0) {
        ScrollViewReader { reader in
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    if newestFirst { Color.clear.frame(height: 1).id(Self.END) }
                    lines.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { linesHeight = $0; report() }
                    if !newestFirst { Color.clear.frame(height: 1).id(Self.END) }
                }
            }
            // owner 30.11.2026: no scroll bar at the dialog's right edge. With a mouse connected macOS draws legacy
            // scrollers (a white track and a grey knob, always shown) where a trackpad gets fading overlay ones;
            // .never hides both, the wheel and the trackpad still scroll
            .scrollIndicators(.never)
            .defaultScrollAnchor(newestFirst ? .top : .bottom)
            // a line opened or closed above the newest one stays where it was clicked, its text growing below it (owner
            // 30.11.2026: «the blocks open wrongly» — anchored at the bottom, the line clicked moved up and away)
            .defaultScrollAnchor(newestFirst || keepPlace ? .top : .bottom, for: .sizeChanges)
            .onChange(of: feed.opened) { _, _ in
                let t = feed.toggled
                guard t.id != feed.lines.last?.id else { return }
                keepPlace = true
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.KEEP_S) { if Date().timeIntervalSince(feed.toggled.at) >= Self.KEEP_S - 0.05 { keepPlace = false } }
            }
            // a new message brings the newest end into view
            // — not while the owner, reading earlier lines, says or types his next request (owner 30.11.2026)
            .onChange(of: feed.lines.last?.id) { _, last in
                let drafting = !talk.pending.isEmpty || !talk.partial.isEmpty
                if let last, !(awayFromEnd && drafting) { reader.scrollTo(last, anchor: newestFirst ? .top : .bottom) }
            }
            // owner 30.11.2026: earlier lines paged in above must not move what is read — the line that was first stays
            // where it was (the bottom anchor for size changes would jump to the newest end)
            .onChange(of: feed.lines.first?.id) { old, new in
                guard let old, let new, new < old, !newestFirst else { return }
                reader.scrollTo(old, anchor: .top)
                DispatchQueue.main.async { reader.scrollTo(old, anchor: .top) }
            }
            // owner 30.11.2026: «the dialog shrinks to the quick answers, but shows old lines, not the last one with its
            // buttons» — one scroll in the same pass as the new height lands before the lazy list is laid out at it: the
            // end is scrolled to again once it is, and when the dialog first shows (the shrunk one comes so)
            // not when the new height comes from a line opened or closed: the end scrolled to three times took the line
            // clicked away (owner 30.11.2026). Nor while the owner reads earlier lines (owner 30.11.2026: «as I dictate
            // the dialog scrolls down — it is to scroll only once my request, corrected, is in the dialog»: the bubble
            // growing with the draft takes the dialog's room, each new height scrolled to the end): only the dialog at
            // its end already, or shrunk to its question with answers. The request sent scrolls it (Conversation.sent).
            .onChange(of: height) { _, _ in
                if !keepPlace && (!awayFromEnd || !FloatingUI.shared.dialogWhole) { toLast(reader) }
            }
            .onAppear { toLast(reader) }
            // owner 30.11.2026: a request sent scrolls the dialog to its end, as its arrow does — again once its line is
            // in the list and laid out (the lazy list may not have it at once)
            .onReceive(NotificationCenter.default.publisher(for: Conversation.sent)) { _ in
                for delay in [0.0, 0.25, 0.7] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                        if let last = feed.lines.last?.id { withAnimation(.easeInOut(duration: 0.2)) { reader.scrollTo(last, anchor: newestFirst ? .top : .bottom) } }
                    }
                }
            }
            .onScrollGeometryChange(for: Bool.self) { g in
                newestFirst ? g.contentOffset.y > 40 : g.contentSize.height - g.contentOffset.y - g.containerSize.height > 40
            } action: { _, away in withAnimation(.easeInOut(duration: 0.15)) { awayFromEnd = away } }
            .overlay(alignment: newestFirst ? .top : .bottom) {
                if awayFromEnd { toEnd(reader) }
            }
        }
        }
        .frame(width: 400 * stack.scale, height: height)
        // owner 28.11.2026: scrolling anywhere on the dialog, not only on a message — macOS gives fully transparent
        // pixels' events to the app below, so the whole area is all but transparent. Owner 30.11.2026: «a slight fill
        // still shows» — the least the window server still counts: black at 1.5 of 255 (white at 3 of 255 lit a dark
        // desktop), at most 2 levels darker on white, nothing seen on dark
        .background(Color.black.opacity(0.006))
        // owner 28.11.2026 (variant B): a quiet link over the dialog's far right corner, while the pointer is on the dialog
        // the pin on the button's side, the size grip on the outer corner (owner 30.11.2026)
        .overlay(alignment: newestFirst ? (stack.right ? .bottomTrailing : .bottomLeading) : (stack.right ? .topTrailing : .topLeading)) { pinLink }
        .overlay(alignment: newestFirst ? (stack.right ? .bottomLeading : .bottomTrailing) : (stack.right ? .topLeading : .topTrailing)) {
            ScaleGrip(lit: hover)
        }
        .onHover { h in
            withAnimation(.easeInOut(duration: 0.15)) { hover = h }
            FloatingUI.shared.dialogHover(h)
        }
        .environment(\.colorScheme, .light)
    }

    /// The scroll's very end, past the newest line and the list's padding: what the arrow and toLast scroll to.
    static let END = "dialog-end"

    /// The newest end in view now and after the lazy list has been laid out at a new height.
    private func toLast(_ reader: ScrollViewProxy) {
        for delay in [0.0, 0.1, 0.35] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { reader.scrollTo(Self.END, anchor: newestFirst ? .top : .bottom) }
        }
    }

    /// Owner 30.11.2026: «the dialog scrolled not to its very end — a half transparent round button with an arrow down at
    /// the bottom; its click scrolls the dialog to the end» (with the newest at the top: at the top, an arrow up).
    /// It acts on the press, not on the release (owner 02.12.2026: «it did not work while Clodex spoke» — his subtitles
    /// change the bubble's height, the dialog with its arrow moves under the pointer, and a button's release off it
    /// was no click: no «scrolled to the end» in the journal). The panel takes that press itself (KeyPanel.arrowHit, by
    /// the frame this view reports): a SwiftUI press gesture here (18dca38) took no press at all in this panel.
    private func toEnd(_ reader: ScrollViewProxy) -> some View {
        let k = stack.scale
        // owner 02.12.2026: «it works only sometimes» — the press was taken each time, the scroll stopped short: the lazy
        // lines between came into view at heights other than estimated. Again after they are laid out, and the journal
        // says when it still is not at the end.
        let go = {
            Log.info("dialog", "scrolled to the end by its button")
            let end: UnitPoint = newestFirst ? .top : .bottom
            withAnimation(.easeInOut(duration: 0.25)) { reader.scrollTo(Self.END, anchor: end) }
            for delay in [0.3, 0.6] { DispatchQueue.main.asyncAfter(deadline: .now() + delay) { reader.scrollTo(Self.END, anchor: end) } }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { if awayFromEnd { Log.warn("dialog", "not at the end after its button") } }
        }
        let size: CGFloat = 32 * k, glyph: CGFloat = 14 * k
        let arrow: some View = Image(systemName: newestFirst ? "arrow.up" : "arrow.down")
            .font(.system(size: glyph, weight: .semibold)).foregroundStyle(Color.white)
            .frame(width: size, height: size)
            .background(Circle().fill(Color.black.opacity(0.4)))
            .overlay(Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 0.5))
            .contentShape(Circle())
        return arrow
            .reportsArrow(stack, go)
            .accessibilityElement()
            .accessibilityLabel("To the newest message")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { go() }
            .help("To the newest message")
            .padding(newestFirst ? .top : .bottom, 10)
        .transition(.opacity)
    }

    /// The earlier pages lazy: only the messages in view are made (29.11.2026: a plain stack made all of them, each with
    /// its own frosted glass, on every show — over a second for a thousand lines after a few hovers, the hover's long
    /// wait; and its «earlier» row appeared at once, loading another page on every show). The last PAGE lines are one
    /// plain stack in it (owner 30.11.2026: «the dialog jerks as a block opens» — the lazy list estimated the lines out
    /// of view, its height flipping three to five times after a click, 4 200 to 10 100 pt for the same lines, the end
    /// anchored at the bottom moving at each; plain, one exact height: `--stack-bench`).
    private var lines: some View {
        let all = feed.lines, cut = max(0, all.count - DialogFeed.PAGE)
        let older = Array(all[..<cut]), recent = Array(all[cut...])
        return LazyVStack(alignment: .leading, spacing: 6) {
            // the earlier lines come when the far end is scrolled to (owner 28.11.2026: the whole history, not the last 30)
            if feed.more && !newestFirst { earlier }
            if !newestFirst { ForEach(older) { row($0) } }
            VStack(alignment: .leading, spacing: 6) {
                ForEach(newestFirst ? recent.reversed() : recent) { row($0) }
            }
            if newestFirst { ForEach(older.reversed()) { row($0) } }
        }
        .padding(8)
        .padding(newestFirst ? .bottom : .top, 20)   // room for the pin link
        .frame(width: 400 * stack.scale)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// A message, and the last line's quick answers right under it, in the same scroll (owner 30.11.2026).
    private func row(_ m: DialogFeed.Line) -> some View {
        let asking = FloatingUI.choicesLine
        return VStack(alignment: .leading, spacing: 6) {
            DialogLine(m: m, open: feed.opened.contains(m.id))
            if m.id == asking {
                ChoiceRow(talk: talk, width: ChoiceRow.room(400 * stack.scale))
                    .padding(.horizontal, 4)
                    .frame(height: ChoiceRow.height(talk.choices, width: ChoiceRow.room(400 * stack.scale)), alignment: .leading)
            }
        }
        .id(m.id)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
            if m.id == feed.lines.last?.id { FloatingUI.shared.reported(last: h / stack.scale) }
        }
    }

    /// The top of the list while earlier lines are in the database: reached, it brings the earlier page. Nothing is
    /// drawn (owner 30.11.2026: a page comes at once, the spinner is not needed).
    private var earlier: some View {
        Color.clear.frame(height: 1).onAppear { feed.loadEarlierSoon() }
    }

    @ViewBuilder
    private var pinLink: some View {
        if hover || !pin.pinned {
            Button { FloatingUI.shared.toggleHistoryPin() } label: {
                HStack(spacing: 4) {
                    Image(systemName: pin.pinned ? "pin.slash" : "pin").font(.system(size: 10, weight: .medium))
                    Text(pin.pinned ? "Unpin" : "Keep shown").font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(Color.white.opacity(hoverLink ? 1 : 0.85))
                // owner 29.11.2026: on a light page the white text alone was not seen — a dark capsule as the menu bubbles
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(Color.black.opacity(hoverLink ? 0.6 : 115.0 / 255)))
                .overlay(Capsule().strokeBorder(Color.white.opacity(90.0 / 255), lineWidth: 0.5))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .onHover { hoverLink = $0 }
            .help(pin.pinned ? "Show the conversation only from the menu" : "Keep the conversation shown")
            .padding(stack.right ? .trailing : .leading, 8).padding(newestFirst ? .bottom : .top, 3)
            .transition(.opacity)
        }
    }
}

/// One line of the dialog: its bubble, the right-click Copy, and at its bottom right the small buttons — the session
/// it is about, and Copy (owner 30.11.2026: «a button that copies this bubble's text, with a quiet "Copied"»). Copy is
/// always in the corner, the session button left of it (owner 30.11.2026: it jumped beside the session button); both
/// shown only while the pointer is on the line, on every line alike (owner 30.11.2026, after the last three lines
/// kept them: «one behaviour for all the dialog's bubbles»). Hidden, they keep their place.
struct DialogLine: View {
    let m: DialogFeed.Line
    @EnvironmentObject var stack: StackModel
    @State private var hover = false
    /// A tool line with something to show (the message sent to an executor, what a tool was given and gave back) opened
    /// by a click (owner 30.11.2026); a Clodex line's text block. Kept in DialogFeed.opened.
    let open: Bool

    init(m: DialogFeed.Line, open: Bool = false) { self.m = m; self.open = open }

    /// The line's text, and under it what it opens to while open.
    @ViewBuilder private func content(_ k: CGFloat) -> some View {
        if m.who == .tool && !m.detail.isEmpty {
            VStack(alignment: .leading, spacing: 5 * k) {
                HStack(spacing: 4 * k) {
                    Text(Linked.text(m.text))
                    Image(systemName: open ? "chevron.up" : "chevron.down").font(.system(size: 8.5 * k, weight: .semibold)).opacity(0.6)
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    // no animation: the panel takes its new height at once while an animation drew the line's in steps,
                    // the dialog jerking between them (owner 30.11.2026)
                    let now = DialogFeed.shared.toggle(m.id)
                    Log.info("dialog", now ? "line opened" : "line closed", ["chars": m.detail.count])
                }
                .help(m.text.hasPrefix("→") ? (open ? "Hide the message sent" : "Show the message sent") : (open ? "Hide the details" : "Show the details"))
                if open {
                    Text(m.detail).font(.system(size: 12 * k)).foregroundStyle(BubbleColor.text.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }
        } else if m.who == .clodex && !m.detail.isEmpty {
            // owner 30.11.2026: a long text under the answer, as Telegram's expandable quote
            VStack(alignment: .leading, spacing: 6 * k) {
                Text(Linked.text(m.text)).textSelection(.enabled)
                TextBlockView(title: m.title, text: m.detail, k: k, open: open, id: m.id)
            }
        } else {
            Text(Linked.text(m.text)).textSelection(.enabled)
        }
    }

    var body: some View {
        let k = stack.scale
        HStack {
            if m.who == .me { Spacer(minLength: 40 * k) }
            content(k)
                .font(.system(size: (m.who == .tool ? 11.5 : 13) * k))
                .padding(.horizontal, (m.who == .tool ? 9 : 12) * k).padding(.vertical, (m.who == .tool ? 3 : 8) * k)
                .foregroundStyle(m.who == .me ? BubbleColor.userText : BubbleColor.text)
                .glassBubble(radius: m.who == .tool ? 10 : 14,
                             tint: m.who == .me ? BubbleColor.userTint : (m.who == .tool ? Color.black.opacity(0.06) : BubbleColor.clodexTint),
                             bar: m.who == .me ? BubbleColor.user : (m.who == .tool ? .clear : BubbleColor.cyan),
                             barOnRight: m.who == .me, shadow: m.who != .tool)
                .contextMenu {
                    Button("Copy") { LineCopyButton.copy((open || m.who == .clodex) && !m.detail.isEmpty ? m.text + "\n\n" + m.detail : m.text) }
                    if m.who == .clodex && !m.detail.isEmpty { Button("Copy the Block") { LineCopyButton.copy(m.detail, what: "block") } }
                }
                // owner 29.11.2026: a line about a session has a small button at its bottom right to go there;
                // its centre on the corner, clear of the text (inside the padding), room for it below
                .overlay(alignment: .bottomTrailing) {
                    HStack(spacing: 4) {
                        if let s = m.session { SessionLinkButton(session: s) }
                        LineCopyButton(text: m.text)
                    }
                    .opacity(hover ? 1 : 0).allowsHitTesting(hover)
                    .offset(x: 8, y: 8)
                }
                .padding(.bottom, 6)
            if m.who != .me { Spacer(minLength: 40 * k) }
        }
        .onHover { hover = $0 }
    }
}

/// A text block under Clodex's answer (TextBlock; owner 30.11.2026: «long text in a collapsible block, as Telegram's
/// quotes: I open it, read it in full and copy it»): a bar at its left, the title, the first lines faded while closed.
/// A click opens or closes it; open, its text can be selected. Its own copy button copies the block alone, open or not.
struct TextBlockView: View {
    let title: String
    let text: String
    let k: CGFloat
    /// Kept in DialogFeed.opened by the line's id (DialogLine).
    let open: Bool
    let id: Int64
    static let LINES = 3

    /// open — drawn open (Cli --text-block-test); id — its line's.
    init(title: String, text: String, k: CGFloat, open: Bool = false, id: Int64 = 0) {
        self.title = title; self.text = text; self.k = k; self.open = open; self.id = id
    }

    /// More than LINES lines at the dialog's width: faded at the bottom while closed.
    private var long: Bool { text.count > 150 || text.filter { $0 == "\n" }.count >= Self.LINES }

    /// No animation, as a tool line's (DialogLine).
    private func toggle() {
        let now = DialogFeed.shared.toggle(id)
        Log.info("dialog", now ? "block opened" : "block closed", ["chars": text.count])
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            RoundedRectangle(cornerRadius: 1.5 * k).fill(BubbleColor.cyan).frame(width: 3 * k)
            VStack(alignment: .leading, spacing: 3 * k) {
                HStack(spacing: 5 * k) {
                    Text(title.isEmpty ? "Text" : title).font(.system(size: 12 * k, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 4 * k)
                    LineCopyButton(text: text, tip: "Copy this text", what: "block").scaleEffect(k).frame(width: 16 * k, height: 16 * k)
                    Image(systemName: open ? "chevron.up" : "chevron.down").font(.system(size: 9 * k, weight: .semibold)).opacity(0.6)
                }
                .contentShape(Rectangle())
                .onTapGesture { toggle() }
                if open {
                    Text(text).font(.system(size: 12 * k)).foregroundStyle(BubbleColor.text.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                } else {
                    Text(text).font(.system(size: 12 * k)).foregroundStyle(BubbleColor.text.opacity(0.85))
                        .lineLimit(Self.LINES).truncationMode(.tail).fixedSize(horizontal: false, vertical: true)
                        .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: long ? 0.45 : 1),
                                                     .init(color: .black.opacity(long ? 0.15 : 1), location: 1)],
                                             startPoint: .top, endPoint: .bottom))
                        .contentShape(Rectangle())
                        .onTapGesture { toggle() }
                }
            }
            .padding(.leading, 8 * k).padding(.trailing, 6 * k).padding(.vertical, 5 * k)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BubbleColor.cyan.opacity(0.09))
        .clipShape(RoundedRectangle(cornerRadius: 6 * k))
        .help(open ? "Hide the text" : "Show the whole text")
    }
}

/// The size of Clodex's window — the bubble and the dialog as one (owner 30.11.2026: «with the dialog's corner scale the
/// window and its fonts, to read more easily»; all three ways: the corner, ⌘+ ⌘− ⌘0 in the draft, and by voice — the
/// settings dialog_scale and dialog_height; then «the bubble and the dialogs one window, its size set by hand with that
/// corner: the bubble no wider than the window, the dialogs no taller than it»). Its width and the text go together
/// (one factor, so lines break as before); its height is the owner's own, or 40 % of the screen beyond the button's row.
enum DialogScale {
    /// Owner 30.11.2026: «the window is limited sideways — no limit is needed, any size the user wants» (0.8–1.6
    /// before): from half the normal size to four times it, no wider than the screen.
    static let KEY = "dialog_scale", RANGE: ClosedRange<CGFloat> = 0.5...4, STEP: CGFloat = 0.1
    /// The biggest size the screen holds: the window, which grows from the button toward the screen's other side, no
    /// wider than the room there.
    static var top: CGFloat {
        let room = FloatingUI.shared.sideRoom ?? ((NSScreen.main ?? NSScreen.screens.first)?.visibleFrame.width ?? 1440)
        return max(1, min(RANGE.upperBound, (room - 4) / 400))
    }
    static let HEIGHT_KEY = "dialog_height", HEIGHT_MIN: CGFloat = 200
    static var value: CGFloat {
        let v = UserDefaults.standard.double(forKey: KEY)
        return v == 0 ? 1 : min(max(CGFloat(v), RANGE.lowerBound), RANGE.upperBound)
    }
    /// The size drawn: the one set, no bigger than the room beside the button now holds. Not in `value`: that is read
    /// while FloatingUI.shared is being made (its StackModel), and `top` reads FloatingUI.shared.
    static var shown: CGFloat { min(value, top) }
    /// The window's width: the dialog's, and the bubble's with the button beside it at most.
    static var width: CGFloat { 400 * shown }
    /// The window's height set by the owner (0: none, the default).
    static var height: CGFloat { CGFloat(UserDefaults.standard.double(forKey: HEIGHT_KEY)) }
    /// The corner is being dragged: the dialog takes the window's whole height, so the corner stays under the pointer.
    static var dragging = false

    /// The window's height from the button's row to its far edge (screen: the screen's height), within the room there.
    static func windowHeight(screen: CGFloat, room: CGFloat) -> CGFloat {
        let h = height
        return min(h > 0 ? h : screen * 0.4 + FloatingUI.SIZE + 20, room)
    }

    /// The new size, rounded to 5 % (down at the screen's edge), within RANGE and the screen; the dialog laid out again.
    @discardableResult
    static func set(_ v: CGFloat, why: String) -> CGFloat {
        let x = min((max(v, RANGE.lowerBound) * 20).rounded() / 20, (top * 20).rounded(.down) / 20)
        guard x != value || UserDefaults.standard.object(forKey: KEY) == nil else { return x }
        UserDefaults.standard.set(Double(x), forKey: KEY)
        DispatchQueue.main.async {
            FloatingUI.shared.layout()   // the scale drawn set there (DialogScale.shown)
        }
        if why != "corner" { Log.info("dialog", "scale", ["to": Double(x), "why": why]) }
        return x
    }
    static func step(_ d: CGFloat, why: String) { set(shown + d, why: why) }

    /// The window's height in points, at least HEIGHT_MIN; 0 — back to the default.
    @discardableResult
    static func setHeight(_ v: CGFloat, why: String) -> CGFloat {
        let x = v <= 0 ? 0 : max(HEIGHT_MIN, v.rounded())
        if x == 0 { UserDefaults.standard.removeObject(forKey: HEIGHT_KEY) } else { UserDefaults.standard.set(Double(x), forKey: HEIGHT_KEY) }
        DispatchQueue.main.async { FloatingUI.shared.layout() }
        if why != "corner" { Log.info("dialog", "height", ["to": Double(x), "why": why]) }
        return x
    }

    /// ⌘0: the normal size and the default height.
    static func reset(why: String) { set(1, why: why); setHeight(0, why: why) }
}

/// The window's outer corner (away from the button, at the dialog's far end), a lit corner mark on its very edge
/// (owner 30.11.2026: «not a button — a highlighted corner of the dialogs' window, right on its edge»). Dragged sideways
/// it makes the window and its text wider or narrower (DialogScale), along the dialog it makes the window taller or
/// shorter. By the pointer's place on the screen: the panel grows while it is dragged.
struct ScaleGrip: View {
    @EnvironmentObject var stack: StackModel
    /// The pointer is on the dialog: the mark lit fully (half lit otherwise).
    let lit: Bool
    @State private var start: (x: CGFloat, y: CGFloat, scale: CGFloat, height: CGFloat)?
    @State private var hover = false

    /// The corner the mark stands in: away from the button's side, at the dialog's end away from the bubble.
    private var leading: Bool { stack.right }
    private var topEdge: Bool { !stack.top }
    private var resizeCursor: NSCursor {
        .frameResize(position: topEdge ? (leading ? .topLeft : .topRight) : (leading ? .bottomLeft : .bottomRight), directions: .all)
    }

    var body: some View {
        CornerMark(leading: leading, top: topEdge)
            .stroke(BubbleColor.accent, style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
            .frame(width: 18, height: 18)
            .opacity(start != nil || hover ? 1 : lit ? 0.8 : 0.4)
            .padding(2)
            .frame(width: 26, height: 26, alignment: Alignment(horizontal: leading ? .leading : .trailing, vertical: topEdge ? .top : .bottom))
            .contentShape(Rectangle())
            .onHover { h in
                hover = h
                guard h else { return }
                // owner 30.11.2026: «the resize pointer still does not show» — macOS shows an inactive app's pointer
                // only when allowed; whether it is shown is logged once per visit
                BackgroundPointer.allow()
                let cursor = resizeCursor
                cursor.set()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    Log.info("dialog", "corner pointer", ["shown": BackgroundPointer.shown(cursor), "active": NSApp.isActive])
                }
            }
            // owner 30.11.2026: «the pointer does not always change on the corner» — the pointer style holds only
            // while Clodex is the active app, and its panels never activate it: the resize pointer is set on every move
            // over the corner, the arrow back when the pointer leaves it (not while the corner is dragged)
            .onContinuousHover { phase in
                switch phase {
                case .active: resizeCursor.set()
                case .ended: if start == nil { NSCursor.arrow.set() }
                }
            }
            .pointerStyle(.frameResize(position: topEdge ? (leading ? .topLeading : .topTrailing) : (leading ? .bottomLeading : .bottomTrailing)))
            .gesture(DragGesture(minimumDistance: 1)
                .onChanged { _ in
                    let p = NSEvent.mouseLocation
                    if start == nil {
                        start = (p.x, p.y, stack.scale, FloatingUI.shared.windowHeight)
                        DialogScale.dragging = true
                    }
                    guard let start else { return }
                    // outward: away from the button's side, and away from the bubble's level
                    let dx = stack.right ? start.x - p.x : p.x - start.x
                    let dy = stack.top ? start.y - p.y : p.y - start.y
                    DialogScale.set(start.scale + dx / 400, why: "corner")
                    DialogScale.setHeight(start.height + dy, why: "corner")
                    // the window grows under the pointer and the corner leaves it, so its pointer style no longer
                    // holds: the resize pointer is set again after each layout until the drag ends (owner 30.11.2026:
                    // it turned into the arrow while the corner was dragged)
                    let cursor = resizeCursor
                    DispatchQueue.main.async { cursor.set() }
                }
                .onEnded { _ in
                    start = nil
                    DialogScale.dragging = false
                    if !hover { NSCursor.arrow.set() }
                    FloatingUI.shared.layout()
                    Log.info("dialog", "size", ["scale": Double(DialogScale.value), "height": Double(DialogScale.height), "why": "corner"])
                })
            .help("Drag to make Clodex's window and its text bigger or smaller (⌘+ ⌘− ⌘0 in the draft)")
    }
}

/// An L at a corner: its two arms along the edges that meet there.
struct CornerMark: Shape {
    let leading: Bool, top: Bool
    func path(in r: CGRect) -> Path {
        let x = leading ? r.minX : r.maxX, y = top ? r.minY : r.maxY
        let dx: CGFloat = leading ? 1 : -1, dy: CGFloat = top ? 1 : -1
        var p = Path()
        p.move(to: CGPoint(x: x, y: y + dy * r.height))
        p.addLine(to: CGPoint(x: x, y: y))
        p.addLine(to: CGPoint(x: x + dx * r.width, y: y))
        return p
    }
}

/// A dialog line's small round button: the look the session button had first (owner 29.11.2026), and a tip of its own
/// on hover — the dialog's panel never becomes key, so macOS shows no .help there (owner 30.11.2026: «what the arrow
/// does is unclear»).
struct LineButton: View {
    let symbol: String
    let tip: String
    var forceTip = false   // shown without the pointer (Copy's «Copied»)
    let action: () -> Void
    @State private var hover = false
    @State private var tipShown = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(BubbleColor.accent)
                .frame(width: 16, height: 16)
                .background(Circle().fill(Color.white.opacity(hover ? 1 : 0.85)))
                .overlay(Circle().stroke(Color.black.opacity(0.16), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
                .opacity(hover ? 1 : 0.8)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { h in
            hover = h
            if h {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { if hover { withAnimation(.easeOut(duration: 0.12)) { tipShown = true } } }
            } else { tipShown = false }
        }
        .overlay(alignment: .bottomTrailing) {
            if tipShown || forceTip { LineTip(text: tip).offset(y: -22).allowsHitTesting(false) }
        }
        .accessibilityLabel(tip)
    }
}

/// The tip over a line's button: a small dark capsule with one short line.
struct LineTip: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(Capsule().fill(Color.black.opacity(0.78)))
            .fixedSize()
            .transition(.opacity)
    }
}

/// Copies the line's text; «Copied» for a moment over the button, its icon a check.
struct LineCopyButton: View {
    let text: String
    var tip = "Copy this message"
    /// What is copied, for the log: a line, or a text block (TextBlockView).
    var what = "line"
    @State private var copied = false

    static func copy(_ text: String, what: String = "line") {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        Log.info("dialog", "\(what) copied", ["chars": text.count])
    }

    var body: some View {
        LineButton(symbol: copied ? "checkmark" : "doc.on.doc", tip: copied ? "Copied" : tip, forceTip: copied) {
            Self.copy(text, what: what)
            withAnimation(.easeOut(duration: 0.12)) { copied = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { withAnimation(.easeIn(duration: 0.2)) { copied = false } }
        }
    }
}

/// The small, quiet button at the bottom right of a dialog line about a session: opens it (SessionLink).
struct SessionLinkButton: View {
    let session: String

    var body: some View {
        LineButton(symbol: "arrow.up.right",
                   tip: SessionLink.claude(session) ? "Open the session this is about in Claude" : "Open the session this is about in Codex") {
            SessionLink.open(session)
        }
    }
}

extension View {
    /// The dialog's arrow tells the panel where it is and what it does (KeyPanel.arrowHit): its frame in the window's
    /// top-left coordinates while shown, none once gone.
    func reportsArrow(_ stack: StackModel, _ go: @escaping () -> Void) -> some View {
        background(GeometryReader { g in
            Color.clear
                .onAppear { stack.arrow(g.frame(in: .global), go) }
                .onChange(of: g.frame(in: .global)) { _, frame in stack.arrow(frame, go) }
        })
        .onDisappear { stack.arrow(.null, nil) }
    }
}
