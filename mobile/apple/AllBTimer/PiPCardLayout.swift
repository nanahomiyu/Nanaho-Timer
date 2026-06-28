#if canImport(UIKit)
import CoreGraphics
import CoreText
import UIKit

/// Pure geometry for the PiP card: where the timer and the advanced-mode
/// offset readouts sit, and at what font size.
///
/// Computed once and consumed by BOTH the Core Text renderer
/// (``PiPTimerController.drawCard``) and the sheet's SwiftUI preview, so the
/// two can never drift - a single source of truth for "what the floating card
/// looks like". All points are in the card's TOP-LEFT coordinate space
/// (SwiftUI-native); the renderer converts each element's centre to CG y-up.
/// Each element is positioned by the CENTRE of its glyph optical bounds.
///
/// The model: reserve a band for the offsets FIRST (so the timer can never
/// squish them), fit + grow the timer into the region that is left, and centre
/// the timer in the WHOLE card when it fits - only nudging it up to clear the
/// reserved band when it is too tall to centre cleanly.
struct PiPCardLayout {
    struct Element {
        let text: String
        let font: UIFont
        /// Centre of the glyph optical bounds, in card top-left points.
        let center: CGPoint
    }

    let timer: Element
    let offsets: [Element]

    /// The timer + offset readouts both fit against this base point size.
    static let baseFontSize: CGFloat = 80
    /// Padding reserved on each side of the timer so it never sits flush.
    static let horizontalPadding: CGFloat = 12
    /// Inset from the card edges for the offset readouts.
    static let edgeInset: CGFloat = 8

    /// Offset-readout tint, shared so the renderer and preview match exactly.
    static let offsetReadoutColor = (red: 0.61, green: 0.69, blue: 0.83)
    static var offsetReadoutCGColor: CGColor {
        CGColor(red: offsetReadoutColor.red, green: offsetReadoutColor.green, blue: offsetReadoutColor.blue, alpha: 1.0)
    }

    // `@MainActor`: ``fitMono`` calls the main-actor ``PiPTimerController`` fit
    // helper. Both callers (``drawCard`` and the SwiftUI preview body) are
    // already on the main actor, so the isolation is free; keeping it on the
    // methods (not the type) leaves the colour/size constants nonisolated for
    // the preview's plain computed properties.
    @MainActor
    static func compute(
        cardSize: CGSize,
        timerText: String,
        offsetTexts: [String],
        offsetScale: CGFloat,
        offsetLayout: PiPOffsetLayout,
    ) -> PiPCardLayout {
        let cardW = cardSize.width
        let cardH = cardSize.height
        let hasOffsets = !offsetTexts.isEmpty
        let s = min(max(offsetScale, PiPTimerController.minOffsetScale), PiPTimerController.maxOffsetScale)
        let useSides = hasOffsets && offsetLayout.usesSides(cardWidth: cardW, cardHeight: cardH)
        let useBottom = hasOffsets && !useSides
        // Reserved band: per-side columns (sides) or a bottom row (bottom),
        // sized by the offset-size slider. Capped so a forced layout on an
        // unsuited card still leaves the timer a region.
        let sideColW: CGFloat = useSides ? min(cardW * 0.42, (0.10 + 0.20 * s) * cardW) : 0
        let bottomRowH: CGFloat = useBottom ? min(cardH * 0.5, (0.12 + 0.30 * s) * cardH) : 0

        // Timer region = card minus the band(s). In top-left coords the bottom
        // row sits at the BOTTOM, so the region is the top `cardH - bottomRowH`.
        let regionX = sideColW
        let regionW = cardW - 2 * sideColW
        let regionH = cardH - bottomRowH
        let availW = max(0, regionW - 2 * horizontalPadding)
        let availH = regionH * 0.99
        let (timerFont, timerBounds) = fitMono(timerText, availableWidth: availW, availableHeight: availH, allowGrow: true)

        // Centre the timer in the WHOLE card when it fits; otherwise nudge it
        // UP (smaller y) just enough to clear the reserved bottom band.
        let h = timerBounds.height
        let idealCenterY = cardH / 2
        let minCenterY = h / 2                          // top of glyph at the card top
        let maxCenterY = cardH - bottomRowH - h / 2     // bottom of glyph at the band top
        let centerY = min(max(idealCenterY, minCenterY), max(minCenterY, maxCenterY))
        let timer = Element(
            text: timerText,
            font: timerFont,
            center: CGPoint(x: regionX + regionW / 2, y: centerY),
        )

        var offsetElements: [Element] = []
        if hasOffsets {
            if useSides {
                // Centred in each side column, free to use ~full height.
                let boxW = max(0, sideColW - 2 * edgeInset)
                let boxH = cardH * 0.9
                let centerXs = [sideColW / 2, cardW - sideColW / 2]
                let centerY = cardH / 2
                // A degenerate column (forced sides on a card too narrow to
                // host one) leaves no room; skip rather than fit into a zero
                // box (``fitMono`` would return the un-shrunk base font and
                // splatter giant glyphs over the timer).
                if boxW > 0 {
                    for (index, text) in offsetTexts.prefix(2).enumerated() {
                        let (font, _) = fitMono(text, availableWidth: boxW, availableHeight: boxH, allowGrow: true)
                        offsetElements.append(Element(text: text, font: font, center: CGPoint(x: centerXs[index], y: centerY)))
                    }
                }
            } else {
                // Bottom row, anchored into the bottom-left / bottom-right
                // corners (leading / trailing + bottom hug).
                let boxW = max(0, (cardW - 4 * edgeInset) / 2)
                let bottomInset: CGFloat = 6
                let boxH = max(0, bottomRowH - 2 - bottomInset)
                // When the reserved row collapses (a very short card at a small
                // offset size → ``boxH`` rounds to 0), drop the readouts instead
                // of fitting into a zero-height box - ``fitMono`` treats a 0
                // height as unconstrained and would return the 80pt base font,
                // drawing oversized glyphs across the timer.
                if boxW > 0, boxH > 0 {
                    for (index, text) in offsetTexts.prefix(2).enumerated() {
                        let (font, bounds) = fitMono(text, availableWidth: boxW, availableHeight: boxH, allowGrow: true)
                        let centerY = cardH - bottomInset - bounds.height / 2
                        let centerX = index == 0
                            ? edgeInset + bounds.width / 2
                            : cardW - edgeInset - bounds.width / 2
                        offsetElements.append(Element(text: text, font: font, center: CGPoint(x: centerX, y: centerY)))
                    }
                }
            }
        }

        return PiPCardLayout(timer: timer, offsets: offsetElements)
    }

    /// Fit ``text`` to the box at the shared base size and return the resolved
    /// monospaced-digit font plus its optical bounds (so callers can position
    /// by the glyph centre). Uses the SAME ``scaledMonoFontToFit`` the renderer
    /// uses, so the preview's sizes match the floating card to the pixel.
    @MainActor
    static func fitMono(_ text: String, availableWidth: CGFloat, availableHeight: CGFloat, allowGrow: Bool) -> (font: UIFont, bounds: CGRect) {
        let base = FontLoader.uiKitTimerFont(size: baseFontSize, weight: .bold)
        let font = PiPTimerController.scaledMonoFontToFit(
            text: text,
            baseFont: base,
            availableWidth: availableWidth,
            availableHeight: availableHeight,
            allowGrow: allowGrow,
        )
        let attr = NSAttributedString(string: text, attributes: [.font: font])
        let line = CTLineCreateWithAttributedString(attr)
        let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
        return (font, bounds)
    }
}
#endif
