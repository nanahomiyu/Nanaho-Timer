import CoreText
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// Pieces the live surfaces (iOS fullscreen, macOS overlay, PiP colons) share
// for the selected look and up to six offset readouts, laid out like the
// desktop reference (`packages/shared/src/surface/TimerSurfaceView.tsx`) and Android's
// `OffsetReadouts.kt`. Every readout is boxed by its digits' ink
// (``TimerInk``), the built-in look included.

/// How a face draws its colons, in em of the digit size: the colon glyph at
/// ``scale``, raised by ``liftEm``, with ``marginLeftEm`` / ``marginRightEm``
/// around it (negative pulls the neighbours in). ``none`` keeps the face's
/// own colon in line, as 1.2.x drew it.
struct ColonStyle: Equatable, Hashable {
    var scale: CGFloat
    var liftEm: CGFloat
    var marginLeftEm: CGFloat
    var marginRightEm: CGFloat
    /// Extra rise of a colon set as its own `Text`. The full Inter raises a
    /// colon only between digits (a contextual alternate), so a lone one drops.
    var aloneLiftEm: CGFloat = 0

    static let none = ColonStyle(scale: 1, liftEm: 0, marginLeftEm: 0, marginRightEm: 0)

    /// Inter's lone colon spans -19...1067 of 2048 units: this puts its centre
    /// on the digits' (745). In line the face raises it by itself.
    private static let inter = ColonStyle(scale: 1, liftEm: 0, marginLeftEm: 0, marginRightEm: 0, aloneLiftEm: 0.108)

    /// The desktop's colon (`surface.css` `.ts-c`: 0.9em, lifted per face by
    /// ``TimerInk/Face/colonLift(scale:)``) tucked by the monospaced faces' negative margins (-0.12em each
    /// side, B612 -0.3em on the right), converted from the colon's em to the
    /// digits' em. The monos draw the colon in a full digit cell, so an
    /// untucked `MM:SS:CC` reads as three numbers.
    private static func lifted(_ id: String, scale: CGFloat, left: CGFloat, right: CGFloat) -> ColonStyle {
        ColonStyle(
            scale: scale, liftEm: TimerInk.forFace(id).colonLift(scale: scale),
            marginLeftEm: left, marginRightEm: right,
        )
    }

    private static let b612 = lifted("b612", scale: 0.9, left: 0, right: -0.27)
    private static let overpass = lifted("overpass", scale: 0.9, left: -0.108, right: -0.108)
    private static let jetbrains = lifted("jetbrains", scale: 0.9, left: -0.108, right: -0.108)
    private static let atkinson = lifted("atkinson", scale: 0.9, left: -0.108, right: -0.108)
    private static let chiron = lifted("chiron", scale: 1, left: 0, right: 0)
    private static let seg7 = lifted("seg7", scale: 1, left: 0, right: 0)

    /// The colon geometry for timer face ``id``. Flex centres its own colon
    /// (within 0.001 em) and keeps ``none``; unknown ids draw Inter.
    static func forFace(_ id: String) -> ColonStyle {
        switch id {
        case "b612": b612
        case "overpass": overpass
        case "jetbrains": jetbrains
        case "atkinson": atkinson
        case "chiron": chiron
        case "seg7": seg7
        case "flex": .none
        default: inter
        }
    }

    /// The colon needs its own run even in line (``aloneLiftEm`` does not count).
    var reshapes: Bool { scale != 1 || liftEm != 0 || marginLeftEm != 0 || marginRightEm != 0 }
}

/// The offset "SS" labels of one frame (at most six, core `MAX_OFFSETS`),
/// stored inline: every label is a Swift small string (no heap), so building,
/// copying, comparing or publishing one per frame allocates nothing. A
/// `[String]` allocated its buffer on every frame (`offsetsMs.map`), and a
/// published array shared with the renderer copied on the next in-place
/// label write. The per-frame paths fill it with `while` loops (an
/// unoptimised `for in` allocates its iterator in Debug).
struct OffsetReadoutTexts: RandomAccessCollection, Equatable, ExpressibleByArrayLiteral {
    static let capacity = 6

    private(set) var count = 0
    private var s0 = "", s1 = "", s2 = "", s3 = "", s4 = "", s5 = ""

    init() {}

    /// The configuration does not retain the array.
    init(_ labels: [String]) {
        let n = Swift.min(labels.count, Self.capacity)
        var i = 0
        while i < n {
            append(labels[i])
            i += 1
        }
    }

    init(arrayLiteral labels: String...) {
        self.init(labels)
    }

    var startIndex: Int { 0 }
    var endIndex: Int { count }

