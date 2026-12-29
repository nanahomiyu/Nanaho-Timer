import CoreText
import QuartzCore

/// Strings the scene draws (resolved once per locale, never per frame).
struct PracticeHudText {
    var home = "HOME"
    var menu = "MENU"
    var call = "CALL"
    var inWindow = "in window"
    var leader = "Leader"
    var go = "Go"
    var time = "Time"
}

/// A picture on its own layer, drawn again only when what it shows (`key`), its place or
/// the screen's scale changes. The drawing code works in stage coordinates.
final class PracticeTile {
    let sprite = PracticeSprite()
    private var key = Int.min
    private var frame = CGRect.null
    private var scale: CGFloat = 0
    /// Where the picture's middle rests; motion is added to it.
    private(set) var centre = CGPoint.zero
    #if DEBUG
    private(set) var redraws = 0
    #endif

    /// `room`: how far shadows and strokes reach past `rect`.
    func show(_ key: Int, in rect: CGRect, room: CGFloat = 0, scale: CGFloat, draw: (CGContext) -> Void) {
        guard key != self.key || rect != frame || scale != self.scale else { return }
        self.key = key
        frame = rect
        self.scale = scale
        // Whole pixels, or the picture is resampled soft.
        func down(_ v: CGFloat) -> CGFloat { ((v * scale) + 0.001).rounded(.down) / scale }
        func up(_ v: CGFloat) -> CGFloat { ((v * scale) - 0.001).rounded(.up) / scale }
        let box = rect.insetBy(dx: -room, dy: -room)
        let x = down(box.minX), y = down(box.minY)
        let size = CGSize(width: up(box.maxX) - x, height: up(box.maxY) - y)
        sprite.layer.contents = PracticeArt.image(size: size, scale: scale) { ctx in
            ctx.translateBy(x: -x, y: -y)
            draw(ctx)
        }
        sprite.setSize(size)
        centre = CGPoint(x: x + size.width / 2, y: y + size.height / 2)
        sprite.setPosition(centre)
        #if DEBUG
        redraws += 1
        #endif
    }

    func invalidate() { key = .min }
}

/// The score bar: both sides hang on the seam, so one position moves the whole bar. The
/// sparks and the seam's glow move only while the bar does.
final class PracticeScoreBar {
    let root = CALayer()
    private let tube = CALayer()
    private let slide = PracticeSprite()
    private let left = CALayer(), right = CALayer()
    private let sparks = [PracticeSprite(), PracticeSprite()]
    private let glow = PracticeSprite()
    private let mark = PracticeSprite()
    private var rect = CGRect.null
    private var u: CGFloat = 0, scale: CGFloat = 0

    /// Beside the seam: x from it and size in canvas units, y as a share of the bar, opacity.
    private static let squares: [(x: CGFloat, y: CGFloat, size: CGFloat, alpha: CGFloat)] = [
        (-10, 0.55, 4, 0.6), (-27, 0.45, 5, 0.5), (-48, 0.75, 3.5, 0.35), (-70, 0.2, 3, 0.25),
        (7, 0.25, 3, 0.8), (21, 0.5, 5, 0.6), (43, 0.72, 4, 0.5), (66, 0.22, 3.5, 0.35),
    ]

