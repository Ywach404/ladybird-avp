// ladybird-avp: a scripted session, for checking the browser where nobody can tap.
//
// Neither the simulator's command line nor a detached launch on the headset can pinch or type, so a launch may carry a
// script in LADYBIRD_AVP_UI_SCRIPT: commands separated by ";", run on the main thread through the same calls the
// gestures and the keyboard make. It proves the bridge and the engine; it does not prove the gesture recognizers,
// which only a hand does.
//
//   wait <ms>              sleep
//   click <x> <y>          a tap at a point of the page view
//   scroll <dy> [steps]    a pinch drag that moves the page by dy points, then its end
//   fling <dy> <velocity>  a pinch drag of dy points released at velocity points per second, as a flick
//   type <text>            text from the keyboard
//   key <name>             return, backspace, tab, escape, left, right, up, down
//   load <text>            the address bar
//   back, forward, reload
//   snapshot <name>        the frame the page view shows, to Documents/<name>.png
//   log <text>             a line in the log
//   answer <ok|cancel>     the dialog the page opened
//   choose <n>             the n-th choice of the open <select>
//   tap <x> <y>            a tap as the recognizer sends it: a click, and the keyboard again in a focused field
//   wait-load              until the page stops loading (10 s at most)
//   js <body>              a function body run in the page; logs what it returns
//   check <name> <expr>    logs "[check] PASS name" if the expression is true in the page, FAIL otherwise
//   targets                asks the page for its targets now, and logs them
//   check-targets <expr>   compares the target views with the boxes the page's expression lists, as
//                          {"ratio": devicePixelRatio, "boxes": [[left, top, width, height], ...]} in CSS pixels
//   tap-target <n>         a tap at the centre of the n-th target view on screen
//   tap-page <x> <y>       a tap as the page's recognizer makes it, the page used first, as tap does not
//   check-dialog-shown     checks that the page has an alert, confirm or prompt up and that its tab is in front, where
//                          the window shows it
//   pinch <scale> [x y]    a two-handed pinch by scale about a point (default the view's centre)
//   zoom <in|out|reset>    the ornament's zoom buttons' actions
//   zoom-picker <open|close>  the zoom level's tick mark picker, as a hold on the zoom level opens it
//   zoom-pick <i> [<i> ...]  what the picker's slider does as it reaches each detent i in turn (0 is 30%), 300 ms
//                          apart, as a scrub across them
//   check-zoom <percent>   waits up to 3 s for the tab's zoom to be that, then checks it
//   controls               logs the ornament's controls, by label
//   press <label>          what the ornament's button with that label does, unless it is disabled
//   address <text>         what the address field does on return; "#name" is this page's address with that fragment
//   resign-keyboard        takes the keyboard from the page view, as the address field does when tapped
//   focus-address          focuses the ornament's address field, as a tap on it does
//   keyboard               logs whether the page view has the keyboard
//   check-keyboard <who>   checks who has the keyboard: page or address
//   check-target-count <n> asks the page for targets and checks that n views are shown
//   check-target-count-at-least <n>  the same, at least n
//   check-preview-settled  checks that no pinch preview scales the frame on screen
//   check-control <label> <on|off>  checks that the ornament's toggle with that label is on or off
//   check-dictation        checks the address field: a search bar with look to dictate on, labelled Address, with the
//                          URL keyboard; logs the bar's accessible parts
//   address-bar <text>     sets the address field's text as dictation or typing does, checks the tab took it, then
//                          what the field's Go does
//   keyboard-insert <text> what the system keyboard (keys or its dictation) does: insertText to the page's window's
//                          first responder, checked to be the page view
//
// The page view as a text input (PageTextInput.swift), each through the page's window's first responder, as the system
// finds it, checked to be a UITextInput:
//   dictate <text>         what dictation's result does: a placeholder inserted and removed, then the result as one
//                          phrase, then the recording's end
//   dictate-live <a|b|c>   what live dictation does: the text marked as each step in turn, 150 ms apart, then unmarked
//   text-replace <start> <length> [text]  replace(_:withText:) over that range of the mirror; no text deletes it
//   text-select <start> <length>  the selected range set, as the system moves the caret
//   check-text-input <text>  waits up to 3 s for the mirror to settle, then checks it against the page's focused field
//                          (its text, the window's place in it, the selection) and the field's value against the text
//
// Windows and their tabs; the commands above act on the script's current tab, the first window's at the start:
//   tab <n>                makes the n-th open tab of all windows (window by window, in tab bar order) the current one
//   check-tabs <n>         waits up to 10 s for n tabs to be open in all windows, then checks it
//   window <n>             makes the tab the n-th window (in the order they opened) shows the current one
//   check-windows <n>      waits up to 10 s for n windows to be open, then checks it
//   check-close-wait <ms>  checks, without waiting, that the last window left empty under a drag was asked to close,
//                          no more than ms after it was left empty
//   check-window-tabs <n>  checks that the current tab's window holds n tabs
//   select-tab <n>         brings the n-th tab of the current tab's window to the front, and makes it the current one
//   check-selected         checks that the current tab is the one its window shows
//   close-tab              closes the current tab; the tab its window shows then, or the first open one, is current
//   close-window           closes the current tab's window, with every tab in it
//   move-to-new-window     the tab menu's Move to New Window for the current tab, which stays the current one
//   move-tab <n>           what dragging the current tab along its own tab bar does: it ends up n-th there
//   check-tab-index <n>    checks that the current tab is the n-th of its window's tab bar
//   drop-in-window <w> <p> what letting go of the current tab over window w's tab bar does, at the gap before its p-th
//                          tab; the tab stays the current one
//   drop-on-window <w>     what letting go of the current tab anywhere on window w (its page or its ornament) does;
//                          the tab stays the current one
//   drop-highlight <w> <on|off>  lights window w as a tab held over it does, for a screenshot
//   drag-out [dropped | taken]  what a drag of the current tab ending does: the drag's item is made (and checked to carry
//                          the tab type alone, which the tab bars and windows take), and the drag ends with nothing
//                          taking it, as one let go of in space, so the tab goes to a window of its own; "dropped" ends
//                          it as a drop does, which changes nothing; "taken" ends it with no drop after a drop took
//                          the tab, which changes nothing either. The tab stays the current one
//   drag-begin [bare]      a drag session of the current tab gets under way, as visionOS 27 reports it; "bare" makes no
//                          drag item for it and leaves no tab registered, as the headset showed for some drags
//   drag-over <w>          the drag is over window w's page, as its drop target hears it (and lights the window)
//   drag-leave <w>         the drag leaves window w's page, as its drop target hears it
//   drag-drop <w> [by-item]  the drag is let go of on window w's page and its drop target takes it, placing the tab when
//                          the session ends (drag-end) or a moment later, as a real drop there does; "by-item" makes a
//                          drag item for the current tab and leaves no tab registered, so the drop reads the item
//   drag-end <move|cancel> the drag session ends with that operation
//   drag-at <x> <y>        the drag under way is at that point of the dragged tab's own space, as its session reports
//   check-window-side <side>  checks the side of its old window the last tab let go of in space asked its window to open
//                          on: leading, trailing, above or below
//   check-highlight <w> <on|off>  checks whether window w is lit for a dragged tab; "all off" checks every window
//   check-drag-preview     checks that a dragged tab's preview stays as small as a tab with a very long title
//   check-drag-sources     checks that no text field in the app's windows or ornaments lets its text be dragged (the
//                          address field under the tabs did), and logs the views that can start a drag
//   check-web-content <n>  waits up to 10 s for n WebContent threads to run, then checks it
//   use                    what using the current tab's window does (a tap, or the window coming to the front)
//   memory-guard <mb>      sets the memory guard's limit and runs it once now; logs the tab it unloaded, if any
//   check-unloaded <bool>  checks whether the current tab is unloaded
//   unload                 what the memory guard does to the tab it picks, to the current tab
//   check-page-shown <name>  checks that the current tab's page view is on screen in its own window, with nothing over
//                          it hidden, that it is handed a new frame when the page changes, and that the window, drawn,
//                          shows that frame where the view is
//
// Panorama (Panorama.swift), for the current tab's window:
//   panorama <on|off>      what the ornament's Panorama button does, if the window is not that already
//   check-panorama <on|off>  checks whether the window is in panorama
//   panorama-scroll <n>    scrolls the row so that the n-th tab's column is in the middle
//   title-tap              what a tap on the current tab's title in the row does: it comes to the front, panorama ends
//   check-columns          checks every column: a live one has its page view on screen, as wide as a column, its page
//                          laid out that wide, visible to the page and painting; any other is hidden to it and in the
//                          view; the columns on screen are live, and one either side of them at most
//   check-window-wide      waits up to 5 s for the window to be wider by a column than it was before panorama
//   check-window-restored  waits up to 5 s for the window to be back at the size it had before panorama
//   check-viewport-full    waits up to 3 s for the current tab's page view to fill its window, its page laid out that big
//   check-hidden <bool>    checks whether the current tab's page view is hidden
//   check-live-not-unloaded  checks that no live column of the window is a tab the memory guard unloaded
//   snapshot-window <name> the current tab's window as drawn (its pages, titles and glass, not the ornament), to
//                          Documents/<name>.png
//   panorama-width <narrow|wide>  what the ornament's Wide Columns button sets; forget drops the width the app kept
//   check-panorama-width <narrow|wide>  checks the window's column width and the one kept for the app
//   panorama-shape <curved|flat|forget>  what the ornament's Curve Panorama button sets: the row bent round the
//                          viewer (the default) or laid flat, kept for the app; forget drops the shape kept
//   check-panorama-shape <curved|flat>  checks the window's shape and the one kept for the app, and that some live
//                          column is turned (curved) or none is (flat), as UIKit places them
//   check-indicator <shown|hidden>  waits up to 3 s for the row's scroll indicator to be so
//   hit-scan <y> <x0> <x1> <step>  logs which column a hit test in the window finds at each point along a line
//   panorama-offset <x|max>  scrolls the row to that offset, kept within the row
//   indicator-hold <on|off>  keeps the scroll indicator up once the row is still, for a screenshot of it
//   check-occlusion        for the window's width, height and tabs, narrow and wide, curved and flat, the row swept
//                          across every offset 20 points apart: rays from a spread of eyes (PanoramaOcclusion.eyes)
//                          to every point of the scroll indicator and of every title shown find no column in front;
//                          every title shown is inside the window by its margin; and the indicator as 8f66e03 placed
//                          it is found covered on the curve, which shows the rays can see a cover
//   check-curve            checks every live column against the curve for the row's scroll now: its page view, as
//                          UIKit places it in the window, turned by the expected angle (its width foreshortened by
//                          its cosine) about a middle where the circle puts it, and a hit test at that middle in the
//                          window reaching the page view (where the middle is inside the window)

