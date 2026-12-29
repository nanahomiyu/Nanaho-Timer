#if os(iOS)
import UIKit
#else
import AppKit
#endif

#if os(iOS)

/// The practice timer card: the PiP card itself (``PiPCardGlyphs``, the
/// same ink-boxed drawing as the floating window, in the user's PiP face,
/// look, offset size and layout), laid out at the PiP buffer size in points
/// and scaled to the box. Digit and cue changes invalidate it independently.
final class PracticeTimerCardView: UIView {
    private let glyphs = PiPCardGlyphs()
    private(set) var text = "15:00:00"
    private(set) var offsets: [String] = {
        var a: [String] = []
        a.reserveCapacity(NanahoCore.frameOffsetCapacity)
        return a
    }()
    var look: LiveLook = .builtIn(.pip)
    var renderSize = PiPTimerController.defaultPhonePipSize
    var offsetScale = PiPTimerController.defaultOffsetScale
    var offsetLayout: PiPOffsetLayout = .defaultValue
    var tags: [String]?
    private(set) var cue: CueDriver?
    private var link: CueDisplayLinkPump?
    private var reserve = PiPCardLayout.CueReserve.none
    private var geometry: CueGeometry?
    var fittedSize: CGSize { CGSize(width: renderSize.width, height: renderSize.height + reserve.growH) }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        contentMode = .redraw
        layer.masksToBounds = true
        layer.cornerCurve = .continuous
        isUserInteractionEnabled = false
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// The readout's shape is constant within a round. Measure once after
    /// its first digit frame, then on scale or Reduce Motion changes.
    func configureCues(
        _ rhythm: [Int32],
        clock: PracticeClock,
        snapshotClock: CueDriver.SnapshotClock? = nil,
        relayout: @escaping () -> Void,
    ) {
        reserve = .none
        geometry = nil
        setNeedsDisplay()
        guard CueSurfaceInput.on(rhythm) else { return }
        let pump = CueDisplayLinkPump()
        let driver = CueDriver(snapshotClock: snapshotClock, pump: pump)
        link = pump
        cue = driver
        driver.followSharedInputs(sync: false)
        driver.setConfig(rhythm)
        driver.setBattleStart(nil, practice: clock)
        driver.onFrame = { [weak self] in self?.setNeedsDisplay() }
        driver.onDrawnChanged = { [weak self] in
            self?.fitCues()
            relayout()
        }
        fitCues()
    }

    private var cueScale: CGFloat = 1
    private var cardScale: CGFloat {
        bounds.width > 0 ? contentScaleFactor * bounds.width / max(fittedSize.width, 1) : contentScaleFactor
    }

    private func fitCues() {
        guard let cue else { return }
        let fit = PiPTimerController.cardFit(
            renderSize: renderSize, colons: PiPTimerController.colonCount(text), offsetCount: offsets.count,
            offsetScale: offsetScale, offsetLayout: offsetLayout, fontId: look.font,
            config: cue.config, layoutAids: cue.layoutAids
        )
        reserve = fit.reserve
        cueScale = cardScale
        geometry = PiPTimerController.cueGeometry(
            cardSize: fit.size, text: text, offsets: offsets, offsetScale: offsetScale, offsetLayout: offsetLayout,
            look: look, config: cue.config, drawn: cue.drawn, layoutAids: cue.layoutAids, cueReserve: reserve, displayScale: cueScale
        )
        setNeedsDisplay()
    }

    func stopCues() {
        cue?.setLive(false)
        link?.invalidate()
        link = nil
        cue = nil
    }

    /// Takes a frame's readout; true when it changed (and a redraw is queued).
    @discardableResult
    func show(text: String, offsets: [String]) -> Bool {
        var same = text == self.text && offsets.count == self.offsets.count
        if same {
            var i = 0
            while i < offsets.count {
                if offsets[i] != self.offsets[i] {
                    same = false
                    break
                }
                i += 1
            }
        }
        if same { return false }
        self.text = text
        self.offsets.removeAll(keepingCapacity: true)
        var i = 0
        while i < offsets.count {
            self.offsets.append(offsets[i])
            i += 1
        }
        setNeedsDisplay()
        return true
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = PiPCardLayout.previewCornerRadius(for: bounds.size)
        if geometry != nil, cueScale != cardScale { fitCues() }
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        drawContent(ctx, size: bounds.size)
    }

