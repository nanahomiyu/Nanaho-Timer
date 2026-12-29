import QuartzCore
import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// The short demos of introduction steps 2 and 3, built from
/// the drill's own parts: the card sprites, the burst rings, the glint, the
/// centre word's plate and the rest veil. Each is a set of repeating Core
/// Animation keyframes, so the render server runs them and the app does no
/// per-frame work; they exist only while their step is on screen (a step
/// change removes the view) and never create a round. Reduced motion shows
/// one still instead.
final class PracticeIntroDemoView: PracticeCanvas {
    enum Mode {
        /// Step 2: a card tapped at p = 950 of a 3000 ms loop on the display clock.
        case call
        /// Step 3: a tap, the 4 s rest sweep and the ready pulse, 5600 ms free running.
        case rest
    }

    static let callLoopMs: Int64 = 3_000
    static let restLoopMs: Int64 = 5_600
    static let callTapMs: Int64 = 950
    // The sigil is kind % 8. Pick one distinct sigil from each element.
    static let restKinds = [9, 2, 19]

    static func cardDiameter(in size: CGSize) -> CGFloat {
        // Three discs, two gaps (at least 12 pt each), and 8 pt on either end.
        max(1, floor(min(86, (size.width - 16) / 3.6, (size.width - 40) / 3, (size.height - 8) / 1.2)))
    }

    private let mode: Mode
    private let reduced: Bool
    private let word: String
    private let d: CGFloat
    private var built = CGSize.zero
    private var builtScale: CGFloat = 0
    private var cards: [CALayer] = []
    private var veils: [CAShapeLayer] = []
    private let ring1 = CALayer()
    private let ring2 = CALayer()
    private let glint = CALayer()
    private let wordLayer = CALayer()
    private var observers: [NSObjectProtocol] = []
    /// How many times the keyframes were (re)attached.
    private(set) var starts = 0
    /// The free-running rest loop's origin (media time), fixed on its first
    /// start: a re-host (SwiftUI may move the view between containers) must
    /// not restart the sweep from 0.
    private var restOrigin: CFTimeInterval?

