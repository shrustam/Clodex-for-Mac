import AppKit
import Combine
import QuartzCore
import SwiftUI

/// The floating button, the subtitles bubble, the conversation above the button and the menu bubbles (owner 27.11.2026,
/// as on the iPhone). Each is a small borderless panel over all windows and on
/// every desktop, never taking the focus from the app the owner works in.
/// - Button: the app's icon. A click starts or stops a conversation; a right click opens the menu bubbles; drag — move
///   it (the place is kept); the small ×, shown while the pointer is over the button, hides it (Settings → General or
///   the menu bar brings it back). The bubble's last line says what the clicks do.
/// - Bubble: level with the button and exactly its height, it grows only sideways; two lines at most, the end of what
///   is said (subtitles). A hint names the first stop word; Correct and Send are icons that show their names on hover.
/// - Conversation: the last messages above the button while a conversation is on (the menu's chat bubble hides it).
/// - A button in the screen's upper half (owner 28.11.2026: a top corner as well as a bottom one) turns it all over:
///   the bubble and the conversation below the button, the newest message at the top, the hints below.
/// The bubble and the conversation are one panel (owner 28.11.2026: as two panels sized by their hosting views they
/// slid apart): SwiftUI stacks them and reports their sizes, placeStack() alone sets the panel's frame from the button.
final class FloatingUI {
    /// The UserDefaults keys this keeps.
    enum Key {
        static let shownTalking = "dialog_shown_talking"
        static let shownIdle = "dialog_shown_idle"
    }

    static let shared = FloatingUI()
    static let SIZE: CGFloat = 64
    /// The button outside a conversation: a quarter of its area, half as wide (owner 30.11.2026); a conversation
    /// grows it back to SIZE from the same bottom left corner.
    static let IDLE_SIZE: CGFloat = 32
    static let ORIGIN = "floating_button_origin"

    private var button: NSPanel?
    private var buttonView: ButtonView?
    /// The conversation above and the bubble below, by the button.
    private var stack: KeyPanel?
    let stackModel = StackModel()
    private var menu: [NSPanel] = []
    private var menuClose: DispatchWorkItem?
    private var watching: Set<AnyCancellable> = []
    // whether the dialog stays shown — «Keep shown» / «Unpin» — kept across restarts (owner 28.11.2026: an unpinned
    // dialog came back after a restart)
    private(set) var showsHistory = UserDefaults.standard.object(forKey: Key.shownTalking) as? Bool ?? true {   // during a conversation
        didSet { UserDefaults.standard.set(showsHistory, forKey: Key.shownTalking) }
    }
    private var historyOpen = UserDefaults.standard.bool(forKey: Key.shownIdle) {   // outside one (owner 27.11.2026)
        didSet { UserDefaults.standard.set(historyOpen, forKey: Key.shownIdle) }
    }
    private var historyVisible: Bool {
        let talk = Conversation.shared
        // owner 29.11.2026: the pointer on the button shows it, so a right click hides it (hushed) instead of showing
        // it with the menu; not while the button is dragged: the panel of up to 200 lines moved on every step and turned over when the
        // button crossed the screen's middle, and the drag stuttered (owner 29.11.2026) — it is back on the drop
        // owner 30.11.2026: the conversation ended by the button leaves the button alone — the dialog goes with the
        // bubble, though Clodex spoke a moment ago, the pointer is on the panel's corner or the dialog is kept shown;
        // it is back when the pointer leaves the button and comes back, or a conversation, a notice or an answer comes
        return !dragging && !DialogFeed.shared.lines.isEmpty && !hushed && !quiet
            && (historyPeek || spoken || thinking || (talk.active ? showsHistory : historyOpen) || held)
    }
    /// The whole dialog stays while its corner is dragged or the pointer is on its window (owner 30.11.2026: «the dialog
    /// must not shrink or go while the pointer is on it» — it went while its corner was dragged, as Clodex stopped
    /// speaking: the window grows under the pointer, and its hover was lost). A shrunk one is not made whole by it.
    private var held: Bool { DialogScale.dragging || dialogWhole && pointerOnStack }
    /// The dialog was shown whole at the last layout.
    private(set) var dialogWhole = false
    private var heldCheck = false
    private var pointerOnStack: Bool {
        guard let stack, stack.isVisible, stack.alphaValue > 0.5 else { return false }
        return stack.frame.insetBy(dx: -2, dy: -2).contains(NSEvent.mouseLocation)
    }

    /// Clodex speaks, or spoke less than SPOKEN_S ago: the dialog shows whatever «Keep shown» says (owner 30.11.2026:
    /// «while Clodex speaks and a few seconds after»).
    static let SPOKEN_S = 5.0
    private var spokeAt = Date.distantPast
    /// The line whose quick answers are shown under it, in the dialog's list: the dialog's last line, when the answers
    /// belong to it (owner 30.11.2026: «one mechanism showing the last message's quick answers, if it has them» — the
    /// question in a footer of its own fell out of the scroll and stayed on the screen); 0 — none.
    static var choicesLine: Int64 {
        let talk = Conversation.shared
        guard !talk.choices.isEmpty, talk.choicesQuestion > 0, DialogFeed.shared.lines.last?.id == talk.choicesQuestion else { return 0 }
        return talk.choicesQuestion
    }

    /// Owner 30.11.2026: the dialog stays while Clodex thinks over a request, not hidden till the answer.
    private var thinking: Bool { Conversation.shared.state == .thinking }

    private var spoken: Bool {
        Conversation.shared.state == .speaking || Date().timeIntervalSince(spokeAt) < Self.SPOKEN_S
    }

    /// Shows or hides everything by the setting; called on launch and when the setting changes.
    func apply() {
        if watching.isEmpty {
            Conversation.shared.objectWillChange.sink { [weak self] _ in DispatchQueue.main.async { self?.layout() } }.store(in: &watching)
            // the subtitle of what Clodex says changes the bubble's width
            Speaker.shared.$subtitle.removeDuplicates().sink { [weak self] _ in DispatchQueue.main.async { self?.layout() } }.store(in: &watching)
            // a new last line: the quick answers of the line before it are no longer the last message's
            DialogFeed.shared.$lines.map { $0.last?.id }.removeDuplicates().sink { [weak self] _ in DispatchQueue.main.async { self?.layout() } }.store(in: &watching)
            // the dictation's halo on the button (owner 28.11.2026)
            Dictation.shared.$recording.removeDuplicates().sink { [weak self] on in
                DispatchQueue.main.async { self?.buttonView?.updateDictation(on); self?.layout() }
            }.store(in: &watching)
        }
        // owner 29.11.2026: the button is always there — without it Clodex makes no sense
        if button == nil { makeButton() }
        button?.orderFrontRegardless()
        layout()
    }

    // MARK: panels

    private static func panel(_ size: NSSize) -> NSPanel {
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        dress(p)
        return p
    }

    private static func dress(_ p: NSPanel) {
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.becomesKeyOnlyIfNeeded = true
    }

    private func makeButton() {
        let side = Self.SIZE + 16   // room for the halo and the shadow
        let p = Self.panel(NSSize(width: side, height: side))
        let view = ButtonView(frame: NSRect(x: 0, y: 0, width: side, height: side))
        // owner 27.11.2026: a click starts or stops the conversation, a right click opens the menu
        view.onLeft = { [weak self] in
            // every click in the journal with what it found (owner 30.11.2026: «the click only hid the cross» — the
            // journal showed the stops, not the clicks between them)
            Log.info("button", "click", ["active": Conversation.shared.active, "state": "\(Conversation.shared.state)",
                                         "speaking": Speaker.shared.speaking, "dictating": Dictation.shared.recording,
                                         "tip": Self.stopTip ?? "none"])
            // owner 27.11.2026: a click while the menu is open puts the bubble back at once
            if let self, !self.menu.isEmpty { self.closeMenu(); self.showBubbleAfterMenu() }
            // owner 28.11.2026, 29.11.2026: a click while Clodex speaks only stops his speech, in any mode (the dialog,
            // the dictation, the greeting)
            if Speaker.shared.speaking || Conversation.shared.state == .speaking {
                Conversation.shared.hush()
                self?.cancelTip(false)
                return
            }
            // owner 30.11.2026: while Clodex thinks a click cancels the request (as it stops his speech); the request
            // goes back to the draft
            if Conversation.shared.state == .thinking {
                Conversation.shared.cancel()
                self?.cancelTip(false)
                Log.info("conversation", "request cancelled by the button")
                return
            }
            let was = Conversation.shared.active
            // owner 28.11.2026: two modes — a click during the dictation switches to the dialog (the dictation stops,
            // the dialog goes on or starts); in the dialog a click ends it
            if Dictation.shared.recording {
                // faster (owner 28.11.2026): the dialog takes the dictation's running microphone first, then the
                // dictation stops without its cue — no second start of the microphone, one sound
                if was {
                    Dictation.shared.stop("button: the dialog", quiet: true)
                } else {
                    Conversation.shared.start { Dictation.shared.stop("button: the dialog", quiet: true) }
                    if !Conversation.shared.active { Dictation.shared.stop("button: the dialog", quiet: true) }   // it asked or downloads first
                }
                Log.info("conversation", "dictation to dialog by the button", ["was_on": was])
                self?.cancelTip(false)
                return
            }
            Conversation.shared.toggle()
            self?.cancelTip(false)
            if was { Log.info("conversation", "ended by the button") }
            // owner 27.11.2026: the end of a conversation hides the bubble at once (the pointer is still on the button)
            if let self, was, !Conversation.shared.active { self.hideAfterStop() }
        }
        view.onRight = { [weak self] in
            guard let self else { return }
            self.hushed = true
            self.historyPeek = false
            self.toggleMenu()
            self.layout()
        }
        view.onHover = { [weak self] inside in
            self?.buttonHover(inside)
        }
        view.onMoved = { [weak self] in
            guard let self, let frame = self.button?.frame else { return }
            Log.info("button", "moved: the press was a drag, not a click")
            UserDefaults.standard.set(NSStringFromPoint(frame.origin), forKey: Self.ORIGIN)
            self.dragging = false
            self.layout()
            self.hoverChanged()   // the hide timer starts again only now
        }
        view.onDrag = { [weak self] in
            // owner 27.11.2026: the bubble moves with the button and no hide timer runs while it is dragged
            if let self, !self.dragging { self.dragging = true; self.unpeek?.cancel(); self.unpeek = nil }
            self?.placeMenu()
            self?.layout()
            // a menu being moved stays open: its five seconds start again
            if let self, !self.menu.isEmpty { self.armMenuClose() }
        }
        p.contentView = view
        let saved = UserDefaults.standard.string(forKey: Self.ORIGIN).map(NSPointFromString)
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        // owner 28.11.2026: a new install puts it at the bottom right
        p.setFrameOrigin(saved ?? NSPoint(x: screen.maxX - p.frame.width - 16, y: screen.minY + 16))
        button = p
        buttonView = view
        view.updateDictation(Dictation.shared.recording)   // a dictation already on (back after a restart)
    }

