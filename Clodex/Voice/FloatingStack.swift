import AppKit
import Combine
import QuartzCore
import SwiftUI

/// A round menu bubble, as on the iPhone: dark and half transparent with a thin light ring and a white symbol (its
/// black at 115/255, a white border at 90/255, the symbol size / 2.6); it grows out of the button.
struct MenuBubble: View {
    let symbol: String
    let title: String
    let size: CGFloat
    /// A number in place of the symbol's middle (the menu's counters), the symbol small above it.
    var count: String? = nil
    /// The end a countdown under the symbol runs to (the watching's hour, owner 01.12.2026: «a timer counting down how
    /// much of the watching is left»), m:ss, ticking each second.
    var until: Date? = nil
    var onHover: (Bool) -> Void = { _ in }
    let action: () -> Void
    @State private var shown = false
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Group {
                if let until {
                    VStack(spacing: 1) {
                        Image(systemName: symbol).font(.system(size: size / 4.4))
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text(Self.left(until, now: context.date)).font(.system(size: size / 4.6, weight: .semibold)).monospacedDigit()
                        }
                    }
                } else if let count {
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

extension MenuBubble {
    /// What is left until `end`, m:ss (h:mm:ss from an hour), 0:00 once past.
    static func left(_ end: Date, now: Date = Date()) -> String {
        let s = max(0, Int(end.timeIntervalSince(now).rounded(.up)))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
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
    /// A press at this point of the window was the dialog's arrow to its newest line, and it acted: the event goes no further.
    var arrowHit: ((NSPoint) -> Bool)?
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, arrowHit?(event.locationInWindow) == true { pressed?(); return }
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
    /// The dialog's round arrow to its newest line while shown: its frame in the panel's top-left coordinates and what it does.
    private(set) var arrowFrame: CGRect = .null
    private(set) var arrowAction: (() -> Void)?

    func arrow(_ frame: CGRect, _ action: (() -> Void)?) {
        arrowFrame = action == nil ? .null : frame
        arrowAction = action
    }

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
