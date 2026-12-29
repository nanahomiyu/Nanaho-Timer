import CoreText
import SwiftUI

/// Plan the complete speech before the first character appears. Only insert
/// newlines, so the reveal still counts the original spaces and Unicode scalars.
enum GuideLines {
    static let size: CGFloat = 15
    private static let cache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 128
        return cache
    }()

    /// The line broken between phrases for the bubble, then for a bubble one, two and three
    /// characters narrower: Core Text plans, SwiftUI draws, and where the drawn line comes out
    /// wider (punctuation, Bold Text) the next plan still breaks between phrases.
    static func plans(_ text: String, locale: AppLocale, width: CGFloat, type: DynamicTypeSize) -> [String] {
        let em = UIFaces.scaled(size, relativeTo: .body, dynamicTypeSize: type)
        return (0..<4).map { wrap(text, locale: locale, width: width - CGFloat($0) * em, type: type) }
    }

    static func wrap(_ text: String, locale: AppLocale, width: CGFloat, type: DynamicTypeSize) -> String {
        let points = UIFaces.scaled(size, relativeTo: .body, dynamicTypeSize: type)
        guard width > 0, width.isFinite else { return text }
        guard let font = UIFaces.ctFont(locale: locale, bold: false, size: points)
            ?? CTFontCreateUIFontForLanguage(.system, points, locale.rawValue as CFString) else { return text }
        let limit = width.rounded(.down)
        let key = "\(locale.rawValue)|\(points)|\(limit)|\(text)" as NSString
        if let cached = cache.object(forKey: key) { return cached as String }
        let result = text.components(separatedBy: "\n").map {
            paragraph($0, locale: locale, font: font, limit: limit)
        }.joined(separator: "\n")
        cache.setObject(result as NSString, forKey: key)
        return result
    }

    private static func paragraph(_ text: String, locale: AppLocale, font: CTFont, limit: CGFloat) -> String {
        guard !text.isEmpty else { return text }
        let string = NSAttributedString(string: text, attributes: [
            .font: font, NSAttributedString.Key(kCTLanguageAttributeName as String): locale.rawValue
        ])
        let setter = CTTypesetterCreateWithAttributedString(string)
        func width(_ start: Int, _ end: Int) -> CGFloat {
            let line = CTTypesetterCreateLine(setter, CFRange(location: start, length: end - start))
            return CTLineGetTypographicBounds(line, nil, nil, nil)
        }
        if width(0, string.length) <= limit { return text }

        // Core Text's dictionary can make a predicate longer than the whole
        // bubble at accessibility sizes. Only that token may split internally.
        let parts: [String]
        if locale == .english {
            var words = [String]()
            var start = text.startIndex
            for i in text.indices where text[i].isWhitespace {
                let end = text.index(after: i)
                words.append(String(text[start..<end]))
                start = end
            }
            if start < text.endIndex { words.append(String(text[start...])) }
            parts = words
        } else {
            parts = Phrases.guidePhrases(Phrases.split(text, tag: locale.rawValue), japanese: locale == .japanese)
        }
        var cuts = [0]
        var penalties: [Double] = [0]
        for part in parts {
            let start = cuts.last!
            let end = start + part.utf16.count
            if width(start, end) > limit {
                var offset = start
                for (ch, next) in zip(part, part.dropFirst()) {
                    offset += ch.utf16.count
                    cuts.append(offset)
                    let badStart = next.isWhitespace || "。！？、，」』）”.!?,♪".contains(next)
                    penalties.append(badStart || "「『（“".contains(ch) ? 100 : 20)
                }
            }
            cuts.append(end)
            penalties.append(penalty(after: part))
        }

        // Score every line, including the last, against the same measure.
        // Targeting four fifths leaves room to prefer a complete sentence
        // over squeezing the opening words of the next one onto its end.
        var best = [Double](repeating: .infinity, count: cuts.count)
        var previous = [Int](repeating: 0, count: cuts.count)
        best[0] = 0
        for end in 1..<cuts.count {
            for start in (0..<end).reversed() {
                let used = width(cuts[start], cuts[end])
                if used > limit && start < end - 1 { break }
                let fill = used / max(1, limit)
                let delta = 0.8 - fill
                let orphan = end == cuts.count - 1 && fill < 0.38 ? 4.0 : 0
                let cost = best[start] + 1 + 10 * delta * delta + penalties[start] + orphan
                if cost < best[end] {
                    best[end] = cost
                    previous[end] = start
                }
            }
        }

        var lines = [String]()
        var end = cuts.count - 1
        while end > 0 {
            let start = previous[end]
            lines.append((text as NSString).substring(with: NSRange(location: cuts[start], length: cuts[end] - cuts[start])))
            end = start
        }
        return lines.reversed().joined(separator: "\n")
    }

    private static func penalty(after part: String) -> Double {
        let word = part.trimmingCharacters(in: .whitespaces)
        guard let last = word.last else { return 8 }
        if "。！？.!?♪".contains(last) { return 0 }
        if "，、,；;".contains(last) { return 0.2 }
        if word.hasSuffix("不用") || last == "的" { return 14 }
        if "把在或讓让".contains(last) { return 3 }
        if last == "の" { return 3 }
        if ["a", "an", "the", "your", "of", "to", "or", "and", "in", "i'm", "you're"].contains(word.lowercased()) { return 2.8 }
        return 1.2
    }
}
