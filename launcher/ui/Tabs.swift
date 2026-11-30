// ladybird-avp: windows, the tabs each one holds, and the memory guard over every tab.
//
// A window holds several tabs, one of which it shows; every tab has a view of its own in the engine, and so a WebContent
// thread of its own, all in the app's one process. A tab can move to a window of its own with its page view and its
// WebContent, so nothing reloads. The process has one memory limit, so a tab in the background can be unloaded: its
// WebContent ends, the tab keeps its last frame and its address, and the page loads again when the tab is used.

import CoreTransferable
import Foundation
import Observation
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// A tab being dragged out of its window's tab bar (declared in the app's Info.plist, scripts/build-app.sh).
    static let ladybirdTab = UTType(exportedAs: "local.port.ladybird.tab")
}

/// What a window is opened with, and what SwiftUI keeps to reopen it: an identity, the page an opener asked for, or a
/// tab that moves into it from another window. The tabs a window holds later are kept apart (TabWindowModel.save).
struct WindowID: Codable, Hashable, Transferable {
    var id = UUID()
    var url: String?
    var movingTab: UUID?

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .ladybirdTab)
    }
}

/// A column of a panorama the row is asked to scroll to.
struct PanoramaScrollRequest: Equatable {
    var index: Int
    var isAnimated: Bool
    var serial: Int
    /// An offset of the row to scroll to instead of the column's, for a scripted check at any position.
    var offset: CGFloat?
}

/// One window: its tabs, in the order the tab bar shows them, and the one it shows.
@MainActor
@Observable
final class TabWindowModel {
    let id: UUID
    private(set) var tabs: [Browser] = []
    private(set) var selected: Browser?
    /// Whether a tab of another window is held over this one, which lights it (WindowDropDelegate).
    var isTabDropTargeted = false
    /// The ornament's size, and each tab's frame in it, for the side a tab let go of in space opens on (WindowPlacements).
    static let ornamentSpace = "ornament"
    @ObservationIgnored var ornamentSize: CGSize = .zero
    @ObservationIgnored var tabFrames: [UUID: CGRect] = [:]

    // What the window's environment does, set by the window.
    @ObservationIgnored var openWindow: (WindowID) -> Void = { _ in }
    @ObservationIgnored var dismiss: () -> Void = {}

    init(id: UUID) {
        self.id = id
    }

    @discardableResult
    func addTab(url: String, select: Bool, after: Browser? = nil) -> Browser {
        let browser = Browser(initialURL: url)
        insert(browser, select: select, after: after)
        UIScript.log("[ui] window \(Tabs.shared.index(of: self)): tab \(browser.engine.identifier) added (\(tabs.count) in the window)")
        return browser
    }

    /// Takes in a tab, new or from another window, after the given one (or at the end).
    func insert(_ browser: Browser, select: Bool, after: Browser? = nil) {
        let index = after.flatMap { after in tabs.firstIndex(where: { $0 === after }) }.map { $0 + 1 }
        insert(browser, select: select, at: index ?? tabs.count)
    }

    /// Takes in a tab at a position of the tab bar (clamped to it).
    func insert(_ browser: Browser, select: Bool, at index: Int) {
        browser.window = self
        tabs.insert(browser, at: min(max(index, 0), tabs.count))
        if select || selected == nil {
            self.select(browser)
        } else if isPanorama {
            updateLiveColumns()
        } else {
            browser.setShown(false)
        }
        save()
    }

    func select(_ browser: Browser) {
        guard tabs.contains(where: { $0 === browser }) else { return }
        let previous = selected
        selected = browser
        if isPanorama {
            // In panorama every live column is shown, the tab in front among them: it is scrolled to, which makes it
            // live, and nothing else is hidden by the switch.
            scrollPanorama(to: browser, isAnimated: true)
            browser.userDidInteract()
            save()
            return
        }
        if previous !== browser {
            previous?.setShown(false)
        }
        browser.setShown(true)
        save()
    }

    /// Whether the tab's page is on screen: the tab in front, or in panorama, a live column.
    func isShowing(_ browser: Browser) -> Bool {
        isPanorama ? liveColumns.contains(browser.id) : browser === selected
    }

    // MARK: Panorama

    /// Whether the window shows every tab side by side (Panorama.swift) rather than the one in front.
    private(set) var isPanorama = false
    /// The tabs whose columns are live in panorama: those on screen and one either side. The rest are hidden.
    private(set) var liveColumns: Set<UUID> = []
    /// A column the row is asked to scroll to; a new value each time, so the same column can be asked for again.
    private(set) var panoramaScrollRequest: PanoramaScrollRequest?
    /// Where the row is scrolled to and how wide it is, as the row last reported.
    @ObservationIgnored private var panoramaScroll = PanoramaScroll(offset: 0, viewportWidth: 0)
    /// The window's size before panorama widened it, to go back to.
    @ObservationIgnored private(set) var sizeBeforePanorama: CGSize?
    @ObservationIgnored private var panoramaRequests = 0
    /// How wide the columns are: the app's choice, the same in every window and kept across launches.
    var panoramaColumnWidth: PanoramaColumnWidth { PanoramaSettings.shared.columnWidth }
    /// Whether the row bends round the viewer: the app's choice, the same in every window and kept across launches.
    var isPanoramaCurved: Bool { PanoramaSettings.shared.isCurved }
    var panoramaLayout: PanoramaLayout { .row(width: panoramaColumnWidth, isCurved: isPanoramaCurved) }
    /// Whether the row's scroll indicator shows: while the row moves, and for a moment after it stops.
    private(set) var isPanoramaIndicatorShown = false
    @ObservationIgnored private var panoramaIndicatorHide: Task<Void, Never>?
    /// How long the indicator stays after the row last moved, as the system's own indicators linger.
    static let panoramaIndicatorLinger: Duration = .milliseconds(1500)

