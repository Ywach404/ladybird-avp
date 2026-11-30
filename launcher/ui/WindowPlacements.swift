// ladybird-avp: where a window opened for a tab let go of in space goes.
//
// The window should open where the pinch let go. visionOS 27 has no way to ask for that: in the 27.0 SDK's SwiftUI,
// WindowPlacement.Position on visionOS is utilityPanel, leading, trailing, above and below another window (and the
// deprecated replacing); the initializers that take a CGPoint or a UnitPoint are unavailable on visionOS, as is
// WindowPlacementContext.defaultDisplay; OpenWindowAction and PushWindowAction take no placement; a DragSession's
// location is a 2D point in the dragged view's own space, with nothing to turn it into a place in the room. In UIKit,
// UIWindowSceneStandardPlacement and UIWindowSceneProminentPlacement take no position, UIWindowScenePushPlacement
// centres the new scene over another, and UIWindowSceneGeometryPreferencesVision sets sizes only. The one route that
// does open a window where a drag let go is the system's own, a drag carrying an NSUserActivity, and on the headset
// that drag took a window sized preview and no other window took its drop (431753f, 3c70810): a small preview and drops
// on other windows come first.
//
// So the window goes beside the one the tab left, on the side the pinch let go: past its trailing or leading edge, or
// above the ornament or below the window, worked out from where the drag last was against the tab's place in the
// ornament, whose middle is the window's. The request is used once, by the next window that opens, and New Window and
// windows restored at launch keep the system's placement.

import Foundation
import SwiftUI

/// A side of a window a new one can be placed on.
enum WindowSide: String, Sendable {
    case leading, trailing, above, below
}

/// The side a tab's window should open on, asked for just before it opens, and read by the window group's placement.
/// The placement closure is the system's to call, on whatever thread, so the request sits behind a lock.
final class WindowPlacements: @unchecked Sendable {
    static let shared = WindowPlacements()

    private let lock = NSLock()
    private var pending: Request?

    private struct Request {
        var side: WindowSide
        /// The old window's place among the app's windows in the order they opened, and how many there were.
        var sourceIndex: Int
        var windowCount: Int
        var at: Date
    }

    /// How long a request waits for its window: one that never opened must not place a later New Window.
    static let requestLifetime: TimeInterval = 3

    func request(_ side: WindowSide, sourceIndex: Int, windowCount: Int) {
        lock.withLock { pending = Request(side: side, sourceIndex: sourceIndex, windowCount: windowCount, at: Date()) }
    }

    private func take() -> Request? {
        lock.withLock {
            defer { pending = nil }
            guard let pending, Date().timeIntervalSince(pending.at) <= Self.requestLifetime else { return nil }
            return pending
        }
    }

    /// The placement of a window as it opens: beside the old window on the requested side, or the system's own. The
    /// windows the context lists say only their scene's identifier and phase, and every window of this app comes from the
    /// one window group, so the old window cannot be named. It is taken to be the only active one, the one the pinch was
    /// in; with several active (the simulator lists every window as active), the one at the old window's place if the
    /// list is as long as the app's windows, which assumes the list is in the order they opened (unproven); else the
    /// first listed. The log says which.
    @available(visionOS 2.0, *)
    func placement(in context: WindowPlacementContext) -> WindowPlacement {
        let windows = context.windows
        let listed = windows.map { "\($0.id ?? "nil") \($0.phase)" }.joined(separator: ", ")
        guard let request = take(), !windows.isEmpty else {
            let line = "[ui] window placement: \(windows.count) windows listed (\(listed)); the system's"
            Task { @MainActor in UIScript.log(line) }
            return WindowPlacement()
        }
        let active = windows.filter { $0.phase == .active }
        let anchor: WindowProxy
        let how: String
        if active.count == 1 {
            anchor = active[0]
            how = "the only active one"
        } else if windows.count == request.windowCount, windows.indices.contains(request.sourceIndex) {
            anchor = windows[request.sourceIndex]
            how = "listed at the old window's place, \(request.sourceIndex)"
        } else {
            anchor = windows[0]
            how = "the first listed"
        }
        let line = "[ui] window placement: \(windows.count) windows listed (\(listed)); \(request.side.rawValue) of \(how)"
        Task { @MainActor in UIScript.log(line) }
        let side = request.side
        switch side {
        case .leading: return WindowPlacement(.leading(anchor))
        case .trailing: return WindowPlacement(.trailing(anchor))
        case .above: return WindowPlacement(.above(anchor))
        case .below: return WindowPlacement(.below(anchor))
        }
    }

    /// The side of the window a drag let go of at a point: the point in the dragged tab's own space, the tab's frame in
    /// its ornament, the ornament's width (its middle is the window's) and the window's size. Past either side edge it is
    /// that side; between them, above the ornament it is above, below the window below; otherwise trailing, the side the
    /// system would use for a window's companion.
    static func side(releasedAt location: CGPoint, tabFrame: CGRect, ornamentSize: CGSize, windowSize: CGSize) -> WindowSide {
        // From the window's top middle, x to the right and y down: the ornament's bottom sits on the window's top.
        let x = tabFrame.minX + location.x - ornamentSize.width / 2
        let y = tabFrame.minY + location.y - ornamentSize.height
        if x > windowSize.width / 2 { return .trailing }
        if x < -windowSize.width / 2 { return .leading }
        if y < -ornamentSize.height { return .above }
        if y > windowSize.height { return .below }
        return x < 0 ? .leading : .trailing
    }
}
