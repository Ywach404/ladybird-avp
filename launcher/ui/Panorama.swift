// ladybird-avp: panorama, every tab of a window side by side in one wide row, each a live page of its own.
//
// The window widens and shows its tabs as columns of a readable width in a row that scrolls sideways; each column is
// the tab's own page view, the same one the window shows when it is not in panorama, so its page, zoom, scroll and gaze
// targets are the ones it had, and no second view or WebContent is made. Only the columns on screen and one either side
// are live: the others are hidden, to their pages as well, and stop painting.
//
// Where the columns go is worked out apart from how they are drawn (PanoramaLayout), so that a curved row can take
// the same tabs, the same live columns and the same window later and only draw them differently.

import SwiftUI
import UIKit

/// Where a flat panorama puts its columns, and which of them are live for a part of the row on screen. Points
/// throughout, in the row's own space: its content starts at x 0.
struct PanoramaLayout: Equatable {
    /// A page's width in a column: as wide as a desktop page is laid out for, narrow enough to read from a step back.
    var columnWidth: CGFloat = 1000
    var spacing: CGFloat = 40
    /// Room before the first column and after the last, inside the row's scroll view, which cuts off what is drawn
    /// past its bounds: a title's gaze highlight at either end needs it (docs/decisions.md, highlights never cut).
    var margin: CGFloat = 40
    /// Room above the titles and below the pages, for the same reason.
    var verticalRoom: CGFloat = 12
    /// A title's height, and the gap between it and its page.
    var titleHeight: CGFloat = 44
    var titleGap: CGFloat = 12
    /// The most columns the widened window asks to show at once.
    var maximumVisibleColumns = 4
    /// How many columns either side of those on screen stay live, so that a sideways scroll finds them painted.
    var liveMargin = 1

    static let flat = PanoramaLayout()

    var pitch: CGFloat { columnWidth + spacing }

    /// The row's width with the given number of columns.
    func contentWidth(columns: Int) -> CGFloat {
        let count = max(columns, 1)
        return margin * 2 + CGFloat(count) * columnWidth + CGFloat(count - 1) * spacing
    }

    /// The window width panorama asks for: room for every column, up to the most it shows at once.
    func windowWidth(columns: Int) -> CGFloat {
        contentWidth(columns: min(max(columns, 1), maximumVisibleColumns))
    }

    /// A page's height in a window of the given content height.
    func pageHeight(inHeight height: CGFloat) -> CGFloat {
        max(height - verticalRoom * 2 - titleHeight - titleGap, 100)
    }

    func columnMinX(_ index: Int) -> CGFloat {
        margin + CGFloat(index) * pitch
    }

    /// The columns any part of which is on screen, for the row scrolled to the offset in a viewport that wide.
    func visibleColumns(offset: CGFloat, viewportWidth: CGFloat, count: Int) -> Range<Int> {
        guard count > 0, viewportWidth > 0 else { return 0..<0 }
        let left = offset - margin
        let right = offset + viewportWidth - margin
        // Column i spans i * pitch to i * pitch + columnWidth from the first column's left edge; it is on screen if
        // it starts before the right edge and ends after the left one.
        let first = max(Int(((left - columnWidth) / pitch).rounded(.down)) + 1, 0)
        let last = min(Int((right / pitch).rounded(.up)) - 1, count - 1)
        guard first <= last else { return 0..<0 }
        return first..<(last + 1)
    }

    /// The columns that are live: those on screen and liveMargin more on either side.
    func liveColumns(offset: CGFloat, viewportWidth: CGFloat, count: Int) -> Range<Int> {
        let visible = visibleColumns(offset: offset, viewportWidth: viewportWidth, count: count)
        guard !visible.isEmpty else { return 0..<0 }
        return max(visible.lowerBound - liveMargin, 0)..<min(visible.upperBound + liveMargin, count)
    }

    /// The offset that centres the column in a viewport that wide, kept within the row.
    func offset(centering index: Int, viewportWidth: CGFloat, count: Int) -> CGFloat {
        let wanted = columnMinX(index) + columnWidth / 2 - viewportWidth / 2
        let limit = max(contentWidth(columns: count) - viewportWidth, 0)
        return min(max(wanted, 0), limit)
    }
}

/// The window's size, asked of visionOS: wide for panorama, back to what it was after.
@MainActor
enum PanoramaWindow {
    /// The scene of the window the tabs are in: the page views', not the ornament's, which is a window of its own.
    static func scene(of window: TabWindowModel) -> UIWindowScene? {
        window.tabs.lazy.compactMap { $0.pageView?.window?.windowScene }.first
    }

    static func size(of scene: UIWindowScene) -> CGSize {
        scene.effectiveGeometry.coordinateSpace.bounds.size
    }

    /// The scene's largest size as visionOS states it; it states none (the largest float) in the simulator, which still
    /// gives a window no wider than 2700 points.
    static func describeMaximum(of scene: UIWindowScene) -> String {
        let maximum = scene.effectiveGeometry.maximumSize
        guard maximum.width < 100_000, maximum.height < 100_000 else { return "no limit stated" }
        return String(format: "%.0fx%.0f", maximum.width, maximum.height)
    }

