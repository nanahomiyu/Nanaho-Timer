#if DEBUG && os(iOS)
import SwiftUI

/// In debug builds, `-pipOpen <steps>` logs PiP window sizes.
/// Each step is `WxH:aids` (aids = off, accent, hwBelow,
/// hwAbove, gutter, all, allAbove). The hook puts the battle 2-3 minutes ahead (PREP, aids drawn),
/// sets a loud card ground (window and digits segment cleanly in a
/// screenshot), starts PiP and, per step, sets the size
/// and the aids, waits for the window, logs the system-reported window size
/// to `Documents/pip-measure.log` and writes `ready-<n>`. Each step waits
/// for `shot-<n>` or a 20 s timeout.
@MainActor
enum DebugPiPMeasure {
    private static func value(_ flag: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    static var steps: [(size: CGSize, aids: String)]? {
        guard let raw = value("-pipOpen") else { return nil }
        return raw.split(separator: ",").compactMap { item in
            let parts = item.split(separator: ":")
            let wh = parts[0].split(separator: "x").compactMap { Double($0) }
            guard wh.count == 2 else { return nil }
            return (CGSize(width: wh[0], height: wh[1]), parts.count > 1 ? String(parts[1]) : "off")
        }
    }

    static func rhythm(_ name: String) -> [Int32] {
        typealias S = Customization.RhythmSlot
        let base = Customization.rhythmDefault
        func c(_ e: [Int: Int32]) -> [Int32] { Customization.rhythm(base, with: e) }
        switch name {
        case "off": return c([S.aids: 0])
        case "hwBelow": return c([S.aids: 3])
        case "hwAbove": return c([S.aids: 3, S.highwayLane: 1])
        case "gutter": return c([S.aids: 25, S.ring: 1])
        case "all": return c([S.aids: 31, S.ring: 1])
        case "allAbove": return c([S.aids: 31, S.ring: 1, S.highwayLane: 1])
        default: return base
        }
    }

    /// ContentView: battle 2-3 minutes ahead, the loud look, then hand the card its inputs.
    static func prepare(model: TimerAppModel, open: () -> Void) async {
        guard let steps, let first = steps.first else { return }
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        model.setRhythm(rhythm(first.aids))
        model.setPipSize(first.size)
        model.setAdvancedMode(false)
        model.setLook(Customization.SurfaceLook(digitRgba: 0xFFFF_FFFF, groundRgba: 0xFF00_FFFF), for: .pip)
        DebugSetupDemo.setBattleTime(model, lead: 150)
        open()
    }

    /// Start PiP, then walk the steps.
    static func run(model: TimerAppModel, controller: PiPTimerController) async {
        guard let steps else { return }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let log = docs.appendingPathComponent("pip-measure.log")
        try? FileManager.default.removeItem(at: log)
        var lines: [String] = []
        func write(_ line: String) {
            lines.append(line)
            try? lines.joined(separator: "\n").appending("\n").write(to: log, atomically: true, encoding: .utf8)
        }
        func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        await sleep(2.5)
        controller.startPictureInPicture()
        var waited = 0.0
        while !controller.isActive, waited < 10 { await sleep(0.25); waited += 0.25 }
        write("start active=\(controller.isActive)")
        for (n, step) in steps.enumerated() {
            model.setRhythm(rhythm(step.aids))
            model.setPipSize(step.size)
            await sleep(3.5)
            let card = controller.debugCardSize
            let fs = controller.debugTimerPointSize
            let win = controller.windowSize.map { "\(Int($0.width))x\(Int($0.height))" } ?? "nil"
            write("step \(n) user=\(Int(step.size.width))x\(Int(step.size.height)) aids=\(step.aids) card=\(card.width)x\(card.height) fs=\(fs) window=\(win)")
            let shot = docs.appendingPathComponent("shot-\(n)")
            try? FileManager.default.removeItem(at: shot)
            try? "\(n)".write(to: docs.appendingPathComponent("ready-\(n)"), atomically: true, encoding: .utf8)
            var w = 0.0
            while !FileManager.default.fileExists(atPath: shot.path), w < 20 { await sleep(0.2); w += 0.2 }
        }
        write("done")
    }
}
#endif
