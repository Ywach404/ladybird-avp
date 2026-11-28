// ladybird-avp: where the page's links and controls are, so that they can light up when looked at.
//
// visionOS tells no app where its user looks; only the system's own hover effects see the gaze, and only on views. So
// the page view keeps a transparent view over each interactive element on screen and gives it a hover effect, and this
// type keeps those places current. It asks the page itself, through the engine's console evaluation, which needs no
// change to Ladybird: LibWeb has no message that reports element rects to the UI, and adding one would be a patch to
// four of its IPC files for what one script already answers.

import CoreGraphics
import Foundation

/// One box of an interactive element, in points of the page view. A link that wraps over two lines is two boxes of
/// the same element.
struct PageTarget: Equatable {
    var frame: CGRect
    var cornerRadius: CGFloat
    /// The element's place among the targets found, shared by its boxes.
    var element: Int
}

/// What one look at the page found.
struct PageTargetReport {
    var targets: [PageTarget]
    /// Interactive elements with at least one box on screen.
    var elementCount: Int
    /// How long the page took to answer, in its own milliseconds.
    var pageMilliseconds: Double
}

@MainActor
final class PageTargetTracker {
    /// The most boxes kept: enough for a dense page of links, few enough that the views stay cheap.
    static let maximumTargets = 200

    private let engine: LBEngine
    private let pixelsPerPoint: () -> Double
    private let apply: ([PageTarget]) -> Void

    private var isRequestInFlight = false
    private var isStale = false
    private var generation = 0
    private var trailingWork: DispatchWorkItem?
    private var firstUnansweredChange: Date?
    private var lastLoggedCount = -1

    /// While a gesture moves the page, the boxes would trail it, so none are asked for.
    var isSuspended = false {
        didSet {
            if !isSuspended && oldValue {
                pageDidChange()
            }
        }
    }

    private(set) var lastReport: PageTargetReport?

    init(engine: LBEngine, pixelsPerPoint: @escaping () -> Double, apply: @escaping ([PageTarget]) -> Void) {
        self.engine = engine
        self.pixelsPerPoint = pixelsPerPoint
        self.apply = apply
    }

