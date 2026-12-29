import Foundation

/*
 * Her voice beyond taps, the desktop's
 * ui/src/mascot/voiceRules.ts: the cue that voices a line's opening, her
 * arrival greeting by the hour, the battle call at a real battle moment and
 * the one gate every battle call passes.
 */
enum MascotVoiceRules {
    /// The team match's start call (rule kind "call", moment "start").
    static let callStart = "start"

    /// The clip that voices `utter` (rule kind "cue"), or nil.
    static func cueClip(_ clips: [MascotClipEntry], _ utter: String?) -> String? {
        guard let utter, !utter.isEmpty else { return nil }
        return clips.compactMap { e -> String? in
            if case .cue(let u) = e.clip.rule, u == utter { return e.id }
            return nil
        }.min(by: Mascot.idOrder)
    }

    /// Once a session on arrival, by local hour. The manifest's greeting windows
    /// cover the whole day (06-11, 11-17, 17-23, 23-06) independently of tap rows.
    static func greeting(_ clips: [MascotClipEntry], hour: Int) -> String? {
        clips.compactMap { e -> String? in
            if case .greet(let from, let to) = e.clip.rule, Mascot.inHours(hour, from, to) { return e.id }
            return nil
        }.min(by: Mascot.idOrder)
    }

    /// The take of the call for `moment` that `seed` picks (the round's seed in practice, the day number on the setup screen).
    static func call(_ clips: [MascotClipEntry], moment: String, seed: Int64) -> String? {
        let takes = clips.compactMap { e -> String? in
            if case .call(let m) = e.clip.rule, m == moment { return e.id }
            return nil
        }.sorted(by: Mascot.idOrder)
        guard !takes.isEmpty else { return nil }
        let n = Int64(takes.count)
        return takes[Int(((seed % n) + n) % n)]
    }

    /// Days since 1970-01-01 of a local date (the setup screen's call seed).
    static func localDayNumber(year: Int, month: Int, day: Int) -> Int64 {
        var c = DateComponents()
        c.year = year
        c.month = month
        c.day = day
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC") ?? .current
        guard let d = cal.date(from: c) else { return 0 }
        return Int64((d.timeIntervalSince1970 / 86_400).rounded(.down))
    }

    /// The local day number of `date` on the device's calendar.
    static func localDayNumber(_ date: Date) -> Int64 {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return localDayNumber(year: c.year ?? 1970, month: c.month ?? 1, day: c.day ?? 1)
    }

    /// Practice events (voiceRules.ts PRACTICE_EVENTS) and the battle trigger each matches: only a round's start has one.
    enum PracticeEvent: String, CaseIterable {
        case roundStart, call, judged, expired, stray, finished

        var moment: String? { self == .roundStart ? MascotVoiceRules.callStart : nil }
    }

    /// The real battle timeline's phase (the core timer model).
    enum RealPhase: String {
        case WAITING, PREP, BATTLE, DONE
    }

    /**
     * voiceRules.ts callAllowed: a battle call plays only in the foreground,
     * with her voice on, the device not silenced, and never while a surface
     * shows the real battle timer during the real battle (prep or battle).
     */
    static func callAllowed(foreground: Bool, voice: Bool, silenced: Bool, realSurface: Bool, realPhase: RealPhase) -> Bool {
        let realBattle = realSurface && (realPhase == .PREP || realPhase == .BATTLE)
        return foreground && voice && !silenced && !realBattle
    }
}

/**
 * Line timing follows `packages/shared/src/mascot/session.ts`.
 *
 *  - `MascotFigureActor.open` accepts taps only outside intro and end clips.
 *  - Idle line: `idleMs` after the later of the last interaction (pointer,
 *    key, touch, wheel, scroll) and the end of her last line, she says a line
 *    on her own, picked as a body tap would pick it (never a silent pose).
 *    Never while the floating timer is the timer or the guide runs.
 */
enum MascotLineTiming {
    static let idleMs = 30_000.0

    /// When her idle line is due.
    static func idleLineAt(lastInteraction: Double, lastLineEnd: Double) -> Double {
        max(lastInteraction, lastLineEnd) + idleMs
    }
}
