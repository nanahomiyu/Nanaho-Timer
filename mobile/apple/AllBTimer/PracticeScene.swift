import Foundation

/// What the practice battle scene shows, as a pure function of the round's
/// events and one elapsed instant (true synced clock, ms since the round
/// started). The views draw it without reading a clock, so the same instant
/// and events always produce the same picture. Constants match `PracticeScene.kt`.
///
/// The hand and the feedback share the round clock. No view or published
/// state changes on a frame.
final class PracticeScene {
    private(set) var hand = PracticeHandMotion()

    /// The one judgement on stage: the centre word (its text drawn once by
    /// the view, keyed by `serial`) and the ring burst from the tapped card.
    /// A new event replaces the current one at once.
    final class Feedback {
        var slot: Float = 2
        /// Element of the used card (the burst colour), -1 for none (grey).
        var element = -1
        var title = ""
        var detail: String?
        /// 0 perfect, 1 great, 2 close, 3 missed, 4 no call (stray), 5 cards resting.
        var tone = 0
        var at: Int64 = .min
        var serial = 0
    }

    static let handSize = PracticeHandMotion.size
    static let chips = 3
    /// Feedback state lasts this long after the event (word and burst end by 720 ms).
    static let feedbackMs: Int64 = 760
    static let wordMs: Int64 = 700
    /// The CALL plate: up by 160 ms, still, then out from 1740 on.
    static let callDurationMs: Int64 = 2_000
    static let callInMs: Int64 = 160
    static let callOutMs: Int64 = 1_740
    /// A new call in the chat line rises into its place.
    static let chatMs: Int64 = 250
    /// The score bar follows its figures half a second later.
    static let shareDelayMs: Int64 = 500
    static let shareMs: Int64 = 470
    static let seamMs: Int64 = 1_000
    static let countdownMs: Int64 = 3_000
    static let enterMs: Int64 = 500
    static let enterStepMs: Int64 = 60
    static let bannerMs: Int64 = 900
    static let bannerGo = 10
    static let bannerTime = 11

    // Calls: the open (or last) call and the last three closed ones.
    private(set) var callLabel = -1
    private(set) var callOpen = false
    private(set) var callAt: Int64 = .min
    /// Bumped on every call change (the view redraws the plate then, not per frame).
    private(set) var callGeneration = 0
    private(set) var chipLabels = [Int](repeating: 0, count: PracticeScene.chips)
    /// Judgement per chip: 0 perfect, 1 great, 2 good, 3 miss, 4 row resting.
    private(set) var chipMarks = [Int](repeating: 0, count: PracticeScene.chips)
    private(set) var chipCount = 0
    private(set) var chipGeneration = 0

    let feedback = Feedback()
    private var feedbackSerials = 0

    /// In-window hits in a row (the core's, spec 14.9).
    private(set) var streak = 0

    // Totals for the HUD (the round's running count).
    private(set) var score = 0
    private(set) var par = 0
    private var shareFrom: Float = 0.5
    private var shareTo: Float = 0.5
    private var shareAt: Int64 = .min
    var hits = 0
    var closed = 0
    /// The in-window gauge's ring: the share of closed calls hit in the window (web `hits / calls`).
    var gaugeFill: Double { closed <= 0 ? 0 : min(max(Double(hits) / Double(closed), 0), 1) }
    var sessionMs: Int64 = 180_000

    /// Elapsed instant the round finished (the "Time" banner), or `.min`.
    var finishedAt: Int64 = .min

    /// Reduced motion: instant hand changes, steady rings (the sweep stays: it is information).
    var reducedMotion = false {
        didSet { if reducedMotion { hand.settle() } }
    }

    /// A fresh hand of five at round start.
    func reset(kinds: [Int], rings: [Bool], sessionMs: Int64) {
        hand = PracticeHandMotion((kinds, rings))
        callLabel = -1
        callOpen = false
        callAt = .min
        callGeneration += 1
        chipCount = 0
        chipGeneration &+= 1
        feedback.at = .min
        streak = 0
        score = 0
        par = 0
        shareFrom = 0.5
        shareTo = 0.5
        shareAt = .min
        hits = 0
        closed = 0
        finishedAt = .min
        goUntil = Self.bannerMs
        self.sessionMs = sessionMs
    }

