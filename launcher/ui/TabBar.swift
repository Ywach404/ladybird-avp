// ladybird-avp: a window's tabs, in a row at the top of its ornament.
//
// In the ornament rather than in the window: the page keeps the whole window, as it does with the toolbar, and the
// tabs sit just above the address, where the eyes go to change page, as Safari's tab bar sits in its toolbar on
// visionOS. Each tab lights under the user's gaze, shows its icon and title, and has a close button; the row scrolls
// when the tabs do not fit, and keeps the tab in front in view.
//
// One system drag does what Safari's tab bar does with a pinch and a pull: let go over a tab bar, the tab moves there
// (in its own window, or into another one), at the gap shown by a marker; let go anywhere else on another window, it
// goes in at the end of that window's bar (WindowDropDelegate); let go in space, the drag ends with no drop and the tab
// moves to a window of its own (TabDragEnd). The drag carries the tab and nothing else (Tabs.dragItem), so its preview
// is the small capsule below. The tab itself is a Button, so that the pinch, the hold for its menu, the gaze highlight and
// the drag all land on the whole capsule: before, only the close button was a control, and a hold anywhere else on
// the tab presumably reached the scroll view instead, which would be why the menu opened only near the X and a drag
// never lifted (to be confirmed on the headset).
//
// The end of a drag is known only from visionOS 27 (onDragSessionUpdated); below it, a tab let go of in space stays where
// it was, and the tab's menu has Move to New Window, which does the same.

import SwiftUI
import UniformTypeIdentifiers

struct TabBar: View {
    let window: TabWindowModel

    var body: some View {
        HStack(spacing: 8) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(window.tabs.enumerated()), id: \.element.id) { index, browser in
                            TabButton(browser: browser, index: index, isSelected: browser === window.selected, window: window)
                                .id(browser.id)
                        }
                    }
                    // Room inside the scroll view, which cuts off whatever is drawn past its bounds, for every tab's gaze
                    // highlight and the lift a drag gives it: without it the tabs sat flush with the bar's top and the
                    // highlight was cut on the headset. Clipping stays on (no scrollClipDisabled), since a row too long
                    // for the bar would otherwise draw past the glass and under the New Tab button.
                    .padding(.vertical, Self.highlightRoom)
                    .padding(.horizontal, Self.highlightRoom)
                }
                // A row that fits does not pan, so a pinch that moves a tab is the tab's drag and not the row's scroll.
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .onChange(of: window.selected?.id, initial: true) { _, id in
                    if let id {
                        withAnimation { proxy.scrollTo(id) }
                    }
                }
            }
            .frame(maxWidth: 1100)
            // Let go past the last tab, or on the bar's own glass: the end of the row.
            .onDrop(of: [.ladybirdTab], delegate: TabDropDelegate(window: window, position: { _ in window.tabs.count }, side: .constant(nil)))
            if let browser = window.selected {
                ControlButton(control: browser.newTabControl)
            }
        }
        // Less padding around the row than around the toolbar's controls, as the row carries its own room inside.
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .glassBackgroundEffect(in: .capsule)
    }

    /// The margin left around every tab inside the scroll view, for its highlight.
    static let highlightRoom: CGFloat = 8
}

private struct TabButton: View {
    let browser: Browser
    let index: Int
    let isSelected: Bool
    let window: TabWindowModel
    @State private var width: CGFloat = 0
    /// Which side of this tab a dragged tab would go in at, while one is over it.
    @State private var dropSide: HorizontalEdge?

