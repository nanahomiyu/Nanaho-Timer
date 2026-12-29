import SwiftUI

/// The overlay card's natural size, known before it is drawn: a preview scales
/// it right in its first frame instead of drawing it unscaled and correcting
/// itself from a measurement. Kept per layout (digits share one advance), so
/// neither the clock nor the size slider measures anything.
@MainActor
enum MacCardSize {
    /// The scale previews lay the card out at.
    static let reference: CGFloat = 2

    private struct Key: Hashable {
        let characters: Int
        let offsets: Int
        let scale: CGFloat
        let font: String
        let tints: Bool
        let sides: Bool
        let tags: [String]?
        let rhythm: [Int32]?
        let reduced: Bool
    }

    private static var cache: [Key: CGSize] = [:]
    /// Count layouts to detect remeasurement during a resize.
    private(set) static var measured = 0

    static func of(_ card: MacOverlayCard) -> CGSize {
        let key = Key(
            characters: card.timerText.utf8.count, offsets: card.offsetTexts.count, scale: card.scale, font: card.look.font,
            tints: card.look.tintsColons, sides: card.sides, tags: card.tagTexts, rhythm: card.rhythm,
            reduced: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        )
        if let hit = cache[key] { return hit }
        if cache.count > 64 { cache.removeAll() }
        var bare = card
        bare.measuring = true
        let size = NSHostingController(rootView: bare).sizeThatFits(in: CGSize(width: 10_000, height: 10_000))
        cache[key] = size
        measured += 1
        return size
    }
}

/// The card shrunk to its box, never grown.
struct FittedOverlayCard: View {
    let card: MacOverlayCard

    var body: some View {
        let natural = MacCardSize.of(card)
        GeometryReader { box in
            card
                .scaleEffect(min(1, box.size.width / max(natural.width, 1), box.size.height / max(natural.height, 1)))
                .position(x: box.size.width / 2, y: box.size.height / 2)
        }
    }
}
