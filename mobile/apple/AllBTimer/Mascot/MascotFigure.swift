import Foundation

/*
 * Her figure has no views or clock of its own.
 * Swift port of ui/src/mascot/live/figure.ts and ui/src/mascot/expression.ts,
 * plus the stage's pure helpers from ui/src/mascot/mascotModel.ts.
 *
 * The shipped figure (assets/mascot/figure.json, format "nanaho-figure/2") is a
 * Spine 3.6 skeleton with `parts` for the bones the gaze moves,
 * the clips of each motion and the face parts. No procedural bone motion: every
 * bone pose comes from the authored clips through the animation state; only the
 * face parts and the gaze change on top.
 *
 * - the idle clip loops on track 0;
 * - clips join pose to pose without blending;
 * - a motion plays its intro once, then its loop until its line is over (`release`) or
 *   another line comes (`stage`). Either way what is on stage comes to its end first
 *   (`comeToEnd`): an intro always plays whole, then its end clip; a loop is cut hard into its
 *   end clip; an end clip plays out. Then the next intro, or the idle. A motion without a
 *   loop goes back to the idle by itself;
 * - so a line that comes over another waits for her body (`waiting`), and she takes a tap
 *   only while no intro and no end clip plays (`open`);
 * - on top only the face parts (slot attachments, the cheek its own flag) and the
 *   gaze (the rig's face-turn control and pupils); the face-turn control with the
 *   gaze added stays inside the range the clips themselves key on it.
 */

/* ----------------------------------------------------------- expression */

enum MascotBrow: String, CaseIterable {
    case calm
    case firm
    case worried
}

/// `eye1` is open, `half` half-lidded, `eye3` closed and `eye4` smiling.
/// A blink with `star` uses `starHalf`.
enum MascotEyes: String, CaseIterable {
    case eye1
    case half
    case eye3
    case eye4
    case star
    case starHalf
}

enum MascotMouth: String, CaseIterable {
    case soft
    case open
    case straight
    case wry
}

struct MascotFaceSpec: Equatable {
    let brows: MascotBrow
    let eyes: MascotEyes
    /// The shape she talks with (its three openings).
    let mouth: MascotMouth
    /// The shape her mouth rests in when no line moves it (its first opening).
    let rest: MascotMouth

    init(brows: MascotBrow, eyes: MascotEyes, mouth: MascotMouth, rest: MascotMouth? = nil) {
        self.brows = brows
        self.eyes = eyes
        self.mouth = mouth
        self.rest = rest ?? mouth
    }
}

/// Faces in `expression.ts` order. Voice opens the resting mouth. The cheek
/// flag is independent of the face (``MascotFaceShown``).
enum MascotFace: String, CaseIterable {
    case calm
    /// Eyes closed in a smile.
    case beam
    case cross
    case downcast
    case startled
    case pained
    case dreamy
    case bashful
    case unsure
    case sulky
    case firm
    case wry
    case hum
    case earnest
    case bright

    var spec: MascotFaceSpec {
        switch self {
        case .calm: return MascotFaceSpec(brows: .calm, eyes: .eye1, mouth: .soft)
        case .beam: return MascotFaceSpec(brows: .calm, eyes: .eye4, mouth: .soft)
        case .cross: return MascotFaceSpec(brows: .firm, eyes: .eye1, mouth: .open)
        case .downcast: return MascotFaceSpec(brows: .worried, eyes: .eye1, mouth: .straight)
        case .startled: return MascotFaceSpec(brows: .calm, eyes: .eye1, mouth: .open, rest: .wry)
        case .pained: return MascotFaceSpec(brows: .worried, eyes: .eye4, mouth: .open, rest: .straight)
        case .dreamy: return MascotFaceSpec(brows: .calm, eyes: .eye3, mouth: .soft)
        case .bashful: return MascotFaceSpec(brows: .worried, eyes: .eye4, mouth: .soft)
        case .unsure: return MascotFaceSpec(brows: .worried, eyes: .eye1, mouth: .open, rest: .wry)
        case .sulky: return MascotFaceSpec(brows: .firm, eyes: .half, mouth: .soft)
        case .firm: return MascotFaceSpec(brows: .firm, eyes: .eye1, mouth: .soft)
        case .wry: return MascotFaceSpec(brows: .worried, eyes: .eye1, mouth: .soft)
        case .hum: return MascotFaceSpec(brows: .calm, eyes: .eye3, mouth: .open)
        case .earnest: return MascotFaceSpec(brows: .calm, eyes: .eye1, mouth: .straight)
        case .bright: return MascotFaceSpec(brows: .calm, eyes: .star, mouth: .soft)
        }
    }
}

/// expression.ts GESTURES, in its order: her motions beside the idle.
enum MascotGesture: String, CaseIterable {
    /// No loop: back to the idle once it has played.
    case nod
    /// No loop: back to the idle once it has played.
    case shake
    /// Hand to the chin.
    case ponder
    /// Hands together, pleased.
    case cheer
    /// Hands on hips (emphasis, rallying).
    case ready
    /// Hands drawn in, shy.
    case demure
    case startle
    /// Calm pose changes.
    case stance1
    case stance2
    case stance3
}

