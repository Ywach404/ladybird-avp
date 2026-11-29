// ladybird-avp: the page zoom's tick mark picker, which a hold on the toolbar's zoom level opens.
//
// A stepped Slider over the index of a detent rather than a track drawn here: visionOS draws a stepped slider's track
// as a row of dots, one per step, and the slider itself jumps to a pinch on a dot, scrubs under a pinch drag, snaps to
// the nearest dot and lights under the gaze, with a highlight the system sizes to the control. That is how an
// earlier visionOS project does its fine adjustment rows, with
// its rule for them: some 5 to 20 dots, as many more on a short track merge into a line. The pattern is carried, not
// the code, so no file of that project is copied here. The detents are not evenly spaced in zoom, so the slider runs over
// their index and the level shows above it.

import SwiftUI

/// The zoom levels the picker stops at.
enum ZoomDetents {
    /// Multiples of 10% only, Ladybird's own step: zoom in and zoom out add or take 0.1 and a pinch snaps to the nearest
    /// 0.1, so a level picked here leaves the toolbar's - and + on the same grid (a 67% would step to 77%, 87%, ...).
    /// From Ladybird's least zoom to its most, closer together around 100%, where most picks are.
    static let levels: [Double] = [0.3, 0.5, 0.7, 0.8, 0.9, 1.0, 1.1, 1.2, 1.3, 1.5, 1.7, 2.0, 2.5, 3.0, 4.0, 5.0]

    /// The detent nearest a zoom level, which may lie between two (a level reached with - and +).
    static func nearestIndex(to level: Double) -> Int {
        levels.indices.min(by: { abs(levels[$0] - level) < abs(levels[$1] - level) }) ?? 0
    }

    /// The level of a detent, for an index clamped to the detents.
    static func level(at index: Int) -> Double {
        levels[min(max(index, 0), levels.count - 1)]
    }
}

struct ZoomPicker: View {
    let browser: Browser
    /// The detent the slider shows, kept here rather than read from the page: the page answers a new zoom a moment
    /// later, and a slider bound to that answer would jump back under the pinch.
    @State private var index = 0.0
    @State private var isScrubbing = false

    var body: some View {
        VStack(spacing: 16) {
            Text(browser.zoomLevel, format: .percent.precision(.fractionLength(0)))
                .font(.title)
                .monospacedDigit()
                .contentTransition(.numericText())
                .accessibilityLabel("Zoom")
            Slider(value: pickedIndex, in: 0...Double(ZoomDetents.levels.count - 1), step: 1) {
                Text("Zoom")
            } minimumValueLabel: {
                Text(ZoomDetents.levels[0], format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit()
                    .fixedSize()
            } maximumValueLabel: {
                Text(ZoomDetents.levels[ZoomDetents.levels.count - 1], format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit()
                    .fixedSize()
            } onEditingChanged: { editing in
                isScrubbing = editing
            }
            // Wide enough that sixteen dots stay apart, some 30 points from one to the next, for a pinch to land on.
            .frame(width: 600)
            .accessibilityValue(Text(browser.zoomLevel, format: .percent.precision(.fractionLength(0))))
            Button("Actual Size", systemImage: "1.magnifyingglass") {
                Self.choose(ZoomDetents.nearestIndex(to: 1), for: browser)
                index = Double(ZoomDetents.nearestIndex(to: 1))
            }
            .buttonBorderShape(.capsule)
            .hoverOutline(.capsule)
        }
        // Room around the slider's thumb and the button inside the popover, whose bounds would cut their highlight.
        .padding(28)
        .onAppear {
            // NB: Opening the picker does not snap the page to a detent; the level stays as it is until a dot is picked.
            index = Double(ZoomDetents.nearestIndex(to: browser.zoomLevel))
        }
        .onChange(of: browser.zoomLevel) { _, level in
            // A zoom from elsewhere (a pinch, the page reset) while the picker is open moves its thumb too.
            if !isScrubbing && ZoomDetents.level(at: Int(index.rounded())) != level {
                index = Double(ZoomDetents.nearestIndex(to: level))
            }
        }
    }

    /// The slider's value: what the slider sets is applied, what this view sets to follow the page is not.
    private var pickedIndex: Binding<Double> {
        Binding {
            index
        } set: { newIndex in
            // One zoom per dot the thumb reaches, told apart by the dot rather than by the page's level: the page
            // answers a zoom a moment later, and a scrub there and back inside that moment must still send the return.
            let changed = Int(newIndex.rounded()) != Int(index.rounded())
            index = newIndex
            if changed {
                Self.choose(Int(newIndex.rounded()), for: browser)
            }
        }
    }

    /// What picking a dot does, live as the thumb passes it: the page lays out at that level, kept for its host as -
    /// and + keep theirs.
    static func choose(_ index: Int, for browser: Browser) {
        let level = ZoomDetents.level(at: index)
        UIScript.log("[ui] zoom picker: \(Int((level * 100).rounded()))%")
        browser.setZoom(level)
    }
}
