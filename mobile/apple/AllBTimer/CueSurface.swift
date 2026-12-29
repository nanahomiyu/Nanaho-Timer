import QuartzCore
import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
import Combine
#endif

private typealias Aid = Customization.RhythmAid

/// The rhythm aids on the SwiftUI live surfaces (the iOS fullscreen and the
/// macOS overlay): a platform view laid over the surface, holding its own
/// ``CueDriver`` and three small region layers (gutter, lane, seconds area)
/// that the shared ``CueRenderer`` redraws on cue frames. The digits stay
/// SwiftUI on their own frame grid; no cue value goes through SwiftUI state, so
/// a cue frame re-evaluates no body. The surface publishes where its digits'
/// ink row is (``CueRowKey``) and reserves the aids' room itself.
struct CueRow {
    var bounds: Anchor<CGRect>
    /// Digit size (points).
    var size: CGFloat
    /// The digits and offsets inside a card's padding (the Mac overlay).
    var content: Anchor<CGRect>?
}

/// The digits' ink row (`inkBoxed` readout) of a live surface.
struct CueRowKey: PreferenceKey {
    static let defaultValue: CueRow? = nil
    static func reduce(value: inout CueRow?, nextValue: () -> CueRow?) { value = value ?? nextValue() }
}

/// What a surface's aids need besides the row: the config, the battle, whether
/// the surface is live, and where the lane and gutter sit.
struct CueSurfaceInput {
    var config: [Int32]
    var timeline: SessionTimeline
    var live: Bool
    /// Not live but seen (the setup preview at 1 Hz): the display ms its still picture is taken at.
    var stillMs: Double?
    /// Placement of the lane and the gutter.
    var placement: Placement
    var seeThrough: Bool
    /// Opaque ground (sRGB `0xRRGGBB`) the lane's far end fades into.
    var groundRgb: Int32
    /// A fixed display clock (ms) for snapshots needs no pump.
    var testClock: CueDriver.Clock?
    /// Optional atomic snapshot clock for ``CueDriver`` (nil uses ``SharedRemoteClock/shared``).
    var snapshotClock: CueDriver.SnapshotClock?
    /// A fixed battle start (display ms) in place of the timeline's: the setup
    /// preview's demo battle.
    var battleStartMs: Int64?
    var practice: PracticeClock?
    /// Follow the sync status (UNSYNCED / HOLDOVER draw nothing); the preview's
    /// demo does not.
    var followsSync = true
    #if os(macOS)
    /// Live macOS setup preview anchor (ms): lets ``CueLayerView`` advance
    /// `stillMs` at most once a second while resting and advance `battleStartMs`
    /// on demo loop boundaries without re-evaluating SwiftUI at 10 Hz.
    var demoAnchorMs: Int64? = nil
    var demoSeen: Bool = false
    #endif

    enum Placement: Equatable {
        /// Against the digits' row (fullscreen: the fit reserved the room).
        case adjacent
        /// Against the card's content (the macOS overlay: the room joined the
        /// padding): when `laneBetween` is true (offsets below digits, highway
        /// below), the lane sits between digits and offsets (`row.maxY + room.bottom`).
        /// `padX` / `padY`: the card's even margins.
        case box(padX: CGFloat, padY: CGFloat, laneBetween: Bool = false)
    }

    /// Aids on (a config with any aid bit).
    static func on(_ config: [Int32]?) -> Bool {
        (config.map { $0[Customization.RhythmSlot.aids] } ?? 0) != 0
    }
}

extension CueRoom {
    /// The room of `drawn` at digit size `fs` on timer face `fontId`.
    static func at(config: [Int32], drawn: Int32, fontId: String, fs: CGFloat, brief: Bool) -> CueRoom {
        let ink = TimerInk.forFace(fontId)
        return compute(
            config: config, drawn: drawn, fs: fs, asc: ink.top * fs,
            slot: CGFloat(ink.digitAdvance) / CGFloat(ink.unitsPerEm) * fs, brief: brief,
        )
    }

    /// A readout without milliseconds.
    static func brief(_ text: String) -> Bool { text.utf8.reduce(0) { $1 == 0x3A ? $0 + 1 : $0 } < 2 }

