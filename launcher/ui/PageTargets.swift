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
    /// The most candidates one run looks at, so that a page of a hundred thousand links costs what a long page does:
    /// on a longer page, those around the viewport and the first and last `edgeCandidates`.
    static let maximumCandidates = 3000
    static let edgeCandidates = 300
    /// How long one run may spend on hit tests (whether a box is under something else), and in all, in the page's
    /// milliseconds; the interpreter runs it on the page's own thread, so a run that takes long stalls the page.
    static let occlusionBudgetMilliseconds = 40
    static let runBudgetMilliseconds = 80

    /// The most bytes an answer may have; 200 boxes take about 8 KB.
    static let maximumAnswerBytes = 32 * 1024

    private let engine: LBEngineView
    private let pixelsPerPoint: () -> Double
    private let viewSize: () -> CGSize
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

    init(engine: LBEngineView, pixelsPerPoint: @escaping () -> Double, viewSize: @escaping () -> CGSize, apply: @escaping ([PageTarget]) -> Void) {
        self.engine = engine
        self.pixelsPerPoint = pixelsPerPoint
        self.viewSize = viewSize
        self.apply = apply
    }

    // After an answer that never came (the page was busy past the engine's timeout) or did not read, the page is not
    // asked again for a while, longer each time, so that runs do not queue up behind a page that is stuck.
    private var backoff: TimeInterval = 0
    private var backoffUntil = Date.distantPast

    /// A new frame was shown: something on the page may have moved. The page is asked once things settle for a
    /// moment, and at least once a second while it never does (an animation), so that a busy page is not asked at
    /// its frame rate; the script runs in the JavaScript interpreter on the page's own thread.
    /// While the page waits for an answer to an alert, a confirm, a prompt or a <select>, its script is paused
    /// inside a nested event loop, and a run then would execute in the middle of it; none is asked for.
    var isPageWaitingForUser = false

    func pageDidChange() {
        guard !isSuspended, !isPageWaitingForUser else { return }
        if Date() < backoffUntil {
            isStale = true
            return
        }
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
    func discardTargets(isNavigation: Bool = false) {
        generation += 1
        // An answer to a run dropped by a navigation may never come, and the next page owes nothing to the last
        // one's backoff. A gesture keeps both: the run in flight still answers, and a page stuck before the gesture
        // is stuck after it.
        if isNavigation {
            isRequestInFlight = false
            backoff = 0
            backoffUntil = .distantPast
        }
        isStale = false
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
        requestCount += 1
        let request = requestCount
        engine.evaluate(functionBody: Self.collector) { [weak self] result in
            // The engine completes on the main thread (LadybirdEngine.h); the Objective-C block type cannot say so.
            MainActor.assumeIsolated {
                self?.finishRefresh(result: result, asked: asked, request: request, completion: completion)
            }
        }
    }

    private var requestCount = 0

    private func finishRefresh(result: String?, asked: Int, request: Int, completion: ((PageTargetReport?) -> Void)?) {
        // The latest run has answered, whatever page it was for.
        if request == requestCount {
            isRequestInFlight = false
        }
        guard asked == generation else {
            completion?(nil)
            if isStale || request == requestCount {
                pageDidChange()
            }
            return
        }
        let report = result.flatMap { decode($0) }
        if report == nil {
            // What the page showed before may have moved since; an answer that cannot be believed lights nothing.
            lastReport = nil
            apply([])
            backoff = min(max(backoff * 2, 2), 60)
            backoffUntil = Date().addingTimeInterval(backoff)
            DispatchQueue.main.asyncAfter(deadline: .now() + backoff + 0.01) { [weak self] in
                // Asked again once the backoff is over, also on a page that has drawn nothing since (a static page
                // whose one answer was lost would otherwise stay unlit).
                self?.pageDidChange()
            }
        } else {
            backoff = 0
            backoffUntil = .distantPast
        }
        if !isSuspended, let report {
            lastReport = report
            apply(report.targets)
            if report.elementCount != lastLoggedCount {
                lastLoggedCount = report.elementCount
                UIScript.log("[targets] \(report.elementCount) elements, \(report.targets.count) boxes, page took \(String(format: "%.1f", report.pageMilliseconds)) ms")
            }
        }
        completion?(report)
        if isStale && report != nil {
            pageDidChange()
        }
    }

    private struct Answer: Decodable {
        var n: Double
        var ms: Double
        var r: [[Double]]
    }

    // The collector runs in the page's realm, where the page can replace anything it calls (JSON.stringify,
    // Math.round, querySelectorAll), so its answer is as trustworthy as the page: every number is checked here, and an
    // answer of the wrong shape is dropped whole rather than partly believed.
    private func decode(_ json: String) -> PageTargetReport? {
        guard json.utf8.count <= Self.maximumAnswerBytes,
              let answer = try? JSONDecoder().decode(Answer.self, from: Data(json.utf8)) else {
            UIScript.log("[targets] dropped an answer that does not read (\(json.utf8.count) bytes)")
            return nil
        }
        let scale = pixelsPerPoint()
        let size = viewSize()
        // A box may hang off the view by this much, as a box cut by the viewport's edge does after rounding.
        let margin = 64.0
        guard scale > 0, size.width > 0, size.height > 0,
              let elementCount = Self.integer(answer.n, in: 0...Self.maximumTargets),
              answer.ms.isFinite, answer.ms >= 0 else {
            UIScript.log("[targets] dropped an answer of the wrong shape")
            return nil
        }
        var targets: [PageTarget] = []
        for box in answer.r.prefix(Self.maximumTargets) {
            guard box.count == 6, box.allSatisfy(\.isFinite) else { return dropped("a box of the wrong shape") }
            let frame = CGRect(x: box[0] / scale, y: box[1] / scale, width: box[2] / scale, height: box[3] / scale)
            guard frame.minX >= -margin, frame.minY >= -margin,
                  frame.width > 0, frame.height > 0,
                  frame.maxX <= size.width + margin, frame.maxY <= size.height + margin,
                  box[4] >= 0,
                  let element = Self.integer(box[5], in: 0...(Self.maximumTargets - 1)) else {
                return dropped("a box outside the view")
            }
            // A link's text has no corners of its own; the highlight still reads better rounded a little.
            let radius = min(max(box[4] / scale, 6), frame.height / 2, frame.width / 2)
            targets.append(PageTarget(frame: frame, cornerRadius: radius, element: element))
        }
        return PageTargetReport(targets: targets, elementCount: elementCount, pageMilliseconds: min(answer.ms, 1e6))
    }

    private func dropped(_ reason: String) -> PageTargetReport? {
        UIScript.log("[targets] dropped an answer with \(reason)")
        return nil
    }

    /// A whole number in the range, or nil: never a trap on a forged 1e300 or NaN.
    static func integer(_ value: Double, in range: ClosedRange<Int>) -> Int? {
        guard let integer = Int(exactly: value.rounded()), range.contains(integer) else { return nil }
        return integer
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
        const list = document.querySelectorAll(selector);
        const count = list.length;
        // Which candidates to look at. A page with few: all of them. A long one: those around the viewport, found by a
        // binary search over document order by where their boxes are, which on a long page (an article, a thread of
        // comments) follows the page down; then the first and last few hundred, where headers, navigation, fixed bars
        // and banners usually are.
        const order = [];
        if (count <= \(maximumCandidates)) {
            for (let i = 0; i < count; i++) order.push(i);
        } else {
            const edge = \(edgeCandidates);
            const bottomNear = index => {
                for (let i = index; i < Math.min(index + 16, count); i++) {
                    const box = list[i].getBoundingClientRect();
                    if (box.width || box.height) return box.bottom;
                }
                return null;
            };
            let low = edge, high = count - edge;
            while (low < high) {
                const middle = (low + high) >> 1;
                const bottom = bottomNear(middle);
                if (bottom === null || bottom > 0) high = middle; else low = middle + 1;
            }
            const taken = new Set();
            const take = (from, to) => {
                for (let i = Math.max(from, 0); i < Math.min(to, count); i++)
                    if (!taken.has(i)) { taken.add(i); order.push(i); }
            };
            take(low - 100, low - 100 + \(maximumCandidates) - 2 * edge);
            take(0, edge);
            take(count - edge, count);
        }
        const boxes = [];
        let elements = 0;
        for (const index of order) {
            const element = list[index];
            if (boxes.length >= \(maximumTargets)) break;
            if (performance.now() - started > \(runBudgetMilliseconds)) break;
            if (element.disabled) continue;
            let radius = -1, found = false;
            for (const rect of element.getClientRects()) {
                if (rect.width < 4 || rect.height < 4) continue;
                if (rect.right <= 0 || rect.bottom <= 0 || rect.left >= width || rect.top >= height) continue;
                const left = Math.max(rect.left, 0), top = Math.max(rect.top, 0);
                const right = Math.min(rect.right, width), bottom = Math.min(rect.bottom, height);
                // A hit test costs in proportion to the page; past the budget the boxes are kept unchecked.
                if (performance.now() - started < \(occlusionBudgetMilliseconds)) {
                    const hit = document.elementFromPoint((left + right) / 2, (top + bottom) / 2);
                    if (!hit || (hit !== element && !element.contains(hit))) continue;
                }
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