    init(mode: Mode, reduced: Bool, word: String, diameter: CGFloat) {
        self.mode = mode
        self.reduced = reduced
        self.word = word
        d = diameter
        super.init(frame: .zero)
        #if os(iOS)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        backgroundColor = .clear
        #else
        wantsLayer = true
        #endif
        if mode == .call {
            // The loop runs on the synced display clock: follow its re-anchors.
            observers.append(NotificationCenter.default.addObserver(
                forName: SharedRemoteClock.didRealign, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.startAnimations(force: true) }
            })
        }
        #if os(iOS)
        // iOS strips layer animations from a backgrounded app: start again on return.
        observers.append(NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.startAnimations(force: true) }
        })
        #endif
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    deinit {
        for o in observers { NotificationCenter.default.removeObserver(o) }
    }

    static let wordFontSize: CGFloat = 24
    static let callWordTopPad: CGFloat = 8
    static let callWordGap: CGFloat = 6

    /// Positions for checking layout and alignment.
    var callCardPosition: CGPoint? { cards.first?.position }
    var callRingPositions: [CGPoint] { [ring1.position, ring2.position, glint.position] }
    var callWordPosition: CGPoint { wordLayer.position }
    var callWordFrame: CGRect { wordLayer.frame }

    /// The demo's size for `mode`, `word` and card `diameter` (no view needed).
    static func size(mode: Mode, word: String, diameter d: CGFloat) -> CGSize {
        switch mode {
        case .call:
            let w = PracticeRowLayers.wordImage(title: word, detail: nil, tone: 0, fontSize: wordFontSize, maxWidth: 400, scale: 1).size
            let pad = PracticeRowLayers.glowPad
            return CGSize(
                width: ceil(max(d + 2 * pad, w.width + 16)),
                height: ceil(callWordTopPad + w.height + callWordGap + d + pad)
            )
        case .rest:
            return CGSize(width: 3 * d + 2 * gap(d) + 16, height: d * 1.2 + 8)
        }
    }

    var intrinsicSize: CGSize { Self.size(mode: mode, word: word, diameter: d) }

    #if os(iOS)
    override var intrinsicContentSize: CGSize { intrinsicSize }

    override func layoutSubviews() {
        super.layoutSubviews()
        build(scale: window?.screen.scale ?? traitCollection.displayScale)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { startAnimations() }
    }
    #else
    override var intrinsicContentSize: NSSize { intrinsicSize }

    override func layout() {
        super.layout()
        build(scale: window?.backingScaleFactor ?? 2)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { startAnimations() }
    }
    #endif

    private var host: CALayer? { layer }

    // MARK: Layers

    private func build(scale: CGFloat) {
        guard let host, bounds.size != built || scale != builtScale, bounds.width > 0 else { return }
        built = bounds.size
        builtScale = scale
        host.sublayers?.forEach { $0.removeFromSuperlayer() }
        cards.removeAll()
        veils.removeAll()
        let sprites = PracticeSprites(diameter: d, scale: scale)
        let side = sprites.side
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        switch mode {
        case .call:
            let pad = PracticeRowLayers.glowPad
            let img = PracticeRowLayers.wordImage(title: word, detail: nil, tone: 0, fontSize: Self.wordFontSize, maxWidth: 400, scale: scale)
            let centre = CGPoint(x: bounds.midX, y: Self.callWordTopPad + img.size.height + Self.callWordGap + d / 2)
            host.addSublayer(card(sprites, kind: 0, side: side, at: centre))
            let images = PracticeRowLayers.burstImages(d: d, scale: scale)
            let el = PracticeArt.elements[0]
            for (l, image) in [(ring1, images[el * 3]), (ring2, images[el * 3 + 1])] {
                l.contents = image
                l.bounds = CGRect(x: 0, y: 0, width: d + 2 * pad, height: d + 2 * pad)
                l.position = centre
                l.opacity = 0
                host.addSublayer(l)
            }
            glint.contents = PracticeRowLayers.glintImage(d: d, scale: scale)
            glint.bounds = CGRect(x: 0, y: 0, width: d, height: d)
            glint.position = centre
            glint.opacity = 0
            host.addSublayer(glint)
            wordLayer.contents = img.image
            wordLayer.bounds = CGRect(origin: .zero, size: img.size)
            wordLayer.position = CGPoint(x: bounds.midX, y: Self.callWordTopPad + img.size.height / 2)
            // Reduced motion: the still shows the word, no burst.
            wordLayer.opacity = reduced ? 1 : 0
            host.addSublayer(wordLayer)
        case .rest:
            let y = bounds.midY
            let x0 = bounds.midX - (d + Self.gap(d))
            for (i, kind) in Self.restKinds.enumerated() {
                // The rest shadow: the hand's veil (a stroked half-radius
                // circle whose stroke start sweeps clockwise from 12 o'clock).
                let veil = CAShapeLayer()
                veil.frame = CGRect(x: 0, y: 0, width: side, height: side)
                let path = CGMutablePath()
                path.addArc(center: CGPoint(x: side / 2, y: side / 2), radius: d / 4, startAngle: -.pi / 2, endAngle: 1.5 * .pi, clockwise: false)
                veil.path = path
                veil.lineWidth = d / 2
                veil.fillColor = nil
                veil.strokeColor = PracticeArt.cooling
                veil.opacity = reduced ? 1 : 0
                veil.strokeStart = reduced ? 0.6 : 0
                veils.append(veil)
                let c = card(sprites, kind: kind, side: side, at: CGPoint(x: x0 + CGFloat(i) * (d + Self.gap(d)), y: y), veil: veil)
                host.addSublayer(c)
            }
        }
        startAnimations(force: true)
    }

    /// A card as the hand draws it (body, sigil, the rest shadow `veil`, rim, badge), centred at `p`.
    private func card(_ sprites: PracticeSprites, kind: Int, side: CGFloat, at p: CGPoint, veil: CAShapeLayer? = nil) -> CALayer {
        let el = PracticeArt.elements[kind]
        let root = CALayer()
        root.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        root.position = p
        func sprite(_ image: CGImage?, _ s: CGFloat) {
            let l = CALayer()
            l.frame = CGRect(x: (side - s) / 2, y: (side - s) / 2, width: s, height: s)
            l.contents = image
            root.addSublayer(l)
        }
        sprite(sprites.bodies[el], sprites.bodySide)
        sprite(sprites.sigil(kind: kind), sprites.sigilSide)
        if let veil { root.addSublayer(veil) }
        sprite(sprites.rim, sprites.bodySide)
        sprite(sprites.badges[el], sprites.badgeSide)
        cards.append(root)
        return root
    }

    /// The pictures' gap between cards (the web's `clamp(12px, 3vw, 30px)` at the intro's widths).
    static func gap(_ d: CGFloat) -> CGFloat { min(30, max(12, 0.3 * d)) }

    // MARK: Animations (keyframes as fractions of the loop)

    /// Attaches the loop's keyframes. Idempotent: a re-host (window change)
    /// keeps running animations; `force` re-attaches them (a clock re-anchor,
    /// a return from the background, a rebuilt layer tree).
    private func startAnimations(force: Bool = false) {
        guard !reduced, window != nil, let host, !cards.isEmpty else { return }
        if !force, cards[0].animation(forKey: "transform.scale") != nil { return }
        starts += 1
        let loop: Double
        let phase: Double
        switch mode {
        case .call:
            loop = Double(Self.callLoopMs) / 1000
            // Same loop origin as the timer digits: the display clock modulo 3 s.
            phase = Double(practiceFloorMod(SharedRemoteClock.shared.displayNowUtcMs(), Self.callLoopMs)) / 1000
        case .rest:
            loop = Double(Self.restLoopMs) / 1000
            let now = CACurrentMediaTime()
            let origin = restOrigin ?? now
            restOrigin = origin
            phase = now - origin
        }
        let begin = host.convertTime(CACurrentMediaTime(), from: nil) - phase
        func add(_ l: CALayer, _ key: String, _ times: [Double], _ values: [Any], _ curves: [CAMediaTimingFunction]? = nil) {
            let a = CAKeyframeAnimation(keyPath: key)
            a.keyTimes = times.map { NSNumber(value: $0) }
            a.values = values
            if let curves { a.timingFunctions = curves }
            a.duration = loop
            a.repeatCount = .infinity
            a.beginTime = begin
            a.fillMode = .both
            a.isRemovedOnCompletion = false
            a.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            l.add(a, forKey: key)
        }
        let lin = CAMediaTimingFunction(name: .linear)
        let out = CAMediaTimingFunction(name: .easeOut)
        let burst = CAMediaTimingFunction(controlPoints: 0.2, 0.7, 0.3, 1)
        switch mode {
        case .call:
            let t0 = Double(Self.callTapMs) / Double(Self.callLoopMs)
            add(cards[0], "transform.scale", [0, t0, 0.335, 0.37, 1], [1, 1, 0.9, 1, 1], [lin, out, out, lin])
            add(ring1, "opacity", [0, t0 - 0.0001, t0, 0.4567, 1], [0, 0, 0.95, 0, 0], [lin, lin, burst, lin])
            add(ring1, "transform.scale", [0, t0, 0.4567, 1], [0.9, 0.9, 1.9, 1.9], [lin, burst, lin])
            add(ring2, "opacity", [0, 0.3399, 0.34, 0.5, 1], [0, 0, 0.8, 0, 0], [lin, lin, burst, lin])
            add(ring2, "transform.scale", [0, 0.34, 0.5, 1], [1, 1, 2.4, 2.4], [lin, burst, lin])
            add(glint, "opacity", [0, t0, 0.3467, 0.4033, 1], [0, 0, 0.95, 0, 0], [lin, out, out, lin])
            add(glint, "transform.scale", [0, t0, 0.4033, 1], [0.5, 0.5, 1.5, 1.5], [lin, out, lin])
            add(wordLayer, "opacity", [0, t0, 0.3467, 0.4833, 0.55, 1], [0, 0, 1, 1, 0, 0], [lin, out, lin, out, lin])
            add(wordLayer, "transform.scale", [0, t0, 0.3467, 0.3733, 1], [0.92, 0.92, 1.06, 1, 1], [lin, out, out, lin])
            add(wordLayer, "transform.translation.y", [0, t0, 0.3467, 0.4833, 0.55, 1], [10, 10, 0, 0, -8, -8], [lin, out, lin, out, lin])
        case .rest:
            add(cards[0], "transform.scale", [0, 0.03, 0.07, 0.786, 0.82, 0.86, 1], [1, 0.88, 1, 1, 1.07, 1, 1], [out, out, lin, out, out, lin])
            for c in cards.dropFirst() {
                add(c, "transform.scale", [0, 0.786, 0.82, 0.86, 1], [1, 1, 1.07, 1, 1], [lin, out, out, lin])
            }
            for v in veils {
                add(v, "opacity", [0, 0.071, 0.0715, 0.786, 0.82, 1], [0, 0, 1, 1, 0, 0])
                // The two half sweeps, 2 s each, read as one linear 4 s sweep.
                add(v, "strokeStart", [0, 0.0714, 0.7857, 1], [0, 0, 1, 1])
            }
        }
    }
}

