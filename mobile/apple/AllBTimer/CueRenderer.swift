import CoreGraphics
import CoreText
import Foundation

private typealias Slot = Customization.RhythmSlot
private typealias Aid = Customization.RhythmAid
private typealias El = Customization.CueElement

/// Seconds-pair metrics of a timer readout, measured once per face, colon
/// style and readout shape with Core Text (works on both platforms; the digits
/// are tabular, so the shape is enough) and cached.
@MainActor
enum CueMetrics {
    /// In em of the digit size, from the readout's pen start (the advance
    /// origin): the seconds pair's advance box `[left, right]`. Nil when the
    /// readout has no colon (`--:--` placeholders draw no seconds aid).
    struct Seconds: Equatable {
        var left: CGFloat
        var right: CGFloat
    }

    private struct Key: Hashable {
        var fontId: String
        var style: ColonStyle
        var shape: UInt64
    }

    private static var cache: [Key: Seconds?] = [:]
    private static let refSize: CGFloat = 100

    static func seconds(text: String, fontId: String, style: ColonStyle) -> Seconds? {
        var shape = UInt64(min(text.utf8.count, 255))
        var i = 0
        for byte in text.utf8 where i < 48 {
            if byte == 0x3A { shape |= 1 << UInt64(8 + i) }
            i += 1
        }
        let key = Key(fontId: fontId, style: style, shape: shape)
        if let hit = cache[key] { return hit }
        let value = measure(text: text, fontId: fontId, style: style)
        cache[key] = value
        return value
    }

    /// The tabular-digit Core Text font of timer face `fontId`.
    static func ctFont(fontId: String, size: CGFloat) -> CTFont {
        let name: String
        if let face = FontLoader.timerFaceName(fontId) {
            name = face
        } else {
            FontLoader.registerBundledFonts()
            name = "Inter-Bold"
        }
        let plain = CTFontCreateWithName(name as CFString, size, nil)
        let desc = CTFontDescriptorCreateCopyWithFeature(
            CTFontCopyFontDescriptor(plain),
            kNumberSpacingType as CFNumber,
            kMonospacedNumbersSelector as CFNumber,
        )
        return CTFontCreateWithFontDescriptor(desc, size, nil)
    }

    private static func measure(text: String, fontId: String, style: ColonStyle) -> Seconds? {
        let chars = Array(text.utf16)
        guard let colon = chars.firstIndex(of: 0x3A), colon + 2 < chars.count else { return nil }
        let font = ctFont(fontId: fontId, size: refSize)
        let attr = NSMutableAttributedString(
            string: text,
            attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font],
        )
        if style.reshapes {
            let colonFont = CTFontCreateCopyWithAttributes(font, refSize * style.scale, nil, nil)
            for (i, c) in chars.enumerated() where c == 0x3A {
                let at = NSRange(location: i, length: 1)
                attr.addAttribute(NSAttributedString.Key(kCTFontAttributeName as String), value: colonFont, range: at)
                attr.addAttribute(NSAttributedString.Key(kCTKernAttributeName as String), value: style.marginRightEm * refSize, range: at)
                if i > 0 {
                    attr.addAttribute(NSAttributedString.Key(kCTKernAttributeName as String), value: style.marginLeftEm * refSize,
                                      range: NSRange(location: i - 1, length: 1))
                }
            }
        }
        let line = CTLineCreateWithAttributedString(attr)
        let a = CTLineGetOffsetForStringIndex(line, colon + 1, nil)
        let b = min(colon + 3, chars.count)
        var right = CTLineGetOffsetForStringIndex(line, b, nil)
        // The kern after the second seconds digit (a tucked colon pulls it in)
        // is not part of the pair's box.
        if style.reshapes, b < chars.count { right -= style.marginLeftEm * refSize }
        return Seconds(left: a / refSize, right: right / refSize)
    }
}

/// Room the drawn aids take from the host's padding, in points of the digit
/// size `fs`. The formulas match `CueView.Room` and `applyGeometry` in
/// `packages/shared/src/surface/TimerSurfaceView.tsx`. Use ``left`` for the gutter,
/// ``bottom`` / ``top`` for the note lane. Window Accent takes none. What the approach
/// circle and the brackets draw further out is ``reach`` and ``way``: the surface's
/// padding is at least that (``CueOut``).
struct CueRoom: Equatable {
    var left: CGFloat = 0
    var top: CGFloat = 0
    var bottom: CGFloat = 0

    var gwP: CGFloat = 0
    var gwB: CGFloat = 0
    var colGap: CGFloat = 0
    var gutW: CGFloat = 0
    var gutGap: CGFloat = 0
    var laneH: CGFloat = 0
    var dot: CGFloat = 0
    var lw: CGFloat = 0
    var pr: CGFloat = 0
    var ringR: CGFloat = 0
    var ringT: CGFloat = 0
    var floorY: CGFloat = 0
    var pipCy: CGFloat = 0
    /// Half the approach circle at its start size.
    var reach: CGFloat = 0
    /// How far out of the seconds the brackets start, and their outer end there.
    var travel: CGFloat = 0
    var way: CGFloat = 0