    init() {
        for l in [root, tube, left, right] { l.actions = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull()] }
        tube.masksToBounds = true
        tube.backgroundColor = PracticeArt.rgb(0x000000)
        root.addSublayer(tube)
        tube.addSublayer(slide.layer)
        for l in [left, right, glow.layer, sparks[0].layer, sparks[1].layer] { slide.layer.addSublayer(l) }
        root.addSublayer(mark.layer)
        glow.setOpacity(0)
    }

    /// Battle effects are on: the sparks are there.
    var lively = true {
        didSet { sparks.forEach { $0.setHidden(!lively) } }
    }

    func layout(_ rect: CGRect, u: CGFloat, scale: CGFloat) {
        guard rect != self.rect || scale != self.scale else { return }
        self.rect = rect
        self.u = u
        self.scale = scale
        let w = rect.width, h = rect.height
        tube.frame = rect
        tube.cornerRadius = h / 2
        slide.setSize(CGSize(width: 2 * w, height: h))
        // The seam is the slide's own middle. Half a point over it, so no dark line shows through.
        left.frame = CGRect(x: 0, y: 0, width: w + 0.5, height: h)
        right.frame = CGRect(x: w, y: 0, width: w, height: h)
        func side(_ colours: [UInt32], _ stops: [CGFloat], width: CGFloat, _ light: [CGFloat]) -> CGImage? {
            PracticeArt.image(size: CGSize(width: width, height: h), scale: scale) { ctx in
                let along = PracticeArt.gradient(zip(colours, stops).map { (PracticeArt.rgb($0), min(max($1, 0), 1)) })
                ctx.drawLinearGradient(along, start: .zero, end: CGPoint(x: width, y: 0), options: [])
                let across = PracticeArt.gradient(zip(light, [0, 0.1, 0.32, 0.68, 0.9, 1]).map { (PracticeArt.rgb(0xFFFFFF, $0), $1) })
                ctx.drawLinearGradient(across, start: .zero, end: CGPoint(x: 0, y: h), options: [])
            }
        }
        left.contents = side(PracticeArt.ourBar, [0, 1 - 130 * u / w, 1 - 60 * u / w, 1], width: w + 0.5, [0.42, 0.2, 0, 0, 0.16, 0.34])
        right.contents = side(PracticeArt.theirBar, [0, 16 * u / w, 85 * u / w, 1], width: w, [0.3, 0.14, 0, 0, 0.12, 0.26])

        let glowSize = CGSize(width: 60 * u, height: h)
        glow.layer.contents = PracticeArt.image(size: glowSize, scale: scale) { ctx in
            let g = PracticeArt.gradient([(PracticeArt.rgb(0xFFFFFF, 0), 0), (PracticeArt.rgb(0xFFFFFF), 0.5), (PracticeArt.rgb(0xFFFFFF, 0), 1)])
            ctx.drawLinearGradient(g, start: .zero, end: CGPoint(x: glowSize.width, y: 0), options: [])
        }
        glow.setSize(glowSize)
        glow.setPosition(CGPoint(x: w, y: h / 2))
        for (i, sprite) in sparks.enumerated() {
            let size = CGSize(width: 80 * u, height: h)
            sprite.layer.contents = PracticeArt.image(size: size, scale: scale) { ctx in
                ctx.translateBy(x: i == 0 ? size.width : 0, y: 0)
                for s in Self.squares where (s.x < 0) == (i == 0) {
                    ctx.setFillColor((i == 0 ? PracticeArt.spark.left : PracticeArt.spark.right).copy(alpha: s.alpha)!)
                    ctx.fill(CGRect(x: s.x * u, y: s.y * h, width: s.size * u, height: s.size * u))
                }
            }
            sprite.setSize(size)
        }
        // 20 x 16 at 19 units wide, its top 8 units over the bar.
        let k = 0.95 * u, room = 8 * u
        let size = CGSize(width: 19 * u + 2 * room, height: 28 * k + 2 * room)
        mark.layer.contents = PracticeArt.image(size: size, scale: scale) { ctx in
            ctx.translateBy(x: room, y: room)
            func draw() {
                ctx.saveGState()
                ctx.scaleBy(x: k, y: k)
                ctx.setStrokeColor(PracticeArt.rgb(0xFFFFFF))
                ctx.setLineWidth(2.2)
                ctx.setFillColor(PracticeArt.rgb(0x24414B, 0.8))
                ctx.addPath(Self.arrow)
                ctx.drawPath(using: .fillStroke)
                ctx.move(to: CGPoint(x: 10, y: 14))
                ctx.addLine(to: CGPoint(x: 10, y: 26))
                ctx.strokePath()
                ctx.restoreGState()
            }
            PracticeArt.glow(ctx, 2 * max(u, 0.5), PracticeArt.rgb(0xFFFFFF, 0.55), draw)
            draw()
        }
        mark.setSize(size)
        markY = rect.minY - 8 * u - room + size.height / 2
    }

    private static let arrow = SVGPath.parse("M2 1.5h16L10 14Z")
    private var markY: CGFloat = 0

    func apply(share: CGFloat, glow light: Float, spark: (dx: Float, alpha: Float)) {
        guard !rect.isNull else { return }
        let at = rect.width * share
        slide.setPosition(CGPoint(x: at, y: rect.height / 2))
        mark.setPosition(CGPoint(x: rect.minX + at, y: markY))
        glow.setOpacity(light)
        let half = 40 * u, dx = CGFloat(spark.dx) * u, w = rect.width, y = rect.height / 2
        sparks[0].setPosition(CGPoint(x: w - half - dx, y: y))
        sparks[1].setPosition(CGPoint(x: w + half + dx, y: y))
        sparks[0].setOpacity(spark.alpha)
        sparks[1].setOpacity(spark.alpha)
    }

    #if DEBUG
    /// Where the seam stands, in stage points.
    var seamX: CGFloat { mark.layer.position.x }
    #endif
}

/// Everything of the battle screen but the cards, the court and the player's timer, as
/// small still pictures. A frame moves or fades layers; a picture is drawn again on a new
/// second, figure or event only.
final class PracticeHudLayers {
    let root = CALayer()
    /// What fades in under the countdown.
    private let entering = PracticeSprite()
    private let scene: PracticeScene
    var geo = PracticeLayout()
    var scale: CGFloat = 2
    var text = PracticeHudText() { didSet { invalidate() } }
    /// The round's effects by name, or empty when they are off.
    var level = "" { didSet { pill.invalidate() } }
    var lively: Bool {
        get { bar.lively }
        set { bar.lively = newValue }
    }
    var r0: Int64 = 900_000
    /// HOME under the pointer, and with the keyboard on it.
    var homeHover = false { didSet { drawHome() } }
    var homeFocus = false { didSet { drawHome() } }