    /// The round button's frame on the screen (the panel has a margin around it).
    private var circle: NSRect? {
        guard let f = button?.frame else { return nil }
        return NSRect(x: f.minX + 8, y: f.minY + 8, width: Self.SIZE, height: Self.SIZE)
    }

    /// The room from the button's outer edge to the screen's other side: the widest the window can be.
    var sideRoom: CGFloat? {
        guard let c = circle, let area = (button?.screen ?? NSScreen.main)?.visibleFrame else { return nil }
        return onRightHalf ? c.maxX - area.minX : area.maxX - c.minX
    }

    private var onRightHalf: Bool {
        guard let c = circle, let screen = button?.screen ?? NSScreen.main else { return false }
        return c.midX > screen.visibleFrame.midX
    }

    /// The button in the screen's upper half: the stack below it, the newest message at the top (owner 28.11.2026).
    private var onTopHalf: Bool {
        guard let c = circle, let screen = button?.screen ?? NSScreen.main else { return false }
        return c.midY > screen.visibleFrame.midY
    }

    /// Places and sizes the bubble and the conversation by the button; called on every change.
    func layout() {
        let talk = Conversation.shared
        if HistoryPin.shared.pinned != shownHistory { HistoryPin.shared.pinned = shownHistory }
        buttonView?.updateConversation(active: talk.active, state: talk.state)
        buttonView?.emoji.show(ButtonMood.emoji(active: talk.active, state: talk.state, notice: talk.notice != nil,
                                                failed: talk.problem != nil && talk.notice != nil, dictating: Dictation.shared.recording))
        guard let c = circle else { stack?.orderOut(nil); return }
        // the subtitles step aside while the menu is open: its bubbles stand where the subtitles' top edge is
        let editing = editingDraft
        // a start, a notice or a new answer ends the quiet after a stop
        if talk.active || talk.notice != nil || (talk.state == .speaking && lastState != .speaking) { quiet = false }
        if lastState == .speaking && talk.state != .speaking {   // done speaking: the dialog a few seconds more
            spokeAt = Date()
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.SPOKEN_S + 0.1) { [weak self] in self?.layout() }
        }
        lastState = talk.state
        idleCheck(talk, editing: editing)
        // owner 30.11.2026: while Clodex thinks the bubble shows the request whole, as the corrector left it («it is
        // handy to see how the corrector changed my request»), without a Cancel button: the round button cancels, its
        // pointer shows an ✕
        // owner 30.11.2026: once the request is in the dialog (past the corrector) the bubble hides while Clodex thinks —
        // it only repeated the dialog's last line
        let repeats = talk.state == .thinking && talk.requestInDialog
        let bubbleVisible = ((talk.active && !idle) || talk.state == .speaking || talk.state == .thinking || talk.notice != nil
                             || peek || editing) && menu.isEmpty && !quiet && !repeats
        // why it shows, in the journal when that changes (owner 28.11.2026: it stayed and nobody knew why)
        let why = bubbleVisible ? [talk.active && !idle ? "talk" : "", talk.state != .listening ? "\(talk.state)" : "",
                                   talk.notice != nil ? "notice" : "", peek ? "peek" : "", editing ? "editing" : "",
                                   hoverButton ? "hover-button" : "", hoverBubble ? "hover-bubble" : ""].filter { !$0.isEmpty }.joined(separator: ",")
            : repeats ? "hidden: the request is in the dialog" : "hidden"
        if why != lastWhy { lastWhy = why; Log.info("bubble", "shown", ["why": why]) }
        // owner 30.11.2026: one ✕ for both — stopping the speech and cancelling the request
        let cancelling = Self.stoppable && hoverButton
        buttonView?.showCancel(cancelling)
        if !bubbleVisible, menu.isEmpty, !cancelling { tipTimer?.cancel(); tip?.orderOut(nil) }
        // the conversation: during a conversation, or the last one when the menu opens it
        // the dialog's showing and why, in the journal when that changes (29.11.2026: it was gone once, nobody knew why)
        let whole = historyVisible
        let dialogWhy = whole ? [historyPeek ? "hover" : "", spoken ? "speaking" : "", thinking ? "thinking" : "",
                                 (talk.active ? showsHistory : historyOpen) ? "kept" : "", held ? "pointer" : ""].filter { !$0.isEmpty }.joined(separator: ",")
            : DialogFeed.shared.lines.isEmpty ? "hidden: no lines" : hushed ? "hidden: right click"
            : quiet ? "hidden: ended by the button"
            : Self.choicesLine > 0 ? "its last question with answers" : "hidden"
        if dialogWhy != lastDialogWhy { lastDialogWhy = dialogWhy; Log.info("dialog", "shown", ["why": dialogWhy]) }
        dialogWhole = whole
        placeStack(c, bubble: bubbleVisible, dialog: whole)
        // held by the pointer alone: looked at again, as no hover event may come when it leaves
        if whole && held && !heldCheck {
            heldCheck = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.heldCheck = false; self?.layout() }
        }
    }

    /// The stack's panel by the button: its outer edge at the button's outer edge, the bubble's row level with the
    /// button (10 pt of room for the shadow above and below), the conversation above it or above the button, no taller
    /// than the room up to the screen's top (a longer one scrolls, its last lines in view).
    private var movedAt = Date.distantPast, refronted = false
    /// The window's height beyond the button's row, as last placed (the corner's drag starts from it).
    private(set) var windowHeight: CGFloat = 400
    private func placeStack(_ c: NSRect, bubble showBubble: Bool, dialog showDialog: Bool) {
        // the size the screen holds by the button's place now (DialogScale.top), the text drawn at it
        if abs(stackModel.scale - DialogScale.shown) > 0.001 { stackModel.scale = DialogScale.shown }
        // owner 30.11.2026: the dialog hidden with quick answers to click is not hidden but shrinks to its last question
        // and its answers, the same scroll, the earlier lines scrolled to
        let compact = !showDialog && !hushed && !quiet && !dragging && Self.choicesLine > 0
        guard showBubble || showDialog || compact else { hideStack(); return }
        if stack == nil {
            // a key panel: the draft takes the keyboard and the conversation's texts can be selected and copied
            let p = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            Self.dress(p)
            Self.watchCopy()
            let host = NSHostingView(rootView: AnyView(StackView(model: stackModel).environmentObject(Conversation.shared)))
            host.sizingOptions = []   // the frame is set here alone, never by the content
            p.contentView = host
            p.pressed = { [weak self] in DispatchQueue.main.async { self?.keepButtonOnTop("a press on the dialog") } }
            stack = p
        }
        guard let stack else { return }
        let row = Self.SIZE + 20 + stackModel.bubbleExtra
        let down = onTopHalf
        let area = (button?.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        // the bubble's row level with the button; the conversation beyond it, or beyond the button without the bubble
        let near = down ? (showBubble ? c.maxY + 10 : c.minY - 8) : (showBubble ? c.minY - 10 : c.maxY + 8)
        let dialogNear = showBubble ? (down ? near - row + StackView.OVERLAP : near + row - StackView.OVERLAP) : near
        // one window, the bubble and the dialog (owner 30.11.2026): its far edge stays where its height puts it from the
        // button's row, the bubble growing takes the dialog's room; 40 % of the screen beyond the row unless the owner
        // set it (owner 29.11.2026; 2/3 before), within the screen; a longer conversation scrolls
        let base = down ? c.maxY + 10 : c.minY - 10
        let windowH = DialogScale.windowHeight(screen: area.height, room: down ? base - area.minY - 4 : area.maxY - 4 - base)
        windowHeight = windowH
        let far = down ? base - windowH : base + windowH
        let room = down ? dialogNear - far : far - dialogNear
        let limit = max(80, room)
        let full = stackModel.dialogFull > 0 ? stackModel.dialogFull : 200
        // while the corner is dragged the whole height, so the corner stays under the pointer; then what the lines need;
        // shrunk: what the last line with its answers needs
        let last = stackModel.lastFull > 0 ? stackModel.lastFull + HistoryView.EDGES * stackModel.scale : 120
        let dialogHeight = showDialog ? (DialogScale.dragging ? limit : min(limit, full)) : compact ? min(limit, full, last) : 0
        let shownDialog = showDialog || compact
        let bubbleWidth = min(780, max(140, stackModel.bubbleWidth > 0 ? stackModel.bubbleWidth : 400))
        let width = max(shownDialog ? DialogScale.width : 0, showBubble ? bubbleWidth + Self.SIZE + Self.SIDE_GAP : 0)
        let beyond = shownDialog ? dialogHeight : 0   // the dialog beyond the bubble
        let height = (showBubble ? row : 0) + (beyond > 0 ? beyond - (showBubble ? StackView.OVERLAP : 0) : 0)
        let x = onRightHalf ? c.maxX - width : c.minX
        if fading != nil {   // shown again while it faded out
            fading = nil
            NSAnimationContext.runAnimationGroup { $0.duration = 0.1; stack.animator().alphaValue = 1 }
        }
        stackModel.set(right: onRightHalf, top: down, bubble: showBubble, dialog: shownDialog, dialogHeight: dialogHeight)
        let frame = NSRect(x: x, y: down ? near - height : near, width: width, height: height)
        if stack.frame != frame { stack.setFrame(frame, display: false); movedAt = Date() }
        // the bubble and the dialog laid out and drawn now, in the same frame as the panel's place (owner 29.11.2026:
        // they came and went one after the other), not on a later pass of SwiftUI's
        stack.contentView?.layoutSubtreeIfNeeded()
        stack.displayIfNeeded()
        if !stack.isVisible {
            refronted = false
            movedAt = Date()   // nor right after a show: macOS updates its occlusion a moment later (false warnings, 30.11.2026)
            stack.alphaValue = 1
            stack.orderFrontRegardless()
            button?.orderFrontRegardless()   // the button stays over the panel's empty corner beside the bubble
            return
        }
        keepButtonOnTop("layout")
        // «visible» to AppKit while macOS does not show it on this screen (29.11.2026: the dialog was reported shown
        // and stayed unseen until a restart): put in front again — only once it stands still:
        // right after a move macOS has not updated its occlusion yet, and re-fronting on every step of a drag made the
        // drag stutter (owner 29.11.2026). Once each time it goes unseen: macOS keeps a panel unseen while the screen
        // is locked or asleep, and putting it in front every second then only filled the log (236 lines in 3.5 hours)
        guard Date().timeIntervalSince(movedAt) > 0.5 else { return }
        let seen = stack.isOnActiveSpace && stack.occlusionState.contains(.visible)
        if seen { refronted = false; return }   // seen again: a later time it goes unseen is told once more
        if !refronted {
            refronted = true
            Log.warn("dialog", "panel not on screen: put in front again", ["space": stack.isOnActiveSpace])
            stack.orderFrontRegardless()
            button?.orderFrontRegardless()
        }
        // left on another Space (30.11.2026: from 15:37 only the button showed, the bubble and the dialog stayed on the
        // Space it was shown on until a restart — putting it in front does not move it): taken out and put back, which
        // puts a panel that joins all Spaces on the active one; tried again every 2 s while it stays there (told once)
        guard !stack.isOnActiveSpace, Date().timeIntervalSince(spaceTry) > 2 else { return }
        spaceTry = Date()
        stack.orderOut(nil)
        stack.orderFrontRegardless()
        button?.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.1) { [weak self] in self?.layout() }
    }
    private var spaceTry = Date.distantPast

    /// Neither the bubble nor the dialog: the panel fades out (owner 29.11.2026: shown fast, hidden smoothly, both
    /// together), then it is ordered out and its views let go; at once while the button is dragged. Shown again
    /// meanwhile, the fade is turned back (placeStack).
    static let FADE_S = 0.2
    private var fading: UUID?
    /// The button over the stack's panel, whose frame takes in the button's corner (owner 30.11.2026: after a click on
    /// a quick answer the panel stood in front, and a click on the button's cross while listening only hid the cross —
    /// the press went to the panel).
    private func keepButtonOnTop(_ why: String) {
        guard let button, let stack, button.isVisible, stack.isVisible else { return }
        // the window server's order, front first (NSApp.orderedWindows leaves panels out)
        let order = NSWindow.windowNumbers(options: []) ?? []
        guard let b = order.firstIndex(of: button.windowNumber as NSNumber), let s = order.firstIndex(of: stack.windowNumber as NSNumber),
              b > s else { return }
        button.orderFrontRegardless()
        Log.info("button", "put back over the dialog", ["after": why])
    }

    private func hideStack() {
        guard let stack, stack.isVisible, !dragging else {
            stack?.orderOut(nil)
            fading = nil
            stackModel.set(right: onRightHalf, top: onTopHalf, bubble: false, dialog: false, dialogHeight: 0)
            return
        }
        guard fading == nil else { return }
        let mine = UUID()
        fading = mine
        NSAnimationContext.runAnimationGroup({ $0.duration = Self.FADE_S; stack.animator().alphaValue = 0 }, completionHandler: { [weak self] in
            guard let self, self.fading == mine else { return }
            self.fading = nil
            stack.orderOut(nil)
            stack.alphaValue = 1
            self.stackModel.set(right: self.onRightHalf, top: self.onTopHalf, bubble: false, dialog: false, dialogHeight: 0)
        })
    }

    /// The bubble's height follows its text (owner 30.11.2026: «the more text, the bigger the bubble, all of it seen;
    /// and it shrinks back, not staying big» — it was dragged by its edge and kept): what the text needs above the two
    /// line at the button's height, at most the screen's height (a longer draft scrolls). It grows away from the
    /// button's level, the conversation beyond it.
    func fitBubble(_ extra: CGFloat) {
        // owner 30.11.2026: «texts in the bubble are not to be cut» — up to the screen's height, not a third of it
        let room = ((button?.screen ?? NSScreen.main)?.visibleFrame.height ?? 900) - Self.SIZE - 40
        let value = min(max(0, extra.rounded(.up)), room)
        guard abs(value - stackModel.bubbleExtra) >= 1 else { return }
        stackModel.bubbleExtra = value
        layout()
    }

    /// The sizes SwiftUI gives the bubble and the whole conversation; a change places the panel again.
    func reported(bubbleWidth: CGFloat? = nil, dialogFull: CGFloat? = nil, last: CGFloat? = nil) {
        var changed = false
        if let h = last, abs(h - stackModel.lastFull) > 0.5 { stackModel.lastFull = h; changed = true }
        if let w = bubbleWidth, abs(w - stackModel.bubbleWidth) > 0.5 { stackModel.bubbleWidth = w; changed = true }
        if let h = dialogFull { changed = fullReported(h) || changed }
        if changed { DispatchQueue.main.async { self.layout() } }
    }

    /// Owner 30.11.2026: «the dialog window jerked for a second or two as something opened». The lazy list measures the
    /// lines in view and estimates the others: as the dialog crosses its window's limit its whole height flips between
    /// the two, the panel placed anew at each. A growth is taken at once, a shrink once the height stays so SHRINK_S,
    /// so a flip back cancels it; a flapping height is told in the journal.
    static let SHRINK_S = 0.25
    private var shrink: DispatchWorkItem?
    private var fullChanges: [Date] = []
    private var flapTold = Date.distantPast

    /// The dialog's heights as reported, the last ones (Cli --stack-bench).
    private(set) var fullReports: [CGFloat] = []

    /// True: the dialog's height taken now.
    private func fullReported(_ h: CGFloat) -> Bool {
        fullReports = fullReports.suffix(199) + [h]
        let now = stackModel.dialogFull
        guard abs(h - now) > 0.5 else { shrink?.cancel(); shrink = nil; return false }
        let t = Date()
        fullChanges = fullChanges.filter { t.timeIntervalSince($0) < 1 } + [t]
        if fullChanges.count >= 8, t.timeIntervalSince(flapTold) > 10 {
            flapTold = t
            Log.warn("dialog", "height flapping", ["changes_1s": fullChanges.count, "from": Double(now.rounded()), "to": Double(h.rounded())])
        }
        shrink?.cancel(); shrink = nil
        if h > now || now == 0 || !(stack?.isVisible ?? false) { stackModel.dialogFull = h; return true }
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.shrink = nil
            self.stackModel.dialogFull = h
            self.layout()
        }
        shrink = w
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.SHRINK_S, execute: w)
        return false
    }

    /// ⌘C and ⌘A in the conversation's panel: with no Edit menu (a menu bar app whose panels never activate it) the
    /// selected text's own copy: and selectAll: are sent to it directly, by the key's code (any layout).
    private static var copyWatch: Any?
    static func watchCopy() {
        guard copyWatch == nil else { return }
        copyWatch = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
            guard flags == .command || flags == [.command, .shift], let window = event.window, window.isKeyWindow,
                  !(window.firstResponder is DraftTextView) else { return event }   // the draft has its own handler
            // the edit commands by the key's code (any layout) to whatever has the focus: selected text, a text field
            let editable = (window.firstResponder as? NSTextView)?.isEditable == true
            let action: Selector?
            switch (event.keyCode, flags.contains(.shift)) {
            case (8, false): action = #selector(NSText.copy(_:))
            case (0, false): action = #selector(NSText.selectAll(_:))
            case (9, false): action = editable ? #selector(NSText.paste(_:)) : nil
            case (7, false): action = editable ? #selector(NSText.cut(_:)) : nil
            case (6, false): action = editable ? Selector(("undo:")) : nil
            case (6, true): action = editable ? Selector(("redo:")) : nil
            default: action = nil
            }
            guard let action, NSApp.sendAction(action, to: nil, from: nil) else { return event }
            return nil
        }
    }

    // MARK: the menu (owner 27.11.2026): a right click puts a row of equal buttons where the bubble stands (the bubble
    // steps aside) and hides the conversation (owner 29.11.2026: the pointer on the button shows it now); a right click
    // again, a button, or five seconds close the menu.

    static let MENU_SIZE: CGFloat = 44, MENU_GAP: CGFloat = 10
    /// From the button to what stands beside it: the bubble and the menu's first button alike (owner 28.11.2026).
    static let SIDE_GAP: CGFloat = 16

    /// Whether the conversation stays shown after the menu closes.
    private var shownHistory: Bool { Conversation.shared.active ? showsHistory : historyOpen }

    /// The dialog's pin at its top right (owner 28.11.2026, instead of the menu's item): kept shown or not.
    func toggleHistoryPin() {
        if Conversation.shared.active { showsHistory.toggle() } else { historyOpen.toggle() }
        // owner 28.11.2026: «Unpin» closes the dialog at once — with the menu, which shows it too
        if !shownHistory && !menu.isEmpty { closeMenu() } else { layout() }
    }

    private func toggleMenu() { menu.isEmpty ? openMenu() : closeMenu() }

    private func openMenu() {
        // owner 29.11.2026: the counters live in the menu; 30.11.2026: a click asks in the dialog to read them out
        let notices = Notices.shared.waiting().count, questions = Questions.open().count
        // Settings the nearest to the button (owner 29.11.2026), the counters after it
        var items: [(String, String, String?, () -> Void)] = [("gearshape.fill", "Settings", nil, { Delegate.showMain() })]
        // shown with none too, the request sent all the same (owner 30.11.2026: «show them even when there are none:
        // I want to hear how Clodex answers»)
        items.append(("bell.fill", "Notices: read them out", "\(notices)", { Brain.shared.clicked(.notices) }))
        items.append(("questionmark", "Open questions: read them out", "\(questions)", { Brain.shared.clicked(.questions) }))
        // owner 30.11.2026: watching back in this menu, for everyone (it was in Developer Mode only since 29.11)
        items.append(Watch.on ? ("eye.slash", "Stop watching Clodex (\(Watch.minutesLeft) min left)", nil, { Watch.stop("menu") })
                              : ("eye", "Watch Clodex for an hour: a session you choose sees each line and fixes Clodex's faults", nil, { WatchWindow.show() }))
        Log.info("menu", "opened", ["notices": notices, "questions": questions])
        for (symbol, title, count, action) in items {
            let side = Self.MENU_SIZE + 24   // room for the shadow
            let p = Self.panel(NSSize(width: side, height: side))
            p.contentView = NSHostingView(rootView: MenuBubble(symbol: symbol, title: title, size: Self.MENU_SIZE, count: count, onHover: { [weak self, weak p] inside in
                guard let self, let p else { return }
                self.menuHover(inside, title: title, over: p)
            }) { [weak self] in
                self?.closeMenu(); self?.showBubbleAfterMenu(); action()
            })
            p.orderFrontRegardless()
            menu.append(p)
        }
        placeMenu()
        layout()
        armMenuClose()
    }

    /// The pointer on the dialog: the menu (and the dialog it shows) stays; leaving it gives the five seconds again.
    private var hoverDialog = false
    func dialogHover(_ inside: Bool) {
        hoverDialog = inside
        DialogFeed.shared.reading = inside
        hoverChanged()
        layout()   // the pointer on the dialog keeps the bubble too (idleCheck)
        guard !menu.isEmpty else { return }
        if inside { menuClose?.cancel() } else { armMenuClose() }
    }

    /// The menu closes by itself after five seconds.
    private func armMenuClose() {
        menuClose?.cancel()
        // not while the pointer is on the dialog the menu shows (owner 28.11.2026: it went away while being scrolled)
        let item = DispatchWorkItem { [weak self] in if self?.hoverDialog == false { self?.closeMenu() } }
        menuClose = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: item)
    }

    // MARK: the menu bubbles' tooltips (owner 27.11.2026): the panels never become key, so macOS shows no .help; a dark
    // label like the button's hint appears above the bubble after half a second, and the menu stays while the pointer is on it

    private var tip: NSPanel?
    private var tipTimer: DispatchWorkItem?

    private func menuHover(_ inside: Bool, title: String, over bubble: NSPanel) {
        tipTimer?.cancel()
        tip?.orderOut(nil)
        guard inside else { armMenuClose(); return }
        menuClose?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.showTip(title, over: bubble) }
        tipTimer = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: item)
    }

    private func showTip(_ title: String, over bubble: NSPanel) {
        guard menu.contains(bubble) else { return }
        // the bubble's panel has 12 pt of room around the circle
        if onTopHalf { placeTip(title, centerX: bubble.frame.midX, top: bubble.frame.minY + 12 - 2, screen: bubble.screen) }
        else { placeTip(title, centerX: bubble.frame.midX, bottom: bubble.frame.maxY - 12 + 2, screen: bubble.screen) }
    }

    /// The label above a point (bottom) or, with the button at the top, below one (top).
    private func placeTip(_ title: String, centerX: CGFloat, bottom: CGFloat? = nil, top: CGFloat? = nil, screen: NSScreen?) {
        let p = tip ?? Self.panel(NSSize(width: 200, height: 30))
        p.ignoresMouseEvents = true
        let view = NSHostingView(rootView: TipView(text: title))
        p.contentView = view
        tip = p
        let size = view.fittingSize
        let area = screen?.visibleFrame ?? .infinite
        let x = min(max(centerX - size.width / 2, area.minX + 4), area.maxX - size.width - 4)
        let y = bottom ?? ((top ?? 0) - size.height)
        p.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: size), display: true)
        p.orderFrontRegardless()
    }

    /// The bubble's buttons (Correct, Send, Cancel; owner 27.11.2026: they no longer widen to show their names): the
    /// same label above the bubble, over the pointer, after half a second.
    func buttonTip(_ inside: Bool, title: String) {
        tipTimer?.cancel()
        tip?.orderOut(nil)
        guard inside, let stack else { return }
        let x = NSEvent.mouseLocation.x
        let item = DispatchWorkItem { [weak self] in
            guard let self, stack.isVisible, self.stackModel.showBubble else { return }
            // the bubble's row is the panel's bottom (its top with the button at the top), with 10 pt of room for the shadow
            let row = Self.SIZE + 20 + self.stackModel.bubbleExtra
            if self.stackModel.top { self.placeTip(title, centerX: x, top: stack.frame.maxY - row + 10 - 4, screen: stack.screen) }
            else { self.placeTip(title, centerX: x, bottom: stack.frame.minY + row - 10 + 4, screen: stack.screen) }
        }
        tipTimer = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: item)
    }

    private var lastDialogWhy = ""

    private func closeMenu() {
        if !menu.isEmpty { Log.info("menu", "closed") }
        menuClose?.cancel()
        tipTimer?.cancel()
        tip?.orderOut(nil)
        menu.forEach { $0.orderOut(nil) }
        menu = []
        if !hoverButton { hushed = false }
        layout()
    }

    /// The row level with the button, on the side the bubble takes (away from the nearer screen edge); called on
    /// opening and on every step of a drag, so it moves with the button.
    private func placeMenu() {
        guard let c = circle, !menu.isEmpty else { return }
        for (i, p) in menu.enumerated() {
            let side = p.frame.width
            let offset = Self.SIDE_GAP + CGFloat(i) * (Self.MENU_SIZE + Self.MENU_GAP) + Self.MENU_SIZE / 2
            let x = onRightHalf ? c.minX - offset : c.maxX + offset
            p.setFrameOrigin(NSPoint(x: x - side / 2, y: c.midY - side / 2))
        }
    }

    // MARK: the bubble on hover (owner 27.11.2026): the pointer on the button shows the last bubble; it hides when the
    // pointer has left both the button and the bubble (unless its text is being edited)

    /// One timeout for the bubble's hiding (owner 28.11.2026): after the menu, and in a conversation when nothing new
    /// comes into it (no speech, no typing, Clodex neither thinks nor speaks); new words bring it back.
    static let BUBBLE_HIDE_S = 3.0
    private var idle = false
    private var idleTimer: DispatchWorkItem?
    private var idleDue = Date.distantPast
    /// Two hidings due this close are done in one pass (the idle bubble's and the pointer's, both BUBBLE_HIDE_S after
    /// the pointer left: they hid one after the other, owner 29.11.2026).
    static let TOGETHER_S = 0.5
    private var lastContent = ""
    private var lastWhy = ""

    private func idleCheck(_ talk: Conversation, editing: Bool) {
        guard talk.active else { idle = false; idleTimer?.cancel(); idleTimer = nil; lastContent = ""; return }
        let content = [talk.pending, talk.partial, talk.reply, "\(talk.images.count)", "\(talk.state)", "\(talk.correcting)"].joined(separator: "|")
        // owner 28.11.2026: the caret in it or the pointer on it keeps it shown
        let busy = editing || hoverBubble || hoverButton || hoverDialog || talk.state != .listening || talk.correcting
        if content != lastContent || busy {
            lastContent = content
            idle = false
            idleTimer?.cancel(); idleTimer = nil
        }
        guard !busy, !idle, idleTimer == nil else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.idleTimer = nil
            self.idle = true
            // the pointer's hiding due about now goes in the same pass
            if self.unpeek != nil, self.unpeekDue.timeIntervalSinceNow < Self.TOGETHER_S { self.unpeek?.cancel(); self.unpeek = nil; _ = self.dropPeeks() }
            self.layout()
        }
        idleTimer = item
        idleDue = Date().addingTimeInterval(Self.BUBBLE_HIDE_S)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.BUBBLE_HIDE_S, execute: item)
    }

    private var hoverButton = false, hoverBubble = false, dragging = false
    private var peek = false
    private var unpeek: DispatchWorkItem?

    /// After a stop the bubble and the dialog stay hidden until the pointer leaves the button and comes back, a conversation starts,
    /// a notice or an answer comes.
    private var quiet = false, quietLeft = false
    private var lastState: Conversation.State?

    private func hideAfterStop() {
        quiet = true; quietLeft = false
        peek = false
        historyPeek = false
        unpeek?.cancel(); unpeek = nil
        stack?.makeFirstResponder(nil)
        layout()
    }

    /// A right click hid the dialog: while the menu is open and the pointer is on the button, the pointer's dialog
    /// and a kept one stay hidden (owner 29.11.2026).
    private var hushed = false

    func buttonHover(_ inside: Bool) {
        if quiet { if !inside { quietLeft = true } else if quietLeft { quiet = false } }
        if !inside && menu.isEmpty { hushed = false }
        hoverButton = inside
        hoverChanged()
        layout()
        cancelTip(inside && Self.stoppable)
    }

    /// A click on the button now stops Clodex's speech, cancels the request it thinks over, ends the dictation (and
    /// starts the conversation), or ends the conversation it listens in (owner 30.11.2026: «wherever a click cancels
    /// something, the cross with a tip» — every state of onLeft but the start of a conversation).
    static var stoppable: Bool { stopTip != nil }
    /// The button's cross tip for what a click stops now, nil — nothing (onLeft's order: the speech first).
    static var stopTip: String? {
        let talk = Conversation.shared
        return stopTip(speaking: Speaker.shared.speaking, state: talk.state, active: talk.active, dictating: Dictation.shared.recording)
    }
    static func stopTip(speaking: Bool, state: Conversation.State, active: Bool, dictating: Bool) -> String? {
        if speaking || state == .speaking { return "Stop speaking" }
        if state == .thinking { return "Cancel the request" }
        if dictating { return "End the dictation, start the conversation" }
        return active ? "End the conversation" : nil
    }

    /// What the button's click stops, by it while the pointer is on it (stopTip; owner 30.11.2026).
    func cancelTip(_ on: Bool) {
        tipTimer?.cancel()
        guard on, let b = button else { tip?.orderOut(nil); return }
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.hoverButton, let text = Self.stopTip else { return }
            let f = b.frame
            if self.onTopHalf { self.placeTip(text, centerX: f.midX, top: f.minY + 4, screen: b.screen) }
            else { self.placeTip(text, centerX: f.midX, bottom: f.maxY - 4, screen: b.screen) }
        }
        tipTimer = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: item)
    }
    func bubbleHover(_ inside: Bool) { hoverBubble = inside; hoverChanged(); layout() }

    /// The dialog shown while the pointer is on the button (owner 29.11.2026), and BUBBLE_HIDE_S more after it
    /// leaves the button, the bubble and the dialog; on the dialog it stays, to be read and scrolled.
    private var historyPeek = false
    /// A menu button pressed (owner 27.11.2026): the bubble takes the menu's place at once and stays a few seconds,
    /// longer while the pointer is on it or on the button.
    private func showBubbleAfterMenu() {
        unpeek?.cancel()
        peek = true
        layout()
        let item = DispatchWorkItem { [weak self] in self?.hoverChanged() }
        unpeek = item
        unpeekDue = .distantFuture   // not a hiding: the pointer's rules again after it
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.BUBBLE_HIDE_S, execute: item)
    }

    /// What the pointer shows — the bubble (peek) and the dialog (historyPeek) — stays while it is on the button, the
    /// bubble or the dialog, and goes in one pass once it has left them all (owner 29.11.2026: the bubble and the
    /// dialog hid one after the other): BUBBLE_HIDE_S later while the dialog would go with the bubble, 0.4 s for the
    /// bubble alone.
    private var unpeekDue = Date.distantPast
    private func hoverChanged() {
        unpeek?.cancel(); unpeek = nil
        if dragging { return }
        if hoverButton || hoverBubble || hoverDialog {
            var changed = false
            if (hoverButton || hoverBubble) && !peek { peek = true; changed = true }
            if hoverButton && !quiet && !hushed && !historyPeek { historyPeek = true; changed = true }
            if changed { layout() }
            return
        }
        // while the caret stands in the draft it stays (owner 28.11.2026); a click elsewhere takes the caret out
        // (watchClicks), and then it hides as usual — the draft and its pictures stay for the next time
        watchClicks()
        let delay = historyPeek && !shownHistory && menu.isEmpty ? Self.BUBBLE_HIDE_S : 0.4
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.unpeek = nil
            guard !self.hoverButton, !self.hoverBubble, !self.hoverDialog, !self.dragging else { return }
            var changed = self.dropPeeks()
            // the idle bubble's hiding due about now goes in the same pass
            if self.idleTimer != nil, self.idleDue.timeIntervalSinceNow < Self.TOGETHER_S {
                self.idleTimer?.cancel(); self.idleTimer = nil; self.idle = true; changed = true
            }
            if changed { self.layout() }
        }
        unpeek = item
        unpeekDue = Date().addingTimeInterval(delay)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    /// The pointer's bubble (unless its draft is being edited) and dialog taken back; whether anything changed.
    private func dropPeeks() -> Bool {
        var changed = false
        if peek && !editingDraft { peek = false; changed = true }
        if historyPeek { historyPeek = false; changed = true }
        return changed
    }

    /// A click in another app ends the draft's editing: a panel that never activates the app stayed key after it,
    /// and the bubble never hid.
    private var clickWatch: Any?
    private func watchClicks() {
        guard clickWatch == nil else { return }
        clickWatch = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            guard let self, let stack = self.stack, stack.isKeyWindow else { return }
            stack.makeFirstResponder(nil)
            stack.resignKey()
            self.hoverChanged()
            self.layout()   // the idle hiding starts counting (owner 28.11.2026)
        }
    }

    /// The caret stands in the draft: its panel is key and the text has the focus (a click elsewhere takes the focus
    /// out, but a panel that never activates the app stays key).
    private var editingDraft: Bool {
        guard let stack, stack.isKeyWindow else { return false }
        return stack.firstResponder is DraftTextView
    }

    /// A key typed in the draft (kept for the draft's hiding rules).
    func typed() {}

}

