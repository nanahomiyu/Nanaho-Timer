import Foundation
import QuartzCore

/**
 * In DEBUG or with MASCOT_MEASURE enabled, `-mascotMeasure <seconds>`
 * logs the time from mount to first picture, then
 * after that many seconds the pictures drawn and the grid frames missed over the
 * window, to `Documents/mascot-measure.log` (one JSON object per line). With
 * `-mascotTaps "<s>,<s>,..."` it taps her body that many seconds after her first
 * picture and logs the selected clip. `-mascotNow YYYY-MM-DDTHH:mm` sets the
 * local time used for greetings, tap rules and the start call's day seed.
 * `-mascotMemory "played=a,b;queue=c,d"` seeds her tap memory with clip IDs.
 * Each voiced clip is logged with its start time on the uptime clock.
 * A shipped Release build compiles the calls to nothing.
 */
@MainActor
enum MascotMeasure {
    #if DEBUG || MASCOT_MEASURE
    /// The faked local wall time and when it was read (the fake runs on from there).
    private nonisolated static let fake: (at: Date, from: Double)? = {
        guard let raw = AppDefaults.store.string(forKey: "mascotNow") else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        return f.date(from: raw).map { ($0, CACurrentMediaTime()) }
    }()

    /// Her local clock (faked by `-mascotNow`).
    nonisolated static func now() -> Date {
        guard let fake else { return Date() }
        return fake.at.addingTimeInterval(CACurrentMediaTime() - fake.from)
    }

    /// Her tap memory at the start (`-mascotMemory "played=a,b;queue=c,d"`), or nil.
    static func startMemory() -> MascotTapMemory? {
        guard let raw = AppDefaults.store.string(forKey: "mascotMemory") else { return nil }
        var m = MascotTapMemory()
        for part in raw.split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1)
            guard kv.count == 2 else { continue }
            let ids = kv[1].split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if kv[0] == "played" { m.played = ids } else if kv[0] == "queue" { m.queue = ids }
        }
        return m
    }

    /// Log the clip ID and kind (tap, greeting, call, cue or practice) when playback starts.
    static func said(_ id: String, _ kind: String) {
        guard fake != nil || seconds != nil || AppDefaults.store.string(forKey: "mascotTaps") != nil else { return }
        log(["event": "voice", "clip": id, "kind": kind, "uptime_s": CACurrentMediaTime()])
    }

    private static let seconds: Double? = {
        let d = AppDefaults.store
        guard d.object(forKey: "mascotMeasure") != nil else { return nil }
        let s = d.double(forKey: "mascotMeasure")
        return s > 0 ? s : nil
    }()
    private static var run = 0

    static func started(_ model: MascotStageModel) {
        guard seconds != nil else { return }
        run += 1
        log(["event": "start", "run": run])
    }

    static func firstPicture(_ model: MascotStageModel) {
        if let taps = AppDefaults.store.string(forKey: "mascotTaps") {
            for s in taps.split(separator: ",").compactMap({ Double($0) }) {
                DispatchQueue.main.asyncAfter(deadline: .now() + s) { [weak model] in
                    MainActor.assumeIsolated {
                        guard let director = model?.director else { return }
                        log(["event": "tap", "at_s": s, "clip": director.tap(x: 0.5, y: 0.46) ?? "none"])
                    }
                }
            }
        }
        guard let seconds else { return }
        let id = run
        log(["event": "first_picture", "run": id, "first_draw_ms": (model.firstDrawMs ?? -1).rounded()])
        let p0 = model.painter?.pictures ?? 0
        let m0 = model.painter?.missed ?? 0
        let t0 = CACurrentMediaTime()
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak model] in
            MainActor.assumeIsolated {
                guard id == run, let model, let painter = model.painter else { return }
                log([
                    "event": "window", "run": id, "seconds": (CACurrentMediaTime() - t0),
                    "pictures": painter.pictures - p0, "missed": painter.missed - m0,
                ])
            }
        }
    }

    static func stopped() {
        guard seconds != nil else { return }
        log(["event": "stopped", "run": run])
        run += 1
    }

    private static func log(_ row: [String: Any]) {
        guard let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
              let data = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]) else { return }
        let url = dir.appendingPathComponent("mascot-measure.log")
        var line = data
        line.append(0x0A)
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile()
            h.write(line)
            try? h.close()
        } else {
            try? line.write(to: url)
        }
    }
    #else
    @inline(__always) nonisolated static func now() -> Date { Date() }
    @inline(__always) static func said(_ id: String, _ kind: String) {}
    @inline(__always) static func startMemory() -> MascotTapMemory? { nil }
    @inline(__always) static func started(_ model: MascotStageModel) {}
    @inline(__always) static func firstPicture(_ model: MascotStageModel) {}
    @inline(__always) static func stopped() {}
    #endif
}
