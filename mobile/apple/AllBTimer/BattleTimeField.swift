import SwiftUI

struct BattleTimeValue: Equatable {
    var hour: String
    var minute: String
    var meridiem: String

    /// The migration parser can substitute a default for malformed stored
    /// settings. Live paste must first pass the core's strict grammar.
    static func pasted(_ text: String) -> Self? {
        guard NanahoCore.parseBattleTime(text: text) >= 0,
              let parts = SessionTimeline.splitBattleTime(text) else { return nil }
        return Self(hour: parts.hour, minute: parts.minute, meridiem: parts.meridiem)
    }
}

/// A prefix belongs to the editor, never to the live timeline. An impossible
/// second digit starts over, so 19 means 09 and 00 keeps waiting for 01-09.
struct TimeSegment {
    enum Part { case hour, minute }
    let part: Part
    private(set) var pending: Int?
    /// The stored value the prefix was typed over; any other one voids it.
    private var over: String?

    private var range: ClosedRange<Int> { part == .hour ? 1...12 : 0...59 }

    init(part: Part) { self.part = part }

    func shown(_ saved: String) -> Int? { over == nil || over == saved ? pending : nil }

    mutating func type(_ digit: Int, over saved: String? = nil) -> String? {
        if let saved, shown(saved) == nil { pending = nil }
        over = saved
        if let prefix = pending {
            pending = nil
            let pair = 10 * prefix + digit
            if range.contains(pair) { return padded(pair) }
        }
        if digit * 10 <= range.upperBound {
            pending = digit
            return nil
        }
        return padded(digit)
    }

    mutating func settle(_ saved: String, step: Int = 0) -> String {
        defer { pending = nil }
        let current = shown(saved).flatMap { range.contains($0) ? $0 : nil } ?? Int(saved) ?? range.lowerBound
        return padded(range.lowerBound + (current - range.lowerBound + (step % range.count) + range.count) % range.count)
    }

    mutating func cancel() { pending = nil }

    private func padded(_ n: Int) -> String { n < 10 ? "0\(n)" : String(n) }
}

struct BattleTimeField: View {
    @ObservedObject var model: TimerAppModel
    @EnvironmentObject private var localization: LocalizationManager
    @Environment(\.setupPalette) private var palette
    @ScaledMetric(relativeTo: .title2) private var digitSize: CGFloat = 26
    @ScaledMetric(relativeTo: .footnote) private var switchWidth: CGFloat = 124
    @State private var hour = TimeSegment(part: .hour)
    @State private var minute = TimeSegment(part: .minute)
    @StateObject private var pair = DigitPair()

    var body: some View {
        BattleEntryLayout {
            digits
            meridiem
        }
        .onDisappear {
            if hour.shown(model.hour) != nil || minute.shown(model.minute) != nil { settle() }
        }
    }

    private var meridiem: some View {
        SegmentedChoice(
            label: localization.t("picker_meridiem"),
            options: SessionTimeline.meridiemOptions.map { ($0, $0) },
            selection: Binding(get: { model.meridiem }, set: { settle(meridiem: $0) }),
            large: true,
            height: boxHeight
        )
        .frame(width: min(switchWidth, 224))
        .accessibilityIdentifier("battle_meridiem")
    }

    private var size: CGFloat { min(44, digitSize) }
    private var fieldHeight: CGFloat { max(44, ceil(size * 1.42)) }
    /// The digits' box and AM / PM are one control: the same height side by side.
    private var boxHeight: CGFloat { fieldHeight + 8 }

    private var digits: some View {
        HStack(spacing: 2) {
            field(.hour, size: size)
            Text(":").font(FontLoader.timerFont(size: size)).dynamicTypeSize(.large)
                .foregroundStyle(palette.ink3)
                .accessibilityHidden(true)
            field(.minute, size: size)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .modifier(EntrySurface(focused: pair.shown != nil))
    }

    private func field(_ part: TimeSegment.Part, size: CGFloat) -> some View {
        let first = part == .hour
        let saved = first ? model.hour : model.minute
        let segment = first ? hour : minute
        let key = first ? "hour" : "minute"
        return DigitField(
            pair: pair, first: first, time: true,
            label: localization.t("picker_\(key)"), id: "battle_\(key)",
            text: segment.shown(saved).map(String.init) ?? saved, size: size
        ) { event in
            switch event {
            case let .paste(text):
                guard let value = BattleTimeValue.pasted(text) else { return }
                hour.cancel()
                minute.cancel()
                commit(value)
            case let .type(text):
                if ["a", "p"].contains(text.lowercased()) {
                    settle(meridiem: text.uppercased() + "M")
                    return
                }
                // A keyboard can deliver several digits in one insertion.
                var inHour = first
                for digit in text.decimalDigits {
                    if inHour {
                        guard let value = hour.type(digit, over: model.hour) else { continue }
                        if value != model.hour { model.hour = value }
                        inHour = false
                        pair.focus(first: false)
                    } else if let value = minute.type(digit, over: model.minute), value != model.minute {
                        model.minute = value
                    }
                }
            case .cancel, .delete:
                if first { hour.cancel() } else { minute.cancel() }
            case .submit, .blur: settle()
            case let .step(delta): settle(hourStep: first ? delta : 0, minuteStep: first ? 0 : delta)
            }
        }
        .frame(width: max(44, size * 1.7), height: fieldHeight)
        .background(RoundedRectangle(cornerRadius: SetupRadius.menuItem, style: .continuous).fill(pair.shown == first ? palette.pick : .clear))
        #if os(macOS)
        .contentShape(Rectangle())
        .onTapGesture { pair.focus(first: first) }
        #endif
    }

    private func settle(hourStep: Int = 0, minuteStep: Int = 0, meridiem: String? = nil) {
        commit(BattleTimeValue(hour: hour.settle(model.hour, step: hourStep),
                               minute: minute.settle(model.minute, step: minuteStep),
                               meridiem: meridiem ?? model.meridiem))
    }

    private func commit(_ next: BattleTimeValue) {
        if model.battle != next { model.battle = next }
    }
}

/// Let the switch wrap without creating a second pair of native text
/// fields. A resize or rotation must keep the same first responder.
private struct BattleEntryLayout: Layout {
    private let gap: CGFloat = 10

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let digits = subviews[0].sizeThatFits(.unspecified)
        let toggle = subviews[1].sizeThatFits(.unspecified)
        let width = digits.width + gap + toggle.width
        if width <= (proposal.width ?? .infinity) {
            return CGSize(width: width, height: max(digits.height, toggle.height))
        }
        return CGSize(width: max(digits.width, toggle.width), height: digits.height + gap + toggle.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let digits = subviews[0].sizeThatFits(.unspecified)
        let toggle = subviews[1].sizeThatFits(.unspecified)
        if digits.width + gap + toggle.width <= (proposal.width ?? .infinity) {
            subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: .unspecified)
            subviews[1].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: .unspecified)
        } else {
            subviews[0].place(at: bounds.origin, proposal: .unspecified)
            subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.maxY), anchor: .bottomLeading, proposal: .unspecified)
        }
    }
}