/// The app's icon with a stateful conversation halo (owner 29.11.2026: no × — the button cannot be hidden).
final class ButtonView: NSView {
    var onLeft: (() -> Void)?
    var onRight: (() -> Void)?
    var onMoved: (() -> Void)?
    var onHover: ((Bool) -> Void)?
    var onDrag: (() -> Void)?
    private var active = false
    private var conversationState = Conversation.State.listening
    private var dictating = false
    private let halo = CALayer()
    private var accessibilityObserver: AnyCancellable?
    private var visibilityObserver: AnyCancellable?
    private var downAt: NSPoint?
    private var moved = false
    private var tracking: NSTrackingArea?
    /// The circle's width now: SIZE in a conversation, IDLE_SIZE outside it.
    private(set) var diameter = FloatingUI.IDLE_SIZE
    /// The drawn circle, in the panel's bottom left corner (owner 30.11.2026: it shrinks toward that corner, not its
    /// center), inside the margin for the halo and the shadow.
    var circleRect: NSRect { NSRect(x: 8, y: 8, width: diameter, height: diameter) }
    /// The situation's animated emoji over the icon (ButtonEmoji.swift)
    let emoji = EmojiLayerView(frame: NSRect(x: 8, y: 8, width: FloatingUI.SIZE, height: FloatingUI.SIZE))
    /// ✕ over the emoji while Clodex thinks or speaks and the pointer is on the button: a click cancels the request or
    /// stops the speech (owner 30.11.2026: one cross for both).
    private let cancelMark: NSImageView = {
        let side: CGFloat = 26
        let v = NSImageView(frame: NSRect(x: 8 + (FloatingUI.SIZE - side) / 2, y: 8 + (FloatingUI.SIZE - side) / 2, width: side, height: side))
        v.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Cancel the request")?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .bold))
        v.contentTintColor = .white
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        v.layer?.cornerRadius = side / 2
        v.isHidden = true
        return v
    }()

