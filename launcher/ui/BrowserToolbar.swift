// ladybird-avp: the browser's controls, shown in an ornament above the window.
//
// One view per window, holding only that window's address text and focus, so that a window of its own per tab can
// carry its own copy of it.

import SwiftUI

struct BrowserToolbar: View {
    @Bindable var browser: Browser
    @FocusState private var isAddressFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            navigationButtons
            addressField
            zoomButtons
            ControlButton(control: browser.newWindowControl)
        }
        .padding(12)
        .glassBackgroundEffect(in: .capsule)
        .onChange(of: browser.url, initial: true) { old, url in
            // A tab coming to the front keeps what was typed in it; a navigation shows the new address.
            if !isAddressFocused && (old != url || browser.addressText.isEmpty) {
                browser.addressText = url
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
        // NB: The text is the tab's, so what was typed and not yet sent stays with its tab across a switch.
        TextField("Search or enter address", text: $browser.addressText)
            .textFieldStyle(.roundedBorder)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.URL)
            .submitLabel(.go)
            .focused($isAddressFocused)
            .onSubmit {
                browser.open(browser.addressText)
            }
            .frame(minWidth: 360, idealWidth: 620, maxWidth: 720)
            .hoverOutline(.rect(cornerRadius: 12))
            .accessibilityLabel("Address")
    }

    private var zoomButtons: some View {
        HStack(spacing: 4) {
            ControlButton(control: browser.zoomOutControl)
            // A tap resets the zoom, as Safari's does; a hold opens the tick mark picker (ZoomPicker). A Button still
            // acts when the hold is let go of, so its action does nothing while the picker that hold opened is up.
            Button {
                guard !browser.isZoomPickerShown else { return }
                browser.actualSizeControl.perform()
            } label: {
                Text(browser.zoomLevel, format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit()
                    .frame(minWidth: 56)
            }
            .buttonBorderShape(.capsule)
            .hoverOutline(.capsule)
            .simultaneousGesture(LongPressGesture(minimumDuration: 0.4).onEnded { _ in
                UIScript.log("[ui] zoom picker opened")
                browser.isZoomPickerShown = true
            })
            .popover(isPresented: $browser.isZoomPickerShown) {
                ZoomPicker(browser: browser)
            }
            .accessibilityLabel(browser.actualSizeControl.label)
            .accessibilityAction(named: "Zoom Levels") { browser.isZoomPickerShown = true }
            ControlButton(control: browser.zoomInControl)
        }
    }
}

struct ControlButton: View {
    let control: BrowserControl

    var body: some View {
        Button(action: control.perform) {
            Label(control.label, systemImage: control.systemImage)
        }
        .labelStyle(.iconOnly)
        .buttonBorderShape(.circle)
        .hoverOutline(.circle)
        .disabled(!control.isEnabled)
        .help(control.label)
    }
}