    var body: some View {
        Button {
            window.select(browser)
        } label: {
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
            }
            // Room for the close button, which sits over the capsule rather than in the label: a button inside a
            // button's label gets none of its own taps. The capsule is as tall as the system's smallest comfortable
            // target, and the close button fits inside it, so neither highlight reaches past the tab.
            .padding(.leading, 14)
            .padding(.trailing, Self.closeSize + Self.closeInset + 2)
            .frame(height: Self.height)
            .background(isSelected ? AnyShapeStyle(.thickMaterial) : AnyShapeStyle(.clear), in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .buttonBorderShape(.capsule)
        .contentShape(.hoverEffect, .capsule)
        .hoverEffect(.highlight)
        .hoverOutline(.capsule)
        .contextMenu {
            Button("Move to New Window", systemImage: "macwindow.badge.plus") {
                window.moveToNewWindow(browser)
            }
            .disabled(window.tabs.count < 2)
            Button("Close Tab", systemImage: "xmark", role: .destructive) {
                window.close(browser)
            }
        }
        .onDrag {
            Tabs.shared.dragItem(for: browser)
        } preview: {
            TabDragPreview(label: label)
        }
        .modifier(TabDragEnd(browser: browser))
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(TabWindowModel.ornamentSpace)) } action: { frame in
            window.tabFrames[browser.id] = frame
        }
        .accessibilityLabel(label)
        .accessibilityValue(browser.isUnloaded ? "Unloaded" : "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityAction(named: "Close Tab") { window.close(browser) }
        .overlay(alignment: .trailing) {
            Button {
                window.close(browser)
            } label: {
                // A circle of a fixed size inside the tab: the borderless button this was took the system's 44 point
                // platter on a tab shorter than that, and its highlight was cut off at the top and bottom of the bar.
                Image(systemName: "xmark")
                    .imageScale(.small)
                    .frame(width: Self.closeSize, height: Self.closeSize)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .contentShape(.hoverEffect, .circle)
            .hoverEffect(.highlight)
            .hoverOutline(.circle)
            .padding(.trailing, Self.closeInset)
            .accessibilityLabel("Close Tab")
        }
        .overlay(alignment: dropSide == .trailing ? .trailing : .leading) {
            if dropSide != nil {
                Capsule()
                    .fill(.tint)
                    .frame(width: 3)
                    .padding(.vertical, 4)
                    .offset(x: dropSide == .trailing ? 5 : -5)
                    .allowsHitTesting(false)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onDrop(of: [.ladybirdTab], delegate: TabDropDelegate(window: window, position: { location in
            location.x < width / 2 ? index : index + 1
        }, side: $dropSide, width: width, name: "tab \(index)"))
    }

    static let height: CGFloat = 44
    /// The close button keeps the system's 44 point target, as a circle on the capsule's end cap: as tall as the tab,
    /// so its highlight stays inside the tab and the row's room.
    static let closeSize: CGFloat = 44
    static let closeInset: CGFloat = 0

    private var label: String {
        if !browser.title.isEmpty {
            return browser.title
        }
        return URL(string: browser.url.isEmpty ? browser.initialURL : browser.url)?.host() ?? "New Tab"
    }
}

/// What a dragged tab looks like under the pinch: as small as a tab, whatever the page's title, so that the drag leaves
/// the windows behind it in view.
struct TabDragPreview: View {
    let label: String

    var body: some View {
        Label(label, systemImage: "globe")
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: Self.labelWidth)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: .capsule)
    }

    /// The widest the label gets, about a tab's.
    static let labelWidth: CGFloat = 220
}

/// What happens when the tab's drag ends, which only visionOS 27 tells: a drag of this tab that nothing took moves the
/// tab to a window it was let go of over, or to a window of its own (Tabs.dragDidEnd). A drop on a tab bar or a window
/// is a move or a copy; a drag let go of over nothing is not, as the system cancels it. The session's state is the
/// app's (Tabs.dragSession), not this view's: a drop that moves the tab to another window takes this view away with it,
/// and the session under way is what names the dragged tab, even when no drag item was made for it (the headset showed
/// drags of a tab under way with no "drag started"). Each phase is logged once, for the headset's log.
private struct TabDragEnd: ViewModifier {
    let browser: Browser

    func body(content: Content) -> some View {
        if #available(visionOS 27.0, *) {
            content.onDragSessionUpdated { update in
                let event: Tabs.DragSessionEvent
                switch update.phase {
                case .active, .ending, .ended:
                    // Where the drag is, kept before the end is handled: the end picks the new window's side from it.
                    Tabs.shared.noteDragLocation(update.location, session: AnyHashable(update.id))
                default:
                    break
                }
                switch update.phase {
                case .active:
                    event = .underWay
                case .ended(let operation):
                    event = .ended(isMove: operation == .move || operation == .copy)
                default:
                    event = .other
                }
                Tabs.shared.dragSession(AnyHashable(update.id), of: browser, phase: "\(update.phase)", event: event)
            }
        } else {
            content
        }
    }
}

/// A tab of this app let go of over a tab bar: it goes in at the gap the pinch is nearest. The tab is the one the app
/// knows is dragged (Tabs.draggedTab), or else the one the drag's item names; a drag from anywhere else carries no tab
/// and is turned down. A tab of another window is offered as a copy, which a drag may always end with, rather than a
/// move, which is only for a drag whose session allows it: the headset ended every drag onto another window as a
/// cancel, with no drop, and a move the session did not allow would end so (inferred). Every call is logged once per
/// change, with the target's name, for the headset.
struct TabDropDelegate: DropDelegate {
    let window: TabWindowModel
    /// The gap before which the tab goes in, for where the drag is over the target.
    let position: (CGPoint) -> Int
    /// Which side of the target lights while the drag is over it (nil for a target that shows nothing).
    @Binding var side: HorizontalEdge?
    var width: CGFloat = 0
    /// The target, for the log: the bar's end or a tab.
    var name = "bar"

    private var target: String { "tab bar (\(name))" }

    func validateDrop(info: DropInfo) -> Bool {
        let isValid = info.hasItemsConforming(to: [.ladybirdTab])
        Tabs.shared.noteValidation(of: target, on: window, isValid: isValid)
        return isValid
    }

    func dropEntered(info: DropInfo) {
        Tabs.shared.drag(isOver: target, of: window)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        Tabs.shared.drag(isOver: target, of: window)
        side = info.location.x < width / 2 ? .leading : .trailing
        return DropProposal(operation: WindowDropDelegate.operation(onto: window))
    }

    func dropExited(info: DropInfo) {
        side = nil
        Tabs.shared.drag(left: target, of: window)
    }

    func performDrop(info: DropInfo) -> Bool {
        side = nil
        let position = position(info.location)
        let window = window
        let target = target
        UIScript.log("[ui] perform drop on \(target) of window \(Tabs.shared.index(of: window))")
        return Tabs.resolveDroppedTab(info.itemProviders(for: [.ladybirdTab]), at: target) { browser in
            Self.take(browser, into: window, at: position, by: target)
        }
    }

    /// The drop of the dragged tab at a gap of the bar, and the end of the drag it was; a scripted session calls it too.
    static func take(_ browser: Browser, into window: TabWindowModel, at position: Int, by target: String) {
        UIScript.log("[ui] drop: tab \(browser.engine.identifier) at \(position) of window \(Tabs.shared.index(of: window))")
        withAnimation {
            window.place(browser, at: position)
        }
        Tabs.shared.dragWasTaken(by: target)
        browser.pageView?.watchAfterMove(by: target, isSelected: { browser.isSelected })
    }
}