import Foundation
import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// A dictation result's phrase as a script makes it: the system makes these, with the text read only.
private final class ScriptDictationPhrase: UIDictationPhrase {
    private let phrase: String

    init(_ phrase: String) {
        self.phrase = phrase
        super.init()
    }

    override var text: String { phrase }
}

@MainActor
enum UIScript {
    static var isScripted: Bool {
        !(ProcessInfo.processInfo.environment["LADYBIRD_AVP_UI_SCRIPT"] ?? "").isEmpty
    }

    private static var hasStarted = false
    /// The number of the scripted drag session under way (drag-begin).
    private static var scriptSessionNumber = 0
    /// The tab the commands act on.
    private static var current: Browser?

    /// Runs the launch's script once, from the first window that asks, which starts as its current tab.
    private static var markedThreadCount = 0

    static func runIfRequested(browser: Browser) {
        guard let script = ProcessInfo.processInfo.environment["LADYBIRD_AVP_UI_SCRIPT"], !script.isEmpty, !hasStarted else { return }
        hasStarted = true
        current = browser
        Task { @MainActor in
            for command in script.split(separator: ";") {
                let trimmed = command.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty { continue }
                log("[script] \(trimmed)")
                if await runTabCommand(trimmed) { continue }
                guard let browser = current else {
                    log("[script] no tab is open")
                    continue
                }
                await run(trimmed, browser: browser)
            }
            log("[script] done")
        }
    }

    /// The commands about tabs, which choose the tab the others act on. Answers whether the command was one of them.
    private static func runTabCommand(_ command: String) async -> Bool {
        let words = command.split(separator: " ").map(String.init)
        guard let name = words.first else { return false }
        let argument = words.count > 1 ? words[1] : ""
        let number = Int(argument)
        let tabs = Tabs.shared
        switch name {
        case "tab":
            guard let number, tabs.browsers.indices.contains(number) else {
                check("tab \(argument)", false, detail: "\(tabs.browsers.count) tabs open")
                return true
            }
            current = tabs.browsers[number]
            log("[script] current tab \(number): view \(tabs.browsers[number].engine.identifier), \(tabs.browsers[number].url)")
        case "check-tabs":
            let expected = number ?? -1
            for _ in 0..<100 where tabs.browsers.count != expected {
                try? await Task.sleep(for: .milliseconds(100))
            }
            check("tabs-\(expected)", tabs.browsers.count == expected, detail: "\(tabs.browsers.count) open")
        case "close-tab":
            guard let browser = current, let window = browser.window else { return true }
            window.close(browser)
            for _ in 0..<50 where tabs.browsers.contains(where: { $0 === browser }) {
                try? await Task.sleep(for: .milliseconds(100))
            }
            current = window.selected ?? tabs.browsers.first
        case "window":
            guard let number, tabs.windows.indices.contains(number), let selected = tabs.windows[number].selected else {
                check("window \(argument)", false, detail: "\(tabs.windows.count) windows open")
                return true
            }
            current = selected
            log("[script] current window \(number), its tab view \(selected.engine.identifier), \(selected.url)")
        case "check-windows":
            let expected = number ?? -1
            for _ in 0..<100 where tabs.windows.count != expected {
                try? await Task.sleep(for: .milliseconds(100))
            }
            check("windows-\(expected)", tabs.windows.count == expected, detail: "\(tabs.windows.count) open")
        case "check-window-tabs":
            let count = current?.window?.tabs.count ?? -1
            check("window-tabs-\(argument)", count == (number ?? -2), detail: "\(count) tabs in the window")
        case "select-tab":
            guard let window = current?.window, let number, window.tabs.indices.contains(number) else {
                check("select-tab \(argument)", false, detail: "\(current?.window?.tabs.count ?? 0) tabs in the window")
                return true
            }
            window.select(window.tabs[number])
            current = window.tabs[number]
            log("[script] selected tab \(number) of its window: view \(window.tabs[number].engine.identifier), \(window.tabs[number].url)")
        case "check-selected":
            check("selected", current?.isSelected == true, detail: current?.isSelected == true ? "in front" : "not in front")
        case "close-window":
            guard let window = current?.window else { return true }
            let before = tabs.windows.count
            window.dismiss()
            for _ in 0..<50 where tabs.windows.count == before {
                try? await Task.sleep(for: .milliseconds(100))
            }
            current = tabs.windows.first?.selected
        case "move-to-new-window":
            guard let browser = current, let window = browser.window else { return true }
            let before = tabs.windows.count
            window.moveToNewWindow(browser)
            for _ in 0..<100 where tabs.windows.count == before {
                try? await Task.sleep(for: .milliseconds(100))
            }
            log("[script] moved; the tab is in window \(browser.window.map { tabs.index(of: $0) } ?? -1)")
        case "move-tab":
            guard let browser = current, let window = browser.window, let number else { return true }
            window.move(browser, to: number)
        case "check-tab-index":
            let actual = current.flatMap { browser in browser.window?.tabs.firstIndex(where: { $0 === browser }) } ?? -1
            check("tab-index-\(argument)", actual == (number ?? -2), detail: "tab \(actual) of its window")
        case "drop-in-window":
            let parts = words.dropFirst().compactMap { Int($0) }
            guard let browser = current, parts.count == 2, tabs.windows.indices.contains(parts[0]) else {
                check("drop-in-window \(argument)", false, detail: "\(tabs.windows.count) windows open")
                return true
            }
            // Through what the tab bar's drop does, animation included.
            TabDropDelegate.take(browser, into: tabs.windows[parts[0]], at: parts[1], by: "tab bar")
            // A window left with no tab closes on the next turns of the run loop.
            try? await Task.sleep(for: .milliseconds(500))
            log("[script] dropped; the tab is in window \(browser.window.map { tabs.index(of: $0) } ?? -1)")
        case "drop-on-window":
            guard let browser = current, let number, tabs.windows.indices.contains(number) else {
                check("drop-on-window \(argument)", false, detail: "\(tabs.windows.count) windows open")
                return true
            }
            // Through what the window's drop does, animation included.
            WindowDropDelegate.take(browser, on: tabs.windows[number], by: "window page")
            // A window left with no tab closes on the next turns of the run loop.
            try? await Task.sleep(for: .milliseconds(500))
            log("[script] dropped on a window; the tab is in window \(browser.window.map { tabs.index(of: $0) } ?? -1)")
        case "drop-highlight":
            guard let number, tabs.windows.indices.contains(number) else { return true }
            tabs.windows[number].isTabDropTargeted = words.count > 2 && words[2] == "on"
        case "drag-out":
            guard let browser = current else { return true }
            let before = tabs.windows.count
            let tabsBefore = browser.window?.tabs.count ?? 0
            let provider = tabs.dragItem(for: browser)
            // The tab type alone: an activity in the item made visionOS show the whole drag as a window and keep other
            // windows from taking it, and a URL or text in it would let the page's address be dropped elsewhere.
            check("drag-item-types", provider.registeredTypeIdentifiers == [UTType.ladybirdTab.identifier]
                    && !provider.canLoadObject(ofClass: NSUserActivity.self) && !provider.canLoadObject(ofClass: NSURL.self)
                    && !provider.canLoadObject(ofClass: NSString.self),
                  detail: provider.registeredTypeIdentifiers.joined(separator: " "))
            // The item names the tab, as a drop that finds no tab registered reads it (Tabs.resolveDroppedTab).
            let named = await withCheckedContinuation { (continuation: CheckedContinuation<UUID?, Never>) in
                _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.ladybirdTab.identifier) { @Sendable data, _ in
                    continuation.resume(returning: data.flatMap { try? JSONDecoder().decode(WindowID.self, from: $0) }?.movingTab)
                }
            }
            check("drag-item-names-tab", named == browser.id, detail: named.map { "\($0)" } ?? "nothing read")
            let wasDropped = argument == "dropped"
            if argument == "taken" {
                // A drop took the tab already, and the session's end that follows says nothing of it.
                tabs.draggedTab = nil
            }
            tabs.dragDidEnd(browser, wasDropped: wasDropped)
            if !wasDropped && tabsBefore > 1 {
                for _ in 0..<100 where tabs.windows.count == before {
                    try? await Task.sleep(for: .milliseconds(100))
                }
            } else {
                try? await Task.sleep(for: .milliseconds(500))
            }
            log("[script] drag ended; the tab is in window \(browser.window.map { tabs.index(of: $0) } ?? -1)")
        case "drag-begin":
            guard let browser = current else { return true }
            scriptSessionNumber += 1
            if argument == "bare" {
                tabs.draggedTab = nil
            } else {
                _ = tabs.dragItem(for: browser)
            }
            tabs.dragSession(AnyHashable("script \(scriptSessionNumber)"), of: browser, phase: "active", event: .underWay)
            check("drag-begin-registers-tab", tabs.draggedTab === browser, detail: tabs.draggedTab.map { "tab \($0.engine.identifier)" } ?? "none")
        case "drag-over", "drag-leave", "drag-drop":
            guard let number, tabs.windows.indices.contains(number) else {
                check("\(name) \(argument)", false, detail: "\(tabs.windows.count) windows open")
                return true
            }
            let window = tabs.windows[number]
            let target = "window page"
            switch name {
            case "drag-over":
                tabs.drag(isOver: target, of: window)
                WindowDropDelegate.light(window)
            case "drag-leave":
                tabs.drag(left: target, of: window)
                window.isTabDropTargeted = false
            default:
                window.isTabDropTargeted = false
                if words.count > 2, words[2] == "by-item", let browser = current {
                    let provider = tabs.dragItem(for: browser)
                    tabs.draggedTab = nil
                    let isTaken = Tabs.resolveDroppedTab([provider], at: target) { found in
                        WindowDropDelegate.takeAfterDrop(found, on: window, by: target)
                    }
                    for _ in 0..<30 where browser.window !== window {
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                    check("drop-by-item", isTaken && browser.window === window, detail: "the tab is in window \(browser.window.map { tabs.index(of: $0) } ?? -1)")
                    return true
                }
                guard let browser = tabs.draggedTab else {
                    check("drag-drop-has-tab", false, detail: "no tab registered")
                    return true
                }
                // As the page's performDrop takes it: placed once the session ends (drag-end) or a moment has passed.
                WindowDropDelegate.takeAfterDrop(browser, on: window, by: target)
            }
        case "drag-end":
            guard let browser = current else { return true }
            tabs.dragSession(AnyHashable("script \(scriptSessionNumber)"), of: browser, phase: "ended with operation \(argument)",
                             event: .ended(isMove: argument == "move"))
            try? await Task.sleep(for: .milliseconds(300))
            log("[script] drag session ended; the tab is in window \(browser.window.map { tabs.index(of: $0) } ?? -1)")
        case "drag-at":
            let point = words.dropFirst().compactMap { Double($0) }.filter(\.isFinite)
            guard point.count == 2 else { return true }
            tabs.noteDragLocation(CGPoint(x: point[0], y: point[1]), session: AnyHashable("script at \(scriptSessionNumber)"))
        case "check-close-wait":
            let limit = Double(number ?? 0)
            let waited = tabs.lastCloseWait.map { $0 / .milliseconds(1) }
            check("close-wait-\(argument)", waited.map { $0 <= limit } ?? false,
                  detail: waited.map { String(format: "closed %.0f ms after it was left empty", $0) } ?? "not asked to close")
        case "check-window-side":
            let side = tabs.lastRequestedSide?.rawValue ?? "none"
            check("window-side-\(argument)", side == argument, detail: "asked for \(side)")
        case "check-highlight":
            let wantsOn = words.count > 2 && words[2] == "on"
            if argument == "all" {
                let lit = tabs.windows.indices.filter { tabs.windows[$0].isTabDropTargeted }
                check("highlights-all-off", lit.isEmpty, detail: lit.isEmpty ? "none lit" : "lit: \(lit)")
            } else if let number, tabs.windows.indices.contains(number) {
                let isOn = tabs.windows[number].isTabDropTargeted
                check("highlight-\(number)-\(wantsOn ? "on" : "off")", isOn == wantsOn, detail: isOn ? "lit" : "not lit")
            } else {
                check("check-highlight \(argument)", false, detail: "\(tabs.windows.count) windows open")
            }
        case "check-drag-preview":
            // The preview of a tab whose title is far longer than a tab, as the drag would show it.
            let renderer = ImageRenderer(content: TabDragPreview(label: String(repeating: "A very long page title ", count: 12)))
            let size = renderer.uiImage.map { $0.size } ?? .zero
            check("drag-preview-size", size.width > 0 && size.width <= TabDragPreview.labelWidth + 40 && size.height <= 60,
                  detail: "\(Int(size.width))x\(Int(size.height)) points")
        case "check-drag-sources":
            checkDragSources()
        case "check-web-content":
            let expected = number ?? -1
            for _ in 0..<100 where LBEngine.webContentThreadCount != expected {
                try? await Task.sleep(for: .milliseconds(100))
            }
            check("web-content-\(expected)", LBEngine.webContentThreadCount == expected, detail: "\(LBEngine.webContentThreadCount) WebContent threads")
        case "check-service":
            // check-service <name> <count>: how many threads of a service run, waiting up to 10 s for the count.
            let parts = Array(words[1...])
            guard parts.count == 2, let expected = Int(parts[1]) else {
                check("service", false, detail: "check-service needs a service name and a count")
                return true
            }
            for _ in 0..<100 where LBEngine.runningServiceCount(parts[0]) != expected {
                try? await Task.sleep(for: .milliseconds(100))
            }
            let running = LBEngine.runningServiceCount(parts[0])
            check("service-\(parts[0])-\(expected)", running == expected, detail: "\(running) \(parts[0]) threads")
        case "thread-cpu":
            log("[script] thread cpu: \(LBEngine.processThreadCPU)")
            return true
        case "mark-threads":
            // The process's thread count now, for check-threads to compare against.
            markedThreadCount = LBEngine.processThreadCount
            log("[script] \(markedThreadCount) threads: \(LBEngine.processThreadNames)")
            return true
        case "check-threads":
            // check-threads <slack>: whether the thread count is back to at most the marked one plus the slack, within
            // 10 s, so that what a closed tab started has ended with it.
            let slack = number ?? 0
            for _ in 0..<100 where LBEngine.processThreadCount > markedThreadCount + slack {
                try? await Task.sleep(for: .milliseconds(100))
            }
            let count = LBEngine.processThreadCount
            log("[script] \(count) threads: \(LBEngine.processThreadNames)")
            check("threads-back", count <= markedThreadCount + slack, detail: "\(count) threads, \(markedThreadCount) marked, slack \(slack)")
            return true
        case "use":
            current?.userDidInteract()
        case "memory-guard":
            if let limit = Double(argument), limit > 0 {
                tabs.limitMegabytes = limit
            }
            let victim = tabs.checkMemory()
            log(String(format: "[script] memory guard at %.0f MB, footprint %.0f MB: %@", tabs.limitMegabytes, LBEngine.footprintMegabytes,
                       victim.map { "unloaded view \($0.engine.identifier)" } ?? "nothing unloaded"))
        case "page-chain":
            log("[script] page view \(current?.engine.identifier ?? -1) above it: \(current?.pageView?.ancestry() ?? "no view")")
        case "check-page-shown":
            guard let browser = current else { return true }
            await checkPageShown(browser, name: argument.isEmpty ? "page-shown" : argument)
        case "panorama", "check-panorama", "panorama-scroll", "title-tap", "check-columns", "check-window-wide",
             "check-window-restored", "check-viewport-full", "check-hidden", "check-live-not-unloaded", "snapshot-window",
             "panorama-width", "check-panorama-width", "panorama-shape", "check-panorama-shape", "check-indicator", "check-curve", "hit-scan",
             "check-occlusion", "panorama-offset", "indicator-hold":
            await runPanoramaCommand(name, argument: name == "hit-scan" ? words.dropFirst().joined(separator: " ") : argument)
        case "unload":
            current?.unload()
            log("[script] unloaded tab \(current?.engine.identifier ?? -1)")
        case "check-unloaded":
            let expected = argument == "true"
            let actual = current?.isUnloaded ?? false
            check("unloaded-\(argument)", actual == expected, detail: "the tab is \(actual ? "" : "not ")unloaded")
        default:
            return false
        }
        return true
    }

