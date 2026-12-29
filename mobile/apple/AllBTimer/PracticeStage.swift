import Combine
import QuartzCore
#if os(iOS)
import AVKit
import UIKit

/// One card of the practice row for VoiceOver: its label and frame are read
/// from the stage when asked, so they always match the hand on screen.
final class PracticeCardElement: UIAccessibilityElement {
    let slot: Int
    private weak var stage: PracticeStage?

    init(container: Any, slot: Int, stage: PracticeStage) {
        self.slot = slot
        self.stage = stage
        super.init(accessibilityContainer: container)
        accessibilityTraits = [.button, .allowsDirectInteraction]
    }

    override var accessibilityLabel: String? {
        get { stage?.cardDescription(slot) }
        set {}
    }

    override var accessibilityFrameInContainerSpace: CGRect {
        get { stage?.cardFrame(slot) ?? .zero }
        set {}
    }

    /// What VoiceOver reads: the card's box on screen.
    override var accessibilityFrame: CGRect {
        get { stage?.cardScreenFrame(slot) ?? .zero }
        set {}
    }

    override var isAccessibilityElement: Bool {
        get { stage?.scene.cardAt(slot) != nil }
        set {}
    }

    override func accessibilityActivate() -> Bool { stage?.activateCard(slot) ?? false }
}

#else
import AppKit
#endif

/// The whole battle stage of one practice screen, back to front: the court with the effects,
/// then (coming and going with a round) the HUD, the hand, CALL with the fast/slow bar and the
/// banners, the HOME box, and the player's own timer on top of everything. One persistent view
/// behind every practice screen, so screen changes never show a white or black frame.
///
/// `PracticeLayout` alone says where things stand. Per frame (``apply(_:)``) only layer
/// properties change; a picture is drawn on a changed second or an event.
final class PracticeStage: PracticeCanvas {
    private(set) var geo = PracticeLayout()
    let scene: PracticeScene
    let fx: PracticeFxLayers
    let row: PracticeRowLayers
    let hud: PracticeHudLayers
    let hitBar = PracticeHitBar()
    let timerBox: PracticeTimerBox
    private let fieldLayer = CALayer()
    private let cues = CALayer()
    private let call = PracticeTile()
    var callVisible: Bool { !call.sprite.layer.isHidden && call.sprite.layer.opacity > 0 }
    private let banner = PracticeSprite()
    /// The start call's subtitle, and the tip under a timer that has no place yet.
    let subtitle = PracticeNote(), hint = PracticeNote()
    #if os(macOS)
    private var keyWatch: AnyCancellable?
    #endif
    private var hudText = PracticeHudText()
    private var early = "", late = "", hintText = "", subtitleText = ""
    var onCardDown: ((Int, TimeInterval) -> Void)?
    var onHome: (() -> Void)?
    /// The stage size on every layout (`PracticeController.stageResized`: the landscape gate).
    var onResize: ((CGSize) -> Void)?
    var inputEnabled = false {
        didSet {
            homeButton.isEnabled = inputEnabled
            #if os(macOS)
            for card in cardButtons { card.isEnabled = inputEnabled }
            #endif
            settleTimer()
        }
    }
    /// The landscape message lies over everything.
    var covered = false { didSet { settleTimer() } }
    /// The timer moves during play and beside the HOME box, which lies over it and keeps its own presses.
    private func settleTimer() {
        timerBox.interactive = (inputEnabled || asking) && !covered
        #if os(macOS)
        timerBox.under = asking ? boxHost.panel : .null
        #endif
    }
    /// The round stands still: what Core Animation runs by itself on the round's time (the
    /// timing marks, the red clock) stands with it.
    var still = false {
        didSet {
            guard still != oldValue else { return }
            for layer in [hitBar.root, hud.root] { layer.hold(still) }
        }
    }
    /// The HOME box is up: CALL, the bar, the words and the notes stand back, or theirs
    /// would show through behind the box's own.
    var asking = false {
        didSet {
            guard asking != oldValue else { return }
            boxHost.state.reduced = scene.reducedMotion
            let duration = PracticeHomeBox.fade(reduced: scene.reducedMotion)
            for l in [cues, notes] {
                let a = CABasicAnimation(keyPath: "opacity")
                a.fromValue = l.presentation()?.opacity ?? l.opacity
                a.duration = duration
                a.timingFunction = PracticeHomeBox.curve
                l.opacity = asking ? 0 : 1
                l.add(a, forKey: "asking")
            }
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = shade.presentation()?.opacity ?? shade.opacity
            a.duration = duration
            a.timingFunction = PracticeHomeBox.curve
            shade.opacity = asking ? 1 : 0
            shade.add(a, forKey: "asking")
            row.quiet = asking
            shadeHost.stops = asking
            settleTimer()
            #if os(iOS)
            homeButton.accessibilityElementsHidden = asking
            #endif
        }
    }
    private let notes = CALayer()
    /// The dark the HOME box lays over the field: under the timer, which stays bright under the box.
    let shade = CALayer()
    private let shadeHost = PracticeShadeHost()
    #if os(iOS)
    /// Hosts the PiP sample-buffer layer under the field: PiP needs it in a
    /// visible hierarchy, and the floating window opens from the timer's place.
    let pipHost = SampleBufferHostView()
    /// Preferred PiP dimensions before the first round lays out `timerBox`, so
    /// `pipHost` always has real PiP bounds inside the window (never 2x2).
    var defaultPipSize: CGSize = PiPTimerController.defaultPipSize()