/// Gaze: -1..1 each way (right and up positive, from her head), and its weight 0..1.
struct MascotLook: Equatable {
    var dx = 0.0
    var dy = 0.0
    var w = 0.0
}

/// Gaze reach in skeleton units at full weight (the desktop's LOOK): the face-turn control
/// (local x is up on screen, local y is left) and the pupils.
struct MascotLookReach {
    let faceX: Double
    let faceY: Double
    let eyeX: Double
    let eyeY: Double
}

/* ------------------------------------------------------------- the model */

enum MascotTapRegion: String {
    case body
    case head
    case ornament
}

/// mascotModel.ts LineRule: when a clip plays.
enum MascotLineRule {
    case pool
    case season(months: [Int], prio: Int)
    case date(String, prio: Int)
    case hour(from: Int, to: Int)
    case head(order: Double)
    case ornament
    case greet(from: Int, to: Int)
    case cue(utter: String)
    case call(moment: String)
}

struct MascotClipMeta {
    let file: String
    let duration: Double
    /// Mouth opening per 1/30 s as ASCII "0" her rest mouth, "1" to "3" the openings of the shape she talks with.
    let track: [UInt8]
    /// Subtitle pages per locale; empty on a cue (the line it voices is its text).
    let pages: [String: [String]]
    /// Second each page after the first turns.
    let turns: [Double]
    let rule: MascotLineRule
}

struct MascotClipEntry {
    let id: String
    let clip: MascotClipMeta
}

/// mascotModel.ts TapMemory: `played` holds the special rows (date / season) said this session.
struct MascotTapMemory: Equatable {
    var headTaps = 0
    var last: String?
    /// Shuffled general rows still to play before any repeats.
    var queue: [String] = []
    var played: [String] = []
}

enum MascotPresence {
    /// Drawn and animating (the setup screen is the foreground window).
    case live
    /// Kept exactly as she was: last picture on screen, no timer, no frame loop.
    case paused
    /// Nothing exists: no view, no decoded frames, no audio, no timer.
    case absent
}

/// The constants and pure helpers of her figure and stage (a namespace).
enum Mascot {
    static let figureFormat = "nanaho-figure/2"
    static let manifestFormat = "nanaho-mascot/3"
    static let look = MascotLookReach(faceX: 22, faceY: 34, eyeX: 7, eyeY: 13)
    /// Picture pacing: her clock always steps at 60 fps; while she only idles a picture is
    /// drawn on every idleDrawEvery-th step (30 fps), on every step while something more moves.
    static let idleDrawEvery = 2
    /// Her animation grid (steps per second).
    static let gridFps = 60.0
    /// Mouth track samples per second.
    static let trackRate = 30.0

    /// Blink over a face's eyes: open ones shut, then half open (sparkling ones keep their
    /// sparkle there). Half-lidded, shut and smiling eyes never blink.
    static func blinkFace(_ eyes: MascotEyes, _ phase: Int) -> MascotEyes {
        guard phase != 0, eyes == .eye1 || eyes == .star else { return eyes }
        if phase == 2 { return .eye3 }
        return eyes == .star ? .starHalf : .half
    }

    /// A blink cycle keeps the eyes open for 1.5 to 2.5 s, shut for 0.05 to 0.1 s,
    /// then half shut for 0.05 s before reopening.
    static let blinkHalfS = 0.05

    /// Blink: 0 open, 1 half, 2 shut, for a blink that started `since` s ago and stays shut `shutS` s.
    static func blinkPhase(_ since: Double, _ shutS: Double) -> Int {
        if since < 0 || since >= shutS + blinkHalfS { return 0 }
        return since < shutS ? 2 : 1
    }

    /// How long a blink stays shut.
    static func nextBlinkShut(_ rand: () -> Double) -> Double { 0.05 + rand() * 0.05 }

    /// Seconds her eyes stay open after a blink.
    static func nextBlinkGap(_ rand: () -> Double) -> Double { 1.5 + rand() }

    /// Her blinks on a clock in ms (port of pose.ts Blinker).
    struct Blinker {
        private(set) var due: Double
        private var start = -Double.infinity
        private var shutS = 0.0

        init(_ now: Double, _ rand: () -> Double) { due = now + nextBlinkGap(rand) * 1000 }

        /// Starts a blink that is due.
        mutating func update(_ now: Double, _ rand: () -> Double) {
            guard now >= due else { return }
            start = now
            shutS = nextBlinkShut(rand)
            due = now + (shutS + blinkHalfS + nextBlinkGap(rand)) * 1000
        }

        func phase(_ now: Double) -> Int { blinkPhase((now - start) / 1000, shutS) }

        /// End a blink on an expression change and wait a full interval before the next
        /// blink so the change stays visible.
        mutating func restart(_ now: Double, _ rand: () -> Double) {
            start = -.infinity
            due = now + nextBlinkGap(rand) * 1000
        }

