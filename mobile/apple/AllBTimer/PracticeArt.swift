import CoreGraphics
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Colours and unit shapes of the practice scene, the web's values (`play.css`, `cards.css`).
/// Everything is drawn from simple paths, no game art. The scene is dark in both themes, like
/// the overlay box.
///
/// Paths are parsed once on their own box (sigils 48, glyphs and marks 24); the drawing code scales them.
enum PracticeArt {
    static func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha,
        )
    }

    /// Android `0xAARRGGBB`.
    static func packed(_ v: UInt32) -> CGColor {
        rgb(v & 0xFF_FFFF, CGFloat(v >> 24) / 255)
    }

    static let night = rgb(0x070D1C)
    #if os(iOS)
    static let nightUI = UIColor(cgColor: night)
    #endif

    /// A picture in top-left points, on one kind of bitmap on both platforms, so shadows
    /// (which ignore the transform) come out the same.
    static func image(size: CGSize, scale: CGFloat, draw: (CGContext) -> Void) -> CGImage? {
        guard size.width > 0, size.height > 0 else { return nil }
        let h = Int((size.height * scale - 0.01).rounded(.up))
        guard let ctx = CGContext(
            data: nil, width: Int((size.width * scale - 0.01).rounded(.up)), height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: scale, y: -scale)
        draw(ctx)
        return ctx.makeImage()
    }

    /// A CSS shadow (`dy` down, `blur`, points) on whatever `ctx` of ``image(size:scale:draw:)`` draws next.
    static func shadow(_ ctx: CGContext, _ blur: CGFloat, _ color: CGColor, dy: CGFloat = 0, dx: CGFloat = 0) {
        let t = ctx.userSpaceToDeviceSpaceTransform
        let k = hypot(t.b, t.d)
        ctx.setShadow(offset: CGSize(width: dx * k, height: -dy * k), blur: blur * k, color: color)
    }

    /// Only the shadow of what `draw` draws: the thing itself stands far outside. For
    /// several soft glows under one text, without making its strokes heavier.
    static func glow(_ ctx: CGContext, _ blur: CGFloat, _ color: CGColor, dy: CGFloat = 0, _ draw: () -> Void) {
        ctx.saveGState()
        shadow(ctx, blur, color, dy: dy, dx: 4_000)
        ctx.translateBy(x: -4_000, y: 0)
        draw()
        ctx.restoreGState()
    }

    // MARK: The game's plates and panels

    static let plateGround = rgb(0x252B43, 0.8)
    static let plateHover = rgb(0x343C5C, 0.86)
    /// The keyboard ring, the dark theme's: the scene is dark in both.
    static let focus = rgb(0xBEDFFF)
    static let plateLine = rgb(0x9BAFD7, 0.2)
    static let plateFoot = rgb(0xAFBEE6, 0.22)
    static let caps = rgb(0xEEF3FF)
    static let capsGlow = rgb(0xB9CCFF, 0.72)
    static let nameSquare = (left: rgb(0x80C0CD), right: rgb(0xFF8FAF))
    static let scoreGlow = (left: rgb(0x2B93B8), right: rgb(0xE0407F))
    static let ourBar: [UInt32] = [0x128AC9, 0x1193DA, 0x11B7E8, 0x18EFFA]
    static let theirBar: [UInt32] = [0xFF64E7, 0xF52FAC, 0xE12E70, 0xD82D68]
    static let spark = (left: rgb(0xB8FBFF), right: rgb(0xFFC4F0))
    static let ringArc = rgb(0x0BC2F0)
    static let clockRed = rgb(0xF47583)
    static let callName = rgb(0xFFEA9F)
    static let chatName = rgb(0x4CD6F6)
    static let chatText = rgb(0xC4D1D9)
    static let pill = rgb(0x2E3A70, 0.86)
    static let pillLine = rgb(0x96AADC, 0.35)
    static let level = rgb(0xC3CDF2)
    static let shade = (near: rgb(0x040816, 0.8), far: rgb(0x040816, 0.55))
    static let signal = rgb(0x2453BF)
    static let subtitle = rgb(0x070D1C, 0.72)

    /// A flat plate with its thin line and its lighter foot.
    static func plate(_ ctx: CGContext, _ rect: CGRect, u: CGFloat, ground: CGColor = plateGround) {
        let shape = CGPath(roundedRect: rect, cornerWidth: 2 * u, cornerHeight: 2 * u, transform: nil)
        ctx.saveGState()
        ctx.addPath(shape)
        ctx.clip()
        ctx.setFillColor(ground)
        ctx.fill(rect)
        ctx.setFillColor(plateFoot)
        ctx.fill(CGRect(x: rect.minX, y: rect.maxY - 1.5, width: rect.width, height: 1.5))
        ctx.restoreGState()
        inline(ctx, rect, corner: 2 * u, color: plateLine)
    }

    /// A line of 1 pt inside `rect`'s edge.
    static func inline(_ ctx: CGContext, _ rect: CGRect, corner: CGFloat, color: CGColor) {
        let r = max(0, corner - 0.5)
        ctx.addPath(CGPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerWidth: r, cornerHeight: r, transform: nil))
        ctx.setStrokeColor(color)
        ctx.setLineWidth(1)
        ctx.strokePath()
    }

    /// The game's dialog shape, shared by CALL and the HOME box: two round corners (top right,
    /// bottom left), a light edge with its glow, a teal lip under it, a hatched tab.
    struct Panel {
        var ground: CGColor
        var corner: CGFloat, edge: CGFloat, lip: CGFloat, blur: CGFloat, spread: CGFloat
        var glow: CGColor, lipColor: CGColor
        /// One unit of the tab, and its way from the corner.
        var tab: CGFloat, tabInset: CGFloat

        /// CALL, `c` one unit of a panel 142 tall.
        static func call(_ c: CGFloat) -> Panel {
            Panel(ground: rgb(0x26305C, 0.93), corner: 21 * c, edge: max(1.2, 2 * c), lip: max(2, 4.5 * c),
                  blur: 11 * c, spread: 2.5 * c, glow: rgb(0x688CD6, 0.7), lipColor: rgb(0x58AAAA, 0.8),
                  tab: max(c, 0.47), tabInset: 2 * c)
        }

        /// The HOME box, `c` one canvas unit up to 1.1.
        static func home(_ c: CGFloat) -> Panel {
            Panel(ground: rgb(0x4C5B82, 0.92), corner: max(10, 21 * c), edge: max(1, 2 * c), lip: max(2, 4.5 * c),
                  blur: max(6, 11 * c), spread: max(1.2, 2.5 * c), glow: rgb(0x688CD6, 0.75), lipColor: rgb(0x58AAAA, 0.75),
                  tab: max(c, 0.47), tabInset: 2 * c)
        }

        func shape(_ rect: CGRect) -> CGPath {
            let r = min(corner, min(rect.width, rect.height) / 2)
            let p = CGMutablePath()
            p.move(to: rect.origin)
            p.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.maxY), radius: r)
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            p.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY), tangent2End: rect.origin, radius: r)
            p.closeSubpath()
            return p
        }

        func draw(_ ctx: CGContext, _ rect: CGRect) {
            let body = shape(rect)
            let around = rect.insetBy(dx: -200, dy: -200)
            ctx.saveGState()
            ctx.addRect(around)
            ctx.addPath(body)
            ctx.clip(using: .evenOdd)
            ctx.addPath(shape(rect.offsetBy(dx: 0, dy: lip)))
            ctx.setFillColor(lipColor)
            ctx.fillPath()
            ctx.restoreGState()

            ctx.saveGState()
            ctx.addPath(body)
            ctx.clip()
            ctx.setFillColor(ground)
            ctx.fill(rect)
            PracticeArt.glow(ctx, blur, glow) {
                ctx.addRect(around)
                ctx.addPath(shape(rect.insetBy(dx: spread, dy: spread)))
                ctx.setFillColor(rgb(0x000000))
                ctx.fillPath(using: .evenOdd)
            }
            let hatch = CGRect(x: rect.minX + tabInset, y: rect.minY + tabInset, width: 30 * tab, height: 8.5 * tab)
            ctx.clip(to: hatch)
            ctx.setFillColor(rgb(0xB4CBF8))
            ctx.fill(hatch)
            ctx.setStrokeColor(rgb(0x7FA4EA))
            let line = max(1, 3 * tab), step = line + max(0.6, tab)
            ctx.setLineWidth(line)
            var x = hatch.minX - hatch.height
            while x < hatch.maxX + hatch.height {
                ctx.move(to: CGPoint(x: x, y: hatch.minY - 1))
                ctx.addLine(to: CGPoint(x: x + hatch.height + 2, y: hatch.maxY + 1))
                x += step * 2.0.squareRoot()
            }
            ctx.strokePath()
            ctx.restoreGState()
            ctx.addPath(shape(rect.insetBy(dx: edge / 2, dy: edge / 2)))
            ctx.setStrokeColor(rgb(0x90B4F3))
            ctx.setLineWidth(edge)
            ctx.strokePath()
        }
    }

    static let readout = rgb(0xF5F9FF)
    /// The countdown / Time banner: a deep ink with a pale halo. It sits on the
    /// court's bright middle (49 % of the height, clear of the shade), where white
    /// reads under 4.5:1; this ink reads at 5.5:1 or more on every part of the band
    /// at any aspect, before its halo (same on every host).
    static let bannerInk = rgb(0x211642)
    static let bannerHalo = packed(0xB3F5_EAFF)
    static let hudShadow = rgb(0x040816, 0.90)
    /// The hit bar's two sides.
    static let early = rgb(0x92E6FF)
    static let late = rgb(0xFFA3C8)
    /// The disc per element (0 fire, 1 wind, 2 water), top to bottom, and its badge: the web's
    /// `cards.css`.
    static let hi: [UInt32] = [0xF7C3B4, 0xBFE8D6, 0xC3DEF5]
    static let mid: [UInt32] = [0xCB6470, 0x3F9482, 0x5584C4]
    static let low: [UInt32] = [0xA4566F, 0x3B7A86, 0x5068A8]
    static let badgeA: [UInt32] = [0xF36F62, 0x50D4A9, 0x40ABEA]
    static let badgeB: [UInt32] = [0xE15B4E, 0x40B18E, 0x427EC9]
    /// The rest: over the disc, under the rim, the badge and the number.
    static let cooling = rgb(0x202120, 0.85)

    /// Judgement tones: perfect, great, good (shown as "close"), miss, neutral (no call).
    static let tone: [CGColor] = [rgb(0xFFD479), rgb(0x9DB9FF), rgb(0xC4B5FD), rgb(0x98A7C4), rgb(0x98A7C4)]
    /// Distraction bloom hues (core plan hue 0-3): (rgb, alpha).
    static let fxHue: [(UInt32, CGFloat)] = [
        (0x9DB9FF, 153.0 / 255), (0xFFAADC, 153.0 / 255), (0xFFD68C, 140.0 / 255), (0xC8A0FF, 153.0 / 255),
    ]

    // MARK: Paths (24 x 24 box)

    /// The web's eight sigils (`Cards.tsx` `sigils`, a 48 box, stroked white 2.3, round caps and
    /// joins): compass, star, crystal, sprout, moon, bloom, sunrise, prism. Card kind k shows
    /// sigil `k % 8`, as on the web.
    static let sigilData: [String] = [
        "M24 3 29 18 43 24 29 30 24 45 19 30 5 24 19 18Z M24 17 31 24 24 31 17 24Z",
        "M24 4 40 32 8 32Z M24 44 8 16 40 16Z",
        "M24 4 39 13 39 31 24 44 9 31 9 13Z M9 13 24 19 39 13 M24 19V44 M9 31 24 25 39 31",
        "M24 43V15 M24 28Q7 24 7 10Q22 11 24 28 M24 33Q41 29 41 15Q26 16 24 33 M20 10 24 5 28 10 24 15Z",
        "M27 5A19 19 0 1 0 43 30Q22 37 27 5Z M36 9 38 15 44 17 38 19 36 25 34 19 28 17 34 15Z",
        "M24 4Q4 24 24 44Q44 24 24 4Z M4 24Q24 4 44 24Q24 44 4 24Z M24 17 31 24 24 31 17 24Z",
        "M5 25Q14 13 23 23T43 20 M7 33Q16 21 25 31T41 29 M14 15A11 11 0 0 1 35 16 M24 3V7 M8 9 11 12 M40 9 37 12",
        "M24 5 42 24 24 43 6 24Z M24 13 35 24 24 35 13 24Z M6 24H42 M24 5V43",
    ]

    /// The element badges' glyphs (`Cards.tsx` `badges`, a 24 box, white): flame (fill), wind (stroke 2.6), drop (fill).
    static let badgeData: [String] = [
        "M13 1C15 7 21 9 20 15A8 8 0 0 1 4 15Q4 11 8 8Q8 12 11 13Q10 8 13 1Z",
        "M2 8H13A3 3 0 1 0 10 5M2 12H18A3 3 0 1 1 15 15M3 17H10",
        "M12 1C15 7 20 10 20 15A8 8 0 0 1 4 15C4 10 9 6 12 1Z",
    ]

    /// The sigil card kind `kind` shows (the web's `sigils[kind % 8]`).
    static func sigil(of kind: Int) -> Int { ((kind % sigilData.count) + sigilData.count) % sigilData.count }

    static let sigils: [CGPath] = sigilData.map(SVGPath.parse)
    static let glyphs: [CGPath] = badgeData.map(SVGPath.parse)
    static let windElement = 1

    /// Judgement marks for the call chips: check, tilde, cross (shapes, so no font needs the glyph).
    static let markCheck = SVGPath.parse("M5 12.5 10 17.5 19 7")
    static let markClose = SVGPath.parse("M4.5 13.5c2.5-3.5 5-3.5 7.5 0s5 3.5 7.5 0")
    static let markCross = SVGPath.parse("M6.5 6.5l11 11M17.5 6.5l-11 11")

    /// The core element of every card kind (0-19), read once.
    static let elements: [Int] = (0..<20).map { min(max(Int(Practice.cardElement(Int32($0))), 0), 2) }

    // MARK: Gradients

    static func gradient(_ stops: [(CGColor, CGFloat)]) -> CGGradient {
        CGGradient(
            colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
            colors: stops.map(\.0) as CFArray,
            locations: stops.map(\.1),
        )!
    }

    /// A radial gradient from `centre` (unit `radius`), Android `RadialGradient` with CLAMP.
    static func radial(_ ctx: CGContext, _ g: CGGradient, centre: CGPoint, radius: CGFloat) {
        ctx.drawRadialGradient(g, startCenter: centre, startRadius: 0, endCenter: centre, endRadius: radius, options: [.drawsAfterEndLocation])
    }
}

