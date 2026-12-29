import Combine
import QuartzCore
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
#if canImport(AppKit)
import AppKit
#endif

// The control family of the setup screen, its sheets, the guide and the Practice
// pages: cards over a sky ground, rounded UI faces, one
// accent. Choosing something changes its fill, never its outline, and a ring means
// keyboard focus and nothing else (``KeyNavigation``).

// MARK: - Environment

private struct SetupPaletteKey: EnvironmentKey {
    static let defaultValue = SetupPalette(isDark: false)
}

extension EnvironmentValues {
    /// The setup palette, set once at the screen's root from the resolved theme.
    var setupPalette: SetupPalette {
        get { self[SetupPaletteKey.self] }
        set { self[SetupPaletteKey.self] = newValue }
    }
}

// MARK: - Card

/// The scrolling cards' surface: the crisp translucent card on every OS.
/// Liquid Glass stays on the floating chrome (the Start dock, the
/// header circles, sheets): glass cards refracted their scrolling neighbours and
/// cost GPU time on every scrolled frame at 120 Hz. One solid fill per card,
/// nothing sampled from behind it, the same drawing in every frame.
struct SetupCardBackground: View {
    var cornerRadius: CGFloat = SetupRadius.card
    @Environment(\.setupPalette) private var palette
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape.fill(palette.surf)
            .shadow(color: palette.cardShadow, radius: 10, y: 4)
            .overlay(shape.strokeBorder(palette.hairline(contrast == .increased)))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

extension View {
    func setupCard(padding: CGFloat = SetupSize.card, cornerRadius: CGFloat = SetupRadius.card) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(SetupCardBackground(cornerRadius: cornerRadius))
    }
}

// MARK: - Text

struct CardTitle: View {
    let text: String
    @Environment(\.setupPalette) private var palette

    var body: some View {
        Text(text)
            .uiText(SetupType.title, bold: true, relativeTo: .headline)
            .foregroundStyle(palette.ink)
            .accessibilityAddTraits(.isHeader)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A row's label and its one-line hint.
struct RowText: View {
    let label: String
    var hint: String?
    @Environment(\.setupPalette) private var palette
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .uiText(SetupType.row, bold: true, relativeTo: .subheadline)
                .foregroundStyle(palette.ink)
                .fixedSize(horizontal: false, vertical: true)
            if let hint {
                Text(hint)
                    .uiText(SetupType.hint, relativeTo: .footnote)
                    .foregroundStyle(palette.hint(contrast == .increased))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct HintText: View {
    let text: String
    @Environment(\.setupPalette) private var palette
    @Environment(\.colorSchemeContrast) private var contrast

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .uiText(SetupType.hint, relativeTo: .footnote)
            .foregroundStyle(palette.hint(contrast == .increased))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A hairline between the rows of a card's stack.
struct RowDivider: View {
    @Environment(\.setupPalette) private var palette
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Rectangle().fill(palette.hairline(contrast == .increased)).frame(height: 1)
            .accessibilityHidden(true)
    }
}

/// Lays a row out side by side, or stacked at accessibility text sizes (a
/// label that wraps to one word per line next to a control helps no one).
struct AdaptiveRow<Leading: View, Trailing: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let leading: Leading
    let trailing: Trailing

    init(@ViewBuilder leading: () -> Leading, @ViewBuilder trailing: () -> Trailing) {
        self.leading = leading()
        self.trailing = trailing()
    }

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 10) {
                leading
                trailing
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(alignment: .center, spacing: 16) {
                // The control keeps its width and the words wrap instead, but
                // never below a readable column (a 320 pt Split View broke the
                // Sync Region title one character per line).
                leading.frame(minWidth: 100, maxWidth: .infinity, alignment: .leading)
                trailing.layoutPriority(1)
            }
            .frame(minHeight: 44)
        }
    }
}

// MARK: - Press + focus

/// Where a control is painted inside its touch target. Small artwork stands in
/// a larger target; a row reaches 8 past its words into the card's padding.
struct SetupHighlight: Equatable {
    var x: CGFloat = 0
    var y: CGFloat = 0
    static let row = Self(x: -8)
    static let swatch = Self(x: 7, y: 7)
    static let segment = Self(x: SetupSize.segmentInset, y: SetupSize.segmentInset)
}

private struct SetupHoverBlocked: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Something stands over these controls (a sheet, an open popover): no
    /// hover wash, no link pointer, no tooltip under it.
    var setupHoverBlocked: Bool {
        get { self[SetupHoverBlocked.self] }
        set { self[SetupHoverBlocked.self] = newValue }
    }
}

#if os(macOS)
/// Rows that slide under a resting pointer during a scroll are not being
/// pointed at: no wash (and no redraw) until the page has stood still for
/// `rest`, whatever moved it. The start and end of a live scroll say little:
/// SwiftUI sends both for every notch of a mouse wheel.
@MainActor
final class SetupScrollQuiet {
    static let shared = SetupScrollQuiet()
    static let rest: TimeInterval = 0.15
    private(set) var scrolling = false
    let ended = PassthroughSubject<Void, Never>()
    private var last = 0.0
    private var watch: [NSObjectProtocol] = []

    func moved() {
        last = CACurrentMediaTime()
        guard !scrolling else { return }
        scrolling = true
        wait(Self.rest)
    }