    subscript(position: Int) -> String {
        switch position {
        case 0: return s0
        case 1: return s1
        case 2: return s2
        case 3: return s3
        case 4: return s4
        default: return s5
        }
    }

    /// Readout [index] shows [label] (`index < count`).
    mutating func set(_ index: Int, _ label: String) {
        switch index {
        case 0: s0 = label
        case 1: s1 = label
        case 2: s2 = label
        case 3: s3 = label
        case 4: s4 = label
        default: s5 = label
        }
    }

    mutating func append(_ label: String) {
        guard count < Self.capacity else { return }
        count += 1
        set(count - 1, label)
    }

    mutating func removeAll() {
        count = 0
    }

    /// The shown labels only (a cleared slot keeps its old string).
    static func == (a: Self, b: Self) -> Bool {
        guard a.count == b.count else { return false }
        var i = 0
        while i < a.count {
            if a[i] != b[i] { return false }
            i += 1
        }
        return true
    }
}

/// A readout split at its colons into at most three digit groups
/// (`MM`, `SS`, `CC`; minutes may grow past two digits), each a Swift small
/// string (no heap): the SwiftUI surfaces swap these into a fixed view
/// structure per frame instead of concatenating `Text`s.
struct TimerReadoutSegments: Equatable {
    var first = ""
    var second = ""
    var third = ""
    /// Number of groups (1-3).
    var count = 0

    init(_ text: String) {
        let done: Bool? = text.utf8.withContiguousStorageIfAvailable { b in
            var start = 0
            var i = 0
            var n = 0
            while i <= b.count {
                if i == b.count || b[i] == 0x3A {
                    let part = String(decoding: UnsafeBufferPointer(rebasing: b[start..<i]), as: UTF8.self)
                    if n == 0 {
                        first = part
                    } else if n == 1 {
                        second = part
                    } else {
                        third = part
                    }
                    n += 1
                    start = i + 1
                }
                i += 1
            }
            count = min(n, 3)
            return true
        }
        if done == nil {
            first = text
            count = 1
        }
    }
}

/// The main readout of a SwiftUI live surface (iOS fullscreen, macOS overlay)
/// when its colons are tinted or reshaped: a FIXED structure (digit group,
/// colon, digit group, colon, digit group) whose texts swap per frame, so a
/// frame never concatenates `Text`s. The caller's font, digit colour,
/// `monospacedDigit` and kerning reach every group through the environment;
/// a colon takes ``colon`` (nil keeps the digit colour) and ``style``.
struct TimerReadoutText: View {
    let text: String
    let colon: Color?
    var style: ColonStyle = .none
    /// Digit size in points (the colon's scale, lift and margins are em of it).
    var size: CGFloat = 0
    /// The face at ``ColonStyle/scale`` of ``size`` for a reshaping style.
    var colonFont: Font?

    var body: some View {
        if colon == nil, !style.reshapes {
            Text(text)
        } else {
            segmented
        }
    }

    private var segmented: some View {
        let s = TimerReadoutSegments(text)
        return HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(s.first)
            if s.count > 1 {
                colonView
                Text(s.second)
            }
            if s.count > 2 {
                colonView
                Text(s.third)
            }
        }
    }

    @ViewBuilder private var colonView: some View {
        // A `Text.font(nil)` would not be "inherit": only set a real font.
        let glyph = (colonFont.map { Text(":").font($0) } ?? Text(":"))
            .padding(.leading, style.marginLeftEm * size)
            .padding(.trailing, style.marginRightEm * size)
            .offset(y: -(style.liftEm + style.aloneLiftEm) * size)
        if let colon {
            glyph.foregroundStyle(colon)
        } else {
            glyph
        }
    }
}

/// The outline halo the core asks for below its opacity threshold: two soft
/// shadows of the halo colour hug the glyphs (`text-shadow` on the desktop).
struct LiveHalo: ViewModifier {
    let color: Color?
    let radius: CGFloat

    func body(content: Content) -> some View {
        if let color {
            content
                .shadow(color: color, radius: radius)
                .shadow(color: color, radius: radius / 2)
        } else {
            content
        }
    }
}

/// The offset readouts as a rail (under the digits: up to three per row
/// spread edge to edge, four to six in two rows of ceil(n / 2) columns) or
/// one side column. Tags (`+8s`) in the body face when [tags] is set. Each
/// value is boxed by its ink, so ``Style/rowGap`` is the gap between two rows'
/// digits and the rail's edges are the outer digits' ink.
struct OffsetReadoutGrid: View {
    struct Style {
        var valueFont: Font
        /// The value face's digit ink and the value size (points).
        var valueInk: TimerInk.Face
        var valueSize: CGFloat
        var valueColor: Color
        var tagFont: Font
        var tagColor: Color
        var tagGap: CGFloat
        var rowGap: CGFloat
        var columnGap: CGFloat
        var halo: Color?
        var haloRadius: CGFloat
        #if os(macOS)
        var liveDemo: MacLivePreviewClock? = nil
        var fontId: String = "inter"
        #endif
    }

