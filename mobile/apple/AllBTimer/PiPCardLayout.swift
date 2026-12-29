#if canImport(UIKit)
import CoreGraphics
import CoreText
import UIKit

/// Pure geometry for the PiP card: where the timer and the advanced-mode
/// offset readouts sit, and at what font size.
///
/// Computed once and consumed by BOTH the Core Text renderer
/// (``PiPTimerController.drawCard``) and the setup screen's SwiftUI preview, so the
/// two can never drift - a single source of truth for "what the floating card
/// looks like". All points are in the card's TOP-LEFT coordinate space
/// (SwiftUI-native); the renderers convert each element's line origin to CG
/// y-up.
///
/// Every element is boxed by its digits' INK (``TimerInk``: the face's digit
/// ink height, the line's advance minus the digits' side bearings), never by
/// the font's line box or the drawn glyphs' optical bounds, so every face sits
/// centred and a readout never jumps when its digits change. The main timer
/// fits the card with the compact even margin (``TimerInk/padXEm`` /
/// ``TimerInk/padYEm`` of its size) on its tighter axis.
///
/// The model: reserve a band for the offsets FIRST (so the timer can never
/// squish them), fit + grow the timer into the region that is left, and centre
/// the timer in the WHOLE card when it fits - only nudging it up to clear the
/// reserved band when it is too tall to centre cleanly.
struct PiPCardLayout {
    struct Element {
        let text: String
        let font: UIFont
        /// Centre of the ink box, in card top-left points.
        let center: CGPoint
        /// Size of the ink box (points).
        let inkSize: CGSize
        /// The face's digit ink.
        let ink: TimerInk.Face
        /// The line's origin (pen start on the baseline), in card top-left
        /// points: where both renderers start the line.
        let origin: CGPoint
        /// The face's colon geometry (the timer; offsets have no colons).
        var colonStyle: ColonStyle = .none

        init(text: String, fit: Fit, center: CGPoint, colonStyle: ColonStyle = .none) {
            self.text = text
            self.font = fit.font
            self.center = center
            self.inkSize = fit.inkSize
            self.ink = fit.ink
            self.origin = CGPoint(
                x: center.x - fit.inkSize.width / 2 - fit.ink.left * fit.font.pointSize,
                y: center.y - fit.inkSize.height / 2 + fit.ink.top * fit.font.pointSize,
            )
            self.colonStyle = colonStyle
        }
    }

    /// A fitted readout: the font and its ink box.
    struct Fit {
        let font: UIFont
        let ink: TimerInk.Face
        let inkSize: CGSize

        @MainActor
        func resized(_ size: CGFloat) -> Fit {
            let k = size / font.pointSize
            guard abs(k - 1) > 0.0001 else { return self }
            return Fit(font: PiPTimerController.monospacedDigitVariant(of: font.withSize(size)), ink: ink,
                       inkSize: CGSize(width: inkSize.width * k, height: inkSize.height * k))
        }
    }

    let timer: Element
    let offsets: [Element]
    /// The offsets' tags (`+5s`), one each; empty when they are off.
    var tags: [Element] = []

    /// Where one readout and its tag may stand: ``align`` 0 leading, 1 trailing.
    private struct Cell {
        let minX: CGFloat, maxX: CGFloat, align: CGFloat, height: CGFloat
        func left(_ width: CGFloat) -> CGFloat { minX + (maxX - minX - width) * align }
    }

    /// Room the rhythm aids reserve beside the digits, in em of the digit
    /// size (``PiPTimerController/cueReserve``): the gutter on the left and the note lane below
    /// or above. Reserved like the offset band, before the timer grows into
    /// the card, so the aids never cover the digits; Window Accent takes none
    /// (``none`` keeps the original geometry). A large approach circle
    /// and the brackets' way in only have to stay on the card (``out``).
    ///
    /// ``growH``: points the card was made taller by so the lane costs no
    /// digit size (``laneGrowth``, PiP only). The offset band and the auto
    /// placement read the card WITHOUT it, so the offsets keep the size and
    /// place they have on the user's card; only the timer block gets the
    /// extra height. Keep the gutter inside the card. Once the floating window
    /// reaches its maximum width, a wider buffer can make it shorter.
    struct CueReserve: Equatable, Hashable {
        var leftEm: CGFloat = 0
        var laneEm: CGFloat = 0
        var laneAbove = false
        var growH: CGFloat = 0
        /// Half the approach circle at its start, and the brackets' outer end at theirs (em).
        var reachEm: CGFloat = 0
        var wayEm: CGFloat = 0

        static let none = CueReserve()

        /// The margins `text` (its ink `width` em) needs on the card's edges for those two, in em.
        @MainActor
        func out(text: String, fontId: String, style: ColonStyle, width: CGFloat) -> CueOut {
            guard reachEm > 0 || wayEm > 0 else { return CueOut() }
            let ink = TimerInk.forFace(fontId)
            let secs = CueMetrics.seconds(text: text, fontId: fontId, style: style)
            return CueOut(
                reach: reachEm, way: wayEm, size: CGSize(width: width, height: ink.height), pip: ink.top / 2,
                from: secs.map { $0.left - ink.left } ?? 0, to: secs.map { $0.right - ink.left } ?? width,
            )
        }
    }