    let bar = PracticeScoreBar()
    private let strip = PracticeTile(), auto = PracticeTile(), chat = PracticeTile()
    private let icons = (0..<4).map { _ in PracticeTile() }
    private let menu = PracticeTile(), home = PracticeTile()
    private let names = [PracticeTile(), PracticeTile()]
    private let scores = [PracticeTile(), PracticeTile()]
    private let clock = PracticeTile(), redClock = PracticeTile()
    let pill = PracticeTile(), log = PracticeTile(), ring = PracticeTile(), streak = PracticeTile()
    private let emblem = PracticeTile()
    private var redRuns = false
    /// Snapshots sample what Core Animation runs by itself.
    var frozen = false

    init(scene: PracticeScene) {
        self.scene = scene
        root.actions = ["position": NSNull(), "bounds": NSNull()]
        // Its parts do not overlap: each may fade by itself, without an offscreen pass.
        entering.layer.allowsGroupOpacity = false
        for t in [strip, auto] + icons + [chat] { root.addSublayer(t.sprite.layer) }
        root.addSublayer(entering.layer)
        for t in names + [menu, home, emblem, ring, streak, pill] { entering.layer.addSublayer(t.sprite.layer) }
        entering.layer.addSublayer(bar.root)
        for t in scores { entering.layer.addSublayer(t.sprite.layer) }
        for t in [clock, redClock, log] { root.addSublayer(t.sprite.layer) }
        redClock.sprite.setHidden(true)
    }

    private var tiles: [PracticeTile] {
        [strip, auto, chat, menu, home, clock, redClock, pill, log, ring, streak, emblem] + icons + names + scores
    }

    /// Draw everything again (a new language).
    func invalidate() { tiles.forEach { $0.invalidate() } }

    #if DEBUG
    var redraws: Int { tiles.reduce(0) { $0 + $1.redraws } }
    var clockIsRed: Bool { !redClock.sprite.layer.isHidden }
    #endif

    /// The soft edges' unit: never under half a point.
    private var us: CGFloat { max(geo.u, 0.5) }

    // MARK: What only stands there

    /// After a change of size, place, scale or language.
    func layout(size: CGSize) {
        guard geo.u > 0 else { return }
        let g = geo, u = g.u
        entering.setSize(size)
        entering.setPosition(CGPoint(x: size.width / 2, y: size.height / 2))
        strip.show(0, in: g.chatStrip, scale: scale) { Self.drawStrip($0, g.chatStrip, soft: 8 * u) }
        auto.show(0, in: g.auto, scale: scale) { ctx in
            PracticeArt.plate(ctx, g.auto, u: u)
            Self.caps(ctx, "AUTO", in: g.auto, size: g.text.auto)
        }
        for (tile, icon) in zip(icons, [(g.list, Self.list), (g.emote, Self.emote), (g.pencil, Self.pencil), (g.bubble, Self.bubble)]) {
            tile.show(0, in: icon.0, room: 6 * us, scale: scale) { self.drawIcon($0, icon.1, in: icon.0) }
        }
        menu.show(0, in: g.menu, scale: scale) { ctx in
            PracticeArt.plate(ctx, g.menu, u: u)
            Self.caps(ctx, self.text.menu, in: g.menu, size: g.text.menu)
        }
        drawHome()
        names[0].show(0, in: g.nameLeft, scale: scale) {
            self.drawName($0, PracticeLayout.legionLeft, in: g.nameLeft, square: PracticeArt.nameSquare.left)
        }
        names[1].show(0, in: g.nameRight, scale: scale) {
            self.drawName($0, PracticeLayout.legionRight, in: g.nameRight, square: PracticeArt.nameSquare.right)
        }
        emblem.show(0, in: g.emblem, room: 8 * u, scale: scale) { Self.drawEmblem($0, g.emblem, u: u) }
        bar.layout(g.scoreBar, u: u, scale: scale)
    }

    private func drawHome() {
        let g = geo
        guard g.u > 0 else { return }
        home.show((homeHover ? 1 : 0) + (homeFocus ? 2 : 0), in: g.home, room: 5, scale: scale) { ctx in
            PracticeArt.plate(ctx, g.home, u: g.u, ground: self.homeHover ? PracticeArt.plateHover : PracticeArt.plateGround)
            Self.caps(ctx, self.text.home, in: g.home, size: g.text.menu)
            guard self.homeFocus else { return }
            ctx.setStrokeColor(PracticeArt.focus)
            ctx.setLineWidth(2)
            let r = 2 * g.u + 3
            ctx.addPath(CGPath(roundedRect: g.home.insetBy(dx: -3, dy: -3), cornerWidth: r, cornerHeight: r, transform: nil))
            ctx.strokePath()
        }
    }

    // MARK: Frame

