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
//
// Windows and their tabs; the commands above act on the script's current tab, the first window's at the start:
//   tab <n>                makes the n-th open tab of all windows (window by window, in tab bar order) the current one
//   check-tabs <n>         waits up to 10 s for n tabs to be open in all windows, then checks it
//   window <n>             makes the tab the n-th window (in the order they opened) shows the current one
//   check-windows <n>      waits up to 10 s for n windows to be open, then checks it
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
//   drag-drop <w> [by-item]  the drag is let go of on window w's page and its drop target takes it; "by-item" makes a
//                          drag item for the current tab and leaves no tab registered, so the drop reads the item
//   drag-end <move|cancel> the drag session ends with that operation
//   check-highlight <w> <on|off>  checks whether window w is lit for a dragged tab; "all off" checks every window
//   check-drag-preview     checks that a dragged tab's preview stays as small as a tab with a very long title
//   check-drag-sources     checks that no text field in the app's windows or ornaments lets its text be dragged (the
//                          address field under the tabs did), and logs the views that can start a drag
//   check-web-content <n>  waits up to 10 s for n WebContent threads to run, then checks it
//   use                    what using the current tab's window does (a tap, or the window coming to the front)
//   memory-guard <mb>      sets the memory guard's limit and runs it once now; logs the tab it unloaded, if any
//   check-unloaded <bool>  checks whether the current tab is unloaded

import Foundation
import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers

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
            tabs.windows[parts[0]].place(browser, at: parts[1])
            // A window left with no tab closes on the next turns of the run loop.
            try? await Task.sleep(for: .milliseconds(500))
            log("[script] dropped; the tab is in window \(browser.window.map { tabs.index(of: $0) } ?? -1)")
        case "drop-on-window":
            guard let browser = current, let number, tabs.windows.indices.contains(number) else {
                check("drop-on-window \(argument)", false, detail: "\(tabs.windows.count) windows open")
                return true
            }
            WindowDropDelegate.drop(browser, on: tabs.windows[number])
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
                        WindowDropDelegate.take(found, on: window, by: target)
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
                WindowDropDelegate.take(browser, on: window, by: target)
            }
        case "drag-end":
            guard let browser = current else { return true }
            tabs.dragSession(AnyHashable("script \(scriptSessionNumber)"), of: browser, phase: "ended with operation \(argument)",
                             event: .ended(isMove: argument == "move"))
            try? await Task.sleep(for: .milliseconds(300))
            log("[script] drag session ended; the tab is in window \(browser.window.map { tabs.index(of: $0) } ?? -1)")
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
        case "use":
            current?.userDidInteract()
        case "memory-guard":
            if let limit = Double(argument), limit > 0 {
                tabs.limitMegabytes = limit
            }
            let victim = tabs.checkMemory()
            log(String(format: "[script] memory guard at %.0f MB, footprint %.0f MB: %@", tabs.limitMegabytes, LBEngine.footprintMegabytes,
                       victim.map { "unloaded view \($0.engine.identifier)" } ?? "nothing unloaded"))
        case "check-unloaded":
            let expected = argument == "true"
            let actual = current?.isUnloaded ?? false
            check("unloaded-\(argument)", actual == expected, detail: "the tab is \(actual ? "" : "not ")unloaded")
        default:
            return false
        }
        return true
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
            engine.loadInput(rest)
        case "back":
            engine.goBack()
        case "forward":
            engine.goForward()
        case "reload":
            engine.reload()
        case "snapshot":
            snapshot(browser: browser, name: rest)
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