/// SwiftUI host of a demo, sized to its content.
struct PracticeIntroDemo: View {
    let mode: PracticeIntroDemoView.Mode
    let reduced: Bool
    let word: String
    var diameter: CGFloat
    var room: CGSize?

    var body: some View {
        let size = PracticeIntroDemoView.size(mode: mode, word: word, diameter: diameter)
        let k = room.map { min(1, $0.width / size.width, $0.height / size.height) } ?? 1
        PracticeIntroDemoHost(mode: mode, reduced: reduced, word: word, diameter: diameter)
            .id(diameter)
            .id(reduced)
            .id(word)
            .frame(width: size.width, height: size.height)
            .scaleEffect(k)
            .frame(width: size.width * k, height: size.height * k)
            .allowsHitTesting(false)
            .practiceLayoutProbe("intro_demo")
    }
}

#if os(iOS)
private struct PracticeIntroDemoHost: UIViewRepresentable {
    let mode: PracticeIntroDemoView.Mode
    let reduced: Bool
    let word: String
    let diameter: CGFloat

    func makeUIView(context: Context) -> PracticeIntroDemoView {
        PracticeIntroDemoView(mode: mode, reduced: reduced, word: word, diameter: diameter)
    }

    func updateUIView(_ v: PracticeIntroDemoView, context: Context) {}
}
#else
private struct PracticeIntroDemoHost: NSViewRepresentable {
    let mode: PracticeIntroDemoView.Mode
    let reduced: Bool
    let word: String
    let diameter: CGFloat

