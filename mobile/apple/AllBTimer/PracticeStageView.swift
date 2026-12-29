import CoreText
import NanahoCoreC
import QuartzCore
#if os(iOS)
import UIKit
typealias PracticeCanvas = UIView
#else
import AppKit

/// All scene drawing, layer placement and hit testing use top-left points.
class PracticeCanvas: NSView {
    override var isFlipped: Bool { true }
}
#endif

/// Text for the scene's pictures (drawn on a change, never per frame). As on the web,
/// words are the rounded UI face of the app language; the player's own second, the CALL
/// and the calls so far are the number face (Inter Bold, tabular).
enum PracticeText {
    /// The app language the words are drawn for (set with the HUD's text).
    static var locale: AppLocale = .english

    /// The UI face at `size`, or the system face when its files are missing.
    static func uiFont(_ size: CGFloat, bold: Bool) -> Face {
        guard let font = UIFaces.ctFont(locale: locale, bold: bold, size: size) else {
            return .systemFont(ofSize: size, weight: bold ? .bold : .regular)
        }
        return font as Face
    }

    #if os(iOS)
    typealias Face = UIFont
    static func numberFont(_ size: CGFloat) -> Face {
        let base = FontLoader.uiKitTimerFont(size: size)
        let tabular = base.fontDescriptor.addingAttributes([
            .featureSettings: [[
                UIFontDescriptor.FeatureKey.type: kNumberSpacingType,
                UIFontDescriptor.FeatureKey.selector: kMonospacedNumbersSelector,
            ]],
        ])
        return UIFont(descriptor: tabular, size: size)
    }

    #else
    typealias Face = NSFont

    static func numberFont(_ size: CGFloat) -> Face {
        FontLoader.registerBundledFonts()
        guard let font = NSFont(name: "Inter-Bold", size: size) else {
            return .monospacedDigitSystemFont(ofSize: size, weight: .bold)
        }
        let descriptor = CTFontDescriptorCreateCopyWithFeature(
            CTFontCopyFontDescriptor(font), kNumberSpacingType as CFNumber, kMonospacedNumbersSelector as CFNumber
        )
        return CTFontCreateWithFontDescriptor(descriptor, size, nil)
    }

    #endif

    static func wordFont(_ size: CGFloat) -> Face { uiFont(size, bold: true) }

    /// The UI face, regular, its digits all one width.
    static func tabular(_ size: CGFloat) -> Face {
        let font = uiFont(size, bold: false) as CTFont
        let descriptor = CTFontDescriptorCreateCopyWithFeature(
            CTFontCopyFontDescriptor(font), kNumberSpacingType as CFNumber, kMonospacedNumbersSelector as CFNumber
        )
        return CTFontCreateWithFontDescriptor(descriptor, size, nil) as Face
    }

    private static func attributed(_ s: String, _ font: Face, _ color: CGColor, kern: CGFloat) -> NSAttributedString {
        #if os(iOS)
        var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor(cgColor: color)]
        #else
        var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor(cgColor: color) ?? .white]
        #endif
        if kern != 0 { attrs[.kern] = kern }
        return NSAttributedString(string: s, attributes: attrs)
    }

    static func line(_ s: String, _ font: Face, _ color: CGColor, kern: CGFloat = 0) -> CTLine {
        CTLineCreateWithAttributedString(attributed(s, font, color, kern: kern))
    }

    static func width(_ line: CTLine) -> CGFloat { CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) }

    /// Draws `line` with its baseline at `y` (y-down context); `align` 0 left, 1 centre, 2 right.
    static func draw(_ line: CTLine, _ ctx: CGContext, x: CGFloat, baseline y: CGFloat, align: Int = 1) {
        let w = width(line)
        ctx.saveGState()
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.textPosition = CGPoint(x: x - w * CGFloat(align) / 2, y: y)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    /// `text` in as few lines as `width` holds, all about equally long. A phrase joined by
    /// `Phrases` breaks only where nothing else fits.
    static func balanced(_ text: String, _ font: Face, _ color: CGColor, width: CGFloat) -> [CTLine] {
        let words = attributed(text, font, color, kern: 0)
        let setter = CTTypesetterCreateWithAttributedString(words)
        func cuts(_ width: CGFloat) -> [CFRange] {
            var out: [CFRange] = []
            var at = 0
            while at < words.length {
                let n = max(1, CTTypesetterSuggestLineBreak(setter, at, Double(width)))
                out.append(CFRange(location: at, length: n))
                at += n
            }
            return out
        }
        var best = cuts(max(1, width))
        let count = best.count
        if count > 1 {
            var lo = width / CGFloat(count), hi = width
            for _ in 0..<8 {
                let mid = (lo + hi) / 2
                let next = cuts(mid)
                if next.count <= count { (best, hi) = (next, mid) } else { lo = mid }
            }
        }
        return best.map { range in
            var range = range
            while range.length > 1, (words.string as NSString).character(at: range.location + range.length - 1) == 0x20 { range.length -= 1 }
            return CTTypesetterCreateLine(setter, range)
        }
    }

    static func two(_ v: Int) -> String {
        let a = abs(v) % 100
        return a < 10 ? "0\(a)" : "\(a)"
    }
}

