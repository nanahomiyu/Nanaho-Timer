import Foundation

/*
 * Her stage, without views (port of ui/src/mascot/MascotStage.tsx and the intro
 * rules of MascotHost.tsx): the voice, the
 * bubble text, blinks and the mouth track, taps, the gaze, and the wiring that
 * stages every line's motion.
 *
 * - Every line brings its staging record: its motion is staged when it starts
 *   (none under Reduce Motion) and its loop holds until her recording ends (a line without
 *   one: until its bubble closes). Then her motion ends and her face is calm again at once, so
 *   eyes, face and body come back together; the bubble alone lingers.
 * - The painter's `open` blocks taps during intro and end clips. An accepted tap
 *   fades out the old voice and closes its bubble. The new face appears immediately
 *   with the mouth at rest. The voice, bubble, mouth and intro start together when the motion
 *   has finished (`waiting`). Her own recorded lines wait the same way; the newest one is said.
 *   A text the user has to read (a setting's intro, a wizard step) shows at once and only her
 *   body and its cue follow; the start call is said on its moment, with or without a figure.
 *   Under Reduce Motion there is no body to wait for: every line starts at once.
 * - A voiced line begins with its sound: until then her motion and her face hold, her mouth
 *   rests and no bubble shows. No sound after `lateMs`: the player is stopped and the line
 *   goes on as text. It is over when the player ends; the clip's clock serves without one.
 * - Her expression and her body change on the same picture (the painter's `held`), and each
 *   change of expression starts her wait for the next blink afresh.
 * - Every line (each subtitle page) types out (MascotTalk); her mouth moves with her
 *   voice while it plays (at rest in its silences), else with the typing, and rests once the text is all shown
 *   (a record "shut": closed). A press anywhere shows the rest; Reduce Motion shows
 *   it at once, mouth still.
 * - Paused (the setup screen not on screen): no wake, her voice paused, the last
 *   picture kept; the return moves every clock of hers on by the pause, so she
 *   carries on with no fade and nothing staged or released. A line that had not begun is over.
 * - Under a sheet, dialog or menu (`setCovered`): her line ends as if its bubble had closed and her idle goes
 *   on in view, silent, looking ahead. Once the sheet hides all of her (`concealed`) whatever
 *   still plays is over: she stands on her calm idle (`rest`), nothing draws and her clocks
 *   stand still until she can be seen again.
 * - One gate (`present`) for everything that asks for her: a tap, the start call, an
 *   intro, her greeting. What comes while it is shut is dropped.
 * - Line timing (MascotLineTiming): when her voice (or the clip's clock) ends the bubble lingers; a quiet half minute brings a line
 *   of her own (no pose without a line). A scroll never hides her bubble; a
 *   language switch re-reads the line at once.
 * - The clock supplies milliseconds independently of the wake, voice and body
 *   painter so they can all follow one timeline.
 *
 * Main thread only; publishes the bubble text, and the characters shown on
 * `typed` (its own object: only the bubble redraws while a line types).
 */

/// Setup features she introduces, once each, ever (MASCOT_TOPICS).
enum MascotTopic: String, CaseIterable {
    case battleTime = "battle_time"
    case size
    case fps
    case showMs = "show_ms"
    case look
    case advanced
    case rhythm
    case region
    case calibration
    case resync
}

/// Her face for one picture (the director works it out: the line, its page, blinks, the mouth track).
struct MascotFaceFrame: Equatable {
    var face: MascotFace
    var cheek: Bool
    /// 0 open, 1 half, 2 closed.
    var blink: Int
    /// 0 her face's rest mouth; 1-3 the openings of the shape she talks with.
    var mouth: Int
}

/// What draws her body (MascotLivePainter); the director owns everything else.
@MainActor
protocol MascotPainter: AnyObject {
    /// Her body moves on to `now` (ms): what shows then is known before her face is chosen.
    func advance(now: Double)
    /// Draws her at `now` if the picture changed; returns ms until it next changes by itself (-1: never; `still`).
    func draw(now: Double, face: MascotFaceFrame, still: Bool, scrolling: Bool) -> Double
    /// Nominal cadence, independent of how late the last display callback arrived.
    var idleCadence: Bool { get }
    /// Stages a motion: its intro (once what is on stage has finished: `waiting` until then), then its loop
    /// until the next; `.idle` goes back to the idle, nil keeps what plays.
    func stage(now: Double, motion: MascotMotion?)
    /// Cuts immediately to `motion` (or idle) without waiting for a running intro or end clip.
    func cut(now: Double, motion: MascotMotion?)
    /// What is on stage comes to its end and the idle comes back.
    func release(now: Double)
    /// The motion staged last has not begun: the one before still comes to its end.
    var waiting: Bool { get }
    /// Her expression holds: an intro plays that is not the newest line's.
    var held: Bool { get }
    /// She takes a tap: no intro and no end clip plays.
    var open: Bool { get }
    /// A non-idle motion is currently on stage.
    var moving: Bool { get }
    /// Nobody sees her: what still plays is over at once, the idle stands and she looks ahead.
    func rest()
    /// Where to look: a point in her box (fractions, y down), or nil (ahead).
    func look(_ target: (x: Double, y: Double)?)
    /// Moves her clock on by `ms` (she was paused that long).
    func shift(_ ms: Double)
}

extension MascotPainter {
    var moving: Bool { false }
    func cut(now: Double, motion: MascotMotion?) {
        stage(now: now, motion: motion)
    }
}

