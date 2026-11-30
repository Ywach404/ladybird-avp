// ladybird-avp: panorama, every tab of a window side by side in one wide row, each a live page of its own.
//
// The window widens and shows its tabs as tall columns in a row that scrolls sideways and bends round the viewer, as
// Safari's does; each column is the tab's own page view, the same one the window shows when it is not in panorama, so
// its page, zoom, scroll and gaze targets are the ones it had, and no second view or WebContent is made. Only the
// columns on screen and one either side are live: the others are hidden, to their pages as well, and stop painting.
//
// Where the columns go is worked out apart from how they are drawn (PanoramaLayout): the row is laid out and scrolled
// flat, and each column is then turned and moved onto a circle about the viewer for where it is in the viewport.

import SwiftUI
import UIKit

/// How wide a panorama's columns are: narrow by default, as Safari's are, so a page lays out as it would on a tablet
/// held upright; or wide, as a desktop page is laid out. The choice is the app's, kept across launches.
///
/// Safari's columns on visionOS are tall panels about 0.6 to 0.65 as wide as they are high. A narrow row's pages are
/// 1204 points high (a 1300 point window less the titles and the room above and below), so 760 points is 0.63; 600
/// was 0.5 and looked narrow beside Safari. Wide is 1200, the width desktop layouts commonly design for, and still
/// clearly the other choice.
enum PanoramaColumnWidth: String, CaseIterable {
    case narrow
    case wide

    var points: CGFloat {
        switch self {
        case .narrow: 760
        case .wide: 1200
        }
    }

    static let defaultsKey = "PanoramaColumnWidth"

    /// The width kept for the app, narrow if none was chosen.
    static var saved: PanoramaColumnWidth {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(PanoramaColumnWidth.init(rawValue:)) ?? .narrow
    }
}

/// The app's column width and the row's shape, one for every window, as the Wide Columns and Curve Panorama buttons
/// last set them.
@MainActor
@Observable
final class PanoramaSettings {
    static let shared = PanoramaSettings()

    private(set) var columnWidth = PanoramaColumnWidth.saved
    /// Whether the row bends round the viewer (the default) or lies flat.
    private(set) var isCurved = PanoramaSettings.savedIsCurved

    static let curvedDefaultsKey = "PanoramaCurved"

    /// The shape kept for the app, curved if none was chosen.
    static var savedIsCurved: Bool {
        UserDefaults.standard.object(forKey: curvedDefaultsKey) as? Bool ?? true
    }

    func setColumnWidth(_ width: PanoramaColumnWidth) {
        columnWidth = width
        UserDefaults.standard.set(width.rawValue, forKey: PanoramaColumnWidth.defaultsKey)
    }

    func setCurved(_ isCurved: Bool) {
        self.isCurved = isCurved
        UserDefaults.standard.set(isCurved, forKey: Self.curvedDefaultsKey)
    }

    /// Drops the kept width, for a scripted check of the default.
    func forget() {
        UserDefaults.standard.removeObject(forKey: PanoramaColumnWidth.defaultsKey)
        columnWidth = PanoramaColumnWidth.saved
    }

    /// Drops the kept shape, for a scripted check of the default.
    func forgetShape() {
        UserDefaults.standard.removeObject(forKey: Self.curvedDefaultsKey)
        isCurved = Self.savedIsCurved
    }
}

/// How a column of a curved row is placed, for the row scrolled to an offset: turned about its own upright middle by
/// `angle` (radians, positive for a column right of the middle) and moved from where the flat row has it by `dx`
/// sideways and `dz` towards the viewer, both in points.
struct PanoramaColumnPose: Equatable {
    var angle: Double
    var dx: CGFloat
    var dz: CGFloat

    static let flat = PanoramaColumnPose(angle: 0, dx: 0, dz: 0)
}

/// Where a panorama puts its columns, and which of them are live for a part of the row on screen. Points throughout,
/// in the row's own space: its content starts at x 0. The row is laid out flat and scrolls flat; a curved one then
/// bends each column onto a circle about the viewer (pose), so scrolling it moves the columns along the arc.
struct PanoramaLayout: Equatable {
    /// A page's width in a column.
    var columnWidth: CGFloat = PanoramaColumnWidth.narrow.points
    /// The gap between columns, along the row: close, as Safari's are, with room for a title's gaze highlight.
    var spacing: CGFloat = 20
    /// Room before the first column and after the last, inside the row's scroll view, which cuts off what is drawn
    /// past its bounds: a title's gaze highlight at either end needs it (docs/decisions.md, highlights never cut).
    var margin: CGFloat = 40
    /// Room above the titles, for the same reason.
    var verticalRoom: CGFloat = 12
    /// Room below the pages, for the row's scroll indicator.
    var bottomRoom: CGFloat = 28
    /// A title's height, and the gap between it and its page.
    var titleHeight: CGFloat = 44
    var titleGap: CGFloat = 12
    /// The most columns the widened window asks to show at once.
    var maximumVisibleColumns = 4
    /// How many columns either side of those on screen stay live, so that a sideways scroll finds them painted.
    var liveMargin = 1
    /// The window height asked for, at least: tall enough that a narrow column is a page held upright. Nil keeps the
    /// window's height.
    var preferredHeight: CGFloat?
    /// The radius of the circle a curved row lies on, in points, the viewer at its centre; nil for a flat row.
    var curveRadius: CGFloat?

