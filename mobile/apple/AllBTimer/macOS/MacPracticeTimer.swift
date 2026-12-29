import Combine
import AppKit
import SwiftUI

/// Only this leaf sees the digit grid. The cue driver follows the round's
/// clock independently, even while the device is offline.
@MainActor
final class MacPracticeReadout: ObservableObject {
    nonisolated let objectWillChange = ObservableObjectPublisher()
    private(set) var text = "15:00:00"
    private(set) var offsets = OffsetReadoutTexts()
    private(set) var clock: PracticeClock?
    /// The round stands still: so do the aids.
    var still = false {
        willSet { if newValue != still { objectWillChange.send() } }
    }

    func show(_ renderer: TimerFrameRenderer, clock: PracticeClock) {
        guard text != renderer.text || offsets != renderer.offsetLabels || clock != self.clock else { return }
        objectWillChange.send()
        text = renderer.text
        offsets = renderer.offsetLabels
        self.clock = clock
    }

    func stop() {
        objectWillChange.send()
        clock = nil
    }
}

private struct PracticeFace: View {
    @ObservedObject var readout: MacPracticeReadout
    var scale: CGFloat
    let look: LiveLook
    let sides: Bool
    let tags: [String]?
    let rhythm: [Int32]?
    let timeline: SessionTimeline
    let snapshotClock: CueDriver.SnapshotClock?

    init(
        _ readout: MacPracticeReadout,
        model: TimerAppModel,
        scale: CGFloat,
        timeline: SessionTimeline,
        snapshotClock: CueDriver.SnapshotClock? = nil,
    ) {
        self.readout = readout
        self.scale = scale
        look = LiveLook.resolve(model.overlayLook, surface: .overlay, host: Customization.macOverlayHostLook)
        sides = model.pipOffsetLayout == .sides
        tags = LiveLook.tagTexts(model.effectiveOffsets, setting: model.offsetTags, surface: .overlay)
        rhythm = CueSurfaceInput.on(model.rhythm) ? model.rhythm : nil
        self.timeline = timeline
        self.snapshotClock = snapshotClock
    }

    var body: some View {
        MacOverlayCard(
            timerText: readout.text, offsetTexts: readout.offsets, scale: scale,
            look: look, sides: sides, tagTexts: tags, rhythm: rhythm, cueTimeline: timeline,
            cueLive: readout.clock != nil && !readout.still, cueStillMs: readout.clock != nil && readout.still ? 0 : nil,
            cueSnapshotClock: snapshotClock, practice: readout.clock, cueFollowsSync: false
        )
    }
}

/// A still of the user's timer against the field. No running clock on the
/// home screen. A small copy of the field lives only while the panel is up.
struct PracticeExample: View {
    @ObservedObject var model: TimerAppModel
    @State private var field: CGImage?
    @Environment(\.practicePanelHeight) private var bound

    var body: some View {
        // Keep Start above the fold on a short display and avoid home-panel scroll.
        let space = (bound ?? 520) - 420
        if space >= 76 {
            // scaledToFill extends the court beyond the clip and over Start.
            example.frame(height: min(space, 108)).padding(.vertical, 2)
                .allowsHitTesting(false)
        }
    }