    /// The card in a y-down context of `size` points (the PiP draw is y-up).
    func drawContent(_ ctx: CGContext, size: CGSize) {
        guard renderSize.width > 0 else { return }
        let card = fittedSize
        let k = size.width / card.width
        ctx.saveGState()
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: k, y: -k)
        glyphs.draw(
            text: text, offsets: offsets, context: ctx, cardSize: card,
            offsetScale: offsetScale, offsetLayout: offsetLayout, look: look, cueReserve: reserve, tags: tags,
        )
        if let cue, cue.shown, let geometry {
            PiPTimerController.drawCues(ctx, cardHeight: card.height, geometry: geometry, state: cue.state, text: text)
        }
        ctx.restoreGState()
    }
}
#endif

/// The fast/slow bar over the hand: 250 ms to each side, the time window shaded, a mark per
/// timed press (the newest with a small diamond) that Core Animation fades out by itself.
final class PracticeHitBar {
    let root = CALayer()
    private let ground = PracticeTile()
    private struct Mark {
        let sprite = PracticeSprite(hidden: true)
        var at = Int64.min
    }
    private var marks = (0..<PracticeHitBar.count).map { _ in Mark() }
    private let last = PracticeSprite(hidden: true)
    private var next = 0
    private var rect = CGRect.zero
    private var track = CGRect.zero
    private var scale: CGFloat = 2
    var windowMs: Int64 = 100 { didSet { ground.invalidate() } }

    static let count = 16
    static let rangeMs: CGFloat = 250
    static let fadeMs: Int64 = 6_000
    /// Still this long, then even to nothing.
    static let hold = 0.35

    init() {
        root.actions = ["position": NSNull(), "bounds": NSNull()]
        root.addSublayer(ground.sprite.layer)
        for m in marks { root.addSublayer(m.sprite.layer) }
        root.addSublayer(last.layer)
    }

    /// The bar at `rect`, stage points. `early` and `late` in the app's language.
    func layout(_ rect: CGRect, font size: CGFloat, early: String, late: String, scale: CGFloat) {
        guard rect.width > 0 else { return }
        if rect != self.rect { clear() }
        self.rect = rect
        self.scale = scale
        let font = PracticeText.wordFont(size)
        let left = PracticeText.line(early, font, PracticeArt.early), right = PracticeText.line(late, font, PracticeArt.late)
        // As wide on both sides, so the middle of the bar is the middle of the screen.
        let word = max(PracticeText.width(left), PracticeText.width(right))
        let from = rect.minX + size + word + 0.8 * size
        track = CGRect(x: from, y: rect.midY - 0.15 * rect.height, width: 2 * (rect.midX - from), height: 0.3 * rect.height)
        let window = CGFloat(windowMs)
        var hasher = Hasher()
        hasher.combine(early)
        hasher.combine(late)
        hasher.combine(size)
        hasher.combine(windowMs)
        ground.show(hasher.finalize(), in: rect, scale: scale) { [track] ctx in
            let across = (start: CGPoint(x: rect.minX, y: 0), end: CGPoint(x: rect.maxX, y: 0))
            let dark = PracticeArt.rgb(0x061128, 0.62), clear = PracticeArt.rgb(0x061128, 0)
            ctx.drawLinearGradient(PracticeArt.gradient([(clear, 0), (dark, 0.08), (dark, 0.92), (clear, 1)]), start: across.start, end: across.end, options: [])
            let baseline = rect.midY + CTFontGetCapHeight(font as CTFont) / 2
            PracticeText.draw(left, ctx, x: rect.minX + size + word / 2, baseline: baseline)
            PracticeText.draw(right, ctx, x: rect.maxX - size - word / 2, baseline: baseline)
            ctx.saveGState()
            ctx.addPath(CGPath(roundedRect: track, cornerWidth: 2, cornerHeight: 2, transform: nil))
            ctx.clip()
            let line = PracticeArt.gradient([
                (PracticeArt.rgb(0x68CDFF, 0x73 / 255), 0), (PracticeArt.rgb(0xFFFFFF, 0x2B / 255), 0.5), (PracticeArt.rgb(0xFF89BB, 0x73 / 255), 1),
            ])
            ctx.drawLinearGradient(line, start: CGPoint(x: track.minX, y: 0), end: CGPoint(x: track.maxX, y: 0), options: [])
            let w = track.width * min(1, window / (2 * Self.rangeMs))
            ctx.setFillColor(PracticeArt.rgb(0x50CFFF, 0x8A / 255))
            ctx.fill(CGRect(x: track.midX - w / 2, y: track.minY, width: w, height: track.height))
            ctx.restoreGState()
            ctx.setFillColor(PracticeArt.rgb(0xFFFFFF))
            ctx.fill(CGRect(x: track.midX - 1, y: track.minY - 3, width: 2, height: track.height + 6))
        }
    }