/// Her voice: one clip at a time.
@MainActor
protocol MascotVoice: AnyObject {
    /// Loads `url`, so that `play` sounds at once when her body is ready.
    func prepare(_ url: URL)
    /// Plays `url` from `offset` s; false when it cannot (the subtitles then run alone). `ended` fires once at its end.
    func play(_ url: URL, from offset: Double, ended: @escaping () -> Void) -> Bool
    /// Seconds into the clip while it plays (nil: nothing plays).
    var time: Double? { get }
    func pause()
    func resume()
    /// Stops and releases the clip, sounding (a short fade) or loaded.
    func stop()
    /// Another voice starts now: what still fades is silent at once.
    func hush()
}

/// One wake of the director after `ms`. A display rate requests vsync, nil a timer.
@MainActor
protocol MascotWake: AnyObject {
    func schedule(after ms: Double, fps: Float?, _ fire: @escaping () -> Void)
    func cancel()
}

@MainActor
final class MascotDirector: ObservableObject {
    /// While her mouth moves, wake at least this often (the track has 30 steps a second).
    static let talkWakeMs = 1000.0 / 30
    /// A wait this short rides the display's frames; longer ones a timer.
    static let vsyncMs = 34.0
    /// The bubble stays this long after her line ends.
    static let lingerMs = 1500.0
    /// A voice that has not begun to sound this long after its start never does (VOICE_LATE_MS).
    static let lateMs = 1500.0
    /// A recording that stalls holds its line this long at most (STALL_MS).
    static let stallMs = 10_000.0
    /// She stops following a finger or pointer that has not moved for this long.
    static let gazeIdleMs = 3000.0
    /// A scroll counts as running across gaps between native scroll samples.
    static let scrollTailMs = 100.0
    /// A moved pointer is drawn on her next frame, at most this far away (her 60 Hz cap).
    static let gazeFrameMs = 1000.0 / 60
    /// At most one intro this often.
    static let introCooldownMs = 3_000.0
    /// Hidden whole by a sheet, she looks this often whether she can be seen again.
    static let concealedLookMs = 100.0

    /// What her bubble shows (nil: no bubble).
    @Published private(set) var bubble: String?
    /// Guide mode (the setup wizard's figure): no lines of her own, no taps, intros, greeting or call.
    let guided: Bool
    /// Her calls count as silenced now (an unprompted cue then stays text).
    var silenced: () -> Bool = { false }
    /// A line plays (an intro waits for it to end).
    private(set) var speaking = false
    /// Characters of the bubble's text shown so far.
    let typed = MascotTyped()

    let manifest: MascotManifest
    private(set) var staging: MascotStaging?
    /// Her folder: the clips' files are relative to it.
    let base: URL
    /// The bubble's language: a switch mid-line re-reads the line's pages (or the intro's text) at once.
    var locale = "en" {
        didSet { if locale != oldValue { relocalize() } }
    }
    /// The intro texts by catalogue key, in the current language.
    var translate: ((String) -> String)?
    private let clock: () -> Double
    private let wake: MascotWake
    /// Her idle line's timer (nil: none).
    private let idleWake: MascotWake?
    private let voice: MascotVoice
    /// The cue voicing a line's opening (its own player; nil: no cues).
    private let cueVoice: MascotVoice?
    /// When the cue's sound started (clock ms; nil: none plays), its mouth track and its line.
    private var cueAt: Double?
    /// The cue sounds: `cueAt` follows it.
    private var cueHeard = false
    private var cueTrack: [UInt8] = []
    private weak var cueOwner: Speech?
    private let rand: () -> Double
    private let calendar: () -> DateComponents
    private(set) var painter: MascotPainter?
    private(set) var paused = false
    /// A sheet, dialog or menu is over the setup screen.
    private(set) var covered = false
    /// Nothing of her can be seen behind that sheet right now (her stage says).
    var concealed: () -> Bool = { false }
    /// Her first picture is up and she is not fading out (her stage says).
    var onStage = true {
        didSet {
            guard onStage != oldValue else { return }
            if !onStage { endSpeech() }
            armIdle(fresh: true)
        }
    }
    /// She is on the screen, live (a sheet may cover her).
    private var drawn: Bool { painter != nil && onStage && !paused }
    /// She may be seen and heard now.
    private var present: Bool { drawn && !covered }
    /// She fades out (her stage says).
    var leaving = false
    /// The battle call needs no figure and no picture of her: the page is on screen, nothing covers it.
    private var callable: Bool { !paused && !covered && !leaving }
    /// A setting is being dragged right now (its value is not saved yet).
    var dragging: () -> Bool = { false }
    private(set) var reducedMotion = false
    private(set) var voiceOn = true

    private final class Speech {
        let intro: Bool
        let record: MascotStageRecord
        var text: String
        let clip: MascotClipMeta?
        var pages: [String]
        /// Her clock when it began (NaN: it waits for her body or its sound, her face already its own).
        var startedAt = Double.nan
        var begun: Bool { !startedAt.isNaN }
        /// It is said aloud while her voice is on.
        var voiced: Bool
        let url: URL?
        var lasts: Double
        /// An intro's catalogue key (its text follows a language switch).
        var introKey: String?
        /// Her voice (or the clip's clock) ended: she has gone home while the bubble lingers.
        var closed = false
        /// The page shown: its length (MascotTalk) and its start (s into the line).
        var pageLen = 0
        var pageFrom = 0.0
        /// The page whose typing a press finished (-1: none).
        var skipped = -1
        /// Her mouth rests once the cue ends.
        var cued = false
        /// Motion deferred until a voiced recording actually becomes audible (or falls back to text at 1.5 s).
        var pendingMotion: MascotMotion?

