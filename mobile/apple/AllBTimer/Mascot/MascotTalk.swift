import Foundation

/*
 * Her lines type out and her mouth moves with them:
 * Swift port of ui/src/mascot/talk.ts, so every platform draws the same mouth
 * on the same frame. Pure
 * functions of whole milliseconds since the line (or its page) began and the
 * line's length: code points (Unicode scalars), newlines excluded.
 */
enum MascotTalk {
    /// Milliseconds per character at normal text speed.
    static let revealMs = 25
    /// Her mouth's steps while the text appears, repeating; 1 is the talking shape's least opening (0, outside the reveal, her face's rest mouth).
    static let steps = [1, 2, 3, 1, 2]
    static let stepMinMs = 80
    static let stepSpread = 61

    /// Characters that show (code points, newlines excluded).
    static func length(_ text: String) -> Int {
        var n = 0
        for s in text.unicodeScalars where s != "\n" { n += 1 }
        return n
    }

    /// When the reveal is over and her mouth closes (ms after the start).
    static func endMs(_ len: Int) -> Int { len * revealMs }

    /// Characters shown `ms` after the start: the first at once, then one every `revealMs`.
    static func revealCount(_ ms: Int, _ len: Int) -> Int {
        guard ms >= 0, len > 0 else { return 0 }
        return min(len, ms / revealMs + 1)
    }

    /// How long her mouth's step `i` lasts (ms).
    static func stepMs(_ i: Int) -> Int {
        let h = UInt32(truncatingIfNeeded: i + 1) &* 0x9E37_79B1
        return stepMinMs + Int(h >> 16) % stepSpread
    }

    /// Her mouth `ms` after the start of a line of `len` characters typing out (at rest, 0, outside the reveal).
    static func mouth(_ ms: Int, _ len: Int) -> Int {
        guard ms >= 0, ms < endMs(len) else { return 0 }
        var start = 0
        var i = 0
        while true {
            start += stepMs(i)
            if ms < start { return steps[i % steps.count] }
            i += 1
        }
    }

    /// UTF-16 offset in `text` after its first `count` shown characters (newlines are not counted).
    static func cut(_ text: String, _ count: Int) -> Int {
        guard count > 0 else { return 0 }
        var n = 0
        var i = 0
        for s in text.unicodeScalars {
            i += s.utf16.count
            if s != "\n" {
                n += 1
                if n == count { break }
            }
        }
        return i
    }

    /// Whole ms from a span in ms (every platform floors the same way).
    static func wholeMs(_ ms: Double) -> Int {
        guard ms.isFinite else { return ms > 0 ? Int.max / 2 : Int.min / 2 }
        return Int(ms.rounded(.down))
    }
}

/// How many characters of her bubble show (published on its own, so only the bubble redraws as it types).
@MainActor
final class MascotTyped: ObservableObject {
    @Published var count = 0
}