    /// The window's size before the script last turned panorama on, for check-window-restored.
    private static var sizeBeforePanorama: CGSize?

    private static func runPanoramaCommand(_ name: String, argument: String) async {
        guard let browser = current, let window = browser.window else {
            return check(name, false, detail: "no current tab in a window")
        }
        let layout = window.panoramaLayout
        func sceneSize() -> CGSize? {
            PanoramaWindow.scene(of: window).map(PanoramaWindow.size(of:))
        }
        switch name {
        case "panorama":
            let wantsOn = argument == "on"
            if wantsOn {
                sizeBeforePanorama = sceneSize()
            }
            if window.isPanorama != wantsOn {
                log("[script] pressed Panorama")
                browser.panoramaControl.perform()
            }
            // The window resizes, the row lays out and reports where it is, and the pages take their new sizes.
            try? await Task.sleep(for: .milliseconds(1500))
        case "check-panorama":
            let wantsOn = argument == "on"
            check("panorama-\(argument)", window.isPanorama == wantsOn, detail: window.isPanorama ? "in panorama" : "not in panorama")
        case "panorama-scroll":
            guard let index = Int(argument), window.tabs.indices.contains(index) else {
                return check("panorama-scroll \(argument)", false, detail: "\(window.tabs.count) tabs in the window")
            }
            window.scrollPanorama(to: window.tabs[index], isAnimated: false)
            try? await Task.sleep(for: .milliseconds(1000))
            log("[script] panorama scrolled to column \(index); on screen \(window.visiblePanoramaColumns)")
        case "title-tap":
            window.leavePanorama(showing: browser)
            try? await Task.sleep(for: .milliseconds(1500))
        case "check-columns":
            await checkColumns(of: window, layout: layout)
        case "check-window-wide":
            let before = sizeBeforePanorama?.width ?? 0
            let wanted = layout.windowWidth(columns: window.tabs.count)
            var size = sceneSize() ?? .zero
            for _ in 0..<50 where size.width < before + layout.pitch {
                try? await Task.sleep(for: .milliseconds(100))
                size = sceneSize() ?? .zero
            }
            let maximum = PanoramaWindow.scene(of: window).map(PanoramaWindow.describeMaximum(of:)) ?? "no scene"
            check("window-wide", before > 0 && size.width >= before + layout.pitch,
                  detail: String(format: "%.0fx%.0f, was %.0f wide, asked for %.0f, at most %@", size.width, size.height, before, wanted, maximum))
        case "check-window-restored":
            guard let before = sizeBeforePanorama else { return check("window-restored", false, detail: "panorama was not turned on by the script") }
            var size = sceneSize() ?? .zero
            func isBack() -> Bool { abs(size.width - before.width) <= 1 && abs(size.height - before.height) <= 1 }
            for _ in 0..<50 where !isBack() {
                try? await Task.sleep(for: .milliseconds(100))
                size = sceneSize() ?? .zero
            }
            check("window-restored", isBack(), detail: String(format: "%.0fx%.0f, was %.0fx%.0f", size.width, size.height, before.width, before.height))
        case "check-viewport-full":
            guard let view = browser.pageView, let uiWindow = view.window else { return check("viewport-full", false, detail: "no page view in a window") }
            func fills() -> Bool {
                abs(view.bounds.width - uiWindow.bounds.width) <= 1 && abs(view.bounds.height - uiWindow.bounds.height) <= 1
                    && abs(browser.engine.lastWidth - view.bounds.width) <= 1 && abs(browser.engine.lastHeight - view.bounds.height) <= 1
            }
            for _ in 0..<30 where !fills() {
                try? await Task.sleep(for: .milliseconds(100))
            }
            let page = await evaluate("return innerWidth + 'x' + innerHeight;", browser: browser) ?? "no answer"
            let pageWidth = Double(page.split(separator: "x").first ?? "") ?? -1
            check("viewport-full", fills() && abs(pageWidth * browser.zoomLevel - view.bounds.width) <= 2,
                  detail: String(format: "view %.0fx%.0f in a window %.0fx%.0f, engine %.0fx%.0f, page %@ CSS px at zoom %.1f", view.bounds.width, view.bounds.height,
                                 uiWindow.bounds.width, uiWindow.bounds.height, browser.engine.lastWidth, browser.engine.lastHeight, page, browser.zoomLevel))
        case "check-hidden":
            let isHidden = browser.pageView?.isHidden ?? false
            check("hidden-\(argument)", isHidden == (argument == "true"), detail: isHidden ? "hidden" : "not hidden")
        case "check-live-not-unloaded":
            let unloaded = window.tabs.filter { window.isShowing($0) && $0.isUnloaded }.map { "tab \($0.engine.identifier)" }
            let all = window.tabs.filter(\.isUnloaded).map { "tab \($0.engine.identifier)" }
            check("live-not-unloaded", unloaded.isEmpty, detail: "unloaded: \(all.isEmpty ? "none" : all.joined(separator: ", ")); live among them: \(unloaded.isEmpty ? "none" : unloaded.joined(separator: ", "))")
        case "snapshot-window":
            snapshotWindow(of: browser, name: argument)
        case "panorama-width":
            if argument == "forget" {
                PanoramaSettings.shared.forget()
                return log("[script] panorama column width forgotten; the app's default is \(PanoramaColumnWidth.saved.rawValue)")
            }
            guard let width = PanoramaColumnWidth(rawValue: argument) else { return check("panorama-width \(argument)", false, detail: "narrow or wide") }
            window.setPanoramaColumnWidth(width)
            try? await Task.sleep(for: .milliseconds(1500))
        case "check-panorama-width":
            let saved = PanoramaColumnWidth.saved
            check("panorama-width-\(argument)", window.panoramaColumnWidth.rawValue == argument && saved.rawValue == argument,
                  detail: String(format: "window %@ (%.0f point columns), kept for the app %@", window.panoramaColumnWidth.rawValue, layout.columnWidth, saved.rawValue))
        case "panorama-shape":
            if argument == "forget" {
                PanoramaSettings.shared.forgetShape()
                return log("[script] panorama shape forgotten; the app's default is \(PanoramaSettings.savedIsCurved ? "curved" : "flat")")
            }
            window.setPanoramaCurved(argument != "flat")
            log("[script] panorama \(window.isPanoramaCurved ? "curved" : "flat")")
            try? await Task.sleep(for: .milliseconds(800))
        case "check-panorama-shape":
            checkShape(of: window, layout: layout, wantsCurved: argument == "curved")
        case "check-indicator":
            let wantsShown = argument == "shown"
            for _ in 0..<30 where window.isPanoramaIndicatorShown != wantsShown {
                try? await Task.sleep(for: .milliseconds(100))
            }
            check("indicator-\(argument)", window.isPanoramaIndicatorShown == wantsShown,
                  detail: window.isPanoramaIndicatorShown ? "shown" : "hidden")
        case "check-curve":
            checkCurve(of: window, layout: layout)
        case "panorama-offset":
            let maximum = max(layout.contentWidth(columns: window.tabs.count) - window.panoramaScrollState.viewportWidth, 0)
            guard let offset = argument == "max" ? maximum : Double(argument).map({ CGFloat($0) }), offset.isFinite else {
                return log("[script] panorama-offset needs a number or max")
            }
            window.scrollPanorama(toOffset: offset)
            try? await Task.sleep(for: .milliseconds(1000))
            log(String(format: "[script] panorama at offset %.0f of %.0f; on screen %@", Double(window.panoramaScrollState.offset), Double(maximum), "\(window.visiblePanoramaColumns)"))
        case "indicator-hold":
            window.isPanoramaIndicatorHeld = argument == "on"
            if window.isPanoramaIndicatorHeld {
                window.panoramaDidMove()
            }
        case "check-occlusion":
            checkOcclusion(of: window, sceneSize: sceneSize())
        case "hit-scan":
            // Which column a hit test in the window finds along a line across it, for looking at hit testing on the
            // curve: hit-scan <y> <from x> <to x> <step>.
            let values = argument.split(separator: " ").compactMap { Double($0) }.filter(\.isFinite)
            guard values.count == 4, values[3] > 0, values[2] >= values[1], (values[2] - values[1]) / values[3] <= 500,
                  let uiWindow = browser.pageView?.window else { return log("[script] hit-scan needs y from to step") }
            var parts: [String] = []
            for x in stride(from: values[1], through: values[2], by: values[3]) {
                let hit = uiWindow.hitTest(CGPoint(x: x, y: values[0]), with: nil)
                let owner = window.tabs.firstIndex { tab in tab.pageView.map { view in hit.map { $0 === view || $0.isDescendant(of: view) } ?? false } ?? false }
                parts.append(String(format: "%.0f:%@", x, owner.map { "\($0)" } ?? "-"))
            }
            log("[script] hit-scan at y \(Int(values[0])): \(parts.joined(separator: " "))")
        default:
            break
        }
    }

