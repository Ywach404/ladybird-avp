// ladybird-avp: the browser window: its tabs' pages, with the tab bar and the controls in an ornament.

import SwiftUI

struct BrowserWindow: View {
    let window: TabWindowModel
    @State private var promptText = ""

    var body: some View {
        // Every tab's page view stays in the window, the one the window shows on top: a tab switch swaps which page is
        // seen, and the others keep their frame, zoom, scroll and targets for when they come back. A hidden page takes
        // no taps and lights no targets.
        ZStack {
            ForEach(window.tabs, id: \.id) { browser in
                let isShown = browser === window.selected
                PageView(browser: browser)
                    .opacity(isShown ? 1 : 0)
                    .allowsHitTesting(isShown)
                    .accessibilityHidden(!isShown)
            }
        }
        // The controls float above the page in an ornament, as Safari's do: the tabs on top, then the toolbar of the
        // tab in front. Above rather than below: the address is where a look at a browser starts, and below the window
        // are the system's own window controls, which an ornament there would crowd.
        .ornament(attachmentAnchor: .scene(.top), contentAlignment: .bottom) {
            VStack(spacing: 8) {
                TabBar(window: window)
                if let browser = window.selected {
                    BrowserToolbar(browser: browser)
                        .id(browser.id)
                }
            }
            .padding(.bottom, 16)
        }
        .modifier(PageDialogs(browser: window.selected, promptText: $promptText))
        .task {
            if let browser = window.selected {
                UIScript.runIfRequested(browser: browser)
            }
        }
    }
}

/// The page's alert, confirm, prompt and select, for the tab in front: a tab in the background waits with its own
/// until it is brought to the front.
private struct PageDialogs: ViewModifier {
    let browser: Browser?
    @Binding var promptText: String

    func body(content: Content) -> some View {
        if let browser {
            content
                .alert(browser.title.isEmpty ? "This page says" : browser.title, isPresented: isShowingDialog(browser), presenting: browser.dialog) { dialog in
                    switch dialog {
                    case .alert:
                        Button("OK") { browser.engine.answerAlert() }
                    case .confirm:
                        Button("Cancel", role: .cancel) { browser.engine.answerConfirm(false) }
                        Button("OK") { browser.engine.answerConfirm(true) }
                    case .prompt(_, let defaultText):
                        TextField("", text: $promptText)
                            .onAppear { promptText = defaultText }
                        Button("Cancel", role: .cancel) { browser.engine.answerPrompt(nil) }
                        Button("OK") { browser.engine.answerPrompt(promptText) }
                    }
                } message: { dialog in
                    Text(dialog.message)
                }
                .sheet(isPresented: isShowingSelect(browser), onDismiss: browser.selectListDidClose) {
                    SelectList(options: browser.selectOptions ?? []) { identifier in
                        browser.choose(identifier)
                    }
                }
        } else {
            content
        }
    }

    private func isShowingDialog(_ browser: Browser) -> Binding<Bool> {
        Binding(get: { browser.dialog != nil }, set: { if !$0 { browser.dialog = nil } })
    }

    private func isShowingSelect(_ browser: Browser) -> Binding<Bool> {
        Binding(get: { browser.selectOptions != nil }, set: { if !$0 { browser.selectOptions = nil } })
    }
}

private struct SelectList: View {
    let options: [LBSelectOption]
    let choose: (Int) -> Void

    var body: some View {
        List(options, id: \.self) { option in
            Button {
                choose(option.identifier)
            } label: {
                HStack {
                    Text(option.label)
                    Spacer()
                    if option.isSelected {
                        Image(systemName: "checkmark")
                    }
                }
            }
            .disabled(!option.isEnabled)
        }
        .frame(minWidth: 360, minHeight: 300)
    }
}