    /// The aids that take part in the layout under the reduced-motion setting
    /// (sync void keeps the room so the digits never jump).
    static func layoutAids(_ config: [Int32], reduced: Bool) -> Int32 {
        Customization.drawnAids(config, env: reduced ? Customization.CueEnv.reducedMotion : 0)
    }
}

extension CueAnchors {
    /// Anchors of an `inkBoxed` readout whose ink row is `row` on a surface (top-left points);
    /// `size`: the surface; `content`: the digits and offsets of a card (``CueSurfaceInput/Placement/box``).
    @MainActor
    static func surface(
        row: CGRect, fs: CGFloat, size: CGSize, content: CGRect?, text: String, fontId: String, style: ColonStyle,
        room: CueRoom, config: [Int32], input: CueSurfaceInput,
    ) -> CueAnchors {
        let ink = TimerInk.forFace(fontId)
        let pen = row.minX - ink.left * fs
        let secs = CueMetrics.seconds(text: text, fontId: fontId, style: style)
        let left = secs.map { pen + $0.left * fs } ?? row.minX
        let right = secs.map { pen + $0.right * fs } ?? row.maxX
        let above = config[Customization.RhythmSlot.highwayLane] == 1
        var laneEdge = above ? row.minY - room.top : row.maxY + room.bottom
        var gutterLeft = row.minX - room.left
        if case let .box(padX, padY, laneBetween) = input.placement, let content {
            // SwiftUI hands the content's box out on whole pixels: where the margins are the even
            // ones, the exact value.
            func exact(_ v: CGFloat, _ even: CGFloat) -> CGFloat { abs(v - even) < 1 ? even : v }
            if above {
                laneEdge = exact(content.minY - room.top, padY)
            } else if laneBetween {
                laneEdge = row.maxY + room.bottom
            } else {
                laneEdge = exact(content.maxY + room.bottom, size.height - padY)
            }
            gutterLeft = exact(content.minX - room.left, padX)
        }
        return CueAnchors(
            fs: fs, asc: ink.top * fs, row: row, secondsLeft: left, secondsRight: right, secondsPenX: left,
            baselineY: row.minY + ink.top * fs, laneEdge: laneEdge, gutterLeft: gutterLeft,
            seeThrough: input.seeThrough, groundRgb: input.groundRgb, fontId: fontId,
        )
    }
}