        /// Her clock stood still for `ms`.
        mutating func shift(_ ms: Double) {
            start += ms
            due += ms
        }
    }

    /// How long an intro bubble stays (ms): long enough to read, never long.
    static func introMs(_ text: String) -> Int { min(9000, max(4000, text.unicodeScalars.count * 90)) }

    /// Subtitle page shown `t` seconds into a clip.
    static func pageAt(_ turns: [Double], _ t: Double) -> Int {
        var k = 0
        while k < turns.count && t >= turns[k] { k += 1 }
        return k
    }

    /// Her mouth `t` seconds into a track: 0 her rest mouth (in its silences, before and after it), 1-3 the talking shape's openings.
    static func mouthAt(_ track: [UInt8], _ t: Double) -> Int {
        guard t >= 0 else { return 0 }
        let i = (t * trackRate).rounded(.down)
        guard i < Double(track.count) else { return 0 }
        let k = Int(track[Int(i)]) - 48
        return (1...3).contains(k) ? k : 0
    }

    /// The grid step a picture shows: every step while lively, every idleDrawEvery-th while she only idles.
    static func pictureStep(_ k: Int, lively: Bool) -> Int { lively ? k : k - (k % idleDrawEvery) }

    /// The gaze is still easing toward `want` (nil: home).
    static func gazeMoving(_ want: MascotLook?, _ look: MascotLook) -> Bool {
        let t = want ?? MascotLook(dx: look.dx, dy: look.dy, w: 0)
        return abs(t.w - look.w) > 0.02 || abs(t.dx - look.dx) > 0.01 || abs(t.dy - look.dy) > 0.01
    }

    /**
     * mascotPresence (she pauses only when the setup screen is not on
     * screen, never because the floating timer is up or another window has the
     * focus). live: drawn and animating (the setup screen is on screen); paused:
     * hidden (the app in the background or an inactive iOS scene, a window minimised, hidden or covered,
     * the fullscreen timer over it), kept as she was; absent: her assets missing,
     * hidden from the header button, a window too narrow.
     */
    static func presence(available: Bool, shown: Bool, fits: Bool, visible: Bool) -> MascotPresence {
        if !available || !shown || !fits { return .absent }
        return visible ? .live : .paused
    }

    /// Where a tap landed, in skeleton units (x right, y up, the soles near y -1350).
    static func regionAt(_ x: Double, _ y: Double) -> MascotTapRegion {
        if x >= -224 && x <= -96 && y >= 540 && y <= 700 { return .ornament }
        if y > 400 && x >= -240 && x <= 240 { return .head }
        return .body
    }

    /// Ids in the desktop's order (UTF-16 code units, as JS sorts strings).
    static func idOrder(_ a: String, _ b: String) -> Bool { Array(a.utf16).lexicographicallyPrecedes(Array(b.utf16)) }

    /// `from` <= hour < `to`, wrapping past midnight (23 to 6).
    static func inHours(_ h: Int, _ from: Int, _ to: Int) -> Bool { from <= to ? h >= from && h < to : h >= from || h < to }

    /**
     * mascotModel.ts specialsFor: today's special rows (a dated line on its
     * day, a season line in its months) in the order they play: the highest
     * priority first, a day before a season on a tie, then id.
     */
    static func specialsFor(_ clips: [MascotClipEntry], month: Int, day: Int) -> [String] {
        func pad(_ n: Int) -> String { n < 10 && n >= 0 ? "0\(n)" : "\(n)" }
        let md = pad(month) + "-" + pad(day)
        let rows = clips.compactMap { e -> (prio: Int, rank: Int, id: String)? in
            switch e.clip.rule {
            case .date(let d, let prio): return d == md ? (prio, 0, e.id) : nil
            case .season(let months, let prio): return months.contains(month) ? (prio, 1, e.id) : nil
            default: return nil
            }
        }
        return rows.sorted {
            if $0.prio != $1.prio { return $0.prio > $1.prio }
            if $0.rank != $1.rank { return $0.rank < $1.rank }
            return idOrder($0.id, $1.id)
        }.map(\.id)
    }

    /// mascotModel.ts generalFor: every pool line and the hour line whose window holds `hour` (none 16:00-16:59), by id.
    static func generalFor(_ clips: [MascotClipEntry], hour: Int) -> [String] {
        clips.compactMap { e -> String? in
            switch e.clip.rule {
            case .pool: return e.id
            case .hour(let from, let to): return inHours(hour, from, to) ? e.id : nil
            default: return nil
            }
        }.sorted(by: idOrder)
    }

