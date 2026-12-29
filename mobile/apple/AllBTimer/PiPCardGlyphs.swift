#if canImport(UIKit)
import CoreGraphics
import CoreText
import UIKit

/// The PiP card's per-frame draw with nothing allocated on the app side,
/// changed frames included.
///
/// Layout and shaping run once per *configuration*: card size, offset size /
/// placement, look, and the readout's shape (its length and colon positions,
/// so a minutes field growing past two digits or the show-ms toggle rebuild
/// it). For that configuration ``PiPCardLayout`` fits the fonts and Core Text
/// shapes each element once, the way ``PiPTimerController/drawCardCoreText``
/// draws it every frame: the glyph positions (relative to the element's ink
/// box placement), one glyph per character, and an ASCII-to-glyph table (digits
/// shaped in a reference run, the line's own characters, colons included,
/// as shaped in context). Per frame the readout bytes only select glyphs into
/// reused buffers (``prepare``: no allocation), drawn with one
/// `CTFontDrawGlyphs` per colour and font: digits in the digit colour, colons
/// in the colon tint and, for a face that tucks them (``ColonStyle``), their
/// own smaller font and raised baseline. Core Graphics allocates per glyph
/// draw call, so batching avoids repeated allocations. Tabular digits
/// keep positions independent of the digit values. Fall back to Core Text
/// for non-ASCII readouts or anything other than one glyph per character.
@MainActor
final class PiPCardGlyphs {
    private struct Key: Equatable {
        var cardSize: CGSize
        var offsetScale: CGFloat
        var offsetLayout: PiPOffsetLayout
        var look: LiveLook
        var timerShape: UInt64
        var offsetShape: UInt64
        var cueReserve: PiPCardLayout.CueReserve
        var tags: [String]?
        var window: CGSize?
    }

    /// One shaped element: font, colours, per-character positions and glyphs.
    private final class Line {
        let font: CTFont
        /// The colons' font: ``font`` unless the face tucks them (``ColonStyle``).
        let colonFont: CTFont
        let ownColonFont: Bool
        let color: CGColor
        let colonColor: CGColor?
        let count: Int
        var positions: [CGPoint]
        var glyphs: [CGGlyph]
        var isColon: [Bool]
        var glyphForByte = [CGGlyph](repeating: 0, count: 128)
        var known = [Bool](repeating: false, count: 128)

        init?(element: PiPCardLayout.Element, cardHeight: CGFloat, color: CGColor, colonColor: CGColor?) {
            let bytes = Array(element.text.utf8)
            guard !bytes.isEmpty, bytes.allSatisfy({ $0 < 128 }) else { return nil }
            let font = element.font as CTFont
            let style = element.colonStyle
            let attr = PiPTimerController.readoutString(element.text, font: element.font, style: style, color: color)
            let line = CTLineCreateWithAttributedString(attr)
            guard CTLineGetGlyphCount(line) == bytes.count,
                  let runs = CTLineGetGlyphRuns(line) as? [CTRun] else { return nil }
            var glyphs = [CGGlyph](repeating: 0, count: bytes.count)
            var positions = [CGPoint](repeating: .zero, count: bytes.count)
            var colonFont: CTFont = font
            var filled = 0
            for run in runs {
                let n = CTRunGetGlyphCount(run)
                guard n > 0, filled + n <= bytes.count else { return nil }
                var indices = [CFIndex](repeating: 0, count: n)
                CTRunGetStringIndices(run, CFRange(location: 0, length: n), &indices)
                for k in 0..<n where indices[k] != filled + k { return nil }
                // One font for the digits and one for the colons (a fallback
                // font would draw with a different face than asked for).
                let attrs = CTRunGetAttributes(run) as NSDictionary
                let colonRun = style.reshapes && bytes[filled] == 0x3A
                if colonRun {
                    guard n == 1, let runFont = attrs[kCTFontAttributeName] else { return nil }
                    colonFont = runFont as! CTFont
                } else if let runFont = attrs[kCTFontAttributeName] {
                    guard CFEqual(runFont as CFTypeRef, font) else { return nil }
                }
                glyphs.withUnsafeMutableBufferPointer { buf in
                    CTRunGetGlyphs(run, CFRange(location: 0, length: n), buf.baseAddress! + filled)
                }
                positions.withUnsafeMutableBufferPointer { buf in
                    CTRunGetPositions(run, CFRange(location: 0, length: n), buf.baseAddress! + filled)
                }
                // A raised colon's run positions carry its baseline offset.
                filled += n
            }
            guard filled == bytes.count else { return nil }
            // Start the line at the element's origin exactly as the Core Text
            // draw does (CG y-up), then make the positions absolute.
            let x = element.origin.x
            let y = cardHeight - element.origin.y
            for i in 0..<positions.count {
                positions[i].x += x
                positions[i].y += y
            }
            // Digits shaped in a reference run supply the glyphs the current
            // readout does not contain; the readout's own glyphs (colons in
            // their digit context) win.
            let digits = NSAttributedString(string: "0123456789", attributes: [.font: element.font])
            let digitLine = CTLineCreateWithAttributedString(digits)
            var map = [CGGlyph](repeating: 0, count: 128)
            var known = [Bool](repeating: false, count: 128)
            if CTLineGetGlyphCount(digitLine) == 10,
               let digitRuns = CTLineGetGlyphRuns(digitLine) as? [CTRun], digitRuns.count == 1 {
                var dg = [CGGlyph](repeating: 0, count: 10)
                CTRunGetGlyphs(digitRuns[0], CFRange(location: 0, length: 10), &dg)
                for d in 0..<10 {
                    map[48 + d] = dg[d]
                    known[48 + d] = true
                }
            }
            for (i, byte) in bytes.enumerated() {
                map[Int(byte)] = glyphs[i]
                known[Int(byte)] = true
            }
            self.font = font
            self.colonFont = colonFont
            self.ownColonFont = style.reshapes
            self.color = color
            self.colonColor = colonColor
            self.count = bytes.count
            self.positions = positions
            self.glyphs = glyphs
            self.isColon = bytes.map { $0 == 0x3A }
            self.glyphForByte = map
            self.known = known
            // The tinted draw: every digit in one call, every colon in another
            // (a Core Graphics glyph call allocates internally, so fewer calls
            // is fewer allocations; colons and digits never share ink).
            var dp: [CGPoint] = []
            var cg: [CGGlyph] = []
            var cp: [CGPoint] = []
            for i in 0..<bytes.count {
                if bytes[i] == 0x3A {
                    cg.append(glyphs[i])
                    cp.append(positions[i])
                } else {
                    dp.append(positions[i])
                }
            }
            self.digitPositions = dp
            self.digitGlyphs = [CGGlyph](repeating: 0, count: dp.count)
            self.colonGlyphs = cg
            self.colonPositions = cp
        }

