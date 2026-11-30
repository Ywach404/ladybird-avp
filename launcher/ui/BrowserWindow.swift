// ladybird-avp: the browser window: its tabs' pages, with the tab bar and the controls in an ornament.

import SwiftUI

struct BrowserWindow: View {
    let window: TabWindowModel
    @State private var promptText = ""

    var body: some View {
        // Every tab's page view stays in the window, the one the window shows on top: a tab switch swaps which page is
        // seen, and the others keep their frame, zoom, scroll and targets for when they come back. A hidden page takes
        // no taps and lights no targets. In panorama the same page views are the columns of a row instead.
        Group {
            if window.isPanorama {
                PanoramaView(window: window)
            } else {
                ZStack {
                    ForEach(window.tabs, id: \.id) { browser in
                        let isShown = browser === window.selected
                        // Shown or hidden by the page view itself (isHidden), not by an opacity here: SwiftUI puts a page
                        // view with an opacity inside a _UIInheritedView of that alpha, and on the headset (e507f53) a tab
                        // dropped on another window's page came in under one left at alpha 0, its page the window's glass
                        // until a tab switch set it again. The simulator shows the same wrapper at 0 over a tab in the
                        // background.
                        PageView(browser: browser, isShown: isShown)
                            .allowsHitTesting(isShown)
                            .accessibilityHidden(!isShown)
                            // A page comes and goes at once, never in a fade, whatever animation the change that moved
                            // it had.
                            .transition(.identity)
                    }
                }
            }
        }
        .transition(.identity)
        // Nothing in the page area animates, whatever change brought it: the drops animate the tab bar.
        .transaction { $0.animation = nil }
        // A tab of another window let go of anywhere on this one comes in, in front (WindowDropDelegate). The tab bar's
        // own drops sit inside this one and win over it, for placing a tab at a gap.
        .overlay {
            if window.isTabDropTargeted {
                WindowDropHighlight()
            }
        }
        .onDrop(of: [.ladybirdTab], delegate: WindowDropDelegate(window: window, place: "page"))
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
            // Where a tab is in the ornament, and the ornament's size, for the side a tab let go of in space opens on.
            .coordinateSpace(.named(TabWindowModel.ornamentSpace))
            .onGeometryChange(for: CGSize.self) { $0.size } action: { window.ornamentSize = $0 }
            // The ornament's glass, the toolbar and the gaps between them take a dropped tab as the page does.
            .contentShape(.rect)
            .onDrop(of: [.ladybirdTab], delegate: WindowDropDelegate(window: window, place: "ornament"))
        }
        .modifier(PageDialogs(browser: window.selected, promptText: $promptText))
        .task {
            if let browser = window.selected {
                UIScript.runIfRequested(browser: browser)
            }
        }
    }
}

/// A tab of this app let go of anywhere on a window (its page, or its ornament outside a tab bar's own targets). A tab of
/// another window comes in at the end of the tab bar, in front, with its view and WebContent, so nothing reloads; the
/// window it left closes once the drag is over if that was its last tab. A tab let go of over its own window stays where
/// it is and comes to the front, and its window shows no highlight for it. The tab is the one the app knows is dragged,
/// or else the one the drag's item names (Tabs.resolveDroppedTab); nothing waits on the item. Every call is logged, once
/// per change, for the headset: there a drag onto another window lit it and then ended as a cancel, with no drop.
struct WindowDropDelegate: DropDelegate {
    let window: TabWindowModel
    /// Which of the window's targets this is, for the log: its page or its ornament.
    let place: String

    private var target: String { "window \(place)" }

    /// What a drop of the dragged tab on the window would be: a move within the tab's own window, a copy from another.
    /// A drag may always end with a copy; a move is for a drag whose session allows it, which UIKit leaves to the drag's
    /// source, and a drag onto another window ended as a cancel on the headset (that the move was the cause is inferred).
    /// The tab moves either way; the operation only tells the system how to end the drag.
    static func operation(onto window: TabWindowModel) -> DropOperation {
        Tabs.shared.draggedTab?.window === window ? .move : .copy
    }