    /// Everything that fades in with a round.
    let play = UIView()
    private let rowHost = UIView()
    let homeButton = UIButton(type: .custom)
    /// The HOME box's view stands here, over the timer.
    let boxHost = PracticeBoxHost()
    var pipButton: UIButton { timerBox.pipButton }

    var pipAvailable = false {
        didSet { pipButton.isHidden = !pipAvailable }
    }
    /// Only the in-scene card hides while the timer floats.
    private(set) var pipFloating = false

    /// One VoiceOver element per card, in row order (built once).
    private(set) var cardElements: [PracticeCardElement] = []
    #else
    let play = PracticeCanvas()
    let homeButton = MacPracticeHome()
    private(set) var cardButtons: [MacPracticeCard] = []
    let boxHost = PracticeBoxHost()
    #endif

    private var fieldSize = CGSize.zero
    private var scale: CGFloat = 2
    /// The instant of the last applied frame (the cards' rest state for VoiceOver).
    private var lastE: Int64 = .min
    private var bannerKind = 0
    private var bannerImages: [Int: CGImage] = [:]
    private var shaking = false

    init(scene: PracticeScene) {
        self.scene = scene
        fx = PracticeFxLayers(scene: scene)
        row = PracticeRowLayers(scene: scene)
        hud = PracticeHudLayers(scene: scene)
        timerBox = PracticeTimerBox()
        super.init(frame: .zero)
        #if os(iOS)
        let layer = self.layer, playLayer = play.layer
        backgroundColor = PracticeArt.nightUI
        isMultipleTouchEnabled = true
        addSubview(pipHost)
        pipHost.backgroundColor = .black
        pipHost.isUserInteractionEnabled = false
        play.alpha = 0
        play.isHidden = true
        play.isMultipleTouchEnabled = true
        play.isUserInteractionEnabled = false
        #else
        wantsLayer = true
        let layer = self.layer!
        layer.backgroundColor = PracticeArt.night
        layer.masksToBounds = true
        play.wantsLayer = true
        play.alphaValue = 0
        let playLayer = play.layer!
        #endif
        layer.addSublayer(fieldLayer)
        layer.addSublayer(fx.root)
        addSubview(play)
        playLayer.addSublayer(hud.root)
        #if os(iOS)
        rowHost.isUserInteractionEnabled = false
        rowHost.layer.addSublayer(row.root)
        play.addSubview(rowHost)
        #else
        playLayer.addSublayer(row.root)
        #endif
        for l in [cues, notes] {
            l.actions = ["position": NSNull(), "bounds": NSNull(), "opacity": NSNull()]
            playLayer.addSublayer(l)
        }
        for l in [hitBar.root, call.sprite.layer, banner.layer] { cues.addSublayer(l) }
        for l in [subtitle.layer, hint.layer] { notes.addSublayer(l) }
        banner.setOpacity(0)
        call.sprite.setHidden(true)
        play.addSubview(homeButton)
        #if os(iOS)
        homeButton.isExclusiveTouch = false
        homeButton.accessibilityIdentifier = "practice_home"
        homeButton.addAction(UIAction { [weak self] _ in self?.onHome?() }, for: .touchUpInside)
        isAccessibilityElement = false
        // Each card is its own element (element, ring, whole-row rest), left
        // to right; direct interaction keeps timed taps possible under
        // VoiceOver, and activating one taps that card.
        rowHost.isAccessibilityElement = false
        cardElements = (0..<PracticeScene.handSize).map { PracticeCardElement(container: rowHost, slot: $0, stage: self) }
        rowHost.accessibilityElements = cardElements
        #else
        homeButton.onPress = { [weak self] in self?.onHome?() }
        homeButton.onLook = { [weak self] hover, focus in
            guard let hud = self?.hud else { return }
            if hud.homeHover != hover { hud.homeHover = hover }
            if hud.homeFocus != focus { hud.homeFocus = focus }
        }
        for slot in 0..<PracticeScene.handSize {
            let button = MacPracticeCard(slot: slot, stage: self)
            play.addSubview(button)
            cardButtons.append(button)
        }
        // Rings only for the keyboard, gone with the first press of the pointer.
        keyWatch = KeyNavigation.shared.$on.receive(on: DispatchQueue.main).sink { [weak self] on in
            self?.homeButton.look()
            for card in self?.cardButtons ?? [] { card.focusRingType = on ? .default : .none }
        }
        #endif
        shade.backgroundColor = PracticeArt.rgb(0, 0.4)
        shade.opacity = 0
        shade.actions = ["position": NSNull(), "bounds": NSNull(), "opacity": NSNull()]
        #if os(iOS)
        shadeHost.layer.addSublayer(shade)
        #else
        shadeHost.wantsLayer = true
        shadeHost.layer?.addSublayer(shade)
        #endif
        play.addSubview(shadeHost)
        play.addSubview(timerBox)
        play.addSubview(boxHost)
        #if os(macOS)
        boxHost.state.onSize = { [weak self] in self?.settleTimer() }
        #endif
        timerBox.onTap = { [weak self] p in
            guard let self, geo.homeTouch.contains(p) else { return }
            onHome?()
        }
        timerBox.onRest = { [weak self] in self?.relayout() }
        fieldLayer.actions = ["transform": NSNull(), "bounds": NSNull(), "position": NSNull()]
        // The court is the stage's cover crop already; aspect fill keeps it a
        // cover crop while a Mac window is live-resized on the old bitmap.
        fieldLayer.contentsGravity = .resizeAspectFill
        fieldLayer.masksToBounds = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private func relayout() {
        #if os(iOS)
        setNeedsLayout()
        #else
        needsLayout = true
        #endif
    }

    func setText(_ t: PracticeHudText, cards: String, timer: String, lockedTimer: String = "", hint: String, early: String, late: String, pipLabel: String) {
        hudText = t
        hud.text = t
        self.early = early
        self.late = late
        hintText = hint
        #if os(iOS)
        homeButton.accessibilityLabel = t.home
        for element in cardElements { element.accessibilityHint = cards }
        timerBox.accessibilityLabel = timer
        pipButton.accessibilityLabel = pipLabel
        #else
        homeButton.setAccessibilityLabel(t.home)
        for button in cardButtons { button.setAccessibilityHelp(cards) }
        timerBox.spoken = (timer, lockedTimer)
        #endif
        bannerImages.removeAll()
        bannerKind = -1
        call.invalidate()
        relayout()
    }

    // MARK: Court

    private var courtGeneration = 0
    /// Synchronous decoding keeps the court present in the first offscreen frame.
    static var decodesCourtInline = false
    private var court: CGImage?
    private var dark: CGImage?
    private var playing = false

    /// The court hangs over the stage by the shake's reach, so a shake never shows an edge.
    private static let overhang: CGFloat = 8

    /// Decodes the court for `pixels` off the main thread (ImageIO, about the
    /// stage's size) and swaps it in; a newer size wins.
    private func loadCourt(_ pixels: CGSize) {
        courtGeneration &+= 1
        let generation = courtGeneration
        if Self.decodesCourtInline {
            court = PracticeCourt.image(stage: pixels)
            dark = nil
            showCourt(fade: 0)
            return
        }
        let work = Task.detached(priority: .userInitiated) { PracticeCourt.image(stage: pixels) }
        Task { @MainActor [weak self] in
            let image = await work.value
            guard let self, generation == self.courtGeneration else { return }
            self.court = image
            self.dark = nil
            self.showCourt(fade: 0)
        }
    }

    /// The pages have the court plain, a round the copy with the game's darkening in the same
    /// pixels: one still picture either way. The copy goes when the round has gone.
    private func showCourt(fade: Double) {
        guard playing, let court else {
            dark = nil
            return swapCourt(court, fade: fade)
        }
        if let dark { return swapCourt(dark, fade: fade) }
        let share = Self.overhang / max(1, bounds.height + 2 * Self.overhang)
        if Self.decodesCourtInline {
            dark = PracticeCourt.darkened(court, overhang: share)
            return swapCourt(dark, fade: 0)
        }
        swapCourt(court, fade: 0)
        let generation = courtGeneration
        let work = Task.detached(priority: .userInitiated) { PracticeCourt.darkened(court, overhang: share) }
        Task { @MainActor [weak self] in
            let image = await work.value
            guard let self, generation == self.courtGeneration, self.playing else { return }
            self.dark = image
            self.swapCourt(image ?? court, fade: 0.16)
        }
    }

    private func swapCourt(_ image: CGImage?, fade: Double) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if fade > 0 {
            let a = CATransition()
            a.type = .fade
            a.duration = fade
            fieldLayer.add(a, forKey: "court")
        }
        fieldLayer.contents = image
        CATransaction.commit()
    }

