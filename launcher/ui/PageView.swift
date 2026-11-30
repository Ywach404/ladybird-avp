// ladybird-avp: the page, as a view: frames in its layer, gestures and the keyboard to the engine.

import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct PageView: UIViewRepresentable {
    let browser: Browser
    /// Whether the page is the one its window shows; the others are hidden, in the view itself (BrowserWindow).
    let isShown: Bool
    /// Whether the page is a column of a panorama (Panorama.swift), where the row scrolls sideways and the page only
    /// up and down.
    var isInPanorama = false

    /// The corners of a page in a panorama's column; a page that fills its window has the window's own.
    static let panoramaCornerRadius: CGFloat = 24

    // The tab's own view, made once by the tab: a tab that moves to another window brings it, so its page goes on
    // showing without a reload (Browser.pageView). A window going into panorama or out of it moves it the same way,
    // from the window's stack of pages to a column of its row and back.
    func makeUIView(context: Context) -> PageUIView {
        let view = browser.pageView!
        view.removeFromSuperview()
        view.isHidden = !isShown
        apply(to: view)
        return view
    }

    func updateUIView(_ view: PageUIView, context: Context) {
        if view.isHidden == isShown {
            view.isHidden = !isShown
        }
        apply(to: view)
    }

    private func apply(to view: PageUIView) {
        if view.isInPanorama != isInPanorama {
            view.isInPanorama = isInPanorama
            view.layer.cornerRadius = isInPanorama ? Self.panoramaCornerRadius : 0
        }
    }
}

// UIKit rather than SwiftUI gestures: a recognizer reports where a pinch landed in the view's own points, and a pan its
// velocity, which the scroll's momentum needs. On visionOS both fire for an indirect pinch where the user looks.
//
// The page's links and controls each get a transparent subview with a hover effect (PageTargets.swift), which is how
// they light up under the user's gaze. They are subviews of this view, not a SwiftUI layer over it, because a
// recognizer also sees the touches that land on its view's subviews: a tap on a link is the same tap as anywhere on
// the page, and a drag that starts on one still scrolls.
final class PageUIView: UIView, UIKeyInput, UIGestureRecognizerDelegate {
    let engine: LBEngineView
    // The page the view opens with once it knows its size: its window's own.
    private let startURL: String
    private var hasStarted = false
    private var pendingResize: DispatchWorkItem?
    private var lastPanTranslation = CGPoint.zero
    private var momentum: Momentum?
    private(set) var shownFrame: CGImage?
    /// How many frames the view has been handed, for a scripted check that the page goes on painting.
    private(set) var presentedFrameCount = 0

    // The frame sits in a layer of its own, under the target views, so that a pinch can scale it alone.
    private let frameLayer = CALayer()

    private var targetViews: [UIView] = []
    private(set) lazy var targets = PageTargetTracker(
        engine: engine,
        pixelsPerPoint: { [unowned self] in self.pixelsPerPoint },
        viewSize: { [unowned self] in self.bounds.size }
    ) { [unowned self] targets in
        self.showTargets(targets)
    }
    // A launch may outline the targets, so that a screenshot shows where the hover effects are.
    private let outlinesTargets = ProcessInfo.processInfo.environment["LADYBIRD_AVP_SHOW_TARGETS"] == "1"

    // The page's zoom as the engine last reported it, and the pinch under way, if any.
    private(set) var zoomLevel = 1.0
    private var pinch: Pinch?
    // A pinch's zoom, from its release until a frame drawn at it is shown; the scaled frame stays up meanwhile.
    private var pendingZoom: PendingZoom?
    private var pinchGeneration = 0
    // The zoom the frame on screen was drawn at.
    private var shownFrameLevel = 1.0