    /// `asc` = digit ink above the baseline, `slot` = one digit's advance (points). `brief`: the
    /// readout has no milliseconds, so on the right no digits to pass over: the brackets start closer.
    static func compute(config: [Int32], drawn: Int32, fs: CGFloat, asc: CGFloat, slot: CGFloat, brief: Bool) -> CueRoom {
        var r = CueRoom()
        let bounce = drawn & Aid.bounce != 0
        let pulse = drawn & Aid.pulse != 0
        let ring = pulse && drawn & Customization.drawnRing != 0
        let highway = drawn & Aid.highway != 0
        let rowH = asc * 1.6
        r.lw = max(1.2, rowH * 0.022)
        let kb = CGFloat(config[Slot.bounceSize]) / 100
        let kp = CGFloat(config[Slot.pulseSize]) / 100
        r.dot = 0.18 * rowH * kb
        r.pr = 0.095 * rowH * kp
        // A least line width belongs to 100 %, so every step of a slider shows.
        r.ringT = max(1, fs * 0.035) * (CGFloat(config[Slot.ringWidth]) / 100)
        r.ringR = r.pr * 1.3 + r.ringT / 2
        r.gwB = bounce ? max(0.55 * slot, r.dot * 1.9, 0.5 * rowH * kb + 4) : 0
        r.gwP = pulse ? max(0.55 * slot, 2 * r.pr * 1.5 + 4) : 0
        let ringD = (2 * r.ringR + r.ringT) * (CGFloat(config[Slot.ringStart]) / 100)
        if ring {
            r.gwP = max(r.gwP, bounce ? ringD : ringD - fs * 0.2)
            r.reach = ringD / 2
        }
        if drawn & Aid.brackets != 0 {
            r.travel = (brief ? 0.25 : 1.2) * CGFloat(config[Slot.bracketsTravel]) / 100 * fs
            r.way = (0.06 + 0.2 * CGFloat(config[Slot.bracketsSize]) / 100) * fs + r.travel
        }
        r.colGap = bounce && pulse ? fs * 0.1 : 0
        r.gutW = r.gwP + r.colGap + r.gwB
        r.gutGap = max(2, fs * 0.12)
        r.floorY = asc + max(1, rowH * 0.01)
        r.pipCy = asc / 2
        r.left = bounce || pulse ? (r.gutW + r.gutGap).rounded(.up) : 0
        let k = CGFloat(config[Slot.highwaySize]) / 100
        r.laneH = fs * 0.34 * k
        let lane = highway ? (r.laneH + 0.14 * fs).rounded(.up) : 0
        let above = config[Slot.highwayLane] == 1
        r.top = above ? lane : 0
        r.bottom = above ? 0 : lane
        return r
    }

}

/// The least margins that keep what an aid draws past the digits whole (contracts 13.3, the
/// desktop's `--room-*`): the approach circle above and below its pip, the brackets' way in on
/// both sides of the seconds. Any one unit: points or em.
struct CueOut: Equatable {
    var left: CGFloat = 0
    var top: CGFloat = 0
    var right: CGFloat = 0
    var bottom: CGFloat = 0

    init() {}

    /// For a content box `size` with the pip at `pip` from its top and the seconds from `from` to `to`.
    init(reach: CGFloat, way: CGFloat, size: CGSize, pip: CGFloat, from: CGFloat, to: CGFloat) {
        left = max(0, way - from)
        right = max(0, way - (size.width - to))
        top = max(0, reach - pip)
        bottom = max(0, reach - (size.height - pip))
    }
}

/// Where the digits are on a surface, in its top-left points: the ink row,
/// the seconds pair's x range, the lane's outer edge (bottom edge of a lane
/// below, top edge of a lane above), the gutter's left edge, and the ground
/// the lane fades into.
struct CueAnchors: Equatable {
    var fs: CGFloat
    var asc: CGFloat
    var row: CGRect
    var secondsLeft: CGFloat
    var secondsRight: CGFloat
    /// Seconds pen x (baseline start of the pair) for the "digits" accent.
    var secondsPenX: CGFloat
    var baselineY: CGFloat
    var laneEdge: CGFloat
    var gutterLeft: CGFloat
    var seeThrough: Bool
    /// Opaque ground the far end of the lane fades into (sRGB `0xRRGGBB`).
    var groundRgb: Int32
    var fontId: String
}

/// Geometry of every cue element for one config, room and anchors, built
/// once per change (paths included); the per-frame draw only reads it.
final class CueGeometry {
    static let fadeFraction: CGFloat = 0.14
    let config: [Int32]
    let drawn: Int32
    let room: CueRoom
    let anchors: CueAnchors
    let barX: CGFloat
    let barWidth: CGFloat
    let target: CGPath
    let travel: CGFloat
    let dir: CGFloat
    let noteW: CGFloat
    let noteH: CGFloat
    let zoneW: CGFloat
    /// The lane's lines against their widths at 100 %.
    let line: CGFloat
    let shapeStroke: CGFloat
    let shape: CGPath
    let bracketL: CGPath
    let bracketR: CGPath
    let bracketW: CGFloat
    let digitFont: CTFont
    /// Regions the aids draw in (surface points): the gutter, the lane and
    /// the seconds area (accent, ready outline, brackets). Hosts redraw only these.
    let gutterRect: CGRect
    let laneRect: CGRect
    let secondsRect: CGRect
    /// The accent glow colour at 33 alpha steps (a shadow needs a CGColor;
    /// built once here so a cue frame creates none).
    let glow: [CGColor]
    /// Pre-rendered Gaussian glow sprites (baked once per geometry so hot cue
    /// frames never execute CPU Gaussian shadow blurs).
    let barGlowImage: CGImage?
    let barGlowPad: CGFloat
    let dotGlowImage: CGImage?
    let dotGlowPad: CGFloat
    /// The lane's far-end fade into the opaque ground.
    let fadeGradient: CGGradient?
    /// The "digits" accent's seconds pair, laid out once per pair (the
    /// colour comes from the context fill).
    fileprivate var digitsKey: UInt32 = .max
    fileprivate var digitsLine: CTLine?

