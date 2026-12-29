#if os(iOS)
import AVFoundation
import UIKit

/// DEBUG only: `-pipAudioLog 1` writes the PiP audio session's moves and, once a second,
/// the session category, the app state, the PiP state and the frames enqueued so far to
/// `Documents/pip-audio.log` (one JSON object per line), to show that a floating card keeps
/// floating and drawing across the category moves. A Release build compiles the calls to nothing.
@MainActor
enum DebugPiPAudio {
    #if DEBUG
    static var enqueued = 0
    private static let on = AppDefaults.store.string(forKey: "pipAudioLog") != nil
    private static var ticker: DispatchSourceTimer?

    static func log(_ event: String, _ fields: [String: Any] = [:]) {
        guard on else { return }
        startTicker()
        write(event, fields)
    }

    /// The controller whose PiP state the ticker reports.
    static weak var controller: PiPTimerController?

    private static func startTicker() {
        guard ticker == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { MainActor.assumeIsolated { write("tick", [:]) } }
        t.resume()
        ticker = t
    }

    private static func write(_ event: String, _ fields: [String: Any]) {
        var row = fields
        row["event"] = event
        row["uptime_s"] = (CACurrentMediaTime() * 1000).rounded() / 1000
        row["category"] = AVAudioSession.sharedInstance().category.rawValue
        row["app"] = ["active", "inactive", "background"][min(UIApplication.shared.applicationState.rawValue, 2)]
        row["floating"] = controller?.isActive ?? false
        row["enqueued"] = enqueued
        if let controller {
            row["queued_ms"] = controller.debugVideoLeadMs
            row["backpressure"] = controller.debugBackpressure
            row["recoveries"] = controller.debugLayerRecoveries
            row["pool_misses"] = controller.debugPoolMisses
        }
        guard let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
              let data = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]) else { return }
        let url = dir.appendingPathComponent("pip-audio.log")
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
    static var enqueued: Int {
        get { 0 }
        set {}
    }
    static weak var controller: PiPTimerController?
    @inline(__always) static func log(_ event: String, _ fields: [String: Any] = [:]) {}
    #endif
}
#endif
