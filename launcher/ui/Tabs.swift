// ladybird-avp: windows, the tabs each one holds, and the memory guard over every tab.
//
// A window holds several tabs, one of which it shows; every tab has a view of its own in the engine, and so a WebContent
// thread of its own, all in the app's one process. A tab can move to a window of its own with its page view and its
// WebContent, so nothing reloads. The process has one memory limit, so a tab in the background can be unloaded: its
// WebContent ends, the tab keeps its last frame and its address, and the page loads again when the tab is used.

import CoreTransferable
import Foundation
import Observation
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

/// One window: its tabs, in the order the tab bar shows them, and the one it shows.
@MainActor
@Observable
final class TabWindowModel {
    let id: UUID
    private(set) var tabs: [Browser] = []
    private(set) var selected: Browser?
    /// Whether a tab of another window is held over this one, which lights it (WindowDropDelegate).
    var isTabDropTargeted = false

    /// The start page tab the window was opened with when nothing asked for a page, which a tab dragged out into
    /// space replaces if the drop's activity reaches the window after the tab was made (TabWindow).
    @ObservationIgnored weak var placeholder: Browser?

    // What the window's environment does, set by the window.
    @ObservationIgnored var openWindow: (WindowID) -> Void = { _ in }
    @ObservationIgnored var dismiss: () -> Void = {}

    @ObservationIgnored private let openedAt = Date.now

    init(id: UUID) {
        self.id = id
    }

    /// Whether this is the window the system just made for a tab let go of in space: opened seconds ago with nothing
    /// asked for, and still holding only the start page it was made with. Any other window is one the user has, and
    /// a dragged tab's activity arriving there must not close its page (TabWindow).
    var isFreshForDraggedTab: Bool {
        guard let placeholder, tabs.count == 1, tabs.first === placeholder else { return false }
        return Date.now.timeIntervalSince(openedAt) < 10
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
        if tabs.count > 1 {
            placeholder = nil
        }
        if select || selected == nil {
            self.select(browser)
        } else {
            browser.setShown(false)
        }
        save()
    }