/// The small SVG path subset the art uses (M L H V C S Q T A Z, absolute and
/// relative, implicit repeats, compact numbers like `1.7.9` or `0-3-3`).
/// Arcs are circular here (every arc in the art has rx = ry).
enum SVGPath {
    /// The commands `parse` knows; `supports` is false for any other letter.
    static let commands = Set("MmLlHhVvCcSsQqTtAaZz")

    static func supports(_ d: String) -> Bool {
        d.allSatisfy { !$0.isLetter || commands.contains($0) || $0 == "e" || $0 == "E" }
    }

    static func parse(_ d: String) -> CGPath {
        let path = CGMutablePath()
        let chars = Array(d.utf8)
        var i = 0
        var cmd: UInt8 = 0
        var cur = CGPoint.zero
        var start = CGPoint.zero
        var lastCtrl: CGPoint?
        var lastQuad: CGPoint?

        func skip() {
            while i < chars.count, chars[i] == 0x20 || chars[i] == 0x2C || chars[i] == 0x0A || chars[i] == 0x09 { i += 1 }
        }
        func isNumberStart(_ c: UInt8) -> Bool { (c >= 0x30 && c <= 0x39) || c == 0x2D || c == 0x2B || c == 0x2E }
        func number() -> CGFloat {
            skip()
            let s = i
            if i < chars.count, chars[i] == 0x2D || chars[i] == 0x2B { i += 1 }
            var dot = false
            while i < chars.count {
                let c = chars[i]
                if c >= 0x30 && c <= 0x39 {
                    i += 1
                } else if c == 0x2E, !dot {
                    dot = true
                    i += 1
                } else if (c == 0x65 || c == 0x45), i + 1 < chars.count {
                    i += 1
                    if chars[i] == 0x2D || chars[i] == 0x2B { i += 1 }
                } else {
                    break
                }
            }
            return CGFloat(Double(String(decoding: chars[s..<i], as: UTF8.self)) ?? 0)
        }
        func flag() -> Bool {
            skip()
            let v = i < chars.count && chars[i] == 0x31
            i += 1
            return v
        }

        while true {
            skip()
            guard i < chars.count else { break }
            let c = chars[i]
            if !isNumberStart(c) {
                cmd = c
                i += 1
                if cmd == 0x5A || cmd == 0x7A { // Z z
                    path.closeSubpath()
                    cur = start
                    lastCtrl = nil
                    lastQuad = nil
                    continue
                }
            }
            let rel = cmd >= 0x61
            let base = rel ? cur : .zero
            switch cmd | 0x20 { // lower-cased
            case 0x6D: // m
                let p = CGPoint(x: base.x + number(), y: base.y + number())
                path.move(to: p)
                cur = p
                start = p
                lastCtrl = nil
                cmd = rel ? 0x6C : 0x4C // following pairs are line-tos
            case 0x6C: // l
                let p = CGPoint(x: base.x + number(), y: base.y + number())
                path.addLine(to: p)
                cur = p
                lastCtrl = nil
            case 0x68: // h
                let x = number()
                cur = CGPoint(x: rel ? cur.x + x : x, y: cur.y)
                path.addLine(to: cur)
                lastCtrl = nil
            case 0x76: // v
                let y = number()
                cur = CGPoint(x: cur.x, y: rel ? cur.y + y : y)
                path.addLine(to: cur)
                lastCtrl = nil
            case 0x63: // c
                let c1 = CGPoint(x: base.x + number(), y: base.y + number())
                let c2 = CGPoint(x: base.x + number(), y: base.y + number())
                let p = CGPoint(x: base.x + number(), y: base.y + number())
                path.addCurve(to: p, control1: c1, control2: c2)
                lastCtrl = c2
                cur = p
            case 0x73: // s
                let c1 = lastCtrl.map { CGPoint(x: 2 * cur.x - $0.x, y: 2 * cur.y - $0.y) } ?? cur
                let c2 = CGPoint(x: base.x + number(), y: base.y + number())
                let p = CGPoint(x: base.x + number(), y: base.y + number())
                path.addCurve(to: p, control1: c1, control2: c2)
                lastCtrl = c2
                cur = p
            case 0x71: // q
                let c1 = CGPoint(x: base.x + number(), y: base.y + number())
                let p = CGPoint(x: base.x + number(), y: base.y + number())
                path.addQuadCurve(to: p, control: c1)
                lastCtrl = nil
                lastQuad = c1
                cur = p
                continue
            case 0x74: // t: the control point is the previous one reflected
                let c1 = lastQuad.map { CGPoint(x: 2 * cur.x - $0.x, y: 2 * cur.y - $0.y) } ?? cur
                let p = CGPoint(x: base.x + number(), y: base.y + number())
                path.addQuadCurve(to: p, control: c1)
                lastCtrl = nil
                lastQuad = c1
                cur = p
                continue
            case 0x61: // a
                let rx = number()
                _ = number() // ry (circular arcs only)
                _ = number() // x-axis rotation
                let large = flag()
                let sweep = flag()
                let p = CGPoint(x: base.x + number(), y: base.y + number())
                arc(path, from: cur, to: p, radius: rx, large: large, sweep: sweep)
                cur = p
                lastCtrl = nil
            default:
                i += 1
            }
            lastQuad = nil
        }
        return path
    }