    static let flat = PanoramaLayout()

    /// The row as the window shows it: columns as wide as asked, curved unless the flat row is asked for.
    static func row(width: PanoramaColumnWidth, isCurved: Bool) -> PanoramaLayout {
        var layout = PanoramaLayout()
        layout.columnWidth = width.points
        switch width {
        case .narrow:
            layout.maximumVisibleColumns = 6
            layout.preferredHeight = 1300
        case .wide:
            layout.maximumVisibleColumns = 4
        }
        layout.curveRadius = isCurved ? curveRadius : nil
        return layout
    }

    /// 2400 points, a first guess to tune on the headset: visionOS scales a window's points with its distance, so no
    /// radius in points is a fixed distance. Across the widest window visionOS gave (2700 points) the row's ends turn
    /// about 37 degrees and come about 500 points forward: a smaller circle would fold them in much further, a larger
    /// one would hardly bend the row.
    static let curveRadius: CGFloat = 2400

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

    /// The window size panorama asks for, from the size the window has.
    func windowSize(columns: Int, from size: CGSize) -> CGSize {
        CGSize(width: windowWidth(columns: columns), height: max(size.height, preferredHeight ?? 0))
    }

    /// A page's height in a window of the given content height.
    func pageHeight(inHeight height: CGFloat) -> CGFloat {
        max(height - verticalRoom - bottomRoom - titleHeight - titleGap, 100)
    }

    func columnMinX(_ index: Int) -> CGFloat {
        margin + CGFloat(index) * pitch
    }

    /// Where the column is placed on the curve, for the row scrolled to the offset in a viewport that wide. The
    /// distance of the column's middle from the viewport's middle, along the row, is an arc length on the circle: the
    /// column turns by that angle to face the centre and moves onto the circle, nearer the middle and towards the
    /// viewer, so neighbours stay as far apart along the arc as they are along the flat row.
    func pose(of index: Int, offset: CGFloat, viewportWidth: CGFloat) -> PanoramaColumnPose {
        pose(atDistance: columnMinX(index) + columnWidth / 2 - offset - viewportWidth / 2)
    }

    /// The pose of a column whose middle is that far, along the row, from the viewport's middle.
    func pose(atDistance distance: CGFloat) -> PanoramaColumnPose {
        guard let radius = curveRadius, radius > 0 else { return .flat }
        // Past a quarter turn a column would face away; the row never reaches that far in a window, but a long
        // row's far columns stay at the quarter turn rather than fold back.
        let angle = min(max(Double(distance / radius), -.pi / 2), .pi / 2)
        return PanoramaColumnPose(angle: angle, dx: radius * CGFloat(sin(angle)) - distance, dz: radius * CGFloat(1 - cos(angle)) + curveLift)
    }

    /// How far the whole curve stands in front of the window. A column is a flat panel touching the circle at its
    /// middle, so its edge nearer the row's middle lies outside the circle, up to sqrt(r^2 + (w/2)^2) - r behind it,
    /// and the window cuts off anything drawn behind its own plane: the simulator showed exactly that, the inner strip
    /// of every column near the middle cut away. Lifted by that much, and a little more, no column reaches back past
    /// the window.
    var curveLift: CGFloat {
        guard let radius = curveRadius, radius > 0 else { return 0 }
        let half = columnWidth / 2
        return (radius * radius + half * half).squareRoot() - radius + 4
    }

    /// How far either side of the viewport's middle the row shows, measured along the row. A curved row draws its
    /// columns nearer the middle than the flat row has them, so a little more of it fits in the same window.
    func visibleHalfWidth(viewportWidth: CGFloat) -> CGFloat {
        let half = viewportWidth / 2
        guard let radius = curveRadius, radius > 0 else { return half }
        // A column whose near edge is drawn at the viewport's edge sits asin(half / radius) round the circle.
        return radius * CGFloat(asin(Double(min(half / radius, 1))))
    }