    /// One timer for a whole scroll, not one per step.
    private func wait(_ delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            let left = Self.rest - (CACurrentMediaTime() - last)
            if left > 0.001 { return wait(left) }
            scrolling = false
            ended.send()
        }
    }

    private init() {
        func on(_ name: Notification.Name, _ act: @escaping @MainActor (SetupScrollQuiet) -> Void) {
            watch.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { if let self { act(self) } }
            })
        }
        on(NSScrollView.didLiveScrollNotification) { $0.moved() }
        // Fingers lifted from a page that already rested start nothing.
        on(NSScrollView.didEndLiveScrollNotification) { if $0.scrolling { $0.moved() } }
    }
}

/// Whether a button shows its wash. Every move over it says where the pointer
/// is; under a cover nothing does, so what was known goes with the cover's
/// arrival and the first move after it asks again.
struct SetupHover: Equatable {
    /// The last event had the pointer over the button. A scroll changes it for
    /// row after row, and only the one it ends on may draw.
    private(set) var inside = false
    private(set) var on = false

    mutating func pointer(over: Bool, accepts: Bool, scrolling: Bool) {
        inside = over && accepts
        on = inside && !scrolling
    }

    mutating func accepts(_ yes: Bool) { if !yes { self = SetupHover() } }
    mutating func scrollEnded() { on = inside }
}

/// Held by reference: only a change of `on` may redraw the button.
private final class HoverBox { var hover = SetupHover() }

private struct SetupHelp: ViewModifier {
    let text: String
    @Environment(\.setupHoverBlocked) private var blocked
    func body(content: Content) -> some View { content.help(blocked ? "" : text) }
}
#endif

extension View {
    /// A tooltip, silent under a sheet or a popover.
    @ViewBuilder
    func setupHelp(_ text: String) -> some View {
        #if os(macOS)
        modifier(SetupHelp(text: text))
        #else
        help(text)
        #endif
    }
}

/// What a control is painted with, in every state. The button style paints it, so
/// no label carries a fill or a text colour of its own.
enum SetupPaint: Equatable {
    /// The label is the picture (a colour, an icon).
    case plain
    /// On glass: the system draws the surface, we only darken it.
    case glass
    case main
    case stop
    case quiet
    /// The one prominent word of a sheet (Done).
    case pick
    case tile(on: Bool)
    /// Opens or switches something, over the full width.
    case row
    case segment(on: Bool)
    case half
    case item(on: Bool)

    func fill(_ p: SetupPalette, hovered: Bool, pressed: Bool) -> Color {
        switch self {
        case .plain: return .clear
        case .glass: return pressed ? p.ink.opacity(0.10) : hovered ? p.ink.opacity(0.06) : .clear
        case .main: return pressed ? p.primaryPress : hovered ? p.primaryHover : p.primary
        case .stop: return pressed || hovered ? p.sealPress : p.seal
        case .quiet: return pressed ? p.surf3 : hovered ? p.wellHover : p.well
        case .pick: return pressed || hovered ? p.wellHover : p.pick
        case let .tile(on): return pressed ? p.surf3 : on ? p.pick : hovered ? p.well : p.surf2
        case .row, .item: return pressed ? p.well : hovered ? p.surf2 : .clear
        case let .segment(on): return pressed && !on ? p.wellHover : .clear
        case .half: return pressed ? p.surf3 : hovered ? p.wellHover : .clear
        }
    }

    func ink(_ p: SetupPalette, hovered: Bool, pressed: Bool) -> Color {
        switch self {
        case .main: return p.onPrimary
        case .stop: return p.onSeal
        case let .segment(on): return on ? p.onSlab : hovered || pressed ? p.ink : p.ink3
        case let .item(on): return on ? p.accent : p.ink
        default: return p.ink
        }
    }

    func border(_ p: SetupPalette, hovered: Bool, increased: Bool) -> (color: Color, width: CGFloat)? {
        switch self {
        case .plain, .glass, .segment, .main, .stop: return nil
        // Increase Contrast gives every filled shape its edge back.
        default: return increased && self != .row && self != .half ? (p.line2, 1) : nil
        }
    }

    /// Its parent clips, or it touches its neighbours: the ring goes inside.
    var ringInside: Bool {
        switch self {
        case .row, .segment, .half, .item: return true
        default: return false
        }
    }

    /// Rows and parts of a control only change their fill; glass moves by itself.
    var scales: Bool {
        switch self {
        case .plain, .main, .stop, .quiet, .pick, .tile: return true
        default: return false
        }
    }
}

/// The surface under a label: fill and, with Increase Contrast, its edge.
struct SetupPaintLayer<S: InsettableShape>: View {
    let shape: S
    let paint: SetupPaint
    var hovered = false
    var pressed = false
    @Environment(\.setupPalette) private var palette
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let border = paint.border(palette, hovered: hovered, increased: contrast == .increased)
        shape.fill(paint.fill(palette, hovered: hovered, pressed: pressed))
            .overlay { if let border { shape.strokeBorder(border.color, lineWidth: border.width) } }
            .allowsHitTesting(false)
    }
}

/// Paint, press and keyboard ring of every button. Reduce Motion keeps the
/// colours and drops the movement.
struct SetupPressStyle<S: InsettableShape>: ButtonStyle {
    let paint: SetupPaint
    let shape: S
    var highlight = SetupHighlight()
    /// False where the label draws its own disabled look.
    var dimsDisabled = true

    func makeBody(configuration: Configuration) -> some View {
        PressBody(configuration: configuration, paint: paint, shape: shape, highlight: highlight, dimsDisabled: dimsDisabled)
    }