    /// SVG endpoint arc (circle) to centre form (SVG 1.1 implementation notes F.6.5).
    private static func arc(_ path: CGMutablePath, from p0: CGPoint, to p1: CGPoint, radius: CGFloat, large: Bool, sweep: Bool) {
        let dx = (p0.x - p1.x) / 2
        let dy = (p0.y - p1.y) / 2
        let d2 = dx * dx + dy * dy
        guard d2 > 0 else { return }
        var r = abs(radius)
        if r * r < d2 { r = d2.squareRoot() }
        var k = ((r * r - d2) / d2).squareRoot()
        if large == sweep { k = -k }
        // Centre: midpoint plus k * the perpendicular of (dx, dy).
        let cx = k * dy + (p0.x + p1.x) / 2
        let cy = -k * dx + (p0.y + p1.y) / 2
        let a0 = atan2(p0.y - cy, p0.x - cx)
        var a1 = atan2(p1.y - cy, p1.x - cx)
        var delta = a1 - a0
        if sweep, delta < 0 { delta += 2 * .pi }
        if !sweep, delta > 0 { delta -= 2 * .pi }
        a1 = a0 + delta
        // `clockwise: false` walks increasing angles (SVG sweep = 1).
        path.addArc(center: CGPoint(x: cx, y: cy), radius: r, startAngle: a0, endAngle: a1, clockwise: !sweep)
    }
}

