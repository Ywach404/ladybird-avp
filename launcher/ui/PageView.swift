// ladybird-avp: the page, as a view: frames in its layer, gestures and the keyboard to the engine.

import SwiftUI
import UIKit

struct PageView: UIViewRepresentable {
    let browser: Browser

    func makeUIView(context: Context) -> PageUIView {
        let view = PageUIView(engine: browser.engine)
        browser.pageView = view
        return view
    }

    func updateUIView(_ view: PageUIView, context: Context) {}
}

// UIKit rather than SwiftUI gestures: a recognizer reports where a pinch landed in the view's own points, and a pan its
// velocity, which the scroll's momentum needs. On visionOS both fire for an indirect pinch where the user looks.
final class PageUIView: UIView, UIKeyInput {
    private let engine: LBEngine
    private var hasStarted = false
    private var pendingResize: DispatchWorkItem?
    private var lastPanTranslation = CGPoint.zero
    private var momentum: Momentum?
    private(set) var shownFrame: CGImage?

    init(engine: LBEngine) {
        self.engine = engine
        super.init(frame: .zero)
        backgroundColor = .white
        clipsToBounds = true
        // A frame keeps its own size until the page catches up with a resize, so it is pinned to the top left rather
        // than stretched.
        layer.contentsGravity = .topLeft
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(didTap(_:))))
        addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(didPan(_:))))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    // Pixels per point. visionOS reports the window's scale through the trait collection; a launch may set another to
    // measure what painting fewer pixels saves.
    private var scale: Double {
        if let override = ProcessInfo.processInfo.environment["LADYBIRD_AVP_SCALE"], let value = Double(override), value > 0 {
            return value
        }
        let scale = traitCollection.displayScale
        return scale > 0 ? scale : 2
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = bounds.size
        guard size.width >= 1, size.height >= 1 else { return }
        if !hasStarted {
            hasStarted = true
            engine.start(url: Browser.startURL, width: size.width, height: size.height, scale: scale)
            return
        }
        // A window being resized lays out on every step; the page is told once the size settles for a moment.
        pendingResize?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let size = self.bounds.size
            self.engine.resize(width: size.width, height: size.height, scale: self.scale)
        }
        pendingResize = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
    }

    func show(_ frame: CGImage, scale: Double) {
        shownFrame = frame
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contentsScale = scale
        layer.contents = frame
        CATransaction.commit()
    }

    // MARK: Pointer

    @objc private func didTap(_ recognizer: UITapGestureRecognizer) {
        stopMomentum()
        click(at: recognizer.location(in: self))
    }

    func click(at point: CGPoint) {
        engine.click(x: point.x, y: point.y)
    }

    @objc private func didPan(_ recognizer: UIPanGestureRecognizer) {
        let location = recognizer.location(in: self)
        switch recognizer.state {
        case .began:
            stopMomentum()
            lastPanTranslation = .zero
        case .changed:
            let translation = recognizer.translation(in: self)
            let delta = CGPoint(x: translation.x - lastPanTranslation.x, y: translation.y - lastPanTranslation.y)
            lastPanTranslation = translation
            // The page moves with the hand, as a touch scroll does: a hand moving up scrolls the page down.
            scroll(by: CGPoint(x: -delta.x, y: -delta.y), at: location, phase: .changed)
        case .ended, .cancelled:
            scroll(by: .zero, at: location, phase: .ended)
            if recognizer.state == .ended {
                let velocity = recognizer.velocity(in: self)
                startMomentum(velocity: CGPoint(x: -velocity.x, y: -velocity.y), at: location)
            }
        default:
            break
        }
    }

    func scroll(by delta: CGPoint, at point: CGPoint, phase: LBScrollPhase) {
        engine.scroll(deltaX: delta.x, deltaY: delta.y, x: point.x, y: point.y, phase: phase)
    }

    // A flick keeps the page moving and slowing, as a scroll view's does.
    private final class Momentum {
        var velocity: CGPoint
        let location: CGPoint
        var link: CADisplayLink?
        var lastTimestamp: CFTimeInterval = 0

        init(velocity: CGPoint, location: CGPoint) {
            self.velocity = velocity
            self.location = location
        }
    }

    private func startMomentum(velocity: CGPoint, at location: CGPoint) {
        guard hypot(velocity.x, velocity.y) > 200 else { return }
        let momentum = Momentum(velocity: velocity, location: location)
        let link = CADisplayLink(target: self, selector: #selector(stepMomentum(_:)))
        momentum.link = link
        self.momentum = momentum
        link.add(to: .main, forMode: .common)
    }

    @objc private func stepMomentum(_ link: CADisplayLink) {
        guard let momentum else {
            link.invalidate()
            return
        }
        let elapsed = momentum.lastTimestamp == 0 ? link.duration : link.timestamp - momentum.lastTimestamp
        momentum.lastTimestamp = link.timestamp
        let delta = CGPoint(x: momentum.velocity.x * elapsed, y: momentum.velocity.y * elapsed)
        scroll(by: delta, at: momentum.location, phase: .momentum)
        // About the deceleration of a UIScrollView: the speed falls by a factor of 0.998 per millisecond.
        let decay = pow(0.998, elapsed * 1000)
        momentum.velocity = CGPoint(x: momentum.velocity.x * decay, y: momentum.velocity.y * decay)
        if hypot(momentum.velocity.x, momentum.velocity.y) < 20 {
            stopMomentum()
        }
    }

    private func stopMomentum() {
        momentum?.link?.invalidate()
        momentum = nil
    }

    // MARK: Keyboard

    // The system keyboard comes up when this view becomes first responder, which it does while a field in the page
    // has focus.
    func setKeyboardShown(_ shown: Bool) {
        if shown {
            becomeFirstResponder()
        } else if isFirstResponder {
            resignFirstResponder()
        }
    }

    override var canBecomeFirstResponder: Bool { true }

    // Always true, so that the keyboard's delete key reaches the page even when this view has typed nothing itself.
    var hasText: Bool { true }

    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no

    func insertText(_ text: String) {
        // Return and tab act as keys, so that a form submits and focus moves; everything else is typed text.
        if text == "\n" {
            engine.press(.return)
        } else if text == "\t" {
            engine.press(.tab)
        } else {
            engine.insertText(text)
        }
    }

    func deleteBackward() {
        engine.press(.backspace)
    }
}
