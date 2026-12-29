import CoreGraphics

/// Hand animation delays match `handMotion.ts`. The core changes the hand
/// at contact. Only the display waits. Allow one transition at a time,
/// even with rest off and several presses in one frame.
struct PracticeHandMotion {
    typealias Hand = (kinds: [Int], rings: [Bool])
    static let size = 5
    static let washMs = 67.0
    static let haloMs = 133.0
    static let swellMs = 167.0
    /// The others go dark, the used card goes and the new one starts to rise.
    static let execMs: Int64 = 233
    static let fadeMs = 200.0
    /// The row closes this long after that.
    static let closeMs = 300.0
    static let shiftMs = 500.0
    static let riseMs = 1_000.0
    /// 300 canvas units below its place, in slot pitches of 119.
    static let rise = 2.52

    struct Tap {
        let prevHand: Hand
        let slot: Int
        let at: Int64
        /// The core's unlock instant: the end of the rest.
        let unlock: Int64
        /// The pressed card only lights up, and the new hand is there at once when it goes.
        fileprivate(set) var still: Bool
        var execAt: Int64 { at + execMs }
    }

    private(set) var nextHand: Hand
    private(set) var tap: Tap?

    init(_ hand: Hand = ([], [])) { nextHand = hand }

    mutating func use(slot: Int, at ms: Int64, nextHand: Hand, unlock: Int64, reduced: Bool = false) {
        guard self.nextHand.kinds.indices.contains(slot) else { return }
        // Start from the core's last hand, never from positions sampled mid-deal.
        tap = Tap(prevHand: self.nextHand, slot: slot, at: ms, unlock: unlock, still: reduced)
        self.nextHand = nextHand
    }

    /// Turning motion off ends a deal; turning it on again never replays it.
    mutating func settle() { tap?.still = true }

    func resting(_ ms: Int64) -> Bool {
        guard let tap else { return false }
        return ms >= tap.at && ms < tap.unlock
    }

    func inTransition(_ ms: Int64) -> Bool {
        guard let tap else { return false }
        return Double(ms - tap.execAt) < (tap.still ? 0 : Self.riseMs)
    }

    func moving(_ ms: Int64) -> Bool { resting(ms) || inTransition(ms) }

    /// A card and its way from its seat, in slot pitches.
    struct Card {
        let kind: Int
        let ringed: Bool
        let slot: Int
        /// The place whose key number it wears.
        var seat: Int
        var dx: CGFloat = 0
        var dy: CGFloat = 0
        /// 1 = ready, else how far the rest has opened, clockwise from noon.
        var open: CGFloat = 1
    }

    /// The pressed card, over its seat.
    struct Used {
        let kind: Int
        let ringed: Bool
        let slot: Int
        var scale: CGFloat = 1
        var flash: Float = 0
        /// 0 = no ring (reduced motion).
        var haloScale: CGFloat = 0
        var alpha: Float = 1
        /// Its key number goes at once when the others go dark.
        var numbered = true
    }

    struct Frame {
        fileprivate let hand: Hand
        fileprivate var firstShifted = size
        fileprivate var shift: CGFloat = 0
        fileprivate var rise: CGFloat = 0
        fileprivate var before = false
        fileprivate(set) var used: Used?
        fileprivate(set) var open: CGFloat = 1

        /// Indexed by the slot it ends in. Nothing is dealt before the used card goes.
        func card(at slot: Int) -> Card? {
            guard hand.kinds.indices.contains(slot) else { return nil }
            let dealt = slot == size - 1
            if dealt && before { return nil }
            let shifted = !dealt && slot >= firstShifted
            let old = before && shifted ? slot + 1 : slot
            return Card(kind: hand.kinds[old], ringed: hand.rings[old], slot: slot, seat: old,
                        dx: shifted ? shift : 0, dy: dealt ? rise : 0, open: open)
        }
    }

    /// The hand at `ms`, sampled from the round clock: a late event or a skipped
    /// frame lands at the same pose.
    func frame(at ms: Double) -> Frame {
        guard let tap else { return Frame(hand: nextHand) }
        let since = ms - Double(tap.execAt)
        var frame = Frame(hand: since < 0 ? tap.prevHand : nextHand)
        if since >= 0, ms < Double(tap.unlock) {
            frame.open = since / Double(tap.unlock - tap.execAt)
        }
        guard since < (tap.still ? 0 : Self.riseMs) else { return frame }
        frame.before = since < 0
        frame.firstShifted = tap.slot
        frame.shift = Self.remaining((since - Self.closeMs) / Self.shiftMs)
        frame.rise = Self.rise * Self.remaining(since / Self.riseMs)
        if since < Self.fadeMs {
            let age = max(0, ms - Double(tap.at))
            // Light, ring and size reach their end and stay: the whole card fades.
            frame.used = Used(
                kind: tap.prevHand.kinds[tap.slot], ringed: tap.prevHand.rings[tap.slot], slot: tap.slot,
                scale: tap.still ? 1 : 1 + 0.02 * Self.unit(age / Self.swellMs),
                flash: Float(0.8 * Self.unit(age / Self.washMs)),
                haloScale: tap.still ? 0 : 0.5 + 0.73 * (1 - Self.remaining(age / Self.haloMs)),
                alpha: Float(1 - Self.unit(since / Self.fadeMs)),
                numbered: frame.before
            )
        }
        return frame
    }

    private static func unit(_ t: Double) -> Double { min(1, max(0, t)) }

    /// What is left of a way under `1 - (1 - t)^2`.
    private static func remaining(_ t: Double) -> Double {
        let v = 1 - unit(t)
        return v * v
    }
}