/// CSS box-shadow blurs on circles as radial gradients: a blur of B is a Gaussian of sigma
/// B / 2 (CSS Backgrounds 3), and across a circle's edge its profile is the normal CDF.
/// Android's `Glow` is the same rule.
enum PracticeGlow {
    /// Standard normal CDF (Abramowitz and Stegun 7.1.26, error below 1.5e-7).
    static func cdf(_ x: Double) -> Double {
        let z = abs(x) / 2.0.squareRoot()
        let t = 1 / (1 + 0.3275911 * z)
        let poly = ((((1.061405429 * t - 1.453152027) * t + 1.421413741) * t - 0.284496736) * t + 0.254829592) * t
        let erf = 1 - poly * exp(-z * z)
        return x >= 0 ? 0.5 * (1 + erf) : 0.5 * (1 - erf)
    }

    /// The profile's stops over [0, radius] (25 samples across +-3 sigma): a circle of radius
    /// `edge` blurred by `sigma`, outside it (`inward` false: full inside, fading out) or an
    /// inset shadow (full outside `edge`, fading in towards the centre).
    static func stops(radius: CGFloat, edge: CGFloat, sigma: CGFloat, inward: Bool) -> [(rho: CGFloat, alpha: CGFloat)] {
        var rhos: [CGFloat] = [0]
        for i in 0...24 {
            let rho = edge - 3 * sigma + 6 * sigma * CGFloat(i) / 24
            if rho > rhos[rhos.count - 1] + 1e-4, rho < radius { rhos.append(rho) }
        }
        if radius > rhos[rhos.count - 1] { rhos.append(radius) }
        return rhos.map { rho in
            let x = Double((inward ? rho - edge : edge - rho) / sigma)
            return (rho, CGFloat(cdf(x)))
        }
    }

