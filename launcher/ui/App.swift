// ladybird-avp: the browser's SwiftUI app.
//
// The C++ entry point (launcher/app_main.cpp) decides between the render smoke test and this, and calls
// ladybird_avp_ui_main() for the browser; the app's own main is therefore not @main.
//
// A window holds several tabs (Tabs.swift). Each window is opened with a value: its identity, the page an opener asked
// for, or a tab moving into it. A tab dragged out of the tab bar and let go of in space comes as an activity instead
// (Tabs.dragItem): the system opens a scene of this group for it, with the default value, and the window takes the tab.

import SwiftUI

@_cdecl("ladybird_avp_ui_main")
public func ladybirdUIMain(_ argc: Int32, _ argv: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32 {
    BrowserApp.main()
    return 0
}

struct BrowserApp: App {
    var body: some Scene {
        WindowGroup(id: TabWindow.sceneID, for: WindowID.self) { $value in
            TabWindow(value: value)
        } defaultValue: {
            WindowID()
        }
        .defaultSize(width: 1280, height: Self.defaultHeight)
        // The scene a dragged tab's activity opens: the activity names it by its targetContentIdentifier.
        .handlesExternalEvents(matching: [Tabs.moveTabActivityType])
    }

    // A launch may ask for a lower window, so that the simulator's fixed view shows the ornament above it in a
    // screenshot (LADYBIRD_AVP_WINDOW_HEIGHT, in points).
    private static var defaultHeight: Double {
        ProcessInfo.processInfo.environment["LADYBIRD_AVP_WINDOW_HEIGHT"].flatMap(Double.init).map { min(max($0, 300), 2000) } ?? 860
    }
}

/// One window: its tabs, the one it shows, and what ties the tabs' lives to the window's.
struct TabWindow: View {
    static let sceneID = "window"

    let value: WindowID
    @State private var model: TabWindowModel?
    /// A dragged tab whose activity reached the window before the window had its model.
    @State private var arrivingTab: UUID?
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if let model {
                BrowserWindow(window: model)
            } else {
                Color.clear
            }
        }
        .onAppear {
            guard model == nil else { return }
            let value = value
            guard let made = Tabs.shared.makeWindow(for: value) else {
                dismissWindow(id: Self.sceneID, value: value)
                return
            }
            made.openWindow = { newValue in
                Tabs.shared.willOpenWindow()
                openWindow(id: Self.sceneID, value: newValue)
            }
            made.dismiss = {
                dismissWindow(id: Self.sceneID, value: value)
            }
            model = made
            if let id = arrivingTab, let browser = Tabs.shared.browsers.first(where: { $0.id == id }) {
                arrivingTab = nil
                Self.take(browser, into: made)
            }
        }
        .onContinueUserActivity(Tabs.moveTabActivityType) { activity in
            let browser = Tabs.shared.browser(for: activity)
            UIScript.log("[ui] window \(model.map { Tabs.shared.index(of: $0) } ?? -1): dragged tab activity for tab \(browser.map { String($0.engine.identifier) } ?? "none open")")
            guard let browser else { return }
            if Tabs.shared.draggedTab === browser {
                Tabs.shared.draggedTab = nil
            }
            guard let model else {
                arrivingTab = browser.id
                return
            }
            Self.take(browser, into: model)
        }
        .onDisappear {
            // Closing the window closes its tabs: their views go, and with them their WebContent threads.
            if let model {
                Tabs.shared.remove(model)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                model?.selected?.userDidInteract()
            }
        }
    }

    /// A tab dragged out into space, whose activity reached this window.
    private static func take(_ browser: Browser, into model: TabWindowModel) {
        if model.isFreshForDraggedTab {
            model.adopt(browser)
        } else if let own = browser.window, own.tabs.count > 1 {
            // The tab was taken already as the window was made (Tabs.makeWindow) if this is its own window and it has
            // no other. Otherwise the system handed the activity to a window that was there before the drag: that
            // window keeps its tabs, and the menu's Move to New Window does what the drag meant.
            own.moveToNewWindow(browser)
        }
    }
}