    /// The HUD at `e`: fades and the bar's motion, and any picture that says something new.
    func apply(_ e: Int64) {
        guard geo.u > 0 else { return }
        entering.setOpacity(scene.enter(e, step: 0))
        bar.apply(share: CGFloat(scene.share(e)), glow: scene.seamGlow(e), spark: scene.sparks(e))
        drawFigures(e)
        let rise = scene.chatRise(e)
        chat.sprite.setOpacity(rise)
        chat.sprite.setPosition(CGPoint(x: chat.centre.x, y: chat.centre.y + 10 * geo.u * CGFloat(1 - rise)))
    }

    private func drawFigures(_ e: Int64) {
        let g = geo, u = g.u
        let battle = Int(Practice.remainingMs(r0: r0, elapsedMs: e) / 1_000)
        let digits = battle % 60 + battle / 60 * 100
        clock.show(digits, in: g.battleClock, room: 9 * us, scale: scale) { self.drawClock($0, battle, red: false) }
        let red = battle < 180 && !scene.reducedMotion
        if red { redClock.show(digits, in: g.battleClock, room: 9 * us, scale: scale) { self.drawClock($0, battle, red: true) } }
        blinkClock(red, e)

        let finished = scene.finishedAt != .min && e >= scene.finishedAt
        let left = Int(PracticeScene.roundClockSeconds(sessionMs: scene.sessionMs, elapsed: e, finished: finished))
        pill.show(left, in: g.pill, scale: scale) { self.drawPill($0, left) }
        scores[0].show(scene.score, in: g.scoreLeft, room: 10 * us, scale: scale) { self.drawScore($0, self.scene.score, left: true) }
        scores[1].show(scene.par, in: g.scoreRight, room: 10 * us, scale: scale) { self.drawScore($0, self.scene.par, left: false) }
        ring.show(scene.hits << 20 + scene.closed, in: g.ring, room: 8 * u, scale: scale) { self.drawRing($0) }
        streak.show(scene.streak, in: g.streak, room: 6 * us, scale: scale) { self.drawStreak($0, self.scene.streak) }
        log.show(scene.chipGeneration, in: g.log, scale: scale) { self.drawLog($0) }
        chat.show(scene.callLabel, in: g.chatText, room: 6 * us, scale: scale) { self.drawChat($0) }
    }