    /// Owner 30.11.2026: the ✕ over what the button shows now (the emoji's animation goes on under it), not in its
    /// place — hiding the emoji left the app's plain icon.
    func showCancel(_ on: Bool) {
        guard cancelMark.isHidden == on else { return }
        cancelMark.isHidden = !on
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        halo.frame = bounds
        layer?.addSublayer(halo)
        accessibilityObserver = NSWorkspace.shared.notificationCenter.publisher(
            for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification
        ).sink { [weak self] _ in self?.refreshHalo() }
        addSubview(emoji)
        addSubview(cancelMark)
        emoji.frame = circleRect
        updateTrackingAreas()
    }

    /// The pointer counts on the circle only (with a few points around it): the idle button is small in its panel.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: circleRect.insetBy(dx: -4, dy: -4), options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let p = convert(point, from: superview)
        let r = circleRect.insetBy(dx: -4, dy: -4)
        return hypot(p.x - r.midX, p.y - r.midY) <= r.width / 2 ? super.hitTest(point) : nil
    }

    /// The circle's size for a conversation on or off; the emoji and the halo follow, the bottom left corner stays.
    private func resize() {
        let d = active ? FloatingUI.SIZE : FloatingUI.IDLE_SIZE
        guard d != diameter else { return }
        diameter = d
        emoji.frame = circleRect
        updateTrackingAreas()
        needsDisplay = true
        Log.info("button", "size", ["to": Double(d), "active": active])
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The dictation listens (owner 28.11.2026): the same two crescents as a conversation's listening, side by side.
    func updateDictation(_ on: Bool) {
        guard dictating != on else { return }
        dictating = on
        refreshHalo()
    }

    func updateConversation(active: Bool, state: Conversation.State) {
        guard self.active != active || conversationState != state else { return }
        self.active = active
        conversationState = state
        resize()
        refreshHalo()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        visibilityObserver = window.map { window in
            NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification, object: window)
                .sink { [weak self] _ in self?.refreshHalo() }
        }
        refreshHalo()
    }

    /// Core Animation runs the halo without a redraw timer. Hidden/idle buttons retain no animations.
    private func refreshHalo() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        halo.sublayers?.forEach { $0.removeFromSuperlayer() }
        halo.removeAllAnimations()
        defer { CATransaction.commit() }
        guard active || dictating, window?.isVisible == true else { return }

        let reducedMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let color: NSColor
        // owner 28.11.2026: the bubbles' own cyan and orange (BubbleColor.cyan, BubbleColor.user)
        let cyan = NSColor(red: 0.18, green: 0.78, blue: 0.88, alpha: 1), orange = NSColor(red: 1, green: 0.55, blue: 0.2, alpha: 1)
        switch conversationState {
        case .listening: color = cyan
        case .thinking: color = NSColor(red: 0.72, green: 0.57, blue: 1, alpha: 1)
        case .speaking: color = cyan
        }
        let center = CGPoint(x: circleRect.midX, y: circleRect.midY)
        let radius = diameter / 2 + 2

        func stroke(_ path: CGPath, width: CGFloat, opacity: Float, in tint: NSColor? = nil) -> CAShapeLayer {
            let color = tint ?? color
            let shape = CAShapeLayer()
            shape.frame = bounds
            shape.path = path
            shape.fillColor = nil
            shape.strokeColor = color.cgColor
            shape.lineWidth = width
            shape.lineCap = .round
            shape.opacity = opacity
            shape.shadowColor = color.cgColor
            shape.shadowOpacity = 0.65
            shape.shadowRadius = 2
            shape.shadowOffset = .zero
            halo.addSublayer(shape)
            return shape
        }

        func arc(from start: CGFloat, to end: CGFloat) -> CGPath {
            let path = CGMutablePath()
            path.addArc(center: center, radius: radius, startAngle: start, endAngle: end, clockwise: false)
            return path
        }

        func animate(_ target: CALayer, key: String, values: [Double], duration: Double, offset: Double = 0) {
            guard !reducedMotion else { return }
            let animation = CAKeyframeAnimation(keyPath: key)
            animation.values = values
            animation.duration = duration
            animation.beginTime = CACurrentMediaTime() - offset
            animation.repeatCount = .infinity
            animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            target.add(animation, forKey: key)
        }

        // A quiet continuous track ties all three silhouettes together and separates them from the desktop.
        let track = stroke(arc(from: 0, to: .pi * 2), width: 1, opacity: 0.22)
        track.shadowOpacity = 0
        if dictating {
            // the listening crescents turned a quarter, by the icon's own figures: orange left, cyan right
            for (start, tint) in [(CGFloat.pi * 0.62, orange), (CGFloat.pi * 1.62, cyan)] {
                let crescent = stroke(arc(from: start, to: start + .pi * 0.76), width: 2.5, opacity: 0.85, in: tint)
                animate(crescent, key: "opacity", values: [0.45, 1, 0.45], duration: 2.4)
                animate(crescent, key: "transform.scale", values: [0.985, 1.025, 0.985], duration: 2.4)
            }
            return
        }
        switch conversationState {
        case .listening:
            // Two open crescents breathe slowly, leaving the application icon unobscured.
            // the upper one Clodex's cyan, the lower one the user's orange
            for (start, tint) in [(CGFloat.pi * 0.12, cyan), (CGFloat.pi * 1.12, orange)] {
                let crescent = stroke(arc(from: start, to: start + .pi * 0.76), width: 2.5, opacity: 0.85, in: tint)
                animate(crescent, key: "opacity", values: [0.45, 1, 0.45], duration: 2.4)
                animate(crescent, key: "transform.scale", values: [0.985, 1.025, 0.985], duration: 2.4)
            }
        case .thinking:
            // A tapered comet, rather than a full spinning ring.
            let orbit = CALayer()
            orbit.frame = bounds
            halo.addSublayer(orbit)
            for index in 0..<14 {
                let start = CGFloat(index) * .pi / 24
                let segment = stroke(arc(from: start, to: start + .pi / 30), width: 2.7,
                                     opacity: Float(index + 1) / 14)
                segment.removeFromSuperlayer()
                orbit.addSublayer(segment)
            }
            if !reducedMotion {
                let turn = CABasicAnimation(keyPath: "transform.rotation.z")
                turn.fromValue = 0
                turn.toValue = -Double.pi * 2
                turn.duration = 1.8
                turn.repeatCount = .infinity
                orbit.add(turn, forKey: "orbit")
            }
        case .speaking:
            // A travelling ripple of radial dashes; decorative rhythm, not microphone metering.
            for index in 0..<40 {
                let angle = CGFloat(index) * .pi / 20
                let length: CGFloat = index.isMultiple(of: 2) ? 4 : 2.5
                let path = CGMutablePath()
                path.move(to: CGPoint(x: center.x + cos(angle) * (radius - 1),
                                     y: center.y + sin(angle) * (radius - 1)))
                path.addLine(to: CGPoint(x: center.x + cos(angle) * (radius - 1 + length),
                                        y: center.y + sin(angle) * (radius - 1 + length)))
                let dash = stroke(path, width: 1.8, opacity: 0.85)
                animate(dash, key: "opacity", values: [0.25, 1, 0.25], duration: 0.9,
                        offset: Double(index) * 0.055)
            }
        }
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let r = circleRect
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 6
        shadow.shadowOffset = NSSize(width: 0, height: -2)
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.45)
        shadow.set()
        NSColor.black.setFill()
        NSBezierPath(ovalIn: r).fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(ovalIn: r).addClip()
        NSApp.applicationIconImage?.draw(in: r.insetBy(dx: -r.width / 16, dy: -r.width / 16))
        NSGraphicsContext.restoreGraphicsState()
    }

    /// Where the button was grabbed, from the window's origin: each step puts the window there under the pointer
    /// (owner 29.11.2026: added steps lost where macOS held the window at a screen edge, and fast moves left the
    /// button behind the pointer).
    private var grab = NSPoint.zero

    override func mouseDown(with event: NSEvent) {
        // the press too (owner 30.11.2026: a click while listening only hid the cross and left no line): whether the
        // dialog's panel stood over the button then
        let order = NSWindow.windowNumbers(options: []) ?? []
        let mine = window.flatMap { order.firstIndex(of: $0.windowNumber as NSNumber) } ?? 0
        let over = order.prefix(mine).contains { n in
            NSApp.window(withWindowNumber: n.intValue).map { $0 is KeyPanel && $0.isVisible && $0.frame.intersects(window?.frame ?? .zero) } ?? false
        }
        Log.info("button", "pressed", ["dialog_over": over])
        onHover?(false)
        downAt = NSEvent.mouseLocation
        if let window { grab = NSPoint(x: NSEvent.mouseLocation.x - window.frame.minX, y: NSEvent.mouseLocation.y - window.frame.minY) }
        moved = false
        // the release taken here, not left to mouseUp (owner 30.11.2026: at 18:10–18:11 three presses reached the
        // button and none of their releases did — the click neither ended the conversation nor cancelled the request)
        while downAt != nil, let next = window?.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            if next.type == .leftMouseDragged { mouseDragged(with: next) } else { release() }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = downAt, let window else { return }
        let now = NSEvent.mouseLocation
        let dx = now.x - start.x, dy = now.y - start.y
        // owner 30.11.2026: a press on the trackpad moves the pointer a few points — at 4 pt (by x plus y) clicks on the
        // cross were taken for drags; a drag goes further than 10 pt
        if !moved && hypot(dx, dy) < 10 { return }
        let first = !moved
        moved = true
        // the drag begins before the first step: the dialog hides first, not after the button moved under it (owner
        // 29.11.2026: a jerk at the start of a drag while the dialog was still there)
        if first { onDrag?() }
        window.setFrameOrigin(NSPoint(x: now.x - grab.x, y: now.y - grab.y))
        downAt = now
        onDrag?()
    }

    override func mouseUp(with event: NSEvent) { release() }

    private func release() {
        guard downAt != nil else { return }
        downAt = nil
        if moved { onMoved?() } else { onLeft?() }
        moved = false
    }

    override func rightMouseDown(with event: NSEvent) { onRight?() }
}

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
                lines.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { linesHeight = $0; report() }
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

    /// The newest end in view now and after the lazy list has been laid out at a new height.
    private func toLast(_ reader: ScrollViewProxy) {
        for delay in [0.0, 0.1, 0.35] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                if let last = feed.lines.last?.id { reader.scrollTo(last, anchor: newestFirst ? .top : .bottom) }
            }
        }
    }

    /// Owner 30.11.2026: «the dialog scrolled not to its very end — a half transparent round button with an arrow down at
    /// the bottom; its click scrolls the dialog to the end» (with the newest at the top: at the top, an arrow up).
    private func toEnd(_ reader: ScrollViewProxy) -> some View {
        let k = stack.scale
        return Button {
            Log.info("dialog", "scrolled to the end by its button")
            if let last = feed.lines.last?.id { withAnimation(.easeInOut(duration: 0.25)) { reader.scrollTo(last, anchor: newestFirst ? .top : .bottom) } }
        } label: {
            Image(systemName: newestFirst ? "arrow.up" : "arrow.down")
                .font(.system(size: 14 * k, weight: .semibold)).foregroundStyle(Color.white)
                .frame(width: 32 * k, height: 32 * k)
                .background(Circle().fill(Color.black.opacity(0.4)))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 0.5))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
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

