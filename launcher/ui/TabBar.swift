// ladybird-avp: a window's tabs, in a row at the top of its ornament.
//
// In the ornament rather than in the window: the page keeps the whole window, as it does with the toolbar, and the
// tabs sit just above the address, where the eyes go to change page, as Safari's tab bar sits in its toolbar on
// visionOS. Each tab lights under the user's gaze, shows its icon and title, and has a close button; the row scrolls
// when the tabs do not fit, and keeps the tab in front in view. Dragging a tab out of the row makes a window of it
// where the system allows that, and the tab's menu has the same as Move to New Window.

import SwiftUI

struct TabBar: View {
    let window: TabWindowModel

    var body: some View {
        HStack(spacing: 8) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(window.tabs, id: \.id) { browser in
                            TabButton(browser: browser, isSelected: browser === window.selected, window: window)
                                .id(browser.id)
                        }
                    }
                    .padding(.horizontal, 4)
                }
                .onChange(of: window.selected?.id, initial: true) { _, id in
                    if let id {
                        withAnimation { proxy.scrollTo(id) }
                    }
                }
            }
            .frame(maxWidth: 1100)
            if let browser = window.selected {
                ControlButton(control: browser.newTabControl)
            }
        }
        .padding(8)
        .glassBackgroundEffect(in: .capsule)
    }
}

private struct TabButton: View {
    let browser: Browser
    let isSelected: Bool
    let window: TabWindowModel

    var body: some View {
        HStack(spacing: 6) {
            Group {
                if let favicon = browser.favicon {
                    Image(decorative: favicon, scale: 1)
                        .resizable()
                        .interpolation(.medium)
                } else {
                    Image(systemName: "globe")
                        .resizable()
                }
            }
            .frame(width: 16, height: 16)
            Text(label)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(minWidth: 60, maxWidth: 180, alignment: .leading)
            if browser.isUnloaded {
                Image(systemName: "moon.zzz")
                    .imageScale(.small)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Unloaded")
            }
            Button {
                window.close(browser)
            } label: {
                Image(systemName: "xmark")
                    .imageScale(.small)
            }
            .buttonStyle(.borderless)
            .buttonBorderShape(.circle)
            .accessibilityLabel("Close Tab")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(isSelected ? AnyShapeStyle(.thickMaterial) : AnyShapeStyle(.clear), in: .capsule)
        .contentShape(.capsule)
        .hoverEffect(.highlight)
        .onTapGesture {
            window.select(browser)
        }
        .contextMenu {
            Button("Move to New Window", systemImage: "macwindow.badge.plus") {
                window.moveToNewWindow(browser)
            }
            .disabled(window.tabs.count < 2)
            Button("Close Tab", systemImage: "xmark", role: .destructive) {
                window.close(browser)
            }
        }
        .draggable(Tabs.shared.dragValue(for: browser)) {
            Text(label)
                .padding(8)
                .glassBackgroundEffect()
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var label: String {
        if !browser.title.isEmpty {
            return browser.title
        }
        return URL(string: browser.url.isEmpty ? browser.initialURL : browser.url)?.host() ?? "New Tab"
    }
}