/// A layer with its last-set values: a frame writes a property only when
/// it changed, so a still layer costs Core Animation nothing (every write
/// records the layer in the transaction, which allocates).
final class PracticeSprite {
    let layer: CALayer
    private var hidden: Bool
    private var opacity: Float = 1
    private var position = CGPoint.zero
    private var scale: CGFloat = 1
    private var strokeStart: CGFloat = 0
    private var bounds = CGSize.zero

    init(_ layer: CALayer = CALayer(), hidden: Bool = false) {
        self.layer = layer
        self.hidden = hidden
        layer.isHidden = hidden
        layer.actions = ["position": NSNull(), "bounds": NSNull(), "opacity": NSNull(), "transform": NSNull(),
                         "contents": NSNull(), "hidden": NSNull(), "strokeStart": NSNull(), "zPosition": NSNull()]
    }

    @inline(__always) func setHidden(_ v: Bool) {
        if v != hidden {
            hidden = v
            layer.isHidden = v
        }
    }

    @inline(__always) func setOpacity(_ v: Float) {
        if v != opacity {
            opacity = v
            layer.opacity = v
        }
    }

    @inline(__always) func setPosition(_ v: CGPoint) {
        if v != position {
            position = v
            layer.position = v
        }
    }

    @inline(__always) func setScale(_ v: CGFloat) {
        if v != scale {
            scale = v
            layer.transform = CATransform3DMakeScale(v, v, 1)
        }
    }

    @inline(__always) func setStrokeStart(_ v: CGFloat) {
        if v != strokeStart, let shape = layer as? CAShapeLayer {
            strokeStart = v
            shape.strokeStart = v
        }
    }

    @inline(__always) func setSize(_ v: CGSize) {
        if v != bounds {
            bounds = v
            layer.bounds = CGRect(origin: .zero, size: v)
        }
    }

    /// The layer was changed behind the cache (a layout pass): forget the values.
    func forget() {
        opacity = layer.opacity
        position = layer.position
        bounds = layer.bounds.size
        scale = layer.transform.m11
        hidden = layer.isHidden
    }
}

/// The five cards and what a press leaves (the word, the ring from the pressed card), as
/// Core Animation layers over pictures drawn once per card size (the word once per event):
/// a frame sets the positions, opacities, scales and the cooling's stroke that changed, and
/// never draws. `PracticeHandMotion` says where every card is.
final class PracticeRowLayers {
    private final class Card {
        let root = PracticeSprite(hidden: true)
        let body = PracticeSprite()
        let sigil = PracticeSprite()
        /// A card that counts more: its element's light, steady.
        let ring = PracticeSprite(hidden: true)
        let veil = PracticeSprite(CAShapeLayer(), hidden: true)
        let rim = PracticeSprite()
        let badge = PracticeSprite()
        /// The key of its place (Mac).
        let number = PracticeSprite(hidden: true)
        var elementKey = -1, sigilKey = -1, seatKey = -1

        init() {
            root.layer.allowsGroupOpacity = true
            for l in [ring, body, sigil, veil, rim, badge, number] { root.layer.addSublayer(l.layer) }
            if let shape = veil.layer as? CAShapeLayer {
                shape.fillColor = nil
                shape.strokeColor = PracticeArt.cooling
            }
        }
    }

    let root = CALayer()
    private let scene: PracticeScene
    var geo = PracticeLayout()
    private let cards = (0..<PracticeScene.handSize).map { _ in Card() }
    private let used = Card()
    private let halo = PracticeSprite(hidden: true)
    private let flash = PracticeSprite()
    private(set) var sprites: PracticeSprites?
    /// The keys' numbers, one per place.
    private var numbers: [CGImage?] = []
    /// The word (drawn at the event) and the burst: two rings and the Perfect glint.
    private let word = PracticeSprite(hidden: true)
    private let rings = [PracticeSprite(hidden: true), PracticeSprite(hidden: true)]
    private let glint = PracticeSprite(hidden: true)
    private var feedbackSerial = -1
    /// The word stands left of an open CALL.
    private var wordBeside = false
    /// Burst ring images per colour (fire, wind, water, grey) and stroke (hit 1, hit 2, miss).
    private var ringImages: [CGImage?] = []
    private var glintImage: CGImage?
    var screenScale: CGFloat = 2
    /// The HOME box is up: its own words stand alone.
    var quiet = false