    func use(slot: Int, at ms: Int64, nextHand: PracticeHandMotion.Hand, unlock: Int64) {
        hand.use(slot: slot, at: ms, nextHand: nextHand, unlock: unlock, reduced: reducedMotion)
    }

    /// Input and VoiceOver always address the core's current slots.
    func cardAt(_ slot: Int) -> (kind: Int, ringed: Bool)? {
        guard hand.nextHand.kinds.indices.contains(slot) else { return nil }
        return (hand.nextHand.kinds[slot], hand.nextHand.rings[slot])
    }

    func call(label: Int, at: Int64) {
        callLabel = label
        callOpen = true
        callAt = at
        if feedback.at != .min, feedback.at <= at {
            feedback.at = .min
        }
        callGeneration += 1
    }

    /// A call closed: `mark` 0 perfect, 1 great, 2 good, 3 miss, 4 row resting.
    func closeCall(label: Int, mark: Int) {
        callOpen = false
        callGeneration += 1
        var i = Self.chips - 1
        while i > 0 {
            chipLabels[i] = chipLabels[i - 1]
            chipMarks[i] = chipMarks[i - 1]
            i -= 1
        }
        chipLabels[0] = label
        chipMarks[0] = mark
        chipGeneration &+= 1
        chipCount = min(Self.chips, chipCount + 1)
    }

    /// A judgement, stray tap or expired call at `at`: the centre word, the
    /// burst from `slot` in element `element` (-1 grey).
    func judge(slot: Int, element: Int, title: String, detail: String?, tone: Int, at: Int64) {
        let f = feedback
        f.slot = Float(slot)
        f.element = element
        f.title = title
        f.detail = detail
        f.tone = tone
        f.at = at
        feedbackSerials += 1
        f.serial = feedbackSerials
        goUntil = min(goUntil, at)
    }

    /// Lit segments of the five-segment streak ring for `n` (a full ring starts over at the sixth hit).
    static func streakLit(_ n: Int) -> Int { n <= 0 ? 0 : (n - 1) % 5 + 1 }

    /// Adopts the core's streak.
    func setStreak(_ n: Int) { streak = n }

    /// New totals at `at`: the figures change at once, the bar follows.
    func setTotals(score: Int, par: Int, at: Int64) {
        guard score != self.score || par != self.par else { return }
        shareFrom = share(at)
        self.score = score
        self.par = par
        shareTo = score + par == 0 ? 0.5 : Float(score) / Float(score + par)
        shareAt = at
    }

    /// Our part of the score bar at `e`, 0 to 1.
    func share(_ e: Int64) -> Float {
        if reducedMotion || shareAt == .min || e >= shareAt + Self.shareDelayMs + Self.shareMs { return shareTo }
        let t = Float(e - shareAt - Self.shareDelayMs) / Float(Self.shareMs)
        return Self.lerp(shareFrom, shareTo, Self.bezier(t, 0.65, 0, 0.35, 1))
    }

    /// How far the seam's second has run at `e` (its glow and the sparks' drift), or -1 at rest.
    private func seam(_ e: Int64) -> Float {
        if reducedMotion || shareAt == .min { return -1 }
        let age = e - shareAt - Self.shareDelayMs
        return age > 0 && age < Self.seamMs ? Float(age) / Float(Self.seamMs) : -1
    }

    /// The white glow at the seam: up in 167, down in 833.
    func seamGlow(_ e: Int64) -> Float {
        let t = seam(e)
        return t < 0 ? 0 : (t < 0.167 ? t / 0.167 : (1 - t) / 0.833)
    }

    /// The square sparks at `e`: (way from the seam in canvas units, opacity). They drift
    /// away and come back out of it: they end where they started.
    func sparks(_ e: Int64) -> (dx: Float, alpha: Float) {
        let t = seam(e)
        if t < 0 { return (0, 1) }
        return t < 0.5 ? (30 * t, 1 - 2 * t) : (30 * t - 30, 2 * t - 1)
    }