    func select(_ browser: Browser) {
        guard tabs.contains(where: { $0 === browser }) else { return }
        let previous = selected
        selected = browser
        if previous !== browser {
            previous?.setShown(false)
        }
        browser.setShown(true)
        save()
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
        save()
        if tabs.isEmpty {
            dismiss()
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

    /// A tab dragged out into space has arrived in this new window by its activity: it comes in, and the start page the
    /// window was made with, if it still has it, closes.
    func adopt(_ browser: Browser) {
        guard browser.window !== self else { return }
        let placeholder = placeholder
        place(browser, at: tabs.count)
        if let placeholder, placeholder !== browser, tabs.count > 1 {
            close(placeholder)
        }
        self.placeholder = nil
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

    /// The activity a tab dragged out of the tab bar carries (listed in NSUserActivityTypes, scripts/build-app.sh).
    static let moveTabActivityType = "local.port.ladybird.move-tab"

    /// The tab of the drag in progress, or of the last one if it ended without a drop. Weak, and only ever compared
    /// with a tab that is still open, so a drag that was let go of keeps nothing alive.
    @ObservationIgnored weak var draggedTab: Browser? {
        didSet { dragStarted = .now }
    }
    @ObservationIgnored private var dragStarted = Date.distantPast

    /// The dragged tab, for a window that just appeared unasked: only a drag of the last half minute counts, since there
    /// is no telling, on visionOS 26, when a drag let go of over nothing ended, and a window the system opens much later
    /// (the app reopened from the Home View) is not the drag's.
    private var recentlyDraggedTab: Browser? {
        guard let tab = draggedTab, tab.window != nil, Date.now.timeIntervalSince(dragStarted) < 30 else { return nil }
        return tab
    }

    /// What a tab dragged out of the tab bar hands the system. Two representations of one tab: the tab's identity
    /// under the tab type, for a tab bar of this app to drop it on (TabBar), and an NSUserActivity, which is what
    /// visionOS turns into a new scene when the drag is let go of in space. No API in the SwiftUI interface of the visionOS
    /// 27 SDK opens a window for a dropped WindowGroup value, and the .draggable of one this had was never seen to;
    /// the activity is the route an Apple engineer gives for this on the developer forums (a WindowGroup with handlesExternalEvents(matching:), the drag's
    /// activity naming it as its targetContentIdentifier, and onContinueUserActivity in the window it opens: App.swift).
    func dragItem(for browser: Browser) -> NSItemProvider {
        draggedTab = browser
        UIScript.log("[ui] drag started: tab \(browser.engine.identifier)")
        let activity = Self.moveTabActivity(for: browser)
        let provider = NSItemProvider(object: activity)
        let data = (try? JSONEncoder().encode(WindowID(movingTab: browser.id))) ?? Data()
        provider.registerDataRepresentation(forTypeIdentifier: UTType.ladybirdTab.identifier, visibility: .ownProcess) { completion in
            completion(data, nil)
            return nil
        }
        return provider
    }

    static func moveTabActivity(for browser: Browser) -> NSUserActivity {
        let activity = NSUserActivity(activityType: moveTabActivityType)
        activity.title = browser.title.isEmpty ? "Tab" : browser.title
        activity.targetContentIdentifier = moveTabActivityType
        activity.userInfo = ["tab": browser.id.uuidString]
        return activity
    }

    /// The open tab an activity of a dragged tab names.
    func browser(for activity: NSUserActivity) -> Browser? {
        guard let text = activity.userInfo?["tab"] as? String, let id = UUID(uuidString: text) else { return nil }
        return browsers.first(where: { $0.id == id })
    }

    /// The window for a window value as it appears: a tab that moves in, the tabs it had when the app last ran, or one
    /// tab at the page it was opened with. Nil for a window a scripted launch does not want: a scripted session starts
    /// from one window, and windows restored from an earlier run would run pages of their own beside it.
    func makeWindow(for value: WindowID) -> TabWindowModel? {
        let window = TabWindowModel(id: value.id)
        // NB: A window that a tab moved into in an earlier run comes back with that tab's identity, which no tab has now.
        let isMovingTabHere = value.movingTab.map { moving[$0] != nil } ?? false
        // A window nobody in the app asked for, while a tab of the app is being dragged, is the window the system made
        // for the drag let go of in space. Its activity may reach it before or after this (TabWindow), so the tab is
        // taken here when it can be, and no start page loads for nothing.
        let draggedOut = (value.movingTab == nil && value.url == nil && expectedWindows == 0 && Self.saved(windowID: value.id) == nil)
            ? recentlyDraggedTab : nil
        let wasExpected = expectedWindows > 0 || isMovingTabHere || draggedOut != nil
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
        } else if let browser = draggedOut {
            draggedTab = nil
            browser.window?.detach(browser)
            window.insert(browser, select: true)
            UIScript.log("[ui] tab \(browser.engine.identifier) dragged out to a window of its own")
        } else if !UIScript.isScripted, value.movingTab == nil, let saved = Self.saved(windowID: value.id), !saved.urls.isEmpty {
            for url in saved.urls {
                window.addTab(url: url, select: false)
            }
            window.select(window.tabs[min(max(saved.selected, 0), window.tabs.count - 1)])
        } else {
            // A scripted launch opens its own page in a window it did not open itself.
            let url = UIScript.isScripted && !wasExpected ? Browser.startURL : (value.url ?? Browser.startURL)
            let browser = window.addTab(url: url, select: true)
            if value.url == nil {
                window.placeholder = browser
            }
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
        UIScript.log("[ui] window closed (\(windows.count) open, \(browsers.count) tabs)")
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

    /// Unloads the least recently used tab, if the app is over its budget: first among the tabs no window shows, then
    /// among the shown ones, never the one in use. Answers the tab it unloaded.
    @discardableResult
    func checkMemory() -> Browser? {
        let footprint = LBEngine.footprintMegabytes
        let headroom = LBEngine.availableMemoryMegabytes
        let isShort = footprint > limitMegabytes || (headroom > 0 && headroom < minimumHeadroomMegabytes)
        guard isShort else { return nil }
        let all = browsers
        let newest = all.max(by: { $0.lastUsed < $1.lastUsed })
        let candidates = all.filter { $0 !== newest && $0.engine.isStarted && !$0.isUnloaded }
        let background = candidates.filter { !$0.isSelected }
        guard let victim = (background.isEmpty ? candidates : background).min(by: { $0.lastUsed < $1.lastUsed }) else { return nil }
        UIScript.log(String(format: "[ui] memory guard: footprint %.0f MB, limit %.0f MB, headroom %.0f MB; unloading tab %ld (%@)",
                            footprint, limitMegabytes, headroom, victim.engine.identifier, victim.url))
        victim.unload()
        return victim
    }
}