    func togglePanorama() {
        if isPanorama {
            leavePanorama(showing: selected)
        } else {
            enterPanorama()
        }
    }

    /// Shows every tab side by side, in a window widened for them: the same page views, so nothing reloads.
    func enterPanorama() {
        guard !isPanorama, !tabs.isEmpty else { return }
        let scene = PanoramaWindow.scene(of: self)
        let size = scene.map(PanoramaWindow.size(of:))
        sizeBeforePanorama = size
        isPanorama = true
        // Until the row reports where it is, the columns live are those about the tab in front, in the window as wide as
        // it will be asked to be.
        let width = panoramaLayout.windowWidth(columns: tabs.count)
        panoramaScroll = PanoramaScroll(offset: 0, viewportWidth: width)
        if let selected {
            scrollPanorama(to: selected, isAnimated: false)
        } else {
            updateLiveColumns()
        }
        UIScript.log("[ui] window \(Tabs.shared.index(of: self)): panorama on, \(tabs.count) tabs, \(panoramaColumnWidth.rawValue) columns, \(isPanoramaCurved ? "curved" : "flat")")
        if let scene, let size {
            PanoramaWindow.request(panoramaLayout.windowSize(columns: tabs.count, from: size), of: scene, for: "panorama")
        }
    }

    /// Narrow columns or wide ones, for this window now and for every panorama after. A window in panorama asks for
    /// the size the new width wants and keeps the tab in front in the middle.
    func setPanoramaColumnWidth(_ width: PanoramaColumnWidth) {
        guard width != panoramaColumnWidth else { return }
        PanoramaSettings.shared.setColumnWidth(width)
        UIScript.log("[ui] window \(Tabs.shared.index(of: self)): panorama columns \(width.rawValue)")
        guard isPanorama else { return }
        if let selected {
            scrollPanorama(to: selected, isAnimated: false)
        } else {
            updateLiveColumns()
        }
        if let before = sizeBeforePanorama, let scene = PanoramaWindow.scene(of: self) {
            PanoramaWindow.request(panoramaLayout.windowSize(columns: tabs.count, from: before), of: scene, for: "panorama \(width.rawValue) columns")
        }
    }

    /// A curved row or a flat one, for every window now and every panorama after. A curved row shows a little more of
    /// itself in the same window, so every window in panorama works out its live columns again.
    func setPanoramaCurved(_ isCurved: Bool) {
        guard isCurved != isPanoramaCurved else { return }
        PanoramaSettings.shared.setCurved(isCurved)
        UIScript.log("[ui] window \(Tabs.shared.index(of: self)): panorama \(isCurved ? "curved" : "flat")")
        for window in Tabs.shared.windows where window.isPanorama {
            window.updateLiveColumns()
        }
    }

    /// The row moved, or was asked to: its indicator shows, and goes once the row has been still for a moment.
    func panoramaDidMove() {
        panoramaIndicatorHide?.cancel()
        if !isPanoramaIndicatorShown {
            isPanoramaIndicatorShown = true
            UIScript.log("[ui] panorama indicator shown")
        }
        guard !isPanoramaScrolling else { return }
        panoramaIndicatorHide = Task { [weak self] in
            try? await Task.sleep(for: Self.panoramaIndicatorLinger)
            guard !Task.isCancelled, let self, self.isPanoramaIndicatorShown, !self.isPanoramaScrolling, !self.isPanoramaIndicatorHeld else { return }
            self.isPanoramaIndicatorShown = false
            UIScript.log("[ui] panorama indicator hidden")
        }
    }

    /// Keeps the indicator up after the row is still, for a scripted screenshot of it.
    @ObservationIgnored var isPanoramaIndicatorHeld = false

    /// Whether a hand holds the row, or it is still gliding: the indicator stays for as long, however slowly it moves.
    @ObservationIgnored private var isPanoramaScrolling = false

    func panoramaScrollPhaseChanged(isScrolling: Bool) {
        isPanoramaScrolling = isScrolling
        panoramaDidMove()
    }

    /// Back to the one tab in front (the given one, if it is still here), in the window at the size it had before.
    func leavePanorama(showing browser: Browser?) {
        guard isPanorama else { return }
        isPanorama = false
        liveColumns = []
        panoramaScrollRequest = nil
        panoramaIndicatorHide?.cancel()
        isPanoramaIndicatorShown = false
        if let browser, tabs.contains(where: { $0 === browser }) {
            selected = browser
        }
        for tab in tabs where tab !== selected {
            tab.setShown(false)
        }
        selected?.setShown(true)
        save()
        UIScript.log("[ui] window \(Tabs.shared.index(of: self)): panorama off, tab \(selected?.engine.identifier ?? -1) in front")
        if let size = sizeBeforePanorama, let scene = PanoramaWindow.scene(of: self) {
            PanoramaWindow.request(size, of: scene, for: "panorama ended")
        }
        sizeBeforePanorama = nil
    }