    @MainActor
    init(
        config: [Int32], drawn: Int32, room: CueRoom, anchors a: CueAnchors,
        shadowInPoints: Bool = false, shadowScale: CGFloat = 3, displayScale: CGFloat? = nil,
    ) {
        self.config = config
        self.drawn = drawn
        self.room = room
        self.anchors = a
        let fs = a.fs
        let rowW = a.row.width
        let k = CGFloat(config[Slot.highwaySize]) / 100
        let laneH = room.laneH
        // The core allows up to a third of the approach past the bar.
        // At tx = 1000 the centre is exactly on the opposite digit edge.
        let pad = min(rowW / 4, max(10, laneH * 0.9))
        let barRight = config[Slot.highwaySide] == 1
        dir = barRight ? -1 : 1
        // An odd pixel width sits on a pixel centre, an even one between
        // pixels. Snap towards the edge if rounding would exceed the inset.
        let scale = max(0.01, displayScale ?? shadowScale)
        let barPixels = max(1, (min(3 * k, laneH * 0.12) * scale).rounded())
        barWidth = barPixels / scale
        let edge = barRight ? a.row.maxX : a.row.minX
        let left = ((edge + dir * pad) * scale - barPixels / 2).rounded()
        let x = (left + barPixels / 2) / scale
        barX = (x - edge) * dir > rowW / 4 ? x - dir / scale : x
        travel = rowW - (barX - edge) * dir
        line = k
        let b = laneH * 0.78
        let shapeId = config[Slot.highwayShape]
        switch shapeId {
        case Customization.NoteShape.bar: (noteW, noteH) = (max(3 * k, b * 0.26), b * 1.1)
        case Customization.NoteShape.capsule: (noteW, noteH) = (b * 0.5, b * 1.1)
        case Customization.NoteShape.chevron: (noteW, noteH) = (b * 0.75, b)
        default: (noteW, noteH) = (b, b)
        }
        let w = Customization.windowGeometry(startCs: config[Slot.windowStartCs], endCs: config[Slot.windowEndCs])
        let approach = CGFloat(max(1, config[Slot.highwayApproachMs]))
        zoneW = travel / approach * CGFloat(w.widthMs)
        (shape, shapeStroke) = Self.noteShape(shapeId, w: noteW, h: noteH, line: k, barRight: barRight)
        // Round the overhang on each side, keeping the moving note untouched.
        let diamond = shapeId == Customization.NoteShape.diamond
        let pointed = diamond || shapeId == Customization.NoteShape.star
        let extent: CGFloat = diamond ? 0.78 * sqrt(2) : 1
        let minimum = max(barPixels + 2, pointed ? max(4, 3 * scale) : 0)
        let overhangPixels = max(ceil((minimum - barPixels) / 2), ((noteW * extent * scale - barPixels) / 2).rounded())
        let targetW = (barPixels + 2 * overhangPixels) / scale
        (target, _) = Self.noteShape(
            shapeId, w: targetW, h: noteH * extent, line: k, barRight: barRight, receiver: true
        )
        // Brackets: "[" and "]" in their own box, the open side away from the seconds.
        let bw = 0.2 * fs * CGFloat(config[Slot.bracketsSize]) / 100
        bracketW = bw
        let bh = a.row.height * 0.92
        let bt = 0.055 * fs
        let l = CGMutablePath()
        l.move(to: CGPoint(x: bw, y: bt / 2))
        l.addLine(to: CGPoint(x: bt / 2, y: bt / 2))
        l.addLine(to: CGPoint(x: bt / 2, y: bh - bt / 2))
        l.addLine(to: CGPoint(x: bw, y: bh - bt / 2))
        bracketL = l
        let r = CGMutablePath()
        r.move(to: CGPoint(x: 0, y: bt / 2))
        r.addLine(to: CGPoint(x: bw - bt / 2, y: bt / 2))
        r.addLine(to: CGPoint(x: bw - bt / 2, y: bh - bt / 2))
        r.addLine(to: CGPoint(x: 0, y: bh - bt / 2))
        bracketR = r
        digitFont = CueMetrics.ctFont(fontId: a.fontId, size: fs)
        // Regions, generous enough for every scale / glow / travel.
        let asc = a.asc
        let ringStart = CGFloat(config[Slot.ringStart]) / 100
        let ringReach = (room.ringR + room.ringT) * max(1, ringStart) + 6
        let cy = a.row.minY + room.pipCy
        let gutL = a.gutterLeft
        let top = min(a.row.minY - asc * 0.6, cy - ringReach) - 8
        let bottom = max(a.row.maxY + room.lw * 3, cy + ringReach) + 8
        let overhang = max(0, ringReach - room.gwP / 2) + 8
        gutterRect = CGRect(x: gutL - overhang, y: top, width: room.gutW + 2 * overhang, height: bottom - top)
        let above = config[Slot.highwayLane] == 1
        let laneTop = above ? a.laneEdge : a.laneEdge - laneH
        laneRect = CGRect(x: a.row.minX - 10, y: laneTop - 10, width: a.row.width + 20, height: laneH + 20)
        let reach = 0.06 * fs + bw + room.travel + 0.1 * fs + 6
        secondsRect = CGRect(
            x: a.secondsLeft - reach, y: a.row.minY - 0.12 * fs - 4,
            width: a.secondsRight - a.secondsLeft + 2 * reach, height: a.row.height + 0.34 * fs + 8,
        )
        glow = (0...32).map { CueRenderer.cgColor(config[Slot.accentRgb], Double($0) / 32) }
        let bakeScale = max(1, shadowScale)
        let barBlurPx: CGFloat = shadowInPoints ? 6 * bakeScale : 6
        let bPad = ceil((barBlurPx / bakeScale) * 2.0 + 4)
        barGlowPad = bPad
        barGlowImage = (drawn & Aid.highway != 0 && config[Slot.accentLightBar] != 0)
            ? Self.bakeBarHalo(laneH: laneH, width: barWidth, pad: bPad, blurPx: barBlurPx, scale: bakeScale, shadowColor: glow[32])
            : nil
        let dotBlurPx: CGFloat = shadowInPoints ? room.dot * 0.8 * bakeScale : room.dot * 0.8
        let dPad = ceil((dotBlurPx / bakeScale) * 2.0 + 4)
        dotGlowPad = dPad
        dotGlowImage = (drawn & Aid.bounce != 0 && room.dot > 0)
            ? Self.bakeDotHalo(r: room.dot / 2, pad: dPad, blurPx: dotBlurPx, scale: bakeScale, shadowColor: glow[32])
            : nil
        fadeGradient = CGGradient(
            colorsSpace: CueRenderer.rgbSpace,
            colors: [CueRenderer.cgColor(a.groundRgb, 0), CueRenderer.cgColor(a.groundRgb, 1)] as CFArray,
            locations: [0, 1],
        )
    }