    /// The address field's dictation: a search bar with the system's look to dictate microphone on, its field labelled
    /// Address, and no text drag. Logs the field's accessible parts, among them the microphone where the system names it.
    private static func checkDictation() {
        let bars = TextDragGuard.GuardView.windows.allObjects.flatMap { allSubviews(of: $0).compactMap { $0 as? UISearchBar } }
        guard let bar = bars.first else { return check("dictation", false, detail: "no address bar in the ornaments") }
        let field = bar.searchTextField
        let parts = allSubviews(of: bar).compactMap { view -> String? in
            guard let label = view.accessibilityLabel, !label.isEmpty else { return nil }
            return "\(type(of: view)) \"\(label)\""
        }
        log("[script] address bar parts: \(parts.joined(separator: ", "))")
        // The microphone is drawn in the field's leading view, where a search field's magnifier would be.
        let leading = field.leftView.map { view in "\(type(of: view)) \((view as? UIImageView)?.image?.description ?? "")" } ?? "none"
        log("[script] address field leading view: \(leading)")
        // The class is the system's own and private; its name is the only sign a script has that the microphone is
        // there, so a change in a later visionOS shows up here first, and the screenshot settles it.
        check("dictation-mic-in-field", leading.contains("Dictation"), detail: "leading view \(leading)")
        check("dictation-look-to-dictate", bar.isLookToDictateEnabled, detail: "look to dictate \(bar.isLookToDictateEnabled ? "on" : "off")")
        check("dictation-field-label", field.accessibilityLabel == "Address", detail: "field labelled \(field.accessibilityLabel ?? "nothing")")
        check("dictation-keyboard-traits", field.keyboardType == .URL && field.autocorrectionType == .no && field.returnKeyType == .go,
              detail: "keyboard \(field.keyboardType.rawValue), autocorrection \(field.autocorrectionType.rawValue), return key \(field.returnKeyType.rawValue)")
    }

    private static func allSubviews(of view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap { allSubviews(of: $0) }
    }

    /// The first responder in the window, found by walking its views, as UIKit offers no public call for it.
    private static func firstResponder(in window: UIWindow?) -> UIResponder? {
        guard let window else { return nil }
        return allSubviews(of: window).first { $0.isFirstResponder }
    }

    /// The row's shape, as check-panorama-shape describes: the window's and the one kept for the app, and the live
    /// columns as UIKit places them, a turned column's width foreshortened.
    private static func checkShape(of window: TabWindowModel, layout: PanoramaLayout, wantsCurved: Bool) {
        let name = "panorama-shape-\(wantsCurved ? "curved" : "flat")"
        guard window.isPanorama else { return check(name, false, detail: "not in panorama") }
        var spans: [CGFloat] = []
        for browser in window.tabs where window.isShowing(browser) {
            guard let view = browser.pageView, let uiWindow = view.window else { continue }
            let y = view.bounds.midY
            spans.append(view.convert(CGPoint(x: view.bounds.width, y: y), to: uiWindow).x - view.convert(CGPoint(x: 0, y: y), to: uiWindow).x)
        }
        let turned = spans.filter { $0 < layout.columnWidth - 4 }.count
        let isShaped = !spans.isEmpty && (wantsCurved ? turned > 0 : turned == 0 && spans.allSatisfy { abs($0 - layout.columnWidth) <= 1 })
        check(name, window.isPanoramaCurved == wantsCurved && PanoramaSettings.savedIsCurved == wantsCurved && isShaped,
              detail: "window \(window.isPanoramaCurved ? "curved" : "flat"), kept for the app \(PanoramaSettings.savedIsCurved ? "curved" : "flat"); \(turned) of \(spans.count) live columns turned, spans \(spans.map { String(format: "%.0f", Double($0)) }.joined(separator: " ")) of \(Int(layout.columnWidth))")
    }