    /// A tap, a drag or a pinch on a column's page: that tab is the one in use, so the toolbar, the page's dialogs and
    /// the keyboard are its own, and the row stays where it is. A page in a column that is not the tab in front would
    /// otherwise open an alert or a select that nothing shows, and wait for it.
    func pageWasUsed(_ browser: Browser) {
        guard isPanorama, selected !== browser, tabs.contains(where: { $0 === browser }) else { return }
        selected = browser
        UIScript.log("[ui] window \(Tabs.shared.index(of: self)): panorama column of tab \(browser.engine.identifier) used; it is in front")
        save()
    }

    /// Asks the row to bring the tab's column to the middle, and makes the columns about it live now rather than when
    /// the row reports its scroll.
    func scrollPanorama(to browser: Browser, isAnimated: Bool) {
        guard isPanorama, let index = tabs.firstIndex(where: { $0 === browser }) else { return }
        panoramaRequests += 1
        panoramaScrollRequest = PanoramaScrollRequest(index: index, isAnimated: isAnimated, serial: panoramaRequests)
        let width = panoramaScroll.viewportWidth
        panoramaScroll.offset = panoramaLayout.offset(centering: index, viewportWidth: width, count: tabs.count)
        updateLiveColumns()
    }

    /// Asks the row to scroll to an offset (kept within the row), for a scripted check at a position no column centres.
    func scrollPanorama(toOffset offset: CGFloat) {
        guard isPanorama, offset.isFinite else { return }
        panoramaRequests += 1
        panoramaScrollRequest = PanoramaScrollRequest(index: 0, isAnimated: false, serial: panoramaRequests, offset: offset)
    }

    /// The row scrolled, or its window changed width.
    func panoramaDidScroll(to offset: CGFloat, viewportWidth: CGFloat) {
        guard isPanorama else { return }
        panoramaScroll = PanoramaScroll(offset: offset, viewportWidth: viewportWidth)
        updateLiveColumns()
    }

    /// The columns on screen now, as the row last reported, by index.
    var visiblePanoramaColumns: Range<Int> {
        panoramaLayout.visibleColumns(offset: panoramaScroll.offset, viewportWidth: panoramaScroll.viewportWidth, count: tabs.count)
    }

    /// Where the row is scrolled to and how wide it is, as the row last reported.
    var panoramaScrollState: PanoramaScroll { panoramaScroll }

    /// Makes live the columns on screen and one either side, and hides the rest. A tab the memory guard unloaded comes
    /// back as its column becomes live, not for as long as it is on screen, so the guard and the row cannot take turns
    /// with it.
    private func updateLiveColumns() {
        guard isPanorama else { return }
        let range = panoramaLayout.liveColumns(offset: panoramaScroll.offset, viewportWidth: panoramaScroll.viewportWidth, count: tabs.count)
        let live = Set(range.map { tabs[$0].id })
        guard live != liveColumns else { return }
        liveColumns = live
        UIScript.log("[ui] window \(Tabs.shared.index(of: self)): panorama columns \(range.lowerBound)..<\(range.upperBound) live of \(tabs.count)")
        for tab in tabs where tab.isShownToPage != live.contains(tab.id) {
            tab.setShown(live.contains(tab.id))
        }
    }

    /// Takes the tab out of this window without ending it, for another window to take in. The window closes if it was
    /// the last tab.
    func detach(_ browser: Browser) {
        guard let index = tabs.firstIndex(where: { $0 === browser }) else { return }
        tabs.remove(at: index)
        if browser.window === self {
            browser.window = nil
        }
        if selected === browser {
            selected = nil
            if !tabs.isEmpty {
                select(tabs[min(index, tabs.count - 1)])
            }
        }
        if isPanorama {
            liveColumns.remove(browser.id)
            updateLiveColumns()
        }
        save()
        if tabs.isEmpty {
            Tabs.shared.closeWhenDragAllows(self)
        }
    }

    /// Moves one of the window's tabs so that it ends up at the given index of the tab bar (clamped). The tab in front
    /// stays in front.
    func move(_ browser: Browser, to index: Int) {
        guard let from = tabs.firstIndex(where: { $0 === browser }) else { return }
        let to = min(max(index, 0), tabs.count - 1)
        guard from != to else { return }
        tabs.remove(at: from)
        tabs.insert(browser, at: to)
        UIScript.log("[ui] window \(Tabs.shared.index(of: self)): tab \(browser.engine.identifier) moved from \(from) to \(to)")
        updateLiveColumns()
        save()
    }

    /// What a tab dropped on the tab bar does: it goes in at the gap before the given position, counted in the bar as
    /// it is before the drop. A tab of this window moves there; a tab of another window leaves that one (which closes
    /// if it was its last) and comes in at that gap, in front, with its view and WebContent, so nothing reloads.
    func place(_ browser: Browser, at position: Int) {
        // A drop on the tab bar's own targets may end the drag without the window's target hearing that it left.
        isTabDropTargeted = false
        if let from = tabs.firstIndex(where: { $0 === browser }) {
            move(browser, to: position > from ? position - 1 : position)
            return
        }
        browser.window?.detach(browser)
        insert(browser, select: true, at: position)
        UIScript.log("[ui] window \(Tabs.shared.index(of: self)): tab \(browser.engine.identifier) dropped in at \(min(position, tabs.count - 1))")
    }

    /// Closes the tab: its view and WebContent end. Closing the last tab closes the window.
    func close(_ browser: Browser) {
        guard tabs.contains(where: { $0 === browser }) else { return }
        UIScript.log("[ui] window \(Tabs.shared.index(of: self)): tab \(browser.engine.identifier) closed")
        detach(browser)
        browser.close()
    }

