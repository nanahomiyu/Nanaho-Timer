import CoreGraphics
import Foundation

/// Where the advanced-mode offset readouts sit on the PiP card.
///
/// The renderer reserves a band for the readouts and fits the main timer into
/// what is left, so the two never compete for the same pixels (the old
/// "grow-to-fill timer squishes the offsets" bug). ``auto`` switches to
/// ``sides`` once the card is much wider than tall - a super-thin strip reads
/// better with the readouts in the side columns (vertically centred, free to
/// use the full height) than crammed into a sliver of a bottom row. ``bottom``
/// and ``sides`` let the user force either layout on a borderline card.
///
/// Shared across both Apple targets (the macOS overlay has no PiP, but
/// ``TimerAppModel`` - which persists the choice - is compiled for both).
enum PiPOffsetLayout: String, CaseIterable, Identifiable, Sendable {
    case auto
    case bottom
    case sides

    static let defaultValue: PiPOffsetLayout = .auto

    var id: String { rawValue }

    /// Localization key for the segmented-control label (resolved by the
    /// caller through ``LocalizationManager``).
    var titleKey: String {
        switch self {
        case .auto: return "pip_offset_layout_auto"
        case .bottom: return "pip_offset_layout_bottom"
        case .sides: return "pip_offset_layout_sides"
        }
    }

    /// Aspect (width / height) at or above which ``auto`` resolves to
    /// ``sides``. 3.2 keeps a normal card (and borderline shapes like
    /// 460×145 ≈ 3.17) on the bottom row, and only flips genuinely thin-wide
    /// strips to the sides where the timer has spare horizontal room.
    static let autoSideAspect: CGFloat = 3.2

    /// Resolve ``auto`` against a concrete card size; ``bottom``/``sides``
    /// pass through unchanged. Returns `true` when the offsets should use the
    /// side columns.
    func usesSides(cardWidth: CGFloat, cardHeight: CGFloat) -> Bool {
        switch self {
        case .bottom: return false
        case .sides: return true
        case .auto: return cardHeight > 0 && cardWidth >= Self.autoSideAspect * cardHeight
        }
    }
}
