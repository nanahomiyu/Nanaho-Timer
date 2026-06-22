import CoreMedia
import Foundation

/// Supported PiP render-rate presets for manual performance testing.
enum PiPFrameRate: Int, CaseIterable, Identifiable, Sendable {
    case fps10 = 10
    case fps15 = 15
    case fps30 = 30
    case fps60 = 60
    case fps120 = 120

    static let defaultValue: PiPFrameRate = .fps10

    var id: Int { rawValue }

    var label: String { "\(rawValue) fps" }

    var intervalNs: UInt64 { 1_000_000_000 / UInt64(rawValue) }

    var sampleTimescale: CMTimeScale { CMTimeScale(rawValue) }
}