    init(scene: PracticeScene) {
        self.scene = scene
        root.masksToBounds = true
        for l in [rings[0], rings[1], glint] { root.addSublayer(l.layer) }
        // The dealt card comes up behind the seated ones.
        for card in cards.reversed() { root.addSublayer(card.root.layer) }
        used.root.layer.insertSublayer(flash.layer, below: used.rim.layer)
        used.root.layer.insertSublayer(halo.layer, below: used.number.layer)
        root.addSublayer(used.root.layer)
        root.addSublayer(word.layer)
        root.actions = ["position": NSNull(), "bounds": NSNull()]
    }

    /// Pictures and layer sizes for the current card (a size change only).
    func layout() {
        let d = geo.d
        guard d > 0 else { return }
        if sprites?.diameter != d || sprites?.scale != screenScale {
            let s = PracticeSprites(diameter: d, scale: screenScale)
            sprites = s
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            fit(s, d)
            CATransaction.commit()
        }
        feedbackSerial = -1
    }

    private func fit(_ sprites: PracticeSprites, _ d: CGFloat) {
        let side = sprites.side
        let bounds = CGRect(x: 0, y: 0, width: side, height: side)
        let centre = CGPoint(x: side / 2, y: side / 2)
        func centred(_ s: CGFloat) -> CGRect { CGRect(x: (side - s) / 2, y: (side - s) / 2, width: s, height: s) }
        // Top-left coordinates on both hosts: increasing angles turn clockwise.
        // A half-radius path with a radius-wide stroke fills exactly the disc.
        let sweep = CGMutablePath()
        sweep.addArc(center: centre, radius: d / 4, startAngle: -.pi / 2, endAngle: 1.5 * .pi, clockwise: false)
        #if os(macOS)
        let keys = (1...PracticeScene.handSize).map { PracticeSprites.key($0, d: d, scale: screenScale) }
        numbers = keys.map(\.image)
        #endif
        for c in cards + [used] {
            c.root.layer.bounds = bounds
            c.root.forget()
            c.body.layer.frame = centred(sprites.bodySide)
            c.sigil.layer.frame = centred(sprites.sigilSide)
            c.ring.layer.frame = centred(sprites.ringSide)
            c.rim.layer.frame = centred(sprites.bodySide)
            c.rim.layer.contents = sprites.rim
            c.badge.layer.frame = centred(sprites.badgeSide)
            #if os(macOS)
            c.number.layer.frame = CGRect(origin: CGPoint(x: centre.x + keys[0].origin.x, y: centre.y + keys[0].origin.y), size: keys[0].size)
            c.number.layer.contentsGravity = .topLeft
            c.number.layer.contentsScale = screenScale
            #endif
            if let veil = c.veil.layer as? CAShapeLayer {
                veil.frame = bounds
                veil.contentsScale = screenScale
                veil.path = sweep
                veil.lineWidth = d / 2
            }
            c.elementKey = -1
            c.sigilKey = -1
            c.seatKey = -1
        }
        flash.layer.frame = centred(sprites.bodySide)
        flash.layer.contents = sprites.flash
        halo.layer.frame = centred(sprites.haloSide)
        halo.layer.contents = sprites.halo
        ringImages = Self.burstImages(d: d, scale: screenScale)
        glintImage = Self.glintImage(d: d, scale: screenScale)
        let ringSide = d + 2 * Self.glowPad
        for l in rings { l.setSize(CGSize(width: ringSide, height: ringSide)) }
        glint.setSize(CGSize(width: d, height: d))
        glint.layer.contents = glintImage
    }

    #if DEBUG
    var ringLayers: [CALayer] { (cards + [used]).map { $0.ring.layer } }
    var cardLayers: [CALayer] { cards.map { $0.root.layer } }
    #endif

