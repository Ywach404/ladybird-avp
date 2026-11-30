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
    /// Room above the titles, for the same reason: 20 points, as round the ornament's tabs, where 12 left the top of a
    /// highlight close to the window's edge.
    var verticalRoom: CGFloat = 20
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
        // A screenshot that needs the window's bottom in the simulator's view keeps the window's height
        // (LADYBIRD_AVP_WINDOW_HEIGHT, App.swift).
        if !(ProcessInfo.processInfo.environment["LADYBIRD_AVP_WINDOW_HEIGHT"] ?? "").isEmpty {
            layout.preferredHeight = nil
        }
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
        CGSize(width: min(windowWidth(columns: columns), Self.screenshotWidthLimit), height: max(size.height, preferredHeight ?? 0))
    }

    /// A launch may ask for a narrower panorama window (LADYBIRD_AVP_PANORAMA_WIDTH, in points), so that both of its
    /// sides are in the simulator's screenshot, where a title cut by the window's edge would show.
    static let screenshotWidthLimit: CGFloat = ProcessInfo.processInfo.environment["LADYBIRD_AVP_PANORAMA_WIDTH"]
        .flatMap(Double.init).map { CGFloat(min(max($0, 800), 4000)) } ?? .greatestFiniteMagnitude

    /// A title's capsule: narrower than its column, so that it can move along the column to stay inside the window
    /// when the window's edge cuts the column (titlePlacement).
    var titleWidth: CGFloat { min((columnWidth * 0.6).rounded(), 480) }
    /// The least room between a title's capsule and the window's sides: its gaze highlight is never cut.
    var titleMargin: CGFloat = 24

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

    /// Where a column's title goes along its column, for the column's middle that far along the flat row from the
    /// viewport's left edge: `offset` from the column's middle in the column's own plane, and `opacity`. A title near
    /// the window's side is cut there: the simulator, with the window narrow enough to show both sides, drew a title's
    /// glass, and so its highlight, only as far as the window's edge as the eye sees it, a forward column's title
    /// reaching past that edge in perspective although it is inside the window's width. So a title stays inside the
    /// window by titleMargin both as the window lays it out and as seen from an eye titleEyeDistance in front of the
    /// window's middle (nearer than any the headset showed, so further out), moving along its column towards the
    /// window's middle as far as the column goes, and fades out before any part of it would cross that line: a title
    /// is either whole or not there to be looked at.
    func titlePlacement(columnMidX: CGFloat, viewportWidth: CGFloat) -> (offset: CGFloat, opacity: Double) {
        let pose = pose(atDistance: columnMidX - viewportWidth / 2)
        let cosine = Double(cos(pose.angle)), sine = Double(sin(pose.angle))
        guard cosine > 0.05 else { return (0, 0) }
        let middle = Double(viewportWidth) / 2
        // The column's middle as drawn, from the window's middle, and how far it stands forward.
        let drawn = Double(columnMidX + pose.dx) - middle, forward = Double(pose.dz)
        let half = Double(columnWidth) / 2
        let left = Double(titleMargin) - middle, right = middle - Double(titleMargin)
        var low = max((left - drawn) / cosine, -half)
        var high = min((right - drawn) / cosine, half)
        // Seen from the eye, a point u along the column is at (drawn + u cos a) D / (D - forward - u sin a) from the
        // window's middle; each side's limit is where that reaches the side.
        let eye = Double(Self.titleEyeDistance)
        let rightScale = eye * cosine + right * sine, leftScale = eye * cosine + left * sine
        if rightScale > 0 {
            high = min(high, (right * (eye - forward) - drawn * eye) / rightScale)
        }
        if leftScale > 0 {
            low = max(low, (left * (eye - forward) - drawn * eye) / leftScale)
        }
        let width = Double(titleWidth)
        let room = high - low
        guard room >= width else { return (0, 0) }
        let offset = min(max(0, low + width / 2), high - width / 2)
        // A fade over the last 40 points of room, not a blink.
        return (CGFloat(offset), min((room - width) / 40, 1))
    }

    /// The eye's distance titlePlacement keeps titles inside the window for. visionOS 27's simulator hit tests as from
    /// about 1550 points in front; a nearer eye sees a forward title further out, so a title kept in for it is kept in
    /// for any eye further back, straight in front.
    static let titleEyeDistance: CGFloat = 1000

    /// The scroll indicator: a thin bar under the pages, cut into short slices, each turned and moved onto the curve as
    /// a column is, a little in front of it. A column is a flat panel touching the circle at its middle, so every
    /// point of every column is on the circle or behind it, and nothing on the circle can be covered by a column from
    /// an eye inside it; a bar flat at the window's plane was covered where the columns either side of the middle
    /// stood forward of it (check-occlusion holds both to rays from a spread of eyes).
    static let indicatorTrackWidth: CGFloat = 1000
    static let indicatorSliceWidth: CGFloat = 20
    static let indicatorFrontGap: CGFloat = 4

    /// The pose of an indicator slice whose middle is at that x in the viewport.
    func indicatorPose(atViewportX x: CGFloat, viewportWidth: CGFloat) -> PanoramaColumnPose {
        var pose = pose(atDistance: x - viewportWidth / 2)
        pose.dz += Self.indicatorFrontGap
        return pose
    }

    /// The indicator's track in the viewport: under the middle, no wider than the window less the row's margins.
    func indicatorTrack(viewportWidth: CGFloat) -> (minX: CGFloat, width: CGFloat) {
        let width = min(Self.indicatorTrackWidth, max(viewportWidth - 2 * margin, 0))
        // Whole slices, so that the bar's ends are slices' ends.
        let sliced = (width / Self.indicatorSliceWidth).rounded(.down) * Self.indicatorSliceWidth
        return ((viewportWidth - sliced) / 2, sliced)
    }

    /// The middle of the indicator's 6 point bar, from the window's top, in a window that high.
    func indicatorMidY(inHeight height: CGFloat) -> CGFloat {
        height - bottomRoom / 2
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
                                       width: layout.columnWidth, pageHeight: pageHeight, layout: layout,
                                       viewportWidth: viewportWidth)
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
        var x = layout.offset(centering: request.index, viewportWidth: viewportWidth, count: window.tabs.count)
        if let offset = request.offset {
            x = min(max(offset, 0), max(layout.contentWidth(columns: window.tabs.count) - viewportWidth, 0))
        }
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
/// system's own indicators come and go. It sits inside the window's room below the pages, bent onto the curve in
/// slices (PanoramaLayout.indicatorPose), so that no column stands in front of it.
private struct PanoramaIndicator: View {
    let model: PanoramaIndicatorModel
    let isShown: Bool
    let layout: PanoramaLayout

