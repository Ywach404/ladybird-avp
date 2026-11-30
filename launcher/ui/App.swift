// ladybird-avp: the browser's SwiftUI app.
//
// The C++ entry point (launcher/app_main.cpp) decides between the render smoke test and this, and calls
// ladybird_avp_ui_main() for the browser; the app's own main is therefore not @main.
//
// A window holds several tabs (Tabs.swift). Each window is opened with a value: its identity, the page an opener asked
// for, or a tab moving into it (Move to New Window, or a tab dragged out of the tab bar and let go of in space).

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
        // A tab let go of in space gets a window beside its old one, on the side it was let go (WindowPlacements).
        .defaultWindowPlacement { _, context in
            WindowPlacements.shared.placement(in: context)
        }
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
}