    /// The frame's labels; the grid shows those in ``range``.
    let texts: OffsetReadoutTexts
    /// Every readout's tag (configuration, shared, never sliced), or nil.
    let tags: [String]?
    let style: Style
    /// nil = rail; `.trailing` / `.leading` = a side column aligned that way.
    var column: HorizontalAlignment?
    /// The readouts this grid shows (a side column shows half of them).
    let range: Range<Int>

    init(texts: OffsetReadoutTexts, tags: [String]?, style: Style, column: HorizontalAlignment? = nil, range: Range<Int>? = nil) {
        self.texts = texts
        self.tags = tags
        self.style = style
        self.column = column
        self.range = range ?? 0..<texts.count
    }

    /// Layout "sides": the first `ceil(n / 2)` readouts in a right-aligned
    /// column left of the digits, the rest in a left-aligned column right of
    /// them. Built in the surface bodies on every frame, so the columns index
    /// into the frame's labels and the shared tags instead of slicing them
    /// into new arrays.
    static func sides(texts: OffsetReadoutTexts, tags: [String]?, style: Style) -> (left: OffsetReadoutGrid, right: OffsetReadoutGrid) {
        let half = (texts.count + 1) / 2
        return (
            OffsetReadoutGrid(texts: texts, tags: tags, style: style, column: .trailing, range: 0..<half),
            OffsetReadoutGrid(texts: texts, tags: tags, style: style, column: .leading, range: half..<texts.count),
        )
    }

    var body: some View {
        if let column {
            VStack(alignment: column, spacing: style.rowGap) {
                ForEach(range, id: \.self) { cell($0) }
            }
        } else {
            let n = range.count
            let slots = n == 1 ? 2 : n
            let cols = slots <= 3 ? slots : (slots + 1) / 2
            let rows = (slots + cols - 1) / cols
            VStack(spacing: style.rowGap) {
                ForEach(0..<rows, id: \.self) { r in
                    HStack(spacing: 0) {
                        ForEach(0..<cols, id: \.self) { c in
                            if c > 0 { Spacer(minLength: style.columnGap) }
                            let i = r * cols + c
                            if i < n {
                                cell(range.lowerBound + i)
                            } else {
                                // A short last row (or the 1.2.x empty second
                                // slot) keeps its columns under the first row.
                                cell(range.lowerBound).hidden()
                            }
                        }
                    }
                }
            }
        }
    }

    /// Readout `i` of the frame (an index into ``texts`` and ``tags``).
    private func cell(_ i: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: style.tagGap) {
            if let tags, i < tags.count {
                Text(tags[i])
                    .font(style.tagFont)
                    .foregroundStyle(style.tagColor)
                    .fixedSize()
                    .modifier(LiveHalo(color: style.halo, radius: style.haloRadius))
            }
            let value = Text(texts[i])
                .font(style.valueFont)
                .foregroundStyle(style.valueColor)
                .monospacedDigit()
                .inkBoxed(style.valueInk, size: style.valueSize)
            #if os(macOS)
            if let liveDemo = style.liveDemo {
                let bleed = ceil(max(style.halo != nil ? style.haloRadius * 4 : 0, style.valueSize * 0.25))
                value.hidden().overlay {
                    MacLiveDigitsView(
                        demo: liveDemo,
                        offsetIndex: i,
                        fontId: style.fontId,
                        size: style.valueSize,
                        digitColor: NSColor(style.valueColor),
                        colonColor: nil,
                        colonStyle: .none,
                        haloColor: style.halo.map { NSColor($0) },
                        haloRadius: style.haloRadius,
                        bleed: bleed
                    )
                    .padding(-bleed)
                }
            } else {
                value
                    .modifier(LiveHalo(color: style.halo, radius: style.haloRadius))
            }
            #else
            value
                .modifier(LiveHalo(color: style.halo, radius: style.haloRadius))
            #endif
        }
    }
}