    /// Asks for the size; visionOS may give less (its largest window, or a user's resize under way), so the row is laid
    /// out in what the window turns out to be, never in what was asked for.
    static func request(_ size: CGSize, of scene: UIWindowScene, for reason: String) {
        UIScript.log(String(format: "[ui] panorama: asking for a window %.0fx%.0f (%@), now %.0fx%.0f, at most %@", size.width, size.height, reason,
                            Self.size(of: scene).width, Self.size(of: scene).height, describeMaximum(of: scene)))
        scene.requestGeometryUpdate(UIWindowScene.GeometryPreferences.Vision(size: size)) { error in
            Task { @MainActor in
                UIScript.log("[ui] panorama: the window size was refused: \(error.localizedDescription)")
            }
        }
    }
}

/// A window in panorama: its tabs as columns in a row that scrolls sideways.
struct PanoramaView: View {
    let window: TabWindowModel
    private var layout: PanoramaLayout { window.panoramaLayout }
    @State private var position = ScrollPosition(idType: UUID.self)

    var body: some View {
        GeometryReader { proxy in
            let pageHeight = layout.pageHeight(inHeight: proxy.size.height)
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: layout.spacing) {
                    ForEach(window.tabs, id: \.id) { browser in
                        PanoramaColumn(browser: browser, window: window, isLive: window.isShowing(browser),
                                       width: layout.columnWidth, pageHeight: pageHeight, layout: layout)
                    }
                }
                .padding(.horizontal, layout.margin)
                .padding(.vertical, layout.verticalRoom)
            }
            .scrollPosition($position)
            // A row that fits does not pan, so a pinch drag on it moves nothing.
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .onScrollGeometryChange(for: PanoramaScroll.self) { geometry in
                PanoramaScroll(offset: geometry.contentOffset.x, viewportWidth: geometry.containerSize.width)
            } action: { _, scroll in
                window.panoramaDidScroll(to: scroll.offset, viewportWidth: scroll.viewportWidth)
            }
            .onChange(of: window.panoramaScrollRequest, initial: true) { _, request in
                scroll(to: request, viewportWidth: proxy.size.width, isAnimated: request?.isAnimated ?? false)
            }
            // The window widens after the row first appears, and the column asked for is centred again in the new width.
            .onChange(of: proxy.size.width) { _, width in
                scroll(to: window.panoramaScrollRequest, viewportWidth: width, isAnimated: false)
            }
        }
    }

    private func scroll(to request: PanoramaScrollRequest?, viewportWidth: CGFloat, isAnimated: Bool) {
        guard let request else { return }
        let x = layout.offset(centering: request.index, viewportWidth: viewportWidth, count: window.tabs.count)
        if isAnimated {
            withAnimation { position.scrollTo(x: x) }
        } else {
            position.scrollTo(x: x)
        }
    }
}

/// Where the row is scrolled to, and how wide its viewport is.
struct PanoramaScroll: Equatable {
    var offset: CGFloat
    var viewportWidth: CGFloat
}

/// One tab in the row: its title, which brings the tab to the front and ends panorama, over its live page.
private struct PanoramaColumn: View {
    let browser: Browser
    let window: TabWindowModel
    let isLive: Bool
    let width: CGFloat
    let pageHeight: CGFloat
    let layout: PanoramaLayout

    var body: some View {
        VStack(alignment: .leading, spacing: layout.titleGap) {
            Button {
                UIScript.log("[ui] panorama: title of tab \(browser.engine.identifier) tapped")
                window.leavePanorama(showing: browser)
            } label: {
                HStack(spacing: 10) {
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
                    .frame(width: 20, height: 20)
                    Text(browser.title.isEmpty ? (browser.url.isEmpty ? "New Tab" : browser.url) : browser.title)
                        .font(.title3)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 12)
                    if browser.isUnloaded {
                        Image(systemName: "moon.zzz")
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Unloaded")
                    }
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 18)
                .frame(width: width, height: layout.titleHeight)
                .background(browser === window.selected ? AnyShapeStyle(.thickMaterial) : AnyShapeStyle(.regularMaterial), in: .capsule)
                .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .buttonBorderShape(.capsule)
            .contentShape(.hoverEffect, .capsule)
            .hoverEffect(.highlight)
            .hoverOutline(.capsule)
            .accessibilityLabel(browser.title.isEmpty ? "Tab" : browser.title)
            .accessibilityHint("Shows this tab and leaves panorama")
            // The page itself: the tab's own view, hidden while its column is not live. Behind it, the column's glass,
            // which is what a column that is not live shows.
            PageView(browser: browser, isShown: isLive, isInPanorama: true)
                .frame(width: width, height: pageHeight)
                .allowsHitTesting(isLive)
                .accessibilityHidden(!isLive)
                .background(.regularMaterial, in: .rect(cornerRadius: PageView.panoramaCornerRadius))
                .transition(.identity)
        }
    }
}