    /// Under three minutes the red digits lie on the white ones and only fade, by themselves.
    private func blinkClock(_ on: Bool, _ e: Int64) {
        redClock.sprite.setHidden(!on)
        let layer = redClock.sprite.layer
        if frozen {
            layer.removeAnimation(forKey: "red")
            redRuns = false
            let t = Float(practiceFloorMod(e, 780)) / 780
            redClock.sprite.setOpacity(t < 0.1923 ? t / 0.1923 : (t < 0.282 ? 1 : max(0, (0.4744 - t) / 0.1924)))
            return
        }
        guard on != redRuns else { return }
        redRuns = on
        guard on else { return layer.removeAnimation(forKey: "red") }
        redClock.sprite.setOpacity(0)
        let a = CAKeyframeAnimation(keyPath: "opacity")
        a.values = [0, 1, 1, 0, 0]
        a.keyTimes = [0, 0.1923, 0.282, 0.4744, 1]
        a.duration = 0.78
        a.repeatCount = .infinity
        a.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 60, preferred: 30)
        layer.add(a, forKey: "red")
    }

    /// A round ends: nothing runs behind the pages.
    func stop() {
        redClock.sprite.layer.removeAnimation(forKey: "red")
        redRuns = false
    }

    // MARK: Drawing

    /// A baseline that puts capitals and digits of `font` in the middle of `rect`.
    private static func middle(_ rect: CGRect, _ font: PracticeText.Face) -> CGFloat {
        rect.midY + CTFontGetCapHeight(font as CTFont) / 2
    }

    /// The game's narrow capitals, out of the UI face.
    private static func caps(_ ctx: CGContext, _ text: String, in rect: CGRect, size: CGFloat) {
        let font = PracticeText.uiFont(size, bold: false)
        let line = PracticeText.line(text, font, PracticeArt.caps, kern: 0.03 * size)
        let squeeze: CGFloat = 0.72
        func draw() {
            ctx.saveGState()
            ctx.translateBy(x: rect.midX, y: 0)
            ctx.scaleBy(x: squeeze, y: 1)
            PracticeText.draw(line, ctx, x: 0.015 * size, baseline: middle(rect, font))
            ctx.restoreGState()
        }
        PracticeArt.glow(ctx, 0.22 * size, PracticeArt.capsGlow, draw)
        PracticeArt.glow(ctx, 0.05 * size, PracticeArt.caps, draw)
        draw()
    }

    private static let nameBack = SVGPath.parse("M7 7h11v11H7z")
    private static let nameLines = SVGPath.parse("M1 5V1h4M11 1h4v4M15 11v4h-4M5 15H1v-4")
    private static let nameFront = SVGPath.parse("M4.5 4.5h7v7h-7z")

    /// The Japanese face in every language: no other one has these letters.
    static func nameFont(_ size: CGFloat) -> PracticeText.Face {
        UIFaces.register(.jp, bold: false)
        return PracticeText.Face(name: UIFaces.postScriptName(.jp, bold: false), size: size) ?? PracticeText.uiFont(size, bold: false)
    }

    private func drawName(_ ctx: CGContext, _ name: String, in rect: CGRect, square: CGColor) {
        let t = geo.text
        PracticeArt.plate(ctx, rect, u: geo.u)
        let k = t.nameSquare / 16
        func mark() {
            ctx.saveGState()
            ctx.translateBy(x: rect.minX + t.namePad, y: rect.midY - t.nameSquare / 2)
            ctx.scaleBy(x: k, y: k)
            ctx.addPath(Self.nameBack)
            ctx.setFillColor(square.copy(alpha: 0.3)!)
            ctx.fillPath()
            ctx.addPath(Self.nameLines)
            ctx.setStrokeColor(square)
            ctx.setLineWidth(1.6)
            ctx.strokePath()
            ctx.addPath(Self.nameFront)
            ctx.setFillColor(square)
            ctx.fillPath()
            ctx.restoreGState()
        }
        PracticeArt.glow(ctx, 2 * us, square.copy(alpha: 0.56)!, mark)
        mark()
        let font = Self.nameFont(t.name)
        let line = PracticeText.line(name, font, PracticeArt.rgb(0xFFFFFF))
        PracticeText.draw(line, ctx, x: rect.minX + t.namePad + t.nameSquare + t.nameGap, baseline: Self.middle(rect, font), align: 0)
    }

    private static let list = (CGRect(x: 1, y: 3, width: 28, height: 18), SVGPath.parse(
        "M1 3h28v14l-4 4H1zm4 4v1.6h2V7zm4 0v1.6h16V7zm-4 4v1.6h2V11zm4 0v1.6h16V11zm-4 4v1.6h2V15zm4 0v1.6h14V15z"
    ))
    private static let emote = (CGRect(x: 1, y: 1, width: 22, height: 22), SVGPath.parse(
        "M1 12a11 11 0 1 0 22 0 11 11 0 1 0-22 0m6-3a2 2 0 1 0 4 0 2 2 0 1 0-4 0m6 0a2 2 0 1 0 4 0 2 2 0 1 0-4 0M5.6 14a6.7 6.7 0 0 0 12.8 0Z"
    ))
    private static let pencil = (CGRect(x: 2, y: 0, width: 20.5, height: 23), SVGPath.parse(
        "m2 20 1.4-6.2L14 3.2l5 5L8.4 18.8zm13-18 1-1q1-1 2 0l3 3q1 1 0 2l-1 1zM7 21.6h14V23H7z"
    ))
    private static let bubble = (CGRect(x: 1, y: 1, width: 26, height: 22), SVGPath.parse(
        "M3 1h22q2 0 2 2v14q0 2-2 2v4l-5-4H3q-2 0-2-2V3q0-2 2-2zm3 9a1.6 1.6 0 1 0 3.2 0 1.6 1.6 0 1 0-3.2 0m6.4 0a1.6 1.6 0 1 0 3.2 0 1.6 1.6 0 1 0-3.2 0m6.4 0a1.6 1.6 0 1 0 3.2 0 1.6 1.6 0 1 0-3.2 0"
    ))

    private func drawIcon(_ ctx: CGContext, _ icon: (box: CGRect, path: CGPath), in rect: CGRect) {
        func draw() {
            ctx.saveGState()
            ctx.translateBy(x: rect.minX, y: rect.minY)
            ctx.scaleBy(x: rect.width / icon.box.width, y: rect.height / icon.box.height)
            ctx.translateBy(x: -icon.box.minX, y: -icon.box.minY)
            ctx.addPath(icon.path)
            ctx.setFillColor(PracticeArt.rgb(0xFFFFFF))
            ctx.fillPath(using: .evenOdd)
            ctx.restoreGState()
        }
        PracticeArt.glow(ctx, 2.5 * us, PracticeArt.rgb(0xFFFFFF, 0.35), draw)
        PracticeArt.glow(ctx, 1.2 * us, PracticeArt.rgb(0x040816, 0.55), dy: 0.8 * us, draw)
        draw()
    }

    /// Darker behind the chat line, with soft edges on all four sides.
    private static func drawStrip(_ ctx: CGContext, _ rect: CGRect, soft: CGFloat) {
        guard rect.width > 0, rect.height > 0 else { return }
        func fade(_ length: CGFloat) -> CGGradient {
            let s = min(0.5, soft / length)
            return PracticeArt.gradient([(PracticeArt.rgb(0, 0), 0), (PracticeArt.rgb(0), s), (PracticeArt.rgb(0), 1 - s), (PracticeArt.rgb(0, 0), 1)])
        }
        ctx.drawLinearGradient(PracticeArt.gradient([(PracticeArt.rgb(0, 0.2), 0), (PracticeArt.rgb(0, 0.2), 1)]),
                               start: rect.origin, end: CGPoint(x: rect.maxX, y: rect.minY), options: [])
        ctx.setBlendMode(.destinationIn)
        ctx.drawLinearGradient(fade(rect.width), start: rect.origin, end: CGPoint(x: rect.maxX, y: rect.minY), options: [])
        ctx.drawLinearGradient(fade(rect.height), start: rect.origin, end: CGPoint(x: rect.minX, y: rect.maxY), options: [])
    }

    private static let emblemTicks = SVGPath.parse("M12.4 12.4l3.2 3.2M72.6 12.4l-3.2 3.2M12.4 72.6l3.2-3.2M72.6 72.6l-3.2-3.2")
    private static let emblemPetals = SVGPath.parse("M24 3l6 12-6 15-6-15zM9 33l5-9-10-9 11 3 6 15zm30 0-5-9 10-9-11 3-6 15z")
    private static let emblemLines = SVGPath.parse("M24 3v27M18 15l6-2 6 2M4 15l17 18M44 15 27 33M14 37l10 7 10-7")

    private static func drawEmblem(_ ctx: CGContext, _ rect: CGRect, u: CGFloat) {
        disc(ctx, rect, PracticeArt.rgb(0x283148, 0.86), halo: 4 * u, PracticeArt.rgb(0x060922, 0.5))
        ctx.setStrokeColor(PracticeArt.rgb(0xB4CDEB, 0.28))
        ctx.setLineWidth(u)
        ctx.strokeEllipse(in: rect.insetBy(dx: 4.5 * u, dy: 4.5 * u))
        ctx.setStrokeColor(PracticeArt.rgb(0x171F30))
        ctx.setLineWidth(4 * u)
        ctx.strokeEllipse(in: rect.insetBy(dx: 2 * u, dy: 2 * u))
        ctx.translateBy(x: rect.minX, y: rect.minY)
        ctx.saveGState()
        ctx.scaleBy(x: rect.width / 85, y: rect.height / 85)
        ctx.addPath(emblemTicks)
        ctx.setStrokeColor(PracticeArt.rgb(0x8FA3C4))
        ctx.setLineWidth(1.6)
        ctx.strokePath()
        ctx.restoreGState()
        ctx.translateBy(x: 0.19 * rect.width, y: 0.19 * rect.height)
        ctx.scaleBy(x: 0.62 * rect.width / 48, y: 0.62 * rect.height / 48)
        ctx.setFillColor(PracticeArt.rgb(0xD9EBFF, 0x14 / 255))
        ctx.setStrokeColor(PracticeArt.rgb(0xDBE6F5))
        ctx.setLineWidth(1.4)
        ctx.addPath(emblemPetals)
        ctx.drawPath(using: .fillStroke)
        ctx.addPath(emblemLines)
        ctx.drawPath(using: .fillStroke)
    }

    /// A clear disc whose shadow lies outside it only.
    private static func disc(_ ctx: CGContext, _ rect: CGRect, _ ground: CGColor, halo: CGFloat, _ shade: CGColor) {
        ctx.saveGState()
        ctx.addRect(rect.insetBy(dx: -4 * halo, dy: -4 * halo))
        ctx.addEllipse(in: rect)
        ctx.clip(using: .evenOdd)
        PracticeArt.glow(ctx, halo, shade) {
            ctx.addEllipse(in: rect)
            ctx.setFillColor(PracticeArt.rgb(0))
            ctx.fillPath()
        }
        ctx.restoreGState()
        ctx.setFillColor(ground)
        ctx.fillEllipse(in: rect)
    }

    /// White or grey figures on the court: a near and a far shade behind them.
    private func shaded(_ ctx: CGContext, _ draw: () -> Void) {
        PracticeArt.glow(ctx, 6 * us, PracticeArt.shade.far, draw)
        PracticeArt.glow(ctx, 3 * us, PracticeArt.shade.near, dy: us, draw)
        draw()
    }

    private func drawClock(_ ctx: CGContext, _ seconds: Int, red: Bool) {
        let g = geo, size = g.text.battleClock
        let font = PracticeText.tabular(size)
        let line = PracticeText.line(PracticeText.two(seconds / 60) + ":" + PracticeText.two(seconds % 60), font,
                                     red ? PracticeArt.clockRed : PracticeArt.rgb(0xFFFFFF), kern: 0.1 * size)
        // The kern after the last digit counts as width: the figures stand in the middle.
        func draw() { PracticeText.draw(line, ctx, x: g.battleClock.midX + 0.05 * size, baseline: Self.middle(g.battleClock, font)) }
        if red { draw() } else { shaded(ctx, draw) }
    }

    private static let grouped: NumberFormatter = {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US")
        f.numberStyle = .decimal
        return f
    }()

    private func drawScore(_ ctx: CGContext, _ points: Int, left: Bool) {
        let g = geo, rect = left ? g.scoreLeft : g.scoreRight
        let font = PracticeText.uiFont(g.text.score, bold: false)
        let line = PracticeText.line(Self.grouped.string(from: points as NSNumber) ?? String(points), font, PracticeArt.rgb(0xFFFFFF))
        // 12 degrees, about the middle of the row.
        let lean = tan(12 * CGFloat.pi / 180)
        func draw() {
            ctx.saveGState()
            ctx.concatenate(CGAffineTransform(a: 1, b: 0, c: -lean, d: 1, tx: lean * rect.midY, ty: 0))
            PracticeText.draw(line, ctx, x: left ? rect.minX + 2 * g.u : rect.maxX - 4 * g.u, baseline: Self.middle(rect, font), align: left ? 0 : 2)
            ctx.restoreGState()
        }
        let light = left ? PracticeArt.scoreGlow.left : PracticeArt.scoreGlow.right
        for blur in [5, 2.6, 1.6, 1.2] { PracticeArt.glow(ctx, blur * us, light, draw) }
        draw()
    }

    private func drawPill(_ ctx: CGContext, _ left: Int) {
        let rect = geo.pill, r = rect.height / 2
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil))
        ctx.setFillColor(PracticeArt.pill)
        ctx.fillPath()
        PracticeArt.inline(ctx, rect, corner: r, color: PracticeArt.pillLine)
        let big = geo.text.pillTime, small = geo.text.pillLevel
        let time = PracticeText.line("\(left / 60):" + PracticeText.two(left % 60), PracticeText.numberFont(big), PracticeArt.rgb(0xFFFFFF), kern: 0.02 * big)
        let baseline = Self.middle(rect, PracticeText.numberFont(big))
        guard !level.isEmpty else { return PracticeText.draw(time, ctx, x: rect.midX, baseline: baseline) }
        let font = PracticeText.uiFont(small, bold: false)
        let name = PracticeText.line(level, font, PracticeArt.level)
        let gap = 0.55 * small
        let x = rect.midX - (PracticeText.width(name) + gap + PracticeText.width(time)) / 2
        PracticeText.draw(name, ctx, x: x, baseline: Self.middle(rect, font), align: 0)
        PracticeText.draw(time, ctx, x: x + PracticeText.width(name) + gap, baseline: baseline, align: 0)
    }

    /// The last three calls, the newest leftmost.
    private func drawLog(_ ctx: CGContext) {
        let g = geo, size = max(11, 14 * g.u), font = PracticeText.numberFont(size)
        var right = g.log.maxX
        let mark = 1.1 * size, space = 0.28 * size, pad = 0.5 * size
        for i in stride(from: scene.chipCount - 1, through: 0, by: -1) {
            let tone = PracticeArt.tone[min(max(scene.chipMarks[i], 0), 3)]
            let line = PracticeText.line(PracticeText.two(scene.chipLabels[i]), font, tone)
            let w = PracticeText.width(line) + space + mark + 2 * pad
            let rect = CGRect(x: right - w, y: g.log.minY, width: w, height: min(g.log.height, 1.75 * size))
            guard rect.minX >= g.log.minX else { return }
            PracticeArt.plate(ctx, rect, u: g.u)
            PracticeText.draw(line, ctx, x: rect.minX + pad, baseline: Self.middle(rect, font), align: 0)
            Self.mark(ctx, scene.chipMarks[i], left: rect.maxX - pad - mark, cy: rect.midY, size: mark, tone: tone)
            right = rect.minX - 4
        }
    }

    private static func mark(_ ctx: CGContext, _ mark: Int, left: CGFloat, cy: CGFloat, size: CGFloat, tone: CGColor) {
        ctx.saveGState()
        ctx.translateBy(x: left, y: cy - size / 2)
        ctx.scaleBy(x: size / 24, y: size / 24)
        ctx.addPath(mark <= 1 ? PracticeArt.markCheck : (mark == 2 ? PracticeArt.markClose : PracticeArt.markCross))
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setStrokeColor(tone)
        ctx.setLineWidth(3)
        ctx.strokePath()
        ctx.restoreGState()
    }

    /// Hits of the calls so far, the arc from noon counterclockwise.
    private func drawRing(_ ctx: CGContext) {
        let g = geo, rect = g.ring, k = rect.width / 92, c = CGPoint(x: rect.midX, y: rect.midY)
        Self.disc(ctx, rect, PracticeArt.rgb(0x2C354A, 0.84), halo: 5 * g.u, PracticeArt.rgb(0x060922, 0.45))
        ctx.setLineWidth(10 * k)
        ctx.setStrokeColor(PracticeArt.rgb(0x8CA5BE, 0.2))
        ctx.strokeEllipse(in: rect.insetBy(dx: 5 * k, dy: 5 * k))
        if scene.gaugeFill > 0 {
            ctx.setLineWidth(4.8 * k)
            ctx.setStrokeColor(PracticeArt.ringArc)
            ctx.addArc(center: c, radius: 43.2 * k, startAngle: -.pi / 2, endAngle: -.pi / 2 - 2 * .pi * CGFloat(scene.gaugeFill), clockwise: true)
            ctx.strokePath()
        }
        let size = g.text.ringCount * (scene.closed >= 10 ? 0.8 : 1)
        let font = PracticeText.uiFont(size, bold: false)
        let count = PracticeText.line("\(scene.hits)/\(scene.closed)", font, PracticeArt.rgb(0xFFFFFF))
        guard g.showsRingLabel else { return PracticeText.draw(count, ctx, x: c.x, baseline: Self.middle(rect, font)) }
        // Two lines of 1.2 with 4 units between them, as one block in the middle.
        let small = g.text.ringLabel, labelFont = PracticeText.uiFont(small, bold: false)
        let top = c.y - (1.2 * size + 4 * g.u + 1.2 * small) / 2
        PracticeText.draw(count, ctx, x: c.x, baseline: Self.middle(CGRect(x: 0, y: top, width: 0, height: 1.2 * size), font))
        PracticeText.draw(PracticeText.line(text.inWindow, labelFont, PracticeArt.rgb(0xFFFFFF)), ctx, x: c.x,
                          baseline: Self.middle(CGRect(x: 0, y: top + 1.2 * size + 4 * g.u, width: 0, height: 1.2 * small), labelFont))
    }

    private static let haze = PracticeArt.gradient([
        (PracticeArt.rgb(0x0A1026, 0.46), 0), (PracticeArt.rgb(0x0A1026, 0.46), 0.2), (PracticeArt.rgb(0x0A1026, 0.34), 0.48), (PracticeArt.rgb(0x0A1026, 0), 0.71),
    ])
    private static let swap = [
        SVGPath.parse("M3 15a13 13 0 0 1 23-7l1 2m2 7A13 13 0 0 1 6 24l-1-2"), SVGPath.parse("m21 9 6 1 1-6M4 28l1-6 6 1"),
    ]

    /// Hits in a row: five segments from noon, full after five, then over again.
    private func drawStreak(_ ctx: CGContext, _ n: Int) {
        let g = geo, rect = g.streak, c = CGPoint(x: rect.midX, y: rect.midY), k = rect.width / 48
        ctx.saveGState()
        ctx.addEllipse(in: rect)
        ctx.clip()
        PracticeArt.radial(ctx, Self.haze, centre: c, radius: rect.width * 0.5.squareRoot())
        ctx.restoreGState()
        let white = PracticeArt.rgb(0xFFFFFF)
        func arc(_ i: Int) {
            let from = -CGFloat.pi / 2 + 2 * .pi * CGFloat(i) / 5
            ctx.move(to: CGPoint(x: c.x + 21.5 * k * cos(from), y: c.y + 21.5 * k * sin(from)))
            ctx.addArc(center: c, radius: 21.5 * k, startAngle: from, endAngle: from + 2 * .pi * 0.16, clockwise: false)
        }
        (0..<5).forEach(arc)
        ctx.setStrokeColor(PracticeArt.rgb(0xFFFFFF, 128.0 / 255))
        ctx.setLineWidth(1.4 * k)
        ctx.strokePath()
        ctx.setStrokeColor(white)
        ctx.setLineWidth(2.6 * k)
        if n > 0 {
            (0..<PracticeScene.streakLit(n)).forEach(arc)
            ctx.strokePath()
            let text = "\u{00D7}\(n)"
            // Three figures still stand inside the ring.
            let size = min(g.text.streak, 1.35 * rect.width / CGFloat(text.count))
            let font = PracticeText.uiFont(size, bold: false)
            let line = PracticeText.line(text, font, white)
            func draw() { PracticeText.draw(line, ctx, x: c.x, baseline: Self.middle(rect, font)) }
            PracticeArt.glow(ctx, 4 * us, PracticeArt.rgb(0x060B1E, 0.5), draw)
            PracticeArt.glow(ctx, 1.5 * us, PracticeArt.rgb(0x060B1E, 0.8), draw)
            draw()
        } else {
            let s = rect.width / 64
            ctx.translateBy(x: c.x - 16 * s, y: c.y - 16 * s)
            ctx.scaleBy(x: s, y: s)
            ctx.setLineWidth(3)
            Self.swap.forEach(ctx.addPath)
            ctx.strokePath()
        }
    }

    /// The leader's line: the lasting record of the call, after its panel is gone.
    private func drawChat(_ ctx: CGContext) {
        guard scene.callLabel >= 0 else { return }
        let rect = geo.chatText, size = geo.text.chat, font = PracticeText.uiFont(size, bold: false)
        shaded(ctx) {
            var x = rect.minX
            for (word, color) in [(text.leader, PracticeArt.chatName), (":", PracticeArt.chatName), (PracticeText.two(scene.callLabel), PracticeArt.chatText)] {
                let line = PracticeText.line(word, font, color)
                PracticeText.draw(line, ctx, x: x, baseline: Self.middle(rect, font), align: 0)
                x += PracticeText.width(line) + 0.6 * size
            }
        }
    }
}