    private static func bakeBarHalo(laneH: CGFloat, width: CGFloat, pad: CGFloat, blurPx: CGFloat, scale: CGFloat, shadowColor: CGColor) -> CGImage? {
        let ptW = width + 2 * pad
        let ptH = laneH + 2 * pad
        let pxW = max(1, Int((ptW * scale).rounded(.up)))
        let pxH = max(1, Int((ptH * scale).rounded(.up)))
        let sx = CGFloat(pxW) / ptW
        let sy = CGFloat(pxH) / ptH
        guard let ctx = CGContext(
            data: nil, width: pxW, height: pxH, bitsPerComponent: 8, bytesPerRow: 0,
            space: CueRenderer.rgbSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
        ) else { return nil }
        ctx.scaleBy(x: sx, y: sy)
        ctx.setFillColorSpace(CueRenderer.rgbSpace)
        // Draw the solid shape off-canvas by an exact integer pixel shift so
        // Core Graphics' shadow offset never introduces subpixel rounding drift.
        let shiftPx = (max(200, ptH + 32) * sy).rounded()
        let shiftPt = shiftPx / sy
        ctx.setShadow(offset: CGSize(width: 0, height: shiftPx), blur: blurPx, color: shadowColor)
        let bar = CGRect(x: pad, y: pad - shiftPt, width: width, height: laneH)
        CueRenderer.fillRoundBaked(ctx, bar, width / 2, 0xFFFFFF)
        return ctx.makeImage()
    }

    private static func bakeDotHalo(r: CGFloat, pad: CGFloat, blurPx: CGFloat, scale: CGFloat, shadowColor: CGColor) -> CGImage? {
        let pt = 2 * (r + pad)
        let px = max(1, Int((pt * scale).rounded(.up)))
        let s = CGFloat(px) / pt
        guard let ctx = CGContext(
            data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
            space: CueRenderer.rgbSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
        ) else { return nil }
        ctx.scaleBy(x: s, y: s)
        ctx.setFillColorSpace(CueRenderer.rgbSpace)
        let shiftPx = (max(200, pt + 32) * s).rounded()
        let shiftPt = shiftPx / s
        ctx.setShadow(offset: CGSize(width: 0, height: shiftPx), blur: blurPx, color: shadowColor)
        CueRenderer.fillCircleBaked(ctx, r + pad, r + pad - shiftPt, r, 0xFFFFFF)
        return ctx.makeImage()
    }

    /// The glow colour nearest `alpha`.
    func glowColor(_ alpha: Double) -> CGColor { glow[Int((min(max(alpha, 0), 1) * 32).rounded())] }

    private static let chevronRight: [CGFloat] = [0, 0, 0.55, 0, 1, 0.5, 0.55, 1, 0, 1, 0.45, 0.5]
    private static let chevronLeft: [CGFloat] = [0.45, 0, 1, 0, 0.55, 0.5, 1, 1, 0.45, 1, 0, 0.5]
    private static let star: [CGFloat] = [
        0.5, 0, 0.61, 0.35, 0.98, 0.35, 0.68, 0.57, 0.79, 0.91,
        0.5, 0.7, 0.21, 0.91, 0.32, 0.57, 0.02, 0.35, 0.39, 0.35,
    ]

    /// One note shape centred on (0, 0), `w` x `h` (`surface.css` shapes); the
    /// stroke width for an outline shape (ring), else 0.
    static func noteShape(_ shape: Int32, w: CGFloat, h: CGFloat, line: CGFloat = 1, barRight: Bool, receiver: Bool = false) -> (CGPath, CGFloat) {
        let p = CGMutablePath()
        let hw = w / 2
        let hh = h / 2
        var stroke: CGFloat = 0
        func polygon(_ pts: [CGFloat]) {
            var i = 0
            while i < pts.count {
                let pt = CGPoint(x: -hw + pts[i] * w, y: -hh + pts[i + 1] * h)
                if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                i += 2
            }
            p.closeSubpath()
        }
        switch shape {
        case Customization.NoteShape.capsule:
            p.addRoundedRect(in: CGRect(x: -hw, y: -hh, width: w, height: h), cornerWidth: hw, cornerHeight: min(hw, hh))
        case Customization.NoteShape.bar:
            p.addRoundedRect(in: CGRect(x: -hw, y: -hh, width: w, height: h), cornerWidth: min(1, hw), cornerHeight: min(1, hh))
        case Customization.NoteShape.disc:
            p.addEllipse(in: CGRect(x: -hw, y: -hh, width: w, height: h))
        case Customization.NoteShape.ring:
            stroke = max(1.5 * line, w * 0.16)
            let bounds = CGRect(x: -hw, y: -hh, width: w, height: h)
            if receiver {
                // Stroking a tiny ellipse can bias one side by over a quarter
                // pixel. Fill two concentric contours with opposite winding.
                p.addEllipse(in: bounds)
                if stroke < min(hw, hh) {
                    p.addEllipse(in: bounds.insetBy(dx: stroke, dy: stroke), transform: CGAffineTransform(scaleX: -1, y: 1))
                }
                stroke = 0
            } else {
                p.addEllipse(in: bounds.insetBy(dx: stroke / 2, dy: stroke / 2))
            }
        case Customization.NoteShape.diamond:
            let dx = receiver ? hw : w * 0.78 * 0.7071
            let dy = receiver ? hh : dx
            p.move(to: CGPoint(x: 0, y: -dy))
            p.addLine(to: CGPoint(x: dx, y: 0))
            p.addLine(to: CGPoint(x: 0, y: dy))
            p.addLine(to: CGPoint(x: -dx, y: 0))
            p.closeSubpath()
        case Customization.NoteShape.chevron:
            polygon(barRight ? chevronRight : chevronLeft)
        default:
            polygon(star)
        }
        return (p, stroke)
    }
}