        var digitGlyphs: [CGGlyph]
        let digitPositions: [CGPoint]
        let colonGlyphs: [CGGlyph]
        let colonPositions: [CGPoint]

        /// Select this frame's glyphs; false when a character has no glyph.
        func select(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
            guard bytes.count == count else { return false }
            var i = 0
            var d = 0
            while i < count {
                let b = Int(bytes[i])
                if b >= 128 || !known[b] || (b == 0x3A) != isColon[i] { return false }
                let g = glyphForByte[b]
                glyphs[i] = g
                if b != 0x3A {
                    digitGlyphs[d] = g
                    d += 1
                }
                i += 1
            }
            return true
        }

        /// One glyph call for a plain line, two (digits, colons) when the
        /// colons are tinted or set in their own font.
        func draw(in context: CGContext) {
            let split = colonColor != nil || ownColonFont
            guard split else {
                context.setFillColor(color)
                Self.show(font, glyphs, positions, context)
                return
            }
            context.setFillColor(color)
            Self.show(font, digitGlyphs, digitPositions, context)
            context.setFillColor(colonColor ?? color)
            Self.show(colonFont, colonGlyphs, colonPositions, context)
        }

        fileprivate static func show(_ font: CTFont, _ glyphs: [CGGlyph], _ positions: [CGPoint], _ context: CGContext) {
            glyphs.withUnsafeBufferPointer { g in
                positions.withUnsafeBufferPointer { p in
                    guard let gBase = g.baseAddress, let pBase = p.baseAddress, g.count > 0 else { return }
                    CTFontDrawGlyphs(font, gBase, pBase, min(g.count, p.count), context)
                }
            }
        }
    }

    /// Lines of one font and colour, drawn together.
    private struct GlyphRun {
        let font: CTFont
        let color: CGColor
        let glyphs: [CGGlyph]
        let positions: [CGPoint]

        init?(_ lines: [Line], color: CGColor) {
            guard let font = lines.first?.font, lines.allSatisfy({ CFEqual($0.font, font) }) else { return nil }
            self.font = font
            self.color = color
            glyphs = lines.flatMap(\.glyphs)
            positions = lines.flatMap(\.positions)
        }

        func draw(in context: CGContext) {
            context.setFillColor(color)
            Line.show(font, glyphs, positions, context)
        }
    }

    private var key: Key?
    private var background: CGColor = PiPTimerController.builtInBackground
    private var timerLine: Line?
    private var offsetLines: [Line] = []
    /// Every tag as one glyph run: the same words every frame, one font, so one glyph call.
    private var tagRun: GlyphRun?
    /// False when the configuration could not be cached: draw with Core Text.
    private var cached = false

    /// Readout shape: length in the low byte, colon positions above it.
    static func shape(_ bytes: UnsafeBufferPointer<UInt8>) -> UInt64 {
        var s = UInt64(min(bytes.count, 255))
        var i = 0
        while i < bytes.count, i < 48 {
            if bytes[i] == 0x3A { s |= 1 << UInt64(8 + i) }
            i += 1
        }
        return s
    }

