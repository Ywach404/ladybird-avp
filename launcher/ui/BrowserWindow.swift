// ladybird-avp: the browser window: an address bar over the page.

import SwiftUI

struct BrowserWindow: View {
    @Bindable var browser: Browser
    @State private var address = ""
    @State private var promptText = ""
    @FocusState private var isAddressFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            PageView(browser: browser)
        }
        .onChange(of: browser.url) { _, url in
            if !isAddressFocused {
                address = url
            }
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

    private var toolbar: some View {
        HStack(spacing: 12) {
            Button { browser.engine.goBack() } label: { Image(systemName: "chevron.backward") }
                .disabled(!browser.canGoBack)
            Button { browser.engine.goForward() } label: { Image(systemName: "chevron.forward") }
                .disabled(!browser.canGoForward)
            Button {
                if browser.isLoading {
                    browser.engine.stopLoading()
                } else {
                    browser.engine.reload()
                }
            } label: {
                Image(systemName: browser.isLoading ? "xmark" : "arrow.clockwise")
            }
            TextField("Search or enter address", text: $address)
                .textFieldStyle(.roundedBorder)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .submitLabel(.go)
                .focused($isAddressFocused)
                .onSubmit {
                    let input = address.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !input.isEmpty {
                        browser.engine.loadInput(input)
                    }
                }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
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
