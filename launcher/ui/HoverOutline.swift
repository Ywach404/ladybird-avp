// ladybird-avp: where the ornament's gaze highlights are, for a screenshot.
//
// The simulator's command line has no pointer, so it never shows a hover effect; a launch with
// LADYBIRD_AVP_SHOW_HOVER=1 outlines each control's hover shape instead. The outline is drawn inside the same views
// as the highlight, so whatever would cut the highlight off (a scroll view's bounds, the ornament's) cuts the outline
// off too, and the screenshot shows it.

import SwiftUI

extension View {
    /// Outlines the given shape over the view when the launch asks for hover outlines.
    func hoverOutline<S: Shape>(_ shape: S) -> some View {
        overlay {
            if HoverOutline.isShown {
                shape.stroke(.red, lineWidth: 2).allowsHitTesting(false)
            }
        }
    }
}

enum HoverOutline {
    static let isShown = ProcessInfo.processInfo.environment["LADYBIRD_AVP_SHOW_HOVER"] == "1"
}