    struct PressBody: View {
        let configuration: Configuration
        let paint: SetupPaint
        let shape: S
        let highlight: SetupHighlight
        let dimsDisabled: Bool
        @Environment(\.setupPalette) private var palette
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.isFocused) private var focused
        @Environment(\.isEnabled) private var enabled

        #if os(macOS)
        @State private var hovered = false
        @State private var box = HoverBox()
        @Environment(\.setupHoverBlocked) private var blocked
        @Environment(\.controlActiveState) private var activation
        private var acceptsHover: Bool { Self.acceptsHover(enabled: enabled, blocked: blocked, activation: activation) }

        /// The pointer can press this button: not under a sheet or a popover, not in an inactive window.
        static func acceptsHover(enabled: Bool, blocked: Bool, activation: ControlActiveState) -> Bool {
            enabled && !blocked && activation != .inactive
        }

        private var showHover: Bool { hovered && acceptsHover && !configuration.isPressed }

        private func hover(_ change: (inout SetupHover) -> Void) {
            change(&box.hover)
            if hovered != box.hover.on { hovered = box.hover.on }
        }
        #else
        private var showHover: Bool { false }
        #endif

        var body: some View {
            let pressed = configuration.isPressed && enabled
            let button = configuration.label
                #if os(macOS)
                // Each move, not only the way in: a cover that closes over a resting
                // pointer sends no second way in.
                .onContinuousHover { phase in
                    var over = false
                    if case .active = phase { over = true }
                    hover { $0.pointer(over: over, accepts: acceptsHover, scrolling: SetupScrollQuiet.shared.scrolling) }
                }
                .onReceive(SetupScrollQuiet.shared.ended) { hover { $0.scrollEnded() } }
                .modifier(MascotOnChange(value: acceptsHover) { yes in hover { $0.accepts(yes) } })
                .setupPointer(enabled: acceptsHover)
                #endif
                .foregroundStyle(paint.ink(palette, hovered: showHover, pressed: pressed))
                .background { if paint != .glass { surface(pressed) } }
                // Over the glass: under it the system would blur it away.
                .overlay { if paint == .glass { surface(pressed) } }
                .animation(SetupMotion.colour, value: pressed)
                .animation(SetupMotion.hover, value: showHover)
                .opacity(enabled || !dimsDisabled ? 1 : 0.42)
                .scaleEffect(pressed && paint.scales && !reduceMotion ? 0.97 : 1)
                .animation(reduceMotion ? nil : SetupMotion.press, value: pressed)
                .overlay {
                    if focused && enabled {
                        KeyRing(shape: shape, inside: paint.ringInside).padding(.horizontal, highlight.x).padding(.vertical, highlight.y)
                    }
                }
            // The fill can shrink under the pointer. Its hit target must
            // stay put through release and while springing back.
            if paint.scales { button.contentShape(shape) } else { button }
        }

        private func surface(_ pressed: Bool) -> some View {
            SetupPaintLayer(shape: shape, paint: paint, hovered: showHover, pressed: pressed)
                .padding(.horizontal, highlight.x)
                .padding(.vertical, highlight.y)
        }
    }
}

#if os(macOS)
private extension View {
    @ViewBuilder
    func setupPointer(enabled: Bool) -> some View {
        if #available(macOS 15, *) {
            pointerStyle(enabled ? .link : nil)
        } else {
            self
        }
    }
}
#endif

extension View {
    /// One of our buttons: painted, pressed and ringed by ``SetupPressStyle``.
    @ViewBuilder func setupButton<S: InsettableShape>(
        _ paint: SetupPaint, in shape: S, highlight: SetupHighlight = SetupHighlight(), dimsDisabled: Bool = true
    ) -> some View {
        let button = buttonStyle(SetupPressStyle(paint: paint, shape: shape, highlight: highlight, dimsDisabled: dimsDisabled))
            .ownFocusRing()
        // Otherwise a scroll view cancels a press after 10 pt of travel.
        // The button must own both gestures. A drag on its label eats taps.
        switch (paint, highlight) {
        case (.glass, _), (.main, _), (.stop, _), (.quiet, _), (.pick, _), (.segment, .segment):
            button.simultaneousGesture(DragGesture(minimumDistance: 0))
        default:
            button
        }
    }

    /// Drops the system focus ring where the OS lets us draw our own
    /// (iOS 17 / macOS 14); older systems keep theirs.
    @ViewBuilder
    func ownFocusRing() -> some View {
        if #available(iOS 17, macOS 14, *) {
            self.focusEffectDisabled()
        } else {
            self
        }
    }
}

// MARK: - Switch

/// A setting row: words, hint and the system switch are one button over the full
/// width, and one switch to assistive technology. The switch itself takes no
/// touch and no focus: the figure in the corner can stand over it.
struct SetupSwitch<Label: View>: View {
    @Binding var isOn: Bool
    @ViewBuilder let label: () -> Label

    var body: some View { Toggle(isOn: $isOn, label: label).toggleStyle(SwitchRow()) }
}