    /**
     * Tap selection uses local time (`chooseLine` in `mascotModel.ts`). Check
     * her hair ornament, then her head (the two lines
     * about her height, in turn), else today's special rows once each in
     * their order, then the general walk (pool lines and this hour's line)
     * shuffled without an immediate repeat. A nil id: no clip fits. `month`
     * 1...12, `hour` 0...23, local time.
     */
    static func chooseLine(
        _ clips: [MascotClipEntry], region: MascotTapRegion, month: Int, day: Int, hour: Int,
        memory: MascotTapMemory, rand: () -> Double
    ) -> (id: String?, memory: MascotTapMemory) {
        var next = memory
        if region == .ornament, let o = clips.first(where: { if case .ornament = $0.clip.rule { return true }; return false }) {
            next.last = o.id
            return (o.id, next)
        }
        if region == .head || region == .ornament {
            let heads = clips.enumerated().compactMap { (i, e) -> (order: Double, seq: Int, id: String)? in
                if case .head(let order) = e.clip.rule { return (order, i, e.id) }
                return nil
            }.sorted { $0.order != $1.order ? $0.order < $1.order : $0.seq < $1.seq }
            if !heads.isEmpty {
                let id = heads[memory.headTaps % heads.count].id
                next.headTaps += 1
                next.last = id
                return (id, next)
            }
        }
        if let special = specialsFor(clips, month: month, day: day).first(where: { !memory.played.contains($0) }) {
            next.played.append(special)
            next.last = special
            return (special, next)
        }
        let eligible = generalFor(clips, hour: hour)
        if eligible.isEmpty { return (nil, memory) }
        var queue = memory.queue.filter { eligible.contains($0) }
        if queue.isEmpty {
            queue = eligible
            var i = queue.count - 1
            while i > 0 {
                let j = Int((rand() * Double(i + 1)).rounded(.down))
                queue.swapAt(i, j)
                i -= 1
            }
            if queue.count > 1 && queue[0] == memory.last { queue.append(queue.removeFirst()) }
        }
        let id = queue.removeFirst()
        next.queue = queue
        next.last = id
        return (id, next)
    }

    /* ------------------------------------------------------------ figure helpers */

    /// The min / max every clip keys on `bone`'s translation (offsets from setup; 0 included): [x0, x1, y0, y1].
    static func keyedTranslateRange(_ data: SpineSkeletonData, _ bone: String) -> (x0: Double, x1: Double, y0: Double, y1: Double) {
        var r = (x0: 0.0, x1: 0.0, y0: 0.0, y1: 0.0)
        for name in data.animationNames {
            guard let a = data.animations[name] else { continue }
            for tl in a.timelines where tl.kind == .translate && data.bones[tl.bone].name == bone {
                var i = 0
                while i < tl.frames.count {
                    let x = Double(tl.frames[i + 1])
                    let y = Double(tl.frames[i + 2])
                    r.x0 = min(r.x0, x)
                    r.x1 = max(r.x1, x)
                    r.y0 = min(r.y0, y)
                    r.y1 = max(r.y1, y)
                    i += 3
                }
            }
        }
        return r
    }

    /// A motion's clip lengths (staging timelines): one clip has no loop and no end.
    static func motionClips(_ fig: MascotFigure, _ g: MascotGesture) -> MascotMotionClips {
        func length(_ i: Int) -> Double { fig.chains[g].flatMap { i < $0.count ? $0[i].duration : nil } ?? 0 }
        return MascotMotionClips(intro: length(0), loop: length(1), end: length(2))
    }
}

/* --------------------------------------------------------------- figure */

/// [slot name, attachment name] pairs.
typealias MascotFacePairs = [(slot: String, attachment: String)]

struct MascotFigureParts {
    /// Bones named by one string (the gaze uses `face` and `look`; `neck` is the head fallback).
    let bone: [String: String]
    /// Bone groups named by a list (`hair`, `cloth`; for the tools).
    let boneGroups: [String: [String]]
    /// Clip names per gesture (and `idle`): one clip, or intro / loop / end, in the file's order.
    let clips: [(name: String, clips: [String])]
    /// Every slot the face switches.
    let faceSlots: [String]
    let brows: [String: MascotFacePairs]
    let eyes: [String: MascotFacePairs]
    let mouths: [String: [String: MascotFacePairs]]
    let blush: MascotFacePairs
}

final class MascotFigure {
    let data: SpineSkeletonData
    let parts: MascotFigureParts
    let idle: SpineAnimation
    /// Each known gesture's clips.
    let chains: [MascotGesture: [SpineAnimation]]
    /// The motion each clip belongs to, and its place in it (0 intro, 1 loop, 2 end); the idle has none.
    let places: [ObjectIdentifier: (gesture: MascotGesture, i: Int)]
    /// The range every clip keys on the face-turn control (offsets from its setup position, 0
    /// included): the gaze never takes the control outside it.
    let faceRange: (x0: Double, x1: Double, y0: Double, y1: Double)
    /// Idle clip length (s).
    var idleS: Double { idle.duration }

    private init(data: SpineSkeletonData, parts: MascotFigureParts, idle: SpineAnimation,
                 chains: [MascotGesture: [SpineAnimation]]) {
        self.data = data
        self.parts = parts
        self.idle = idle
        self.chains = chains
        var places: [ObjectIdentifier: (gesture: MascotGesture, i: Int)] = [:]
        for (g, seq) in chains {
            for (i, clip) in seq.enumerated() { places[ObjectIdentifier(clip)] = (g, i) }
        }
        self.places = places
        if let face = parts.bone["face"] {
            faceRange = Mascot.keyedTranslateRange(data, face)
        } else {
            faceRange = (0, 0, 0, 0)
        }
    }