    /// Places every layer for instant `e`. Call inside a transaction with actions disabled.
    func apply(_ e: Int64) {
        guard let sprites else { return }
        let frame = scene.hand.frame(at: Double(e))
        var i = 0
        while i < cards.count {
            if let v = frame.card(at: i) {
                let c = cards[i]
                show(c, kind: v.kind, ringed: v.ringed, seat: v.seat, sprites)
                c.root.setPosition(CGPoint(x: geo.cardCx(CGFloat(v.slot) + v.dx), y: geo.cardCy + v.dy * geo.pitch))
                c.root.setOpacity(scene.enter(e, step: i + 1))
                c.veil.setHidden(v.open >= 1)
                if v.open < 1 { c.veil.setStrokeStart(v.open) }
            } else {
                cards[i].root.setHidden(true)
            }
            i += 1
        }
        if let v = frame.used {
            show(used, kind: v.kind, ringed: v.ringed, seat: v.numbered ? v.slot : nil, sprites)
            used.root.setPosition(CGPoint(x: geo.cardCx(CGFloat(v.slot)), y: geo.cardCy))
            used.root.setScale(v.scale)
            used.root.setOpacity(v.alpha)
            flash.setOpacity(v.flash)
            halo.setHidden(v.haloScale == 0)
            if v.haloScale > 0 { halo.setScale(v.haloScale) }
        } else {
            used.root.setHidden(true)
        }
        applyFeedback(e)
    }

    private func show(_ c: Card, kind: Int, ringed: Bool, seat: Int?, _ sprites: PracticeSprites) {
        c.root.setHidden(false)
        let el = PracticeArt.elements[min(max(kind, 0), PracticeArt.elements.count - 1)]
        if el != c.elementKey {
            c.elementKey = el
            c.body.layer.contents = el < sprites.bodies.count ? sprites.bodies[el] : nil
            c.badge.layer.contents = el < sprites.badges.count ? sprites.badges[el] : nil
            c.ring.layer.contents = el < sprites.rings.count ? sprites.rings[el] : nil
        }
        let sigil = PracticeArt.sigil(of: kind)
        if sigil != c.sigilKey {
            c.sigilKey = sigil
            c.sigil.layer.contents = sprites.sigil(kind: kind)
        }
        c.ring.setHidden(!ringed)
        guard !numbers.isEmpty else { return }
        c.number.setHidden(seat == nil)
        if let seat, seat != c.seatKey, seat < numbers.count {
            c.seatKey = seat
            c.number.layer.contents = numbers[seat]
        }
    }

    // MARK: Feedback

    private func applyFeedback(_ e: Int64) {
        let f = scene.feedback
        let g = geo
        if f.serial != feedbackSerial && f.at != .min {
            // A new event (not a frame): render its word once, set the burst colour.
            feedbackSerial = f.serial
            // Beside an open CALL the word is small, left of it.
            wordBeside = scene.callAge(f.at) != nil
            let img = Self.wordImage(
                title: f.title, detail: f.detail, tone: f.tone,
                fontSize: wordBeside ? min(max(13, 0.037 * g.size.height), 26) : PracticeScene.wordFontSize(g.size),
                maxWidth: g.size.width * (wordBeside ? 0.32 : 0.86), scale: screenScale
            )
            word.layer.contents = img.image
            word.setSize(img.size)
            let colour = f.tone >= 3 || f.element < 0 ? 3 : min(f.element, 2)
            // (No burst for an expired call: the scene reports it at opacity 0.)
            let hit = f.tone < 3
            if !ringImages.isEmpty {
                rings[0].layer.contents = ringImages[colour * 3 + (hit ? 0 : 2)]
                rings[1].layer.contents = ringImages[colour * 3 + 1]
            }
            let at = CGPoint(x: g.cardCx(CGFloat(f.slot)), y: g.cardCy)
            for l in [rings[0], rings[1], glint] { l.setPosition(at) }
        }
        let w = scene.word(e)
        if w.alpha <= 0 || quiet {
            word.setHidden(true)
        } else {
            word.setHidden(false)
            word.setOpacity(w.alpha)
            word.setPosition(CGPoint(x: wordBeside ? (g.homeTouch.minX + g.call.minX) / 2 : g.call.midX, y: g.call.midY + CGFloat(w.dy)))
            word.setScale(CGFloat(w.scale))
        }
        var r = 0
        while r < 2 {
            let ring = scene.burstRing(r, e)
            let l = rings[r]
            if ring.alpha <= 0 {
                l.setHidden(true)
            } else {
                l.setHidden(false)
                l.setOpacity(ring.alpha)
                l.setScale(CGFloat(ring.scale))
            }
            r += 1
        }
        let gl = scene.glint(e)
        if gl.alpha <= 0 {
            glint.setHidden(true)
        } else {
            glint.setHidden(false)
            glint.setOpacity(gl.alpha)
            glint.setScale(CGFloat(gl.scale))
        }
    }