    /// Moves the tab to a window of its own, with its view and WebContent: nothing reloads.
    func moveToNewWindow(_ browser: Browser) {
        guard tabs.count > 1 else { return }
        Tabs.shared.beginMove(browser)
        detach(browser)
        openWindow(WindowID(movingTab: browser.id))
    }

    /// The window is closing: every tab in it ends.
    func closeAll() {
        let closing = tabs
        tabs.removeAll()
        selected = nil
        for browser in closing {
            browser.close()
        }
        Tabs.forgetSaved(windowID: id)
    }

    // MARK: Across launches

    /// Keeps the window's tabs and its selected one, so that the window reopens with them.
    func save() {
        guard !tabs.isEmpty else { return }
        let urls = tabs.map { $0.url.isEmpty ? $0.initialURL : $0.url }
        let selectedIndex = tabs.firstIndex(where: { $0 === selected }) ?? 0
        Tabs.save(windowID: id, urls: urls, selected: selectedIndex)
    }
}

@MainActor
@Observable
final class Tabs {
    static let shared = Tabs()

    /// Every open window, in the order it opened.
    private(set) var windows: [TabWindowModel] = []

    /// Every tab of every window, window by window, in tab bar order.
    var browsers: [Browser] { windows.flatMap(\.tabs) }

    /// Tabs on their way to a window of their own, by identity.
    @ObservationIgnored private var moving: [UUID: Browser] = [:]

    /// Windows opened by this launch that have not shown up yet, so that a scripted launch can tell them from windows
    /// the system restored from an earlier run.
    @ObservationIgnored private var expectedWindows = 0

    func index(of window: TabWindowModel) -> Int {
        windows.firstIndex(where: { $0 === window }) ?? -1
    }

    func willOpenWindow() {
        expectedWindows += 1
    }

    /// Whether this launch opened a window that has not shown up yet.
    var isExpectingWindow: Bool { expectedWindows > 0 }

    func beginMove(_ browser: Browser) {
        moving[browser.id] = browser
        willOpenWindow()
    }

    // MARK: Dragging a tab
    //
    // The app keeps the drag in its own state: which tab, which session, which windows it is over. The tab is in this
    // process, so a drop never waits on the drag's item; the item only says that a drag is one of this app's tabs, and
    // which, for a drop that finds no tab registered (resolveDroppedTab). On the headset a drag of a window's only tab
    // onto another window lit that window and then ended as a cancel, with no drop reaching its target, and later drags
    // of the tab came with no drag item made for them (no "drag started"), so the tab, cleared by the drag before, was
    // nil and every target turned them down while still lighting up. Hence: a session under way names its tab itself
    // (dragSession), every target logs what it hears, a drag that ends as a cancel over another window that heard it a
    // moment before moves there (dragDidEnd), and the end of any drag puts out every highlight.

    /// Where the drag under way last was, in the dragged tab's own space (onDragSessionUpdated, visionOS 27).
    @ObservationIgnored var dragLocation: CGPoint?
    /// The first place a session was heard at, how many places it reported, and which session they are of: if the
    /// session reports its place only once, the last place is where the tab was picked up, which says nothing of where
    /// it was let go.
    @ObservationIgnored private var firstDragLocation: CGPoint?
    @ObservationIgnored private(set) var dragLocationCount = 0
    @ObservationIgnored private var locationSession: AnyHashable?

    func noteDragLocation(_ location: CGPoint, session: AnyHashable) {
        if locationSession != session {
            locationSession = session
            firstDragLocation = location
            dragLocationCount = 0
            UIScript.log(String(format: "[ui] drag session \(number(of: session)) first heard at %.0f,%.0f of the tab", location.x, location.y))
        }
        dragLocationCount += 1
        dragLocation = location
    }
    /// The side the last window opened for a tab let go of in space was asked for, for a scripted check.
    @ObservationIgnored private(set) var lastRequestedSide: WindowSide?

    /// The tab of the drag in progress. Weak, and only ever compared with a tab that is still open, so a drag that was
    /// let go of keeps nothing alive.
    @ObservationIgnored weak var draggedTab: Browser?

    /// What a session update says, as far as the tabs care.
    enum DragSessionEvent {
        case underWay
        case ended(isMove: Bool)
        case other
    }

    /// The session under way (onDragSessionUpdated's identity, visionOS 27), and a short number for each, for the log.
    @ObservationIgnored private var liveSession: AnyHashable?
    @ObservationIgnored private var sessionNumbers: [AnyHashable: Int] = [:]
    @ObservationIgnored private var loggedPhases: [AnyHashable: String] = [:]
    /// Sessions a drop took, whose later updates change nothing.
    @ObservationIgnored private var takenSessions: Set<AnyHashable> = []

    /// The drop targets the drag is over, by name, with the window each is on and when it last heard the drag.
    private struct Hover {
        weak var window: TabWindowModel?
        var heardAt: Date
    }
    @ObservationIgnored private var hovers: [String: Hover] = [:]

    /// How recently a window's target must have heard a drag that then ended as a cancel for the tab to go there.
    static let hoverFreshness: TimeInterval = 0.75

    /// A window left with no tab by a drop during a drag, which closes when the drag's session ends, so that the drag's
    /// source does not go away under a drop still being made; the session's end is the earliest moment that is so, and
    /// nothing is left for the window to do after it. Each carries a number, so that the grace timer of one drop closes
    /// only the windows that drop left empty.
    private struct EmptiedWindow {
        weak var window: TabWindowModel?
        let emptiedAt: ContinuousClock.Instant
        let number: Int
    }
    @ObservationIgnored private var windowsToClose: [EmptiedWindow] = []
    @ObservationIgnored private var emptiedCount = 0

