// ladybird-avp: one tab's state, as the engine reports it. Each tab is a window of its own (App.swift), with a view
// of its own in the engine (LBEngineView) and so a WebContent thread of its own.

import Foundation
import Observation

@MainActor
@Observable
final class Browser: NSObject, LBEngineDelegate {
    var url = ""
    var title = ""
    var isLoading = false
    var canGoBack = false
    var canGoForward = false
    var isTextInputActive = false
    var zoomLevel = 1.0
    /// Counts requests to give the address field the keyboard; the window's toolbar focuses it on each change.
    var addressFocusRequests = 0
    /// Whether the address field has the keyboard. The ornament is a window of its own, so the page view stays first
    /// responder of the page's window meanwhile and cannot tell by itself that the keyboard has gone.
    var isAddressFieldFocused = false {
        didSet { pageView?.isKeyboardTakenElsewhere = isAddressFieldFocused }
    }

    // What the page waits for the user to answer.
    var dialog: PageDialog? {
        didSet { pageView?.targets.isPageWaitingForUser = dialog != nil || selectOptions != nil }
    }
    var selectOptions: [LBSelectOption]? {
        didSet { pageView?.targets.isPageWaitingForUser = dialog != nil || selectOptions != nil }
    }

    // Frames go straight to the page view rather than through observed state, so that a frame does not make SwiftUI
    // look at the window again.
    @ObservationIgnored weak var pageView: PageUIView?
    /// This tab's page in the engine. The page view starts it once it knows its size.
    @ObservationIgnored private(set) lazy var engine: LBEngineView = LBEngine.shared.makeView(delegate: self)

    /// The window this tab is, as SwiftUI restores it.
    let tab: TabID
    /// The page the tab opens with: what opened it, the address it showed when the app last ran, or the start page.
    let initialURL: String
    /// Whether the memory guard ended this tab's WebContent; the page comes back when the window is used again.
    private(set) var isUnloaded = false
    /// When the window was last used, for the memory guard's choice of a tab to unload.
    @ObservationIgnored private(set) var lastUsed = Date()

    // What the window's environment does, set by the window: open another tab's window, and close this one.
    @ObservationIgnored var openWindow: ((String?) -> Void)?
    @ObservationIgnored var closeWindow: (() -> Void)?

    // The page the browser opens with: the start page in the bundle, unless the launch names another, as a URL or as
    // "bundle:<path>" for a page inside the app (the smoke pages), whose absolute path only the app knows.
    static var startURL: String {
        if let url = ProcessInfo.processInfo.environment["LADYBIRD_AVP_START_URL"], !url.isEmpty {
            if url.hasPrefix("bundle:") {
                return Bundle.main.bundleURL.appendingPathComponent(String(url.dropFirst("bundle:".count))).absoluteString
            }
            return url
        }
        return startPageURL
    }

    /// The start page in the bundle, which a new tab opens whatever the launch named.
    static var startPageURL: String {
        Bundle.main.url(forResource: "start", withExtension: "html", subdirectory: "start")?.absoluteString
            ?? "https://example.com/"
    }

    init(tab: TabID) {
        self.tab = tab
        // A scripted launch starts where its script expects, not where the last run's windows were: a window it did not
        // open itself (the first, or one the system restored, which Tabs.add closes) opens the launch's page.
        if UIScript.isScripted {
            initialURL = (Tabs.shared.isExpectingWindow ? tab.url : nil) ?? Self.startURL
        } else {
            initialURL = tab.url ?? Tabs.savedURL(of: tab) ?? Self.startURL
        }
        super.init()
    }

    /// The window is closing: its view and WebContent go, and its address is not reopened next time.
    func close() {
        LBEngine.shared.destroyView(engine)
        Tabs.forgetSavedURL(of: tab)
    }

    /// A tap, a drag or a pinch in the window, or the window coming to the front: the tab is in use, and comes back
    /// if the memory guard unloaded it.
    func userDidInteract() {
        lastUsed = Date()
        if isUnloaded {
            isUnloaded = false
            UIScript.log("[ui] tab \(engine.identifier) used again; reloading \(url)")
            engine.restore(url: url.isEmpty ? initialURL : url)
        }
    }

    /// Ends the tab's WebContent to give its memory back; the window keeps its last frame and its address.
    func unload() {
        guard engine.isStarted, !isUnloaded else { return }
        isUnloaded = true
        dialog = nil
        selectOptions = nil
        engine.unload()
    }

    func openNewTab() {
        openWindow?(Self.startPageURL)
    }

    func engineRequestsNewWindow(withURL url: String) {
        guard let openWindow else {
            engine.loadInput(url)
            return
        }
        UIScript.log("[ui] tab \(engine.identifier) opens a window for \(url)")
        openWindow(url)
    }

    func engineDidPresentFrame(_ frame: CGImage, scale: Double) {
        pageView?.show(frame, scale: scale)
    }

    func engineDidChangeURL(_ url: String) {
        self.url = url
        Tabs.saveURL(url, of: tab)
        pageView?.pageDidNavigate()
    }

    func engineDidChangeTitle(_ title: String) {
        self.title = title
    }

    func engineDidChangeLoading(_ isLoading: Bool, canGoBack: Bool, canGoForward: Bool) {
        let didFinish = self.isLoading && !isLoading
        self.isLoading = isLoading
        self.canGoBack = canGoBack
        self.canGoForward = canGoForward
        // A load that ends may leave targets a run dropped during the navigation never found.
        if didFinish {
            pageView?.targets.pageDidChange()
        }
    }