    /// Where a press `ms` off stands, stage points.
    func x(_ ms: Int64) -> CGFloat {
        track.minX + track.width * min(max(0.5 + CGFloat(ms) / (2 * Self.rangeMs), 0.01), 0.99)
    }

    func add(offsetMs: Int64, color: CGColor, at: Int64) {
        let size = CGSize(width: 5, height: track.height + 8)
        let picture = PracticeArt.image(size: size, scale: scale) { ctx in
            let box = CGRect(x: 1, y: 1, width: 3, height: size.height - 2)
            for (rect, fill) in [(box.insetBy(dx: -1, dy: -1), PracticeArt.rgb(0x0A1224)), (box, color)] {
                let r = min(2, rect.width / 2)
                ctx.addPath(CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil))
                ctx.setFillColor(fill)
                ctx.fillPath()
            }
        }
        let gem = PracticeArt.image(size: CGSize(width: 13, height: 13), scale: scale) { ctx in
            ctx.translateBy(x: 6.5, y: 6.5)
            ctx.rotate(by: .pi / 4)
            ctx.setFillColor(PracticeArt.rgb(0x0A1224))
            ctx.fill(CGRect(x: -4, y: -4, width: 8, height: 8))
            ctx.setFillColor(color)
            ctx.fill(CGRect(x: -3, y: -3, width: 6, height: 6))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let mark = marks[next].sprite
        marks[next].at = at
        mark.layer.contents = picture
        mark.setSize(size)
        mark.setPosition(CGPoint(x: x(offsetMs), y: track.midY))
        last.layer.contents = gem
        last.setSize(CGSize(width: 13, height: 13))
        last.setPosition(CGPoint(x: x(offsetMs), y: track.minY - 2))
        lastAt = at
        for sprite in [mark, last] {
            sprite.setHidden(false)
            sprite.setOpacity(0)
            let a = CAKeyframeAnimation(keyPath: "opacity")
            a.values = [1, 1, 0]
            a.keyTimes = [0, Self.hold as NSNumber, 1]
            a.duration = Double(Self.fadeMs) / 1_000
            a.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 30, preferred: 15)
            sprite.layer.add(a, forKey: "fade")
        }
        CATransaction.commit()
        next = (next + 1) % Self.count
    }

    private var lastAt = Int64.min

    /// The marks as they stand at `e`, without a running animation (snapshots).
    func freeze(at e: Int64) {
        for (sprite, at) in marks.map({ ($0.sprite, $0.at) }) + [(last, lastAt)] where at != .min {
            let t = Double(e - at) / Double(Self.fadeMs)
            sprite.layer.removeAnimation(forKey: "fade")
            sprite.setOpacity(Float(t < Self.hold ? 1 : max(0, (1 - t) / (1 - Self.hold))))
        }
    }

    func clear() {
        for i in marks.indices {
            marks[i].at = .min
            marks[i].sprite.layer.removeAnimation(forKey: "fade")
            marks[i].sprite.setHidden(true)
        }
        lastAt = .min
        last.layer.removeAnimation(forKey: "fade")
        last.setHidden(true)
    }

    #if DEBUG
    var shown: [CALayer] { marks.filter { $0.at != .min }.map(\.sprite.layer) }
    var trackFrame: CGRect { track }
    #endif
}

#if os(iOS)
/// The in-scene practice timer floats like the system's Picture in Picture window: drag it and
/// it snaps to the nearer side; pinch to resize (60 to 180 %). It may cover anything, as the
/// real one does. A tap goes to HOME when it lies over it. The place and size are kept on this
/// device (``PracticeStore/timerPlace``).
final class PracticeTimerBox: UIView {
    let card = PracticeTimerCardView()
    /// Floats this card as the real window.
    let pipButton = UIButton(type: .custom)
    private(set) var geo = PracticeLayout()
    /// Where it may go: the screen inside a cutout and the home indicator.
    private(set) var area = CGRect.zero

    /// Pinching alone keeps automatic placement, including on the next round.
    var onMoved: (((side: Int, yPermille: Int)?, Int) -> Void)?
    /// It was lifted, resized or came to rest: the pill and the subtitle look for room again.
    var onRest: (() -> Void)?
    /// A tap, in the stage's coordinates.
    var onTap: ((CGPoint) -> Void)?

