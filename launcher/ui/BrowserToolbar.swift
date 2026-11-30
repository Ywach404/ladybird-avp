// ladybird-avp: the browser's controls, shown in an ornament above the window.
//
// One view per window, holding only that window's address text and focus, so that a window of its own per tab can
// carry its own copy of it.

import SwiftUI
import UIKit

struct BrowserToolbar: View {
    @Bindable var browser: Browser

    var body: some View {
        HStack(spacing: 8) {
            navigationButtons
            addressField
            zoomButtons
            ControlButton(control: browser.panoramaControl)
            if browser.window?.isPanorama == true {
                ControlButton(control: browser.panoramaWidthControl)
                ControlButton(control: browser.panoramaCurveControl)
            }
            ControlButton(control: browser.newWindowControl)
        }
        .padding(12)
        .glassBackgroundEffect(in: .capsule)
        .onChange(of: browser.url, initial: true) { old, url in
            // A tab coming to the front keeps what was typed in it; a navigation shows the new address.
            if !browser.isAddressFieldFocused && (old != url || browser.addressText.isEmpty) {
                browser.addressText = url
            }
        }
        .onAppear {
            UIScript.log("[ui] ornament shown")
        }
        .onChange(of: browser.isAddressFieldFocused) { _, isFocused in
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
        AddressBar(browser: browser, text: browser.addressText, focusRequests: browser.addressFocusRequests,
                   isFocused: browser.isAddressFieldFocused)
            .frame(minWidth: 360, idealWidth: 620, maxWidth: 720)
            .frame(height: 44)
            .hoverOutline(.rect(cornerRadius: 12))
            .background(TextDragGuard().allowsHitTesting(false))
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
        // A control that is on shows it as a toggle does, with its circle lit.
        .background {
            if control.isOn == true {
                Circle().fill(.tint.opacity(0.35))
            }
        }
        .hoverOutline(.circle)
        .disabled(!control.isEnabled)
        .help(control.label)
        .accessibilityValue(control.isOn.map { $0 ? "On" : "Off" } ?? "")
    }
}

/// Keeps the address field's text from being dragged out of it. UIKit lets a hold and a pull lift a text field's text
/// on its own, and the address field sits just under the tabs, so a hold meant for a tab that landed on the field
/// lifted the page's whole address instead. The field is the ornament's, which is not among its scene's windows, so
/// this view, in the same ornament, finds it from its own window; the window is also kept for a scripted check of
/// what in the app can be dragged (UIScript check-drag-sources).
struct TextDragGuard: UIViewRepresentable {
    func makeUIView(context: Context) -> GuardView {
        GuardView()
    }

    func updateUIView(_ view: GuardView, context: Context) {
        view.apply()
    }

    final class GuardView: UIView {
        /// The windows the ornaments are in.
        @MainActor static let windows = NSHashTable<UIWindow>.weakObjects()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            apply()
            // The field may be laid out after this view.
            DispatchQueue.main.async { [weak self] in self?.apply() }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            apply()
        }

        func apply() {
            guard let window else { return }
            Self.windows.add(window)
            Self.turnOffTextDrag(in: window)
        }

        private static func turnOffTextDrag(in view: UIView) {
            if let field = view as? UITextField, let drag = field.textDragInteraction, drag.isEnabled {
                drag.isEnabled = false
            }
            for subview in view.subviews {
                turnOffTextDrag(in: subview)
            }
        }
    }
}

/// The address field. A search bar's rather than a SwiftUI text field, for the one thing a text field lacks: the
/// system's look to dictate microphone in the field, as Safari's address field has on visionOS. A look at it and a
/// pinch dictate into the field with the system's own dictation, which needs no permission of the app's and works
/// without the keyboard up (docs/decisions.md, dictation). The keyboard's own microphone stays as well: nothing here
/// turns dictation off.
struct AddressBar: UIViewRepresentable {
    let browser: Browser
    /// Passed in, not read from the browser here, so that SwiftUI updates the bar when they change.
    let text: String
    let focusRequests: Int
    let isFocused: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(browser: browser, focusRequests: focusRequests)
    }

    func makeUIView(context: Context) -> UISearchBar {
        let bar = UISearchBar()
        bar.delegate = context.coordinator
        bar.placeholder = "Search or enter address"
        bar.searchBarStyle = .minimal
        bar.isLookToDictateEnabled = true
        let field = bar.searchTextField
        field.keyboardType = .URL
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.returnKeyType = .go
        field.accessibilityLabel = "Address"
        bar.text = text
        return bar
    }

    func updateUIView(_ bar: UISearchBar, context: Context) {
        let coordinator = context.coordinator
        coordinator.browser = browser
        // Set only when it differs, so that typing (which sets the tab's text) does not fight the field.
        if bar.text != text {
            bar.text = text
        }
        if coordinator.focusRequests != focusRequests {
            coordinator.focusRequests = focusRequests
            bar.searchTextField.becomeFirstResponder()
        } else if !isFocused && bar.searchTextField.isFirstResponder {
            // The page took the keyboard back.
            bar.searchTextField.resignFirstResponder()
        }
    }

    @MainActor
    final class Coordinator: NSObject, UISearchBarDelegate {
        var browser: Browser
        /// The focus requests already answered.
        var focusRequests: Int

        init(browser: Browser, focusRequests: Int) {
            self.browser = browser
            self.focusRequests = focusRequests
        }

        func searchBar(_ searchBar: UISearchBar, textDidChange text: String) {
            browser.addressText = text
        }

        func searchBarTextDidBeginEditing(_ searchBar: UISearchBar) {
            browser.isAddressFieldFocused = true
        }

        func searchBarTextDidEndEditing(_ searchBar: UISearchBar) {
            browser.isAddressFieldFocused = false
        }

        func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
            browser.open(searchBar.text ?? "")
            searchBar.resignFirstResponder()
        }
    }
}