/// A round menu bubble, as on the iPhone: dark and half transparent with a thin light ring and a white symbol (its
/// black at 115/255, a white border at 90/255, the symbol size / 2.6); it grows out of the button.
struct MenuBubble: View {
    let symbol: String
    let title: String
    let size: CGFloat
    /// A number in place of the symbol's middle (the menu's counters), the symbol small above it.
    var count: String? = nil
    var onHover: (Bool) -> Void = { _ in }
    let action: () -> Void
    @State private var shown = false
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Group {
                if let count {
                    VStack(spacing: 0) {
                        Image(systemName: symbol).font(.system(size: size / 4.4))
                        Text(count).font(.system(size: size / 3, weight: .semibold)).monospacedDigit()
                    }
                } else {
                    Image(systemName: symbol).font(.system(size: size / 2.6))
                }
            }
            .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(Circle().fill(Color.black.opacity(hover ? 0.6 : 115.0 / 255)))
                .overlay(Circle().stroke(Color.white.opacity(hover ? 0.9 : 90.0 / 255), lineWidth: 1))
                .shadow(color: .black.opacity(0.3), radius: 4, y: 2)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .scaleEffect(shown ? 1 : 0.3)
        .opacity(shown ? 1 : 0)
        .onAppear { withAnimation(.easeOut(duration: 0.2)) { shown = true } }
        .onHover { hover = $0; onHover($0) }
        .padding(12)
    }
}