    /// How long a window left empty under a drag waits for the session's end before it closes anyway: the end of a drag
    /// whose tab a drop placed only after the drop's settling (deferDrop) may not be heard at all.
    static let closeGrace: Duration = .milliseconds(800)

    /// When the last drop was taken, for the timings in the log (session's end, tab placed, window dismissed and gone).
    @ObservationIgnored private var dropAt: ContinuousClock.Instant?
    /// From left empty to asked to close, for the last window that closed under a drag (a scripted check); nil while
    /// one waits.
    @ObservationIgnored private(set) var lastCloseWait: Duration?

    /// " (N ms after the drop)", or nothing when no drop is known.
    func afterDrop() -> String {
        guard let dropAt else { return "" }
        return String(format: " (%.0f ms after the drop)", (ContinuousClock.now - dropAt) / .milliseconds(1))
    }

    /// What a tab dragged out of the tab bar hands the system: the tab's identity under the tab type, visible to this
    /// process only, for a tab bar or a window of this app to drop it on (TabBar, WindowDropDelegate), and nothing else.
    /// It carried an NSUserActivity as well, so that visionOS would open a window for it let go of in space; on the
    /// headset that turned the whole drag into the system's window sized preview, and no other window took the drop.
    func dragItem(for browser: Browser) -> NSItemProvider {
        draggedTab = browser
        UIScript.log("[ui] drag started: tab \(browser.engine.identifier)")
        let provider = NSItemProvider()
        let data = (try? JSONEncoder().encode(WindowID(movingTab: browser.id))) ?? Data()
        let identifier = browser.engine.identifier
        // The system may ask for the data on any queue: the handler touches nothing of the main actor's but the log,
        // which it reaches through a task.
        provider.registerDataRepresentation(forTypeIdentifier: UTType.ladybirdTab.identifier, visibility: .ownProcess) { @Sendable completion in
            Task { @MainActor in
                UIScript.log("[ui] drag item of tab \(identifier): its data asked for")
            }
            completion(data, nil)
            return nil
        }
        return provider
    }

    private func number(of session: AnyHashable) -> Int {
        if let number = sessionNumbers[session] {
            return number
        }
        let number = sessionNumbers.count + 1
        sessionNumbers[session] = number
        return number
    }

    /// A phase of a drag session of the tab's view (TabDragEnd). Under way, the session is the drag in progress and its
    /// tab the dragged one, whether or not a drag item was made for it; ended, it ends the drag (dragDidEnd), unless a
    /// drop took it already or it is not the session under way.
    func dragSession(_ session: AnyHashable, of browser: Browser, phase: String, event: DragSessionEvent) {
        let number = number(of: session)
        if loggedPhases[session] != phase {
            loggedPhases[session] = phase
            let timing: String
            if case .ended = event { timing = afterDrop() } else { timing = "" }
            UIScript.log("[ui] drag session \(number) of tab \(browser.engine.identifier): \(phase)\(timing)")
        }
        switch event {
        case .underWay:
            guard liveSession != session, !takenSessions.contains(session) else { return }
            liveSession = session
            dropAt = nil
            // Targets heard before this drag got under way were another drag's.
            hovers.removeAll()
            loggedValidations.removeAll()
            if draggedTab !== browser {
                UIScript.log("[ui] drag session \(number): tab \(browser.engine.identifier) is the dragged tab now (it was \(draggedTab.map { "tab \($0.engine.identifier)" } ?? "none"), no drag item made for this drag)")
                draggedTab = browser
            }
        case .ended(let isMove):
            if pendingDrop != nil {
                UIScript.log("[ui] drag session \(number) ended under a drop; placing the tab now")
                runPendingDrop()
                // The drop is over and the session with it: the window the tab left closes now, not after a grace that
                // showed on the headset as an empty glass window lingering after the drop.
                closeWindowsLeftEmpty(because: "the session ended")
                return
            }
            guard liveSession == session else {
                UIScript.log("[ui] drag session \(number) ended, not the drag under way (a drop took it, or it never got under way)")
                clearDropHighlights()
                closeWindowsLeftEmpty(because: "the session ended")
                return
            }
            liveSession = nil
            dragDidEnd(browser, wasDropped: isMove)
        case .other:
            break
        }
    }

    /// The key of a window's target: every window has targets of the same names.
    private func hoverKey(_ target: String, of window: TabWindowModel) -> String {
        "\(ObjectIdentifier(window).hashValue) \(target)"
    }

    /// A drop target of the window heard the drag over it (dropEntered, dropUpdated).
    func drag(isOver target: String, of window: TabWindowModel) {
        let key = hoverKey(target, of: window)
        if hovers[key] == nil {
            UIScript.log("[ui] drag over \(target) of window \(index(of: window)): tab \(draggedTab.map { "\($0.engine.identifier) of window \($0.window.map { index(of: $0) } ?? -1)" } ?? "none registered")")
        }
        hovers[key] = Hover(window: window, heardAt: Date())
    }

    @ObservationIgnored private var loggedValidations: Set<String> = []

    /// A drop target of the window was asked whether it takes the drag (validateDrop); logged once per drag and answer.
    func noteValidation(of target: String, on window: TabWindowModel, isValid: Bool) {
        let key = "\(index(of: window)) \(target) \(isValid)"
        guard loggedValidations.insert(key).inserted else { return }
        UIScript.log("[ui] validate drop on \(target) of window \(index(of: window)): \(isValid ? "taken" : "turned down"), tab \(draggedTab.map { "\($0.engine.identifier)" } ?? "none registered")")
    }