#if canImport(UIKit)
/// The iOS fullscreen readout, boxed by its ink and sized to fill: the
/// readout's ink width (``PiPCardLayout/inkSize``: the advance with the face's
/// tucked colons, minus the digits' side bearings) is measured once per shape
/// (length and colon positions; the digits are tabular) at a reference size
/// with Core Text and cached, and the digit size scales linearly to the
/// available width, capped at ``heightCap`` of the available height (Android's
/// `fitTimerTextSizePx`). A fixed group structure (``TimerReadoutText``)
/// cannot shrink itself, so the size is fitted here for every look.
struct FittedTimerReadout: View {
    let text: String
    let colon: Color?
    var style: ColonStyle = .none
    let fontId: String
    /// Largest digit size as a fraction of the available height.
    var heightCap: CGFloat = 0.5
    var referenceText: String? = nil
    /// Room the rhythm aids take beside / under the digits (none = the
    /// aids-off fit exactly; Window Accent takes none).
    var reserve: PiPCardLayout.CueReserve = .none
    /// What the box can be exceeded by on each side before the aids meet the screen's edge, a side
    /// column or the offsets (negative: they are inside it).
    var clear: CGSize = .zero

    var body: some View {
        GeometryReader { geo in
            let size = Self.fittedSize(text: referenceText ?? text, fontId: fontId, style: style, available: geo.size, heightCap: heightCap,
                                       reserve: reserve, clear: clear)
            TimerReadoutText(
                text: text,
                colon: colon,
                style: style,
                size: size,
                colonFont: style.reshapes ? FontLoader.timerFont(id: fontId, size: size * style.scale) : nil,
            )
                .font(FontLoader.timerFont(id: fontId, size: size))
                .monospacedDigit()
                .lineLimit(1)
                .inkBoxed(TimerInk.forFace(fontId), size: size)
                .anchorPreference(key: CueRowKey.self, value: .bounds) { CueRow(bounds: $0, size: size) }
                .padding(.leading, reserve.leftEm * size)
                .padding(reserve.laneAbove ? .top : .bottom, reserve.laneEm * size)
                .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    private struct Key: Hashable {
        var fontId: String
        var style: ColonStyle
        var shape: UInt64
    }

    /// Reference size of the cached measures (Core Text advances are linear in size).
    private static let refSize: CGFloat = 100
    @MainActor private static var inkWidths: [Key: CGFloat] = [:]

    @MainActor
    static func fittedSize(text: String, fontId: String, style: ColonStyle, available: CGSize, heightCap: CGFloat = 0.5,
                           reserve: PiPCardLayout.CueReserve = .none, clear: CGSize = .zero) -> CGFloat {
        guard available.width > 0, available.height > 0 else { return 1 }
        let shape = text.utf8.withContiguousStorageIfAvailable { PiPCardGlyphs.shape($0) } ?? UInt64(text.utf8.count)
        let key = Key(fontId: fontId, style: style, shape: shape)
        let natural: CGFloat
        if let cached = inkWidths[key] {
            natural = cached
        } else {
            natural = measure(text: text, fontId: fontId, style: style)
            inkWidths[key] = natural
        }
        var cap = available.height * heightCap
        if reserve != .none {
            // The gutter joins the width; the lane must fit under the cap too.
            let ink = TimerInk.forFace(fontId)
            cap = min(cap, available.height * 0.9 / (ink.height + reserve.laneEm))
        }
        guard natural > 0 else { return cap }
        let out = reserve.out(text: text, fontId: fontId, style: style, width: natural / refSize)
        if out != CueOut() {
            // The digits stay centred with their gutter and lane: a large circle and the brackets'
            // way in are whole around them.
            let ink = TimerInk.forFace(fontId), left = reserve.leftEm
            let top = reserve.laneAbove ? reserve.laneEm : 0, bottom = reserve.laneEm - top
            let wide = natural / refSize + max(2 * out.left - left, 2 * out.right + left)
            let high = ink.height + max(2 * out.top - top + bottom, 2 * out.bottom + top - bottom)
            cap = min(cap, (available.width + 2 * clear.width) / wide)
            if out.top > 0 || out.bottom > 0 { cap = min(cap, (available.height + 2 * clear.height) / high) }
        }
        return max(1, min(refSize * available.width / (natural + reserve.leftEm * refSize), cap))
    }

    /// Ink width of the readout at ``refSize``.
    private static func measure(text: String, fontId: String, style: ColonStyle) -> CGFloat {
        let base = FontLoader.uiKitTimerFont(id: fontId, size: refSize)
        let tnum: [[UIFontDescriptor.FeatureKey: Any]] = [[
            .type: kNumberSpacingType,
            .selector: kMonospacedNumbersSelector,
        ]]
        let font = UIFont(descriptor: base.fontDescriptor.addingAttributes([.featureSettings: tnum]), size: refSize)
        return PiPCardLayout.inkSize(text, font: font, ink: TimerInk.forFace(fontId), colonStyle: style).width
    }
}
#endif