    /// The timer + offset readouts both fit against this base point size.
    static let baseFontSize: CGFloat = 80
    /// Inset from the card edges for the offset readouts.
    static let edgeInset: CGFloat = 8
    /// And from the card's foot for a bottom row.
    static let bottomInset: CGFloat = 6
    /// Estimate the floating window from its area and longest side. Use a small
    /// estimate so the layout leaves enough room for the rounded corners.
    static let shownArea: CGFloat = 58_000, shownLongest: CGFloat = 360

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
        fontId: String = "inter",
        cueReserve: CueReserve = .none,
        tags: [String]? = nil,
        window: CGSize? = nil,
        timerOnly: Bool = false,
    ) -> PiPCardLayout {
        let cardW = cardSize.width
        let cardH = cardSize.height
        // The user's card: the offsets are sized and placed against it (a
        // lane-grown card keeps them as they are without the aids).
        let baseH = max(0, cardH - cueReserve.growH)
        let hasOffsets = !offsetTexts.isEmpty
        let s = min(max(offsetScale, PiPTimerController.minOffsetScale), PiPTimerController.maxOffsetScale)
        let useSides = hasOffsets && offsetLayout.usesSides(cardWidth: cardW, cardHeight: baseH)
        // Below its default the slider also shrinks readouts that the card's other side holds
        // (a tall card's width), so each of its steps shows; from the default on they fill it.
        let share = min(1, 0.6 + 0.4 * (s - PiPTimerController.minOffsetScale)
            / (PiPTimerController.defaultOffsetScale - PiPTimerController.minOffsetScale))
        // Reserved band: per-side columns (sides) or a bottom row (bottom),
        // sized by the offset-size slider. Capped so a forced layout on an
        // unsuited card still leaves the timer a region.
        let sideColW: CGFloat = useSides ? min(cardW * 0.42, (0.10 + 0.20 * s) * cardW) : 0
        let bottomRowH = useSides ? 0 : bottomBand(cardHeight: baseH, offsetCount: offsetTexts.count, offsetScale: s)

        // Timer region = card minus the band(s). In top-left coords the bottom
        // row sits at the BOTTOM, so the region is the top `cardH - bottomRowH`.
        let regionX = sideColW
        let regionW = cardW - 2 * sideColW
        let regionH = cardH - bottomRowH
        let colonStyle = ColonStyle.forFace(fontId)
        // The timer's ink plus the even margin fills the region on its tighter axis.
        var timerFit = fitMono(
            timerText, availableWidth: max(0, regionW), availableHeight: regionH, allowGrow: true,
            fontId: fontId, colonStyle: colonStyle, padXEm: TimerInk.padXEm, padYEm: TimerInk.padYEm,
            extraWidthEm: cueReserve.leftEm, extraHeightEm: cueReserve.laneEm,
        )

        // A large approach circle and the brackets' way in stay on the card: smaller digits where
        // they would leave it. They may pass over the offsets, so they count from the card's edges.
        let laneTop = cueReserve.laneAbove ? cueReserve.laneEm : 0, laneBottom = cueReserve.laneEm - laneTop
        let widthEm = timerFit.inkSize.width / timerFit.font.pointSize, heightEm = timerFit.ink.height
        let out = cueReserve.out(text: timerText, fontId: fontId, style: colonStyle, width: widthEm)
        // (edge, em kept from it) pairs per side.
        let lefts = [(regionX, TimerInk.padXEm + cueReserve.leftEm), (0, out.left)]
        let rights = [(regionX + regionW, TimerInk.padXEm), (cardW, out.right)]
        let tops = [(CGFloat(0), TimerInk.padYEm + laneTop), (0, out.top)]
        let bottoms = [(cardH - bottomRowH, TimerInk.padYEm + laneBottom), (cardH, out.bottom)]
        if out != CueOut() {
            var size = timerFit.font.pointSize
            for a in lefts { for b in rights { size = min(size, (b.0 - a.0) / (a.1 + widthEm + b.1)) } }
            for a in tops { for b in bottoms { size = min(size, (b.0 - a.0) / (a.1 + heightEm + b.1)) } }
            timerFit = timerFit.resized(max(size, 0.1))
        }

        // Centre the timer in the WHOLE card when it fits; otherwise nudge it
        // UP (smaller y) just enough to clear the reserved bottom band (its
        // margin included). With rhythm-aid room the block (digits + room) is
        // placed that way and the digits sit beside / above / below the room.
        let fs = timerFit.font.pointSize
        let laneH = cueReserve.laneEm * fs
        let h = timerFit.inkSize.height + 2 * TimerInk.padYEm * fs + laneH
        let idealCenterY = cardH / 2
        let minCenterY = h / 2                          // top margin at the card top
        let maxCenterY = cardH - bottomRowH - h / 2     // bottom margin at the band top
        var centerY = min(max(idealCenterY, minCenterY), max(minCenterY, maxCenterY))
        var centerX = regionX + regionW / 2
        if cueReserve != .none {
            centerY += cueReserve.laneAbove ? laneH / 2 : -laneH / 2
            centerX += cueReserve.leftEm * fs / 2
        }
        if out != CueOut() {
            func kept(_ v: CGFloat, _ low: [(CGFloat, CGFloat)], _ high: [(CGFloat, CGFloat)], _ half: CGFloat) -> CGFloat {
                let least = low.map { $0.0 + $0.1 * fs }.max()! + half, most = high.map { $0.0 - $0.1 * fs }.min()! - half
                return min(max(v, least), max(least, most))
            }
            centerX = kept(centerX, lefts, rights, timerFit.inkSize.width / 2)
            centerY = kept(centerY, tops, bottoms, timerFit.inkSize.height / 2)
        }
        let timer = Element(
            text: timerText,
            fit: timerFit,
            center: CGPoint(x: centerX, y: centerY),
            colonStyle: colonStyle,
        )

        // A fit that asks only for the digits' size leaves the readouts out (their room is taken above).
        guard hasOffsets, !timerOnly else { return PiPCardLayout(timer: timer, offsets: []) }

        /// The readouts and tags with `edge` kept free at the card's sides and `bottomInset` under a bottom row.
        func laid(_ edge: CGFloat, _ bottomInset: CGFloat, _ tags: [String]?) -> PiPCardLayout {
            var offsetElements: [Element] = []
            var cells: [Cell] = []
            if useSides {
                // Centred in each side column, free to use ~full height.
                let boxW = max(0, sideColW - edgeInset - edge)
                let boxH = baseH * 0.9
                let centerXs = [edge + boxW / 2, cardW - edge - boxW / 2]
                let centerY = cardH / 2
                // A degenerate column (forced sides on a card too narrow to
                // host one) leaves no room; skip rather than fit into a zero
                // box (``fitMono`` would return the un-shrunk base font and
                // splatter giant glyphs over the timer).
                if boxW > 0, offsetTexts.count <= 2 {
                    for (index, text) in offsetTexts.enumerated() {
                        let fit = fitMono(text, availableWidth: boxW, availableHeight: boxH * share, allowGrow: true, fontId: fontId)
                        offsetElements.append(Element(text: text, fit: fit, center: CGPoint(x: centerXs[index], y: centerY)))
                        cells.append(Cell(minX: centerXs[index] - boxW / 2, maxX: centerXs[index] + boxW / 2, align: 0.5, height: boxH))
                    }
                } else if boxW > 0 {
                    // With three to six, the first ceil(n / 2) readouts
                    // stacked in the left column, the rest in the right one
                    // (the desktop sides layout), one shared size.
                    let half = (offsetTexts.count + 1) / 2
                    let rowH = boxH / CGFloat(half)
                    let inkH = rowInkHeight(boxH, rows: half, fontId: fontId)
                    let fit = fitMono("00", availableWidth: boxW, availableHeight: min(rowH * 0.8, inkH) * share, allowGrow: true, fontId: fontId)
                    let bounds = fit.inkSize
                    // Stacked readouts keep at least the desktop / Android row gap.
                    let pitch = max(rowH, bounds.height + TimerInk.offsetGapEm * fit.font.pointSize)
                    for (index, text) in offsetTexts.enumerated() {
                        let column = index < half ? 0 : 1
                        let row = index < half ? index : index - half
                        let rows = column == 0 ? half : offsetTexts.count - half
                        let top = centerY - CGFloat(rows) * pitch / 2
                        let y = top + (CGFloat(row) + 0.5) * pitch
                        let x = column == 0
                            ? sideColW - edgeInset - bounds.width / 2
                            : cardW - sideColW + edgeInset + bounds.width / 2
                        offsetElements.append(Element(text: text, fit: fit, center: CGPoint(x: x, y: y)))
                        let minX = column == 0 ? edge : cardW - sideColW + edgeInset
                        cells.append(Cell(minX: minX, maxX: minX + boxW, align: column == 0 ? 1 : 0,
                                          height: min(pitch * 0.78, 2 * min(y, cardH - y) - 4)))
                    }
                }
            } else {
                // Bottom row, anchored into the bottom-left / bottom-right
                // corners (leading / trailing + bottom hug).
                let boxW = max(0, (cardW - 2 * edge - 2 * edgeInset) / 2)
                let boxH = max(0, bottomRowH - 2 - bottomInset)
                // When the reserved row collapses (a very short card at a small
                // offset size → ``boxH`` rounds to 0), drop the readouts instead
                // of fitting into a zero-height box - ``fitMono`` treats a 0
                // height as unconstrained and would return the 80pt base font,
                // drawing oversized glyphs across the timer.
                if boxW > 0, boxH > 0, offsetTexts.count <= 2 {
                    for (index, text) in offsetTexts.enumerated() {
                        let fit = fitMono(text, availableWidth: boxW * share, availableHeight: boxH, allowGrow: true, fontId: fontId)
                        let bounds = fit.inkSize
                        let centerY = cardH - bottomInset - bounds.height / 2
                        let centerX = index == 0
                            ? edge + bounds.width / 2
                            : cardW - edge - bounds.width / 2
                        offsetElements.append(Element(text: text, fit: fit, center: CGPoint(x: centerX, y: centerY)))
                        let minX = index == 0 ? edge : cardW - edge - boxW
                        cells.append(Cell(minX: minX, maxX: minX + boxW, align: CGFloat(index), height: boxH))
                    }
                } else if boxW > 0, boxH > 0 {
                    // With three to six, use the desktop rail, up to three per
                    // row spread edge to edge, four to six in two rows of
                    // ceil(n / 2) columns, one shared size.
                    let n = offsetTexts.count
                    let cols = n <= 3 ? n : (n + 1) / 2
                    let rows = (n + cols - 1) / cols
                    // Two rows sit 0.36 em apart, the desktop / Android rail gap
                    // (a fixed 2 pt left them nearly touching on a tall card).
                    let rowH = rowInkHeight(boxH, rows: rows, fontId: fontId)
                    let cellW = (cardW - 2 * edge) / CGFloat(cols) * 0.7
                    let fit = fitMono("00", availableWidth: cellW * share, availableHeight: rowH, allowGrow: true, fontId: fontId)
                    let bounds = fit.inkSize
                    let rowGap = TimerInk.offsetGapEm * fit.font.pointSize
                    let travel = cardW - 2 * edge - bounds.width
                    for (index, text) in offsetTexts.enumerated() {
                        let row = index / cols
                        let col = index % cols
                        let centerX = edge + bounds.width / 2 + (cols > 1 ? travel * CGFloat(col) / CGFloat(cols - 1) : 0)
                        let rowFromBottom = rows - 1 - row
                        let centerY = cardH - bottomInset - bounds.height / 2 - CGFloat(rowFromBottom) * (bounds.height + rowGap)
                        offsetElements.append(Element(text: text, fit: fit, center: CGPoint(x: centerX, y: centerY)))
                        // The columns' own widths, a gap apart, flush with both edges.
                        let gap: CGFloat = 8
                        let width = (cardW - 2 * edge - gap * CGFloat(cols - 1)) / CGFloat(cols)
                        let minX = edge + (width + gap) * CGFloat(col)
                        cells.append(Cell(minX: minX, maxX: minX + width, align: cols > 1 ? CGFloat(col) / CGFloat(cols - 1) : 0, height: bounds.height))
                    }
                }
            }

            guard let tags, !offsetElements.isEmpty, tags.count >= offsetElements.count else {
                return PiPCardLayout(timer: timer, offsets: offsetElements)
            }
            let labelled = tagged(offsetElements, tags: tags, cells: cells, stacks: useSides, share: useSides ? 0.9 * share + 0.1 * max(0, s - PiPTimerController.defaultOffsetScale)
                / (PiPTimerController.maxOffsetScale - PiPTimerController.defaultOffsetScale) : share, fontId: fontId)
            return PiPCardLayout(timer: timer, offsets: labelled.values, tags: labelled.tags)
        }

        /// `lift` is how much further from the corners a side column stands than on the user's card.
        func placed(_ corner: Corner, lift: CGFloat) -> PiPCardLayout {
            if !useSides {
                let inset = corner.bottomInsets(card: cardSize)
                return laid(inset.edge, inset.bottom, tags)
            }
            // Side columns hang on the card's middle: only a column that reaches a corner moves in,
            // no further than it must.
            func columns(_ tags: [String]?) -> PiPCardLayout {
                let near = laid(edgeInset, 0, tags)
                func whole(_ c: PiPCardLayout) -> Bool {
                    c.offsets.count == near.offsets.count && c.clears(corner, card: cardSize, lift: lift)
                }
                var low = edgeInset, high = min(corner.radius + edgeInset, sideColW - edgeInset - 1)
                guard !whole(near), high > low else { return near }
                var best = laid(high, 0, tags)
                if !whole(best) {
                    let wider = min(1.53 * corner.contRadius + edgeInset, sideColW - edgeInset - 1)
                    if wider > high {
                        high = wider
                        best = laid(high, 0, tags)
                    }
                }
                guard whole(best) else { return near }
                for _ in 0..<6 {
                    let mid = (low + high) / 2, next = laid(mid, 0, tags)
                    if whole(next) { (high, best) = (mid, next) } else { low = mid }
                }
                return best
            }
            let labelled = columns(tags)
            let gone = tags != nil && (labelled.tags.isEmpty || !labelled.clears(corner, card: cardSize, lift: lift))
            return gone ? columns(nil) : labelled
        }

        let shown = Corner(card: cardSize, window: window)
        guard cueReserve.growH > 0 else { return placed(shown, lift: 0) }
        // A card grown for the note lane keeps its offsets as they are without it, unless its final
        // continuous corner would cut them there.
        let kept = placed(Corner(card: CGSize(width: cardW, height: baseH), window: window), lift: cueReserve.growH / 2)
        return kept.clears(shown.bare, card: cardSize) ? kept : placed(shown, lift: 0)
    }

    /// Estimated upper bound in points for the longer side of a floating PiP window.
    static let openedWindowLongest: CGFloat = 467

    /// Estimate the continuous corner radius in points from the window's shorter side.
    static func windowCornerRadius(shortSide: CGFloat) -> CGFloat {
        guard shortSide > 0 else { return 0 }
        return min(shortSide / 2, 2.5 + 0.15 * shortSide, 11.5 + 0.075 * shortSide, 32)
    }

    /// Size (points) of the system PiP window for `card`: the live reported
    /// `window` while PiP is up and matches `card`'s aspect, else the size the
    /// system opens for this card.
    static func previewWindowSize(for card: CGSize, reported window: CGSize? = nil) -> CGSize {
        let w = max(card.width, 1), h = max(card.height, 1)
        if let window, window.width > 0, window.height > 0,
           abs(window.width * h / w - window.height) <= 2 {
            return window
        }
        let scale = openedWindowLongest / max(w, h)
        return CGSize(width: w * scale, height: h * scale)
    }

    /// Continuous corner radius in `card`'s own coordinate space (points),
    /// scaled from the real system PiP window's corner radius. Scaling `card`
    /// to any preview box scales this corner by the same factor.
    static func previewCornerRadius(for card: CGSize, window: CGSize? = nil) -> CGFloat {
        let w = max(card.width, 1)
        let win = previewWindowSize(for: card, reported: window)
        let scale = win.width / w
        return windowCornerRadius(shortSide: min(win.width, win.height)) / scale
    }

    /// The system rounds the floating window's corners, by its size on the screen and not by the
    /// card's: a rounding of the same points takes far more of a tall card, which is shown small.
    struct Corner {
        /// The circular-equivalent rounding, the continuous corner radius, and
        /// the air a readout keeps from them, in card points.
        private(set) var radius: CGFloat, contRadius: CGFloat, air: CGFloat
        /// The rounding alone.
        var bare: Corner { var c = self; c.air = 0; return c }

        /// Apple's `.continuous` corner starts curving at `1.53 * R` from the
        /// corner and stays inside the superellipse with exponent `3.30`.
        private static let continuousReach: CGFloat = 1.53
        private static let continuousPower: CGFloat = 3.30

        /// `window` is the size the system reports. It counts only where it rounds more than the
        /// size a card floats at (a card pinched small), so a report moves nothing on the others.
        init(card: CGSize, window: CGSize? = nil) {
            let w = max(card.width, 1), h = max(card.height, 1)
            var scale = min((PiPCardLayout.shownArea / (w * h)).squareRoot(), PiPCardLayout.shownLongest / max(w, h))
            // A report from before a resize has another shape.
            if let window, window.width > 0, abs(window.width * h / w - window.height) <= 2 { scale = min(scale, window.width / w) }
            let shortSide = min(w, h) * scale
            radius = Self.shown(shortSide) / scale
            contRadius = PiPCardLayout.previewCornerRadius(for: card, window: window)
            air = 2 / scale
        }

        /// Conservative rounding allowance for a window with a shorter side of `side` points.
        static func shown(_ side: CGFloat) -> CGFloat {
            min(side / 2, 8 + 0.135 * side, max(25, 0.135 * side), 35)
        }

        /// Whether a box that keeps `x` and `y` from the nearest edges clears
        /// both the circular bound and Apple's `.continuous` corner curve.
        func clears(_ x: CGFloat, _ y: CGFloat) -> Bool {
            let dx = radius - x, dy = radius - y
            if dx > 0, dy > 0, hypot(dx, dy) > max(radius - air, 0) { return false }
            let s = Self.continuousReach * contRadius
            let ux = s - x, uy = s - y
            if ux > 0, uy > 0, s > 0, pow(ux / s, Self.continuousPower) + pow(uy / s, Self.continuousPower) > 1 {
                return false
            }
            return true
        }

        /// The bottom row's insets: the usual ones where they clear the corner. A wide card gives
        /// up width, so the row keeps its height; a tall one a little of both.
        func bottomInsets(card: CGSize) -> (edge: CGFloat, bottom: CGFloat) {
            let edge = PiPCardLayout.edgeInset, bottom = PiPCardLayout.bottomInset
            if clears(edge, bottom) { return (edge, bottom) }
            var needX = edge, needY = bottom
            let within = max(radius - air, 0), up = radius - bottom
            if card.width > card.height {
                needX = max(needX, radius - max(0, within * within - up * up).squareRoot())
            } else {
                let both = radius - within / 2.0.squareRoot()
                needX = max(needX, both); needY = max(needY, both)
            }
            let s = Self.continuousReach * contRadius
            if card.width > card.height {
                let uy = s - bottom
                if uy > 0, s > 0 {
                    let rem = max(0, 1 - pow(min(uy / s, 1), Self.continuousPower))
                    needX = max(needX, s * (1 - pow(rem, 1 / Self.continuousPower)))
                }
            } else if s > 0 {
                let both = s * (1 - pow(0.5, 1 / Self.continuousPower))
                needX = max(needX, both); needY = max(needY, both)
            }
            return (needX, needY)
        }
    }

    /// Every number and tag is clear of the window's rounded corners.
    func clears(_ corner: Corner, card: CGSize, lift: CGFloat = 0) -> Bool {
        (offsets + tags).allSatisfy { e in
            let x = min(e.center.x, card.width - e.center.x) - e.inkSize.width / 2
            let y = min(e.center.y, card.height - e.center.y) - e.inkSize.height / 2 - lift
            return corner.clears(x + 0.01, y + 0.01)
        }
    }

    /// The readouts with their tags, inside the room the readouts have without them: neither the
    /// card nor the timer changes. The tag stands before its readout on one baseline, as on every
    /// surface; in a side column over it where that leaves it larger. One size for the card.
    @MainActor
    private static func tagged(
        _ offsets: [Element], tags: [String], cells: [Cell], stacks: Bool, share: CGFloat, fontId: String,
    ) -> (values: [Element], tags: [Element]) {
        let ratio: CGFloat = 0.62, gap: CGFloat = 0.24
        // Em widths: the system face is spaced wider the smaller it is, so fit with a small one.
        func width(_ tag: String, _ size: CGFloat = 8) -> CGFloat {
            inkSize(tag, font: .systemFont(ofSize: size, weight: .bold), ink: TimerInk.inter, colonStyle: .none).width / size
        }
        let first = offsets[0], size = first.font.pointSize
        let valueW = first.inkSize.width / size, valueH = first.ink.height, tagH = TimerInk.inter.height
        let widest = max(tags.prefix(offsets.count).map { width($0) }.max() ?? 0, 0.01)
        // A side column widens with the slider itself; the other room is the card's (a tag over its
        // readout keeps a little of it for the steps above the default).
        let roomW = (cells.map { $0.maxX - $0.minX }.min() ?? 0) * (stacks ? 1 : share)
        let roomH = (cells.map(\.height).min() ?? 0) * (stacks ? share : 1)

        var value = min(size, roomW / (valueW + gap + ratio * widest)), tag = ratio * value
        var stacked = false
        if stacks {
            let over = min(size, roomH / (valueH + gap + ratio * tagH))
            // Over its readout it may reach a little into the column's margin.
            let overTag = min(ratio * over, (roomW + 0.75 * edgeInset) / widest)
            if overTag > tag { (value, tag, stacked) = (over, overTag, true) }
        }
        // A card too small for both: the tags give way, and the numbers have their room again.
        guard tag >= leastTagSize else { return (offsets, []) }
        let base = fontId == "inter" ? FontLoader.uiKitTimerFont(size: value, weight: .bold) : FontLoader.uiKitTimerFont(id: fontId, size: value)
        let valueFont = PiPTimerController.monospacedDigitVariant(of: base), tagFont = UIFont.systemFont(ofSize: tag, weight: .bold)
        var values: [Element] = [], labels: [Element] = []
        for (i, offset) in offsets.enumerated() {
            let v = Fit(font: valueFont, ink: first.ink, inkSize: CGSize(width: valueW * value, height: valueH * value))
            let t = Fit(font: tagFont, ink: TimerInk.inter, inkSize: CGSize(width: width(tags[i], tag) * tag, height: tagH * tag))
            let cell = cells[i]
            var vCenter: CGPoint, tCenter: CGPoint
            if stacked {
                let height = t.inkSize.height + gap * value + v.inkSize.height, top = offset.center.y - height / 2
                tCenter = CGPoint(x: cell.left(t.inkSize.width) + t.inkSize.width / 2, y: top + t.inkSize.height / 2)
                vCenter = CGPoint(x: cell.left(v.inkSize.width) + v.inkSize.width / 2, y: top + height - v.inkSize.height / 2)
            } else {
                let left = cell.left(t.inkSize.width + gap * value + v.inkSize.width)
                let bottom = stacks ? offset.center.y + v.inkSize.height / 2 : offset.center.y + offset.inkSize.height / 2
                tCenter = CGPoint(x: left + t.inkSize.width / 2, y: bottom - t.inkSize.height / 2)
                vCenter = CGPoint(x: left + t.inkSize.width + gap * value + v.inkSize.width / 2, y: bottom - v.inkSize.height / 2)
            }
            values.append(Element(text: offset.text, fit: v, center: vCenter))
            labels.append(Element(text: tags[i], fit: t, center: tCenter))
        }
        return (values, labels)
    }

    /// The bottom offset row's height on a card ``cardHeight`` tall (0 with
    /// no offsets): the 1.2.x band, taller for a two-row rail (four to six
    /// readouts keep most of a single row's height). Capped at half the card
    /// so a forced layout still leaves the timer a region.
    nonisolated static func bottomBand(cardHeight: CGFloat, offsetCount: Int, offsetScale s: CGFloat) -> CGFloat {
        guard offsetCount > 0 else { return 0 }
        let railRows: CGFloat = offsetCount > 3 ? 1.7 : 1
        return min(cardHeight * 0.5, (0.12 + 0.30 * s) * cardHeight * railRows)
    }

    /// PiP: how many points to add to the card's height so the note lane
    /// and a large approach circle cost no digit size (0 when the lane fits the card's slack, as at the
    /// 260x135 / 235x145 defaults). The digits keep the size they have with
    /// the gutter alone; ``timerText`` is a REFERENCE readout of the live
    /// shape ("00:00:00" / "00:00"), so the card does not change size when
    /// the minutes lose a digit. Grow only the height so a wider buffer cannot
    /// pin the floating window at its maximum width.
    @MainActor
    static func laneGrowth(
        cardSize: CGSize,
        timerText: String,
        offsetCount: Int,
        offsetScale: CGFloat,
        offsetLayout: PiPOffsetLayout,
        fontId: String,
        cueReserve: CueReserve,
    ) -> CGFloat {
        guard cueReserve.laneEm > 0 || cueReserve.reachEm > 0 else { return 0 }
        var gutterOnly = cueReserve
        gutterOnly.laneEm = 0
        gutterOnly.reachEm = 0
        gutterOnly.growH = 0
        let offsets = Array(repeating: "00", count: max(0, offsetCount))
        let target = compute(
            cardSize: cardSize, timerText: timerText, offsetTexts: offsets, offsetScale: offsetScale,
            offsetLayout: offsetLayout, fontId: fontId, cueReserve: gutterOnly, timerOnly: true,
        ).timer
        let fs = target.font.pointSize
        let s = min(max(offsetScale, PiPTimerController.minOffsetScale), PiPTimerController.maxOffsetScale)
        let sides = offsetCount > 0 && offsetLayout.usesSides(cardWidth: cardSize.width, cardHeight: cardSize.height)
        let band = sides ? 0 : bottomBand(cardHeight: cardSize.height, offsetCount: offsetCount, offsetScale: s)
        let out = cueReserve.out(text: timerText, fontId: fontId, style: ColonStyle.forFace(fontId), width: target.inkSize.width / fs)
        let laneTop = cueReserve.laneAbove ? cueReserve.laneEm : 0
        var need: CGFloat = 0
        for top in [TimerInk.padYEm + laneTop, out.top] {
            for (bottom, below) in [(TimerInk.padYEm + cueReserve.laneEm - laneTop, band), (out.bottom, 0)] {
                need = max(need, target.inkSize.height + (top + bottom) * fs + below)
            }
        }
        let short = need - cardSize.height
        // A hair over, so rounding never leaves the fit a fraction small.
        return short > 0.01 ? (short + 0.01) : 0
    }

    /// Least size of the timer and of an offset on a card the size sliders offer, and of a tag on any (points).
    nonisolated static let leastTimerSize: CGFloat = 9, leastOffsetSize: CGFloat = 5, leastTagSize: CGFloat = 4

    /// What the size panel sizes: a readout shape with its offsets, their tags and the rhythm aids.
    struct Shape: Equatable {
        static func == (a: Shape, b: Shape) -> Bool {
            a.timerText == b.timerText && a.offsetCount == b.offsetCount && a.offsetScale == b.offsetScale && a.offsetLayout == b.offsetLayout
                && a.fontId == b.fontId && a.tags == b.tags && a.cue?.config == b.cue?.config && a.cue?.aids == b.cue?.aids
        }

        var timerText: String
        var offsetCount = 0
        var offsetScale: CGFloat = PiPTimerController.defaultOffsetScale
        var offsetLayout = PiPOffsetLayout.defaultValue
        var fontId = "inter"
        var tags: [String]?
        /// The aids' config and the ones laid out; nil with none on.
        var cue: (config: [Int32], aids: Int32)?
    }

    /// Every readout is on a card of `size` with its aids, whole and large enough to read.
    @MainActor
    static func showsAll(_ size: CGSize, _ s: Shape) -> Bool { layout(size, s) != nil }

    /// Where the offsets of this card stand; nil where neither place shows every readout. Automatic
    /// takes the other place on a card whose usual one loses a number.
    @MainActor
    static func layout(_ size: CGSize, _ s: Shape) -> PiPOffsetLayout? {
        guard s.offsetCount > 0, s.offsetLayout == .auto else { return showsAll(size, s, in: s.offsetLayout) ? s.offsetLayout : nil }
        let sides = s.offsetLayout.usesSides(cardWidth: size.width, cardHeight: size.height)
        return (sides ? [.sides, .bottom] : [.bottom, .sides]).first { showsAll(size, s, in: $0) }
    }

    @MainActor
    private static func showsAll(_ size: CGSize, _ s: Shape, in layout: PiPOffsetLayout) -> Bool {
        let offsets = Array(repeating: "00", count: max(0, s.offsetCount))
        func card(_ size: CGSize, _ reserve: CueReserve, _ tags: [String]?, timerOnly: Bool = false) -> PiPCardLayout {
            compute(
                cardSize: size, timerText: s.timerText, offsetTexts: offsets, offsetScale: s.offsetScale,
                offsetLayout: layout, fontId: s.fontId, cueReserve: reserve, tags: tags, timerOnly: timerOnly,
            )
        }
        // Too small without the aids: no need to fit them.
        guard s.cue == nil || card(size, .none, nil, timerOnly: true).timer.font.pointSize >= leastTimerSize else { return false }
        let fit = PiPTimerController.cardFit(
            renderSize: size, colons: PiPTimerController.colonCount(s.timerText), offsetCount: s.offsetCount, offsetScale: s.offsetScale,
            offsetLayout: layout, fontId: s.fontId, config: s.cue?.config, layoutAids: s.cue?.aids ?? 0,
        )
        let whole = card(fit.size, fit.reserve, s.tags)
        return whole.offsets.count == s.offsetCount && whole.clears(Corner(card: fit.size).bare, card: fit.size) && whole.timer.font.pointSize >= leastTimerSize
            && whole.offsets.allSatisfy { $0.font.pointSize >= leastOffsetSize } && (s.tags == nil || whole.tags.count == whole.offsets.count)
    }

    /// The steps of a size slider: every card on them shows all its readouts. They follow from the
    /// other side and the offsets' size alone, never from the side being dragged. A narrow card
    /// ends below the longest: the window's corners grow with it.
    @MainActor
    static func sideRange(width: Bool, now: CGSize, _ shape: Shape) -> ClosedRange<CGFloat> {
        let other = width ? now.height : now.width
        // The slider being dragged asks for the same one at every sample.
        if let last = lastSideRange[width], last.other == other, last.shape == shape { return last.range }
        let range = measuredSideRange(width: width, now: now, shape)
        lastSideRange[width] = (other, shape, range)
        return range
    }

    @MainActor
    private static var lastSideRange: [Bool: (other: CGFloat, shape: Shape, range: ClosedRange<CGFloat>)] = [:]

    @MainActor
    private static func measuredSideRange(width: Bool, now: CGSize, _ shape: Shape) -> ClosedRange<CGFloat> {
        let step = PiPTimerController.pipSizeStep
        let least = width ? PiPTimerController.minPipWidth : PiPTimerController.minPipHeight
        let most = width ? PiPTimerController.maxPipWidth : PiPTimerController.maxPipHeight
        func side(_ i: Int) -> CGFloat { least + CGFloat(i) * step }
        func shows(_ i: Int) -> Bool {
            showsAll(width ? CGSize(width: side(i), height: now.height) : CGSize(width: now.width, height: side(i)), shape)
        }
        let last = Int(((most - least) / step).rounded(.down))
        // One card that shows all: the longest, one of ordinary shape, or any.
        let usual = min(last, max(0, Int((2 * now.width - least) / step)))
        guard let whole = shows(last) ? last : !width && shows(usual) ? usual : (0...last).first(where: shows) else { return most...most }
        func edge(_ from: Int, _ to: Int) -> Int {
            var (good, bad) = (from, to)
            while abs(good - bad) > 1 {
                let mid = (good + bad) / 2
                if shows(mid) { good = mid } else { bad = mid }
            }
            return good
        }
        return side(edge(whole, -1))...side(whole == last ? last : edge(whole, last))
    }

    /// The steps of the offset size slider: from the least at which every number is on the card to
    /// the last at which they still grew.
    @MainActor
    static func offsetRange(_ size: CGSize, _ s: Shape) -> ClosedRange<CGFloat> {
        let step = PiPTimerController.offsetScaleStep
        func shape(_ i: Int) -> Shape { var s = s; s.offsetScale = CGFloat(i) * step; return s }
        let steps = Int((PiPTimerController.minOffsetScale / step).rounded())...Int((PiPTimerController.maxOffsetScale / step).rounded())
        guard let first = steps.first(where: { showsAll(size, shape($0)) }), 
              let (last, place) = steps.reversed().lazy.compactMap({ i in layout(size, shape(i)).map { (i, $0) } }).first else {
            return PiPTimerController.minOffsetScale...PiPTimerController.maxOffsetScale
        }
        var ended = shape(last)
        ended.offsetLayout = place
        let most = min(CGFloat(last) * step, mostOffsetScale(size, ended))
        return CGFloat(first) * step...max(CGFloat(first) * step, most)
    }

    typealias Card = (size: CGSize, offsetScale: CGFloat, layout: PiPOffsetLayout)

    /// The card that is drawn for a saved one: itself where every readout is on it. Else the nearest
    /// size of the offsets that brings them back, and only then a larger card.
    @MainActor
    static func settled(_ size: CGSize, _ s: Shape) -> Card {
        if let layout = layout(size, s) { return (size, s.offsetScale, layout) }
        let step = PiPTimerController.offsetScaleStep, now = Int((s.offsetScale / step).rounded())
        let least = Int((PiPTimerController.minOffsetScale / step).rounded()), most = Int((PiPTimerController.maxOffsetScale / step).rounded())
        for i in s.offsetCount > 0 ? (least...most).sorted(by: { abs($0 - now) < abs($1 - now) }) : [] {
            var other = s
            other.offsetScale = CGFloat(i) * step
            if let layout = layout(size, other) { return (size, other.offsetScale, layout) }
        }
        let wider = CGSize(width: sideRange(width: true, now: size, s).lowerBound, height: size.height)
        let higher = CGSize(width: size.width, height: sideRange(width: false, now: size, s).lowerBound)
        for card in [wider, higher].sorted(by: { $0.width * $0.height < $1.width * $1.height }) + [fitted(width: size.width, s)] {
            if let layout = layout(card, s) { return (card, s.offsetScale, layout) }
        }
        return (size, s.offsetScale, s.offsetLayout)
    }

    /// Where the offset size slider ends: the last step at which the readouts still grew. On a card
    /// whose other side holds them already the rest of the range would change nothing.
    @MainActor
    static func mostOffsetScale(_ size: CGSize, _ s: Shape) -> CGFloat {
        let step = PiPTimerController.offsetScaleStep
        func steps(_ scale: CGFloat) -> Int { Int((scale / step).rounded()) }
        func readout(_ i: Int) -> CGFloat {
            compute(
                cardSize: size, timerText: s.timerText, offsetTexts: Array(repeating: "00", count: max(0, s.offsetCount)),
                offsetScale: CGFloat(i) * step, offsetLayout: s.offsetLayout, fontId: s.fontId, tags: s.tags,
            ).offsets.first?.font.pointSize ?? 0
        }
        var most = steps(PiPTimerController.maxOffsetScale)
        let largest = readout(most) - 0.01
        while most > steps(PiPTimerController.defaultOffsetScale), readout(most - 1) >= largest { most -= 1 }
        return CGFloat(most) * step
    }

    /// "Fit to digits": the card as wide as it is, or as wide as its readouts need, and as high as
    /// they then take (``fittedHeight``).
    @MainActor
    static func fitted(width: CGFloat, _ s: Shape) -> CGSize {
        let step = PiPTimerController.pipSizeStep
        var size = CGSize(width: width, height: 0)
        while true {
            size.height = fittedHeight(
                cardWidth: size.width, timerText: s.timerText, offsetCount: s.offsetCount, offsetScale: s.offsetScale,
                offsetLayout: s.offsetLayout, fontId: s.fontId,
            )
            // The digits can need less height than the offsets under them.
            while showsAll(CGSize(width: size.width, height: max(size.height, size.width, 60)), s) {
                if showsAll(size, s) { return size }
                if size.height >= max(size.width, 60) { break }
                size.height += step
            }
            guard size.width < PiPTimerController.maxPipWidth else { return size }
            size.width += step
        }
    }

    /// "Fit to digits" in the PiP size panel: the smallest card height on the
    /// slider's grid at which the main timer keeps the size the card WIDTH
    /// allows (its size at the tallest card, within 0.5 %), i.e. the height
    /// that drops the vertical slack around the digits. Offsets count as
    /// ``offsetCount`` "00" readouts in ``offsetLayout``. Binary search over
    /// the grid: the result fits and one step less does not.
    @MainActor
    static func fittedHeight(
        cardWidth: CGFloat,
        timerText: String,
        offsetCount: Int,
        offsetScale: CGFloat,
        offsetLayout: PiPOffsetLayout,
        fontId: String = "inter",
    ) -> CGFloat {
        let offsets = Array(repeating: "00", count: max(0, offsetCount))
        func timerSize(_ height: CGFloat) -> CGFloat {
            compute(
                cardSize: CGSize(width: cardWidth, height: height), timerText: timerText, offsetTexts: offsets,
                offsetScale: offsetScale, offsetLayout: offsetLayout, fontId: fontId, timerOnly: true,
            ).timer.font.pointSize
        }
        let step = PiPTimerController.pipSizeStep
        var lo = Int((PiPTimerController.minPipHeight / step).rounded(.up))
        var hi = Int((PiPTimerController.maxPipHeight / step).rounded(.down))
        let target = timerSize(CGFloat(hi) * step) * 0.995
        if timerSize(CGFloat(lo) * step) >= target { return CGFloat(lo) * step }
        // lo never fits, hi always does.
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if timerSize(CGFloat(mid) * step) >= target { hi = mid } else { lo = mid }
        }
        return CGFloat(hi) * step
    }

    /// The ink height one of ``rows`` stacked readouts may take in ``boxH``
    /// when the rows sit ``TimerInk.offsetGapEm`` apart (the gap scales with
    /// the font, so solve for the size: rows * ink + (rows - 1) * gap = boxH).
    nonisolated static func rowInkHeight(_ boxH: CGFloat, rows: Int, fontId: String) -> CGFloat {
        let inkEm = TimerInk.forFace(fontId).height
        let n = CGFloat(max(1, rows))
        return boxH * inkEm / (n * inkEm + (n - 1) * TimerInk.offsetGapEm)
    }

    /// Fit ``text``'s ink box (plus ``padXEm`` / ``padYEm`` of the size on each
    /// side) into the available box at the shared base size and return the
    /// resolved monospaced-digit font with its ink box. One fit for the card,
    /// its glyph cache and the setup preview.
    @MainActor
    static func fitMono(
        _ text: String,
        availableWidth: CGFloat,
        availableHeight: CGFloat,
        allowGrow: Bool,
        fontId: String = "inter",
        colonStyle: ColonStyle = .none,
        padXEm: CGFloat = 0,
        padYEm: CGFloat = 0,
        extraWidthEm: CGFloat = 0,
        extraHeightEm: CGFloat = 0,
    ) -> Fit {
        let base = fontId == "inter"
            ? FontLoader.uiKitTimerFont(size: baseFontSize, weight: .bold)
            : FontLoader.uiKitTimerFont(id: fontId, size: baseFontSize)
        let ink = TimerInk.forFace(fontId)
        let font = PiPTimerController.scaledMonoFontToFit(
            text: text,
            baseFont: base,
            ink: ink,
            availableWidth: availableWidth,
            availableHeight: availableHeight,
            allowGrow: allowGrow,
            colonStyle: colonStyle,
            padXEm: padXEm,
            padYEm: padYEm,
            extraWidthEm: extraWidthEm,
            extraHeightEm: extraHeightEm,
        )
        return Fit(font: font, ink: ink, inkSize: inkSize(text, font: font, ink: ink, colonStyle: colonStyle))
    }

    /// Ink box of ``text`` set in ``font``: the line's advance (tucked colons
    /// included) minus the digits' side bearings, by the face's digit ink height.
    nonisolated static func inkSize(_ text: String, font: UIFont, ink: TimerInk.Face, colonStyle: ColonStyle) -> CGSize {
        let line = CTLineCreateWithAttributedString(PiPTimerController.readoutString(text, font: font, style: colonStyle))
        let advance = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let size = font.pointSize
        return CGSize(width: max(0, advance - (ink.left + ink.right) * size), height: ink.height * size)
    }
}
#endif