/// Draws one cue frame from the sampled ``CueState`` with Core Graphics, in
/// the surface's TOP-LEFT points (the caller flips a y-up context first). The
/// PiP card draws it into its pool buffer; the iOS fullscreen and the macOS
/// overlay draw it into small region layers. The geometry is the desktop's
/// (`surface.css` `.cue-*`) and Android's `CueView`: the gutter beside the
/// digits (beat pulse column outermost, the bounce dot inside it, sharing
/// only the contact instant), the note lane under (or over) the digits, the
/// accent and the brackets around the seconds.
enum CueRenderer {
    enum Region {
        case all, gutter, lane, seconds
    }

    /// `seconds` = the readout's seconds pair (the "digits" accent redraws it
    /// in the accent colour).
    static func draw(
        _ ctx: CGContext, geometry g: CueGeometry, state s: CueState, region: Region = .all,
        seconds: Substring? = nil,
    ) {
        let drawn = g.drawn
        guard drawn & 31 != 0 else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        // Colours go in as sRGB components (no CGColor per fill).
        ctx.setFillColorSpace(rgbSpace)
        ctx.setStrokeColorSpace(rgbSpace)
        let accent = s.peak(El.accent)
        let ready = s.peak(El.ready)
        if drawn & (Aid.pulse | Aid.bounce) != 0, region == .all || region == .gutter {
            drawGutter(ctx, g, s, accent.level, ready.level)
        }
        if drawn & Aid.highway != 0, region == .all || region == .lane { drawLane(ctx, g, s, accent.level) }
        if region == .all || region == .seconds {
            if drawn & Aid.accent != 0 {
                drawAccent(ctx, g, s, seconds: seconds)
                drawAccentDigits(ctx, g, accent, seconds: seconds)
            }
            if drawn & Aid.brackets != 0 { drawBrackets(ctx, g, s) }
        }
    }

    /// The seconds pair of a readout (the two characters after its first colon).
    static func secondsPair(_ text: String) -> Substring? {
        guard let colon = text.firstIndex(of: ":") else { return nil }
        let from = text.index(after: colon)
        guard let to = text.index(from, offsetBy: 2, limitedBy: text.endIndex) else { return nil }
        return text[from..<to]
    }

    // MARK: Elements

    private static func drawGutter(_ ctx: CGContext, _ g: CueGeometry, _ s: CueState, _ accentLevel: Double, _ readyLevel: Double) {
        let c = g.config
        let room = g.room
        let a = g.anchors
        let pulse = g.drawn & Aid.pulse != 0
        let bounce = g.drawn & Aid.bounce != 0
        if pulse {
            let cx = a.gutterLeft + room.gwP / 2
            let cy = a.row.minY + room.pipCy
            for pass in 0..<2 {
                var j = 0
                while j < s.count {
                    defer { j += 1 }
                    if s.emphasised[j] != (pass == 1) { continue }
                    let el = s.element[j]
                    if el == El.pip {
                        let alpha = CueState.level(s.opacity[j]) * pct(c, Slot.pulseOpacity)
                        if alpha <= 0 { continue }
                        let k = CueState.factor(s.scale[j])
                        let r = room.pr * k
                        let rgb = s.emphasised[j] ? c[Slot.targetRgb] : c[Slot.pulseRgb]
                        fillCircle(ctx, cx, cy, r, rgb, alpha)
                        if readyLevel > 0 {
                            ring(ctx, cx, cy, r + 3 * k, 1.5 * k, alpha * readyLevel, c[Slot.accentRgb])
                        }
                    } else if el == El.ring {
                        let alpha = CueState.level(s.opacity[j]) * pct(c, Slot.ringOpacity)
                        if alpha <= 0 { continue }
                        let k = CueState.factor(s.scale[j])
                        ring(ctx, cx, cy, room.ringR * k, room.ringT * k, alpha,
                             s.emphasised[j] ? c[Slot.targetRgb] : c[Slot.ringRgb])
                    }
                }
            }
        }
        if bounce {
            let colL = a.gutterLeft + room.gwP + room.colGap
            let colR = colL + room.gwB
            let cx = (colL + colR) / 2
            let floorY = a.row.minY + room.floorY
            let inset = room.gwB * 0.08
            let lw = room.lw
            let boOp = pct(c, Slot.bounceOpacity)
            let floor = CGRect(x: colL + inset, y: floorY - lw / 2, width: colR - colL - 2 * inset, height: lw)
            if !s.idle { fillRound(ctx, floor, lw, c[Slot.bounceRgb], boOp * 0.55) }
            if accentLevel > 0 { fillRound(ctx, floor, lw, c[Slot.accentRgb], boOp * 0.55 * accentLevel) }
            for pass in 0..<2 {
                var j = 0
                while j < s.count {
                    defer { j += 1 }
                    if s.emphasised[j] != (pass == 1) { continue }
                    let rgb = s.emphasised[j] ? c[Slot.targetRgb] : c[Slot.bounceRgb]
                    if s.element[j] == El.floorFlash {
                        let alpha = CueState.level(s.opacity[j]) * boOp
                        if alpha <= 0 { continue }
                        let rect = CGRect(x: colL + inset, y: floorY - lw * 1.1, width: colR - colL - 2 * inset, height: lw * 2.2)
                        fillRound(ctx, rect, lw, rgb, alpha)
                    } else if s.element[j] == El.dot {
                        let alpha = CueState.level(s.opacity[j]) * boOp
                        if alpha <= 0 { continue }
                        let ty = s.ty[j].isNaN ? 0 : s.ty[j]
                        let r = room.dot / 2
                        let cy = floorY - lw / 2 - r - 2 * room.dot * CGFloat(ty) / 1000
                        fillCircle(ctx, cx, cy, r, rgb, alpha)
                        if accentLevel > 0 { glowCircle(ctx, g, cx, cy, r, alpha * accentLevel, room.dot * 0.8) }
                        if readyLevel > 0 { ring(ctx, cx, cy, r + 3, 1.5, alpha * readyLevel, c[Slot.accentRgb]) }
                    }
                }
            }
        }
    }

