import QuartzCore
import SwiftUI

/// What the box shows and where its answers go. The scene owns it, so it holds neither the
/// scene nor the round.
@MainActor
final class PracticeBoxState: ObservableObject {
    @Published var open = false
    /// One canvas unit of the scene, points.
    @Published var u: CGFloat = 1
    /// The box's own size, once laid out; it stands in the middle of the stage.
    var size = CGSize.zero { didSet { if size != oldValue { onSize?() } } }
    var onSize: (() -> Void)?
    var reduced = false
    var keep: () -> Void = {}, end: () -> Void = {}, quit: () -> Void = {}
}

/// The game's own dialog with the app's words, asked by HOME and Escape: over the darkened
/// scene (``PracticeStage/asking``) and the player's timer, so no answer is ever covered. The round stands still behind it. It unfolds from its
/// middle line and folds back into it (reduced motion: it only fades); while it folds nothing
/// in it takes a press.
struct PracticeHomeBox: View {
    @ObservedObject var box: PracticeBoxState
    @ObservedObject private var localization = LocalizationManager.shared

    /// `1 - (1 - t)^2`, the game's.
    static let curve = CAMediaTimingFunction(controlPoints: 1 / 3, 2 / 3, 2 / 3, 1)
    static func fade(reduced: Bool) -> Double { reduced ? 0.12 : 0.25 }