    // MARK: Feedback sprites (rendered per size, or once per event)

    /// Room for a 10 pt glow around a ring.
    static let glowPad: CGFloat = 12

    /// Burst ring colours: fire, wind, water (the card's `--edge`) and grey (miss, stray, resting).
    static let ringColours: [CGColor] = [
        PracticeArt.rgb(0xFF786D), PracticeArt.rgb(0x55F0B2), PracticeArt.rgb(0x62C8FF), PracticeArt.rgb(0xBECBE6),
    ]

    /// Three per colour: hit ring 1 (3 pt, glow), hit ring 2 (2 pt, glow), miss (2 pt, no glow).
    static func burstImages(d: CGFloat, scale: CGFloat) -> [CGImage?] {
        let side = d + 2 * glowPad
        var out: [CGImage?] = []
        for c in ringColours {
            for kind in 0..<3 {
                let w: CGFloat = kind == 0 ? 3 : 2
                out.append(PracticeArt.image(size: CGSize(width: side, height: side), scale: scale) { ctx in
                    if kind < 2 { PracticeArt.shadow(ctx, 10, c) }
                    ctx.setStrokeColor(c)
                    ctx.setLineWidth(w)
                    ctx.strokeEllipse(in: CGRect(x: glowPad + w / 2, y: glowPad + w / 2, width: d - w, height: d - w))
                })
            }
        }
        return out
    }

    private static let glintGradient = PracticeArt.gradient([
        (PracticeArt.rgb(0xFFFFFF), 0), (PracticeArt.rgb(0xFFFFFF), 0.3), (PracticeArt.packed(0xB0FF_FBE8), 0.55), (PracticeArt.packed(0x00FF_FBE8), 1),
    ])

    /// The Perfect-only glint: a white disc the size of the card.
    static func glintImage(d: CGFloat, scale: CGFloat) -> CGImage? {
        PracticeArt.image(size: CGSize(width: d, height: d), scale: scale) { ctx in
            PracticeArt.radial(ctx, glintGradient, centre: CGPoint(x: d / 2, y: d / 2), radius: d / 2)
        }
    }

    /// Word colours by tone (0 perfect ... 5 cards resting).
    static let toneColours: [CGColor] = [
        PracticeArt.rgb(0xFFD479), PracticeArt.rgb(0x9DB9FF), PracticeArt.rgb(0xC4B5FD),
        PracticeArt.rgb(0xBECBE6), PracticeArt.rgb(0xBECBE6), PracticeArt.rgb(0xBECBE6),
    ]

    /// Room for the plate's shadow (0 4 14).
    static let wordPad: CGFloat = 18

    /// The judgement in its tone over the offset (white), on a dark plate.
    static func wordImage(title: String, detail: String?, tone: Int, fontSize fs: CGFloat, maxWidth: CGFloat, scale: CGFloat) -> (image: CGImage?, size: CGSize) {
        let ds = max(13, 0.5 * fs)
        let colour = toneColours[min(max(tone, 0), 5)]
        let titleLine = PracticeText.line(title, PracticeText.wordFont(fs), colour)
        let detailLine = detail.map { PracticeText.line($0, PracticeText.wordFont(ds), PracticeArt.rgb(0xFFFFFF)) }
        let textW = max(PracticeText.width(titleLine), detailLine.map(PracticeText.width) ?? 0)
        let plateW = min(textW + 1.2 * fs, maxWidth)
        let titleH = fs * 1.1
        let detailH = detailLine == nil ? 0 : 2 + ds * 1.1
        let plateH = 0.22 * fs + titleH + detailH + 0.3 * fs
        let size = CGSize(width: ceil(plateW + 2 * wordPad), height: ceil(plateH + 2 * wordPad))
        let image = PracticeArt.image(size: size, scale: scale) { ctx in
            let plate = CGRect(x: wordPad, y: wordPad, width: plateW, height: plateH)
            let path = CGPath(roundedRect: plate, cornerWidth: 0.45 * fs, cornerHeight: 0.45 * fs, transform: nil)
            ctx.saveGState()
            PracticeArt.shadow(ctx, 14, PracticeArt.packed(0x4D09_1227), dy: 4)
            ctx.addPath(path)
            ctx.setFillColor(PracticeArt.packed(0xD90C_122B))
            ctx.fillPath()
            ctx.restoreGState()
            let cx = plate.midX
            // Baselines inside 1.1 line boxes (ascent about 0.8 of the size, centred).
            PracticeText.draw(titleLine, ctx, x: cx, baseline: plate.minY + 0.22 * fs + titleH / 2 + fs * 0.36)
            if let detailLine {
                PracticeText.draw(detailLine, ctx, x: cx, baseline: plate.minY + 0.22 * fs + titleH + 2 + ds * 1.1 / 2 + ds * 0.36)
            }
        }
        return (image, size)
    }

}