    func engineDidChangeZoomLevel(_ zoomLevel: Double) {
        self.zoomLevel = zoomLevel
        pageView?.pageDidChangeZoom(to: zoomLevel)
    }

    func engineDidChangeTextInputActive(_ isActive: Bool) {
        isTextInputActive = isActive
        // A page that focuses one of its fields by script (input.focus(), autofocus) does not take the keyboard from
        // the address field the user is typing in; a tap on the page's field does (PageUIView.tap(at:)).
        if isActive && isAddressFieldFocused {
            pageView?.isTextInputActive = true
            takeKeyboardIfTapLandedOnFocusedField()
            return
        }
        pageView?.setKeyboardShown(isActive)
    }

    /// While the address field has the keyboard, the page gets it only for a tap, in the last second, that landed on
    /// the field the page has focused, so that a page focusing a field by script, on a tap or not, cannot take it.
    func takeKeyboardIfTapLandedOnFocusedField() {
        guard let tap = pageView?.recentTapInCSSPixels else {
            UIScript.log("[ui] keyboard: the page focused a field; the address field keeps the keyboard")
            return
        }
        let body = "const hit = document.elementFromPoint(\(tap.x), \(tap.y)), focused = document.activeElement; return String(!!hit && !!focused && (hit === focused || focused.contains(hit) || hit.contains(focused)));"
        engine.evaluate(functionBody: body) { [weak self] answer in
            MainActor.assumeIsolated {
                guard let self, self.isTextInputActive, self.isAddressFieldFocused else { return }
                if answer == "true" {
                    self.pageView?.setKeyboardShown(true)
                } else {
                    UIScript.log("[ui] keyboard: the page's focused field is not where the tap landed; the address field keeps the keyboard")
                }
            }
        }
    }

    func engineRequestsAlert(_ message: String) {
        dialog = .alert(message)
    }

    func engineRequestsConfirm(_ message: String) {
        dialog = .confirm(message)
    }

    func engineRequestsPrompt(_ message: String, defaultText: String) {
        dialog = .prompt(message, defaultText)
    }

    func engineRequestsSelect(_ options: [LBSelectOption]) {
        selectWasAnswered = false
        selectOptions = options
    }

    @ObservationIgnored private var selectWasAnswered = false

    // MARK: Actions

    // What the window's controls do, named so that a scripted session takes the same path as a tap on them.

    func goBack() {
        engine.goBack()
    }

    func goForward() {
        engine.goForward()
    }

    func reloadOrStop() {
        if isLoading {
            engine.stopLoading()
        } else {
            engine.reload()
        }
    }

    /// Opens what was typed in the address bar: a URL, a host, or words to search for.
    func open(_ input: String) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            engine.loadInput(trimmed)
        }
    }

    func zoomIn() {
        engine.zoomIn()
    }

    func zoomOut() {
        engine.zoomOut()
    }

    func resetZoom() {
        engine.resetZoom()
    }

    // MARK: Controls

    /// The window's buttons, as data: the ornament draws one button from each, and a scripted session presses them
    /// by label. visionOS hosts an ornament outside the window's own views, where neither a script nor the
    /// accessibility tree of an app with no assistive technology running can reach its buttons, so this is the one
    /// place both read from.
    var navigationControls: [BrowserControl] {
        [
            BrowserControl(label: "Back", systemImage: "chevron.backward", isEnabled: canGoBack, perform: goBack),
            BrowserControl(label: "Forward", systemImage: "chevron.forward", isEnabled: canGoForward, perform: goForward),
            isLoading
                ? BrowserControl(label: "Stop", systemImage: "xmark", isEnabled: true, perform: reloadOrStop)
                : BrowserControl(label: "Reload", systemImage: "arrow.clockwise", isEnabled: true, perform: reloadOrStop),
        ]
    }

    var zoomOutControl: BrowserControl {
        BrowserControl(label: "Zoom Out", systemImage: "minus.magnifyingglass", isEnabled: zoomLevel > 0.3, perform: zoomOut)
    }

    /// Shown as the zoom level itself, which resets it when tapped, as Safari's does.
    var actualSizeControl: BrowserControl {
        BrowserControl(label: "Actual Size", systemImage: "1.magnifyingglass", isEnabled: true, perform: resetZoom)
    }

    var zoomInControl: BrowserControl {
        BrowserControl(label: "Zoom In", systemImage: "plus.magnifyingglass", isEnabled: zoomLevel < 5, perform: zoomIn)
    }

    /// Opens another tab, in a window of its own, at the start page.
    var newTabControl: BrowserControl {
        BrowserControl(label: "New Tab", systemImage: "plus.square.on.square", isEnabled: openWindow != nil, perform: openNewTab)
    }

    var controls: [BrowserControl] {
        navigationControls + [zoomOutControl, actualSizeControl, zoomInControl, newTabControl]
    }

    func choose(_ identifier: Int) {
        selectWasAnswered = true
        selectOptions = nil
        engine.answerSelect(identifier)
    }

    // Closing the list without a choice still answers the page, which waits for one; a choice already did.
    func selectListDidClose() {
        selectOptions = nil
        if !selectWasAnswered {
            selectWasAnswered = true
            engine.dismissSelect()
        }
    }
}

/// One of the window's buttons.
struct BrowserControl: Identifiable {
    var label: String
    var systemImage: String
    var isEnabled: Bool
    var perform: () -> Void

    var id: String { label }
}

enum PageDialog: Equatable {
    case alert(String)
    case confirm(String)
    case prompt(String, String)

    var message: String {
        switch self {
        case .alert(let message), .confirm(let message), .prompt(let message, _):
            return message
        }
    }
}
