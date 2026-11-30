import AppKit
import Combine
import QuartzCore
import SwiftUI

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