        init(intro: Bool, record: MascotStageRecord, text: String, clip: MascotClipMeta?, pages: [String],
             voiced: Bool = false, url: URL?, lasts: Double) {
            self.intro = intro
            self.record = record
            self.text = text
            self.clip = clip
            self.pages = pages
            self.voiced = voiced
            self.url = url
            self.lasts = lasts
        }
    }

    private var blinker: Mascot.Blinker
    /// The expression that shows.
    private var shown = MascotFaceShown(face: .calm, cheek: false)
    /// What starts when the motion staged last does (a line, a cue).
    private var begin: (() -> Void)?
    private var speech: Speech?
    /// Her voice sounds with the speech now.
    private var audible = false
    /// It has been heard since it was last started; how far it has got (s) and when it last moved on.
    private var heard = false
    private var soundAt = 0.0
    private var movedAt = 0.0
    /// Her clip is loaded for a line that waits for her body.
    private var prepared = false
    /// Her tap memory lives for the app session, not for one director: she leaves and comes
    /// back (a timer surface, the hide button, a narrow window) without replaying the day's
    /// special rows (they play once a session; Android keeps the stage, the
    /// desktop a module).
    private static var sessionMemory: MascotTapMemory?
    private var memory: MascotTapMemory {
        get { Self.sessionMemory ?? MascotTapMemory() }
        set { Self.sessionMemory = newValue }
    }
    /// She has greeted in this process, or did something else first: a hello after that comes too late.
    private static var greeted = false
    /// Start a fresh session with the greeting still pending.
    static func resetSession(greeted: Bool = true) {
        Self.greeted = greeted
        sessionMemory = nil
        guideStaged = nil
        guideVoiced = nil
    }
    private var page = -1
    /// Her clock when she paused or a sheet hid her whole (nil: running).
    private var stoppedAt: Double?
    /// She stands on her calm idle behind the sheet that hides her whole.
    private var rested = false
    /// The face her spoken line shows now (one that follows at once and has none keeps it).
    private var lineFace: MascotFaceShown?
    /// The wizard step's line (it shows the whole step): its face.
    private var stepFace: MascotFaceShown?
    private var lastStep: String?
    /// The key of the guide step's line.
    private var guideLine = ""
    /// Each staging of a guide step (identity): the cue that plays and the one that played.
    private final class StepToken {}
    private var stepToken: StepToken?
    private var stepCueOwner: StepToken?
    private var stepVoiced: StepToken?
    /// The guide bubble's typing: its length (MascotTalk) and start on her clock (nil: shown whole).
    private var talk: (len: Int, at: Double)?
    /// The last guide `run:step` staged in this process: a remounted guide never stages or
    /// voices a step again.
    private static var guideStaged: String?
    /// The guide run whose greeting was spoken.
    private static var guideVoiced: Int?
    /// The finger or pointer, for her gaze (box fractions, when, a counter).
    private var pointer: (x: Double, y: Double, at: Double, seq: Int)?
    private var pointerSeq = 0
    private var pointerSeen = -1
    /// When the pending wake fires (clock ms; nil: none pending).
    private(set) var wakeDue: Double?
    /// The native scroll observer also reports the deceleration after finger lift.
    private var scrollingUntil = -Double.infinity
    /// The first queued edit borrows the idle wake. Receiving a topic can happen
    /// inside a model update, so only schedule here, never publish a bubble.
    var deferredIntro: (() -> Void)? {
        didSet { if idleArmed, !speaking, deferredIntro != nil { scheduleIdle() } }
    }
    private var lastIntro = -Double.infinity
    /// When her last line ended and the last interaction (MascotLineTiming).
    private var lastLineEnd: Double
    private var lastInteraction: Double
    /// She may say a line of her own (her idle line after a quiet half minute, her
    /// greeting): off during a Mac practice round or while the Mac app is inactive. Turning it on counts as an
    /// interaction, so her idle line waits a full half minute from then.
    var ownLines = false {
        didSet { if ownLines != oldValue { armIdle(fresh: true) } }
    }
    private var idleArmed = false

    init(manifest: MascotManifest, staging: MascotStaging?, base: URL, clock: @escaping () -> Double,
         wake: MascotWake, voice: MascotVoice, cueVoice: MascotVoice? = nil,
         idleWake: MascotWake? = nil, guided: Bool = false,
         rand: @escaping () -> Double = { Double.random(in: 0..<1) },
         calendar: @escaping () -> DateComponents = { Calendar.current.dateComponents([.month, .day, .hour], from: MascotMeasure.now()) }) {
        self.manifest = manifest
        self.staging = staging
        self.base = base
        self.clock = clock
        self.wake = wake
        self.idleWake = idleWake
        self.voice = voice
        self.cueVoice = cueVoice
        self.guided = guided
        self.rand = rand
        self.calendar = calendar
        if Self.sessionMemory == nil { Self.sessionMemory = MascotMeasure.startMemory() }
        let now = clock()
        blinker = Mascot.Blinker(now, rand)
        lastLineEnd = now
        lastInteraction = now
    }