    private var example: some View {
        let remaining: Int64 = 176_400
        let offsets = model.effectiveOffsets
        let labels = offsets.map { SessionTimeline.twoDigitLabel(NanahoCore.offsetSeconds(remainingMs: remaining, offsetMs: $0)) }
        return FittedOverlayCard(card: MacOverlayCard(
            timerText: NanahoCore.formatTimer(remainingMs: remaining, showCentiseconds: model.showMs),
            offsetTexts: OffsetReadoutTexts(labels), scale: CGFloat(model.overlayScalePercent) / 100,
            look: LiveLook.resolve(model.overlayLook, surface: .overlay, host: Customization.macOverlayHostLook),
            sides: model.pipOffsetLayout == .sides,
            tagTexts: LiveLook.tagTexts(offsets, setting: model.offsetTags, surface: .overlay)
        ))
        .padding(10)
        .background {
            if let field {
                Image(decorative: field, scale: 1).resizable().scaledToFill()
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityHidden(true)
        .task {
            // The court at twice the example's 540 x 220 box, off the main thread.
            field = await Task.detached(priority: .userInitiated) {
                PracticeCourt.image(stage: CGSize(width: 1_080, height: 440))
            }.value
        }
    }
}

/// The introduction uses the same face and optional seconds field as play.
struct PracticeTimerPreview: View {
    let text: String
    let model: TimerAppModel

    var body: some View {
        let card = MacOverlayCard(
            timerText: model.showMs ? text : String(text.dropLast(3)), offsetTexts: [],
            scale: 1, look: LiveLook.resolve(model.overlayLook, surface: .overlay, host: Customization.macOverlayHostLook)
        )
        let natural = MacCardSize.of(card)
        FittedOverlayCard(card: card)
            .frame(maxWidth: natural.width, maxHeight: natural.height)
            .aspectRatio(natural.width / max(natural.height, 1), contentMode: .fit)
    }
}

/// The practice card's frame rule: the floating overlay panel's
/// (``MacOverlayController/refitFrame``: keep the top edge and the horizontal
/// centre, whole points, shifted back inside where it fits), in the stage's
/// flipped coordinates, with the anchor stored as a share of the travel.
enum MacPracticeTimerPlace {
    /// The card's frame for `place` (nil: top centre at `defaultTop`).
    static func frame(place: MacTimerPlace?, size: CGSize, travel: CGRect, defaultTop: CGFloat) -> CGRect {
        let centre = place.map { travel.minX + travel.width * CGFloat($0.xPermille) / 1000 } ?? travel.midX
        let top = place.map { travel.minY + travel.height * CGFloat($0.yPermille) / 1000 } ?? defaultTop
        // `refitFrame` is y-up (top = maxY): mirror the flipped stage through y = 0.
        let f = MacOverlayController.refitFrame(
            old: NSRect(x: centre, y: -top, width: 0, height: 0), size: size,
            visible: NSRect(x: travel.minX, y: -travel.maxY, width: travel.width, height: travel.height)
        )
        // The panel may outgrow its screen; the practice card never leaves its field.
        let x = f.width > travel.width ? travel.minX : f.minX
        let y = f.height > travel.height ? travel.minY : -f.maxY
        return CGRect(x: x, y: y, width: f.width, height: f.height)
    }

    /// The share of the travel that stores `frame`'s top centre.
    static func place(for frame: CGRect, travel: CGRect) -> MacTimerPlace {
        func share(_ v: CGFloat, _ lo: CGFloat, _ len: CGFloat) -> Int {
            Int((min(max((v - lo) / max(len, 1), 0), 1) * 1000).rounded())
        }
        return MacTimerPlace(xPermille: share(frame.midX, travel.minX, travel.width), yPermille: share(frame.minY, travel.minY, travel.height))
    }
}

/// The real Mac overlay card (``MacOverlayCard``, the user's look, scale,
/// offsets, tags and aids) floating like its panel, at the panel's own saved
/// place (``MacOverlayPlace``: the same shares of the stage as of the screen)
/// or its default (top centre, 48 pt down): drag it anywhere and the panel
/// follows; a re-fit keeps its top centre; the panel's shadow. It may cover
/// anything, as over the game; a click on it over HOME presses HOME. Locked like the panel
/// (``MacOverlayLock``) it stays put and every click goes to what is under it, a card or HOME.
/// It shrinks only where the user's overlay scale would not fit above CALL.
final class PracticeTimerBox: PracticeCanvas {
    let readout = MacPracticeReadout()
    var onMoved: ((MacTimerPlace) -> Void)?
    /// It was lifted or came to rest: the pill and the subtitle look for room again.
    var onRest: (() -> Void)?
    /// A click, in the stage's coordinates.
    var onTap: ((CGPoint) -> Void)?
    private var host: NSHostingView<PracticeFace>?
    private var geo = PracticeLayout()
    private var natural = CGSize.zero
    private var requestedScale: CGFloat = 1
    private var place: MacTimerPlace?
    private var grab = CGPoint.zero
    /// The button went down on the card while it could be dragged.
    private var pressed = false
    private(set) var dragging = false

    init() {
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func configure(
        model: TimerAppModel,
        timeline: SessionTimeline,
        place: MacTimerPlace?,
        snapshotClock: CueDriver.SnapshotClock? = nil,
    ) {
        self.place = place
        dragging = false
        requestedScale = CGFloat(model.overlayScalePercent) / 100
        host?.removeFromSuperview()
        let card = NSHostingView(rootView: PracticeFace(
            readout,
            model: model,
            scale: requestedScale,
            timeline: timeline,
            snapshotClock: snapshotClock,
        ))
        card.sizingOptions = [.intrinsicContentSize]
        // The floating panel's window shadow (`hasShadow`), drawn from the card's own shape.
        card.wantsLayer = true
        card.shadow = {
            let s = NSShadow()
            s.shadowColor = NSColor.black.withAlphaComponent(0.45)
            s.shadowBlurRadius = 12
            s.shadowOffset = NSSize(width: 0, height: -4)
            return s
        }()
        addSubview(card)
        host = card
        natural = card.fittingSize
        fit()
    }

    func stop() { readout.stop() }

    /// It may float over the whole stage, as the panel over the screen.
    private var travel: CGRect { CGRect(origin: .zero, size: geo.size) }

    func layout(_ geo: PracticeLayout, insets: PracticeLayout.Insets) {
        self.geo = geo
        fit()
    }

    func fit() {
        guard let host, natural.width > 0, natural.height > 0, geo.u > 0 else { return }
        // A fresh overlay opens above the centre call. A dragged overlay
        // keeps the same freedom of placement as the real panel.
        let maxHeight = max(1, min(travel.height - 1, geo.call.minY - MacOverlayPlace.defaultTop - 10))
        // 1 pt inside the travel: the frame rule rounds the size up to whole points.
        let factor = min(1, (travel.width - 1) / natural.width, maxHeight / natural.height)
        func apply(_ scale: CGFloat) {
            guard host.rootView.scale != scale else { return }
            var face = host.rootView
            face.scale = scale
            host.rootView = face
        }
        apply(requestedScale * factor)
        var size = host.fittingSize
        // The card is not exactly proportional to its scale (whole-point strokes,
        // fixed gaps): one corrective pass keeps a field-wide card inside.
        if size.width > travel.width - 1 || size.height > maxHeight {
            apply(host.rootView.scale * min((travel.width - 1) / size.width, maxHeight / size.height))
            size = host.fittingSize
        }
        host.frame = CGRect(origin: .zero, size: size)
        if !dragging { snap(size: size) }
    }

    private func snap(size: CGSize) {
        let f = MacPracticeTimerPlace.frame(place: place, size: size, travel: travel, defaultTop: travel.minY + MacOverlayPlace.defaultTop)
        frame = f
    }

    override func hitTest(_ point: NSPoint) -> NSView? { !takesPresses || super.hitTest(point) == nil ? nil : self }

    /// Whether it can be moved: in a round and beside the HOME box. Under the turn cover the card
    /// shows no grab hand and takes no click, and a drag under way comes to rest where it is.
    var interactive = false { didSet { pressesChanged(from: oldValue && !locked) } }
    var locked = false {
        didSet {
            pressesChanged(from: interactive && !oldValue)
            describe()
        }
    }

    /// What VoiceOver says: locked, it cannot be dragged and does not say so.
    var spoken = (free: "", locked: "") { didSet { describe() } }
    private func describe() { setAccessibilityLabel(locked ? spoken.locked : spoken.free) }
    private var takesPresses: Bool { interactive && !locked }

    private func pressesChanged(from before: Bool) {
        guard takesPresses != before else { return }
        window?.invalidateCursorRects(for: self)
        guard !takesPresses else { return }
        pressed = false
        if dragging { rest() }
    }

    /// The panel's place changed elsewhere (its Reset, a drag): the card goes there too.
    func move(to next: MacTimerPlace?) {
        guard !dragging, next != place else { return }
        place = next
        snap(size: bounds.size)
        onRest?()
    }

    /// The part of the stage the HOME box covers: no grab hand there.
    var under = CGRect.null { didSet { if under != oldValue { window?.invalidateCursorRects(for: self) } } }

    override func resetCursorRects() {
        guard takesPresses else { return }
        let hidden = under.isNull ? .null : convert(under, from: superview).intersection(bounds)
        guard !hidden.isNull else { return addCursorRect(bounds, cursor: .openHand) }
        for r in [
            CGRect(x: 0, y: 0, width: bounds.width, height: hidden.minY),
            CGRect(x: 0, y: hidden.maxY, width: bounds.width, height: bounds.height - hidden.maxY),
            CGRect(x: 0, y: hidden.minY, width: hidden.minX, height: hidden.height),
            CGRect(x: hidden.maxX, y: hidden.minY, width: bounds.width - hidden.maxX, height: hidden.height),
        ] where !r.isEmpty { addCursorRect(r, cursor: .openHand) }
    }

    override func mouseDown(with event: NSEvent) {
        dragging = false
        pressed = takesPresses
        grab = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard pressed, let p = superview?.convert(event.locationInWindow, from: nil) else { return }
        if !dragging {
            // A click that shakes a little is still a click.
            let start = CGPoint(x: frame.minX + grab.x, y: frame.minY + grab.y)
            guard hypot(p.x - start.x, p.y - start.y) > 3 else { return }
            dragging = true
            onRest?()
        }
        let t = travel
        let x = min(max(p.x - grab.x, t.minX), max(t.minX, t.maxX - bounds.width))
        let y = min(max(p.y - grab.y, t.minY), max(t.minY, t.maxY - bounds.height))
        setFrameOrigin(CGPoint(x: x, y: y))
    }

    override func mouseUp(with event: NSEvent) {
        guard pressed else { return }
        pressed = false
        guard dragging else {
            if let p = superview?.convert(event.locationInWindow, from: nil) { onTap?(p) }
            return
        }
        rest()
    }

    private func rest() {
        dragging = false
        let next = MacPracticeTimerPlace.place(for: frame, travel: travel)
        place = next
        snap(size: bounds.size)
        onRest?()
        onMoved?(next)
    }
}