private struct SwitchRow: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration) }

    private struct Row: View {
        let configuration: Configuration
        @Environment(\.setupPalette) private var palette
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.dynamicTypeSize) private var typeSize

        /// At the largest sizes the words take the whole width and the switch stands below, as in Settings.
        private var layout: AnyLayout {
            typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 16))
        }

        var body: some View {
            Button {
                withAnimation(SetupMotion.stateChange(reduceMotion: reduceMotion)) { configuration.isOn.toggle() }
            } label: {
                layout {
                    configuration.label
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Toggle(isOn: configuration.$isOn) { EmptyView() }
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(palette.switchOn)
                        #if os(macOS)
                        .controlSize(.large)
                        #endif
                        .fixedSize()
                        #if os(macOS)
                        .focusable(false)
                        #endif
                        .allowsHitTesting(false)
                }
                .padding(.vertical, 6)
                .frame(minHeight: SetupSize.row)
                .fixedSize(horizontal: false, vertical: true)
                .contentShape(Rectangle())
            }
            .setupButton(.row, in: RoundedRectangle(cornerRadius: SetupRadius.row, style: .continuous), highlight: .row)
            .accessibilityRepresentation {
                Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
            }
        }
    }
}

extension View {
    /// Whatever animates around it, this changes at once: a face, or words that turn into others.
    func unanimated() -> some View {
        transaction {
            $0.animation = nil
            $0.disablesAnimations = true
        }
    }
}

/// A round header control: 44 of glass, nothing else.
extension View {
    func headerCircle() -> some View { modifier(HeaderCircle()) }
}

private struct HeaderCircle: ViewModifier {
    @Environment(\.setupPalette) private var palette
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.setupFrozen) private var frozen

    func body(content: Content) -> some View {
        content
            .frame(width: SetupSize.control, height: SetupSize.control)
            .background { if frozen != nil { Circle().fill(palette.surf) } }
            .clipShape(Circle())
            .contentShape(Circle())
            .adaptiveGlass(in: Circle(), isDark: palette.isDark)
            .overlay {
                if frozen != nil || contrast == .increased {
                    Circle().strokeBorder(palette.hairline(contrast == .increased), lineWidth: 1)
                }
            }
            .contentShape(Circle())
    }
}

// MARK: - Segmented

private struct SegmentTabStop: ViewModifier {
    let selected: Bool

    func body(content: Content) -> some View {
        if #available(iOS 17, macOS 14, *) {
            content.focusable(selected).ownFocusRing()
        } else {
            content
        }
    }
}

/// Equal segments. The ideal width is the widest label's (allowing the small
/// scale a label may take), so `ViewThatFits` stacks the choice before any one
/// segment would cut its word short.
struct EqualCells: Layout {
    static let scale: CGFloat = 0.85

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let count = CGFloat(max(subviews.count, 1))
        let widest = subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? ceil(widest * Self.scale) * count
        let cell = ProposedViewSize(width: width / count, height: nil)
        return CGSize(width: width, height: subviews.map { $0.sizeThatFits(cell).height }.max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let cell = bounds.width / CGFloat(max(subviews.count, 1))
        for (i, segment) in subviews.enumerated() {
            segment.place(at: CGPoint(x: bounds.minX + cell * CGFloat(i), y: bounds.minY),
                          proposal: ProposedViewSize(width: cell, height: bounds.height))
        }
    }
}

/// Choices in rows of `columns` (or the most that fit at `minimum` wide and
/// leave no row short), every
/// one the same width and the tallest one's height, whatever each says or the
/// face it says it in.
struct EqualTiles: Layout {
    var columns = 1
    var minimum: CGFloat?
    var spacing: CGFloat = 0

    private func columns(in width: CGFloat, count: Int) -> Int {
        guard let minimum else { return columns }
        let fit = max(1, Int((width + spacing) / (minimum + spacing)))
        return (1...fit).last { count.isMultiple(of: $0) } ?? 1
    }

    private func cell(_ width: CGFloat, _ columns: Int, _ subviews: Subviews) -> CGSize {
        let w = max(0, (width - spacing * CGFloat(columns - 1)) / CGFloat(columns))
        return CGSize(width: w, height: subviews.map { $0.sizeThatFits(ProposedViewSize(width: w, height: nil)).height }.max() ?? 0)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let widest = subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? widest * CGFloat(columns) + spacing * CGFloat(columns - 1)
        let columns = columns(in: width, count: subviews.count)
        let rows = CGFloat((subviews.count + columns - 1) / columns)
        return CGSize(width: width, height: rows * cell(width, columns, subviews).height + max(0, rows - 1) * spacing)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let columns = columns(in: bounds.width, count: subviews.count)
        let size = cell(bounds.width, columns, subviews)
        for (i, view) in subviews.enumerated() {
            view.place(at: CGPoint(x: bounds.minX + CGFloat(i % columns) * (size.width + spacing),
                                   y: bounds.minY + CGFloat(i / columns) * (size.height + spacing)),
                       proposal: ProposedViewSize(size))
        }
    }
}

/// The slab under the chosen segment.
private struct SegmentThumb: View {
    @Environment(\.setupPalette) private var palette
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Capsule(style: .circular).fill(palette.slab)
            .shadow(color: palette.slabShadow, radius: 3, y: 1)
            .overlay { if contrast == .increased { Capsule(style: .circular).strokeBorder(palette.ink3, lineWidth: 1) } }
    }
}

