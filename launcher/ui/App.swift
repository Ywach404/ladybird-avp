// ladybird-avp: the browser's SwiftUI app.
//
// The C++ entry point (launcher/app_main.cpp) decides between the render smoke test and this, and calls
// ladybird_avp_ui_main() for the browser; the app's own main is therefore not @main.

import SwiftUI

@_cdecl("ladybird_avp_ui_main")
public func ladybirdUIMain(_ argc: Int32, _ argv: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32 {
    BrowserApp.main()
    return 0
}

struct BrowserApp: App {
    @State private var browser = Browser()

    var body: some Scene {
        WindowGroup {
            BrowserWindow(browser: browser)
        }
        .defaultSize(width: 1280, height: 860)
    }
}
