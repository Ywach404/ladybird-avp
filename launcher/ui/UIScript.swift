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

import Foundation
import ImageIO
import UniformTypeIdentifiers

@MainActor
enum UIScript {
    static func runIfRequested(browser: Browser) {
        guard let script = ProcessInfo.processInfo.environment["LADYBIRD_AVP_UI_SCRIPT"], !script.isEmpty else { return }
        Task { @MainActor in
            for command in script.split(separator: ";") {
                let trimmed = command.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty { continue }
                log("[script] \(trimmed)")
                await run(trimmed, browser: browser)
            }
            log("[script] done")
        }
    }

    static func log(_ line: String) {
        FileHandle.standardError.write(Data((line + "\n").utf8))
    }

    private static func run(_ command: String, browser: Browser) async {
        var words = command.split(separator: " ", maxSplits: 1).map(String.init)
        let name = words.removeFirst()
        let rest = words.first ?? ""
        let numbers = rest.split(separator: " ").compactMap { Double($0) }
        let engine = browser.engine
        switch name {
        case "wait":
            try? await Task.sleep(for: .milliseconds(Int(numbers.first ?? 0)))
        case "click":
            guard numbers.count == 2 else { return log("[script] click needs x y") }
            browser.pageView?.click(at: CGPoint(x: numbers[0], y: numbers[1]))
        case "scroll":
            guard let dy = numbers.first else { return log("[script] scroll needs dy") }
            let steps = max(1, Int(numbers.count > 1 ? numbers[1] : 10))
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
        default:
            log("[script] unknown command \(name)")
        }
    }

    private static func snapshot(browser: Browser, name: String) {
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