    /// Her body is ready to draw: she starts (or shows the paused picture).
    func attach(_ painter: MascotPainter, staging: MascotStaging? = nil) {
        if let staging { self.staging = staging }
        self.painter = painter
        // One picture for a stage that arrives paused.
        if paused { _ = frame(stoppedAt ?? clock()) } else { schedule() }
        armIdle(fresh: true)
    }

    /// Stops everything: no wake, no voice, no line (she is going away).
    func detach() {
        cancelWake()
        deferredIntro = nil
        idleWake?.cancel()
        idleArmed = false
        stopVoice()
        stopCue()
        begin = nil
        speech = nil
        painter = nil
        speaking = false
    }

    func setPaused(_ on: Bool) {
        guard on != paused else { return }
        paused = on
        if on {
            // She stays exactly where she was: the last picture stays, nothing fades, the clocks stop.
            stopClock()
            if let sp = speech, !sp.begun {
                // Nothing of it was seen or heard: it is not said later, and the end clip it waited for is over too.
                endSpeech()
                rest()
            }
            voice.pause()
            prepared = false
            if cueAt != nil { cueVoice?.pause() }
        } else {
            schedule()
        }
        armIdle(fresh: !on)
    }

    private func stopClock() {
        cancelWake()
        if stoppedAt == nil { stoppedAt = clock() }
    }

    /// She carries on once nothing stops her: every clock moves on by the time she stood still
    /// (a line, a blink and her gaze go on from the same instant).
    private func startClock() {
        guard !paused, let at = stoppedAt else { return }
        let gap = clock() - at
        stoppedAt = nil
        rested = false
        speech?.startedAt += gap
        movedAt += gap
        painter?.shift(gap)
        blinker.shift(gap)
        if let pt = pointer { pointer = (pt.x, pt.y, pt.at + gap, pt.seq) }
        if audible { voice.resume() }
        if let at = cueAt {
            cueAt = at + gap
            cueVoice?.resume()
        }
        schedule()
    }

    /// A sheet or menu opened over her, also while she is paused: her line ends the ordinary way (nothing of
    /// it comes back) and her idle goes on behind it, looking ahead.
    func setCovered(_ on: Bool) {
        guard on != covered else { return }
        covered = on
        if on {
            endSpeech()
            pointerLeft()
        }
        schedule()
        armIdle(fresh: !on)
    }

    func setReducedMotion(_ on: Bool) {
        guard on != reducedMotion else { return }
        reducedMotion = on
        if on {
            pointerLeft()
            // Nothing of the motion on stage is left for later.
            painter?.rest()
        }
        schedule()
    }

    /// Yield the players without changing her voice switch. While paused the
    /// subtitle clock is frozen too, and resume will shift it by the full gap.
    func silenceCurrentLine() {
        speech?.voiced = false
        // A cue still to come; a line that waits goes on as text.
        if speech?.begun != false { begin = nil }
        stopSounds()
    }

    private func stopSounds() {
        stopCue()
        if prepared { stopVoice() }
        guard audible else { return }
        let now = stoppedAt ?? clock()
        if let sp = speech, sp.begun { sp.startedAt = now - speechT(now) * 1000 }
        stopVoice()
        textAlone(now)
        schedule()
    }

    /// Her voice toggle: off stops her voice and keeps the subtitles on the clip's clock; on picks the line up where it is.
    func setVoice(_ on: Bool) {
        guard on != voiceOn else { return }
        voiceOn = on
        if !on { return stopSounds() }
        guard let sp = speech, sp.begun, sp.voiced, !sp.closed, !audible, !paused, let clip = sp.clip else { return }
        let t = speechT(clock())
        if t < clip.duration - 0.3 {
            startVoice(sp, from: t)
            schedule()
        }
    }

    /// A new request replaces the pending callback in place. Cancelling first
    /// would pause and restart a running display link on every external change.
    func schedule() {
        guard !paused else { return }
        if covered, !reducedMotion, concealed() {
            stopClock()
            rest()
            return armWake(after: Self.concealedLookMs, now: clock())
        }
        guard stoppedAt == nil else { return startClock() }
        let now = clock()
        let wait = frame(now)
        guard wait >= 0 else { return cancelWake() }
        armWake(after: wait, now: now, idle: painter?.idleCadence == true)
    }

    /// Hidden whole: the end of her last line and a blink half done are over, not kept for later.
    /// One picture of it, so the first glimpse of her shows nothing old.
    private func rest() {
        guard !rested, let at = stoppedAt else { return }
        rested = true
        painter?.rest()
        blinker.restart(at, rand)
        _ = frame(at)
    }

    private func armWake(after wait: Double, now: Double, idle: Bool = false) {
        wakeDue = now + wait
        let fps: Float? = wait <= Self.vsyncMs ? (idle ? 30 : 60) : nil
        wake.schedule(after: wait, fps: fps) { [weak self] in
            self?.wakeDue = nil
            self?.schedule()
        }
    }

    private func cancelWake() {
        guard wakeDue != nil else { return }
        wake.cancel()
        wakeDue = nil
    }

    private func showLine(_ text: String?) {
        if bubble != text { bubble = text }
    }

    /// Seconds into the current speech (her voice's clock while it plays).
    private func speechT(_ now: Double) -> Double {
        guard let sp = speech else { return 0 }
        if audible, heard, let t = voice.time { return t }
        return (now - sp.startedAt) / 1000
    }