    var body: some View {
        let reduced = box.reduced
        let animation = Animation.timingCurve(1 / 3, 2 / 3, 2 / 3, 1, duration: Self.fade(reduced: reduced))
        GeometryReader { safe in
            let insets = safe.safeAreaInsets
            ZStack {
                if box.open {
                    PracticeHomePanel(
                        unit: min(box.u, 1.1),
                        stage: CGSize(width: safe.size.width + insets.leading + insets.trailing,
                                      height: safe.size.height + insets.top + insets.bottom),
                        insets: insets, t: localization.t, tag: localization.locale.rawValue,
                        keep: box.keep, end: box.end, quit: box.quit, measured: { box.size = $0 }
                    )
                    .transition(reduced ? .opacity : .modifier(active: Fold(open: 0), identity: Fold(open: 1)).combined(with: .opacity))
                .accessibilityAction(.escape, box.keep)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea()
        }
        .animation(animation, value: box.open)
        // The scene is dark in both themes.
        .environment(\.colorScheme, .dark)
        .environment(\.setupPalette, SetupPalette(isDark: true))
        .background(KeyNavigationWatch())
        .uiLanguage(localization.locale)
    }

    private struct Fold: ViewModifier {
        let open: CGFloat
        func body(content: Content) -> some View { content.scaleEffect(x: 1, y: open) }
    }
}

/// The box itself: as light as the game's on every size, only its height grows on a phone, as
/// far as the text and presses of 48 points need.
struct PracticeHomePanel: View {
    let unit: CGFloat
    /// The whole stage: the box stands in its middle.
    let stage: CGSize
    var insets = EdgeInsets()
    let t: (String) -> String
    let tag: String
    let keep: () -> Void
    let end: () -> Void
    let quit: () -> Void
    var measured: (CGSize) -> Void = { _ in }
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.displayScale) private var scale
    @AccessibilityFocusState private var spoken: Bool
    @FocusState private var focused: Bool

    /// Every measure, from the unit and the reader's text size.
    struct Sizes: Equatable {
        let text: CGFloat, link: CGFloat, line: CGFloat, tall: CGFloat, area: CGFloat, edge: CGFloat
        let width: CGFloat, side: CGFloat, top: CGFloat, button: CGFloat, gap: CGFloat, stacked: Bool

        init(unit c: CGFloat, stage: CGSize, rem: CGFloat, labels: [CGFloat]) {
            text = max(18 * c, 12) * rem
            link = max(17 * c, 12) * rem
            line = max(39 * c, 17, 1.35 * text)
            tall = max(49 * c, 32, 1.6 * text)
            area = max(PracticeLayout.touch, tall)
            edge = max(1, 2 * c)
            width = min(stage.width - 24, max(660 * c, min(300 * rem, 390)))
            side = max(28 * c, 10)
            top = max(44 * c - line / 2, 8)
            // Both as wide as the longer label. `labels`: their widths at one point of size.
            let own = max(max(90, 148 * c), (labels.max() ?? 0) * text + 2 * max(10, 14 * c))
            let room = width - 2 * side
            let beside = max(18, 52 * c)
            stacked = 2 * own + beside > room
            button = min(own, room).rounded(.up)
            gap = stacked ? max(10, area - tall + 2) : beside
        }
    }

    private var sizes: Sizes {
        let rem = UIFaces.scaled(16, relativeTo: .body, dynamicTypeSize: typeSize) / 16
        let font = PracticeText.uiFont(100, bold: false)
        // As far from the other edge as the cutout asks for on its own: the box stays centred.
        let side = max(0, max(insets.leading, insets.trailing) - 8)
        return Sizes(unit: unit, stage: CGSize(width: stage.width - 2 * side, height: stage.height), rem: rem, labels: [t("practice_end_keep"), t("practice_end_report")].map {
            PracticeText.width(PracticeText.line($0, font, PracticeArt.caps)) / 100
        })
    }

    var body: some View {
        let s = sizes
        ViewThatFits(in: .vertical) {
            content(s)
            // The largest text: the words and the answers scroll, inside the box only.
            ScrollView { content(s) }
                .clipShape(Rectangle())
                .padding(.vertical, PracticeArt.Panel.home(unit).lip)
        }
        .frame(width: s.width)
        .frame(maxHeight: stage.height - 2 * max(8, insets.top, insets.bottom))
        .fixedSize(horizontal: false, vertical: true)
        .practiceLayoutProbe("home_box")
        .background {
            GeometryReader { geo in
                ground(geo.size)
                    .onAppear { measured(geo.size) }
                    .modifier(MascotOnChange(value: geo.size) { measured($0) })
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(t("practice_end_title"))
        .accessibilityAddTraits(.isModal)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            focused = KeyNavigation.shared.on
            // VoiceOver finds the answer only once it is drawn.
            DispatchQueue.main.async { spoken = true }
        }
    }

    private func content(_ s: Sizes) -> some View {
        VStack(spacing: 0) {
            words(t("practice_end_body"), s)
            words(t("practice_end_title"), s)
            Spacer(minLength: 0)
            answers(s).padding(.top, s.stacked ? 14 : 6)
            Button(action: quit) { link(s) }
                .buttonStyle(LinkStyle())
                .ownFocusRing()
                .practiceLayoutProbe("home_quit")
                .accessibilityIdentifier("practice_home_quit")
                .padding(.top, s.stacked ? max(2, (s.area - s.tall) / 2 + 1) : 2)
        }
        .padding(.top, s.top)
        .padding(.horizontal, s.side)
        .frame(maxWidth: .infinity, minHeight: 251 * unit)
    }

    private func words(_ text: String, _ s: Sizes) -> some View {
        let font = PracticeText.uiFont(s.text, bold: false) as CTFont
        let lead = max(0, s.line - CTFontGetAscent(font) - CTFontGetDescent(font) - CTFontGetLeading(font))
        return Text(Phrases.phrased(text, tag: tag))
            .font(Font(font))
            .lineSpacing(lead)
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, lead / 2)
            .accessibilityLabel(text)
    }

    @ViewBuilder private func answers(_ s: Sizes) -> some View {
        let both = Group {
            Button(action: keep) { label("practice_end_keep", s, Color(cgColor: PracticeArt.rgb(0x3F3E4D))) }
                .buttonStyle(AnswerStyle(sizes: s, ground: .keep))
                .ownFocusRing()
                .keyboardShortcut(.defaultAction)
                .accessibilityFocused($spoken)
                .focused($focused)
                .practiceLayoutProbe("home_keep")
                .accessibilityIdentifier("practice_home_keep")
            Button(action: end) { label("practice_end_report", s, .white) }
                .buttonStyle(AnswerStyle(sizes: s, ground: .end))
                .ownFocusRing()
                .practiceLayoutProbe("home_end")
                .accessibilityIdentifier("practice_home_end")
        }
        if s.stacked { VStack(spacing: s.gap) { both } } else { HStack(spacing: s.gap) { both } }
    }

    private func label(_ key: String, _ s: Sizes, _ ink: Color) -> some View {
        Text(t(key)).font(Font(PracticeText.uiFont(s.text, bold: false) as CTFont)).foregroundColor(ink)
            .lineLimit(1).minimumScaleFactor(0.6)
    }

    private func link(_ s: Sizes) -> some View {
        let font = PracticeText.uiFont(s.link, bold: false) as CTFont
        let words = t("practice_end_quit")
        return ViewThatFits(in: .horizontal) {
            Text(words).lineLimit(1)
                .overlay(alignment: .top) {
                    // Unbroken, clear of every descender.
                    Rectangle().frame(height: max(1, 1.2 * unit)).offset(y: CTFontGetAscent(font) + 0.4 * s.link)
                }
            Text(Phrases.phrased(words, tag: tag)).underline().multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(Font(font))
        // Room for the line under the words.
        .padding(.top, 0.3 * s.link)
        .padding(.bottom, 0.6 * s.link)
        .padding(.horizontal, 16)
        .frame(minHeight: max(PracticeLayout.touch, 62 * unit))
        .contentShape(Rectangle())
    }

    private func ground(_ size: CGSize) -> some View {
        let panel = PracticeArt.Panel.home(unit), room = panel.lip + 2
        let image = PracticeArt.image(size: CGSize(width: size.width + 2 * room, height: size.height + 2 * room), scale: scale) {
            panel.draw($0, CGRect(origin: CGPoint(x: room, y: room), size: size))
        }
        return Group {
            if let image { Image(decorative: image, scale: scale).offset(x: -room, y: -room) }
        }
    }

    /// Drawn as low as in the game, pressable 48 points high: up into the free space.
    private struct AnswerStyle: ButtonStyle {
        enum Ground { case keep, end }
        let sizes: Sizes
        let ground: Ground
        @Environment(\.isFocused) private var isFocused

        func makeBody(configuration: Configuration) -> some View {
            let more = max(0, sizes.area - sizes.tall)
            let below = sizes.stacked ? more / 2 : min(2, more), above = more - below
            configuration.label
                .frame(width: sizes.button, height: sizes.tall)
                .background { face }
                .brightness(configuration.isPressed ? -0.08 : 0)
                .overlay { if isFocused { KeyRing(shape: Rectangle()) } }
                .padding(.top, above)
                .padding(.bottom, below)
                .contentShape(Rectangle())
                .padding(.top, -above)
                .padding(.bottom, -below)
        }

        @ViewBuilder private var face: some View {
            let edge = sizes.edge
            switch ground {
            case .keep:
                Canvas { ctx, size in
                    ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white))
                    let line = GraphicsContext.Shading.color(Color(cgColor: PracticeArt.rgb(0xC3CFE4)))
                    ctx.fill(Path(CGRect(x: size.width - edge, y: 0, width: edge, height: size.height)), with: line)
                    ctx.fill(Path(CGRect(x: 0, y: size.height - edge, width: size.width, height: edge)), with: line)
                }
            case .end:
                Canvas { ctx, size in
                    let box = CGRect(origin: .zero, size: size)
                    ctx.fill(Path(box), with: .color(Color(cgColor: PracticeArt.rgb(0x4A5284))))
                    for y in stride(from: 2, to: size.height, by: 4) {
                        ctx.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 2)), with: .color(Color(cgColor: PracticeArt.rgb(0x4C5488))))
                    }
                    ctx.stroke(Path(box.insetBy(dx: edge / 2, dy: edge / 2)), with: .color(Color(cgColor: PracticeArt.rgb(0x5049A4))), lineWidth: edge)
                }
                .background(Color(cgColor: PracticeArt.rgb(0x8C91CA)).offset(x: 1, y: 1))
            }
        }
    }

    private struct LinkStyle: ButtonStyle {
        @Environment(\.isFocused) private var isFocused
        @State private var hover = false

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .foregroundColor(configuration.isPressed || hover ? .white : Color(cgColor: PracticeArt.rgb(0xF4F7FF)))
                .background(Color.white.opacity(configuration.isPressed ? 0.1 : 0))
                .overlay { if isFocused { KeyRing(shape: Rectangle(), inside: true) } }
                .onHover { hover = $0 }
        }
    }
}