    /// The rays of check-occlusion, for every width and shape at the window's size.
    private static func checkOcclusion(of window: TabWindowModel, sceneSize: CGSize?) {
        guard window.isPanorama, let size = sceneSize, size.width > 0, size.height > 0 else {
            return check("occlusion", false, detail: "not in panorama, or no window size")
        }
        let count = window.tabs.count
        let eyes = PanoramaOcclusion.eyes(viewportWidth: size.width, height: size.height)
        for width in PanoramaColumnWidth.allCases {
            for isCurved in [true, false] {
                var layout = PanoramaLayout.row(width: width, isCurved: isCurved)
                layout.preferredHeight = nil
                let variant = "\(width.rawValue)-\(isCurved ? "curved" : "flat")"
                let maximum = max(layout.contentWidth(columns: count) - size.width, 0)
                let indicator = PanoramaOcclusion.indicatorPoints(layout: layout, viewportWidth: size.width, height: size.height)
                let former = PanoramaOcclusion.formerIndicatorPoints(layout: layout, viewportWidth: size.width, height: size.height)
                var positions = 0, indicatorCovered = 0, formerCovered = 0, titleCovered = 0, titleRays = 0, titlesCut = 0, titlesShown = 0, positionsWithoutTitle = 0
                var firstIndicator = "", firstFormer = "", firstTitle = "", firstCut = ""
                for offset in stride(from: CGFloat(0), through: maximum, by: 20) + (maximum.truncatingRemainder(dividingBy: 20) == 0 ? [] : [maximum]) {
                    positions += 1
                    let panels = PanoramaOcclusion.panels(layout: layout, offset: offset, viewportWidth: size.width, height: size.height, count: count)
                    let titles = PanoramaOcclusion.titlePoints(layout: layout, panels: panels, offset: offset, viewportWidth: size.width)
                    for eye in eyes {
                        for point in indicator {
                            if let blocker = PanoramaOcclusion.blocker(of: point, eye: eye, panels: panels) {
                                indicatorCovered += 1
                                if firstIndicator.isEmpty { firstIndicator = String(format: "offset %.0f, eye %.0f,%.0f,%.0f, point x %.0f by column %d", Double(offset), eye.x, eye.y, eye.z, point.x, blocker) }
                            }
                        }
                        for point in former where PanoramaOcclusion.blocker(of: point, eye: eye, panels: panels) != nil {
                            formerCovered += 1
                            if firstFormer.isEmpty { firstFormer = String(format: "offset %.0f, eye %.0f,%.0f,%.0f, point x %.0f", Double(offset), eye.x, eye.y, eye.z, point.x) }
                        }
                        for (index, point) in titles {
                            titleRays += 1
                            if let blocker = PanoramaOcclusion.blocker(of: point, eye: eye, panels: panels, excluding: index) {
                                titleCovered += 1
                                if firstTitle.isEmpty { firstTitle = String(format: "offset %.0f, eye %.0f,%.0f,%.0f, title %d by column %d", Double(offset), eye.x, eye.y, eye.z, index, blocker) }
                            }
                        }
                    }
                    // Each title shown: its capsule's ends, as the window draws them, inside the window by the margin.
                    var shownHere = 0
                    for panel in panels {
                        let midX = layout.columnMinX(panel.index) + layout.columnWidth / 2 - offset
                        let placement = layout.titlePlacement(columnMidX: midX, viewportWidth: size.width)
                        guard placement.opacity > 0 else { continue }
                        shownHere += 1
                        titlesShown += 1
                        let half = Double(layout.titleWidth) / 2
                        // As laid out, and as seen from eyes straight in front at each distance, onto the window.
                        let ends = [panel.point(u: Double(placement.offset) - half, y: 0), panel.point(u: Double(placement.offset) + half, y: 0)]
                        let middle = Double(size.width) / 2
                        for eye in [nil, 1000.0, 1550, 2200] as [Double?] {
                            let seen = ends.map { point in eye.map { middle + (point.x - middle) * $0 / ($0 - point.z) } ?? point.x }
                            if seen[0] < Double(layout.titleMargin) - 0.5 || seen[1] > Double(size.width - layout.titleMargin) + 0.5 {
                                titlesCut += 1
                                if firstCut.isEmpty { firstCut = String(format: "offset %.0f, title %d from x %.1f to %.1f %@", Double(offset), panel.index, seen[0], seen[1], eye.map { String(format: "seen from %.0f", $0) } ?? "as laid out") }
                            }
                        }
                    }
                    if shownHere == 0 { positionsWithoutTitle += 1 }
                }
                let window = String(format: "%.0fx%.0f, %d tabs, %d offsets, %d eyes", size.width, size.height, count, positions, eyes.count)
                check("occlusion-indicator-\(variant)", indicatorCovered == 0,
                      detail: "\(window), \(indicator.count) points: \(indicatorCovered) rays blocked\(firstIndicator.isEmpty ? "" : ", first at \(firstIndicator)")")
                check("occlusion-titles-\(variant)", titleCovered == 0 && titleRays > 0,
                      detail: "\(window): \(titleRays) rays to titles, \(titleCovered) blocked\(firstTitle.isEmpty ? "" : ", first at \(firstTitle)")")
                check("title-inside-\(variant)", titlesCut == 0 && positionsWithoutTitle == 0,
                      detail: "\(window): \(titlesShown) titles shown, \(titlesCut) past the margin\(firstCut.isEmpty ? "" : ", first at \(firstCut)"), \(positionsWithoutTitle) offsets with no title")
                // The check's own check: on the curve the former bar must be found covered; flat, nothing stands
                // in front of anything.
                if isCurved && count > 1 {
                    check("occlusion-former-indicator-covered-\(variant)", formerCovered > 0,
                          detail: "\(window): the bar as 8f66e03 placed it, \(formerCovered) rays blocked\(firstFormer.isEmpty ? "" : ", first at \(firstFormer)")")
                } else {
                    log("[script] occlusion \(variant): the bar as 8f66e03 placed it, \(formerCovered) rays blocked")
                }
            }
        }
    }

    /// A view a hit test found, and the column whose page it is part of, if any.
    private static func describeHit(_ view: UIView, in window: TabWindowModel) -> String {
        let owner = window.tabs.firstIndex { tab in tab.pageView.map { view === $0 || view.isDescendant(of: $0) } ?? false }
        return "\(type(of: view))" + (owner.map { " of column \($0)" } ?? "")
    }

    /// Every live column of the window's row against the curve, as check-curve describes. UIKit's conversion of a
    /// point through a turned layer drops the depth, so a column turned by an angle spans its width times the cosine.
    private static func checkCurve(of window: TabWindowModel, layout: PanoramaLayout) {
        guard window.isPanorama else { return check("curve", false, detail: "not in panorama") }
        let scroll = window.panoramaScrollState
        for (index, browser) in window.tabs.enumerated() where window.isShowing(browser) {
            let name = "curve-\(index)"
            guard let view = browser.pageView, let uiWindow = view.window else {
                check(name, false, detail: "no page view in a window")
                continue
            }
            let pose = layout.pose(of: index, offset: scroll.offset, viewportWidth: scroll.viewportWidth)
            let middleX = layout.columnMinX(index) + layout.columnWidth / 2 - scroll.offset + pose.dx
            let y = view.bounds.midY
            let left = view.convert(CGPoint(x: 0, y: y), to: uiWindow)
            let right = view.convert(CGPoint(x: view.bounds.width, y: y), to: uiWindow)
            let middle = view.convert(CGPoint(x: view.bounds.midX, y: y), to: uiWindow)
            let span = right.x - left.x
            let expectedSpan = layout.columnWidth * CGFloat(cos(pose.angle))
            let isPlaced = abs(middle.x - middleX) <= 4 && abs(span - expectedSpan) <= 4
            // The hit test is at the middle, or for a column the window's edge cuts, at the point of the page nearest
            // its middle that is inside the window.
            let inside = uiWindow.bounds.insetBy(dx: 20, dy: 20)
            let probe = stride(from: CGFloat(0), through: view.bounds.width, by: 10)
                .map { view.convert(CGPoint(x: $0, y: y), to: uiWindow) }
                .filter { inside.contains($0) }
                .min { abs($0.x - middle.x) < abs($1.x - middle.x) }
            let hit = probe.flatMap { uiWindow.hitTest($0, with: nil) }
            let reachesPage = hit.map { $0 === view || $0.isDescendant(of: view) } ?? false
            // The hit test must reach the page at its middle. A column the window's edge cuts is hit at the point of
            // it nearest its middle inside the window, which is logged and not held to: there visionOS 27 hit tests in
            // perspective, from an eye in front of the window, and 26 as UIKit's conversion does (docs/decisions.md).
            let isOnScreen = window.visiblePanoramaColumns.contains(index)
            let isMiddleInside = inside.contains(middle)
            check(name, isPlaced && (reachesPage || !isMiddleInside),
                  detail: String(format: "angle %.1f deg, %.0f pt forward, expected middle x %.0f and span %.0f; UIKit middle x %.0f span %.0f; hit at x %.0f %@",
                                 pose.angle * 180 / .pi, Double(pose.dz), Double(middleX), Double(expectedSpan), Double(middle.x), Double(span),
                                 Double(probe?.x ?? -1),
                                 (hit.map { reachesPage ? "the page (\(type(of: $0)))" : describeHit($0, in: window) } ?? (isOnScreen ? "nothing" : "nothing, off screen"))
                                    + (isMiddleInside ? "" : " (middle outside the window, not held to)")))
        }
    }

    /// Every column of the window's row, as check-columns describes.
    private static func checkColumns(of window: TabWindowModel, layout: PanoramaLayout) async {
        guard window.isPanorama else { return check("columns", false, detail: "not in panorama") }
        let visible = window.visiblePanoramaColumns
        let live = window.tabs.indices.filter { window.isShowing(window.tabs[$0]) }
        let liveSpan = (live.first ?? 0)...(live.last ?? -1)
        let isCapped = visible.allSatisfy { live.contains($0) } && live.count == liveSpan.count
            && live.count <= visible.count + 2 * layout.liveMargin
        check("columns-live", !visible.isEmpty && isCapped, detail: "\(window.tabs.count) columns, on screen \(visible), live \(live)")
        for (index, browser) in window.tabs.enumerated() {
            guard let view = browser.pageView else {
                check("column-\(index)", false, detail: "no page view")
                continue
            }
            let name = "column-\(index)"
            if !window.isShowing(browser) {
                let state = await evaluate("return document.visibilityState;", browser: browser)
                // An unloaded tab has no page to ask.
                let isHiddenToPage = state == "hidden" || (browser.isUnloaded && state == nil)
                check(name, view.isHidden && isHiddenToPage, detail: "not live: view \(view.isHidden ? "hidden" : "shown"), page \(state ?? "no answer")")
                continue
            }
            // A column's size reaches the page a moment after the layout (PageUIView.layoutSubviews).
            func sized() -> Bool {
                abs(view.bounds.width - layout.columnWidth) <= 1 && abs(browser.engine.lastWidth - view.bounds.width) <= 1
                    && abs(browser.engine.lastHeight - view.bounds.height) <= 1
            }
            for _ in 0..<30 where !sized() {
                try? await Task.sleep(for: .milliseconds(100))
            }
            let before = view.presentedFrameCount
            let answer = await evaluate("document.documentElement.style.outline = (document.documentElement.style.outline ? '' : '1px solid rgba(0,0,0,0.01)'); return innerWidth + ' ' + innerHeight + ' ' + document.visibilityState;", browser: browser) ?? "no answer"
            for _ in 0..<30 where view.presentedFrameCount == before {
                try? await Task.sleep(for: .milliseconds(100))
            }
            let parts = answer.split(separator: " ")
            let pageWidth = parts.first.flatMap { Double($0) } ?? -1
            let isLaidOut = abs(pageWidth * browser.zoomLevel - layout.columnWidth) <= 2
            let isVisible = parts.count == 3 && parts[2] == "visible"
            let frames = view.presentedFrameCount - before
            let onScreen = view.window != nil && view.fadedAncestors().isEmpty
            check(name, sized() && isLaidOut && isVisible && frames > 0 && onScreen,
                  detail: String(format: "live: view %.0fx%.0f, engine %.0fx%.0f, page %@ at zoom %.1f, %ld new frames, %@", view.bounds.width, view.bounds.height,
                                 browser.engine.lastWidth, browser.engine.lastHeight, answer, browser.zoomLevel, frames,
                                 onScreen ? "on screen" : "hidden by \(view.fadedAncestors().joined(separator: ", "))"))
        }
    }