    /// A new frame was shown: something on the page may have moved. The page is asked once things settle for a
    /// moment, and at least once a second while it never does (an animation), so that a busy page is not asked at
    /// its frame rate; the script runs in the JavaScript interpreter on the page's own thread.
    func pageDidChange() {
        guard !isSuspended else { return }
        let now = Date()
        if firstUnansweredChange == nil {
            firstUnansweredChange = now
        }
        trailingWork?.cancel()
        let waitedLongEnough = now.timeIntervalSince(firstUnansweredChange ?? now) > 1
        let work = DispatchWorkItem { [weak self] in self?.refresh() }
        trailingWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (waitedLongEnough ? 0 : 0.15), execute: work)
    }

    /// The page is gone (a navigation) or about to move (a gesture): its boxes go at once, and any answer still on
    /// its way is for the old page.
    func discardTargets() {
        generation += 1
        trailingWork?.cancel()
        firstUnansweredChange = nil
        lastReport = nil
        apply([])
    }

    /// Asks the page now, and hands back what it found.
    func refresh(completion: ((PageTargetReport?) -> Void)? = nil) {
        if isRequestInFlight && completion == nil {
            isStale = true
            return
        }
        isRequestInFlight = true
        isStale = false
        firstUnansweredChange = nil
        let asked = generation
        engine.evaluate(functionBody: Self.collector) { [weak self] result in
            // The engine completes on the main thread (LadybirdEngine.h); the Objective-C block type cannot say so.
            MainActor.assumeIsolated {
                self?.finishRefresh(result: result, asked: asked, completion: completion)
            }
        }
    }

    private func finishRefresh(result: String?, asked: Int, completion: ((PageTargetReport?) -> Void)?) {
        isRequestInFlight = false
        let report = result.flatMap { decode($0) }
        if asked == generation && !isSuspended, let report {
            lastReport = report
            apply(report.targets)
            if report.elementCount != lastLoggedCount {
                lastLoggedCount = report.elementCount
                UIScript.log("[targets] \(report.elementCount) elements, \(report.targets.count) boxes, page took \(String(format: "%.1f", report.pageMilliseconds)) ms")
            }
        }
        completion?(asked == generation ? report : nil)
        if isStale {
            pageDidChange()
        }
    }

    private struct Answer: Decodable {
        var n: Int
        var ms: Double
        var r: [[Double]]
    }

    private func decode(_ json: String) -> PageTargetReport? {
        guard let answer = try? JSONDecoder().decode(Answer.self, from: Data(json.utf8)) else {
            UIScript.log("[targets] unreadable answer: \(json.prefix(200))")
            return nil
        }
        let scale = pixelsPerPoint()
        let targets = answer.r.compactMap { box -> PageTarget? in
            guard box.count == 6 else { return nil }
            let frame = CGRect(x: box[0] / scale, y: box[1] / scale, width: box[2] / scale, height: box[3] / scale)
            // A link's text has no corners of its own; the highlight still reads better rounded a little.
            let radius = max(box[4] / scale, 6)
            return PageTarget(frame: frame, cornerRadius: min(radius, frame.height / 2), element: Int(box[5]))
        }
        return PageTargetReport(targets: targets, elementCount: answer.n, pageMilliseconds: answer.ms)
    }

    // The collector, as a function body. It names elements a user acts on (links, controls, things given a click
    // handler attribute or an interactive role, focusable elements), keeps each box that is on screen, at least 4 CSS
    // pixels on a side and the topmost thing at its centre (so that a link under a cookie banner does not light up),
    // and answers in device pixels: client rects times the device pixel ratio, which already carries the page zoom.
    // Listeners added with addEventListener cannot be seen from a script, so an element that is clickable only through
    // one is missed unless it has a role or is focusable, as an accessible one is.
    static let collector = """
        const started = performance.now();
        const selector = 'a[href], area[href], button, input:not([type=hidden]), select, textarea, summary, label[for], [onclick], [role=button], [role=link], [role=checkbox], [role=radio], [role=tab], [role=menuitem], [role=switch], [role=option], [contenteditable=""], [contenteditable=true], [tabindex]:not([tabindex="-1"])';
        const ratio = window.devicePixelRatio;
        const viewport = window.visualViewport;
        const offsetX = viewport ? viewport.offsetLeft : 0, offsetY = viewport ? viewport.offsetTop : 0;
        const zoom = viewport ? viewport.scale : 1;
        const width = window.innerWidth, height = window.innerHeight;
        const boxes = [];
        let elements = 0;
        for (const element of document.querySelectorAll(selector)) {
            if (boxes.length >= \(maximumTargets)) break;
            if (element.disabled) continue;
            let radius = -1, found = false;
            for (const rect of element.getClientRects()) {
                if (rect.width < 4 || rect.height < 4) continue;
                if (rect.right <= 0 || rect.bottom <= 0 || rect.left >= width || rect.top >= height) continue;
                const left = Math.max(rect.left, 0), top = Math.max(rect.top, 0);
                const right = Math.min(rect.right, width), bottom = Math.min(rect.bottom, height);
                const hit = document.elementFromPoint((left + right) / 2, (top + bottom) / 2);
                if (!hit || (hit !== element && !element.contains(hit))) continue;
                if (radius < 0) radius = element.localName === 'a' ? 0 : (parseFloat(getComputedStyle(element).borderTopLeftRadius) || 0);
                const scale = ratio * zoom;
                boxes.push([Math.round((left - offsetX) * scale), Math.round((top - offsetY) * scale), Math.round((right - left) * scale), Math.round((bottom - top) * scale), Math.round(radius * scale), elements]);
                found = true;
                if (boxes.length >= \(maximumTargets)) break;
            }
            if (found) elements++;
        }
        return JSON.stringify({ n: elements, ms: performance.now() - started, r: boxes });
        """
}