    static func gradient(radius: CGFloat, rgb: UInt32, alpha: CGFloat, edge: CGFloat, sigma: CGFloat, inward: Bool) -> CGGradient {
        PracticeArt.gradient(stops(radius: radius, edge: edge, sigma: sigma, inward: inward).map {
            (PracticeArt.rgb(rgb, alpha * $0.alpha), $0.rho / radius)
        })
    }
}

/// The card, the web's (`ui/src/app/practice/cards.css`): a flat bright disc with a white rim,
/// a white drawing and its element's square badge; the ring of a card that counts more; the
/// light and the pale ring of a pressed one; the key's number where there are keys. Pictures
/// drawn once per card size, each centred on the card's centre in a square of its own side:
/// a frame only sets opacities and transforms.
final class PracticeSprites {
    let diameter: CGFloat
    let scale: CGFloat
    let bodySide: CGFloat
    let sigilSide: CGFloat
    let badgeSide: CGFloat
    let ringSide: CGFloat
    let haloSide: CGFloat

    let bodies: [CGImage]
    let badges: [CGImage]
    let rings: [CGImage]
    let sigils: [CGImage]
    let rim: CGImage?
    let flash: CGImage?
    let halo: CGImage?

    init(diameter d: CGFloat, scale: CGFloat) {
        diameter = d
        self.scale = scale
        let s = d / 96
        let body = 2 * (d / 2 + 9 * s + 1).rounded(.up), sigil = 2 * (0.28 * d + 2).rounded(.up), ring = 2 * (0.56 * d + 18 * s + 1).rounded(.up)
        // The badge's box reaches 38 + 26.5 right of the centre.
        let badge = 2 * (68 * s + 1).rounded(.up)
        (bodySide, sigilSide, badgeSide, ringSide) = (body, sigil, badge, ring)
        haloSide = 2 * (d / 2 + 18 * s + 1).rounded(.up)
        func render(_ side: CGFloat, _ draw: (CGContext) -> Void) -> CGImage? {
            PracticeArt.image(size: CGSize(width: side, height: side), scale: scale) { ctx in
                ctx.translateBy(x: side / 2, y: side / 2)
                draw(ctx)
            }
        }
        bodies = (0..<3).compactMap { el in render(body) { Self.drawBody($0, el: el, d: d) } }
        badges = (0..<3).compactMap { el in render(badge) { Self.drawBadge($0, el: el, d: d) } }
        rings = (0..<3).compactMap { el in render(ring) { Self.drawRing($0, el: el, d: d) } }
        sigils = PracticeArt.sigils.indices.compactMap { i in render(sigil) { Self.drawSigil($0, i, d: d) } }
        rim = render(bodySide) { Self.drawRim($0, d: d) }
        flash = render(bodySide) { ctx in
            ctx.addEllipse(in: Self.circle(d / 2))
            ctx.clip()
            PracticeArt.radial(ctx, Self.flashGradient, centre: .zero, radius: d * 0.5.squareRoot())
        }
        halo = render(haloSide) { Self.drawHalo($0, d: d) }
    }