    func makeNSView(context: Context) -> PracticeIntroDemoView {
        PracticeIntroDemoView(mode: mode, reduced: reduced, word: word, diameter: diameter)
    }

    func updateNSView(_ v: PracticeIntroDemoView, context: Context) {}
}
#endif

/// Step 2's timer: the player's own card on the synced display clock,
/// three seconds down and back, the tap when it reads the middle of the player's
/// window in call 56 (02:56:85 for :90 to :80, from 02:57:80). It only reads `live`; the
/// one demand for it (`PracticeIntroClockDemand`) sits on the intro screen,
/// so a step change or the narrow / wide layout swap never withdraws it.
/// Reduced motion holds the tap.
struct PracticeIntroCallTimer: View {
    let model: TimerAppModel
    let reduced: Bool
    @ObservedObject private var live = SharedRemoteClock.shared.live

    /// Remaining ms shown at loop phase `p` (BATTLE), for a window centred `centreMs` into the second.
    static func remaining(phase p: Int64, centreMs: Int32) -> Int64 {
        176_000 + Int64(centreMs) + PracticeIntroDemoView.callTapMs - p
    }

    /// MM:SS:CC of `ms`, snapped to the centisecond like every readout.
    static func text(_ ms: Int64) -> String {
        let cs = (ms + 5) / 10
        let s = cs / 100
        return PracticeText.two(Int(s / 60)) + ":" + PracticeText.two(Int(s % 60)) + ":" + PracticeText.two(Int(cs % 100))
    }

    var body: some View {
        let p = reduced ? PracticeIntroDemoView.callTapMs : practiceFloorMod(live.nowUtcMs, PracticeIntroDemoView.callLoopMs)
        let rhythm = model.rhythm
        let centre = Customization.windowGeometry(startCs: rhythm[Customization.RhythmSlot.windowStartCs], endCs: rhythm[Customization.RhythmSlot.windowEndCs]).centreMs
        PracticeTimerPreview(text: Self.text(Self.remaining(phase: p, centreMs: centre)), model: model)
    }
}

/// The intro's one `.practiceIntro` demand: the overlay rate while step 2
/// moves on screen with the app in the foreground, none otherwise. On macOS
/// "on screen" is the practice window's own visibility (not minimised, not
/// hidden with the app, not fully covered: `WindowVisibilityReader`), like
/// every other hidden surface; app hide alone missed a minimised window.
struct PracticeIntroClockDemand: ViewModifier {
    let active: Bool
    let fps: Int64
    @State private var foreground = true
    #if os(macOS)
    @State private var windowVisible = true
    #endif

    /// The demand's rate: `fps` only while the demo moves on a visible screen.
    static func rate(active: Bool, foreground: Bool, visible: Bool, fps: Int64) -> Int64? {
        active && foreground && visible ? fps : nil
    }

    func body(content: Content) -> some View {
        #if os(iOS)
        content
            .liveClockDemand(.practiceIntro, fps: Self.rate(active: active, foreground: foreground, visible: true, fps: fps))
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in foreground = false }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in foreground = true }
        #else
        content
            .liveClockDemand(.practiceIntro, fps: Self.rate(active: active, foreground: foreground, visible: windowVisible, fps: fps))
            .background(WindowVisibilityReader(visible: $windowVisible).frame(width: 0, height: 0))
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didHideNotification)) { _ in foreground = false }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didUnhideNotification)) { _ in foreground = true }
        #endif
    }
}