    /// Her line's clock is its sound's: it begins when that is first heard and stands still when it stalls.
    private func followSound(_ now: Double) {
        guard audible, let sp = speech else { return }
        if let t = voice.time {
            if t > soundAt + 1e-3 {
                let firstHeard = !heard
                heard = true
                soundAt = t
                movedAt = now
                if firstHeard { beginPendingMotion(sp, at: now) }
            }
            if heard { sp.startedAt = now - soundAt * 1000 }
        } else if heard {
            return // Cut off (headphones pulled out): the clip's clock goes on in silence.
        }
        if now - movedAt >= (heard ? Self.stallMs : Self.lateMs) {
            stopVoice()
            textAlone(now)
        }
    }

    /// A line goes on without its sound: begun now, unless that had begun it.
    private func textAlone(_ now: Double) {
        if let sp = speech, !sp.begun, begin == nil {
            sp.startedAt = now
            beginPendingMotion(sp, at: now)
        }
    }

    /// Starts a voiced line's deferred motion on the exact frame its sound (or 1.5 s text fallback) begins.
    private func beginPendingMotion(_ sp: Speech, at now: Double) {
        guard let motion = sp.pendingMotion else { return }
        sp.pendingMotion = nil
        if !reducedMotion { painter?.stage(now: now, motion: motion) }
    }

    /// The cue's clock is its sound's too; one that never comes leaves her mouth to the typing.
    private func followCue(_ now: Double) {
        guard let at = cueAt, !cueHeard else { return }
        if let t = cueVoice?.time, t > 1e-3 {
            cueHeard = true
            cueAt = now - t * 1000
        } else if now - at >= Self.lateMs {
            cueOwner?.cued = false
            stepVoiced = nil
            stopCue()
        }
    }

    private func cueMouth(_ now: Double) -> Int {
        guard cueHeard, let at = cueAt else { return 0 }
        return Mascot.mouthAt(cueTrack, (now - at) / 1000)
    }

    /// Draws the picture for `now` if it changed; returns ms to the next wake (-1: none needed).
    private func frame(_ now: Double) -> Double {
        let p = painter
        guard p != nil || speech != nil else { return -1 }
        let rm = reducedMotion
        if !rm { p?.advance(now: now) }
        if begin != nil, !bodyBusy { runBegin() }
        followSound(now)
        followCue(now)
        var face = MascotFaceShown(face: .calm, cheek: false)
        var mouth = 0
        var wait = Double.infinity
        if let s = stepFace { face = s }
        // Closed first: her face and eyes are calm in the very picture her motion's end starts in.
        if let sp = speech, now - sp.startedAt >= sp.lasts { endSpeech() }
        if guided, speech == nil, !rm, lineRecord(guideLine).mouth == .talk, let tok = stepToken {
            // Her mouth on the step's line: the cue's track while it plays, at rest once it played,
            // else the guide's typing.
            if stepCueOwner === tok, let at = cueAt {
                // No wake past the cue's length: a player that never reports its end must not
                // hold her at 60 fps.
                mouth = cueMouth(now)
                if (now - at) / 1000 * Mascot.trackRate < Double(cueTrack.count) { wait = min(wait, Self.talkWakeMs) }
            } else if stepVoiced !== tok, let t = talk {
                let ms = MascotTalk.wholeMs(now - t.at)
                if ms < MascotTalk.endMs(t.len) {
                    mouth = MascotTalk.mouth(ms, t.len)
                    wait = min(wait, Self.talkWakeMs)
                }
            }
        }
        if let sp = speech {
            let t = sp.begun ? speechT(now) : 0
            let pg = sp.clip.map { Mascot.pageAt($0.turns, t) } ?? 0
            if sp.begun, pg != page {
                page = pg
                let text = sp.pages.isEmpty ? sp.text : sp.pages[min(pg, sp.pages.count - 1)]
                sp.pageLen = MascotTalk.length(text)
                sp.pageFrom = pg > 0 ? sp.clip.map { $0.turns[pg - 1] } ?? 0 : 0
                showLine(text)
            }
            // The player's end sends her home; the clip's clock does when nothing plays.
            if let clip = sp.clip, t >= clip.duration, !audible || voice.time == nil { goHome(sp) }
            if sp.begun, !sp.closed {
                face = sp.record.shownFace ?? lineFace ?? face
                lineFace = face
            }
            // The page types out from its start; a press or Reduce Motion shows it whole.
            let ms = MascotTalk.wholeMs((t - sp.pageFrom) * 1000)
            let whole = rm || sp.skipped == pg
            let n = whole ? sp.pageLen : MascotTalk.revealCount(ms, sp.pageLen)
            if sp.begun, typed.count != n { typed.count = n }
            // Her mouth: with her voice while it plays; on a voiced line with its cue
            // (then at rest); else with the typing (never "shut").
            if sp.begun, !rm, !sp.closed, sp.record.mouth == .talk {
                if let clip = sp.clip, audible {
                    mouth = heard ? Mascot.mouthAt(clip.track, t) : 0
                } else if sp.cued || cueOwner === sp {
                    if cueOwner === sp { mouth = cueMouth(now) }
                } else if !whole {
                    mouth = MascotTalk.mouth(ms, sp.pageLen)
                }
            }
        }
        // Her expression and her body change together: while the intro of a line that is over
        // still plays, its expression stays.
        if !rm, p?.held == true {
            face = shown
        } else if face != shown {
            shown = face
            blinker.restart(now, rand)
        }
        var phase = 0
        if !rm {
            blinker.update(now, rand)
            phase = blinker.phase(now)
            wait = min(wait, phase == 0 ? blinker.due - now : 25)
            if let pt = pointer {
                if now - pt.at > Self.gazeIdleMs {
                    pointer = nil
                    p?.look(nil)
                } else if pt.seq != pointerSeen {
                    pointerSeen = pt.seq
                    p?.look((pt.x, pt.y))
                }
            }
        }
        let picture = MascotFaceFrame(face: face.face, cheek: face.cheek, blink: phase, mouth: mouth)
        let body = p?.draw(now: now, face: picture, still: rm, scrolling: now < scrollingUntil) ?? -1
        if body >= 0 { wait = min(wait, body) }
        if speech != nil { wait = min(wait, rm ? 100 : Self.talkWakeMs) }
        return wait == .infinity ? -1 : wait
    }