    init(engine: LBEngineView, startURL: String) {
        self.engine = engine
        self.startURL = startURL
        super.init(frame: .zero)
        backgroundColor = .white
        clipsToBounds = true
        // A frame keeps its own size until the page catches up with a resize, so it is pinned to the top left rather
        // than stretched. The anchor is the top left too, so that a pinch's scale is simple to place.
        frameLayer.contentsGravity = .topLeft
        frameLayer.anchorPoint = .zero
        layer.addSublayer(frameLayer)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(didTap(_:))))
        // One hand scrolls; two hands zoom. A pan that took both would scroll while the page zooms.
        let pan = UIPanGestureRecognizer(target: self, action: #selector(didPan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        addGestureRecognizer(pan)
        scrollPan = pan
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(didPinch(_:)))
        pinch.delegate = self
        addGestureRecognizer(pinch)
        if TabDragProbe.isEnabled {
            addInteraction(UIDropInteraction(delegate: TabDragProbe.shared))
        }
        // The keyboard switching to dictation and back, for the headset's log: with the field's text not arriving, it
        // tells whether dictation ran at all while the page had the keyboard.
        NotificationCenter.default.addObserver(self, selector: #selector(inputModeDidChange), name: UITextInputMode.currentInputModeDidChangeNotification, object: nil)
    }

    @objc private func inputModeDidChange() {
        guard isFirstResponder else { return }
        UIScript.log("[ui] text input: the keyboard's input mode is now \(textInputMode?.primaryLanguage ?? "unknown"), page view \(engine.identifier) first responder")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    // Pixels per point. visionOS reports the window's scale through the trait collection; a launch may set another to
    // measure what painting fewer pixels saves.
    var pixelsPerPoint: Double {
        if let override = ProcessInfo.processInfo.environment["LADYBIRD_AVP_SCALE"], let value = Double(override), value > 0 {
            return value
        }
        let scale = traitCollection.displayScale
        return scale > 0 ? scale : 2
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frameLayer.bounds = CGRect(origin: .zero, size: bounds.size)
        frameLayer.position = .zero
        CATransaction.commit()
        let size = bounds.size
        guard size.width >= 1, size.height >= 1 else { return }
        if !hasStarted {
            hasStarted = true
            engine.start(url: startURL, width: size.width, height: size.height, scale: pixelsPerPoint)
            return
        }
        // A window being resized lays out on every step; the page is told once the size settles for a moment.
        pendingResize?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let size = self.bounds.size
            self.engine.resize(width: size.width, height: size.height, scale: self.pixelsPerPoint)
        }
        pendingResize = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
    }

    // A tab moves between windows with this view. Logged a second after it lands, for the headset: whether anything
    // above it is hidden or faded, and whether frames went on reaching it. A page left as the window's glass after a
    // drop once came back only with a tab switch.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        let framesBefore = presentedFrameCount
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, let window = self.window else { return }
            let faded = self.fadedAncestors()
            let scene = window.windowScene?.session.persistentIdentifier.suffix(8) ?? "none"
            UIScript.log("[ui] page view \(self.engine.identifier) in window of scene \(scene) for 1 s: \(self.presentedFrameCount - framesBefore) frames, hidden by \(faded.isEmpty ? "nothing" : faded.joined(separator: ", "))")
            if !faded.isEmpty {
                UIScript.log("[ui] page view \(self.engine.identifier) above it: \(self.ancestry())")
            }
        }
    }

    /// Logs, 150 ms and 1 s after a drop moved the tab, whether it is in front and every view above the page, for the
    /// headset: there (e507f53) a tab dropped on another window's page came in under SwiftUI's opacity wrapper left at
    /// alpha 0, and the page view now hides itself instead (PageView.isShown).
    func watchAfterMove(by target: String, isSelected: @escaping @MainActor () -> Bool) {
        for delay in [0.15, 1.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.window != nil else { return }
                UIScript.log("[ui] page view \(self.engine.identifier) \(Int(delay * 1000)) ms after the drop on \(target): in front \(isSelected()), hidden \(self.isHidden), faded above it: \(self.fadedAncestors().dropFirst(self.isHidden ? 1 : 0).joined(separator: ", ").nonEmpty ?? "nothing"), above it: \(self.ancestry())")
            }
        }
    }

    /// The view and its superviews that are hidden or faded, by type.
    func fadedAncestors() -> [String] {
        var faded: [String] = []
        var ancestor: UIView? = self
        while let current = ancestor {
            if current.isHidden || current.alpha < 0.99 {
                faded.append("\(type(of: current)) hidden \(current.isHidden) alpha \(String(format: "%.3f", current.alpha))")
            }
            ancestor = current.superview
        }
        return faded
    }

    /// Every superview up to the window, with its alpha, whether it is hidden, the interactions on it and its
    /// layer's animations: for the headset log, which views a drop left faded and what is on them.
    func ancestry() -> String {
        var parts: [String] = []
        var ancestor = superview
        while let current = ancestor {
            var part = "\(type(of: current)) alpha \(String(format: "%.2f", current.alpha))"
            if current.isHidden {
                part += " hidden"
            }
            let interactions = current.interactions.map { "\(type(of: $0))" }
            if !interactions.isEmpty {
                part += " [\(interactions.joined(separator: " "))]"
            }
            if let keys = current.layer.animationKeys(), !keys.isEmpty {
                part += " {\(keys.joined(separator: " "))}"
            }
            parts.append(part)
            ancestor = current.superview
        }
        return parts.joined(separator: " < ")
    }

    func show(_ frame: CGImage, scale: Double) {
        shownFrame = frame
        presentedFrameCount += 1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frameLayer.contentsScale = scale
        frameLayer.contents = frame
        // A pinch's scaled frame stays until WebContent has taken the new zoom; frames on their way before that, drawn
        // at the old zoom, do not end it (see endPinch). A pinch under way meanwhile goes on over the new frame.
        if let pendingZoom, pendingZoom.isAcknowledged {
            finishPendingZoom(generation: pendingZoom.generation)
        }
        CATransaction.commit()
        targets.pageDidChange()
    }

    // MARK: Targets

    func pageDidNavigate() {
        targets.discardTargets(isNavigation: true)
        // A history.pushState changes the address and may draw nothing new, so the page is asked again here too.
        targets.pageDidChange()
    }

    // While a pan, its momentum or a pinch moves the page, the views keep their places but light up nothing, since
    // the page under them has moved; one of them may be under the touch, so they are not removed until it is over.
    private func setTargetsLit(_ isLit: Bool) {
        for view in targetViews {
            view.hoverStyle?.isEnabled = isLit
            view.layer.borderWidth = outlinesTargets && isLit ? 2 : 0
        }
    }

    private func showTargets(_ targets: [PageTarget]) {
        // The tracker never hands over more than its cap; a pool that grew for a dense page shrinks back here.
        if targetViews.count > max(targets.count, 32) {
            for view in targetViews[max(targets.count, 32)...] {
                view.removeFromSuperview()
            }
            targetViews.removeLast(targetViews.count - max(targets.count, 32))
        }
        while targetViews.count < targets.count {
            let view = UIView()
            view.backgroundColor = .clear
            if outlinesTargets {
                view.layer.borderColor = UIColor.systemPink.cgColor
                view.layer.borderWidth = 2
            }
            addSubview(view)
            targetViews.append(view)
        }
        for (index, view) in targetViews.enumerated() {
            guard index < targets.count else {
                view.isHidden = true
                continue
            }
            let target = targets[index]
            view.frame = target.frame
            if view.layer.cornerRadius != target.cornerRadius || view.hoverStyle == nil {
                view.layer.cornerRadius = target.cornerRadius
                view.hoverStyle = UIHoverStyle(shape: .rect(cornerRadius: target.cornerRadius))
            }
            view.hoverStyle?.isEnabled = true
            view.layer.borderWidth = outlinesTargets ? 2 : 0
            view.isHidden = false
        }
    }

    var targetViewPoolSize: Int { targetViews.count }

    /// Whether the frame on screen is scaled for a pinch or a zoom still pending.
    var isShowingZoomPreview: Bool { !CATransform3DIsIdentity(frameLayer.transform) }

    /// The target views on screen now, in the order the page listed them.
    var shownTargetFrames: [CGRect] {
        targetViews.filter { !$0.isHidden }.map(\.frame)
    }

    // MARK: Pointer

    // Set from the engine: whether a field in the page has focus.
    var isTextInputActive = false
    // Set from the window's controls: whether a field outside the page (the address field) has the keyboard.
    var isKeyboardTakenElsewhere = false
    // Called when the page takes the keyboard back, so that the address field gives up its focus too.
    var didTakeKeyboard: (() -> Void)?
    /// A tap, a drag or a pinch on the page: what makes its window the one in use, for the memory guard (Tabs.swift).
    var didInteract: (() -> Void)?

    @objc private func didTap(_ recognizer: UITapGestureRecognizer) {
        didInteract?()
        tap(at: recognizer.location(in: self))
    }

    // When the user last tapped the page. The engine reports a field taking focus a little after the click that
    // focused it, so a report that soon after a tap is the user's doing, and may take the keyboard from the address
    // field; one at any other time is the page's.
    private var lastTap = Date.distantPast
    private var lastTapPoint = CGPoint.zero

    /// Where the last tap landed, in the page's CSS pixels, if it was within the last second.
    var recentTapInCSSPixels: CGPoint? {
        guard Date().timeIntervalSince(lastTap) < 1, zoomLevel > 0 else { return nil }
        return CGPoint(x: lastTapPoint.x / zoomLevel, y: lastTapPoint.y / zoomLevel)
    }

    /// A tap where the user looked and pinched: a click there, and the keyboard again if it lands in the focused field.
    func tap(at point: CGPoint) {
        lastTap = Date()
        lastTapPoint = point
        stopMomentum()
        click(at: point)
        // A tap on the field that already has focus changes nothing the engine reports, so the keyboard, dismissed
        // by the user or taken by the address bar meanwhile, is asked for again here.
        if isTextInputActive && isKeyboardTakenElsewhere {
            // The address field has the keyboard: it moves only if this tap landed on the page's focused field.
            confirmTapOnFocusedField?()
        } else if isTextInputActive && !isFirstResponder {
            setKeyboardShown(true)
        }
    }

    // Set by the page view's owner: checks that the field the page has focused is where the last tap landed, and
    // brings the keyboard to the page if it is.
    var confirmTapOnFocusedField: (() -> Void)?

    func click(at point: CGPoint) {
        engine.click(x: point.x, y: point.y)
    }

    @objc private func didPan(_ recognizer: UIPanGestureRecognizer) {
        if recognizer.state == .began {
            didInteract?()
        }
        let location = recognizer.location(in: self)
        switch recognizer.state {
        case .began:
            stopMomentum()
            lastPanTranslation = .zero
            // The target views stay until the touch is over: one of them is where this touch landed.
            targets.isSuspended = true
            setTargetsLit(false)
        case .changed:
            let translation = recognizer.translation(in: self)
            let delta = CGPoint(x: translation.x - lastPanTranslation.x, y: translation.y - lastPanTranslation.y)
            lastPanTranslation = translation
            // The hand that started a scroll may be one of the two that then pinch; the page holds still meanwhile.
            guard pinch == nil else { return }
            // The page moves with the hand, as a touch scroll does: a hand moving up scrolls the page down.
            scroll(by: CGPoint(x: -delta.x, y: -delta.y), at: location, phase: .changed)
        case .ended, .cancelled:
            // As the Qt view sends a touchpad's: when a flick hands the scroll over to momentum, the end of the
            // gesture waits until the momentum runs out.
            let velocity = recognizer.velocity(in: self)
            targets.discardTargets()
            if recognizer.state != .ended || pinch != nil || !startMomentum(velocity: CGPoint(x: -velocity.x, y: -velocity.y), at: location) {
                scroll(by: .zero, at: location, phase: .ended)
                targets.isSuspended = pinch != nil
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

    // Whether the flick was fast enough to keep the page moving; the momentum ends the gesture when it stops.
    @discardableResult
    func startMomentum(velocity: CGPoint, at location: CGPoint) -> Bool {
        stopMomentum()
        guard hypot(velocity.x, velocity.y) > 200 else { return false }
        let momentum = Momentum(velocity: velocity, location: location)
        let link = CADisplayLink(target: self, selector: #selector(stepMomentum(_:)))
        momentum.link = link
        self.momentum = momentum
        link.add(to: .main, forMode: .common)
        return true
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
        guard let momentum else { return }
        momentum.link?.invalidate()
        self.momentum = nil
        scroll(by: .zero, at: momentum.location, phase: .ended)
        targets.isSuspended = pinch != nil
    }

    // MARK: Zoom

    // A two-handed pinch zooms the page with Ladybird's own page zoom, which lays the page out again, so text is drawn
    // sharp at the new size rather than a bitmap stretched. Laying out on every step of a pinch would be too slow on
    // the CPU, so while the hands move the frame shown is scaled about the point between them, and when they let go
    // the zoom snaps to Ladybird's own steps of 10% and the page lays out once.
    private struct Pinch {
        var startLevel: Double
        var focus: CGPoint
        var scale = 1.0
    }

    private struct PendingZoom {
        var level: Double
        var focus: CGPoint
        var generation: Int
        var fallback: DispatchWorkItem
        var isAcknowledged = false
    }

    // Whether the page keeps its viewport from scrolling (overflow hidden or clip on the root or the body), asked
    // as a pinch begins: a pinch then does not scroll it to keep its focus still either.
    private var pageLocksScroll = false

    // MARK: Panorama

    /// Whether the view is a column of a panorama's row, which scrolls sideways (Panorama.swift).
    var isInPanorama = false
    /// The page's own pan, which scrolls the page.
    private weak var scrollPan: UIPanGestureRecognizer?

    /// The row's sideways scroll, if the pan is one: the scroll view's own pan, on a view this page is inside.
    private func isRowPan(_ recognizer: UIGestureRecognizer) -> Bool {
        guard recognizer is UIPanGestureRecognizer, let view = recognizer.view as? UIScrollView else { return false }
        return isDescendant(of: view)
    }

    // In a panorama a pinch drag on the page scrolls the page when it goes mostly up or down, and the row when it goes
    // mostly sideways: the page's pan begins only for the first, and the row's waits for it to fail. Out of panorama
    // the page takes every pan, as before.
    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard isInPanorama, let pan = recognizer as? UIPanGestureRecognizer, pan === scrollPan else {
            return super.gestureRecognizerShouldBegin(recognizer)
        }
        let velocity = pan.velocity(in: self)
        return abs(velocity.y) >= abs(velocity.x)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        isInPanorama && gestureRecognizer === scrollPan && isRowPan(other)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // A page in a panorama never scrolls with the row at once: a drag up the page would drift the row sideways.
        if isInPanorama && isRowPan(other) {
            return false
        }
        return true
    }

    @objc private func didPinch(_ recognizer: UIPinchGestureRecognizer) {
        if recognizer.state == .began {
            didInteract?()
        }
        switch recognizer.state {
        case .began:
            beginPinch(at: recognizer.location(in: self))
        case .changed:
            changePinch(scale: recognizer.scale)
        case .ended:
            endPinch(scale: recognizer.scale)
        case .cancelled, .failed:
            endPinch(scale: 1)
        default:
            break
        }
    }

    func beginPinch(at focus: CGPoint) {
        stopMomentum()
        targets.isSuspended = true
        setTargetsLit(false)
        // A pinch that starts before the last one's frame arrived goes on from that pinch's level.
        pinch = Pinch(startLevel: pendingZoom?.level ?? zoomLevel, focus: focus)
        pageLocksScroll = false
        engine.evaluate(functionBody: Self.scrollLockQuery) { [weak self] answer in
            MainActor.assumeIsolated {
                self?.pageLocksScroll = answer == "locked"
            }
        }
    }

    func changePinch(scale: Double) {
        guard pinch != nil, scale.isFinite, scale > 0 else { return }
        pinch?.scale = scale
        showPreview()
    }

    func endPinch(scale: Double) {
        guard let pinch else { return }
        self.pinch = nil
        targets.discardTargets()
        let level = Self.snappedZoom(pinch.startLevel * (scale.isFinite && scale > 0 ? scale : 1))
        UIScript.log("[ui] pinch: zoom \(pinch.startLevel) to \(level)")
        targets.isSuspended = false
        guard level != pinch.startLevel else {
            // Nothing new to ask for: the preview shows what is pending, if anything, and its fallback still stands.
            showPreview()
            return
        }
        engine.setZoom(level)
        // Ladybird keeps the scroll position in CSS pixels when it zooms, which keeps the top left of the page still;
        // the point between the hands is kept still instead, as a pinch promises. A point p points from the top left
        // is p / zoom CSS pixels into the page, so the viewport moves by the difference between the two zooms. It goes
        // straight to the viewport (0051), right behind the zoom on the same connection: as a wheel event it would
        // reach the page's wheel listeners and could scroll a nested scroller under the point instead. A page that
        // locks its scrolling is not scrolled.
        var focus = pinch.focus
        if pageLocksScroll {
            focus = .zero
        } else {
            let delta = 1 / pinch.startLevel - 1 / level
            engine.scrollViewport(byX: pinch.focus.x * delta, y: pinch.focus.y * delta)
        }

        pendingZoom?.fallback.cancel()
        pinchGeneration += 1
        let generation = pinchGeneration
        // If no frame at the new zoom comes within a second, the scaled one is not left up.
        let fallback = DispatchWorkItem { [weak self] in
            self?.finishPendingZoom(generation: generation)
        }
        pendingZoom = PendingZoom(level: level, focus: focus, generation: generation, fallback: fallback)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: fallback)
        showPreview()
        // A frame says nothing about the zoom it was drawn at (its device pixel ratio is the view's, at every zoom),
        // and update_zoom runs on the Hub before WebContent has even read the new level. What does say it: an answer
        // from WebContent to a script sent after the zoom on the same connection, which it handles in order, so the
        // answer comes after the page has the new zoom and has asked to be drawn again. A frame recorded before
        // that and still with the Compositor can end the preview one frame early: the gap left, which only a zoom
        // carried with each frame would close.
        engine.evaluate(functionBody: "return '';") { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.pendingZoom?.generation == generation else { return }
                self.pendingZoom?.isAcknowledged = true
            }
        }
    }

    /// The frame on screen now shows the pending zoom (or the fallback gave up on one): the preview is measured from it.
    private func finishPendingZoom(generation: Int) {
        guard let pendingZoom, pendingZoom.generation == generation else { return }
        pendingZoom.fallback.cancel()
        self.pendingZoom = nil
        shownFrameLevel = pendingZoom.level
        showPreview()
    }

    /// Scales the frame on screen to what the user should see: the pinch under way, else the zoom still pending, else
    /// nothing. Always measured from the zoom that frame was drawn at, so that a frame at a new zoom arriving
    /// mid-pinch is not scaled twice.
    private func showPreview() {
        if let pinch {
            let level = Self.clampedZoom(pinch.startLevel * pinch.scale)
            setFrameScale(level / shownFrameLevel, about: pinch.focus)
        } else if let pendingZoom {
            setFrameScale(pendingZoom.level / shownFrameLevel, about: pendingZoom.focus)
        } else {
            setFrameScale(1, about: .zero)
        }
    }

    static let scrollLockQuery = """
        const locks = element => element && ['hidden', 'clip'].includes(getComputedStyle(element).overflowY);
        return locks(document.documentElement) || locks(document.body) ? 'locked' : 'free';
        """

    func pageDidChangeZoom(to level: Double) {
        zoomLevel = level
        if pendingZoom == nil && pinch == nil {
            shownFrameLevel = level
        }
        targets.discardTargets()
        targets.pageDidChange()
    }

    private func setFrameScale(_ scale: Double, about focus: CGPoint) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        var transform = CATransform3DMakeTranslation(-focus.x, -focus.y, 0)
        transform = CATransform3DConcat(transform, CATransform3DMakeScale(scale, scale, 1))
        transform = CATransform3DConcat(transform, CATransform3DMakeTranslation(focus.x, focus.y, 0))
        frameLayer.transform = transform
        CATransaction.commit()
    }

    // Ladybird's limits, 30% to 500%.
    static func clampedZoom(_ level: Double) -> Double {
        min(max(level, 0.3), 5)
    }

    // The nearest of Ladybird's own steps of 10%, which its zoom in and zoom out also land on.
    static func snappedZoom(_ level: Double) -> Double {
        clampedZoom((level * 10).rounded() / 10)
    }

    // MARK: Keyboard

    // The system keyboard comes up when this view becomes first responder, which it does while a field in the page
    // has focus.
    func setKeyboardShown(_ shown: Bool) {
        isTextInputActive = shown
        if shown {
            // Still first responder of its own window while the ornament's field has the keyboard: resigning first is
            // what makes becoming first responder again bring the keyboard back here.
            if isKeyboardTakenElsewhere && isFirstResponder {
                resignFirstResponder()
            }
            let became = becomeFirstResponder()
            if became {
                isKeyboardTakenElsewhere = false
                didTakeKeyboard?()
            }
            UIScript.log("[ui] keyboard: page view became first responder: \(became)")
        } else if isFirstResponder {
            resignFirstResponder()
            UIScript.log("[ui] keyboard: page view resigned first responder")
            textInput.logQueries(reason: "the keyboard left the page")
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
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no

    // The page view is a UITextInput (PageTextInput.swift), which dictation needs; typing goes the way it went when the
    // view was UIKeyInput alone (insertText and deleteBackward there).

    /// The focused field's mirror, kept from the engine's reports.
    private(set) lazy var textInput: PageTextInputModel = {
        let model = PageTextInputModel()
        model.willChange = { [weak self] in
            guard let self else { return }
            self.inputDelegate?.selectionWillChange(self)
            self.inputDelegate?.textWillChange(self)
        }
        model.didChange = { [weak self] in
            guard let self else { return }
            self.inputDelegate?.textDidChange(self)
            self.inputDelegate?.selectionDidChange(self)
        }
        return model
    }()

    weak var inputDelegate: UITextInputDelegate?
    var markedTextStyle: [NSAttributedString.Key: Any]?
}

/// Logs what UIKit knows of a drag over a page, which SwiftUI's DropInfo does not tell: whether the session allows a
/// move, whether it is this app's own, and whether it is held to this app. It takes no part in the drop: it answers that
/// it cannot handle the drag, and UIKit then asks the drop targets further up, the window's own (WindowDropDelegate).
/// On the headset a tab's drag onto another window ended as a cancel with no drop; this tells, for the next log,
/// whether that window's scene saw the drag as one it may move. Off unless a launch asks (LADYBIRD_AVP_DRAG_PROBE=1):
/// that UIKit goes on to the targets above a view whose interaction declines is not proven, and if it did not, the page
/// would take no tab at all.
@MainActor
final class TabDragProbe: NSObject, UIDropInteractionDelegate {
    static let shared = TabDragProbe()
    static let isEnabled = ProcessInfo.processInfo.environment["LADYBIRD_AVP_DRAG_PROBE"] == "1"
    private var logged: [ObjectIdentifier] = []

    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
        let key = ObjectIdentifier(session)
        if !logged.contains(key) {
            logged.append(key)
            if logged.count > 32 {
                logged.removeFirst()
            }
            let scene = interaction.view?.window?.windowScene?.session.persistentIdentifier.prefix(8) ?? "none"
            UIScript.log("[ui] drag over a page (scene \(scene)): \(session.items.count) items, tab type \(session.hasItemsConforming(toTypeIdentifiers: [UTType.ladybirdTab.identifier])), allows move \(session.allowsMoveOperation), this app's own \(session.localDragSession != nil), held to this app \(session.isRestrictedToDraggingApplication)")
        }
        return false
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