/// A menu bubble's tooltip, in the hint's dress.
struct TipView: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(.white)
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.black.opacity(0.75)))
            .padding(3)
            .fixedSize()
    }
}

/// The bubble's panel takes the keyboard (its draft is edited) without making Clodex the active app.
final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    /// A press on the panel: macOS puts the panel it lands on in front, over the button beside it.
    var pressed: (() -> Void)?
    override func sendEvent(_ event: NSEvent) {
        super.sendEvent(event)
        if event.type == .leftMouseDown || event.type == .rightMouseDown { pressed?() }
    }
}

/// What the stack's panel shows, set by FloatingUI.placeStack(), and the sizes its views report back.
final class StackModel: ObservableObject {
    @Published private(set) var right = true
    /// The button in the screen's upper half: the bubble at the panel's top, the conversation below, the newest first.
    @Published private(set) var top = false
    @Published private(set) var showBubble = false
    @Published private(set) var showDialog = false
    @Published private(set) var dialogHeight: CGFloat = 200
    /// The dialog's size, its window and its text together (DialogScale).
    @Published var scale: CGFloat = DialogScale.value
    /// The bubble's height above the button's: what its text needs (FloatingUI.fitBubble).
    @Published var bubbleExtra: CGFloat = 0
    var bubbleWidth: CGFloat = 0
    /// The dialog's last line with its quick answers, at scale 1: the shrunk dialog's height (FloatingUI.choicesLine).
    var lastFull: CGFloat = 0
    var dialogFull: CGFloat = 0