/// Segmented choice: a track without an outline, the slab slides to the new
/// choice. Use circular caps because a continuous capsule can leave a bar at either end.
struct SegmentedChoice<Value: Hashable>: View {
    let label: String
    let options: [(value: Value, title: String)]
    @Binding var selection: Value
    var symbol: ((Value) -> String)?
    var iconsOnly = false
    var large = false
    /// Digits (a rate, a window) use the timer face and never wrap or stack.
    var digits = false
    /// The whole track's height, for a control that sits beside a field.
    var height: CGFloat = SetupSize.control
    /// A drawing in place of the words (they stay the spoken name).
    var picture: ((Value, Bool) -> AnyView)?
    /// Another word for VoiceOver where the segment shows a bare number.
    var spoken: ((Value) -> String)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled
    @Environment(\.dynamicTypeSize) private var dynamicType
    @FocusState private var focused: Value?
    @Namespace private var namespace
    private static var inset: CGFloat { SetupSize.segmentInset }

    var body: some View {
        Group {
            if !iconsOnly && !digits && picture == nil {
                ViewThatFits(in: .horizontal) {
                    track()
                    // Four or more in pairs before they become a tall list.
                    if options.count > 3, options.count.isMultiple(of: 2) { track(columns: 2) }
                    track(columns: 1)
                }
            } else {
                track()
            }
        }
        // The new choice takes the focus once it is a stop, whoever chose it.
        .modifier(MascotOnChange(value: selection) { next in
            if focused != nil, options.contains(where: { $0.value == next }) { focused = next }
        })
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
        .accessibilityValue(options.first { $0.value == selection }.map(name) ?? "")
    }

    private func name(_ option: (value: Value, title: String)) -> String {
        spoken?(option.value) ?? option.title
    }

    @ViewBuilder private func words(_ title: String) -> some View {
        if digits {
            Text(title)
                .uiNumber(15)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        } else {
            Text(title)
                .uiText(large ? 15 : SetupType.control, bold: true, relativeTo: .footnote)
                // Two lines only where there is a space to break at: a single word shrinks instead.
                .lineLimit(dynamicType.isAccessibilitySize && title.contains(" ") ? 2 : 1)
                .multilineTextAlignment(.center)
                // A little under the cells' own, which count the padding too.
                .minimumScaleFactor(EqualCells.scale - 0.07)
        }
    }

    @ViewBuilder private func track(columns: Int? = nil) -> some View {
        let vertical = columns != nil
        let layout = vertical ? AnyLayout(EqualTiles(columns: columns ?? 1)) : iconsOnly ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(EqualCells())
        let row = layout {
            ForEach(options.indices, id: \.self) { i in
                let option = options[i]
                let on = option.value == selection
                Button { choose(i) } label: {
                    HStack(spacing: 6) {
                        if let symbol {
                            Image(systemName: symbol(option.value))
                                .font(.system(size: iconsOnly ? 16 : 14, weight: .semibold))
                        }
                        if let picture {
                            picture(option.value, on)
                        } else if !iconsOnly {
                            words(option.title)
                        }
                    }
                    .padding(.horizontal, iconsOnly ? 0 : digits ? 2 : 6)
                    .padding(.vertical, !iconsOnly && dynamicType.isAccessibilitySize ? 6 : 0)
                    .frame(minWidth: iconsOnly ? 44 : nil, maxWidth: iconsOnly ? 44 : .infinity,
                           minHeight: iconsOnly ? 44 : height - 2 * Self.inset, maxHeight: iconsOnly ? 44 : .infinity)
                    .background {
                        if on {
                            SegmentThumb()
                                .padding(iconsOnly ? Self.inset : 0)
                                .matchedGeometryEffect(id: "seg", in: namespace)
                        }
                    }
                    // The segment owns the track's full height, edge to edge.
                    .padding(.vertical, iconsOnly || vertical ? 0 : Self.inset)
                    .contentShape(Rectangle())
                }
                .setupButton(.segment(on: on), in: Capsule(style: .circular),
                             highlight: iconsOnly ? .segment : SetupHighlight(y: vertical ? 0 : Self.inset), dimsDisabled: false)
                // One tab stop: the chosen segment, or the first with none chosen.
                // The one with the focus stays a stop until the focus has moved on: without one AppKit
                // gives the focus to the window's first control and scrolls there.
                .modifier(SegmentTabStop(selected: on || focused == option.value
                    || (i == 0 && !options.contains { $0.value == selection })))
                .focused($focused, equals: option.value)
                .accessibilityLabel(name(option))
                .accessibilityAddTraits(on ? [.isSelected] : [])
                .setupHelp(name(option))
            }
        }
        .padding(.horizontal, iconsOnly ? 0 : Self.inset)
        .padding(.vertical, vertical ? Self.inset : 0)
        .frame(minHeight: iconsOnly ? 44 : height)
        .fixedSize(horizontal: false, vertical: true)
        .modifier(SegmentedTrackSurface(vertical: vertical, iconsOnly: iconsOnly))
        .opacity(enabled ? 1 : 0.42)
        if #available(iOS 17, macOS 14, *) {
            row.onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .home, .end]) { key in
                guard key.modifiers.intersection([.command, .control, .option, .shift]).isEmpty else { return .ignored }
                switch key.key {
                case .home: move(to: 0)
                case .end: move(to: options.count - 1)
                case .leftArrow, .upArrow: step(-1)
                default: step(1)
                }
                return .handled
            }
        } else {
            #if os(macOS)
            row.onMoveCommand { step($0 == .left || $0 == .up ? -1 : 1) }
            #else
            row
            #endif
        }
    }

    private func step(_ delta: Int) {
        guard let i = options.firstIndex(where: { $0.value == (focused ?? selection) }) else { return }
        move(to: (i + delta + options.count) % options.count)
    }

    /// A key moved the choice. A press of a segment that still has the focus turns no ring on.
    private func move(to i: Int) {
        if focused != nil { KeyNavigation.shared.moved() }
        choose(i)
    }

    private func choose(_ i: Int) {
        let next = options[i].value
        withAnimation(SetupMotion.stateChange(reduceMotion: reduceMotion)) { selection = next }
    }
}