    // MARK: Layout

    #if os(iOS)
    override func layoutSubviews() {
        super.layoutSubviews()
        layoutStage(scale: window?.screen.scale ?? traitCollection.displayScale)
    }

    /// A window moved to the top of the screen keeps its size.
    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        relayout()
    }

    /// The home indicator may have pictures beside or under it, never a card.
    private var insets: PracticeLayout.Insets {
        let s = safeAreaInsets
        return .init(left: s.left, right: s.right, top: s.top, bottom: 0, indicator: s.bottom)
    }
    #else
    override func layout() {
        super.layout()
        layoutStage(scale: window?.backingScaleFactor ?? 2)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        fieldSize = .zero
        needsLayout = true
    }

    private let insets = PracticeLayout.Insets()
    #endif

    /// The area of the system's opened window buttons (``WindowControls/reach(_:)``); zero in a full screen.
    var windowControls = CGSize.zero {
        didSet { if windowControls != oldValue { relayout() } }
    }

    private func layoutStage(scale newScale: CGFloat) {
        let size = bounds.size
        guard size.width > 0, size.height > 0 else { return }
        onResize?(size)
        let sharp = max(newScale, 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if scale != sharp { fieldSize = .zero }
        scale = sharp
        if fieldSize != size {
            fieldSize = size
            let pad = Self.overhang
            let fs = CGSize(width: size.width + 2 * pad, height: size.height + 2 * pad)
            fieldLayer.bounds = CGRect(origin: .zero, size: fs)
            fieldLayer.position = CGPoint(x: size.width / 2, y: size.height / 2)
            #if os(macOS)
            // Keep the existing court during live resize (aspect fill); decode
            // for the settled size when it ends (viewDidEndLiveResize).
            let settled = !inLiveResize || courtGeneration == 0
            #else
            let settled = true
            #endif
            if settled { loadCourt(CGSize(width: fs.width * scale, height: fs.height * scale)) }
            fx.root.frame = bounds
            bannerImages.removeAll()
            bannerKind = -1
        }
        // The timer takes its own place; then the pill and the subtitle look for room.
        let controls = WindowControls.reach(windowControls, top: insets.top)
        let open = PracticeLayout(size: size, insets: insets, timer: nil, controls: controls)
        play.frame = bounds
        timerBox.layout(open, insets: insets)
        geo = PracticeLayout(size: size, insets: insets, timer: restingTimer, controls: controls)
        for l in [hud.root, row.root, cues, notes] { l.frame = bounds }
        hud.geo = geo
        hud.scale = scale
        hud.layout(size: size)
        row.geo = geo
        row.screenScale = scale
        row.layout()
        hitBar.layout(geo.timingBar, font: geo.text.timing, early: early, late: late, scale: scale)
        homeButton.frame = geo.homeTouch
        // A half turn moves the cutout, and the canvas with it, at the same size.
        banner.setPosition(CGPoint(x: geo.call.midX, y: size.height * 0.49))
        shadeHost.frame = bounds
        shade.frame = shadeHost.bounds
        boxHost.frame = bounds
        #if os(macOS)
        settleTimer()
        #endif
        if boxHost.state.u != geo.u { boxHost.state.u = geo.u }
        #if os(iOS)
        rowHost.frame = bounds
        let pipFrame = timerBox.bounds.isEmpty
            ? CGRect(origin: timerBox.area.origin, size: defaultPipSize)
            : timerBox.convert(timerBox.card.frame, to: self)
        if pipHost.frame != pipFrame {
            pipHost.frame = pipFrame
            pipHost.layoutIfNeeded()
        }
        #else
        for card in cardButtons { card.frame = cardFrame(card.slot) }
        #endif
        placeHint()
        placeSubtitle()
        apply(lastE == .min ? 0 : lastE, moving: true, fxLive: lastE != .min && fx.active(lastE), banner: true, keep: lastE == .min)
    }

    /// The timer where it rests on this screen: not while it floats, nor in the hand.
    private var restingTimer: CGRect? {
        #if os(iOS)
        if pipFloating { return nil }
        #endif
        return timerBox.dragging || timerBox.frame.isEmpty ? nil : timerBox.frame
    }

    // MARK: Notes

    private func placeHint() {
        let small = geo.size.height < 460
        let look = PracticeNote.Look(size: small ? 12 : 13, pad: small ? CGSize(width: 7, height: 5) : CGSize(width: 11, height: 7),
                                     corner: 9, ground: PracticeArt.signal)
        let timer = timerBox.frame
        guard !timer.isEmpty else { return }
        // Under the timer, inside the screen; beside CALL it wraps rather than cover it.
        let side = insets.left + 8, end = geo.size.width - insets.right - 8
        let centred = timer.midX > geo.call.minX && timer.midX < geo.call.maxX
        let room = centred ? end - side : (timer.midX < geo.call.minX ? geo.call.minX - 8 - max(side, timer.minX) : end - geo.call.maxX - 8)
        hint.set(hintText, look, width: max(120, room), scale: scale)
        let x = centred ? timer.midX - hint.size.width / 2 : (timer.midX < geo.call.minX ? timer.minX : timer.maxX - hint.size.width)
        hint.place(CGPoint(x: min(max(x, side), max(side, end - hint.size.width)), y: timer.maxY + 9), scale: scale)
    }

    private func placeSubtitle() {
        guard !subtitleText.isEmpty else { return }
        let size = max(12, 17 * geo.u), rect = geo.subtitle
        subtitle.set(subtitleText, .init(size: size, pad: CGSize(width: size, height: 0.35 * size), corner: 12, ground: PracticeArt.subtitle),
                     width: rect.width, scale: scale)
        subtitle.place(CGPoint(x: rect.midX - subtitle.size.width / 2, y: rect.midY - subtitle.size.height / 2), scale: scale)
    }

    /// Her start call's words (audio and text, never her figure), or none.
    func say(_ text: String?, fade: Double) {
        if let text {
            subtitleText = text
            placeSubtitle()
        }
        subtitle.fade(text != nil, fade)
    }

    func showHint() {
        placeHint()
        hint.fade(true, 0.2)
    }

    /// Fades the hint out (240 ms at Go).
    func hideHint() { hint.fade(false, 0.24) }

    // MARK: Round

    /// The scene is there at once under the leaving page, and fades out at the end.
    func showPlay(_ visible: Bool, animated: Bool = true) {
        playing = visible
        showCourt(fade: animated ? 0.22 : 0)
        let duration = visible || !animated ? 0 : 0.22
        #if os(iOS)
        if visible { play.isHidden = false }
        play.isUserInteractionEnabled = visible
        UIView.animate(withDuration: duration, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.play.alpha = visible ? 1 : 0
        } completion: { _ in
            if !visible, self.play.alpha == 0 { self.play.isHidden = true }
        }
        #else
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            (duration > 0 ? play.animator() : play).alphaValue = visible ? 1 : 0
        }
        #endif
        guard !visible else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fieldLayer.transform = CATransform3DIdentity
        fx.clear()
        CATransaction.commit()
        hud.stop()
        #if os(macOS)
        timerBox.stop()
        #endif
        if hint.visible { hideHint() }
    }

    #if os(iOS)
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        // A card takes its press before HOME's corner or anything drawn; the timer stays above both.
        guard let hit = super.hitTest(point, with: event) else { return nil }
        return hit === play || hit === rowHost ? self : hit
    }

    func setPipFloating(_ on: Bool) {
        guard on != pipFloating else { return }
        pipFloating = on
        // The box's explicit shadow path draws even with its card hidden.
        timerBox.isHidden = on
        setNeedsLayout()
    }
    #endif

    // MARK: Frame

    /// Every per-frame layer change for instant `e`. `keep`: a layout before any round.
    func apply(_ e: Int64, moving: Bool, fxLive: Bool, banner showBanner: Bool, keep: Bool = false) {
        if !keep { lastE = e }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hud.apply(e)
        row.apply(e)
        if fxLive { fx.apply(e, size: bounds.size) } else { fx.clear() }
        let s = fx.shake(e)
        if s != .zero || shaking {
            shaking = s != .zero
            fieldLayer.transform = CATransform3DMakeTranslation(s.x, s.y, 0)
        }
        applyCall(e)
        if showBanner || bannerKind != 0 { applyBanner(e) }
        CATransaction.commit()
    }

    private func applyCall(_ e: Int64) {
        let look = scene.callLook(e)
        guard look.alpha > 0, scene.banner(e) == 0 else { return call.sprite.setHidden(true) }
        let rect = geo.call, c = rect.height / 142
        call.sprite.setHidden(false)
        call.show(scene.callLabel, in: rect, room: 32 * c, scale: scale) { Self.drawCall($0, rect, label: self.scene.callLabel, title: self.hudText.call) }
        call.sprite.setOpacity(look.alpha)
        call.sprite.setPosition(CGPoint(x: call.centre.x, y: call.centre.y + rect.height * CGFloat(look.dy)))
    }

    #if DEBUG
    var bannerCentre: CGPoint { banner.layer.position }
    #endif

    private func applyBanner(_ e: Int64) {
        let kind = scene.banner(e)
        if kind != bannerKind {
            bannerKind = kind
            if kind != 0 {
                if bannerImages[kind] == nil {
                    bannerImages[kind] = Self.bannerImage(kind: kind, text: hudText, field: bounds.size, scale: scale)
                }
                let img = bannerImages[kind]
                banner.layer.contents = img
                if let img { banner.setSize(CGSize(width: CGFloat(img.width) / scale, height: CGFloat(img.height) / scale)) }
            }
        }
        if kind == 0 {
            banner.setOpacity(0)
            return
        }
        banner.setOpacity(scene.bannerAlpha(e))
        banner.setScale(CGFloat(scene.bannerScale(e)))
    }

    /// The game's panel with the called second.
    static func drawCall(_ ctx: CGContext, _ rect: CGRect, label: Int, title: String) {
        let c = rect.height / 142, panel = PracticeArt.Panel.call(c)
        ctx.saveGState()
        ctx.addRect(rect.insetBy(dx: -60 * c, dy: -60 * c))
        ctx.addPath(panel.shape(rect))
        ctx.clip(using: .evenOdd)
        PracticeArt.glow(ctx, 18 * c, PracticeArt.rgb(0x060A1E, 0.45), dy: 4 * c) {
            ctx.addPath(panel.shape(rect))
            ctx.setFillColor(PracticeArt.rgb(0))
            ctx.fillPath()
        }
        ctx.restoreGState()
        panel.draw(ctx, rect)
        // The word (its box one em) over the number (0.86 em), as one block in the middle.
        let small = max(12, 21 * c), big = 84 * c
        let font = PracticeText.wordFont(small), number = PracticeText.numberFont(big)
        let top = rect.midY - (small + 2 * c + 0.86 * big) / 2
        func cap(_ f: PracticeText.Face) -> CGFloat { CTFontGetCapHeight(f as CTFont) }
        let word = PracticeText.line(title, font, PracticeArt.callName, kern: 0.18 * small)
        PracticeText.draw(word, ctx, x: rect.midX + 0.09 * small, baseline: top + (small + cap(font)) / 2)
        PracticeText.draw(PracticeText.line(PracticeText.two(label), number, PracticeArt.rgb(0xFFFFFF)), ctx, x: rect.midX,
                          baseline: top + small + 2 * c + (0.86 * big + cap(number)) / 2)
    }

    /// 3 / 2 / 1 (timer digits), Go and Time (words), in the banner ink with
    /// a pale halo (legible on the court's bright middle), sized to fit the field 16 pt clear of each side even at the
    /// entry scale (タイムアップ on a narrow phone).
    static func bannerImage(kind: Int, text: PracticeHudText, field: CGSize, scale: CGFloat) -> CGImage? {
        let words = kind == PracticeScene.bannerGo || kind == PracticeScene.bannerTime
        let string = words ? (kind == PracticeScene.bannerGo ? text.go : text.time) : "\(kind)"
        let size = PracticeScene.bannerFontSize(string, field: field)
        let line = words
            ? PracticeText.line(string, PracticeText.wordFont(size), PracticeArt.bannerInk)
            : PracticeText.line(string, PracticeText.numberFont(size), PracticeArt.bannerInk)
        let w = PracticeText.width(line) + 60
        let h = size * 1.4 + 40
        return PracticeArt.image(size: CGSize(width: w, height: h), scale: scale) { ctx in
            PracticeArt.shadow(ctx, 14, PracticeArt.bannerHalo)
            PracticeText.draw(line, ctx, x: w / 2, baseline: h / 2 + size * 0.36)
        }
    }

    // MARK: Touch

    #if os(iOS)
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        // Behind the HOME box and the landscape message the round's clock decides: a tap from
        // before still counts.
        guard inputEnabled || asking || covered else {
            super.touchesBegan(touches, with: event)
            return
        }
        for t in touches {
            let slot = geo.slotAt(t.location(in: self))
            if slot >= 0 { onCardDown?(slot, t.timestamp) }
        }
    }

    #endif

    // MARK: VoiceOver

    /// "Card 2 of 5: wind, ring lit, resting", or nil for an empty slot. Built
    /// only when VoiceOver asks, never per frame.
    func cardDescription(_ slot: Int) -> String? {
        guard let card = scene.cardAt(slot) else { return nil }
        let l10n = LocalizationManager.shared
        let key: String
        switch PracticeArt.elements[min(max(card.kind, 0), PracticeArt.elements.count - 1)] {
        case 0: key = "practice_element_fire"
        case 1: key = "practice_element_wind"
        default: key = "practice_element_water"
        }
        let posix = Locale(identifier: "en_US_POSIX")
        var text = String(format: l10n.t("practice_card_a11y"), locale: posix, slot + 1, PracticeScene.handSize, l10n.t(key))
        if card.ringed { text = String(format: l10n.t("practice_card_ringed"), locale: posix, text) }
        if scene.hand.resting(lastE) { text = String(format: l10n.t("practice_card_resting"), locale: posix, text) }
        return text
    }

    /// A card's touch area in the stage's coordinates.
    func cardFrame(_ slot: Int) -> CGRect {
        let reach = geo.reach
        return CGRect(x: geo.cardCx(CGFloat(slot)) - reach, y: geo.cardCy - reach, width: 2 * reach, height: 2 * reach)
    }

    #if os(iOS)
    /// A card's touch area in screen coordinates (VoiceOver's frame).
    func cardScreenFrame(_ slot: Int) -> CGRect {
        UIAccessibility.convertToScreenCoordinates(cardFrame(slot), in: rowHost)
    }

    #endif

    /// VoiceOver activation: a tap on the card at this instant (the touch clock's base).
    func activateCard(_ slot: Int) -> Bool {
        guard inputEnabled, scene.cardAt(slot) != nil, let tap = onCardDown else { return false }
        tap(slot, ProcessInfo.processInfo.systemUptime)
        return true
    }

    #if os(iOS)
    // MARK: Snapshot

    /// The stage at instant `e` as an image, every layer's content drawn
    /// first, even when the stage is offscreen.
    func snapshot(at e: Int64) -> UIImage {
        layoutIfNeeded()
        hud.frozen = true
        defer { hud.frozen = false }
        apply(e, moving: true, fxLive: fx.active(e), banner: true)
        hitBar.freeze(at: e)
        // Only the views draw (the timer card); a sprite layer told
        // to redisplay would drop its image contents.
        func display(_ l: CALayer) {
            if l.delegate is UIView {
                l.setNeedsDisplay()
                l.displayIfNeeded()
            }
            l.sublayers?.forEach(display)
        }
        display(layer)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        return UIGraphicsImageRenderer(bounds: bounds, format: format).image { r in
            layer.render(in: r.cgContext)
        }
    }
    #endif
}