    /// The largest picture's side: the card's own frame.
    var side: CGFloat { max(ringSide, badgeSide, bodySide) }

    func sigil(kind: Int) -> CGImage? {
        let i = PracticeArt.sigil(of: kind)
        return i < sigils.count ? sigils[i] : nil
    }

    private static let flashGradient = PracticeArt.gradient([
        (PracticeArt.rgb(0xFFFFFF), 0), (PracticeArt.rgb(0xFFFFFF), 0.2), (PracticeArt.rgb(0xF3E6FF), 0.9), (PracticeArt.rgb(0xF3E6FF), 1),
    ])

    private static func circle(_ r: CGFloat) -> CGRect { CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r) }

    /// Clips to everything outside the circle of radius `r`.
    private static func clipOut(_ ctx: CGContext, _ r: CGFloat) {
        ctx.addRect(CGRect(x: -10_000, y: -10_000, width: 20_000, height: 20_000))
        ctx.addEllipse(in: circle(r))
        ctx.clip(using: .evenOdd)
    }

    /// A soft edge outside the circle of radius `r`: a CSS shadow of `blur`, grown by `spread`, `dy` down.
    private static func outside(_ ctx: CGContext, r: CGFloat, spread: CGFloat = 0, blur: CGFloat, dy: CGFloat = 0, rgb: UInt32, alpha: CGFloat) {
        ctx.saveGState()
        clipOut(ctx, r)
        let far = r + spread + 1.5 * blur
        PracticeArt.radial(ctx, PracticeGlow.gradient(radius: far, rgb: rgb, alpha: alpha, edge: r + spread, sigma: blur / 2, inward: false),
                           centre: CGPoint(x: 0, y: dy), radius: far)
        ctx.restoreGState()
    }

    /// The disc: light at the top (tilted 12 degrees), deep below, light again towards the rim.
    static func drawBody(_ ctx: CGContext, el: Int, d: CGFloat) {
        let r = d / 2, s = d / 96
        outside(ctx, r: r, blur: 5 * s, dy: 1.5 * s, rgb: 0x060A1A, alpha: 0.42)
        ctx.saveGState()
        ctx.addEllipse(in: circle(r))
        ctx.clip()
        // CSS linear-gradient(168deg, hi -22%, mid 22%, low 108%) on a square of d.
        let a = 168 * CGFloat.pi / 180
        let way = CGPoint(x: sin(a), y: -cos(a))
        let half = d * (abs(way.x) + abs(way.y)) / 2
        func at(_ t: CGFloat) -> CGPoint { CGPoint(x: way.x * half * (2 * t - 1), y: way.y * half * (2 * t - 1)) }
        let fall = PracticeArt.gradient([
            (PracticeArt.rgb(PracticeArt.hi[el]), 0), (PracticeArt.rgb(PracticeArt.mid[el]), 0.44 / 1.3), (PracticeArt.rgb(PracticeArt.low[el]), 1),
        ])
        ctx.drawLinearGradient(fall, start: at(-0.22), end: at(1.08), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        let edge = PracticeArt.gradient([
            (PracticeArt.rgb(PracticeArt.hi[el], 0), 0), (PracticeArt.rgb(PracticeArt.hi[el], 0), 0.52),
            (PracticeArt.rgb(PracticeArt.hi[el], 0.55), 0.71), (PracticeArt.rgb(PracticeArt.hi[el], 0.55), 1),
        ])
        PracticeArt.radial(ctx, edge, centre: .zero, radius: d * 0.5.squareRoot())
        ctx.restoreGState()
    }

    static func drawRim(_ ctx: CGContext, d: CGFloat) {
        let w = 1.9 * d / 96
        ctx.setStrokeColor(PracticeArt.rgb(0xFFFFFF))
        ctx.setLineWidth(w)
        ctx.strokeEllipse(in: circle(d / 2 - w / 2))
    }

    /// 56 % of the card, a 48 box stroked white 2.3.
    static func drawSigil(_ ctx: CGContext, _ i: Int, d: CGFloat) {
        let k = 0.56 * d / 48
        ctx.scaleBy(x: k, y: k)
        ctx.translateBy(x: -24, y: -24)
        ctx.addPath(PracticeArt.sigils[i])
        ctx.setStrokeColor(PracticeArt.rgb(0xFFFFFF))
        ctx.setLineWidth(2.3)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }

    /// A sharp square on its corner, 53 wide, 38 right and 32 up of the card's centre; the sign upright.
    static func drawBadge(_ ctx: CGContext, el: Int, d: CGFloat) {
        let s = d / 96, b = 0.3904 * d, h = b / 2
        let rect = CGRect(x: -h, y: -h, width: b, height: b)
        ctx.translateBy(x: 0.3958 * d, y: -0.3333 * d)
        ctx.saveGState()
        ctx.rotate(by: .pi / 4)
        ctx.saveGState()
        PracticeArt.shadow(ctx, 3 * s, PracticeArt.rgb(0x060922, 0.4))
        ctx.setFillColor(PracticeArt.rgb(PracticeArt.badgeA[el]))
        ctx.fill(rect)
        ctx.restoreGState()
        ctx.saveGState()
        ctx.clip(to: rect)
        let fill = PracticeArt.gradient([(PracticeArt.rgb(PracticeArt.badgeA[el]), 0), (PracticeArt.rgb(PracticeArt.badgeB[el]), 1)])
        ctx.drawLinearGradient(fill, start: CGPoint(x: -h, y: -h), end: CGPoint(x: h, y: h), options: [])
        ctx.restoreGState()
        ctx.setStrokeColor(PracticeArt.rgb(0xFFFFFF, 0.26))
        ctx.setLineWidth(2.6 * s)
        ctx.stroke(rect.insetBy(dx: 1.3 * s, dy: 1.3 * s))
        ctx.restoreGState()
        let g = 0.62 * b
        ctx.translateBy(x: -g / 2, y: -g / 2)
        ctx.scaleBy(x: g / 24, y: g / 24)
        ctx.addPath(PracticeArt.glyphs[el])
        if el == PracticeArt.windElement {
            ctx.setStrokeColor(PracticeArt.rgb(0xFFFFFF))
            ctx.setLineWidth(2.6)
            ctx.setLineCap(.round)
            ctx.strokePath()
        } else {
            ctx.setFillColor(PracticeArt.rgb(0xFFFFFF))
            ctx.fillPath()
        }
    }

    /// A card that counts more: its element's own light around it.
    static func drawRing(_ ctx: CGContext, el: Int, d: CGFloat) {
        let s = d / 96, r = 0.56 * d, w = max(2, 4 * s)
        outside(ctx, r: r, blur: 12 * s, rgb: PracticeArt.badgeA[el], alpha: 1)
        ctx.setStrokeColor(PracticeArt.rgb(PracticeArt.badgeA[el]))
        ctx.setLineWidth(w)
        ctx.strokeEllipse(in: circle(r - w / 2))
    }

    /// The pale ring that opens around a pressed card.
    private static func drawHalo(_ ctx: CGContext, d: CGFloat) {
        let s = d / 96, r = d / 2
        outside(ctx, r: r, spread: 4 * s, blur: 9 * s, rgb: 0xA6EEFF, alpha: 0.69)
        ctx.setStrokeColor(PracticeArt.rgb(0xE6FBFF))
        ctx.setLineWidth(2.5 * s)
        ctx.strokeEllipse(in: circle(r + 1.25 * s))
        ctx.addEllipse(in: circle(r))
        ctx.clip()
        PracticeArt.radial(ctx, PracticeGlow.gradient(radius: r, rgb: 0xA6EEFF, alpha: 0.63, edge: r, sigma: 5 * s, inward: true), centre: .zero, radius: r)
    }

    /// The key of a place, as the game writes a card's cost: bottom left of the disc.
    /// `origin` is the picture's top left from the card's centre.
    static func key(_ n: Int, d: CGFloat, scale: CGFloat) -> (image: CGImage?, size: CGSize, origin: CGPoint) {
        let s = d / 96, pad = 5 * s + 1
        let font = PracticeText.uiFont(max(13, 31 * s), bold: false)
        let line = PracticeText.line(String(n), font, PracticeArt.rgb(0xFFFFFF))
        let cap = CTFontGetCapHeight(font)
        let size = CGSize(width: (PracticeText.width(line) + 2 * pad).rounded(.up), height: (cap + 2 * pad + 1.2 * s).rounded(.up))
        let dark = PracticeArt.rgb(0x060B18)
        let image = PracticeArt.image(size: size, scale: scale) { ctx in
            func draw() { PracticeText.draw(line, ctx, x: pad, baseline: pad + cap, align: 0) }
            PracticeArt.glow(ctx, 3.5 * s, dark, dy: 1.2 * s, draw)
            for _ in 0..<2 { PracticeArt.glow(ctx, 2.2 * s, dark, draw) }
            draw()
        }
        return (image, size, CGPoint(x: -d / 2 - 2 * s - pad, y: -d / 2 + 66.8 * s - pad))
    }
}