// MARK: - Popover picker

/// A transient Mac popover can close on mouse-down before the button
/// acts on mouse-up. Suppress only that click. A time guard also dropped
/// independent presses after a choice, Escape or a tap outside.
struct ChoiceOpenState: Equatable {
    private(set) var open = false
    private var closingClick: Int?

    @MainActor private static var currentClick: Int? {
        #if os(macOS)
        if let event = NSApp.currentEvent, event.type == .leftMouseDown || event.type == .leftMouseUp {
            return event.eventNumber
        }
        #endif
        return nil
    }

    @MainActor mutating func press() { press(click: Self.currentClick) }

    mutating func press(click: Int?) {
        defer { closingClick = nil }
        if let click, click == closingClick { return }
        open.toggle()
    }

    @MainActor mutating func dismissed() { dismissed(click: Self.currentClick) }

    mutating func dismissed(click: Int?) {
        guard open else { return }
        open = false
        closingClick = click
    }

    @MainActor static func binding(_ state: Binding<ChoiceOpenState>) -> Binding<Bool> {
        Binding(get: { state.wrappedValue.open }, set: { if !$0 { state.wrappedValue.dismissed() } })
    }
}

struct ChoiceGrid<Value: Hashable>: View {
    let label: String
    let options: [(value: Value, title: String)]
    @Binding var selection: Value
    var optionFont: ((Value) -> Font?)?
    let palette: SetupPalette
    let dismiss: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                Text(label)
                    .uiText(SetupType.hint, bold: true, relativeTo: .caption)
                    .foregroundStyle(palette.ink3)
                    .padding(.horizontal, 12)
                    .padding(.top, 4)
                    .accessibilityAddTraits(.isHeader)
                LazyVGrid(columns: [GridItem(.flexible(minimum: 160))], spacing: 2) {
                    ForEach(options.indices, id: \.self) { i in
                        option(options[i])
                    }
                }
            }
            .padding(8)
        }
        .frame(width: 260)
        .frame(maxHeight: 440)
        .background(palette.surf)
        .environment(\.setupPalette, palette)
        #if os(macOS)
        .onExitCommand(perform: dismiss)
        #endif
    }

    private func option(_ option: (value: Value, title: String)) -> some View {
        let on = option.value == selection
        return Button {
            selection = option.value
            dismiss()
        } label: {
            HStack(spacing: 8) {
                Group {
                    if let font = optionFont?(option.value) {
                        Text(option.title).font(font)
                    } else {
                        Text(option.title).uiText(15, bold: true)
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                Spacer(minLength: 6)
                if on {
                    Image(systemName: "checkmark").font(.system(size: 13, weight: .bold))
                }
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: SetupSize.control)
            .contentShape(Rectangle())
        }
        .setupButton(.item(on: on), in: RoundedRectangle(cornerRadius: SetupRadius.menuItem, style: .continuous))
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }
}

extension View {
    /// A popover that stays a popover on iPhone (iOS 16.4+); a half sheet
    /// before that. macOS popovers are native.
    @ViewBuilder
    func choicePopover<Content: View>(isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> Content) -> some View {
        #if os(iOS)
        if #available(iOS 16.4, *) {
            // No fixed arrow edge: iOS 18.1+ honours one strictly, and a
            // `.bottom` edge put the header pickers' popover above the
            // button with no room, as a zero-height sliver.
            self.popover(isPresented: isPresented) {
                content().tellsMascot().presentationCompactAdaptation(.popover)
            }
        } else {
            self.sheet(isPresented: isPresented) {
                content().tellsMascot().presentationDetents([.medium])
            }
        }
        #else
        self.popover(isPresented: isPresented, arrowEdge: .bottom) {
            content()
                .environment(\.setupHoverBlocked, false)
                .background(MacOutsideClickDismiss { isPresented.wrappedValue = false }.frame(width: 0, height: 0))
        }
        #endif
    }
}

// MARK: - Slider

/// Every way to move a slider (drag, track tap, keyboard, VoiceOver) lands on
/// the same grid. Ticks are counted, so 0.05 steps never drift.
struct SetupSliderGrid {
    let range: ClosedRange<Double>
    let step: Double

    func snap(_ raw: Double, advancing delta: Int = 0) -> Double {
        guard raw.isFinite else { return range.lowerBound }
        let bounded = min(max(raw, range.lowerBound), range.upperBound)
        let origin = range.contains(0) ? 0 : range.lowerBound
        let tick = ((bounded - origin) / step).rounded() + Double(delta)
        return min(range.upperBound, max(range.lowerBound, origin + tick * step))
    }
}

/// A labelled slider with its value on the right. `onChange` runs on every
/// step (live preview), `onCommit` once when the edit ends (persist).
struct SetupSlider: View {
    let label: String
    var hint: String?
    /// False when a surrounding header already names the value.
    var showsHeader = true
    let value: Double
    let range: ClosedRange<Double>
    let step: Double
    let display: String
    var accessibilityValue: String?
    let onChange: (Double) -> Void
    var onCommit: () -> Void = {}
    /// The value now, not the one this body was built with: two samples can
    /// arrive before SwiftUI redraws.
    var current: (() -> Double)?
    var onEditingChanged: (Bool) -> Void = { _ in }
    @State private var dragging = false
    @Environment(\.setupPalette) private var palette
    @Environment(\.dynamicTypeSize) private var dynamicType