    /// The window the tab's page view is in, drawn, to Documents/<name>.png: the whole row of a panorama, which the
    /// simulator's fixed view may not take in.
    private static func snapshotWindow(of browser: Browser, name: String) {
        guard !name.isEmpty, name.count <= 64, name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else {
            return log("[script] refused the snapshot name \(name)")
        }
        guard let window = browser.pageView?.window else { return log("[script] the tab's page view is in no window") }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { context in
            UIColor.darkGray.setFill()
            context.fill(window.bounds)
            window.layer.render(in: context.cgContext)
        }
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let url = documents.appendingPathComponent("\(name).png")
        guard let data = image.pngData(), (try? data.write(to: url)) != nil else { return log("[script] cannot write \(url.path)") }
        log("[script] window snapshot \(Int(window.bounds.width))x\(Int(window.bounds.height)) to \(url.path)")
    }

    // A launch from the run scripts sets this to a secret of the run, and every line written here starts with it, so
    // that the scripts believe only those lines: anything else in the log, a page's console output among it, could say
    // "[check] PASS" too.
    private static let logNonce = ProcessInfo.processInfo.environment["LADYBIRD_AVP_LOG_NONCE"].flatMap { $0.isEmpty ? nil : $0 }

    /// Writes one line to the log. Lines often carry what a page chose (a title, an address, an answer), so the line
    /// is cut to a bounded length and anything that could start a line of its own, or move the terminal, is escaped.
    static func log(_ line: String) {
        let prefix = logNonce.map { "\($0) " } ?? ""
        FileHandle.standardError.write(Data((prefix + sanitized(line) + "\n").utf8))
    }

    static func sanitized(_ text: String, limit: Int = 1000) -> String {
        var result = ""
        var count = 0
        for scalar in text.unicodeScalars {
            if count >= limit {
                result += "... (cut)"
                break
            }
            let value = scalar.value
            if value < 0x20 || value == 0x7f || (0x80...0x9f).contains(value) || value == 0x2028 || value == 0x2029 {
                result += String(format: "\\u{%x}", value)
            } else {
                result.unicodeScalars.append(scalar)
            }
            count += 1
        }
        return result
    }