    /// A drop target of the window heard the drag leave (dropExited).
    func drag(left target: String, of window: TabWindowModel) {
        if hovers.removeValue(forKey: hoverKey(target, of: window)) != nil {
            UIScript.log("[ui] drag left \(target) of window \(index(of: window))")
        }
    }

    /// The window other than the tab's own whose target heard the drag last, if that was a moment ago, and how long ago.
    private func freshlyHoveredWindow(besides own: TabWindowModel?) -> (window: TabWindowModel, age: TimeInterval)? {
        let now = Date()
        let candidates = hovers.compactMap { _, hover -> (TabWindowModel, TimeInterval)? in
            guard let window = hover.window, window !== own, windows.contains(where: { $0 === window }) else { return nil }
            return (window, now.timeIntervalSince(hover.heardAt))
        }
        guard let newest = candidates.min(by: { $0.1 < $1.1 }) else { return nil }
        return newest
    }

    /// A drop took the dragged tab (TabBar, WindowDropDelegate). The session's end may never come, as the tab's view in
    /// the window it left goes with it, so the drag is over now; a window it left empty closes when the session's end is
    /// heard, or after closeGrace.
    func dragWasTaken(by target: String) {
        if !isPlacingPendingDrop {
            dropAt = .now
        }
        UIScript.log("[ui] drag taken by \(target)\(liveSession.map { " (session \(number(of: $0)))" } ?? "")\(afterDrop())")
        if let liveSession {
            takenSessions.insert(liveSession)
        }
        draggedTab = nil
        liveSession = nil
        hovers.removeAll()
        loggedValidations.removeAll()
        clearDropHighlights()
    }

    /// A drag of the tab ended. Taken by a tab bar or a window, it has moved already. Ended as a cancel while over
    /// another window that heard it a moment before, it goes in there: the headset ended such a drag as a cancel with no
    /// drop reaching the window. Let go of anywhere else (in space, most of all), the tab goes to a window of its own, as
    /// Move to New Window takes it; the last tab of a window is a window of its own already, and stays.
    /// A drop takes the tab first and forgets the drag, so a tab that is no longer the dragged one has gone where it was
    /// dropped, whatever the session ends with.
    func dragDidEnd(_ browser: Browser, wasDropped: Bool) {
        let wasStillDragged = draggedTab === browser
        if wasStillDragged {
            draggedTab = nil
        }
        let hovered = freshlyHoveredWindow(besides: browser.window)
        hovers.removeAll()
        loggedValidations.removeAll()
        clearDropHighlights()
        // This is the session's end: a window the tab leaves (moved by the cancel fallback below) closes at once.
        defer { closeWindowsLeftEmpty(because: "the drag ended") }
        if wasDropped || !wasStillDragged {
            UIScript.log("[ui] drag ended: tab \(browser.engine.identifier), dropped")
            return
        }
        if let hovered, hovered.age <= Self.hoverFreshness, browser.window != nil {
            UIScript.log(String(format: "[ui] drag ended: tab %ld, let go of over window %ld (heard %.0f ms before) with no drop reaching it; moving it there",
                                browser.engine.identifier, index(of: hovered.window), hovered.age * 1000))
            // The window the tab leaves is the drag's source, and this is its session's end: it closes when this is done.
            isEndingDrag = true
            WindowDropDelegate.drop(browser, on: hovered.window)
            isEndingDrag = false
            return
        }
        UIScript.log("[ui] drag ended: tab \(browser.engine.identifier), let go of over nothing\(hovered.map { String(format: " (window %ld heard it %.0f ms before)", index(of: $0.window), $0.age * 1000) } ?? "")")
        guard let window = browser.window, window.tabs.count > 1 else { return }
        requestPlacement(for: browser, in: window)
        window.moveToNewWindow(browser)
    }

    /// Asks for the tab's new window on the side of its old one the drag was let go of on (WindowPlacements): where the
    /// pinch let go is not a place visionOS can open a window at. Trailing when the drag's last place is unknown.
    private func requestPlacement(for browser: Browser, in window: TabWindowModel) {
        // The window's own size, not the page's: in panorama a page is one column of it.
        let windowSize = window.selected?.pageView?.window?.bounds.size ?? .zero
        var side = WindowSide.trailing
        var how = "no drag location heard"
        let frame = window.tabFrames[browser.id]
        if let location = dragLocation, let frame, window.ornamentSize.width > 0, windowSize.width > 0 {
            let places = String(format: "last at %.0f,%.0f of the tab (first %@, %ld places heard), the tab at %.0f,%.0f %.0fx%.0f in an ornament %.0fx%.0f over a window %.0fx%.0f",
                                location.x, location.y, firstDragLocation.map { String(format: "%.0f,%.0f", $0.x, $0.y) } ?? "none", dragLocationCount,
                                frame.minX, frame.minY, frame.width, frame.height,
                                window.ornamentSize.width, window.ornamentSize.height, windowSize.width, windowSize.height)
            // A last place still on the tab is where it was picked up, not where it was let go.
            if CGRect(origin: .zero, size: frame.size).contains(location) {
                how = "the last place is on the tab itself, so unknown; " + places
            } else {
                side = WindowPlacements.side(releasedAt: location, tabFrame: frame, ornamentSize: window.ornamentSize, windowSize: windowSize)
                how = places
            }
        }
        dragLocation = nil
        firstDragLocation = nil
        locationSession = nil
        lastRequestedSide = side
        UIScript.log("[ui] tab \(browser.engine.identifier) opens a window \(side.rawValue) of its old one (\(how))")
        WindowPlacements.shared.request(side, sourceIndex: index(of: window), windowCount: windows.count)
    }