    /// Her part of a line is over, once: her motion ends and her face is calm with it.
    private func goHome(_ sp: Speech) {
        guard !sp.closed else { return }
        sp.closed = true
        lineFace = nil
        painter?.release(now: stoppedAt ?? clock())
    }

    /// The bubble closes, and she goes home unless her recording's end sent her already. `next`: a
    /// line follows at once. Its motion follows the one on stage with no idle between, and one
    /// without a face keeps this one.
    func endSpeech(next: Bool = false) {
        if let sp = speech {
            if !next { goHome(sp) }
            lastLineEnd = stoppedAt ?? clock()
        }
        speech = nil
        begin = nil
        page = -1
        typed.count = 0
        stopVoice()
        stopCue()
        showLine(nil)
        speaking = false
        if idleArmed, deferredIntro != nil { scheduleIdle() }
    }

    /// What was on stage still comes to its end (Reduce Motion: no body to wait for).
    private var bodyBusy: Bool { !reducedMotion && painter?.waiting == true }

    private func runBegin() {
        let start = begin
        begin = nil
        start?()
    }

    /// A line's record: its motion staged now (none under Reduce Motion); `then` runs as it begins.
    private func stageMotion(_ r: MascotStageRecord, then: (() -> Void)? = nil) {
        if !reducedMotion { painter?.stage(now: clock(), motion: r.motion) }
        begin = then
        if !bodyBusy { runBegin() }
    }

    private func lineRecord(_ key: String) -> MascotStageRecord {
        staging?.lines[key] ?? .unstaged
    }

    private func startVoice(_ sp: Speech, from offset: Double) {
        guard let url = sp.url else { return }
        cueVoice?.hush()
        let ok = voice.play(url, from: offset) { [weak self, weak sp] in
            // Hold the last page a moment after her voice ends.
            guard let self, let sp else { return }
            if self.speech === sp {
                // (Over before a picture saw it sound.)
                if !sp.begun { sp.startedAt = self.clock() - (sp.clip?.duration ?? 0) * 1000 }
                sp.lasts = (self.stoppedAt ?? self.clock()) - sp.startedAt + Self.lingerMs
                self.stopVoice()
                self.goHome(sp)
                self.schedule()
            }
        }
        audible = ok
        prepared = false
        heard = false
        soundAt = offset
        movedAt = clock()
        // No playback: subtitles alone, on the clip's clock.
        if !ok { textAlone(clock()) }
        if ok, let file = sp.url?.deletingPathExtension().lastPathComponent { MascotMeasure.said(file, "line") }
    }

    private func stopVoice() {
        if audible || prepared { voice.stop() }
        audible = false
        prepared = false
    }

    /// The cue voicing `sp`'s opening (an unvoiced line whose record names one, her voice on).
    private func startCue(_ sp: Speech, _ utter: String) {
        guard voiceOn, let cv = cueVoice, let id = MascotVoiceRules.cueClip(manifest.clips, utter), let clip = manifest.clipById[id] else { return }
        stopCue()
        voice.hush()
        let ok = cv.play(base.appendingPathComponent(clip.file), from: 0) { [weak self, weak sp] in
            guard let self, let sp, self.cueOwner === sp else { return }
            self.cueAt = nil
            self.cueOwner = nil
            self.schedule()
        }
        guard ok else { return }
        MascotMeasure.said(id, "cue")
        cueOwner = sp
        cueTrack = clip.track
        cueAt = clock()
        cueHeard = false
        sp.cued = true
    }

    private func stopCue() {
        if cueAt != nil { cueVoice?.stop() }
        cueAt = nil
        cueOwner = nil
        stepCueOwner = nil
    }

    /// A new line, over whatever she said: a recording waits for her body, unless its moment is `now`; a text never does.
    private func speak(_ sp: Speech, now: Bool = false) {
        guard now ? callable : present else { return }
        endSpeech(next: true)
        Self.greeted = true
        speech = sp
        speaking = true
        let start = { [weak self, weak sp] in
            guard let self, let sp else { return }
            // A voiced line begins with its sound (`followSound`), a text now.
            if sp.voiced, self.voiceOn, sp.url != nil { self.startVoice(sp, from: 0) } else { sp.startedAt = self.clock() }
        }
        if sp.clip == nil {
            // Text-only line: cuts at once to its own single face and motion in
            // the frame its text appears, also when interrupting another line.
            begin = nil
            sp.startedAt = clock()
            if !reducedMotion { painter?.cut(now: clock(), motion: sp.record.motion) }
            if let cue = sp.record.cue { startCue(sp, cue) }
        } else if now {
            if sp.voiced, voiceOn, sp.url != nil {
                // Immediate audio request, but motion, face and bubble start together
                // at first sound or at the 1.5 s text fallback.
                sp.pendingMotion = sp.record.motion
                if !reducedMotion, painter?.moving == true { painter?.release(now: clock()) }
                start()
            } else {
                start()
                stageMotion(sp.record, then: sp.record.cue.map { cue in { [weak self, weak sp] in
                    if let self, let sp { self.startCue(sp, cue) }
                } })
            }
        } else if sp.voiced, voiceOn, sp.url != nil {
            // Voiced recording: keep her idle until sound is actually heard (or
            // the 1.5 s limit falls back to text); let any previous motion finish first.
            sp.pendingMotion = sp.record.motion
            if !reducedMotion, painter?.moving == true { painter?.release(now: clock()) }
            begin = start
            if !bodyBusy {
                runBegin()
            } else if let url = sp.url {
                voice.prepare(url)
                prepared = true
            }
        } else {
            stageMotion(sp.record, then: start)
        }
        schedule()
    }