    func set(right: Bool, top: Bool, bubble: Bool, dialog: Bool, dialogHeight: CGFloat) {
        if self.right != right { self.right = right }
        if self.top != top { self.top = top }
        if showBubble != bubble { showBubble = bubble }
        if showDialog != dialog {
            DialogFeed.shared.trim()   // lines scrolled back or come while hidden do not stay drawn
            showDialog = dialog
        }
        if dialogHeight > 0, abs(self.dialogHeight - dialogHeight) > 0.5 { self.dialogHeight = dialogHeight }
    }
}

/// The conversation over the bubble, both at the panel's side toward the button; the bubble's row leaves the
/// button's place and the side gap empty.
struct StackView: View {
    /// The conversation's bottom over the bubble's row: the row's 10 pt of shadow room less 6 pt between them.
    static let OVERLAP: CGFloat = 4
    @ObservedObject var model: StackModel

    var body: some View {
        VStack(alignment: model.right ? .trailing : .leading, spacing: -Self.OVERLAP) {
            if !model.top && model.showDialog { HistoryView(height: model.dialogHeight, newestFirst: false) }
            if model.showBubble {
                BubbleView()
                    .frame(minWidth: 140, alignment: model.right ? .trailing : .leading)
                    .fixedSize(horizontal: true, vertical: false)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { FloatingUI.shared.reported(bubbleWidth: $0) }
                    .frame(height: FloatingUI.SIZE + 20 + model.bubbleExtra, alignment: model.top ? .top : .bottom)
                    .padding(model.right ? .trailing : .leading, FloatingUI.SIZE + FloatingUI.SIDE_GAP)
            }
            if model.top && model.showDialog { HistoryView(height: model.dialogHeight, newestFirst: true) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity,
               alignment: model.top ? (model.right ? .topTrailing : .topLeading) : (model.right ? .bottomTrailing : .bottomLeading))
        .environmentObject(model)
    }
}

/// A right click on a view, the left click left to the view under it (a SwiftUI button): only a right mouse
/// down hits this view.
struct RightClick: NSViewRepresentable {
    let action: () -> Void
    final class View: NSView {
        var action: () -> Void = {}
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let type = NSApp.currentEvent?.type, type == .rightMouseDown || type == .rightMouseUp else { return nil }
            return super.hitTest(point)
        }
        override func rightMouseDown(with event: NSEvent) { action() }
    }
    func makeNSView(context: Context) -> View { let v = View(); v.action = action; return v }
    func updateNSView(_ v: View, context: Context) { v.action = action }
}