    /// An arrow key or an assistive step: one step of the setting, saved at once.
    func advance(_ delta: Int) { apply(current?() ?? value, advancing: delta) }

    private func apply(_ raw: Double, advancing delta: Int = 0) {
        let next = SetupSliderGrid(range: range, step: step).snap(raw, advancing: delta)
        if next != (current?() ?? value) { onChange(next) }
        // A track tap, a key or VoiceOver sends no matching end of a drag.
        if !dragging || delta != 0 { onCommit() }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if showsHeader {
                // The value goes under the label at the accessibility sizes
                // (a 320 pt column broke "Approa-ch" beside "700 ms").
                let layout = dynamicType.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                    : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
                layout {
                    RowText(label: label, hint: hint)
                    if !dynamicType.isAccessibilitySize { Spacer(minLength: 8) }
                    Text(display)
                        .uiNumber(14)
                        .foregroundStyle(palette.ink)
                        .fixedSize()
                        .accessibilityHidden(true)
                }
            }
            // No `step:` on the Slider itself (iOS 26 draws a tick per step,
            // a second "track" under a 400-step range); values snap here.
            Slider(
                value: Binding(get: { current?() ?? value }, set: { apply($0) }),
                // A range of one step has nowhere to go, and the system's slider takes none.
                in: range.lowerBound < range.upperBound ? range : range.lowerBound...(range.lowerBound + step),
                onEditingChanged: { editing in
                    dragging = editing
                    onEditingChanged(editing)
                    if !editing { onCommit() }
                }
            ) {
                Text(label)
            }
            // The label row above names it (macOS would draw it again inline);
            // VoiceOver still reads the label.
            .labelsHidden()
            .tint(palette.accent)
            .frame(minHeight: 44)
            .modifier(SliderKeys(step: advance))
            .accessibilityValue(accessibilityValue ?? display)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: advance(1)
                case .decrement: advance(-1)
                @unknown default: break
                }
            }
        }
    }
}

/// The arrow keys move one step of the setting, not a share of the range.
struct SliderKeys: ViewModifier {
    let step: (Int) -> Void

    @available(iOS 17, macOS 14, *)
    static func delta(_ key: KeyEquivalent) -> Int { key == .leftArrow || key == .downArrow ? -1 : 1 }

    func body(content: Content) -> some View {
        if #available(iOS 17, macOS 14, *) {
            content.onKeyPress(keys: [.leftArrow, .downArrow, .rightArrow, .upArrow], phases: [.down, .repeat]) { key in
                guard key.modifiers.intersection([.command, .control, .option, .shift]).isEmpty else { return .ignored }
                KeyNavigation.shared.moved()
                step(Self.delta(key.key))
                return .handled
            }
        } else {
            content
        }
    }
}

// MARK: - Stepper

/// `[ - | + ]`: one capsule, two 48 pt halves, holding repeats. The macOS
/// system stepper is a pair of 10 pt arrows, so both platforms share this one.
struct StepPill: View {
    let label: String
    let value: String
    let canDecrease: Bool
    let canIncrease: Bool
    let identifier: String
    let step: (Int) -> Void
    @Environment(\.setupPalette) private var palette

    var body: some View {
        HStack(spacing: 0) {
            half("minus", -1, enabled: canDecrease)
            Rectangle().fill(palette.line2).frame(width: 1, height: 20)
            half("plus", 1, enabled: canIncrease)
        }
        .background(palette.well)
        .clipShape(Capsule(style: .circular))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
        .accessibilityValue(value)
    }

    private func half(_ symbol: String, _ delta: Int, enabled: Bool) -> some View {
        Button { step(delta) } label: {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 56, height: SetupSize.control)
                .contentShape(Rectangle())
        }
        .setupButton(.half, in: UnevenRoundedRectangle(
            topLeadingRadius: delta < 0 ? 22 : 0, bottomLeadingRadius: delta < 0 ? 22 : 0,
            bottomTrailingRadius: delta > 0 ? 22 : 0, topTrailingRadius: delta > 0 ? 22 : 0
        ))
        .modifier(HoldRepeats())
        .disabled(!enabled)
        .accessibilityLabel("\(label) \(delta > 0 ? "+" : "-")")
        .accessibilityValue(value)
        .accessibilityIdentifier("\(identifier)_\(delta > 0 ? "add" : "subtract")")
    }
}

private struct HoldRepeats: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 17, macOS 14, *) {
            content.buttonRepeatBehavior(.enabled)
        } else {
            content
        }
    }
}

// MARK: - Entry field

/// The one look of everything typed into: a filled, outlined box, its border in
/// the accent while it is edited, crimson while its text is not a value.
struct EntrySurface: ViewModifier {
    var focused = false
    var invalid = false
    var radius = SetupRadius.field
    @Environment(\.setupPalette) private var palette
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(shape.fill(palette.surf2))
            .overlay {
                shape.strokeBorder(
                    invalid ? palette.seal : focused ? palette.accent : palette.fieldLine(contrast == .increased),
                    lineWidth: invalid || focused ? 1.5 : 1
                )
                .allowsHitTesting(false)
            }
    }
}

// MARK: - Buttons

