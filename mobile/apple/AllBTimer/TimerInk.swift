import CoreGraphics
import SwiftUI

/// Digit ink of the eight timer faces, so every live surface boxes its digits
/// by their ink instead of the font's line box (the faces' line boxes differ
/// widely: Overpass Mono's tall ascent leaves its digits high in a 1 em line,
/// DSEG has no descent). Same numbers and the same compact rule as the
/// desktop surface (`ui/src/lib/timerMetrics.ts`, `surface.css` `.ts`) and
/// Android's `TimerInk.kt`.
///
/// The table is `assets/fonts/timer-metrics.json` (generated from the shipped
/// TTFs; Inter's entry matches the full Inter-Bold with `tnum`, which is what
/// the surfaces draw), in font units.
enum TimerInk {
    /// One face: units per em, the digit advance, the ten digits' ink union and the
    /// colon's ink height (y up).
    struct Face: Equatable {
        let unitsPerEm: Int
        let digitAdvance: Int
        let xMin: Int
        let yMin: Int
        let xMax: Int
        let yMax: Int
        let colonYMin: Int
        let colonYMax: Int

        /// Digit ink above the baseline (em).
        var top: CGFloat { CGFloat(yMax) / CGFloat(unitsPerEm) }
        /// Digit ink below the baseline (em, positive = below).
        var bottom: CGFloat { CGFloat(-yMin) / CGFloat(unitsPerEm) }
        /// Smallest left side bearing of the digits (em).
        var left: CGFloat { CGFloat(max(xMin, 0)) / CGFloat(unitsPerEm) }
        /// Smallest right side bearing of the digits (em).
        var right: CGFloat { CGFloat(max(digitAdvance - xMax, 0)) / CGFloat(unitsPerEm) }
        /// Ink height (em).
        var height: CGFloat { top + bottom }

        /// How far (em of the digits) a colon drawn at ``scale`` rises to put its
        /// ink centre on the digits' (`colonDy` in `timerMetrics.ts`, in the
        /// digits' em and up-positive).
        func colonLift(scale: CGFloat) -> CGFloat {
            (CGFloat(yMax + yMin) - CGFloat(colonYMax + colonYMin) * scale) / 2 / CGFloat(unitsPerEm)
        }
    }

    static let faces: [String: Face] = [
        "inter": Face(unitsPerEm: 2048, digitAdvance: 1324, xMin: 66, yMin: -22, xMax: 1258, yMax: 1512, colonYMin: 167, colonYMax: 1253),
        "flex": Face(unitsPerEm: 2000, digitAdvance: 1318, xMin: 77, yMin: -33, xMax: 1236, yMax: 1465, colonYMin: 184, colonYMax: 1252),
        "chiron": Face(unitsPerEm: 1000, digitAdvance: 600, xMin: 31, yMin: -10, xMax: 588, yMax: 715, colonYMin: -5, colonYMax: 496),
        "atkinson": Face(unitsPerEm: 1000, digitAdvance: 632, xMin: 34, yMin: -12, xMax: 598, yMax: 681, colonYMin: -12, colonYMax: 524),
        "b612": Face(unitsPerEm: 2000, digitAdvance: 1300, xMin: 68, yMin: -17, xMax: 1200, yMax: 1520, colonYMin: -17, colonYMax: 898),
        "overpass": Face(unitsPerEm: 2000, digitAdvance: 1232, xMin: 80, yMin: -24, xMax: 1160, yMax: 1424, colonYMin: -26, colonYMax: 970),
        "jetbrains": Face(unitsPerEm: 1000, digitAdvance: 600, xMin: 55, yMin: -10, xMax: 552, yMax: 740, colonYMin: -10, colonYMax: 560),
        "seg7": Face(unitsPerEm: 1000, digitAdvance: 816, xMin: 99, yMin: 0, xMax: 717, yMax: 1000, colonYMin: 219, colonYMax: 754),
    ]

    /// The built-in look's face.
    static let defaultFace = "inter"

    static let inter = faces[defaultFace]!

    /// The face of timer font ``id`` (unknown ids: Inter, the default face).
    static func forFace(_ id: String) -> Face { faces[id] ?? inter }

    /// The even margin around the ink of a live surface's digits, in em of the
    /// digit size (`surface.css` `--pad-y` / `--pad-x`): as little empty space
    /// as reads well, the same on every face.
    static let padYEm: CGFloat = 0.2
    static let padXEm: CGFloat = 0.26

    /// Gap between the digits' ink and the offset rail's ink, and between rail
    /// rows / side-column readouts, in em of the offset size (`surface.css`
    /// `.ts-offs` margin-top and row-gap 0.36em).
    static let offsetGapEm: CGFloat = 0.36
}

/// Box a readout `Text` (or the segmented ``TimerReadoutText``) by its INK:
/// the reported size is the digits' ink box at ``size`` points, the baseline
/// sits ``Face/top`` below the box top (SwiftUI's own first-text baseline, so
/// no line-box metric is assumed), the side bearings are trimmed. Glyphs and a
/// halo still draw past the box; the caller adds the margin.
struct InkBoxed: ViewModifier {
    let ink: TimerInk.Face
    let size: CGFloat

    func body(content: Content) -> some View {
        content
            .fixedSize()
            .padding(.leading, -ink.left * size)
            .padding(.trailing, -ink.right * size)
            .alignmentGuide(.top) { d in d[.firstTextBaseline] - ink.top * size }
            .frame(height: ink.height * size, alignment: .top)
    }
}

extension View {
    /// ``InkBoxed``: this readout's digits boxed by their ink.
    func inkBoxed(_ ink: TimerInk.Face, size: CGFloat) -> some View {
        modifier(InkBoxed(ink: ink, size: size))
    }
}