    func validateDrop(info: DropInfo) -> Bool {
        let isValid = info.hasItemsConforming(to: [.ladybirdTab])
        Tabs.shared.noteValidation(of: target, on: window, isValid: isValid)
        return isValid
    }

    func dropEntered(info: DropInfo) {
        Tabs.shared.drag(isOver: target, of: window)
        Self.light(window)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        Tabs.shared.drag(isOver: target, of: window)
        return DropProposal(operation: Self.operation(onto: window))
    }

    func dropExited(info: DropInfo) {
        Tabs.shared.drag(left: target, of: window)
        window.isTabDropTargeted = false
    }

    func performDrop(info: DropInfo) -> Bool {
        window.isTabDropTargeted = false
        let window = window
        let target = target
        UIScript.log("[ui] perform drop on \(target) of window \(Tabs.shared.index(of: window)); its page above: \(window.selected?.pageView?.ancestry() ?? "none")")
        return Tabs.resolveDroppedTab(info.itemProviders(for: [.ladybirdTab]), at: target) { browser in
            Self.takeAfterDrop(browser, on: window, by: target)
        }
    }

    /// The drop of a real drag on the window's page: taken now, the tab placed once the drop is over. This target's
    /// drop interaction is SwiftUI's, on the window's own hosting view, the one every page in it is drawn by; a tab
    /// placed inside its performDrop on the headset (e507f53) came in under its opacity wrapper left at alpha 0, where a
    /// drop on the tab bar, in the ornament's own hosting view, never did. The page view no longer has such a wrapper
    /// (PageView.isShown); the tab is also no longer moved into this hosting view while it is still handling the drop,
    /// but when the drag's session ends, or a moment later. Why only this path left the wrapper at 0 is inferred: the
    /// simulator cannot make a real drop, as SwiftUI's drop bridge takes only UIKit's own sessions.
    static func takeAfterDrop(_ browser: Browser, on window: TabWindowModel, by target: String) {
        Tabs.shared.deferDrop(by: target) {
            take(browser, on: window, by: target)
        }
    }

    /// The drop of the dragged tab on the window, and the end of the drag it was; a scripted session calls it too.
    static func take(_ browser: Browser, on window: TabWindowModel, by target: String) {
        withAnimation {
            drop(browser, on: window)
        }
        Tabs.shared.dragWasTaken(by: target)
        browser.pageView?.watchAfterMove(by: target, isSelected: { browser.isSelected })
    }

    /// Lights the window for the dragged tab, unless that tab is its own or the app knows of no dragged tab: before, a
    /// drag with no tab registered lit a window that then turned the drop down.
    static func light(_ window: TabWindowModel) {
        guard let browser = Tabs.shared.draggedTab, let own = browser.window else { return }
        window.isTabDropTargeted = own !== window
    }

    /// What the drop does, apart from the drag's own bookkeeping; a scripted session calls it too.
    static func drop(_ browser: Browser, on window: TabWindowModel) {
        UIScript.log("[ui] drop on window \(Tabs.shared.index(of: window)): tab \(browser.engine.identifier)")
        if browser.window === window {
            window.select(browser)
        } else {
            window.place(browser, at: window.tabs.count)
        }
    }
}

/// The highlight of a window a tab can be let go of on: a border inside the window's own edge, and a label, both
/// drawn inside the window, so that nothing about its shape cuts them off.
private struct WindowDropHighlight: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 36, style: .continuous)
                .strokeBorder(.tint, lineWidth: 6)
                .padding(12)
            Label("Move Tab Here", systemImage: "rectangle.stack.badge.plus")
                .font(.title2)
                .padding(.horizontal, 28)
                .padding(.vertical, 16)
                .background(.regularMaterial, in: .capsule)
        }
        .allowsHitTesting(false)
        .transition(.opacity)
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