    /// Parses figure.json (call off the main thread: about 490 KB).
    static func load(_ data: Data) throws -> MascotFigure {
        try load(MascotJSON.parse(data))
    }

    static func load(_ raw: MascotJSON.Value) throws -> MascotFigure {
        guard let p = raw.object, p["format"]?.string == Mascot.figureFormat, let atlasText = p["atlas"]?.string,
              let partsRaw = p["parts"]?.object, let clipsRaw = partsRaw["clips"]?.object else {
            throw SpineFormatError("not a \(Mascot.figureFormat) figure")
        }
        guard let skeleton = p["skeleton"] else { throw SpineFormatError("figure: no skeleton") }
        let data = try SpineSkeletonData.load(skeleton, atlas: SpineAtlas.parse(atlasText))

        func names(_ v: MascotJSON.Value?) -> [String] {
            if let s = v?.string { return [s] }
            return v?.array?.compactMap(\.string) ?? []
        }
        func pairs(_ v: MascotJSON.Value?) -> MascotFacePairs {
            (v?.array ?? []).compactMap { item in
                guard let q = item.array, q.count >= 2, let s = q[0].string, let a = q[1].string else { return nil }
                return (slot: s, attachment: a)
            }
        }
        func pairMap(_ v: MascotJSON.Value?) -> [String: MascotFacePairs] {
            guard let o = v?.object else { return [:] }
            var out: [String: MascotFacePairs] = [:]
            for k in o.keys { out[k] = pairs(o[k]) }
            return out
        }

        var bone: [String: String] = [:]
        var boneGroups: [String: [String]] = [:]
        if let b = partsRaw["bones"]?.object {
            for k in b.keys {
                if let s = b[k]?.string { bone[k] = s } else { boneGroups[k] = names(b[k]) }
            }
        }
        let clipNames = clipsRaw.keys.map { (name: $0, clips: names(clipsRaw[$0])) }
        let face = partsRaw["face"]?.object
        var mouths: [String: [String: MascotFacePairs]] = [:]
        if let m = face?["mouths"]?.object {
            for k in m.keys { mouths[k] = pairMap(m[k]) }
        }
        let parts = MascotFigureParts(
            bone: bone, boneGroups: boneGroups, clips: clipNames, faceSlots: names(face?["slots"]),
            brows: pairMap(face?["brows"]), eyes: pairMap(face?["eyes"]), mouths: mouths, blush: pairs(face?["blush"])
        )

        func clip(_ n: String) throws -> SpineAnimation {
            guard let a = data.animations[n] else { throw SpineFormatError("figure: clip \(n) missing") }
            return a
        }
        var chains: [MascotGesture: [SpineAnimation]] = [:]
        var idle: SpineAnimation?
        for entry in clipNames {
            if entry.name == "idle" {
                guard let first = entry.clips.first else { throw SpineFormatError("figure: no idle clip") }
                idle = try clip(first)
                continue
            }
            let seq = try entry.clips.map(clip)
            if let g = MascotGesture(rawValue: entry.name) { chains[g] = seq }
        }
        guard let idle else { throw SpineFormatError("figure: no idle clip") }
        guard chains[.nod]?.isEmpty == false else { throw SpineFormatError("figure: no nod") }
        return MascotFigure(data: data, parts: parts, idle: idle, chains: chains)
    }
}

/**
 * One figure on its own animation state: the idle on track 0, a line's motion
 * staged and released (its intro, its loop while the line shows, its end), the face
 * parts and the gaze on top. Clock-injected: `update` advances her animation by
 * seconds of her own clock; not stepping it holds her (a pause, no fade, no reset).
 * One owner thread. Per frame (`update`, `apply`, `applyStill`) nothing is
 * allocated once each face combination was seen, except a track entry when a motion
 * is staged, a loop cycle is queued or the motion is released.
 */
final class MascotFigureActor {
    let skeleton: SpineSkeleton
    let state: SpineAnimationState
    /// Seconds of her clock the animation has advanced.
    private(set) var now = 0.0
    private let fig: MascotFigure
    private let faceBone: SpineBone?
    private let neck: SpineBone?
    private let lookBone: SpineBone?
    private let faceSlots: [Int]
    /// Per face combination: the attachment each face slot shows (in faceSlots order).
    private var faceCache: [Int: [SpineAttachment?]] = [:]

    init(_ fig: MascotFigure) {
        self.fig = fig
        let sk = SpineSkeleton(fig.data)
        skeleton = sk
        faceBone = fig.parts.bone["face"].flatMap { sk.findBone($0) }
        neck = fig.parts.bone["neck"].flatMap { sk.findBone($0) }
        lookBone = fig.parts.bone["look"].flatMap { sk.findBone($0) }
        faceSlots = fig.parts.faceSlots.map { sk.findSlotIndex($0) }.filter { $0 >= 0 }
        state = SpineAnimationState(SpineAnimationStateData(fig.data))
        state.setAnimation(0, fig.idle, loop: true)
    }

