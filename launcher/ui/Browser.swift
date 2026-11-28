// ladybird-avp: the browser's state, as the engine reports it.

import Foundation
import Observation

@Observable
final class Browser: NSObject, LBEngineDelegate {
    var url = ""
    var title = ""
    var isLoading = false
    var canGoBack = false
    var canGoForward = false
    var isTextInputActive = false

    // What the page waits for the user to answer.
    var dialog: PageDialog?
    var selectOptions: [LBSelectOption]?

    // Frames go straight to the page view rather than through observed state, so that a frame does not make SwiftUI
    // look at the window again.
    @ObservationIgnored weak var pageView: PageUIView?
    @ObservationIgnored let engine = LBEngine.shared

    // The page the browser opens with: the start page in the bundle, unless the launch names another, as a URL or as
    // "bundle:<path>" for a page inside the app (the smoke pages), whose absolute path only the app knows.
    static var startURL: String {
        if let url = ProcessInfo.processInfo.environment["LADYBIRD_AVP_START_URL"], !url.isEmpty {
            if url.hasPrefix("bundle:") {
                return Bundle.main.bundleURL.appendingPathComponent(String(url.dropFirst("bundle:".count))).absoluteString
            }
            return url
        }
        return Bundle.main.url(forResource: "start", withExtension: "html", subdirectory: "start")?.absoluteString
            ?? "https://example.com/"
    }

    override init() {
        super.init()
        engine.delegate = self
    }

    func engineDidPresentFrame(_ frame: CGImage, scale: Double) {
        pageView?.show(frame, scale: scale)
    }

    func engineDidChangeURL(_ url: String) {
        self.url = url
    }

    func engineDidChangeTitle(_ title: String) {
        self.title = title
    }

    func engineDidChangeLoading(_ isLoading: Bool, canGoBack: Bool, canGoForward: Bool) {
        self.isLoading = isLoading
        self.canGoBack = canGoBack
        self.canGoForward = canGoForward
    }

    func engineDidChangeTextInputActive(_ isActive: Bool) {
        isTextInputActive = isActive
        pageView?.setKeyboardShown(isActive)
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