/// The cue layer over a surface: put it in `.overlayPreferenceValue(CueRowKey.self)`.
struct CueOverlay: View {
    let row: CueRow?
    let input: CueSurfaceInput
    /// The readout drawn now (the "digits" accent redraws its seconds pair).
    let text: String
    let fontId: String
    let style: ColonStyle
    var visualScale: CGFloat = 1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            if let row {
                let rect = geo[row.bounds]
                let aids = CueRoom.layoutAids(input.config, reduced: reduceMotion)
                let room = CueRoom.at(config: input.config, drawn: aids, fontId: fontId, fs: row.size, brief: CueRoom.brief(text))
                CueLayerRepresentable(
                    anchors: CueAnchors.surface(
                        row: rect, fs: row.size, size: geo.size, content: row.content.map { geo[$0] }, text: text, fontId: fontId, style: style,
                        room: room, config: input.config, input: input,
                    ),
                    room: room, input: input, text: text, visualScale: visualScale,
                )
                .frame(width: geo.size.width, height: geo.size.height)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The cue layer at anchors and a room a surface computed itself (the PiP
/// card's preview lays out its own digits, in card points).
struct CueLayer: View {
    let anchors: CueAnchors
    let room: CueRoom
    let input: CueSurfaceInput
    let text: String
    var visualScale: CGFloat = 1

    var body: some View {
        CueLayerRepresentable(anchors: anchors, room: room, input: input, text: text, visualScale: visualScale, pip: true)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

#if canImport(UIKit)
private typealias PlatformRepresentable = UIViewRepresentable
#else
private typealias PlatformRepresentable = NSViewRepresentable
#endif

// The preview scales a whole card after layout. Its fixed
// judgement mark still needs one pixel on the final display.
private struct TimerFaceScale: EnvironmentKey {
    static let defaultValue: CGFloat = 1
}

private extension EnvironmentValues {
    var timerFaceScale: CGFloat {
        get { self[TimerFaceScale.self] }
        set { self[TimerFaceScale.self] = newValue }
    }
}

extension View {
    func scaledTimerFace(_ scale: CGFloat) -> some View {
        environment(\.timerFaceScale, scale).scaleEffect(scale)
    }
}

private struct CueLayerRepresentable: PlatformRepresentable {
    @Environment(\.timerFaceScale) private var faceScale
    let anchors: CueAnchors
    let room: CueRoom
    let input: CueSurfaceInput
    let text: String
    let visualScale: CGFloat
    var pip = false

    #if canImport(UIKit)
    func makeUIView(context: Context) -> CueLayerView {
        CueLayerView(testClock: input.testClock, snapshotClock: input.snapshotClock, pip: pip)
    }
    func updateUIView(_ view: CueLayerView, context: Context) { apply(view) }
    static func dismantleUIView(_ view: CueLayerView, coordinator: ()) { view.teardown() }
    #else
    func makeNSView(context: Context) -> CueLayerView {
        CueLayerView(testClock: input.testClock, snapshotClock: input.snapshotClock)
    }
    func updateNSView(_ view: CueLayerView, context: Context) { apply(view) }
    static func dismantleNSView(_ view: CueLayerView, coordinator: ()) { view.teardown() }
    #endif

    private func apply(_ view: CueLayerView) {
        view.update(anchors: anchors, room: room, input: input, text: text, visualScale: visualScale, faceScale: faceScale)
    }
}

/// One region of the cue overlay: a small layer the renderer draws into in
/// surface coordinates (never a backing store the size of the screen).
private final class CueRegionLayer: CALayer {
    let region: CueRenderer.Region
    weak var host: CueLayerView?

    init(region: CueRenderer.Region) {
        self.region = region
        super.init()
        isOpaque = false
        needsDisplayOnBoundsChange = true
        // No implicit animation of a redraw or a move.
        actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
    }

    override init(layer: Any) {
        region = (layer as? CueRegionLayer)?.region ?? .all
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) { nil }

    override func draw(in ctx: CGContext) {
        MainActor.assumeIsolated {
            guard let host, let geometry = host.geometry else { return }
            // The renderer works in top-left points.
            if !contentsAreFlipped() {
                ctx.translateBy(x: 0, y: bounds.height)
                ctx.scaleBy(x: 1, y: -1)
            }
            ctx.translateBy(x: -frame.minX, y: -frame.minY)
            CueRenderer.draw(ctx, geometry: geometry, state: host.driver.state, region: region,
                             seconds: host.secondsPair)
        }
    }
}

/// The platform view of ``CueOverlay``: no input, no accessibility, three
/// region layers redrawn on the driver's cue frames.
@MainActor
final class CueLayerView: CuePlatformView {
    let driver: CueDriver
    /// The display link (nil under a test clock: a manual pump, nothing fires).
    private let link: CueDisplayLinkPump?
    fileprivate private(set) var geometry: CueGeometry?
    fileprivate private(set) var secondsPair: Substring?
    private var anchors: CueAnchors?
    private var room = CueRoom()
    private var text = ""
    private var visualScale: CGFloat = 1
    private var faceScale: CGFloat = 1
    private var judgementScale: CGFloat = 1
    private var followed = false
    private let gutter = CueRegionLayer(region: .gutter)
    private let lane = CueRegionLayer(region: .lane)
    private let seconds = CueRegionLayer(region: .seconds)
    #if os(macOS)
    private var demoSink: AnyCancellable?
    private var demoAnchorMs: Int64?
    private var demoSeen = false
    private var demoLive = false
    private(set) var demoBattleStartMs: Int64?
    private(set) var demoStillMs: Double?
    #endif

    private let pip: Bool

    init(testClock: CueDriver.Clock? = nil, snapshotClock: CueDriver.SnapshotClock? = nil, pip: Bool = false) {
        self.pip = pip
        if let testClock {
            link = nil
            driver = CueDriver(clock: testClock, pump: CueManualPump(vsync: false))
            followed = true
        } else {
            let pump = CueDisplayLinkPump()
            link = pump
            driver = CueDriver(snapshotClock: snapshotClock, pump: pump)
        }
        super.init(frame: .zero)
        #if canImport(UIKit)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        let host = layer
        #else
        wantsLayer = true
        let host = layer ?? CALayer()
        link?.view = self
        #endif
        for l in [gutter, lane, seconds] {
            l.host = self
            host.addSublayer(l)
        }
        driver.onFrame = { [weak self] in self?.redraw() }
    }

    required init?(coder: NSCoder) { nil }

    #if os(macOS)
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        applyScale()
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyScale()
        if window != nil, demoAnchorMs != nil {
            bindDemoClock()
        } else {
            demoSink = nil
        }
    }

    private func bindDemoClock() {
        guard demoSink == nil, demoAnchorMs != nil else { return }
        demoSink = SharedRemoteClock.shared.live.$nowUtcMs.sink { [weak self] nowUtcMs in
            self?.syncDemoClock(at: nowUtcMs)
        }
    }

    /// Pushes demo loop transitions (`battleStartMs`) and 1 Hz resting aid ticks
    /// (`stillMs`) straight to ``driver`` without triggering SwiftUI body updates.
    func syncDemoClock(at nowUtcMs: Int64) {
        guard let anchor = demoAnchorMs else { return }
        let start = PreviewDemo.start(anchorMs: anchor, nowMs: nowUtcMs)
        if demoSeen, driver.drawn & Aid.accent != 0 {
            // The SwiftUI label only measures "00:00:00". Both the digit
            // accent and the underline cutout must follow the AppKit ink.
            let left = PreviewDemo.remaining(nowMs: nowUtcMs, startMs: start)
            let value = NanahoCore.offsetSeconds(remainingMs: left, offsetMs: 0)
            updateSeconds(SessionTimeline.twoDigitLabel(value)[...])
        }
        if start != demoBattleStartMs {
            demoBattleStartMs = start
            driver.setBattleStart(start, practice: nil)
        }
        if demoSeen, !demoLive, !driver.config.isEmpty {
            let still = Double(PreviewDemo.still(nowMs: nowUtcMs, startMs: start, rhythm: driver.config))
            if still != demoStillMs {
                demoStillMs = still
                driver.setLive(false, still: still)
            }
        }
    }
    #else
    override func didMoveToWindow() {
        super.didMoveToWindow()
        applyScale()
    }
    #endif

    private func applyScale() {
        #if canImport(UIKit)
        let screenScale = window?.screen.scale ?? traitCollection.displayScale
        #else
        let screenScale = window?.backingScaleFactor ?? 2
        #endif
        let base = screenScale > 0 ? screenScale : 2
        // Scaled-down previews (e.g. ScaledFullscreen 844x390 at 0.35x) do not
        // need a full 3x backing store inside design space: match physical pixels.
        let scale = max(1, min(base, (base * visualScale).rounded(.up)))
        let outputScale = base * visualScale * faceScale
        var changed = judgementScale != outputScale && driver.drawn & Aid.highway != 0
        judgementScale = outputScale
        for l in [gutter, lane, seconds] where l.contentsScale != scale {
            l.contentsScale = scale
            l.setNeedsDisplay()
            changed = true
        }
        if changed, geometry != nil { rebuild() }
    }

    func update(anchors: CueAnchors, room: CueRoom, input: CueSurfaceInput, text: String,
                visualScale: CGFloat = 1, faceScale: CGFloat = 1) {
        if !followed {
            followed = true
            driver.followSharedInputs(sync: input.followsSync)
        }
        self.visualScale = visualScale > 0 ? visualScale : 1
        self.faceScale = faceScale > 0 ? faceScale : 1
        applyScale()
        // Clearing a practice clock while live would briefly plan against
        // the placeholder timeline as the stage closes.
        if !input.live { driver.setLive(false, still: input.stillMs) }
        driver.setConfig(input.config)
        driver.setTimeline(input.timeline)
        driver.setBattleStart(input.battleStartMs, practice: input.practice)
        if input.live { driver.setLive(true) }
        #if os(macOS)
        demoAnchorMs = input.demoAnchorMs
        demoSeen = input.demoSeen
        demoLive = input.live
        demoBattleStartMs = input.battleStartMs
        demoStillMs = input.stillMs
        if demoAnchorMs != nil, window != nil {
            if demoSink == nil { bindDemoClock() }
            else { syncDemoClock(at: SharedRemoteClock.shared.live.nowUtcMs) }
        } else {
            demoSink = nil
        }
        let usesLabel = demoAnchorMs == nil
        #else
        let usesLabel = true
        #endif
        if usesLabel, text != self.text {
            self.text = text
            updateSeconds(CueRenderer.secondsPair(text))
        }
        guard anchors != self.anchors || room != self.room || geometry?.config != driver.config
            || geometry?.drawn != driver.drawn
        else { return }
        self.anchors = anchors
        self.room = room
        rebuild()
    }

    private func updateSeconds(_ pair: Substring?) {
        guard pair != secondsPair else { return }
        secondsPair = pair
        if driver.drawn & Aid.accent != 0, driver.state.peak(Customization.CueElement.accent).level > 0 {
            seconds.setNeedsDisplay()
        }
    }

    /// Geometry and region frames for the current anchors, room and drawn aids.
    private func rebuild() {
        guard let anchors else { return }
        let g = CueGeometry(
            config: driver.config, drawn: driver.drawn, room: room, anchors: anchors,
            // PiP bakes its halos in 3x card pixels even on a scaled preview.
            shadowInPoints: !pip, shadowScale: pip ? 3 : max(1, gutter.contentsScale), displayScale: judgementScale,
        )
        geometry = g
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        place(gutter, g.gutterRect, on: driver.drawn & (Aid.pulse | Aid.bounce) != 0)
        place(lane, g.laneRect, on: driver.drawn & Aid.highway != 0)
        #if os(macOS)
        // The translucent card must show through. Set up one compositor
        // mask with the geometry, leaving the hot lane draw untouched.
        if g.anchors.seeThrough, !lane.isHidden, lane.bounds.width > 0 {
            let row = g.anchors.row
            let end = ((g.dir > 0 ? row.maxX : row.minX) - lane.frame.minX) / lane.bounds.width
            let mask = (lane.mask as? CAGradientLayer) ?? CAGradientLayer()
            mask.frame = lane.bounds
            mask.colors = [CGColor(gray: 0, alpha: 1), CGColor(gray: 0, alpha: 0)]
            mask.startPoint = CGPoint(x: end - g.dir * row.width * CueGeometry.fadeFraction / lane.bounds.width, y: 0.5)
            mask.endPoint = CGPoint(x: end, y: 0.5)
            lane.mask = mask
        } else {
            lane.mask = nil
        }
        #endif
        place(seconds, g.secondsRect, on: driver.drawn & (Aid.accent | Aid.brackets) != 0)
        CATransaction.commit()
    }

    private func place(_ l: CALayer, _ rect: CGRect, on: Bool) {
        let r = rect.integral
        l.isHidden = !on
        if l.frame != r { l.frame = r }
        if on { l.setNeedsDisplay() }
    }

    /// A cue frame: redraw only the visible regions whose state changed.
    private func redraw() {
        // Sync void or reduced motion changed what is drawn: rebuild.
        if geometry?.drawn != driver.drawn { rebuild() }
        let dirty = driver.state.dirtyRegions
        if !gutter.isHidden, dirty & CueState.dirtyGutter != 0 { gutter.setNeedsDisplay() }
        if !lane.isHidden, dirty & CueState.dirtyLane != 0 { lane.setNeedsDisplay() }
        if !seconds.isHidden, dirty & CueState.dirtySeconds != 0 { seconds.setNeedsDisplay() }
    }

    func teardown() {
        #if os(macOS)
        demoSink = nil
        #endif
        driver.setLive(false)
        link?.invalidate()
    }
}

#if canImport(UIKit)
typealias CuePlatformView = UIView
#else
typealias CuePlatformView = NSView
#endif