/// Words on a ground of their own size, over the scene: the start call's subtitle and the
/// drag hint. Drawn when they change, in the face of the language on screen then; lines of
/// about equal length, 1.35 high.
final class PracticeNote {
    struct Look: Equatable {
        var size: CGFloat
        var pad: CGSize
        var corner: CGFloat
        var ground: CGColor
    }

    let layer = CALayer()
    private(set) var text = ""
    private var shown: (text: String, look: Look, width: CGFloat, scale: CGFloat, locale: AppLocale)?
    private(set) var lines = 0

    init() {
        layer.opacity = 0
        layer.actions = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull(), "opacity": NSNull()]
    }

    var size: CGSize { layer.bounds.size }
    private(set) var visible = false

    /// Draws `text` at most `width` wide.
    func set(_ text: String, _ look: Look, width: CGFloat, scale: CGFloat) {
        let locale = PracticeText.locale
        if let s = shown, s.text == text, s.look == look, s.width == width, s.scale == scale, s.locale == locale { return }
        shown = (text, look, width, scale, locale)
        self.text = text
        let font = PracticeText.wordFont(look.size)
        let lines = PracticeText.balanced(text, font, PracticeArt.rgb(0xFFFFFF), width: width - 2 * look.pad.width)
        self.lines = lines.count
        let step = 1.35 * look.size
        let size = CGSize(width: ceil((lines.map(PracticeText.width).max() ?? 0) + 2 * look.pad.width),
                          height: ceil(step * CGFloat(lines.count) + 2 * look.pad.height))
        layer.contents = PracticeArt.image(size: size, scale: scale) { ctx in
            ctx.addPath(CGPath(roundedRect: CGRect(origin: .zero, size: size), cornerWidth: min(look.corner, size.height / 2),
                               cornerHeight: min(look.corner, size.height / 2), transform: nil))
            ctx.setFillColor(look.ground)
            ctx.fillPath()
            let up = CTFontGetAscent(font as CTFont), down = CTFontGetDescent(font as CTFont)
            for (i, line) in lines.enumerated() {
                let top = look.pad.height + step * CGFloat(i)
                PracticeText.draw(line, ctx, x: size.width / 2, baseline: top + (step + up - down) / 2)
            }
        }
        layer.bounds = CGRect(origin: .zero, size: size)
    }

    /// Whole pixels: `origin` is its top left.
    func place(_ origin: CGPoint, scale: CGFloat) {
        let x = (origin.x * scale).rounded() / scale, y = (origin.y * scale).rounded() / scale
        layer.position = CGPoint(x: x + size.width / 2, y: y + size.height / 2)
    }

    func fade(_ on: Bool, _ duration: Double) {
        visible = on
        let to: Float = on ? 1 : 0
        let from = layer.presentation()?.opacity ?? layer.opacity
        layer.removeAnimation(forKey: "fade")
        layer.opacity = to
        guard duration > 0, from != to else { return }
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = from
        a.duration = duration
        a.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(a, forKey: "fade")
    }
}

/// Battle distraction from the core plan (kind, start, duration, x %, y %,
/// size vmax, hue, amplitude permille): a pool of sprite layers, only
/// opacity, position and size change per frame. The plan already holds
/// the flash cap (at most 3 luminance peaks per second). Shake moves the
/// field layer only, never the HUD. Port of Android's `PracticeFxView`.
final class PracticeFxLayers {
    let root = CALayer()
    private let scene: PracticeScene
    private var pool: [PracticeSprite] = []
    /// Which sprite each pool layer shows (-1 none, 0 flash, 1-4 bloom hue).
    private var poolKeys = [Int](repeating: -1, count: 12)
    private var used = 0
    private var first = 0
    var plan: [NanahoDistractionEvent] = [] {
        didSet { first = 0 }
    }
    /// The round's effects level (3 = Real draws sharper flashes and bursts).
    var level = 0
    private var flash: CGImage?
    private var blooms: [CGImage] = []
    /// Real: a hard hot core on every flash and burst, and an edge vignette under white flashes.
    private var flashReal: CGImage?
    private var bloomsReal: [CGImage] = []
    private let vignette = PracticeSprite(hidden: true)
    static let realLevel = 3