    private static func drawLane(_ ctx: CGContext, _ g: CueGeometry, _ s: CueState, _ accentLevel: Double) {
        let c = g.config
        let a = g.anchors
        let laneH = g.room.laneH
        let above = c[Slot.highwayLane] == 1
        let top = above ? a.laneEdge : a.laneEdge - laneH
        let mid = top + laneH / 2
        let hwOp = pct(c, Slot.highwayOpacity)
        let hw = c[Slot.highwayRgb]
        if !s.idle {
            fillRect(ctx, CGRect(x: a.row.minX, y: mid - g.line, width: a.row.width, height: 2 * g.line), hw, hwOp * 0.35)
            drawShape(ctx, g.target, stroke: 0, x: g.barX, y: mid, scale: 1, rgb: hw, alpha: hwOp * 0.35)
        }
        // Only moving ink disappears at the ends. Keep the receiver and
        // the bar's glow whole, including on a narrow practice card.
        ctx.saveGState()
        ctx.clip(to: CGRect(x: a.row.minX, y: top, width: a.row.width, height: laneH))
        for pass in 0..<2 {
            var j = 0
            while j < s.count {
                defer { j += 1 }
                if s.element[j] != El.note || s.emphasised[j] != (pass == 1) { continue }
                let alpha = CueState.level(s.opacity[j]) * hwOp
                if alpha <= 0 { continue }
                let v = s.tx[j].isNaN ? 0 : s.tx[j]
                let x = g.barX + g.dir * g.travel * CGFloat(v) / 1000
                if c[Slot.highwayZone] != 0 {
                    // Rounded like the desktop `.cue-zone`.
                    fillRound(ctx, CGRect(x: x - g.zoneW / 2, y: mid - laneH * 0.32, width: g.zoneW, height: laneH * 0.64),
                              min(laneH * 0.16, g.zoneW / 2), c[Slot.accentRgb], alpha * 0.3)
                }
                let emph = s.emphasised[j]
                let scale: CGFloat = !emph ? 1 : c[Slot.highwayShape] == Customization.NoteShape.diamond ? 0.98 / 0.78 : 1.25
                drawShape(ctx, g.shape, stroke: g.shapeStroke, x: x, y: mid, scale: scale, rgb: emph ? c[Slot.targetRgb] : hw, alpha: alpha)
            }
        }
        ctx.restoreGState()
        let bar = CGRect(x: g.barX - g.barWidth / 2, y: top, width: g.barWidth, height: laneH)
        if !s.idle {
            fillRound(ctx, bar, g.barWidth / 2, hw, hwOp)
            if !a.seeThrough { fade(ctx, g, top: top, height: laneH) }
        }
        if accentLevel > 0, c[Slot.accentLightBar] != 0 {
            if let img = g.barGlowImage {
                ctx.saveGState()
                ctx.setAlpha(accentLevel * accentLevel)
                ctx.draw(img, in: bar.insetBy(dx: -g.barGlowPad, dy: -g.barGlowPad))
                ctx.restoreGState()
            }
            fillRound(ctx, bar, g.barWidth / 2, c[Slot.accentRgb], accentLevel)
        }
    }

    /// The far end of the lane fades into the opaque ground.
    private static func fade(_ ctx: CGContext, _ g: CueGeometry, top: CGFloat, height: CGFloat) {
        let row = g.anchors.row
        let laneW = row.width * CueGeometry.fadeFraction
        guard let gradient = g.fadeGradient else { return }
        let rect: CGRect
        let start: CGPoint
        let end: CGPoint
        if g.dir < 0 {
            rect = CGRect(x: row.minX, y: top, width: laneW, height: height)
            start = CGPoint(x: row.minX + laneW, y: 0)
            end = CGPoint(x: row.minX, y: 0)
        } else {
            rect = CGRect(x: row.maxX - laneW, y: top, width: laneW, height: height)
            start = CGPoint(x: row.maxX - laneW, y: 0)
            end = CGPoint(x: row.maxX, y: 0)
        }
        ctx.saveGState()
        ctx.clip(to: rect)
        ctx.drawLinearGradient(gradient, start: start, end: end, options: [])
        ctx.restoreGState()
    }

    private static func drawShape(_ ctx: CGContext, _ path: CGPath, stroke: CGFloat, x: CGFloat, y: CGFloat, scale: CGFloat, rgb: Int32, alpha: Double) {
        ctx.saveGState()
        ctx.translateBy(x: x, y: y)
        if scale != 1 { ctx.scaleBy(x: scale, y: scale) }
        ctx.addPath(path)
        if stroke > 0 {
            setStroke(ctx, rgb, alpha)
            ctx.setLineWidth(stroke)
            ctx.strokePath()
        } else {
            setFill(ctx, rgb, alpha)
            ctx.fillPath()
        }
        ctx.restoreGState()
    }

