import Foundation

/// Destination for a posed frame, normally ``MascotMetalView``.
@MainActor
protocol MascotPictureSink: AnyObject {
    /// Draws the skeleton's pose as it is now.
    func show(_ skeleton: SpineSkeleton)
}

/**
 * Her body live (port of ui/src/mascot/live/livePainter.ts): the figure actor on
 * a 60 fps grid of her own clock, so a 120 Hz display draws no more pictures than
 * a 60 Hz one. Match the desktop's pacing with a picture on every other grid step
 * (30 fps) while she only idles or breathes in a held loop, every step while a motion
 * comes or goes, the gaze moves or she talks, and only when the grid step or the face
 * changed. Scrolling never raises it: the gaze alone follows a drag at the idle rate. Paused, the grid
 * stops (`shift` moves her clock on by the pause): the return carries on from the
 * same picture.
 *
 * - A line stages its motion (the actor's `stage`): the intro once what is on stage has
 *   finished, then its loop, until the line's end releases it or another motion follows.
 * - Gaze: her head and eyes turn a little toward a finger or pointer while it
 *   moves near her (the rig's face-turn control, inside the range her clips key).
 * - Reduce Motion: one still pose, redrawn only when the face changes.
 *
 * `pictures` counts draws and `missed` counts skipped grid frames.
 */
@MainActor
final class MascotLivePainter: MascotPainter {
    /// How far (points from her head) a point turns her fully: max(gazeReach, gazeReachK x her height).
    static let gazeReach = 320.0
    static let gazeReachK = 1.2
    /// Grid steps her animation may advance at once (a longer stall is skipped, not replayed: 0.1 s).
    static let maxSteps = 6

    let actor: MascotFigureActor
    private let sink: MascotPictureSink
    /// The manifest's view (her box in skeleton units, y up) and her box in points.
    private let view: MascotWorldRect
    var box: (w: Double, h: Double)
    private var start: Double
    private var drawn: (step: Int, face: MascotFaceFrame, still: Bool)?
    /// The grid step her animation has advanced to.
    private var stepped = 0
    private var target: (x: Double, y: Double)?
    private var lookNow = MascotLook()
    private var gazeMoves = false
    private var talkUntil = -Double.infinity

    /// Pictures drawn, and grid frames a picture was due on but not drawn (a late wake).
    private(set) var pictures = 0
    private(set) var missed = 0
    private var lastShown = -1
    private var lastLively = false
    private(set) var idleCadence = true
    /// Display timestamps avoid alternating duplicate and skipped steps when
    /// main-queue delivery jitters around a grid boundary. Other draws use now.
    var displayTime: () -> Double? = { nil }

    private var frameMs: Double { 1000 / Mascot.gridFps }
    private var step: Double { 1 / Mascot.gridFps }

    init(
        actor: MascotFigureActor, sink: MascotPictureSink, view: MascotWorldRect,
        box: (w: Double, h: Double), now: Double
    ) {
        self.actor = actor
        self.sink = sink
        self.view = view
        self.box = box
        start = now
    }

    /// Where she looks: the pointer (nil: home).
    private func gazeTarget() -> MascotLook? {
        guard let t = target, let head = actor.headWorld(), view.w > 0, view.h > 0 else { return nil }
        let hx = (head.x - view.x) / view.w
        let hy = 1 - (head.y - view.y) / view.h
        let reach = max(Self.gazeReach, box.h * Self.gazeReachK)
        func clamp1(_ v: Double) -> Double { max(-1, min(1, v)) }
        return MascotLook(dx: clamp1((t.x - hx) * box.w / reach), dy: clamp1((hy - t.y) * box.h / reach), w: 1)
    }

    /// Advances her animation one grid step.
    private func tick() {
        actor.update(step)
        let want = gazeTarget()
        gazeMoves = Mascot.gazeMoving(want, lookNow)
        let k = min(1, step * 5)
        lookNow.dx += ((want?.dx ?? lookNow.dx) - lookNow.dx) * k
        lookNow.dy += ((want?.dy ?? lookNow.dy) - lookNow.dy) * k
        lookNow.w += ((want?.w ?? 0) - lookNow.w) * min(1, step * 3)
    }

    /// Her clock's instant for a wake at `now`.
    private func sample(_ now: Double) -> Double { displayTime() ?? now }

    func advance(now: Double) {
        let k = Int(((sample(now) - start) / frameMs + 1e-7).rounded(.down))
        guard k > stepped else { return }
        // A stall longer than maxSteps is skipped, not replayed (her clock moves on).
        var i = max(stepped, k - Self.maxSteps)
        while i < k {
            tick()
            i += 1
            // The next clip starts from the last one applied: every step counts.
            if i < k, actor.moving { actor.state.apply(actor.skeleton) }
        }
        stepped = k
    }

    func draw(now: Double, face f: MascotFaceFrame, still: Bool, scrolling: Bool = false) -> Double {
        if !still { advance(now: now) }
        let k = stepped
        if f.mouth != 0 { talkUntil = actor.now + 0.2 }
        // From what plays now, never from a stored end time. A held loop breathes like the
        // idle does and stays up for a whole guide page, so it keeps the idle's cadence.
        let lively = (gazeMoves && !scrolling) || actor.now < talkUntil || (actor.moving && !actor.inSteadyLoop)
        idleCadence = !lively
        let shown = Mascot.pictureStep(k, lively: lively)
        if drawn?.step != shown || drawn?.face != f || drawn?.still != still {
            drawn = (shown, f, still)
            let spec = f.face.spec
            let eyes = Mascot.blinkFace(spec.eyes, f.blink)
            if still {
                actor.applyStill(face: spec, cheek: f.cheek, eyes: eyes, open: f.mouth)
            } else {
                actor.apply(face: spec, cheek: f.cheek, eyes: eyes, open: f.mouth, look: lookNow)
                // Due a step after a lively picture, idleDrawEvery steps after an idle one (or into one).
                let due = lively && lastLively ? 1 : Mascot.idleDrawEvery
                if lastShown >= 0 { missed += max(0, shown - lastShown - due) }
                lastShown = shown
                lastLively = lively
            }
            sink.show(actor.skeleton)
            pictures += 1
        }
        if still { return -1 }
        let next = lively ? k + 1 : shown + Mascot.idleDrawEvery
        return max(1, start + Double(next) * frameMs - sample(now))
    }

    func stage(now: Double, motion: MascotMotion?) {
        // At her clock's current grid step, so a motion is the same picture whenever it is drawn.
        cut { actor.stage(motion) }
    }

    func cut(now: Double, motion: MascotMotion?) {
        actor.cut(motion)
        drawn = nil
    }

    func release(now: Double) { cut { actor.release() } }

    /// Another clip on this very grid step is a new picture, the same face or not.
    private func cut(_ change: () -> Void) {
        let was = actor.state.getCurrent(0)
        change()
        if actor.state.getCurrent(0) !== was { drawn = nil }
    }

    var waiting: Bool { actor.waiting }
    var held: Bool { actor.held }
    var open: Bool { actor.open }
    var moving: Bool { actor.moving }

    func rest() {
        actor.rest()
        target = nil
        lookNow = MascotLook()
        gazeMoves = false
        talkUntil = -.infinity
        drawn = nil
    }

    func look(_ target: (x: Double, y: Double)?) {
        self.target = target
    }

    func shift(_ ms: Double) {
        start += ms
        lastShown = -1
    }
}