    /// The columns any part of which is on screen, for the row scrolled to the offset in a viewport that wide.
    func visibleColumns(offset: CGFloat, viewportWidth: CGFloat, count: Int) -> Range<Int> {
        guard count > 0, viewportWidth > 0 else { return 0..<0 }
        let middle = offset + viewportWidth / 2
        let half = visibleHalfWidth(viewportWidth: viewportWidth)
        let left = middle - half - margin
        let right = middle + half - margin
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
    /// Where the row is, for its indicator alone, so that a scroll redraws the indicator and not the row.
    @State private var indicator = PanoramaIndicatorModel()

    var body: some View {
        GeometryReader { proxy in
            let pageHeight = layout.pageHeight(inHeight: proxy.size.height)
            let viewportWidth = proxy.size.width
            let layout = layout
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: layout.spacing) {
                    ForEach(window.tabs, id: \.id) { browser in
                        PanoramaColumn(browser: browser, window: window, isLive: window.isShowing(browser),
                                       width: layout.columnWidth, pageHeight: pageHeight, layout: layout)
                            // The curve: each column turned to face the viewer and moved onto the circle, for where
                            // it is in the viewport now. A visual effect, so a scroll moves the columns along the arc
                            // without laying the row out again, and the row's layout, its scrolling and the live
                            // columns stay the flat row's.
                            .visualEffect { content, geometry in
                                let frame = geometry.frame(in: .scrollView(axis: .horizontal))
                                let pose = layout.pose(atDistance: frame.midX - viewportWidth / 2)
                                return content
                                    .rotation3DEffect(.radians(PanoramaColumnPose.rotationSign * pose.angle), axis: (x: 0, y: 1, z: 0))
                                    .offset(x: pose.dx)
                                    .offset(z: pose.dz)
                            }
                    }
                }
                .padding(.leading, layout.margin)
                .padding(.trailing, layout.margin)
                .padding(.top, layout.verticalRoom)
                .padding(.bottom, layout.bottomRoom)
            }
            .scrollPosition($position)
            // The system's indicator stays up on visionOS; the row draws its own, which goes when the row is still.
            .scrollIndicators(.hidden)
            // A row that fits does not pan, so a pinch drag on it moves nothing.
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .onScrollGeometryChange(for: PanoramaScroll.self) { geometry in
                PanoramaScroll(offset: geometry.contentOffset.x, viewportWidth: geometry.containerSize.width,
                               contentWidth: geometry.contentSize.width)
            } action: { old, scroll in
                window.panoramaDidScroll(to: scroll.offset, viewportWidth: scroll.viewportWidth)
                indicator.scroll = scroll
                if old.offset != scroll.offset {
                    window.panoramaDidMove()
                }
            }
            .onScrollPhaseChange { _, phase in
                window.panoramaScrollPhaseChanged(isScrolling: phase.isScrolling)
            }
            .overlay(alignment: .bottom) {
                PanoramaIndicator(model: indicator, isShown: window.isPanoramaIndicatorShown, layout: layout)
            }
            .onChange(of: window.panoramaScrollRequest, initial: true) { _, request in
                scroll(to: request, viewportWidth: proxy.size.width, isAnimated: request?.isAnimated ?? false)
            }
            // The window widens after the row first appears, and the column asked for is centred again in the new width.
            .onChange(of: proxy.size.width) { _, width in
                scroll(to: window.panoramaScrollRequest, viewportWidth: width, isAnimated: false)
            }
            // Columns of another width: the one asked for is centred again.
            .onChange(of: layout.columnWidth) {
                scroll(to: window.panoramaScrollRequest, viewportWidth: proxy.size.width, isAnimated: false)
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

extension PanoramaColumnPose {
    /// SwiftUI's turn about the upright axis that brings a column right of the middle round to face the viewer: its
    /// right edge comes forward, as on the inside of a circle.
    static let rotationSign: Double = -1
}

/// Where the row is, for its indicator.
@MainActor
@Observable
final class PanoramaIndicatorModel {
    var scroll = PanoramaScroll(offset: 0, viewportWidth: 0)
}

/// The row's scroll indicator: a slim bar under the pages, shown while the row moves and for a moment after, as the
/// system's own indicators come and go. It sits inside the window's room below the pages, so nothing cuts it.
private struct PanoramaIndicator: View {
    let model: PanoramaIndicatorModel
    let isShown: Bool
    let layout: PanoramaLayout

    /// About a narrow column and a third: under the middle of the row, where the curve is nearest the window's plane.
    static let trackWidth: CGFloat = 1000

    var body: some View {
        let scroll = model.scroll
        GeometryReader { proxy in
            let track = max(proxy.size.width, 1)
            let ratio = scroll.contentWidth > 0 ? min(scroll.viewportWidth / scroll.contentWidth, 1) : 1
            let thumb = max(track * ratio, 40)
            let travel = max(scroll.contentWidth - scroll.viewportWidth, 1)
            let progress = min(max(scroll.offset / travel, 0), 1)
            Capsule()
                .fill(.secondary)
                .frame(width: thumb, height: 6)
                .offset(x: (track - thumb) * progress)
        }
        .frame(height: 6)
        // A short track under the middle of the row, raised to the curve's front: a track the window's width, at
        // the window's plane, ran behind the columns at either end, which stand forward of it and cover it.
        .frame(maxWidth: Self.trackWidth)
        .padding(.horizontal, layout.margin)
        .padding(.bottom, (layout.bottomRoom - 6) / 2)
        .offset(z: layout.curveLift)
        // Only a row that scrolls has one.
        .opacity(isShown && scroll.contentWidth > scroll.viewportWidth + 1 ? 1 : 0)
        .animation(.easeInOut(duration: 0.3), value: isShown)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Where the row is scrolled to, and how wide its viewport is.
struct PanoramaScroll: Equatable {
    var offset: CGFloat
    var viewportWidth: CGFloat
    var contentWidth: CGFloat = 0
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