    private static func drawAccent(_ ctx: CGContext, _ g: CueGeometry, _ s: CueState, seconds: Substring?) {
        let c = g.config
        let a = g.anchors
        let fs = a.fs
        let style = c[Slot.accentStyle]
        let accK = CGFloat(c[Slot.accentSize]) / 100
        let accOp = pct(c, Slot.accentOpacity)
        let acc = c[Slot.accentRgb]
        let ssW = a.secondsRight - a.secondsLeft
        if !s.idle, style == Customization.AccentStyle.underline, c[Slot.when] == Customization.RhythmWhen.everySecond {
            underline(ctx, g, heightEm: 0.07 * accK, seconds: seconds, rgb: acc, alpha: accOp * 0.28)
        }
        for pass in 0..<2 {
            var j = 0
            while j < s.count {
                defer { j += 1 }
                let emph = s.emphasised[j]
                if emph != (pass == 1) { continue }
                let alpha = CueState.level(s.opacity[j]) * accOp
                if alpha <= 0 { continue }
                let rgb = emph ? c[Slot.targetRgb] : acc
                if s.element[j] == El.accent {
                    if style == Customization.AccentStyle.underline || emph {
                        underline(ctx, g, heightEm: (emph ? 0.11 : 0.07) * accK, seconds: seconds, rgb: rgb, alpha: alpha)
                    }
                    if style == Customization.AccentStyle.box {
                        let sw = 2 * accK
                        let rect = CGRect(
                            x: a.secondsLeft - 0.06 * fs + sw / 2, y: a.row.minY - 0.08 * fs + sw / 2,
                            width: ssW + 0.12 * fs - sw, height: a.row.height + 0.16 * fs - sw,
                        )
                        strokeRound(ctx, rect, 0.08 * fs, sw, rgb, alpha)
                    }
                } else if s.element[j] == El.ready {
                    let sw: CGFloat = 1.5
                    let rect = CGRect(
                        x: a.secondsLeft - 0.04 * fs + sw / 2, y: a.row.maxY + 0.03 * fs + sw / 2,
                        width: ssW + 0.08 * fs - sw, height: 0.13 * fs - sw,
                    )
                    strokeRound(ctx, rect, 0.04 * fs, sw, acc, alpha)
                }
            }
        }
    }

    /// Window Accent "digits": the seconds pair redrawn in the accent colour
    /// over the digits (the desktop's accent copy of the seconds).
    private static func drawAccentDigits(_ ctx: CGContext, _ g: CueGeometry, _ accent: (level: Double, emphasised: Bool),
                                         seconds: Substring?) {
        let c = g.config
        guard c[Slot.accentStyle] == Customization.AccentStyle.digits, accent.level > 0, let seconds, !seconds.isEmpty else { return }
        let alpha = accent.level * pct(c, Slot.accentOpacity)
        let rgb = accent.emphasised ? c[Slot.targetRgb] : c[Slot.accentRgb]
        drawPair(ctx, g, seconds, rgb, alpha)
    }