    private(set) var place: (side: Int, yPermille: Int)?
    private(set) var scalePercent = 100
    private var dragStart = CGPoint.zero
    private var pinchStart = 100
    private(set) var dragging = false

    /// Whether it can be moved: in a round and beside the HOME box. Under the landscape message it
    /// takes no touch, and a drag under way comes to rest.
    var interactive = false {
        didSet {
            guard interactive != oldValue else { return }
            isUserInteractionEnabled = interactive
            if !interactive { drag(.cancelled, translation: .zero, velocity: .zero) }
            // Off, a recognizer drops the touch it follows.
            for g in gestureRecognizers ?? [] { g.isEnabled = interactive }
        }
    }

    static let margin: CGFloat = 6

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        addSubview(card)
        isAccessibilityElement = true
        accessibilityTraits = [.allowsDirectInteraction]
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.35
        layer.shadowRadius = 8
        layer.shadowOffset = CGSize(width: 0, height: 3)
        addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(pan(_:))))
        addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinch(_:))))
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tap(_:))))
        pipButton.setImage(UIImage(systemName: "pip.enter", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)), for: .normal)
        pipButton.tintColor = .white
        pipButton.accessibilityIdentifier = "practice_pip"
        pipButton.isHidden = true
        // Under the button, not in it: there it would lie over the symbol.
        hiding = pipButton.observe(\.isHidden, options: [.initial, .new]) { [pipPlate] button, _ in
            MainActor.assumeIsolated { pipPlate.isHidden = button.isHidden }
        }
        // The plate is small, the button takes 44 points.
        pipPlate.backgroundColor = UIColor(cgColor: PracticeArt.pill).withAlphaComponent(1)
        pipPlate.layer.cornerRadius = Self.pipSide / 2
        pipPlate.layer.borderWidth = 1
        pipPlate.layer.borderColor = PracticeArt.pillLine
        pipPlate.isUserInteractionEnabled = false
        addSubview(pipPlate)
        addSubview(pipButton)
    }

    let pipPlate = UIView()
    private var hiding: NSKeyValueObservation?
    private static let pipSide: CGFloat = 26, pipReach: CGFloat = 44, pipGap: CGFloat = 4

    /// The plate beside a card at `card`, stage points: at its inner lower corner, else the first
    /// place on the screen that covers no answer card, not HOME and not CALL. Never on the card.
    private func platePlace(_ card: CGRect) -> CGRect {
        let side = Self.pipSide, out = Self.pipGap, right = place?.side == 1
        let beside = [right ? card.minX - out - side : card.maxX + out, right ? card.maxX + out : card.minX - out - side]
        let over = [right ? card.minX : card.maxX - side, right ? card.maxX - side : card.minX]
        var spots: [CGPoint] = []
        for x in beside { spots += [card.maxY - side, card.minY].map { CGPoint(x: x, y: $0) } }
        for y in [card.maxY + out, card.minY - out - side] { spots += over.map { CGPoint(x: $0, y: y) } }
        let plates = spots.map { CGRect(origin: $0, size: CGSize(width: side, height: side)) }.filter { area.insetBy(dx: -0.5, dy: -0.5).contains($0) }
        func free(_ plate: CGRect) -> Bool {
            !plate.intersects(geo.homeTouch) && !plate.intersects(geo.controls) && !plate.intersects(geo.call) && !geo.cards.indices.contains {
                hypot(geo.cardCx(CGFloat($0)) - plate.midX, geo.cardCy - plate.midY) < geo.reach + side / 2
            }
        }
        return plates.first(where: free) ?? plates.first ?? CGRect(x: beside[0], y: card.maxY - side, width: side, height: side)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// Card size in points: the PiP buffer's aspect, about a sixth of the
    /// scene height at 100 % (a phone's floating window over a game).
    var cardSize: CGSize {
        let rs = card.fittedSize
        guard rs.width > 0, rs.height > 0, geo.u > 0 else { return .zero }
        let height = min(max(geo.size.height * 0.17, 52), 140) * CGFloat(scalePercent) / 100
        // Only the automatic place keeps clear of CALL.
        let width = (place == nil ? min(area.maxX, geo.call.minX - Self.margin) : area.maxX) - area.minX
        let room = place == nil ? area.maxY - geo.homeTouch.maxY : area.height
        // A lane adds height at the current scale. Match the PiP buffer
        // without shrinking the digits or changing the user's pinch setting.
        let scale = min(height / card.renderSize.height, max(1, width) / rs.width, max(1, room) / rs.height)
        return CGSize(width: max(1, (rs.width * scale).rounded()), height: max(1, (rs.height * scale).rounded()))
    }

    func restore(place: (side: Int, yPermille: Int)?, scalePercent: Int) {
        self.place = place
        self.scalePercent = min(max(scalePercent, 60), 180)
        relayout()
    }

    func layout(_ geo: PracticeLayout, insets: PracticeLayout.Insets) {
        self.geo = geo
        let m = Self.margin
        area = CGRect(x: insets.left + m, y: insets.top + m, width: geo.size.width - insets.left - insets.right - 2 * m,
                      height: geo.size.height - insets.top - max(insets.indicator, insets.bottom) - 2 * m)
        relayout()
    }

    /// Frame for the stored place (default: left, under HOME).
    func relayout() {
        guard geo.u > 0 else { return }
        let size = cardSize
        let y = place.map { area.minY + max(area.height - size.height, 0) * CGFloat($0.yPermille) / 1000 } ?? geo.homeTouch.maxY
        let x = place?.side == 1 ? area.maxX - size.width : area.minX
        bounds = CGRect(origin: .zero, size: size)
        var frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
        // The system's window buttons would take its presses: it rests under them.
        if frame.intersects(geo.controls) { frame.origin.y = min(geo.controls.maxY, max(area.minY, area.maxY - size.height)) }
        if !dragging { center = CGPoint(x: frame.midX, y: frame.midY) }
        card.frame = bounds
        let reach = Self.pipReach
        pipPlate.frame = platePlace(frame).offsetBy(dx: -frame.minX, dy: -frame.minY)
        pipButton.frame = pipPlate.frame.insetBy(dx: (Self.pipSide - reach) / 2, dy: (Self.pipSide - reach) / 2)
        layer.shadowPath = UIBezierPath(roundedRect: card.frame, cornerRadius: PiPCardLayout.previewCornerRadius(for: card.frame.size)).cgPath
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        super.point(inside: point, with: event) || pipTakes(point)
    }

    /// The whole plate, and round it what is neither the card's nor an answer card's.
    private func pipTakes(_ point: CGPoint) -> Bool {
        guard !pipButton.isHidden, pipButton.frame.contains(point) else { return false }
        if pipPlate.frame.contains(point) { return true }
        let onStage = convert(point, to: superview)
        return !bounds.contains(point) && geo.slotAt(onStage) < 0 && !geo.homeTouch.contains(onStage)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === pipButton && !pipTakes(point) ? self : hit
    }

    @objc private func tap(_ g: UITapGestureRecognizer) { onTap?(g.location(in: superview)) }

    @objc private func pan(_ g: UIPanGestureRecognizer) {
        let parent = superview
        drag(g.state, translation: g.translation(in: parent), velocity: g.velocity(in: parent))
    }

    func drag(_ state: UIGestureRecognizer.State, translation: CGPoint, velocity: CGPoint) {
        switch state {
        case .began:
            dragStart = center
            dragging = true
            onRest?()
            UIView.animate(withDuration: 0.12) { self.card.alpha = 0.92 }
        case .changed:
            let t = translation
            center = CGPoint(x: dragStart.x + t.x, y: dragStart.y + t.y)
        case .ended, .cancelled, .failed:
            guard dragging else { return }
            dragging = false
            let size = cardSize
            // Snap to the nearer side, carrying the fling a little (like the system PiP window).
            let v = state == .ended ? velocity : .zero
            let projectedX = center.x + v.x * 0.15
            let side = projectedX < area.midX ? 0 : 1
            let travel = max(area.height - size.height, 1)
            let top = min(max(center.y - size.height / 2 + v.y * 0.1, area.minY), area.minY + travel)
            let permille = Int(((top - area.minY) / travel * 1000).rounded())
            place = (side, permille)
            UIView.animate(withDuration: 0.42, delay: 0, usingSpringWithDamping: 0.82, initialSpringVelocity: 0.4, options: [.allowUserInteraction, .beginFromCurrentState]) {
                self.relayout()
                self.card.alpha = 1
            }
            onRest?()
            if let place { onMoved?(place, scalePercent) }
        default:
            break
        }
    }

    @objc private func pinch(_ g: UIPinchGestureRecognizer) {
        switch g.state {
        case .began:
            pinchStart = scalePercent
        case .changed:
            let next = min(max(Int((CGFloat(pinchStart) * g.scale).rounded()), 60), 180)
            if next != scalePercent {
                scalePercent = next
                relayout()
                onRest?()
            }
        case .ended, .cancelled, .failed:
            onMoved?(place, scalePercent)
        default:
            break
        }
    }
}
#endif