    /// The HUD coming up under the countdown at `e`, 0 to 1: `step` 0 the plates, 1 to 5 the cards.
    func enter(_ e: Int64, step: Int) -> Float {
        if reducedMotion { return 1 }
        return Self.easeOutQuad(Float(e + Self.countdownMs - Int64(step) * Self.enterStepMs) / Float(Self.enterMs))
    }

    /// The chat line's newest message at `e`: 0 = 10 units below and clear, 1 = in its place.
    func chatRise(_ e: Int64) -> Float {
        if reducedMotion || callAt == .min { return 1 }
        return Self.easeOutQuad(Float(e - callAt) / Float(Self.chatMs))
    }

    /// The round clock beside MENU in whole seconds: counts down the chosen
    /// length, and reads 0 once the round is finished (the core finishes when
    /// no further call fits, up to about 5 s early).
    static func roundClockSeconds(sessionMs: Int64, elapsed e: Int64, finished: Bool) -> Int64 {
        finished ? 0 : (max(sessionMs - max(0, e), 0) + 999) / 1000
    }

    // MARK: Queries per frame

    // MARK: Feedback, fractions of each part's own length

    /// Feedback age at `e`, or -1 when none is showing.
    @inline(__always) func feedbackAge(_ e: Int64) -> Int64 {
        let at = feedback.at
        if at == .min || e < at || e - at >= Self.feedbackMs { return -1 }
        return e - at
    }

    /// The centre word at `e`: (opacity, translateY pt, scale). Never drawn
    /// once the round is finished (the Time banner owns the centre).
    func word(_ e: Int64) -> (alpha: Float, dy: Float, scale: Float) {
        let age = feedbackAge(e)
        if age < 0 || age >= Self.wordMs || (finishedAt != .min && e >= finishedAt) { return (0, 0, 1) }
        let t = Float(age) / Float(Self.wordMs)
        if reducedMotion {
            let a: Float = t < 0.12 ? t / 0.12 : (t < 0.74 ? 1 : (1 - t) / 0.26)
            return (a, 0, 1)
        }
        // `pr-word`, ease-out per segment: opacity 0 -> 1 (13 %) held to 74 % -> 0;
        // scale 0.92 -> 1.06 (13 %) -> 1 (23 %); translateY +10 -> 0 (13 %), held, -> -8.
        if t < 0.13 {
            let k = Self.easeOutCss(t / 0.13)
            return (k, Self.lerp(10, 0, k), Self.lerp(0.92, 1.06, k))
        }
        if t < 0.23 { return (1, 0, Self.lerp(1.06, 1, Self.easeOutCss((t - 0.13) / 0.10))) }
        if t < 0.74 { return (1, 0, 1) }
        let k = Self.easeOutCss((t - 0.74) / 0.26)
        return (1 - k, -8 * k, 1)
    }

    /// One burst ring at `e`: (opacity, scale), opacity 0 when not showing.
    /// `ring` 0 the first ring (every tap), 1 the second (hits only). An
    /// expired call has no tapped card, so no burst.
    func burstRing(_ ring: Int, _ e: Int64) -> (alpha: Float, scale: Float) {
        let age = feedbackAge(e)
        if age < 0 || feedback.element < 0 { return (0, 1) }
        let hit = feedback.tone < 3
        if reducedMotion {
            if ring != 0 { return (0, 1) }
            let t = Float(age) / 420
            if t >= 1 { return (0, 1) }
            return (t < 0.12 ? t / 0.12 : (t < 0.74 ? 1 : (1 - t) / 0.26), 1)
        }
        if !hit {
            if ring != 0 { return (0, 1) }
            let t = Float(age) / 320
            if t >= 1 { return (0, 1) }
            let k = Self.easeOutCss(t)
            return (0.7 * (1 - k), 1 + 0.5 * k)
        }
        let start: Int64 = ring == 0 ? 0 : 70
        let dur: Float = ring == 0 ? 420 : 480
        if age < start { return (0, 1) }
        let t = Float(age - start) / dur
        if t >= 1 { return (0, 1) }
        let k = Self.burstCurve(t)
        return ring == 0 ? (0.95 * (1 - k), 0.9 + 1.0 * k) : (0.8 * (1 - k), 1 + 1.4 * k)
    }