    private static func drawPair(_ ctx: CGContext, _ g: CueGeometry, _ seconds: Substring, _ rgb: Int32, _ alpha: Double) {
        var key: UInt32 = 0
        for b in seconds.utf8.prefix(4) { key = key << 8 | UInt32(b) }
        if key != g.digitsKey || g.digitsLine == nil {
            let attr = NSAttributedString(string: String(seconds), attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): g.digitFont,
                NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
            ])
            g.digitsLine = CTLineCreateWithAttributedString(attr)
            g.digitsKey = key
        }
        guard let line = g.digitsLine else { return }
        ctx.saveGState()
        setFill(ctx, rgb, alpha)
        // Top-left space: glyphs drawn upright through a flipped text matrix.
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.textPosition = CGPoint(x: g.anchors.secondsPenX, y: g.anchors.baselineY)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    /// It ends at most 0.14 em below the digits: a thick one grows upwards, behind their feet.
    /// Below it are the offsets, the lane or the edge.
    private static func underline(_ ctx: CGContext, _ g: CueGeometry, heightEm: CGFloat, seconds: Substring?, rgb: Int32, alpha: Double) {
        let a = g.anchors
        let fs = a.fs
        let drop = min(0.06, 0.14 - heightEm)
        let rect = CGRect(
            x: a.secondsLeft - 0.04 * fs, y: a.row.maxY + drop * fs,
            width: a.secondsRight - a.secondsLeft + 0.08 * fs, height: heightEm * fs,
        )
        guard drop < 0, let seconds, !seconds.isEmpty else { return fillRound(ctx, rect, 0.04 * fs, rgb, alpha) }
        // The aids lie over the digits here: leave the digits' own shapes out of it.
        ctx.beginTransparencyLayer(in: rect, auxiliaryInfo: nil)
        fillRound(ctx, rect, 0.04 * fs, rgb, alpha)
        ctx.setBlendMode(.clear)
        drawPair(ctx, g, seconds, rgb, 1)
        ctx.endTransparencyLayer()
    }

    private static func drawBrackets(_ ctx: CGContext, _ g: CueGeometry, _ s: CueState) {
        let c = g.config
        let a = g.anchors
        let fs = a.fs
        let bw = g.bracketW
        let top = a.row.minY + a.row.height * 0.04
        let d = g.room.travel
        let brOp = pct(c, Slot.bracketsOpacity)
        ctx.saveGState()
        ctx.setLineWidth(0.055 * fs)
        ctx.setLineJoin(.miter)
        for pass in 0..<2 {
            var j = 0
            while j < s.count {
                defer { j += 1 }
                let emph = s.emphasised[j]
                if emph != (pass == 1) { continue }
                let el = s.element[j]
                if el != El.bracket && el != El.bracketFlash { continue }
                let flash = el == El.bracketFlash
                let alpha = CueState.level(s.opacity[j]) * (flash ? 1 : brOp)
                if alpha <= 0 { continue }
                let v = flash || s.tx[j].isNaN ? 0 : s.tx[j]
                let rgb = emph ? c[Slot.targetRgb] : flash ? c[Slot.accentRgb] : c[Slot.bracketsRgb]
                setStroke(ctx, rgb, alpha)
                let shift = d * CGFloat(v) / 1000
                ctx.saveGState()
                ctx.translateBy(x: a.secondsLeft - 0.06 * fs - bw - shift, y: top)
                ctx.addPath(g.bracketL)
                ctx.strokePath()
                ctx.restoreGState()
                ctx.saveGState()
                ctx.translateBy(x: a.secondsRight + 0.06 * fs + shift, y: top)
                ctx.addPath(g.bracketR)
                ctx.strokePath()
                ctx.restoreGState()
            }
        }
        ctx.restoreGState()
    }

    // MARK: Primitives

    static let rgbSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    /// sRGB colour of a config `0xRRGGBB` at `alpha` (geometry build only).
    static func cgColor(_ rgb: Int32, _ alpha: Double) -> CGColor {
        let v = Int(rgb) & 0xFFFFFF
        return CGColor(
            srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
            blue: CGFloat(v & 0xFF) / 255, alpha: CGFloat(min(max(alpha, 0), 1)),
        )
    }

    /// Fill / stroke in the sRGB space ``draw`` sets: components from a
    /// stack tuple, so no CGColor is made.
    @inline(__always) private static func setFill(_ ctx: CGContext, _ rgb: Int32, _ alpha: Double) {
        var v = components(rgb, alpha)
        withUnsafePointer(to: &v) { $0.withMemoryRebound(to: CGFloat.self, capacity: 4) { ctx.setFillColor($0) } }
    }

    @inline(__always) private static func setStroke(_ ctx: CGContext, _ rgb: Int32, _ alpha: Double) {
        var v = components(rgb, alpha)
        withUnsafePointer(to: &v) { $0.withMemoryRebound(to: CGFloat.self, capacity: 4) { ctx.setStrokeColor($0) } }
    }

    @inline(__always) private static func components(_ rgb: Int32, _ alpha: Double) -> (CGFloat, CGFloat, CGFloat, CGFloat) {
        let v = Int(rgb) & 0xFFFFFF
        return (CGFloat((v >> 16) & 0xFF) / 255, CGFloat((v >> 8) & 0xFF) / 255, CGFloat(v & 0xFF) / 255,
                CGFloat(min(max(alpha, 0), 1)))
    }

    /// A rounded rectangle into the context's path (no CGPath object).
    private static func addRound(_ ctx: CGContext, _ rect: CGRect, _ r: CGFloat) {
        guard r > 0 else {
            ctx.addRect(rect)
            return
        }
        ctx.move(to: CGPoint(x: rect.minX + r, y: rect.minY))
        ctx.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.maxY), radius: r)
        ctx.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX, y: rect.maxY), radius: r)
        ctx.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX, y: rect.minY), radius: r)
        ctx.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.minY), radius: r)
        ctx.closePath()
    }

    @inline(__always) private static func pct(_ c: [Int32], _ slot: Int) -> Double { Double(c[slot]) / 100 }

    private static func fillCircle(_ ctx: CGContext, _ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, _ rgb: Int32, _ alpha: Double) {
        setFill(ctx, rgb, alpha)
        ctx.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r))
    }

    private static func ring(_ ctx: CGContext, _ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, _ width: CGFloat, _ alpha: Double, _ rgb: Int32) {
        setStroke(ctx, rgb, alpha)
        ctx.setLineWidth(width)
        ctx.strokeEllipse(in: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r))
    }

    /// The in-window tint: an accent disc with a pre-baked soft Gaussian glow
    /// (zero per-frame CPU blur on hot cue frames).
    private static func glowCircle(_ ctx: CGContext, _ g: CueGeometry, _ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, _ alpha: Double, _ blur: CGFloat) {
        if let img = g.dotGlowImage {
            let span = r + g.dotGlowPad
            ctx.saveGState()
            ctx.setAlpha(alpha * alpha)
            ctx.draw(img, in: CGRect(x: cx - span, y: cy - span, width: 2 * span, height: 2 * span))
            ctx.restoreGState()
        }
        fillCircle(ctx, cx, cy, r, g.config[Slot.accentRgb], alpha)
    }

    fileprivate static func fillCircleBaked(_ ctx: CGContext, _ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, _ rgb: Int32) {
        fillCircle(ctx, cx, cy, r, rgb, 1)
    }

    fileprivate static func fillRoundBaked(_ ctx: CGContext, _ rect: CGRect, _ radius: CGFloat, _ rgb: Int32) {
        fillRound(ctx, rect, radius, rgb, 1)
    }

    private static func fillRect(_ ctx: CGContext, _ rect: CGRect, _ rgb: Int32, _ alpha: Double) {
        setFill(ctx, rgb, alpha)
        ctx.fill(rect)
    }

    private static func fillRound(_ ctx: CGContext, _ rect: CGRect, _ radius: CGFloat, _ rgb: Int32, _ alpha: Double) {
        let r = min(radius, rect.width / 2, rect.height / 2)
        setFill(ctx, rgb, alpha)
        addRound(ctx, rect, max(0, r))
        ctx.fillPath()
    }

    private static func strokeRound(_ ctx: CGContext, _ rect: CGRect, _ radius: CGFloat, _ width: CGFloat, _ rgb: Int32, _ alpha: Double) {
        let r = max(0, min(radius, rect.width / 2, rect.height / 2))
        setStroke(ctx, rgb, alpha)
        ctx.setLineWidth(width)
        addRound(ctx, rect, r)
        ctx.strokePath()
    }
}
