// ladybird-avp: one tab's state, as the engine reports it. A window holds several tabs (Tabs.swift); each tab has a
// view of its own in the engine (LBEngineView), and so a WebContent thread of its own, and a page view of its own,
// which goes with it when the tab moves to another window.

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
    /// What the address field shows, typed but not yet sent included: the tab's own, kept across a switch.
    var addressText = ""
    /// Counts requests to give the address field the keyboard; the window's toolbar focuses it on each change.
    var addressFocusRequests = 0
    /// Whether the address field has the keyboard. The ornament is a window of its own, so the page view stays first
    /// responder of the page's window meanwhile and cannot tell by itself that the keyboard has gone.
    var isAddressFieldFocused = false {
        didSet { pageView?.isKeyboardTakenElsewhere = isAddressFieldFocused }
    }
    /// Whether the zoom level's tick mark picker is open (a hold on the zoom level in the toolbar).
    var isZoomPickerShown = false

    // What the page waits for the user to answer.
    var dialog: PageDialog? {
        didSet { pageView?.targets.isPageWaitingForUser = dialog != nil || selectOptions != nil }
    }
    var selectOptions: [LBSelectOption]? {
        didSet { pageView?.targets.isPageWaitingForUser = dialog != nil || selectOptions != nil }
    }

    /// This tab's page in the engine. The page view starts it once it knows its size.
    @ObservationIgnored private(set) lazy var engine: LBEngineView = LBEngine.shared.makeView(delegate: self)

    /// The tab's page view, which the tab owns rather than its window: a tab that moves to another window takes it, with
    /// its frame, its zoom and its targets, and the view and WebContent behind it go on without a reload. Frames go
    /// straight to it rather than through observed state, so that a frame does not make SwiftUI look at the window.
    @ObservationIgnored private(set) lazy var pageView: PageUIView? = makePageView()

    /// Who the tab is, across moves between windows and across launches.
    let id: UUID
    /// The window that holds the tab now.
    @ObservationIgnored weak var window: TabWindowModel?
    /// The page the tab opens with: what opened it, the address it showed when the app last ran, or the start page.
    let initialURL: String
    /// The page's icon, if it has one.
    var favicon: CGImage?
    /// Whether the memory guard ended this tab's WebContent; the page comes back when the tab is used again.
    private(set) var isUnloaded = false
    /// When the tab was last used, for the memory guard's choice of a tab to unload.
    @ObservationIgnored private(set) var lastUsed = Date()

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

    init(id: UUID = UUID(), initialURL: String) {
        self.id = id
        self.initialURL = initialURL
        super.init()
    }

    private func makePageView() -> PageUIView {
        let view = PageUIView(engine: engine, startURL: initialURL)
        view.didTakeKeyboard = { [weak self] in
            self?.isAddressFieldFocused = false
        }
        view.confirmTapOnFocusedField = { [weak self] in
            self?.takeKeyboardIfTapLandedOnFocusedField()
        }
        view.didInteract = { [weak self] in
            guard let self else { return }
            self.userDidInteract()
            self.window?.pageWasUsed(self)
        }
        return view
    }

    /// The tab is closing: its view and WebContent go.
    func close() {
        LBEngine.shared.destroyView(engine)
        pageView?.removeFromSuperview()
    }

    /// Whether the tab is the one its window shows.
    var isSelected: Bool { window?.selected === self }

    /// Whether the tab's page was last told it is on screen (setShown).
    @ObservationIgnored private(set) var isShownToPage = false

    /// Shows or hides the tab's page: a tab in the background is hidden to its page, as a desktop browser's is.
    func setShown(_ shown: Bool) {
        isShownToPage = shown
        engine.setVisible(shown)
        if shown {
            userDidInteract()
        }
    }

    /// A tap, a drag or a pinch on the tab's page, or the tab coming to the front: the tab is in use, and comes back
    /// if the memory guard unloaded it.
    func userDidInteract() {
        lastUsed = Date()
        if isUnloaded {
            isUnloaded = false
            UIScript.log("[ui] tab \(engine.identifier) used again; reloading \(url)")
            engine.restore(url: url.isEmpty ? initialURL : url)
        }
    }

    /// Ends the tab's WebContent to give its memory back; the tab keeps its last frame and its address.
    func unload() {
        guard engine.isStarted, !isUnloaded else { return }
        isUnloaded = true
        dialog = nil
        selectOptions = nil
        engine.unload()
    }

    func openNewTab() {
        window?.addTab(url: Self.startPageURL, select: true)
    }

    func openNewWindow() {
        window?.openWindow(WindowID(url: Self.startPageURL))
    }

    /// What a target=_blank link or window.open() asks for: a new tab in this window, in front, as browsers do.
    func engineRequestsNewWindow(withURL url: String) {
        guard let window else {
            engine.loadInput(url)
            return
        }
        UIScript.log("[ui] tab \(engine.identifier) opens a tab for \(url)")
        window.addTab(url: url, select: true, after: self)
    }

    func engineDidChangeFavicon(_ favicon: CGImage?) {
        self.favicon = favicon
    }

    func engineDidPresentFrame(_ frame: CGImage, scale: Double) {
        pageView?.show(frame, scale: scale)
    }

    func engineDidChangeURL(_ url: String) {
        self.url = url
        window?.save()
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

    func engineDidChangeTextInputState(_ state: LBTextInputState) {
        pageView?.textInput.engineDidReport(state)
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

    /// Zooms the page to a level of its own (the zoom picker's), kept for the host as - and + keep theirs.
    func setZoom(_ level: Double) {
        engine.setZoom(PageUIView.clampedZoom(level))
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

    /// Opens another tab in this window, at the start page, in front.
    var newTabControl: BrowserControl {
        BrowserControl(label: "New Tab", systemImage: "plus", isEnabled: window != nil, perform: openNewTab)
    }

    /// Opens another window with one tab, at the start page.
    var newWindowControl: BrowserControl {
        BrowserControl(label: "New Window", systemImage: "macwindow.badge.plus", isEnabled: window != nil, perform: openNewWindow)
    }

    /// Shows the window's tabs side by side, or brings back the one in front (Panorama.swift).
    var panoramaControl: BrowserControl {
        let isOn = window?.isPanorama ?? false
        return BrowserControl(label: "Panorama", systemImage: isOn ? "rectangle.split.3x1.fill" : "rectangle.split.3x1",
                              isEnabled: window != nil, isOn: isOn) { [weak self] in
            self?.window?.togglePanorama()
        }
    }

    /// Wide columns or narrow ones, shown beside Panorama while the window is in it; lit for wide.
    var panoramaWidthControl: BrowserControl {
        let isWide = window?.panoramaColumnWidth == .wide
        return BrowserControl(label: "Wide Columns", systemImage: "arrow.left.and.right", isEnabled: window != nil, isOn: isWide) { [weak self] in
            self?.window?.setPanoramaColumnWidth(isWide ? .narrow : .wide)
        }
    }

    /// A row curved round the viewer or a flat one, shown beside Wide Columns while the window is in panorama; lit for
    /// curved, the default.
    var panoramaCurveControl: BrowserControl {
        let isCurved = window?.isPanoramaCurved ?? true
        return BrowserControl(label: "Curve Panorama", systemImage: "pano", isEnabled: window != nil, isOn: isCurved) { [weak self] in
            self?.window?.setPanoramaCurved(!isCurved)
        }
    }

    var controls: [BrowserControl] {
        navigationControls + [zoomOutControl, actualSizeControl, zoomInControl, panoramaControl]
            + (window?.isPanorama == true ? [panoramaWidthControl, panoramaCurveControl] : []) + [newTabControl, newWindowControl]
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
    /// Whether a control that toggles is on; nil for one that only acts.
    var isOn: Bool? = nil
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