    /// The Perfect-only glint at `e`: (opacity, scale) over 260 ms ease-out.
    func glint(_ e: Int64) -> (alpha: Float, scale: Float) {
        let age = feedbackAge(e)
        if age < 0 || reducedMotion || feedback.tone != 0 || age >= 260 { return (0, 1) }
        let t = Float(age) / 260
        let k = Self.easeOutCss(t)
        let a: Float = t < 0.35 ? 0.95 * Self.easeOutCss(t / 0.35) : 0.95 * (1 - Self.easeOutCss((t - 0.35) / 0.65))
        return (a, 0.5 + 1.0 * k)
    }

    @inline(__always) static func lerp(_ a: Float, _ b: Float, _ k: Float) -> Float { a + (b - a) * k }

    /// The call occupies the centre briefly, then stays in chat.
    func callAge(_ e: Int64) -> Int64? {
        guard callOpen, callAt != .min, e >= callAt,
              finishedAt == .min || e < finishedAt else { return nil }
        let age = e - callAt
        return age < Self.callDurationMs ? age : nil
    }

    /// The CALL plate at `e`: (opacity, way up in shares of its height). Still under reduced motion.
    func callLook(_ e: Int64) -> (alpha: Float, dy: Float) {
        guard let age = callAge(e) else { return (0, 0) }
        if reducedMotion { return (1, 0) }
        if age < Self.callInMs {
            let k = Self.easeOutCss(Float(age) / Float(Self.callInMs))
            return (k, 0.06 * (1 - k))
        }
        if age <= Self.callOutMs { return (1, 0) }
        let k = Self.easeOutCss(Float(age - Self.callOutMs) / Float(Self.callDurationMs - Self.callOutMs))
        return (1 - k, -0.06 * k)
    }

    func frameRate(_ e: Int64, effects: Bool) -> Float {
        if effects || banner(e) != 0 || fastMotion(e) { return 60 }
        return hand.resting(e) ? 30 : 0
    }

    func rowMoving(_ e: Int64) -> Bool { hand.resting(e) || fastMotion(e) }

    private func fastMotion(_ e: Int64) -> Bool {
        if hand.inTransition(e) || feedbackAge(e) >= 0 { return true }
        if reducedMotion { return false }
        if e < Self.enterMs + Int64(PracticeHandMotion.size) * Self.enterStepMs - Self.countdownMs { return true }
        if callAt != .min, e >= callAt, e < callAt + Self.chatMs { return true }
        if let age = callAge(e), age > Self.callOutMs { return true }
        return shareAt != .min && e >= shareAt + Self.shareDelayMs && e < shareAt + Self.shareDelayMs + Self.seamMs
    }

    /// The next instant something starts to move by itself, or `Int64.max`: the frames sleep until then.
    func nextMotion(_ e: Int64) -> Int64 {
        var next = Int64.max
        if callAge(e) != nil {
            let out = callAt + Self.callOutMs + 1
            next = out > e ? out : callAt + Self.callDurationMs
        }
        if shareAt != .min, e < shareAt + Self.shareDelayMs { next = min(next, shareAt + Self.shareDelayMs) }
        return next
    }

    /// Go's end: the first word about a tap takes its place for good.
    private var goUntil = PracticeScene.bannerMs

    /// Banner at `e`: 3, 2, 1 during the countdown, ``bannerGo`` at the start, ``bannerTime`` at the end, else 0.
    func banner(_ e: Int64) -> Int {
        if finishedAt != .min && e >= finishedAt { return e - finishedAt < Self.bannerMs ? Self.bannerTime : 0 }
        if e >= -3_000 && e < -2_000 { return 3 }
        if e >= -2_000 && e < -1_000 { return 2 }
        if e >= -1_000 && e < 0 { return 1 }
        if e >= 0 && e < goUntil { return Self.bannerGo }
        return 0
    }

    /// The banners' entry scale (`pr-count`): the fit leaves room for it.
    static let bannerEntryScale: Float = 1.17