    /// One of her recorded lines by clip id, with her voice when it is on (`record`: staged as
    /// another line, her arrival for a greeting; `voiced` false: subtitles only; `now`: its moment is now, her body follows).
    func say(_ id: String, record: MascotStageRecord? = nil, voiced: Bool = true, now: Bool = false) {
        guard let clip = manifest.clipById[id] else { return }
        let pages = clip.pages[locale] ?? clip.pages["en"] ?? []
        speak(
            Speech(
                intro: false, record: record ?? staging?.clips[id] ?? .unstaged, text: pages.first ?? "", clip: clip, pages: pages,
                voiced: voiced, url: base.appendingPathComponent(clip.file), lasts: clip.duration * 1000 + Self.lingerMs
            ),
            now: now
        )
    }

    /// Her arrival greeting for `hour` (`idleFired`: once a session, the first time she is free), staged as her
    /// arrival; returns whether she greeted (never while her own lines are off).
    @discardableResult
    func greet(hour: Int) -> Bool {
        guard !guided, ownLines, present, let id = MascotVoiceRules.greeting(manifest.clips, hour: hour) else { return false }
        var arrival = staging?.arrival
        arrival?.fadeIn = false
        // Unprompted: while her calls count as silenced (iOS `.playback`, which ignores the
        // silent switch) she greets in text only.
        say(id, record: arrival, voiced: !silenced())
        return true
    }

    /// The start call at the real battle's start (the host checked the moment); `day`: the local
    /// day number. One she cannot say at that moment is dropped (`speak`).
    func call(day: Int64) {
        guard !guided, let id = MascotVoiceRules.call(manifest.clips, moment: MascotVoiceRules.callStart, seed: day) else { return }
        say(id, now: true)
    }

    /// A tap at a point of her box (fractions, y down): the line her region and the local time pick
    /// (returned: its clip id, nil when none fits).
    @discardableResult
    func tap(x: Double, y: Double) -> String? {
        guard !guided, present else { return nil }
        // Ignore taps during intro and end clips.
        guard reducedMotion || painter?.open == true else { return nil }
        let wx = manifest.viewX + x * manifest.viewW
        let wy = manifest.viewY + (1 - y) * manifest.viewH
        let c = calendar()
        let picked = Mascot.chooseLine(
            manifest.clips, region: Mascot.regionAt(wx, wy), month: c.month ?? 1, day: c.day ?? 1, hour: c.hour ?? 12,
            memory: memory, rand: rand
        )
        memory = picked.memory
        if let id = picked.id { say(id) }
        return picked.id
    }

    /// A feature intro (text only), at most one per cooldown and never over a line. Returns whether she shows it.
    @discardableResult
    func intro(_ topic: MascotTopic, text: String) -> Bool {
        let now = clock()
        guard !guided, present, !speaking, now - lastIntro >= Self.introCooldownMs else { return false }
        lastIntro = now
        let sp = Speech(
            intro: true, record: lineRecord("mascot_intro_\(topic.rawValue)"), text: text, clip: nil, pages: [text],
            url: nil, lasts: Double(Mascot.introMs(text))
        )
        sp.introKey = "mascot_intro_\(topic.rawValue)"
        speak(sp)
        return true
    }

    /**
     * A wizard step is on the page: its line shows for the whole step, so its face holds
     * and its motion loops until the next step. Staged once per `run:step` (a remount never
     * stages it again). In guide mode a record naming a cue (the first step's only) plays
     * it at the line's start under her voice switch, once per run: her mouth follows the cue,
     * then rests; every other step's mouth follows the typing, and so does the first
     * step's after a Back.
     */
    func step(_ step: String, lineKey: String, run: Int = 0) {
        let r = lineRecord(lineKey)
        guideLine = lineKey
        if guided {
            stepFace = r.face.map { MascotFaceShown(face: $0, cheek: r.cheek) }
            let key = "\(run):\(step)"
            guard key != Self.guideStaged else { return schedule() }
            Self.guideStaged = key
            stepToken = StepToken()
            stepVoiced = nil
            stopCue()
            begin = nil
            if !reducedMotion { painter?.cut(now: clock(), motion: r.motion) }
            if let cue = r.cue, Self.guideVoiced != run, startStepCue(cue) {
                Self.guideVoiced = run
            }
            schedule()
            return
        }
        if let f = r.face { stepFace = MascotFaceShown(face: f, cheek: r.cheek) }
        guard step != lastStep else { return }
        lastStep = step
        if speech != nil { return }
        if !reducedMotion { painter?.cut(now: clock(), motion: r.motion) }
        schedule()
    }