private extension CALayer {
    /// Stops the layer's own time where it is, and lets it go on from there.
    func hold(_ on: Bool) {
        guard on != (speed == 0) else { return }
        let now = CACurrentMediaTime()
        if on {
            let at = convertTime(now, from: nil)
            speed = 0
            timeOffset = at
        } else {
            let at = timeOffset
            speed = 1
            timeOffset = 0
            beginTime = 0
            beginTime = convertTime(now, from: nil) - at
        }
    }
}

/// Holds the box's dark ground. While the box asks, everything under it is out of reach.
private final class PracticeShadeHost: PracticeCanvas {
    var stops = false
    #if os(iOS)
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { stops ? self : nil }
    #else
    override func hitTest(_ point: NSPoint) -> NSView? { stops ? self : nil }
    override func mouseDown(with event: NSEvent) {}
    #endif
}

/// Where the HOME box stands, over the hand and the timer: presses beside the box, and all of
/// them while there is none, pass through.
final class PracticeBoxHost: PracticeCanvas {
    let state = PracticeBoxState()
    /// It opens or stands. While it folds away HOME waits (``closing``), the cards do not.
    var active = false {
        didSet {
            guard active != oldValue else { return }
            state.open = active
            settle()
            guard !active else { return }
            let done = DispatchWorkItem { [weak self] in self?.settle() }
            folding = done
            DispatchQueue.main.asyncAfter(deadline: .now() + PracticeHomeBox.fade(reduced: state.reduced), execute: done)
        }
    }
    /// The one fold that still runs: opening again, another fold or a new round ends it.
    private var folding: DispatchWorkItem?
    var closing: Bool { folding != nil }
    /// A new round finds no box.
    func settle() {
        folding?.cancel()
        folding = nil
    }

    /// The box with its lip, in the stage's coordinates. All of the stage until it is laid out.
    var panel: CGRect {
        guard state.size != .zero else { return bounds }
        let lip = PracticeArt.Panel.home(min(state.u, 1.1)).lip
        return CGRect(x: bounds.midX - state.size.width / 2, y: bounds.midY - state.size.height / 2,
                      width: state.size.width, height: state.size.height).insetBy(dx: -lip, dy: -lip)
    }

    #if os(iOS)
    override func layoutSubviews() {
        super.layoutSubviews()
        subviews.forEach { $0.frame = bounds }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        active && panel.contains(point) ? (super.hitTest(point, with: event) ?? self) : nil
    }
    #else
    override func layout() {
        super.layout()
        subviews.forEach { $0.frame = bounds }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        active && panel.contains(convert(point, from: superview)) ? (super.hitTest(point) ?? self) : nil
    }

    override func mouseDown(with event: NSEvent) {}
    #endif
}