    /// Banner opacity at `e` (900 ms each): 0.6 -> 1 by 28 %, held to 82 %, out by 100 %.
    func bannerAlpha(_ e: Int64) -> Float {
        let t = bannerT(e)
        if t < 0 { return 0 }
        if t < 0.28 { return 0.6 + 0.4 * Self.easeOutCss(t / 0.28) }
        if t < 0.82 { return 1 }
        return max(0, 1 - Self.easeOutCss((t - 0.82) / 0.18))
    }

    /// Banner scale at `e`: 1.17 -> 1 by 28 % (every banner, Time too); 1 under reduced motion.
    func bannerScale(_ e: Int64) -> Float {
        if reducedMotion { return 1 }
        let t = bannerT(e)
        if t < 0 || t >= 0.28 { return 1 }
        return Self.bannerEntryScale - (Self.bannerEntryScale - 1) * Self.easeOutCss(t / 0.28)
    }

    /// The banner's text width in ems (Han, kana, Hangul and full-width forms
    /// 1, anything else 0.62): タイムアップ 6, 時間到 3, "Time" 2.48.
    static func bannerEms(_ text: String) -> CGFloat {
        var ems: CGFloat = 0
        for u in text.unicodeScalars {
            let v = u.value
            let wide = (0x2E80...0x9FFF).contains(v) || (0xAC00...0xD7AF).contains(v) || (0xF900...0xFFEF).contains(v)
            ems += wide ? 1 : 0.62
        }
        return ems
    }

    /// Base size of the banner and the word: clamp(44, min(16 % of the height, 20 % of the width), 128).
    static func bannerBase(_ size: CGSize) -> CGFloat {
        min(max(min(size.height * 0.16, size.width * 0.2), 44), 128)
    }

    /// Banner font size that keeps `text` (at its entry scale) 16 pt clear of each side of the field.
    static func bannerFontSize(_ text: String, field: CGSize) -> CGFloat {
        let fit = (field.width - 32) / (max(bannerEms(text), 0.62) * CGFloat(bannerEntryScale))
        return max(1, min(bannerBase(field), fit))
    }

    /// The centre word's size: max(22, 0.4 x the banner base).
    static func wordFontSize(_ field: CGSize) -> CGFloat { max(22, 0.4 * bannerBase(field)) }

    private func bannerT(_ e: Int64) -> Float {
        let start: Int64
        if finishedAt != .min && e >= finishedAt {
            start = finishedAt
        } else if e < 0 {
            start = practiceFloorDiv(e, 1_000) * 1_000
        } else {
            start = 0
        }
        let t = Float(e - start) / Float(Self.bannerMs)
        return (t >= 0 && t <= 1) ? t : -1
    }

    private static func bez(_ u: Float, _ p1: Float, _ p2: Float) -> Float {
        let v = 1 - u
        return 3 * v * v * u * p1 + 3 * v * u * u * p2 + u * u * u
    }

    /// The game's own ease, `1 - (1 - t)^2`.
    static func easeOutQuad(_ t: Float) -> Float {
        let v = 1 - min(max(t, 0), 1)
        return 1 - v * v
    }

    /// CSS `ease-out`, `cubic-bezier(0, 0, .58, 1)`.
    static func easeOutCss(_ t: Float) -> Float { bezier(t, 0, 0, 0.58, 1) }

    /// The burst curve, `cubic-bezier(.2, .7, .3, 1)`.
    static func burstCurve(_ t: Float) -> Float { bezier(t, 0.2, 0.7, 0.3, 1) }

    /// `cubic-bezier(x1, y1, x2, y2)` at `t`, solved for x by bisection (no allocation).
    static func bezier(_ t: Float, _ x1: Float, _ y1: Float, _ x2: Float, _ y2: Float) -> Float {
        if t <= 0 { return 0 }
        if t >= 1 { return 1 }
        var lo: Float = 0
        var hi: Float = 1
        var u = t
        var i = 0
        while i < 18 {
            u = (lo + hi) / 2
            if bez(u, x1, x2) < t { lo = u } else { hi = u }
            i += 1
        }
        return bez(u, y1, y2)
    }
}