    /// The motion staged now (nil: the idle, or one released), and its current loop cycle (nil: a motion without a loop).
    private var staged: (gesture: MascotGesture, loop: SpineTrackEntry?)?
    /// The clip a line waits for (its intro, or the idle), until it is on stage.
    private var awaited: SpineTrackEntry?

    /// The motion on stage, from its staging (the end before it may still play) until its
    /// release (nil: the idle, a motion released, or one without a loop that has played through).
    var motion: MascotGesture? { moving ? staged?.gesture : nil }

    /// More than the idle shows.
    var moving: Bool { state.getCurrent(0)?.animation !== fig.idle }

    /// The motion staged last (or the idle, after `release`) has not begun: what was on stage still comes to its end.
    var waiting: Bool { awaited != nil }

    /// Her expression holds: an intro still plays that a later line, or none, follows. The next
    /// expression comes with the clip after that intro, so her face and her body always change together.
    var held: Bool { waiting && partOf(state.getCurrent(0)?.animation)?.i == 0 }

    /// She takes a tap: no intro and no end clip plays (she stands on the idle or in a loop).
    var open: Bool { partOf(state.getCurrent(0)?.animation).map { $0.i == 1 } ?? true }

    /// A held loop breathing on its own.
    var inSteadyLoop: Bool {
        // Successive cycles are entries of their own: compare the clip, not the entry.
        guard let loop = staged?.loop else { return false }
        return state.getCurrent(0)?.animation === loop.animation
    }

    /// A motion's clip lengths.
    func clips(_ g: MascotGesture) -> MascotMotionClips { Mascot.motionClips(fig, g) }

    /// The motion a clip belongs to, and its place in it (0 intro, 1 loop, 2 end); nil for the idle.
    private func partOf(_ clip: SpineAnimation?) -> (gesture: MascotGesture, i: Int)? {
        clip.flatMap { fig.places[ObjectIdentifier($0)] }
    }

    /**
     * What is on stage comes to its end, and whatever was to follow it is off: an intro plays
     * to its end, then its end clip; a loop cuts to its end clip now; an end clip plays out.
     * Returns the seconds that takes (0: the idle).
     */
    private func comeToEnd() -> Double {
        guard var cur = state.getCurrent(0), let on = partOf(cur.animation), let seq = fig.chains[on.gesture] else { return 0 }
        if on.i == 1 { cur = state.setAnimation(0, seq[2], loop: false) }
        state.clearNext(cur)
        var left = cur.animation.duration - cur.trackTime
        if on.i == 0, seq.count == 3 { left += state.addAnimation(0, seq[2], loop: false).animation.duration }
        return max(0, left)
    }

    /// Plays `clip` when what is on stage has finished (at once from the idle).
    private func follow(_ clip: SpineAnimation, loop: Bool) {
        if moving {
            awaited = state.addAnimation(0, clip, loop: loop)
        } else {
            awaited = nil
            state.setAnimation(0, clip, loop: loop)
        }
    }

    /**
     * Stages a line's motion (actor.ts MotionTrack.stage): once what is on stage has finished
     * (`comeToEnd`), its intro, then its loop until another motion or `release`, or the idle
     * right after the intro for a motion without a loop. One staged before that has not begun
     * by then never shows. `.idle` releases the one on stage; nil, or a motion the figure
     * lacks, keeps it.
     *
     * Returns the seconds until its intro starts.
     */
    @discardableResult
    func stage(_ motion: MascotMotion?) -> Double {
        guard let motion else { return 0 }
        guard case .gesture(let g) = motion else { return release() }
        guard let seq = fig.chains[g], !seq.isEmpty else { return 0 }
        let left = comeToEnd()
        follow(seq[0], loop: false)
        let loops = seq.count == 3
        let entry = state.addAnimation(0, loops ? seq[1] : fig.idle, loop: !loops)
        staged = (g, loops ? entry : nil)
        return left
    }

    /// Back to the idle: a line is over and none follows at once. What is on stage finishes
    /// first (`comeToEnd`). Returns the seconds until the idle is back.
    @discardableResult
    func release() -> Double {
        staged = nil
        guard moving else { return 0 }
        let left = comeToEnd()
        follow(fig.idle, loop: true)
        return left
    }

    /// Cuts at once to `motion`'s intro (or idle when `.idle` / nil) without
    /// waiting for a running intro or end clip. Used for text-only lines and
    /// setup guide steps so face, text, and motion start in the same frame.
    func cut(_ motion: MascotMotion?) {
        awaited = nil
        if case .gesture(let g) = motion, let seq = fig.chains[g], !seq.isEmpty {
            state.clearTracks()
            state.setAnimation(0, seq[0], loop: false)
            let loops = seq.count == 3
            let entry = state.addAnimation(0, loops ? seq[1] : fig.idle, loop: !loops)
            staged = (g, loops ? entry : nil)
            return
        }
        staged = nil
        guard moving else { return }
        state.clearTracks()
        state.setAnimation(0, fig.idle, loop: true)
    }