    var body: some View {
        let scroll = model.scroll
        GeometryReader { proxy in
            let viewportWidth = proxy.size.width
            let track = layout.indicatorTrack(viewportWidth: viewportWidth)
            let ratio = scroll.contentWidth > 0 ? min(scroll.viewportWidth / scroll.contentWidth, 1) : 1
            let thumb = max(track.width * ratio, 40)
            let travel = max(scroll.contentWidth - scroll.viewportWidth, 1)
            let progress = min(max(scroll.offset / travel, 0), 1)
            let thumbX = (track.width - thumb) * progress
            let slice = PanoramaLayout.indicatorSliceWidth
            let count = Int(track.width / slice)
            HStack(spacing: 0) {
                ForEach(0..<count, id: \.self) { index in
                    let sliceMinX = CGFloat(index) * slice
                    let pose = layout.indicatorPose(atViewportX: track.minX + sliceMinX + slice / 2, viewportWidth: viewportWidth)
                    // The part of the thumb in this slice: the whole capsule, moved and cut to the slice.
                    Capsule()
                        .fill(.secondary)
                        .frame(width: thumb, height: 6)
                        .offset(x: thumbX - sliceMinX)
                        .frame(width: slice, height: 6, alignment: .leading)
                        .clipped()
                        .rotation3DEffect(.radians(PanoramaColumnPose.rotationSign * pose.angle), axis: (x: 0, y: 1, z: 0))
                        .offset(x: pose.dx)
                        .offset(z: pose.dz)
                }
            }
            .frame(width: track.width, height: 6)
            .offset(x: track.minX)
            .frame(width: viewportWidth, height: 6, alignment: .leading)
        }
        .frame(height: 6)
        .padding(.bottom, (layout.bottomRoom - 6) / 2)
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
    let viewportWidth: CGFloat

    var body: some View {
        VStack(alignment: .center, spacing: layout.titleGap) {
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
                .frame(width: layout.titleWidth, height: layout.titleHeight)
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
            // Kept inside the window, whole or faded out (PanoramaLayout.titlePlacement). A title faded out is also
            // shrunk to nothing where it stands, so that no gaze can light it there, cut at the window's edge:
            // hit testing follows a visual effect's transform (check-curve), where whether it skips a view of no
            // opacity is not something the simulator can show.
            .visualEffect { content, geometry in
                let frame = geometry.frame(in: .scrollView(axis: .horizontal))
                let placement = layout.titlePlacement(columnMidX: frame.midX, viewportWidth: viewportWidth)
                return content
                    .offset(x: placement.offset)
                    .opacity(placement.opacity)
                    .scaleEffect(placement.opacity > 0 ? 1 : 0.001)
            }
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

/// Whether anything in a panorama can cover the scroll indicator or a column's title, by rays: UIKit's conversions drop
/// depth, so a check in the window's plane cannot see what stands in front of what, which is how a bar that every
/// such check passed was covered on the headset. Points are the window's, x to the right and y down from its top left,
/// z towards the viewer from its plane; each column is the flat panel the curve makes of it, its title and page.
enum PanoramaOcclusion {
    struct Point {
        var x: Double
        var y: Double
        var z: Double
    }

    struct Panel {
        var index: Int
        var centerX: Double
        var centerZ: Double
        var angle: Double
        var halfWidth: Double
        var top: Double
        var bottom: Double

        /// A point of the panel, u along it from its middle (towards the viewer for a column right of the middle).
        func point(u: Double, y: Double) -> Point {
            Point(x: centerX + u * cos(angle), y: y, z: centerZ + u * sin(angle))
        }
    }

    /// Every column of a row of `count` scrolled to the offset, as the curve (or the flat row) places it.
    static func panels(layout: PanoramaLayout, offset: CGFloat, viewportWidth: CGFloat, height: CGFloat, count: Int) -> [Panel] {
        let top = Double(layout.verticalRoom)
        let bottom = top + Double(layout.titleHeight + layout.titleGap + layout.pageHeight(inHeight: height))
        return (0..<count).map { index in
            let midX = layout.columnMinX(index) + layout.columnWidth / 2 - offset
            let pose = layout.pose(atDistance: midX - viewportWidth / 2)
            return Panel(index: index, centerX: Double(midX + pose.dx), centerZ: Double(pose.dz), angle: pose.angle,
                         halfWidth: Double(layout.columnWidth / 2), top: top, bottom: bottom)
        }
    }

    /// The first panel, other than the one excluded, that the segment from the point to the eye passes through.
    static func blocker(of point: Point, eye: Point, panels: [Panel], excluding: Int? = nil) -> Int? {
        let dx = eye.x - point.x, dy = eye.y - point.y, dz = eye.z - point.z
        for panel in panels where panel.index != excluding {
            // The panel's plane: normal (-sin a, 0, cos a) through its middle.
            let nx = -sin(panel.angle), nz = cos(panel.angle)
            let denominator = nx * dx + nz * dz
            guard abs(denominator) > 1e-9 else { continue }
            let t = (nx * (panel.centerX - point.x) + nz * (panel.centerZ - point.z)) / denominator
            guard t > 1e-6, t < 1 else { continue }
            let x = point.x + t * dx, y = point.y + t * dy, z = point.z + t * dz
            let u = (x - panel.centerX) * cos(panel.angle) + (z - panel.centerZ) * sin(panel.angle)
            if abs(u) <= panel.halfWidth && y >= panel.top && y <= panel.bottom {
                return panel.index
            }
        }
        return nil
    }

    /// Eyes spread over where a viewer stands: level with the window's top, middle and bottom, a step to either side,
    /// and at three distances, all nearer than the curve's centre (2400 points and the lift in front of the window).
    static func eyes(viewportWidth: CGFloat, height: CGFloat) -> [Point] {
        var eyes: [Point] = []
        for x in [-600.0, 0, 600] {
            for y in [0.0, Double(height) / 2, Double(height)] {
                for z in [1000.0, 1550, 2200] {
                    eyes.append(Point(x: Double(viewportWidth) / 2 + x, y: y, z: z))
                }
            }
        }
        return eyes
    }

    /// Points of the indicator's bar: each slice's middle and ends, at the bar's top and bottom.
    static func indicatorPoints(layout: PanoramaLayout, viewportWidth: CGFloat, height: CGFloat) -> [Point] {
        let track = layout.indicatorTrack(viewportWidth: viewportWidth)
        let slice = PanoramaLayout.indicatorSliceWidth
        let midY = Double(layout.indicatorMidY(inHeight: height))
        var points: [Point] = []
        for index in 0..<Int(track.width / slice) {
            let x = track.minX + (CGFloat(index) + 0.5) * slice
            let pose = layout.indicatorPose(atViewportX: x, viewportWidth: viewportWidth)
            let panel = Panel(index: -1, centerX: Double(x + pose.dx), centerZ: Double(pose.dz), angle: pose.angle,
                              halfWidth: Double(slice / 2), top: 0, bottom: 0)
            for u in [-Double(slice) / 2, 0, Double(slice) / 2] {
                for y in [midY - 3, midY + 3] {
                    points.append(panel.point(u: u, y: y))
                }
            }
        }
        return points
    }

    /// The indicator as 8f66e03 placed it: flat, 1000 points under the middle, at the curve's lift. For the check's
    /// own check: rays must find it covered, or they could not see what the headset showed.
    static func formerIndicatorPoints(layout: PanoramaLayout, viewportWidth: CGFloat, height: CGFloat) -> [Point] {
        let midY = Double(layout.indicatorMidY(inHeight: height))
        let width = min(1000, Double(viewportWidth - 2 * layout.margin))
        let start = Double(viewportWidth) / 2 - width / 2
        return stride(from: start, through: start + width, by: 20).flatMap { x in
            [Point(x: x, y: midY - 3, z: Double(layout.curveLift)), Point(x: x, y: midY + 3, z: Double(layout.curveLift))]
        }
    }

    /// Points of each title shown, with its column's index: along its capsule at its top, middle and bottom.
    static func titlePoints(layout: PanoramaLayout, panels: [Panel], offset: CGFloat, viewportWidth: CGFloat) -> [(index: Int, point: Point)] {
        var points: [(Int, Point)] = []
        let top = Double(layout.verticalRoom)
        for panel in panels {
            let midX = layout.columnMinX(panel.index) + layout.columnWidth / 2 - offset
            let placement = layout.titlePlacement(columnMidX: midX, viewportWidth: viewportWidth)
            guard placement.opacity > 0 else { continue }
            let half = Double(layout.titleWidth) / 2
            for u in stride(from: Double(placement.offset) - half, through: Double(placement.offset) + half, by: 20) {
                for y in [top + 2, top + Double(layout.titleHeight) / 2, top + Double(layout.titleHeight) - 2] {
                    points.append((panel.index, panel.point(u: u, y: y)))
                }
            }
        }
        return points
    }
}