    static let reducedFlashMs: Int32 = 600
    private static let maxLiveMs: Int64 = 1_400
    private static let shakeX: [CGFloat] = [-5, 4, -3, 0]
    private static let shakeY: [CGFloat] = [2, -3, 1, 0]
    private static let poolSize = 12

    init(scene: PracticeScene) {
        self.scene = scene
        var i = 0
        while i < Self.poolSize {
            let l = PracticeSprite(hidden: true)
            root.addSublayer(l.layer)
            pool.append(l)
            i += 1
        }
        root.actions = ["position": NSNull(), "bounds": NSNull()]
        flash = Self.sprite(PracticeArt.gradient([
            (PracticeArt.packed(0xFFFF_FFFF), 0), (PracticeArt.packed(0x99FF_F6FC), 0.45), (PracticeArt.packed(0x00FF_FFFF), 1),
        ]))
        blooms = PracticeArt.fxHue.compactMap { c in
            Self.sprite(PracticeArt.gradient([(PracticeArt.rgb(c.0, c.1), 0), (PracticeArt.rgb(c.0, 0), 1)]))
        }
        flashReal = Self.sprite(Self.hotCore(0xFFFFFF))
        bloomsReal = PracticeArt.fxHue.compactMap { c in Self.sprite(Self.hotCore(c.0)) }
        vignette.layer.contents = Self.vignetteImage()
        root.addSublayer(vignette.layer)
    }

    /// `radial-gradient(closest-side, white 0 12%, colour 26%, colour00 68%)`.
    private static func hotCore(_ c: UInt32) -> CGGradient {
        PracticeArt.gradient([
            (PracticeArt.rgb(0xFFFFFF), 0), (PracticeArt.rgb(0xFFFFFF), 0.12), (PracticeArt.rgb(c), 0.26), (PracticeArt.rgb(c, 0), 0.68),
        ])
    }