    /// Straight onto the idle (she is out of sight); an idle that plays goes on.
    func rest() {
        staged = nil
        awaited = nil
        guard moving else { return }
        state.clearTracks()
        state.setAnimation(0, fig.idle, loop: true)
    }

    /// Advances her animation by `dt` seconds.
    func update(_ dt: Double) {
        now += dt
        if let loop = staged?.loop, let cur = state.getCurrent(0),
           cur.animation === loop.animation, cur.next == nil {
            // Each loop cycle is an entry of its own, queued once the one before it shows (a
            // cycle's last frame holds until the next starts, never wrapping for a frame).
            staged?.loop = state.addAnimation(0, loop.animation, loop: false, delay: 0)
        }
        state.update(dt)
        if awaited != nil, state.getCurrent(0) === awaited { awaited = nil }
    }

    /// Poses the skeleton for this instant: the clips, the gaze, the face (`eyes` overrides the
    /// face's, as a blink does; `open` is the mouth 0...3). World transforms are up to date after.
    func apply(face: MascotFaceSpec, cheek: Bool = false, eyes: MascotEyes? = nil, open: Int, look: MascotLook?) {
        skeleton.setToSetupPose()
        state.apply(skeleton)
        finish(face, cheek, eyes ?? face.eyes, open, look)
    }

    /// Reduced motion: the idle's first pose and the face (nothing moves, no gaze).
    func applyStill(face: MascotFaceSpec, cheek: Bool = false, eyes: MascotEyes? = nil, open: Int) {
        skeleton.setToSetupPose()
        let timelines = fig.idle.timelines
        var t = 0
        while t < timelines.count {
            Spine.applyTimeline(timelines[t], skeleton, 0, 1, .setup)
            t += 1
        }
        finish(face, cheek, eyes ?? face.eyes, open, nil)
    }

    /// Where her head is (world units), for the gaze; nil when the figure has none.
    func headWorld() -> (x: Double, y: Double)? {
        guard let f = faceBone ?? neck else { return nil }
        return (f.worldX, f.worldY)
    }

    private func finish(_ face: MascotFaceSpec, _ cheek: Bool, _ eyes: MascotEyes, _ open: Int, _ look: MascotLook?) {
        if let l = look, l.w > 0.001 {
            // Added to what the clips key on the face-turn control, kept inside the range they key.
            if let fb = faceBone {
                let r = fig.faceRange
                fb.x = min(fb.data.x + r.x1, max(fb.data.x + r.x0, fb.x + l.dy * Mascot.look.faceX * l.w))
                fb.y = min(fb.data.y + r.y1, max(fb.data.y + r.y0, fb.y - l.dx * Mascot.look.faceY * l.w))
            }
            if let lb = lookBone {
                lb.x = lb.data.x + l.dy * Mascot.look.eyeX * l.w
                lb.y = lb.data.y - l.dx * Mascot.look.eyeY * l.w
            }
        }
        let on = faceMap(face, eyes, open, cheek)
        var i = 0
        while i < faceSlots.count {
            skeleton.slots[faceSlots[i]].attachment = on[i]
            i += 1
        }
        skeleton.updateWorldTransform()
    }

    private static func code(_ b: MascotBrow) -> Int {
        switch b {
        case .calm: return 0
        case .firm: return 1
        case .worried: return 2
        }
    }

    private static func code(_ e: MascotEyes) -> Int {
        switch e {
        case .eye1: return 0
        case .half: return 1
        case .eye3: return 2
        case .eye4: return 3
        case .star: return 4
        case .starHalf: return 5
        }
    }

    private static func code(_ m: MascotMouth) -> Int {
        switch m {
        case .soft: return 0
        case .open: return 1
        case .straight: return 2
        case .wry: return 3
        }
    }

    /// Per face slot the attachment a face shows, built once per combination.
    private func faceMap(_ f: MascotFaceSpec, _ eyes: MascotEyes, _ open: Int, _ cheek: Bool) -> [SpineAttachment?] {
        // 0: the face's rest mouth (its rest shape's first opening); 1-3: the talking shape's openings.
        let shape = open == 0 ? f.rest : f.mouth
        let n = open == 0 ? 1 : open
        let key = ((Self.code(f.brows) * 8 + Self.code(eyes)) * 8 + Self.code(shape)) * 8 + (n & 3) * 2 + (cheek ? 1 : 0)
        if let hit = faceCache[key] { return hit }
        let p = fig.parts
        var pairs: MascotFacePairs = []
        pairs += p.brows[f.brows.rawValue] ?? p.brows["calm"] ?? []
        pairs += p.eyes[eyes.rawValue] ?? p.eyes["eye1"] ?? []
        pairs += (p.mouths[shape.rawValue] ?? p.mouths["soft"])?[String(n)] ?? []
        if cheek { pairs += p.blush }
        var on: [Int: String] = [:]
        for (s, a) in pairs { on[skeleton.findSlotIndex(s)] = a }
        let built = faceSlots.map { si in on[si].flatMap { skeleton.attachment(si, $0) } }
        faceCache[key] = built
        return built
    }
}

