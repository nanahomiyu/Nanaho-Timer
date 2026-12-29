import Foundation

/*
 * How she stages a line, port of
 * ui/src/mascot/staging.ts: each line names a motion, a face, the cheek and how
 * the mouth moves; a blank (nil) motion or
 * face keeps what is on screen. The records use the `nanaho-staging/2`
 * format in `assets/mascot/staging.json`. Validate them before building
 * the timeline of clips for each line.
 *
 * A motion plays its intro once, then loops while the line is visible. Closing the
 * line starts the end clip as soon as the intro finishes. Return to idle after
 * the end clip, or straight after the intro if the motion has no loop. Clips never blend.
 */

/// Her motions: one of the ten gestures, or the idle (staging a blank keeps what plays).
enum MascotMotion: Equatable {
    case idle
    case gesture(MascotGesture)

    init?(rawValue: String) {
        if rawValue == "idle" {
            self = .idle
        } else if let g = MascotGesture(rawValue: rawValue) {
            self = .gesture(g)
        } else {
            return nil
        }
    }

    var rawValue: String {
        switch self {
        case .idle: return "idle"
        case .gesture(let g): return g.rawValue
        }
    }
}

/// How her mouth moves during a line: with her voice while it plays, else with the text as it types out (MascotTalk); or shut.
enum MascotMouthRule: String {
    case talk
    case shut
}

/// A face and the cheek (the blush, a flag of its own, never part of a face).
struct MascotFaceShown: Equatable {
    let face: MascotFace
    let cheek: Bool
}

struct MascotStageRecord: Equatable {
    /// nil: keep the motion on screen.
    let motion: MascotMotion?
    /// nil: keep the face on screen.
    let face: MascotFace?
    let cheek: Bool
    let mouth: MascotMouthRule
    /// She fades in (only her arrival).
    var fadeIn = false
    /// Optional cue for the opening of a spoken line.
    var cue: String?

    /// A line nobody staged: her calm self, the body still.
    static let unstaged = MascotStageRecord(motion: nil, face: nil, cheek: false, mouth: .talk)

    /// Keep one face and cheek setting per line. A nil value preserves the current one.
    var shownFace: MascotFaceShown? {
        face.map { MascotFaceShown(face: $0, cheek: cheek) }
    }
}

struct MascotStaging {
    static let format = "nanaho-staging/2"

    let arrival: MascotStageRecord
    /// Relative weights of idle motions in record order.
    let idle: [(motion: MascotGesture, weight: Double)]
    /// By i18n key (wizard and setup-screen lines).
    let lines: [String: MascotStageRecord]
    /// Voice lines by clip ID.
    let clips: [String: MascotStageRecord]

    struct FormatError: Error, CustomStringConvertible {
        let description: String
    }

    static func load(_ data: Data) throws -> MascotStaging {
        try load(MascotJSON.parse(data))
    }

    static func load(_ raw: MascotJSON.Value) throws -> MascotStaging {
        guard let s = raw.object, s["format"]?.string == format else {
            throw FormatError(description: "not a \(format) table")
        }
        func map(_ v: MascotJSON.Value?, _ what: String) throws -> [String: MascotStageRecord] {
            guard let o = v?.object else { return [:] }
            var out: [String: MascotStageRecord] = [:]
            for k in o.keys { out[k] = try record(o[k], "\(what) \(k)") }
            return out
        }
        var idle: [(MascotGesture, Double)] = []
        if let o = s["idle"]?.object {
            for k in o.keys {
                if let g = MascotGesture(rawValue: k), let w = o[k]?.number, w > 0 { idle.append((g, w)) }
            }
        }
        return MascotStaging(
            arrival: try record(s["arrival"], "arrival"), idle: idle,
            lines: try map(s["lines"], "line"), clips: try map(s["clips"], "clip")
        )
    }

    private static func record(_ raw: MascotJSON.Value?, _ where_: String) throws -> MascotStageRecord {
        guard let r = raw?.object else { throw FormatError(description: "staging: \(where_)") }
        var motion: MascotMotion?
        if let m = r["motion"], case .string(let name) = m {
            guard let parsed = MascotMotion(rawValue: name) else { throw FormatError(description: "staging: \(where_) motion \(name)") }
            motion = parsed
        } else if let m = r["motion"], !m.isNull {
            throw FormatError(description: "staging: \(where_) motion")
        }
        var face: MascotFace?
        if let f = r["face"], case .string(let name) = f {
            guard let parsed = MascotFace(rawValue: name) else { throw FormatError(description: "staging: \(where_) face \(name)") }
            face = parsed
        } else if let f = r["face"], !f.isNull {
            throw FormatError(description: "staging: \(where_) face")
        }
        guard let mouth = r["mouth"]?.string.flatMap(MascotMouthRule.init(rawValue:)) else {
            throw FormatError(description: "staging: \(where_) mouth")
        }
        var out = MascotStageRecord(motion: motion, face: face, cheek: r["cheek"]?.bool == true, mouth: mouth)
        out.fadeIn = r["fadeIn"]?.bool == true
        if let c = r["cue"]?.string, !c.isEmpty { out.cue = c }
        return out
    }
}

/// A motion's clip lengths (s): `loop` and `end` 0 for a motion without a loop.
struct MascotMotionClips: Equatable {
    let intro: Double
    let loop: Double
    let end: Double
}

struct MascotSegment: Equatable {
    enum Kind: String {
        case intro
        case loop
        case end
        case idle
    }

    let kind: Kind
    /// Seconds after the line (and the motion) started that the clip starts.
    let from: Double
    /// When the clip ends (infinity for the idle after).
    let to: Double
}

extension Mascot {
    /**
     * The clips her body plays for a line of `lineS` seconds (pure, stage.ts stageTimeline):
     * the intro once, its loop while the line shows, the end clip at once when it closes (after
     * the intro, if it closes during it), the idle when the end has played; a motion without a
     * loop goes back to the idle right after its intro.
     */
    static func stageTimeline(_ c: MascotMotionClips, _ lineS: Double) -> [MascotSegment] {
        var out = [MascotSegment(kind: .intro, from: 0, to: c.intro)]
        var at = c.intro
        func add(_ kind: MascotSegment.Kind, to end: Double) {
            out.append(MascotSegment(kind: kind, from: at, to: end))
            at = end
        }
        if c.loop > 0 {
            if lineS > at { add(.loop, to: lineS) }
            add(.end, to: at + c.end)
        }
        add(.idle, to: .infinity)
        return out
    }

    /// Seconds from the motion's start until the idle is back.
    static func backOnIdle(_ c: MascotMotionClips, _ lineS: Double) -> Double {
        let t = stageTimeline(c, lineS)
        return t[t.count - 1].from
    }
}