/// The dialog's lines from the database (owner 28.11.2026: the whole history, scrolled back): the last PAGE at first,
/// an earlier PAGE each time the top is reached; new lines are added as they are written. Owner 30.11.2026: fewer lines
/// shown, the dialog was slow — the panel measures the whole list (its height), so every line is laid out and drawn
/// with its glass however lazy the stack: PAGE is 50 (200 before; «30 is too few, at least 50 and paging»), and the
/// lines go back to the last PAGE (trim) each time the dialog is hidden or shown, and every TRIM_S while the pointer is
/// not on it.
final class DialogFeed: ObservableObject {
    static let shared = DialogFeed()
    static let PAGE = 50
    static let TRIM_S = 60.0
    /// The pointer on the dialog (FloatingUI.dialogHover): reading, the lines scrolled back stay.
    var reading = false
    private var trimmer: Timer?
    /// session — the agent session the line is about (SessionLink), nil for none.
    /// title — the text block's (TextBlock), on Clodex's lines with a detail.
    struct Line: Identifiable, Equatable { let id: Int64; let who: Message.Who; let text: String; var session: String? = nil; var detail = ""; var title = "" }
    @Published private(set) var lines: [Line] = []
    /// A shown line by its id (the question with answers to click, mostly the last one).
    func line(_ id: Int64) -> Line? { id > 0 ? lines.last { $0.id == id } : nil }
    /// Whether earlier lines are in the database.
    @Published private(set) var more = false
    /// The lines opened by a click (a tool line's detail, a text block). Kept here, not in the line's view: the dialog's
    /// views go each time it hides, and the lazy list drops a line scrolled out of view (owner 30.11.2026: «the blocks
    /// often open wrongly» — a block opened closed again by itself at the next show).
    @Published private(set) var opened: Set<Int64> = []
    /// The line last opened or closed, and when: the size change that follows keeps it in place (HistoryView).
    private(set) var toggled: (id: Int64, at: Date) = (0, .distantPast)

    /// Opens or closes a line; true — opened.
    @discardableResult
    func toggle(_ id: Int64) -> Bool {
        toggled = (id, Date())
        if opened.remove(id) != nil { return false }
        opened.insert(id)
        return true
    }

    private init() {
        reload()
        trimmer = Timer.scheduledTimer(withTimeInterval: Self.TRIM_S, repeats: true) { [weak self] _ in
            guard let self, !self.reading else { return }
            self.trim()
        }
    }

    private static func rows(_ sql: String, _ args: [Any?]) -> [Line] {
        Database.shared.query(sql, args).compactMap { row in
            guard let id = row["id"] as? Int64, let text = row["text"] as? String else { return nil }
            let kind = row["kind"] as? String
            return Line(id: id, who: kind == "user" ? .me : kind == "assistant" ? .clodex : .tool, text: text,
                        session: SessionLink.valid(row["session"] as? String), detail: row["detail"] as? String ?? "",
                        title: row["name"] as? String ?? "")
        }
    }

    /// The last page again (after a start or a deletion).
    func reload() {
        let page = Self.rows("SELECT id, kind, name, text, session, detail FROM dialog ORDER BY id DESC LIMIT ?", [Int64(Self.PAGE)])
        lines = page.reversed()
        more = page.count == Self.PAGE
    }

    /// The lines written since the newest shown.
    func refresh() {
        let new = Self.rows("SELECT id, kind, name, text, session, detail FROM dialog WHERE id > ? ORDER BY id", [lines.last?.id ?? 0])
        if !new.isEmpty { lines += new }
    }

    /// Only the last PAGE lines, the earlier ones left to scrolling back.
    func trim() {
        guard lines.count > Self.PAGE else { return }
        lines.removeFirst(lines.count - Self.PAGE)
        more = true
    }

    private var paging = false

    /// The earlier page on the next turn of the run loop; one at a time. Owner 30.11.2026: paging back was slow — a
    /// page takes about 1 ms to read and 30–65 ms to lay out (`--stack-bench`); the 0.4 s held for the spinner was
    /// the slowness, so none is held now.
    func loadEarlierSoon() {
        guard more, !paging else { return }
        paging = true
        DispatchQueue.main.async { [self] in
            paging = false
            loadEarlier()
        }
    }

    func loadEarlier() {
        guard more, let first = lines.first?.id else { return }
        let page = Self.rows("SELECT id, kind, name, text, session, detail FROM dialog WHERE id < ? ORDER BY id DESC LIMIT ?", [first, Int64(Self.PAGE)])
        more = page.count == Self.PAGE
        if !page.isEmpty { lines.insert(contentsOf: page.reversed(), at: 0) }
    }
}


/// The agent session a dialog's line is about (owner 29.11.2026: «messages come from sessions; a button that takes me to
/// that session»): a Claude Desktop chat by its id (local_…), opened with Claude Desktop's claude:// link, or a Codex
/// thread by its id, opened in the Codex app. Only these two forms are kept and opened.
enum SessionLink {
    static func claude(_ id: String) -> Bool { id.range(of: #"^local_[A-Za-z0-9-]{1,64}$"#, options: .regularExpression) != nil }
    static func codex(_ id: String) -> Bool {
        id.range(of: "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$", options: .regularExpression) != nil
    }
    /// The id when it is a Claude chat's or a Codex thread's, else nil (empty, a test session, anything else).
    static func valid(_ id: String?) -> String? {
        guard let id, claude(id) || codex(id) else { return nil }
        return id
    }

    /// The owner's click: the chat or the thread is brought up.
    static func open(_ id: String) {
        if claude(id), let url = URL(string: "claude://code/continue?session=" + id) { NSWorkspace.shared.open(url) }
        else if codex(id) { CodexApp.show(id) }
        else { return }
        Log.info("dialog", "session opened", ["agent": claude(id) ? "claude" : "codex"])
    }

    /// Checks (--session-link-test): the ids kept and refused, and a dialog line keeping its session in the database.
    static func selfTest() -> [String] {
        var failed: [String] = []
        let cases: [(String?, Bool)] = [
            ("local_0a1b2c3d-4e5f-6789-abcd-ef0123456789", true), ("019a3f2e-7c1d-7b2a-9e4f-0123456789ab", true),
            (nil, false), ("", false), ("test", false), ("local_", false), ("local_a b", false), ("local_x;rm", false),
            ("019A3F2E-7C1D-7B2A-9E4F-0123456789AB", false), ("019a3f2e-7c1d-7b2a-9e4f-0123456789ab/../x", false),
            ("https://example.com", false), ("claude://code/continue?session=local_x", false),
        ]
        for (id, ok) in cases where (valid(id) != nil) != ok { failed.append("valid(\(id ?? "nil")) should be \(ok)") }
        // the table keeps it: a line written with a session reads back with it, one without reads back nil
        let db = Database.shared, mark = "session-link-test \(UUID().uuidString)", id = "local_selftest-0001"
        Transcript.line("tool", mark, session: id)
        Transcript.line("tool", mark)
        let rows = db.query("SELECT session FROM dialog WHERE text = ? ORDER BY id", [mark]).map { $0["session"] as? String ?? "?" }
        if rows != [id, ""] { failed.append("dialog rows' sessions: \(rows)") }
        db.run("DELETE FROM dialog WHERE text = ?", [mark])
        // the history file's messages: one kept before the session existed still decodes
        let old = #"[{"id":"6B1D3C2A-1111-2222-3333-444455556666","who":"clodex","text":"hi"}]"#
        let decoded = try? JSONDecoder().decode([Message].self, from: Data(old.utf8))
        if decoded?.first?.session != nil || decoded?.first?.text != "hi" { failed.append("an old history message did not decode") }
        let new = Message(who: .tool, text: "x", session: id)
        if let data = try? JSONEncoder().encode([new]), (try? JSONDecoder().decode([Message].self, from: data))?.first?.session != id {
            failed.append("a message's session did not survive the history file")
        }
        return failed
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

/// Web addresses in the dialog and the bubble are links: a click opens them in the browser (owner 29.11.2026: «are
/// the links clickable?» — they were plain text). Found once per text and kept.
enum Linked {
    private static var made: [String: AttributedString] = [:]
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// A local address written without its scheme (29.11.2026: «localhost:8767/some-page» showed as plain text).
    private static let local = try? NSRegularExpression(pattern: #"\b(?:https?://)?(?:localhost|127\.0\.0\.1)(?::\d{2,5})?(?:/[^\s«»"'<>]*)?"#)

    /// The links in a text: what the detector finds as http(s), and local addresses.
    static func links(_ s: String) -> [(range: Range<String.Index>, url: URL)] {
        let all = NSRange(location: 0, length: (s as NSString).length)
        var found: [(Range<String.Index>, URL)] = []
        for m in detector?.matches(in: s, range: all) ?? [] {
            guard let url = m.url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let r = Range(m.range, in: s) else { continue }
            found.append((r, url))
        }
        for m in local?.matches(in: s, range: all) ?? [] {
            guard var r = Range(m.range, in: s), !found.contains(where: { $0.0.overlaps(r) }) else { continue }
            while r.upperBound > r.lowerBound, ".,;:!?)".contains(s[s.index(before: r.upperBound)]) { r = r.lowerBound..<s.index(before: r.upperBound) }
            let text = String(s[r])
            guard let url = URL(string: text.hasPrefix("http") ? text : "http://" + text) else { continue }
            found.append((r, url))
        }
        return found
    }

    static func text(_ s: String) -> AttributedString {
        if let done = made[s] { return done }
        var out = AttributedString(s)
        for (r, url) in links(s) {
            guard let a = Range(r, in: out) else { continue }
            out[a].link = url
            out[a].underlineStyle = .single
        }
        if made.count > 500 { made.removeAll() }
        made[s] = out
        return out
    }

    /// The text to say: its links left out, they are shown, not read (owner 29.11.2026: «a link read aloud is pointless»).
    static func spoken(_ s: String) -> String {
        var out = s
        for (r, _) in links(s).sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) { out.removeSubrange(r) }
        guard out.count != s.count else { return s }
        return out.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+([.,;:!?)])"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"\(\s*\)"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