    /// Make this frame's glyphs current (the app side of a frame: no
    /// allocation once the configuration is cached). False when the
    /// configuration cannot be cached; then ``draw`` uses Core Text.
    @discardableResult
    func prepare(
        text: String,
        offsets: [String],
        cardSize: CGSize,
        offsetScale: CGFloat,
        offsetLayout: PiPOffsetLayout,
        look: LiveLook,
        cueReserve: PiPCardLayout.CueReserve = .none,
        tags: [String]? = nil,
        window: CGSize? = nil,
    ) -> Bool {
        text.utf8.withContiguousStorageIfAvailable { textBytes -> Bool in
            let timerShape = Self.shape(textBytes)
            var offsetShape = UInt64(offsets.count)
            var k = 0
            while k < offsets.count {
                let len = offsets[k].utf8.count
                offsetShape |= UInt64(min(len, 15)) << UInt64(4 + 4 * k)
                k += 1
            }
            let wanted = Key(
                cardSize: cardSize,
                offsetScale: offsetScale,
                offsetLayout: offsetLayout,
                look: look,
                timerShape: timerShape,
                offsetShape: offsetShape,
                cueReserve: cueReserve,
                tags: tags,
                window: window,
            )
            if wanted != key {
                key = wanted
                rebuild(text: text, offsets: offsets, cardSize: cardSize, offsetScale: offsetScale, offsetLayout: offsetLayout,
                        look: look, cueReserve: cueReserve, tags: tags, window: window)
            }
            guard cached, let timerLine, timerLine.select(textBytes) else { return false }
            var j = 0
            while j < offsetLines.count {
                let ok = offsets[j].utf8.withContiguousStorageIfAvailable { offsetLines[j].select($0) } ?? false
                if !ok { return false }
                j += 1
            }
            return true
        } ?? false
    }

    /// Draw one card: ``prepare``, then the background and one glyph call
    /// per colour run (Core Graphics allocates inside each glyph call; the
    /// app side allocates nothing).
    func draw(
        text: String,
        offsets: [String],
        context: CGContext,
        cardSize: CGSize,
        offsetScale: CGFloat,
        offsetLayout: PiPOffsetLayout,
        look: LiveLook,
        cueReserve: PiPCardLayout.CueReserve = .none,
        tags: [String]? = nil,
        window: CGSize? = nil,
    ) {
        guard prepare(text: text, offsets: offsets, cardSize: cardSize, offsetScale: offsetScale, offsetLayout: offsetLayout,
                      look: look, cueReserve: cueReserve, tags: tags, window: window),
              let timerLine else {
            PiPTimerController.drawCardCoreText(
                text: text,
                offsets: offsets,
                context: context,
                cardSize: cardSize,
                offsetScale: offsetScale,
                offsetLayout: offsetLayout,
                look: look,
                cueReserve: cueReserve,
                tags: tags,
                window: window,
            )
            return
        }
        context.setFillColor(background)
        context.fill(CGRect(x: 0, y: 0, width: cardSize.width, height: cardSize.height))
        timerLine.draw(in: context)
        var j = 0
        while j < offsetLines.count {
            offsetLines[j].draw(in: context)
            j += 1
        }
        tagRun?.draw(in: context)
    }

    private func rebuild(
        text: String,
        offsets: [String],
        cardSize: CGSize,
        offsetScale: CGFloat,
        offsetLayout: PiPOffsetLayout,
        look: LiveLook,
        cueReserve: PiPCardLayout.CueReserve,
        tags: [String]?,
        window: CGSize?,
    ) {
        let colors = PiPTimerController.cardColors(look)
        background = colors.background
        let layout = PiPCardLayout.compute(
            cardSize: cardSize,
            timerText: text,
            offsetTexts: offsets,
            offsetScale: offsetScale,
            offsetLayout: offsetLayout,
            fontId: look.font,
            cueReserve: cueReserve,
            tags: tags,
            window: window,
        )
        timerLine = Line(element: layout.timer, cardHeight: cardSize.height, color: colors.text, colonColor: colors.colon)
        var lines: [Line] = []
        // ``PiPCardLayout`` drops every readout when its band collapses.
        var ok = timerLine != nil && (layout.offsets.isEmpty || layout.offsets.count == offsets.count)
        for element in layout.offsets {
            guard let line = Line(element: element, cardHeight: cardSize.height, color: colors.offset, colonColor: nil) else {
                ok = false
                break
            }
            lines.append(line)
        }
        let tagLines = layout.tags.compactMap { Line(element: $0, cardHeight: cardSize.height, color: colors.tag, colonColor: nil) }
        tagRun = GlyphRun(tagLines, color: colors.tag)
        offsetLines = lines
        cached = ok && tagLines.count == layout.tags.count && (tagLines.isEmpty || tagRun != nil)
    }
}
#endif
