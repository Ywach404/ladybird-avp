// ladybird-avp: the browser's SwiftUI app.
//
// The C++ entry point (launcher/app_main.cpp) decides between the render smoke test and this, and calls
// ladybird_avp_ui_main() for the browser; the app's own main is therefore not @main.
//
// Every tab is a window of its own, opened with the tab's identity as its value, so that the system can reopen the
// windows of the last run with theirs (Tabs.swift keeps each one's address).

import SwiftUI

@_cdecl("ladybird_avp_ui_main")
public func ladybirdUIMain(_ argc: Int32, _ argv: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32 {
    BrowserApp.main()
    return 0
}

struct BrowserApp: App {
    var body: some Scene {
        WindowGroup(id: TabWindow.sceneID, for: TabID.self) { $tab in
            TabWindow(tab: tab)
        } defaultValue: {
            TabID()
        }
        .defaultSize(width: 1280, height: 860)
    }
}

/// One tab's window: its page, its ornament, and what ties the tab's life to the window's.
struct TabWindow: View {
    static let sceneID = "tab"

    let tab: TabID
    @State private var browser: Browser
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.scenePhase) private var scenePhase

    init(tab: TabID) {
        self.tab = tab
        _browser = State(initialValue: Browser(tab: tab))
    }

    var body: some View {
        BrowserWindow(browser: browser)
            .onAppear {
                browser.openWindow = { url in
                    Tabs.shared.willOpenWindow()
                    openWindow(id: Self.sceneID, value: TabID(url: url))
                }
                let tab = tab
                browser.closeWindow = {
                    dismissWindow(id: Self.sceneID, value: tab)
                }
                if !Tabs.shared.add(browser) {
                    dismissWindow(id: Self.sceneID, value: tab)
                }
            }
            .onDisappear {
                // Closing the window closes the tab: its view goes, and with it its WebContent thread.
                Tabs.shared.remove(browser)
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    browser.userDidInteract()
                }
            }
    }
}