/// A standalone action keeps its full label (including padding) inside the
/// button. A separate interactive background can steal taps in that padding.
struct ActionButton<S: InsettableShape, Label: View>: View {
    let paint: SetupPaint
    let shape: S
    var standalone = true
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @Environment(\.setupPalette) private var palette
    @Environment(\.setupFrozen) private var frozen

    #if os(macOS)
    @Environment(\.controlActiveState) private var activation
    #endif

    var body: some View {
        if #available(iOS 26, macOS 26, *), frozen == nil, standalone {
            let tint = paint.fill(palette, hovered: false, pressed: false)
            Button(action: action) {
                label()
                    .foregroundStyle(paint.ink(palette, hovered: false, pressed: false))
                    #if os(macOS)
                    // Inactive windows lose the glass tint. Keep the ink legible.
                    .background { if activation == .inactive { shape.fill(tint) } }
                    #endif
                    .adaptiveGlass(in: shape, isDark: palette.isDark, tint: tint)
            }
            .setupButton(.glass, in: shape)
        } else {
            Button(action: action, label: label)
                .setupButton(paint, in: shape)
        }
    }
}

/// The screen's one filled button.
struct PrimaryPillButton: View {
    var standalone = true
    let title: String
    var systemImage: String?
    let action: () -> Void
    @Environment(\.setupPalette) private var palette
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        ActionButton(paint: .main, shape: Capsule(), standalone: standalone, action: action) {
            PillWords(titles: [title], systemImage: systemImage)
        }
        // Its own colour under it, in the light only (`shadow.main`).
        .background {
            if !palette.isDark, enabled {
                Capsule().fill(palette.primary).padding(.horizontal, 10).padding(.top, 14)
                    .shadow(color: palette.primary.opacity(0.45), radius: 8, y: 6)
            }
        }
    }
}

/// The quiet button beside it, exactly as tall. `labels` share one cell, so it
/// is as wide as the longest and a label swap never moves anything.
struct SecondaryPillButton: View {
    let labels: [String]
    var shown = 0
    var systemImage: String?
    let action: () -> Void

    var body: some View {
        ActionButton(paint: .quiet, shape: Capsule(), action: action) {
            PillWords(titles: labels, shown: shown, systemImage: systemImage)
        }
    }
}

private struct PillWords: View {
    let titles: [String]
    var shown = 0
    var systemImage: String?

    var body: some View {
        HStack(spacing: 10) {
            if let systemImage {
                Image(systemName: systemImage).font(.system(size: 14, weight: .bold))
                    .accessibilityHidden(true)
            }
            ZStack {
                ForEach(titles.indices, id: \.self) { i in
                    Text(titles[i]).uiText(SetupType.main, bold: true, relativeTo: .headline)
                        .multilineTextAlignment(.center)
                        .opacity(i == shown ? 1 : 0)
                        .accessibilityHidden(i != shown)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, minHeight: SetupSize.main)
        .fixedSize(horizontal: false, vertical: true)
        .contentShape(Capsule())
    }
}

private struct SegmentedTrackSurface: ViewModifier {
    let vertical: Bool
    let iconsOnly: Bool
    @Environment(\.setupPalette) private var palette
    @Environment(\.setupFrozen) private var frozen

    func body(content: Content) -> some View {
        if iconsOnly, frozen == nil {
            // In the header, on the page: glass like the circles beside it.
            content.adaptiveGlassCapsule(isDark: palette.isDark)
        } else {
            content.background(RoundedRectangle(cornerRadius: SetupSize.control / 2, style: vertical ? .continuous : .circular).fill(palette.well))
        }
    }
}

/// A small quiet button (reset, add, "Fit to digits").
struct LinkButton: View {
    var standalone = true
    let title: String
    var systemImage: String?
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        // A pill at one line that stays one when the label wraps.
        let shape = RoundedRectangle(cornerRadius: SetupSize.control / 2, style: .continuous)
        ActionButton(paint: .quiet, shape: shape, standalone: standalone, action: action) {
            HStack(spacing: 6) {
                // The decorative icon gives its room to the words at the
                // accessibility sizes.
                if let systemImage, !dynamicType.isAccessibilitySize {
                    Image(systemName: systemImage).font(.system(size: 12, weight: .bold))
                        .accessibilityHidden(true)
                }
                // One line while it fits; wraps rather than widening the
                // column at the accessibility sizes.
                Text(title).uiText(SetupType.control, bold: true, relativeTo: .footnote)
                    .multilineTextAlignment(.leading)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .frame(minHeight: SetupSize.control)
            .fixedSize(horizontal: false, vertical: true)
            .contentShape(shape)
        }
    }
}

// MARK: - Colour

extension Color {
    /// `0xRRGGBBAA` as the core stores it.
    init(rgba: UInt32) {
        self = LiveLook.color(rgba)
    }

    /// This colour as opaque `0xRRGGBBFF` in sRGB, or nil when it has no
    /// sRGB form.
    var opaqueRgba: Int64? {
        #if canImport(UIKit)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
        #else
        guard let c = NSColor(self).usingColorSpace(.sRGB) else { return nil }
        let r = c.redComponent, g = c.greenComponent, b = c.blueComponent
        #endif
        func ch(_ v: CGFloat) -> Int64 { Int64((min(max(v, 0), 1) * 255).rounded()) }
        return (ch(r) << 24) | (ch(g) << 16) | (ch(b) << 8) | 0xFF
    }
}