    /// The guide bubble's typing: `len` characters from `at` (her clock, ms); nil = shown whole.
    func guideTalk(len: Int, at: Double?) {
        let next = at.map { (len, $0) }
        guard next?.0 != talk?.len || next?.1 != talk?.at else { return }
        talk = next
        schedule()
    }

    private func startStepCue(_ utter: String) -> Bool {
        guard voiceOn, !paused, !silenced(), let cv = cueVoice, let id = MascotVoiceRules.cueClip(manifest.clips, utter),
              let clip = manifest.clipById[id] else { return false }
        let tok = stepToken
        voice.hush()
        let ok = cv.play(base.appendingPathComponent(clip.file), from: 0) { [weak self] in
            guard let self, self.stepCueOwner === tok, tok != nil else { return }
            self.cueAt = nil
            self.stepCueOwner = nil
            self.schedule()
        }
        guard ok else { return false }
        MascotMeasure.said(id, "cue")
        stepCueOwner = tok
        stepVoiced = tok
        cueTrack = clip.track
        cueAt = clock()
        cueHeard = false
        return true
    }

    /// A press anywhere (not consumed): the page being typed shows whole.
    func press() {
        guard let sp = speech, typed.count < sp.pageLen else { return }
        sp.skipped = page
        schedule()
    }

    /// A finger or pointer moved (a point in her box, fractions, y down). Coalesced: it
    /// stores the newest point, and her next frame reads it. A finger reports up to 120
    /// times a second, inside the scroll's own event handling: nothing is drawn here, and
    /// the wake is touched only when no frame is due within a display frame already (her
    /// loop wakes every frame or two while she moves), never per event.
    func pointerMoved(x: Double, y: Double) {
        guard !reducedMotion, !covered, stoppedAt == nil else { return }
        pointerSeq += 1
        let now = clock()
        pointer = (x, y, now, pointerSeq)
        if let due = wakeDue, due <= now + Self.vsyncMs { return }
        armWake(after: Self.gazeFrameMs, now: now)
    }

    /// Input only updates the deadline: while a scroll runs, her eyes following the finger
    /// do not raise the picture rate (the page owns those frames).
    func scrolled() {
        guard !paused, !reducedMotion else { return }
        scrollingUntil = clock() + Self.scrollTailMs
    }

    /// The pointer left the window: she looks ahead again.
    func pointerLeft() {
        pointer = nil
        painter?.look(nil)
    }

    /// Setup interactions postpone the idle line. The listeners only store a
    /// timestamp so scrolling leaves the current bubble visible.
    func interacted() {
        lastInteraction = clock()
    }

    /// The line on show in the new language, on the same page.
    private func relocalize() {
        guard let sp = speech else { return }
        if let clip = sp.clip {
            sp.pages = clip.pages[locale] ?? clip.pages["en"] ?? sp.pages
            sp.text = sp.pages.first ?? sp.text
        } else if let key = sp.introKey, let text = translate?(key) {
            sp.text = text
            sp.pages = [text]
        } else {
            return
        }
        guard sp.begun else { return }
        let pg = max(0, page)
        let text = sp.pages.isEmpty ? sp.text : sp.pages[min(pg, sp.pages.count - 1)]
        sp.pageLen = MascotTalk.length(text)
        showLine(text)
        schedule()
    }

    // MARK: Her idle line

    /// One timer, re-armed only when it fires (and when the conditions change);
    /// `fresh` counts now as an interaction (she was away or quiet by rule).
    private func armIdle(fresh: Bool) {
        let on = ownLines && !guided && present && idleWake != nil
        guard on else {
            if idleArmed { idleWake?.cancel() }
            idleArmed = false
            return
        }
        if fresh { lastInteraction = max(lastInteraction, clock()) }
        scheduleIdle()
    }

    private func scheduleIdle() {
        guard let idleWake else { return }
        let introducing = deferredIntro != nil && !speaking
        let greeting = !Self.greeted && !speaking
        let due = introducing
            ? lastIntro + Self.introCooldownMs
            : greeting ? 0 : MascotLineTiming.idleLineAt(lastInteraction: lastInteraction, lastLineEnd: lastLineEnd)
        idleArmed = true
        idleWake.schedule(after: max(introducing || greeting ? 50 : 250, due - clock()), fps: nil) { [weak self] in self?.idleFired() }
    }

    private func idleFired() {
        guard idleArmed, ownLines, !guided, present else { return }
        let now = clock()
        let due = MascotLineTiming.idleLineAt(lastInteraction: lastInteraction, lastLineEnd: lastLineEnd)
        if speech == nil, let show = deferredIntro {
            if now - lastIntro >= Self.introCooldownMs { show() }
            scheduleIdle()
            return
        }
        if speech == nil, !Self.greeted {
            if !dragging() {
                Self.greeted = true
                greet(hour: calendar().hour ?? 12)
            }
            scheduleIdle()
            return
        }
        if speech == nil, now >= due {
            // Picked as a tap on her body would pick it.
            let c = calendar()
            let picked = Mascot.chooseLine(
                manifest.clips, region: .body, month: c.month ?? 1, day: c.day ?? 1, hour: c.hour ?? 12,
                memory: memory, rand: rand
            )
            memory = picked.memory
            if let id = picked.id { say(id, voiced: !silenced()) } else { lastLineEnd = now }
        }
        scheduleIdle()
    }
}