/* ------------------------------------------------------------ manifest */

/**
 * Her manifest (assets/mascot/manifest.json, format "nanaho-mascot/3"): her box
 * (the world rectangle it shows, the silhouette) and the voice clips.
 */
struct MascotManifest {
    /// The CSS box size and the world rectangle it shows (skeleton units, y up).
    let cssW: Double
    let cssH: Double
    let viewX: Double
    let viewY: Double
    let viewW: Double
    let viewH: Double
    /// Her silhouette: [x, y, w, h] cells of a hitW x hitH grid over her box (none: no tap target).
    let hitW: Int
    let hitH: Int
    let hitRects: [Int]
    /// The clips in the manifest's order, and by id.
    let clips: [MascotClipEntry]
    let clipById: [String: MascotClipMeta]
    /// Per hit-mask row, the leftmost cell her silhouette covers (infinity: an empty row),
    /// computed once (her corner's layout reads it on every body pass).
    let rowLeft: [Double]

    static func parse(_ data: Data) throws -> MascotManifest {
        guard let m = try MascotJSON.parse(data).object, m["format"]?.string == Mascot.manifestFormat,
              let box = m["box"]?.object,
              let view = box["view"]?.object, let viewH = view["height"]?.number,
              let clipsRaw = m["clips"]?.object else {
            throw SpineFormatError("not a \(Mascot.manifestFormat) manifest")
        }
        let css = box["css"]?.object
        var rects: [Int] = []
        var hitW = 0
        var hitH = 0
        if let hit = box["hit"]?.object, let w = hit["w"]?.number, let h = hit["h"]?.number, w > 0, h > 0,
           let list = hit["rects"]?.array {
            hitW = Int(w)
            hitH = Int(h)
            for r in list {
                guard let q = r.array, q.count == 4 else { continue }
                let v = q.compactMap(\.number)
                guard v.count == 4 else { continue }
                rects += v.map { Int($0) }
            }
        }
        var clips: [MascotClipEntry] = []
        var byId: [String: MascotClipMeta] = [:]
        for id in clipsRaw.keys {
            guard let c = clipsRaw[id]?.object else { continue }
            let r = c["rule"]?.object
            let rule: MascotLineRule
            let int = { (k: String) in Int(r?[k]?.number ?? 0) }
            switch r?["kind"]?.string ?? "" {
            case "pool": rule = .pool
            case "season": rule = .season(months: r?["months"]?.array?.compactMap { $0.number.map { Int($0) } } ?? [], prio: int("prio"))
            case "date": rule = .date(r?["date"]?.string ?? "", prio: int("prio"))
            case "hour": rule = .hour(from: int("from"), to: int("to"))
            case "head": rule = .head(order: r?["order"]?.number ?? 0)
            case "ornament": rule = .ornament
            case "greet": rule = .greet(from: int("from"), to: int("to"))
            case "cue": rule = .cue(utter: r?["utter"]?.string ?? "")
            case "call": rule = .call(moment: r?["moment"]?.string ?? "")
            // A kind this build does not know: never played.
            default: continue
            }
            var pages: [String: [String]] = [:]
            if let p = c["pages"]?.object {
                for k in p.keys { pages[k] = p[k]?.array?.compactMap(\.string) ?? [] }
            }
            let meta = MascotClipMeta(
                file: c["file"]?.string ?? "",
                duration: c["duration"]?.number ?? 0,
                track: Array((c["track"]?.string ?? "").utf8),
                pages: pages,
                turns: c["turns"]?.array?.compactMap(\.number) ?? [],
                rule: rule
            )
            clips.append(MascotClipEntry(id: id, clip: meta))
            byId[id] = meta
        }
        return MascotManifest(
            cssW: css?["w"]?.number ?? 0, cssH: css?["h"]?.number ?? 0,
            viewX: view["x"]?.number ?? 0, viewY: view["y"]?.number ?? 0, viewW: view["width"]?.number ?? 0, viewH: viewH,
            hitW: hitW, hitH: hitH, hitRects: rects, clips: clips, clipById: byId,
            rowLeft: Self.rowLeft(hitW: hitW, hitH: hitH, hitRects: rects)
        )
    }

    /// Whether her silhouette covers a point of her box (fractions 0..1, y down).
    func hits(fx: Double, fy: Double) -> Bool {
        guard hitW > 0, hitH > 0 else { return false }
        let x = fx * Double(hitW)
        let y = fy * Double(hitH)
        var i = 0
        while i + 3 < hitRects.count {
            let rx = Double(hitRects[i])
            let ry = Double(hitRects[i + 1])
            if x >= rx && x < rx + Double(hitRects[i + 2]) && y >= ry && y < ry + Double(hitRects[i + 3]) { return true }
            i += 4
        }
        return false
    }
}
