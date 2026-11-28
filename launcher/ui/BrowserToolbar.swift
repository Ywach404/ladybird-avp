// ladybird-avp: the browser's controls, shown in an ornament above the window.
//
// One view per window, holding only that window's address text and focus, so that a window of its own per tab can
// carry its own copy of it.

import SwiftUI

struct BrowserToolbar: View {
    @Bindable var browser: Browser
    @State private var address = ""
    @FocusState private var isAddressFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            navigationButtons
            addressField
            zoomButtons
            ControlButton(control: browser.newTabControl)
        }
        .padding(12)
        .glassBackgroundEffect(in: .capsule)
        .onChange(of: browser.url, initial: true) { _, url in
            if !isAddressFocused {
                address = url
            }
        }
        .onAppear {
            UIScript.log("[ui] ornament shown")
        }
        .onChange(of: browser.addressFocusRequests) {
            isAddressFocused = true
        }
        .onChange(of: browser.isAddressFieldFocused) { _, isFocused in
            if !isFocused {
                isAddressFocused = false
            }
        }
        .onChange(of: isAddressFocused) { _, isFocused in
            browser.isAddressFieldFocused = isFocused
            UIScript.log("[ui] address field focused: \(isFocused)")
        }
    }

    private var navigationButtons: some View {
        HStack(spacing: 4) {
            ForEach(browser.navigationControls) { control in
                ControlButton(control: control)
            }
        }
    }

    private var addressField: some View {
        TextField("Search or enter address", text: $address)
            .textFieldStyle(.roundedBorder)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.URL)
            .submitLabel(.go)
            .focused($isAddressFocused)
            .onSubmit {
                browser.open(address)
            }
            .frame(minWidth: 360, idealWidth: 620, maxWidth: 720)
            .accessibilityLabel("Address")
    }

    private var zoomButtons: some View {
        HStack(spacing: 4) {
            ControlButton(control: browser.zoomOutControl)
            Button(action: browser.actualSizeControl.perform) {
                Text(browser.zoomLevel, format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit()
                    .frame(minWidth: 56)
            }
            .accessibilityLabel(browser.actualSizeControl.label)
            .buttonBorderShape(.capsule)
            ControlButton(control: browser.zoomInControl)
        }
    }
}

private struct ControlButton: View {
    let control: BrowserControl

    var body: some View {
        Button(action: control.perform) {
            Label(control.label, systemImage: control.systemImage)
        }
        .labelStyle(.iconOnly)
        .buttonBorderShape(.circle)
        .disabled(!control.isEnabled)
        .help(control.label)
    }
}