    /// A drop taken on a window's page, whose tab is placed once the drop is over (WindowDropDelegate.takeAfterDrop).
    @ObservationIgnored private var pendingDrop: (() -> Void)?
    /// How long a drop waits for its drag's session to end before placing the tab anyway (below visionOS 27 no end is
    /// heard at all).
    static let dropSettling: Duration = .milliseconds(450)

    /// Takes a drop now and runs its placing when the drag's session ends, or after dropSettling. Until then the session
    /// is the drop's, so its end opens no window, and a window the placing leaves empty waits for the drop to be over.
    func deferDrop(by target: String, _ place: @escaping @MainActor () -> Void) {
        runPendingDrop()
        dropAt = .now
        UIScript.log("[ui] drop on \(target) taken; the tab is placed once the drop is over")
        if let liveSession {
            takenSessions.insert(liveSession)
        }
        clearDropHighlights()
        pendingDrop = place
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.dropSettling)
            guard let self, self.pendingDrop != nil else { return }
            UIScript.log("[ui] no session end heard \(Self.dropSettling) after the drop; placing the tab now, its old window closing \(Self.closeGrace) later if still no end is heard")
            self.runPendingDrop()
        }
    }

    private func runPendingDrop() {
        guard let place = pendingDrop else { return }
        pendingDrop = nil
        isEndingDrag = true
        isPlacingPendingDrop = true
        place()
        isPlacingPendingDrop = false
        isEndingDrag = false
        UIScript.log("[ui] the dropped tab is placed\(afterDrop())")
    }

    @ObservationIgnored private var isPlacingPendingDrop = false

    /// Puts out every window's drop highlight: a drag that ends may not tell the window it was over that it left.
    func clearDropHighlights() {
        for window in windows where window.isTabDropTargeted {
            window.isTabDropTargeted = false
        }
    }

    /// The window has no tab left: it closes now, or, during a drag, when the drag's session ends (dragSession), or
    /// closeGrace later if no end is heard. Not under the drop itself: the window is the drag's source, and a source
    /// gone before its session ended could take the session's end, or the drop, with it. On the headset a drop on a tab
    /// bar closed its window inside the session's end with the drop kept, the page shown and the app still running.
    func closeWhenDragAllows(_ window: TabWindowModel) {
        guard liveSession != nil || isEndingDrag else {
            window.dismiss()
            return
        }
        emptiedCount += 1
        let number = emptiedCount
        UIScript.log("[ui] window \(index(of: window)) has no tab left; it closes when the drag's session ends\(afterDrop())")
        windowsToClose.append(EmptiedWindow(window: window, emptiedAt: .now, number: number))
        lastCloseWait = nil
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.closeGrace, tolerance: .milliseconds(20))
            self?.closeWindowsLeftEmpty(upTo: number, because: "no session end heard \(Self.closeGrace) after it was left empty")
        }
    }

    /// Whether the end of a drag is moving its tab, so that a window it leaves empty waits to close.
    @ObservationIgnored private var isEndingDrag = false

    /// Closes the windows left empty under a drag, all of them or those up to a number (a grace timer's own), if they
    /// are still open and still empty.
    private func closeWindowsLeftEmpty(upTo number: Int = .max, because reason: String) {
        let closing = windowsToClose.filter { $0.number <= number }
        windowsToClose.removeAll { $0.number <= number || $0.window == nil }
        for emptied in closing {
            guard let window = emptied.window, window.tabs.isEmpty, windows.contains(where: { $0 === window }) else { continue }
            let waited = ContinuousClock.now - emptied.emptiedAt
            lastCloseWait = waited
            UIScript.log(String(format: "[ui] window %ld closes, its last tab gone, %.0f ms after it was left empty, as %@%@",
                                index(of: window), waited / .milliseconds(1), reason, afterDrop()))
            window.dismiss()
        }
    }

    /// The tab a drop on a target carries: the dragged one, as the app knows it, or else the one the drag's item names,
    /// read without waiting (the drop is taken, and the tab moves once the item answers). False if the drag carries no
    /// tab of this app.
    static func resolveDroppedTab(_ providers: [NSItemProvider], at target: String, then place: @escaping @MainActor (Browser) -> Void) -> Bool {
        if let browser = shared.draggedTab, browser.window != nil {
            place(browser)
            return true
        }
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.ladybirdTab.identifier) }) else {
            UIScript.log("[ui] drop on \(target): no tab registered and no tab item in the drag; turned down")
            return false
        }
        UIScript.log("[ui] drop on \(target): no tab registered; reading the tab from the drag's item")
        _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.ladybirdTab.identifier) { @Sendable data, error in
            let tabID = data.flatMap { try? JSONDecoder().decode(WindowID.self, from: $0) }?.movingTab
            let failure = error.map { "\($0)" }
            Task { @MainActor in
                guard let tabID, let browser = shared.browsers.first(where: { $0.id == tabID }) else {
                    UIScript.log("[ui] drop on \(target): the item named no open tab (\(failure ?? "no error"))")
                    return
                }
                UIScript.log("[ui] drop on \(target): the item named tab \(browser.engine.identifier)")
                place(browser)
            }
        }
        return true
    }

    /// The window for a window value as it appears: a tab that moves in, the tabs it had when the app last ran, or one
    /// tab at the page it was opened with. Nil for a window a scripted launch does not want: a scripted session starts
    /// from one window, and windows restored from an earlier run would run pages of their own beside it.
    func makeWindow(for value: WindowID) -> TabWindowModel? {
        let window = TabWindowModel(id: value.id)
        // NB: A window that a tab moved into in an earlier run comes back with that tab's identity, which no tab has now.
        let isMovingTabHere = value.movingTab.map { moving[$0] != nil } ?? false
        let wasExpected = expectedWindows > 0 || isMovingTabHere
        if UIScript.isScripted, !windows.isEmpty, !wasExpected {
            UIScript.log("[ui] closing a window restored from an earlier run")
            return nil
        }
        if expectedWindows > 0 {
            expectedWindows -= 1
        }
        if let tabID = value.movingTab, let browser = moving.removeValue(forKey: tabID) {
            // NB: A tab dragged out is still in its old window, which closes if it was the last one there.
            browser.window?.detach(browser)
            window.insert(browser, select: true)
            UIScript.log("[ui] tab \(browser.engine.identifier) moved to a window of its own")
        } else if !UIScript.isScripted, value.movingTab == nil, let saved = Self.saved(windowID: value.id), !saved.urls.isEmpty {
            for url in saved.urls {
                window.addTab(url: url, select: false)
            }
            window.select(window.tabs[min(max(saved.selected, 0), window.tabs.count - 1)])
        } else {
            // A scripted launch opens its own page in a window it did not open itself.
            let url = UIScript.isScripted && !wasExpected ? Browser.startURL : (value.url ?? Browser.startURL)
            window.addTab(url: url, select: true)
        }
        windows.append(window)
        UIScript.log("[ui] window open (\(windows.count) open, \(browsers.count) tabs)")
        startMemoryGuard()
        return window
    }

    func remove(_ window: TabWindowModel) {
        guard let index = windows.firstIndex(where: { $0 === window }) else { return }
        windows.remove(at: index)
        window.closeAll()
        UIScript.log("[ui] window closed (\(windows.count) open, \(browsers.count) tabs)\(afterDrop())")
    }

    // MARK: Across launches

    private struct SavedWindow: Codable {
        var urls: [String]
        var selected: Int
    }

    private static func key(of windowID: UUID) -> String { "window.tabs.\(windowID.uuidString)" }

    private static func saved(windowID: UUID) -> SavedWindow? {
        guard let data = UserDefaults.standard.data(forKey: key(of: windowID)) else { return nil }
        return try? JSONDecoder().decode(SavedWindow.self, from: data)
    }

    static func save(windowID: UUID, urls: [String], selected: Int) {
        guard !UIScript.isScripted, let data = try? JSONEncoder().encode(SavedWindow(urls: urls, selected: selected)) else { return }
        UserDefaults.standard.set(data, forKey: key(of: windowID))
    }

    static func forgetSaved(windowID: UUID) {
        UserDefaults.standard.removeObject(forKey: key(of: windowID))
    }

    // MARK: Memory guard

    /// The footprint past which a background tab is unloaded, in MB. 1.5 GB, well under what an app may use without
    /// the increased memory limit entitlement (com.apple.developer.kernel.increased-memory-limit), which the team's
    /// wildcard profile cannot carry: a heavy page costs 130 to 310 MB (DEVLOG), so this leaves room for five to ten
    /// tabs before the first is unloaded, while the headroom the system reports is checked as well, for a device whose
    /// limit is lower than assumed. A launch may set another (LADYBIRD_AVP_MEMORY_LIMIT_MB), as the tests do.
    var limitMegabytes: Double = {
        if let value = ProcessInfo.processInfo.environment["LADYBIRD_AVP_MEMORY_LIMIT_MB"].flatMap(Double.init), value > 0 {
            return value
        }
        return 1536
    }()

    /// Below this much headroom, as os_proc_available_memory reports it (0 where there is no limit, as in the
    /// simulator), a background tab is unloaded whatever the footprint.
    let minimumHeadroomMegabytes = 512.0

    @ObservationIgnored private var guardTask: Task<Void, Never>?

    private func startMemoryGuard() {
        guard guardTask == nil else { return }
        guardTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                self?.checkMemory()
            }
        }
    }

    /// Unloads the least recently used tab, if the app is over its budget: first among the tabs no window shows (in
    /// front, or in a live column of a panorama), then among the shown ones, never the one in use. Answers the tab it unloaded.
    @discardableResult
    func checkMemory() -> Browser? {
        let footprint = LBEngine.footprintMegabytes
        let headroom = LBEngine.availableMemoryMegabytes
        let isShort = footprint > limitMegabytes || (headroom > 0 && headroom < minimumHeadroomMegabytes)
        guard isShort else { return nil }
        let all = browsers
        let newest = all.max(by: { $0.lastUsed < $1.lastUsed })
        let candidates = all.filter { $0 !== newest && $0.engine.isStarted && !$0.isUnloaded }
        // A tab on screen, in front or in a live column of a panorama, goes only when no other can.
        let background = candidates.filter { !($0.window?.isShowing($0) ?? false) }
        guard let victim = (background.isEmpty ? candidates : background).min(by: { $0.lastUsed < $1.lastUsed }) else { return nil }
        UIScript.log(String(format: "[ui] memory guard: footprint %.0f MB, limit %.0f MB, headroom %.0f MB; unloading tab %ld (%@)",
                            footprint, limitMegabytes, headroom, victim.engine.identifier, victim.url))
        victim.unload()
        return victim
    }
}
