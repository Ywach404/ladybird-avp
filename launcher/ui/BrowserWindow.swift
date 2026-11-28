// ladybird-avp: the browser window: the page, with its controls in an ornament.

import SwiftUI

struct BrowserWindow: View {
    @Bindable var browser: Browser
    @State private var promptText = ""

    var body: some View {
        // The page takes the whole window; the controls float above it in an ornament, as Safari's do. Above rather
        // than below: the address is where a look at a browser starts, and below the window are the system's own
        // window controls, which an ornament there would crowd.
        PageView(browser: browser)
            .ornament(attachmentAnchor: .scene(.top), contentAlignment: .bottom) {
                BrowserToolbar(browser: browser)
                    .padding(.bottom, 16)
            }
            .alert(browser.title.isEmpty ? "This page says" : browser.title, isPresented: isShowingDialog, presenting: browser.dialog) { dialog in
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
            .sheet(isPresented: isShowingSelect, onDismiss: browser.selectListDidClose) {
                SelectList(options: browser.selectOptions ?? []) { identifier in
                    browser.choose(identifier)
                }
            }
            .task {
                UIScript.runIfRequested(browser: browser)
            }
    }

    private var isShowingDialog: Binding<Bool> {
        Binding(get: { browser.dialog != nil }, set: { if !$0 { browser.dialog = nil } })
    }

    private var isShowingSelect: Binding<Bool> {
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