    /// The edge vignette, stretched over the field: an ellipse 75 % x 70 %
    /// at the centre, clear to 58 %, `#ffffffd9` at its edge and beyond.
    private static func vignetteImage() -> CGImage? {
        let px = 128
        guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: CGFloat(px) / 2, y: CGFloat(px) / 2)
        ctx.scaleBy(x: 0.75 * CGFloat(px), y: 0.7 * CGFloat(px))
        let g = PracticeArt.gradient([(PracticeArt.rgb(0xFFFFFF, 0), 0), (PracticeArt.rgb(0xFFFFFF, 0), 0.58), (PracticeArt.packed(0xD9FF_FFFF), 1)])
        PracticeArt.radial(ctx, g, centre: .zero, radius: 1)
        return ctx.makeImage()
    }

    private static func sprite(_ g: CGGradient) -> CGImage? {
        let px = 192
        guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        PracticeArt.radial(ctx, g, centre: CGPoint(x: px / 2, y: px / 2), radius: CGFloat(px) / 2)
        return ctx.makeImage()
    }

    private func dur(_ ev: NanahoDistractionEvent) -> Int32 {
        if !scene.reducedMotion { return ev.dur_ms }
        switch ev.kind {
        case 0: return Self.reducedFlashMs
        case 1: return ev.dur_ms * 8 / 5
        default: return 0
        }
    }

    private func advance(_ e: Int64) {
        while first < plan.count, Int64(plan[first].at_ms) + Self.maxLiveMs < e { first += 1 }
    }

    /// True while an event is live at `e` (the driver keeps frames coming then).
    func active(_ e: Int64) -> Bool {
        advance(e)
        var i = first
        while i < plan.count {
            let ev = plan[i]
            let start = Int64(ev.at_ms)
            if start > e { return false }
            if e < start + Int64(dur(ev)) && ev.kind != 2 { return true }
            i += 1
        }
        return false
    }

    /// Next event start after `e`, or `Int64.max`.
    func nextStart(_ e: Int64) -> Int64 {
        var i = first
        while i < plan.count {
            let start = Int64(plan[i].at_ms)
            if start > e { return start }
            i += 1
        }
        return .max
    }

    /// Field shake offset at `e` (points); zero when still and under reduced motion.
    func shake(_ e: Int64) -> CGPoint {
        if scene.reducedMotion { return .zero }
        var i = first
        while i < plan.count {
            let ev = plan[i]
            let start = Int64(ev.at_ms)
            if start > e { return .zero }
            if ev.kind == 2 && e < start + Int64(ev.dur_ms) {
                let t = CGFloat(e - start) / CGFloat(max(ev.dur_ms, 1))
                let k = min(max(Int(t * 4), 0), 3)
                return CGPoint(x: Self.shakeX[k], y: Self.shakeY[k])
            }
            i += 1
        }
        return .zero
    }

    /// The live events at `e` on the pool. Call inside a transaction with actions disabled.
    func apply(_ e: Int64, size: CGSize) {
        advance(e)
        let vmax = max(size.width, size.height) / 100
        let real = level == Self.realLevel && !scene.reducedMotion
        var edge: CGFloat = 0
        var n = 0
        var i = first
        while i < plan.count, n < pool.count {
            let ev = plan[i]
            i += 1
            let start = Int64(ev.at_ms)
            if start > e { break }
            let d = Int64(dur(ev))
            if d <= 0 || e >= start + d || ev.kind == 2 { continue }
            let t = CGFloat(e - start) / CGFloat(d)
            let cx = size.width * CGFloat(ev.x_pct) / 100
            let cy = size.height * CGFloat(ev.y_pct) / 100
            var alpha: CGFloat
            var radius: CGFloat
            let image: CGImage?
            if ev.kind == 0 {
                let amp = CGFloat(ev.amp_permille) / 1000
                let base = CGFloat(30 + ev.x_pct % 16) * vmax / 2
                if real {
                    // Instant attack, 30 % of the peak by 30 %, out by the end.
                    let peak = min(1, amp * 2.2)
                    alpha = peak * (t < 0.3 ? 1 - 0.7 * t / 0.3 : 0.3 * (1 - (t - 0.3) / 0.7))
                    radius = base * (t < 0.25 ? 0.8 + 0.2 * t / 0.25 : 1 + 0.12 * (t - 0.25) / 0.75)
                    edge = max(edge, alpha)
                } else if scene.reducedMotion {
                    alpha = (t < 0.5 ? t / 0.5 : (1 - t) / 0.5) * amp * 0.4
                    radius = base
                } else {
                    alpha = (t < 0.25 ? t / 0.25 : (1 - t) / 0.75) * min(1, amp * 2.2)
                    radius = base * (t < 0.25 ? 0.8 + 0.2 * t / 0.25 : 1 + 0.12 * (t - 0.25) / 0.75)
                }
                image = real ? flashReal : flash
            } else if real {
                // Peak 0.7 at 12 %, a quarter of it at 45 %, out by the end.
                let base = CGFloat(ev.size) * vmax / 2
                alpha = t < 0.12 ? 0.7 * t / 0.12 : (t < 0.45 ? 0.7 - 0.525 * (t - 0.12) / 0.33 : 0.175 * (1 - (t - 0.45) / 0.55))
                radius = base * (t < 0.35 ? 0.55 + 0.35 * t / 0.35 : 0.9 + 0.3 * (t - 0.35) / 0.65)
                let hue = Int(min(max(ev.hue, 0), 3))
                image = hue < bloomsReal.count ? bloomsReal[hue] : nil
            } else {
                let base = CGFloat(ev.size) * vmax / 2
                alpha = t < 0.35 ? t / 0.35 : (1 - t) / 0.65
                radius = base * (t < 0.35 ? 0.55 + 0.35 * t / 0.35 : 0.9 + 0.3 * (t - 0.35) / 0.65)
                let hue = Int(min(max(ev.hue, 0), 3))
                image = hue < blooms.count ? blooms[hue] : nil
            }
            alpha = min(max(alpha, 0), 1)
            let key = (ev.kind == 0 ? 0 : 1 + Int(min(max(ev.hue, 0), 3))) + (real ? 8 : 0)
            let l = pool[n]
            if poolKeys[n] != key {
                poolKeys[n] = key
                l.layer.contents = image
            }
            n += 1
            l.setSize(CGSize(width: 2 * radius, height: 2 * radius))
            l.setPosition(CGPoint(x: cx, y: cy))
            l.setOpacity(Float(alpha))
            l.setHidden(false)
        }
        var k = n
        while k < used {
            pool[k].setHidden(true)
            k += 1
        }
        used = n
        if edge > 0 {
            vignette.setSize(size)
            vignette.setPosition(CGPoint(x: size.width / 2, y: size.height / 2))
            vignette.setOpacity(Float(min(edge, 1)))
            vignette.setHidden(false)
        } else {
            vignette.setHidden(true)
        }
    }

    /// Hides every effect (a round ends).
    func clear() {
        vignette.setHidden(true)
        var k = 0
        while k < used {
            pool[k].setHidden(true)
            k += 1
        }
        used = 0
    }
}