    private static func run(_ command: String, browser: Browser) async {
        var words = command.split(separator: " ", maxSplits: 1).map(String.init)
        let name = words.removeFirst()
        let rest = words.first ?? ""
        // Finite numbers only, within a range no command needs more than: "nan", "inf" or 1e300 in a script would
        // otherwise trap where a number becomes an Int.
        let numbers = rest.split(separator: " ").compactMap { Double($0) }.filter { $0.isFinite && abs($0) <= 1e7 }
        let engine = browser.engine
        switch name {
        case "wait":
            try? await Task.sleep(for: .milliseconds(max(0, Int(numbers.first ?? 0))))
        case "click":
            guard numbers.count == 2 else { return log("[script] click needs x y") }
            browser.pageView?.click(at: CGPoint(x: numbers[0], y: numbers[1]))
        case "scroll":
            guard let dy = numbers.first else { return log("[script] scroll needs dy") }
            let steps = min(max(1, Int(numbers.count > 1 ? numbers[1] : 10)), 1000)
            let point = CGPoint(x: 200, y: 200)
            for _ in 0..<steps {
                browser.pageView?.scroll(by: CGPoint(x: 0, y: dy / Double(steps)), at: point, phase: .changed)
                try? await Task.sleep(for: .milliseconds(16))
            }
            browser.pageView?.scroll(by: .zero, at: point, phase: .ended)
        case "fling":
            guard numbers.count == 2 else { return log("[script] fling needs dy velocity") }
            let point = CGPoint(x: 200, y: 200)
            for _ in 0..<10 {
                browser.pageView?.scroll(by: CGPoint(x: 0, y: numbers[0] / 10), at: point, phase: .changed)
                try? await Task.sleep(for: .milliseconds(16))
            }
            if browser.pageView?.startMomentum(velocity: CGPoint(x: 0, y: numbers[1]), at: point) != true {
                browser.pageView?.scroll(by: .zero, at: point, phase: .ended)
            }
        case "type":
            browser.pageView?.insertText(rest)
        case "key":
            let keys: [String: LBKey] = [
                "return": .return, "backspace": .backspace, "tab": .tab, "escape": .escape,
                "left": .left, "right": .right, "up": .up, "down": .down,
            ]
            guard let key = keys[rest] else { return log("[script] unknown key \(rest)") }
            engine.press(key)
        case "load":
            // "bundle:<path>" names a page inside the app, as START_URL does.
            if rest.hasPrefix("bundle:") {
                engine.loadInput(Bundle.main.bundleURL.appendingPathComponent(String(rest.dropFirst("bundle:".count))).absoluteString)
            } else {
                engine.loadInput(rest)
            }
        case "back":
            engine.goBack()
        case "forward":
            engine.goForward()
        case "reload":
            engine.reload()
        case "snapshot":
            snapshot(browser: browser, name: rest)
        case "check-frames-change":
            // check-frames-change <name> <x> <y> <width> <height>: whether the frames shown in that rectangle of the
            // page (points) change within 3 s, as a playing video's do.
            var parts = rest.split(separator: " ", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { return log("[script] check-frames-change needs a name and a rectangle") }
            let checkName = parts.removeFirst()
            let rectangle = parts[0].split(separator: " ").compactMap { Double($0) }.filter { $0.isFinite && abs($0) <= 1e5 }
            guard rectangle.count == 4 else { return log("[script] check-frames-change needs x y width height") }
            await checkFramesChange(checkName, CGRect(x: rectangle[0], y: rectangle[1], width: rectangle[2], height: rectangle[3]), browser: browser)
        case "log":
            log("[script] state: url=\(browser.url) title=\(browser.title) loading=\(browser.isLoading) back=\(browser.canGoBack) forward=\(browser.canGoForward) text-input=\(browser.isTextInputActive) dialog=\(String(describing: browser.dialog)) select=\(browser.selectOptions?.count ?? -1)")
        case "answer":
            guard let dialog = browser.dialog else { return log("[script] no dialog to answer") }
            browser.dialog = nil
            let accept = rest != "cancel"
            switch dialog {
            case .alert: engine.answerAlert()
            case .confirm: engine.answerConfirm(accept)
            case .prompt(_, let defaultText): engine.answerPrompt(accept ? defaultText : nil)
            }
        case "choose":
            guard let options = browser.selectOptions, let index = numbers.first.map(Int.init), options.indices.contains(index) else {
                return log("[script] no such choice")
            }
            browser.choose(options[index].identifier)
        case "tap":
            guard numbers.count == 2 else { return log("[script] tap needs x y") }
            browser.pageView?.tap(at: CGPoint(x: numbers[0], y: numbers[1]))
        case "wait-load":
            for _ in 0..<100 where browser.isLoading {
                try? await Task.sleep(for: .milliseconds(100))
            }
        case "js":
            let result = await evaluate(rest, browser: browser)
            log("[script] js => \(result ?? "nil (threw or no answer)")")
        case "check":
            var parts = rest.split(separator: " ", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { return log("[script] check needs a name and an expression") }
            let checkName = parts.removeFirst()
            let result = await evaluate("return String(\(parts[0]));", browser: browser)
            check(checkName, result == "true", detail: result ?? "nil")
        case "targets":
            await logTargets(browser: browser)
        case "check-targets":
            await checkTargets(expression: rest, browser: browser)
        case "tap-page":
            guard numbers.count == 2, let view = browser.pageView else { return log("[script] tap-page needs x y") }
            view.didInteract?()
            view.tap(at: CGPoint(x: numbers[0], y: numbers[1]))
        case "check-dialog-shown":
            for _ in 0..<20 where browser.dialog == nil {
                try? await Task.sleep(for: .milliseconds(100))
            }
            check("dialog-shown", browser.dialog != nil && browser.isSelected,
                  detail: "dialog \(browser.dialog.map { "up: \($0.message)" } ?? "none"), tab \(browser.isSelected ? "in front" : "not in front")")
        case "tap-target":
            let frames = browser.pageView?.shownTargetFrames ?? []
            guard let index = numbers.first.map(Int.init), frames.indices.contains(index) else {
                return log("[script] no target \(rest); \(frames.count) shown")
            }
            let frame = frames[index]
            log("[script] tapping target \(index) at \(describe(frame))")
            browser.pageView?.tap(at: CGPoint(x: frame.midX, y: frame.midY))
        case "pinch":
            guard let view = browser.pageView, let scale = numbers.first else { return log("[script] pinch needs a scale") }
            let focus = numbers.count >= 3 ? CGPoint(x: numbers[1], y: numbers[2]) : CGPoint(x: view.bounds.midX, y: view.bounds.midY)
            view.beginPinch(at: focus)
            for step in 1...10 {
                view.changePinch(scale: 1 + (scale - 1) * Double(step) / 10)
                try? await Task.sleep(for: .milliseconds(16))
            }
            view.endPinch(scale: scale)
        case "zoom":
            switch rest {
            case "in": browser.zoomIn()
            case "out": browser.zoomOut()
            case "reset": browser.resetZoom()
            default: log("[script] zoom in, out or reset")
            }
        case "zoom-picker":
            browser.isZoomPickerShown = rest == "open"
            try? await Task.sleep(for: .milliseconds(800))
        case "zoom-pick":
            for index in numbers.map({ Int($0) }) {
                ZoomPicker.choose(index, for: browser)
                try? await Task.sleep(for: .milliseconds(300))
            }
        case "check-zoom":
            let expected = (numbers.first ?? -1) / 100
            for _ in 0..<30 where abs(browser.zoomLevel - expected) > 0.001 {
                try? await Task.sleep(for: .milliseconds(100))
            }
            check("zoom-\(rest)", abs(browser.zoomLevel - expected) <= 0.001, detail: "zoom \(browser.zoomLevel)")
        case "controls":
            log("[script] controls: \(browser.controls.map { "\($0.label)\($0.isEnabled ? "" : " (disabled)")" }.joined(separator: ", "))")
        case "press":
            guard let control = browser.controls.first(where: { $0.label == rest }) else {
                return check("press \(rest)", false, detail: "no control with that label")
            }
            guard control.isEnabled else {
                return check("press \(rest)", false, detail: "the control is disabled")
            }
            log("[script] pressed \(rest)")
            control.perform()
        case "address":
            // The address field's own submit: the field itself is in the ornament, out of a script's reach.
            // "#name" stands for the page's own address with that fragment, which a script cannot know beforehand.
            let text = rest.hasPrefix("#") ? (browser.url.split(separator: "#", maxSplits: 1).first.map(String.init) ?? "") + rest : rest
            log("[script] address: \(text)")
            browser.open(text)
        case "resign-keyboard":
            // What the address field taking the keyboard does to the page view, short of the field itself.
            browser.pageView?.resignFirstResponder()
            logKeyboard(browser: browser)
        case "focus-address":
            // The ornament's own field, focused through its focus state, as a tap on it focuses it.
            browser.addressFocusRequests += 1
            try? await Task.sleep(for: .milliseconds(500))
            logKeyboard(browser: browser)
        case "keyboard":
            logKeyboard(browser: browser)
        case "check-keyboard":
            // Who has the keyboard: "page" (the page view, with the address field unfocused) or "address".
            let pageHasIt = browser.pageView?.isFirstResponder == true && !browser.isAddressFieldFocused
            let holder = browser.isAddressFieldFocused ? "address" : (pageHasIt ? "page" : "nobody")
            check("keyboard-with-\(rest)", holder == rest, detail: "the keyboard is with \(holder)")
        case "check-control":
            // check-control <label> <on|off>: the ornament's toggle with that label, and whether it is on.
            let parts = rest.split(separator: " ")
            let state = parts.last.map(String.init) ?? ""
            let label = parts.dropLast().joined(separator: " ")
            guard let control = browser.controls.first(where: { $0.label == label }) else {
                return check("control \(label)", false, detail: "no control with that label")
            }
            check("control \(label) \(state)", control.isOn == (state == "on"), detail: control.isOn.map { $0 ? "on" : "off" } ?? "not a toggle")
        case "check-dictation":
            checkDictation()
        case "address-bar":
            // What dictating into the address field and the field's Go do: the text set in the field as dictation
            // sets it, reported to the bar's delegate, then the search button, through the bar itself.
            let bars = TextDragGuard.GuardView.windows.allObjects.flatMap { allSubviews(of: $0).compactMap { $0 as? UISearchBar } }
            guard let bar = bars.first else { return check("address-bar", false, detail: "no address bar in the ornaments") }
            // "#name" is the page's own address with that fragment, as for address.
            let text = rest.hasPrefix("#") ? (browser.url.split(separator: "#", maxSplits: 1).first.map(String.init) ?? "") + rest : rest
            bar.text = text
            bar.delegate?.searchBar?(bar, textDidChange: text)
            check("address-bar-text", browser.addressText == text, detail: "the tab's address text is \(browser.addressText)")
            bar.delegate?.searchBarSearchButtonClicked?(bar)
            log("[script] address bar submitted: \(text)")
        case "keyboard-insert":
            // What the system keyboard does with typed or dictated text: it sends it to the first responder as
            // UIKeyInput's insertText. Found as the keyboard finds it, not through the tab's page view.
            guard let responder = firstResponder(in: browser.pageView?.window), let input = responder as? UIKeyInput else {
                return check("keyboard-insert", false, detail: "no first responder that takes key input in the page's window")
            }
            let isPage = responder === browser.pageView
            log("[script] keyboard-insert to \(type(of: responder))\(isPage ? ", the page view" : "")")
            check("keyboard-insert-to-page", isPage, detail: "\(type(of: responder))")
            input.insertText(rest)
        case "dictate", "dictate-live", "text-replace", "text-select", "check-text-input":
            await runTextInputCommand(name, argument: rest, numbers: numbers, browser: browser)
        case "check-preview-settled":
            let showing = browser.pageView?.isShowingZoomPreview ?? true
            check("preview-settled", !showing, detail: showing ? "the frame is still scaled" : "the frame is shown as drawn")
        case "check-target-count-at-least":
            _ = await freshTargets(browser: browser)
            let shown = browser.pageView?.shownTargetFrames.count ?? -1
            let expected = numbers.first.map(Int.init) ?? 1
            check("target-count-at-least-\(expected)", shown >= expected, detail: "\(shown) views shown")
        case "check-target-count":
            // Asks the page again, then counts the views on screen.
            _ = await freshTargets(browser: browser)
            let shown = browser.pageView?.shownTargetFrames.count ?? -1
            let expected = numbers.first.map(Int.init) ?? -1
            check("target-count-\(expected)", shown == expected, detail: "\(shown) views shown, pool of \(browser.pageView?.targetViewPoolSize ?? -1)")
        default:
            log("[script] unknown command \(name)")
        }
    }

    /// The page view as a text input, as the commands above describe.
    private static func runTextInputCommand(_ name: String, argument: String, numbers: [Double], browser: Browser) async {
        guard let responder = firstResponder(in: browser.pageView?.window), let input = responder as? UITextInput else {
            return check(name, false, detail: "no first responder that is a text input in the page's window")
        }
        guard responder === browser.pageView, let view = browser.pageView else {
            return check(name, false, detail: "the first responder is \(type(of: responder)), not the page view")
        }
        switch name {
        case "dictate":
            let placeholder = input.insertDictationResultPlaceholder
            let frame = input.frame?(forDictationResultPlaceholder: placeholder) ?? .null
            log("[script] dictation placeholder at \(describe(frame))")
            try? await Task.sleep(for: .milliseconds(300))
            input.removeDictationResultPlaceholder?(placeholder, willInsertResult: true)
            input.insertDictationResult?([ScriptDictationPhrase(argument)])
            input.dictationRecordingDidEnd?()
        case "dictate-live":
            for step in argument.split(separator: "|").map(String.init) {
                input.setMarkedText(step, selectedRange: NSRange(location: (step as NSString).length, length: 0))
                try? await Task.sleep(for: .milliseconds(150))
            }
            input.unmarkText()
        case "text-replace":
            let words = argument.split(separator: " ", maxSplits: 2).map(String.init)
            guard numbers.count >= 2, words.count >= 2, numbers[0] >= 0, numbers[1] >= 0 else { return log("[script] text-replace needs start length [text]") }
            let start = Int(numbers[0]), length = Int(numbers[1])
            guard let from = input.position(from: input.beginningOfDocument, offset: start),
                  let to = input.position(from: from, offset: length), let range = input.textRange(from: from, to: to) else {
                return check("text-replace", false, detail: "\(start)+\(length) is outside the mirror of \(view.textInput.mirror.length)")
            }
            input.replace(range, withText: words.count > 2 ? words[2] : "")
        case "text-select":
            guard numbers.count == 2, numbers[0] >= 0, numbers[1] >= 0,
                  let from = input.position(from: input.beginningOfDocument, offset: Int(numbers[0])),
                  let to = input.position(from: from, offset: Int(numbers[1])) else { return log("[script] text-select needs start length within the mirror") }
            input.selectedTextRange = input.textRange(from: from, to: to)
            try? await Task.sleep(for: .milliseconds(300))
        case "check-text-input":
            try? await Task.sleep(for: .milliseconds(200))
            for _ in 0..<30 where view.textInput.isSettling {
                try? await Task.sleep(for: .milliseconds(100))
            }
            let mirror = view.textInput.mirror
            let answer = await evaluate("const e = document.activeElement; return e && 'value' in e ? JSON.stringify([e.value, e.selectionStart, e.selectionEnd]) : 'none';", browser: browser) ?? "no answer"
            guard let data = answer.data(using: .utf8), let parts = try? JSONSerialization.jsonObject(with: data) as? [Any], parts.count == 3,
                  let value = parts[0] as? String, let start = parts[1] as? Int, let end = parts[2] as? Int else {
                return check("text-input", false, detail: "the page's focused field: \(answer)")
            }
            let field = value as NSString
            let window = NSRange(location: mirror.base, length: mirror.length)
            let isMirrored = mirror.isEnabled && NSMaxRange(window) <= field.length && field.substring(with: window) == mirror.text
                && mirror.base + mirror.selection.location == start && mirror.base + NSMaxRange(mirror.selection) == end
            let shown = field.length > 60 ? "\(field.length) code units" : "\"\(value)\""
            check("text-input", isMirrored && (argument.isEmpty || argument == "-" || value == argument),
                  detail: "page \(shown), selection \(start)..\(end); mirror \(mirror.length) code units from \(mirror.base), selection \(mirror.selection.location)+\(mirror.selection.length), marked \(mirror.marked.map { "\($0.location)+\($0.length)" } ?? "none"), \(view.textInput.refusedReports) reports turned down")
        default:
            break
        }
    }

    /// Whether the tab's page is on screen in its window and painting there: on the headset a tab moved into another
    /// window showed only the window's glass, with its frames still arriving, until a tab switch.
    private static func checkPageShown(_ browser: Browser, name: String) async {
        // A move settles over a few turns of the run loop: SwiftUI places the views, and a window left empty closes.
        try? await Task.sleep(for: .milliseconds(600))
        guard let view = browser.pageView, let model = browser.window else {
            return check(name, false, detail: "the tab has no page view or no window")
        }
        // A fade under way ends; one that never ends is what the headset showed, the page left as the window's glass.
        func fadedBy() -> [String] { view.fadedAncestors() }
        let start = Date()
        var hiddenBy = fadedBy()
        for _ in 0..<50 where !hiddenBy.isEmpty {
            try? await Task.sleep(for: .milliseconds(100))
            hiddenBy = fadedBy()
        }
        let settled = Int(Date().timeIntervalSince(start) * 1000)
        // The view's window must be its tab window's: the one its sibling tabs' views are in, and no other window's.
        let siblings = model.tabs.filter { $0 !== browser }.compactMap { $0.pageView?.window }
        let others = Tabs.shared.windows.filter { $0 !== model }.flatMap(\.tabs).compactMap { $0.pageView?.window }
        let window = view.window
        let inOwnWindow = window != nil && siblings.allSatisfy { $0 === window } && !others.contains { $0 === window }
        let scene = window?.windowScene.map { "\($0.activationState.rawValue)" } ?? "none"
        // A change to the page, which WebContent paints and hands the view.
        let before = view.presentedFrameCount
        _ = await evaluate("document.documentElement.style.outline = (document.documentElement.style.outline ? '' : '1px solid rgba(0,0,0,0.01)'); return '';", browser: browser)
        for _ in 0..<30 where view.presentedFrameCount == before {
            try? await Task.sleep(for: .milliseconds(100))
        }
        let newFrames = view.presentedFrameCount - before
        // The window drawn, at points across the view, against the frame's own pixels there: a view out of the window,
        // faded out or under something does not show them. Most must match: a control drawn over the page may differ.
        var sample = "no sample"
        var samplesFrame = false
        if let window, let frame = view.shownFrame, view.bounds.width > 1 {
            let scale = Double(frame.width) / view.bounds.width
            var matches = 0
            var described: [String] = []
            let points = [(0.25, 0.25), (0.75, 0.25), (0.5, 0.5), (0.25, 0.75), (0.75, 0.75)].map {
                CGPoint(x: view.bounds.width * $0.0, y: min(view.bounds.height, Double(frame.height) / scale) * $0.1)
            }
            for point in points {
                let drawn = pixel(of: window.layer, at: view.convert(point, to: window), scale: scale)
                let own = pixel(of: frame, at: CGPoint(x: point.x * scale, y: point.y * scale))
                if drawn[3] > 200 && zip(drawn.prefix(3), own.prefix(3)).allSatisfy({ abs(Int($0) - Int($1)) <= 8 }) {
                    matches += 1
                }
                described.append("\(drawn.prefix(3).map(String.init).joined(separator: ","))/\(own.prefix(3).map(String.init).joined(separator: ","))")
            }
            samplesFrame = matches >= 4
            sample = "\(matches) of \(points.count) points show the frame (window/frame: \(described.joined(separator: " ")))"
        }
        var chain: [String] = []
        var ancestor = view.superview
        while let current = ancestor, chain.count < 4 {
            chain.append("\(type(of: current))")
            ancestor = current.superview
        }
        let passed = window != nil && hiddenBy.isEmpty && inOwnWindow && newFrames > 0 && samplesFrame
        check(name, passed, detail: "window \(window != nil ? "set" : "none"), own window \(inOwnWindow), scene state \(scene), hidden by \(hiddenBy.isEmpty ? "nothing (settled in \(settled) ms)" : hiddenBy.joined(separator: ", ") + " after 5 s"), \(newFrames) new frames, \(sample), superviews \(chain.isEmpty ? "none" : chain.joined(separator: " < "))")
    }

    /// One pixel of a layer as drawn at a scale, RGBA: at the frame's own scale, so that text in it is drawn as sharp as in
    /// the frame and its edges compare.
    private static func pixel(of layer: CALayer, at point: CGPoint, scale: Double) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: 4)
        data.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            // UIKit's coordinates, flipped, with the point at the context's one pixel.
            context.translateBy(x: -point.x * scale, y: point.y * scale + 1)
            context.scaleBy(x: scale, y: -scale)
            layer.render(in: context)
        }
        return data
    }

    private static func pixel(of image: CGImage, at point: CGPoint) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: 4)
        data.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            // The image's top left is its first row; CGContext's origin is the bottom left.
            context.draw(image, in: CGRect(x: -point.x, y: point.y + 1 - Double(image.height), width: Double(image.width), height: Double(image.height)))
        }
        return data
    }

    private static func logKeyboard(browser: Browser) {
        let view = browser.pageView
        log("[script] keyboard: page view first responder \(view?.isFirstResponder ?? false), its window key \(view?.window?.isKeyWindow ?? false)")
    }

    private static func evaluate(_ body: String, browser: Browser) async -> String? {
        await withCheckedContinuation { continuation in
            browser.engine.evaluate(functionBody: body) { continuation.resume(returning: $0) }
        }
    }

    /// Every view in the app's windows, ornaments included, that a hold and a pull could lift something out of: the
    /// views with a drag interaction, and the text fields, whose text drags on its own unless it is turned off. A
    /// text field that would let its text go is a failure: in the ornament that is the address field, and a hold
    /// near the tabs then lifts the page's address instead of the tab.
    private static func checkDragSources() {
        var draggableTextFields: [String] = []
        var textFieldCount = 0
        var interactions: [String] = []
        func walk(_ view: UIView) {
            for case let drag as UIDragInteraction in view.interactions {
                interactions.append("\(type(of: view))\(drag.isEnabled ? "" : " (off)")")
            }
            if let field = view as? UITextField {
                textFieldCount += 1
                if field.textDragInteraction?.isEnabled == true {
                    draggableTextFields.append("'\(sanitized(field.text ?? "", limit: 60))'")
                }
            }
            for subview in view.subviews {
                walk(subview)
            }
        }
        var windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        // The ornaments' windows are not among their scenes' (TextDragGuard).
        for window in TextDragGuard.GuardView.windows.allObjects where !windows.contains(window) {
            windows.append(window)
        }
        for window in windows {
            walk(window)
        }
        log("[script] drag interactions on: \(interactions.isEmpty ? "none" : interactions.joined(separator: ", "))")
        check("text-fields-do-not-drag", textFieldCount > 0 && draggableTextFields.isEmpty,
              detail: "\(textFieldCount) text fields, text drag on in \(draggableTextFields.isEmpty ? "none" : draggableTextFields.joined(separator: ", "))")
    }

    private static func check(_ name: String, _ passed: Bool, detail: String) {
        log("[check] \(passed ? "PASS" : "FAIL") \(name): \(detail)")
    }

    private static func describe(_ rect: CGRect) -> String {
        String(format: "%.0f,%.0f %.0fx%.0f", rect.minX, rect.minY, rect.width, rect.height)
    }

    private static func freshTargets(browser: Browser) async -> PageTargetReport? {
        guard let view = browser.pageView else { return nil }
        return await withCheckedContinuation { continuation in
            view.targets.refresh { continuation.resume(returning: $0) }
        }
    }

    private static func logTargets(browser: Browser) async {
        guard let report = await freshTargets(browser: browser) else { return log("[script] targets: no answer") }
        let shown = browser.pageView?.shownTargetFrames ?? []
        log("[script] targets: \(report.elementCount) elements, \(report.targets.count) boxes, \(shown.count) views shown, page took \(String(format: "%.1f", report.pageMilliseconds)) ms")
        for (index, frame) in shown.prefix(40).enumerated() {
            let element = report.targets.indices.contains(index) ? "\(report.targets[index].element)" : "?"
            log("[script]   target \(index): \(describe(frame)) element \(element)")
        }
    }

    // The page lists the boxes it expects with its own code, which counts differently from the collector; every box
    // must have a target view over its centre, and the two counts must agree.
    private static func checkTargets(expression: String, browser: Browser) async {
        struct Expected: Decodable {
            var ratio: Double
            var boxes: [[Double]]
        }
        guard let report = await freshTargets(browser: browser) else { return check("targets", false, detail: "no answer from the collector") }
        guard let json = await evaluate("return JSON.stringify(\(expression));", browser: browser),
              let expected = try? JSONDecoder().decode(Expected.self, from: Data(json.utf8)),
              let view = browser.pageView else {
            return check("targets", false, detail: "no answer from the page's own list")
        }
        let shown = view.shownTargetFrames
        let pointsPerCSSPixel = expected.ratio / view.pixelsPerPoint
        var missing: [String] = []
        for box in expected.boxes where box.count == 4 {
            let centre = CGPoint(x: (box[0] + box[2] / 2) * pointsPerCSSPixel, y: (box[1] + box[3] / 2) * pointsPerCSSPixel)
            if !shown.contains(where: { $0.contains(centre) }) {
                missing.append(String(format: "%.0f,%.0f", centre.x, centre.y))
            }
        }
        log("[script] targets: collector \(report.elementCount) elements in \(shown.count) views; the page counts \(expected.boxes.count); zoom \(browser.zoomLevel), devicePixelRatio \(expected.ratio)")
        check("targets", missing.isEmpty && report.elementCount == expected.boxes.count,
              detail: "collector \(report.elementCount), page \(expected.boxes.count), centres without a view: \(missing.isEmpty ? "none" : missing.joined(separator: " "))")
    }

    /// A digest of the pixels of one rectangle (points) of the frame the page view shows, or nil with none shown.
    private static func digestOfShownFrame(in rectangle: CGRect, browser: Browser) -> (digest: UInt64, size: CGSize)? {
        guard let view = browser.pageView, let frame = view.shownFrame, view.bounds.width > 0 else { return nil }
        let scale = CGFloat(frame.width) / view.bounds.width
        let pixels = CGRect(x: rectangle.minX * scale, y: rectangle.minY * scale, width: rectangle.width * scale, height: rectangle.height * scale)
            .integral.intersection(CGRect(x: 0, y: 0, width: frame.width, height: frame.height))
        guard !pixels.isEmpty, let cropped = frame.cropping(to: pixels) else { return nil }
        let width = cropped.width
        let height = cropped.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(cropped, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        // FNV-1a: enough to tell two frames apart.
        var digest: UInt64 = 0xcbf29ce484222325
        for byte in bytes {
            digest = (digest ^ UInt64(byte)) &* 0x100000001b3
        }
        return (digest, CGSize(width: width, height: height))
    }

    private static func checkFramesChange(_ name: String, _ rectangle: CGRect, browser: Browser) async {
        guard let first = digestOfShownFrame(in: rectangle, browser: browser) else {
            return check(name, false, detail: "no frame shown in \(describe(rectangle))")
        }
        var changes = 0
        var last = first.digest
        for _ in 0..<15 {
            try? await Task.sleep(for: .milliseconds(200))
            guard let next = digestOfShownFrame(in: rectangle, browser: browser) else { continue }
            if next.digest != last {
                changes += 1
                last = next.digest
            }
        }
        check(name, changes >= 2, detail: "\(changes) changes in 3 s over \(Int(first.size.width))x\(Int(first.size.height)) pixels")
    }

    private static func snapshot(browser: Browser, name: String) {
        // The name becomes a file name here and in the run scripts, which copy the file off by it.
        guard !name.isEmpty, name.count <= 64, name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else {
            return log("[script] refused the snapshot name \(name)")
        }
        guard let frame = browser.pageView?.shownFrame else { return log("[script] no frame shown yet") }
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let url = documents.appendingPathComponent("\(name).png")
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            return log("[script] cannot write \(url.path)")
        }
        CGImageDestinationAddImage(destination, frame, nil)
        if CGImageDestinationFinalize(destination) {
            log("[script] snapshot \(frame.width)x\(frame.height) to \(url.path)")
        }
    }
}

