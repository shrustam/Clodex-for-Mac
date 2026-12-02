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
            && Self.dialogShown(peek: historyPeek, dismissed: dismissed, spoke: spoken || thinking,
                                pinned: talk.active ? showsHistory : historyOpen, held: held)
    }
    /// Whether the dialog shows, by its causes: the pointer on the button, a recent answer or thinking (not after a click
    /// outside hid it), its pin, or the pointer holding it.
    static func dialogShown(peek: Bool, dismissed: Bool, spoke: Bool, pinned: Bool, held: Bool) -> Bool {
        peek || (!dismissed && spoke) || pinned || held
    }
    /// Whether a click outside Clodex hides the dialog: shown, not pinned, the draft not being edited.
    static func hidesOnOutsideClick(pinned: Bool, shown: Bool, editing: Bool) -> Bool { !pinned && shown && !editing }
    /// A click outside Clodex hid the unpinned dialog (owner 01.12.2026: «a click outside the window hides the dialog
    /// when it is not pinned»); it is back with the next answer, thinking, notice or the pointer on the button.
    private var dismissed = false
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
        if talk.notice != nil || (talk.state != lastState && (talk.state == .speaking || talk.state == .thinking)) { dismissed = false }
        watchClicks()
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
            : Self.choicesLine > 0 ? talk.active ? "its last question with answers" : "hidden: the conversation is off" : "hidden"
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
        // owner 03.12.2026: «when Clodex is off (the button small), dialogs and questions are not shown» — a question
        // left by a notice's conversation that ended stayed on the screen; the pointer on the button still shows it
        let compact = !showDialog && !hushed && !quiet && !dragging && Self.choicesLine > 0 && Conversation.shared.active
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
            p.arrowHit = Self.arrowHit(stackModel, host)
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
            // looked at once it stands still, also when nothing else calls layout (02.12.2026: never on screen, unseen)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in self?.layout() }
            return
        }
        keepButtonOnTop("layout")
        // «visible» to AppKit while macOS does not show it on this screen (29.11.2026: the dialog was reported shown
        // and stayed unseen until a restart): put in front again — only once it stands still:
        // right after a move macOS has not updated its occlusion yet, and re-fronting on every step of a drag made the
        // drag stutter (owner 29.11.2026). Once each time it goes unseen: macOS keeps a panel unseen while the screen
        // is locked or asleep, and putting it in front every second then only filled the log (236 lines in 3.5 hours)
        guard Date().timeIntervalSince(movedAt) > 0.5 else { return }
        // the window server's word, not AppKit's (02.12.2026: after a restart the panel was never on screen — the
        // window list had it off at every show for minutes — while AppKit called it visible and not occluded, and the
        // journal said «shown»)
        let served = Self.onScreen(stack)
        let seen = served && stack.isOnActiveSpace && stack.occlusionState.contains(.visible)
        if seen { refronted = false; unseenTries = 0; return }   // seen again: a later time it goes unseen is told once more
        if !refronted {
            refronted = true
            Log.warn("dialog", "panel not on screen: put in front again", ["space": stack.isOnActiveSpace, "served": served])
            stack.orderFrontRegardless()
            button?.orderFrontRegardless()
        }
        // still off the screen on the window server's word: taken out and put back, then a new panel
        if !served, Date().timeIntervalSince(spaceTry) > 1 {
            spaceTry = Date()
            unseenTries += 1
            if unseenTries > 2 {
                Log.warn("dialog", "panel never on screen: a new one", ["tries": unseenTries])
                unseenTries = 0
                stack.orderOut(nil)
                stack.contentView = nil
                self.stack = nil
                refronted = false
            } else {
                stack.orderOut(nil)
                stack.orderFrontRegardless()
                button?.orderFrontRegardless()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { [weak self] in self?.layout() }
            return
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
    private var unseenTries = 0

    /// The window server shows the window now (its window list's «on screen»): what the screen has, whatever AppKit
    /// believes.
    static func onScreen(_ w: NSWindow) -> Bool {
        guard w.windowNumber > 0,
              let info = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(w.windowNumber)) as? [[String: Any]],
              let row = info.first else { return false }
        return (row[kCGWindowIsOnscreen as String] as? Bool) == true
    }

    /// Neither the bubble nor the dialog: the panel fades out (owner 29.11.2026: shown fast, hidden smoothly, both
    /// together), then it is ordered out and its views let go; at once while the button is dragged. Shown again
    /// meanwhile, the fade is turned back (placeStack).
    static let FADE_S = 0.2
    private var fading: UUID?
    /// The button over the stack's panel, whose frame takes in the button's corner (owner 30.11.2026: after a click on
    /// a quick answer the panel stood in front, and a click on the button's cross while listening only hid the cross —
    /// the press went to the panel).
    /// KeyPanel.arrowHit of the panel hosting the stack: a press at this window point on the dialog's arrow runs it.
    static func arrowHit(_ model: StackModel, _ host: NSView) -> (NSPoint) -> Bool {
        { [weak model, weak host] point in
            guard let model, let go = model.arrowAction, let host else { return false }
            var at = host.convert(point, from: nil)
            if !host.isFlipped { at.y = host.bounds.height - at.y }
            guard model.arrowFrame.contains(at) else { return false }
            go()
            return true
        }
    }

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
        // the watching's button counts down what is left of its hour (owner 01.12.2026)
        let watchUntil = Watch.until
        // shown with none too, the request sent all the same (owner 30.11.2026: «show them even when there are none:
        // I want to hear how Clodex answers»)
        // owner 01.12.2026: notices and open questions one list for him, one button with their sum
        items.append(("bell.fill", "Notices and open questions: read them out", "\(notices + questions)", { Brain.shared.clicked() }))
        // owner 30.11.2026: watching back in this menu, for everyone; 03.12.2026: in Developer Mode only again («the
        // watching hands its fixes on, which works only in Developer Mode, so its start and its button only there»);
        // a watching still on keeps its stop
        if Watch.on {
            items.append(("eye.slash", "Stop watching Clodex (\(Watch.minutesLeft) min left)", nil, { Watch.stop(Watch.BY_OWNER) }))
        } else if DevMode.shared.enabled {
            items.append(("eye", "Watch Clodex for an hour: a session sees each line and fixes Clodex's faults", nil, { MainActor.assumeIsolated { _ = Watch.request(agent: nil, menu: true) } }))
        }
        // owner 01.12.2026: quitting from this menu too, after its other commands (the menu bar icon's menu has it)
        items.append(("power", "Quit Clodex", nil, { Log.info("menu", "quit"); NSApp.terminate(nil) }))
        Log.info("menu", "opened", ["notices": notices, "questions": questions])
        for (symbol, title, count, action) in items {
            let side = Self.MENU_SIZE + 24   // room for the shadow
            let p = Self.panel(NSSize(width: side, height: side))
            p.contentView = NSHostingView(rootView: MenuBubble(symbol: symbol, title: title, size: Self.MENU_SIZE, count: count,
                                                               until: symbol == "eye.slash" ? watchUntil : nil, onHover: { [weak self, weak p] inside in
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
            guard let self else { return }
            self.outsideClick()
            guard let stack = self.stack, stack.isKeyWindow else { return }
            stack.makeFirstResponder(nil)
            stack.resignKey()
            self.hoverChanged()
            self.layout()   // the idle hiding starts counting (owner 28.11.2026)
        }
    }

    /// A click in another app (a global monitor sees no click on Clodex's own panels): an unpinned dialog shown goes;
    /// a pinned one stays.
    func outsideClick() {
        guard !dismissed, Self.hidesOnOutsideClick(pinned: shownHistory, shown: historyVisible, editing: editingDraft) else { return }
        dismissed = true
        historyPeek = false
        Log.info("dialog", "hidden by a click outside")
        layout()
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
