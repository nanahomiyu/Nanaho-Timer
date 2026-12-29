import SwiftUI

private typealias Slot = Customization.RhythmSlot
private typealias Aid = Customization.RhythmAid

/// Rhythm aids v2 on the setup screen (docs/core-contracts.md section 13), the
/// desktop `RhythmCard` and the Android `SetupRhythm` card: Window Accent is on
/// by default, every other aid is opt-in with its own colour, opacity, size
/// and timing. The core sanitizes the packed config on every edit and owns
/// every range (`rhythmField`) and the window geometry;
/// the card only lays the controls out. Every edit persists through
/// `TimerAppModel.setRhythm`, and a running PiP card or macOS overlay picks it
/// up at once (their configuration keys include the config).
struct RhythmCard: View {
    @ObservedObject var model: TimerAppModel
    /// The guide's page: the window and the switches, each group a card of its own.
    private let guide: Bool
    /// One detail inspector below the switches and shared timing controls.
    @State private var selectedAid: Int32
    @EnvironmentObject private var localization: LocalizationManager
    @Environment(\.setupPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicType

    init(model: TimerAppModel, openAid: Int32 = 0, guide: Bool = false) {
        self.model = model
        self.guide = guide
        _selectedAid = State(initialValue: openAid)
    }

    private struct AidInfo {
        let bit: Int32
        let label: String
        let desc: String
    }

    private static let aids: [AidInfo] = [
        AidInfo(bit: Aid.accent, label: "cue_accent", desc: "cue_accent_desc"),
        AidInfo(bit: Aid.highway, label: "cue_highway", desc: "cue_highway_desc"),
        AidInfo(bit: Aid.brackets, label: "cue_brackets", desc: "cue_brackets_desc"),
        AidInfo(bit: Aid.bounce, label: "cue_bounce", desc: "cue_bounce_desc"),
        AidInfo(bit: Aid.pulse, label: "cue_pulse", desc: "cue_pulse_desc"),
    ]

    private func t(_ key: String) -> String { localization.t(key) }

    private var config: [Int32] { model.effectiveRhythm }

    private func set(_ edits: [Int: Int32]) { model.changeRhythm(edits) }

    /// The aids that are on, or "Off" (the collapsed summary).
    static func summary(_ config: [Int32], t: (String) -> String) -> String {
        let on = aids.filter { config[Slot.aids] & $0.bit != 0 }.map { t($0.label) }
        return on.isEmpty ? t("rhythm_off") : on.joined(separator: " · ")
    }

    /// The collapsed row: the aids and the window with a drawn arrow (never a
    /// typed U+2192: the Latin UI face has none).
    static func windowSummary(_ config: [Int32], t: (String) -> String) -> Text {
        Text(verbatim: summary(config, t: t) + " · ")
            + windowRange(config[Slot.windowStartCs], config[Slot.windowEndCs])
    }

    /// What VoiceOver says for ``windowSummary(_:t:)``.
    static func spokenWindowSummary(_ config: [Int32], t: (String) -> String) -> String {
        summary(config, t: t) + ", " + spokenWindowRange(config[Slot.windowStartCs], config[Slot.windowEndCs], t: t)
    }

    static func windowRange(_ start: Int32, _ end: Int32) -> Text {
        let pad = RhythmWindowSection.pad2
        return Text(verbatim: ":\(pad(start)) ") + Text(Image(systemName: "arrow.right")) + Text(verbatim: " :\(pad(end))")
    }

    static func spokenWindowRange(_ start: Int32, _ end: Int32, t: (String) -> String) -> String {
        let pad = RhythmWindowSection.pad2
        return "\(t("rhythm_window_from")) :\(pad(start)), \(t("rhythm_window_to")) :\(pad(end))"
    }

    var body: some View {
        // A drag redraws this card and the preview, not the page around them.
        DraftContent(draft: model.draft) {
            if guide { guidePage } else { controls }
        }
    }

    @ViewBuilder private var guidePage: some View {
        #if DEBUG
        let _ = WizardProbe.onBody?(.rhythm)
        #endif
        VStack(alignment: .leading, spacing: 12) {
            RhythmWindowSection(model: model, set: set).setupCard()
            aidRow(Self.aids[0]).setupCard()
            VStack(alignment: .leading, spacing: 12) {
                RowText(label: t("wizard_rhythm_others"))
                ForEach(Self.aids.dropFirst(), id: \.bit) { aid in
                    if aid.bit != Self.aids[1].bit { RowDivider() }
                    aidRow(aid)
                }
            }
            .setupCard()
        }
    }

    @ViewBuilder private var controls: some View {
        let enabled = Self.aids.filter { config[Slot.aids] & $0.bit != 0 }
        VStack(alignment: .leading, spacing: 16) {
            HintText(t("rhythm_hint"))
            EditorBlock {
                ForEach(Self.aids, id: \.bit) { aid in
                    if aid.bit != Self.aids[0].bit { RowDivider() }
                    aidRow(aid)
                }
                if config[Slot.aids] & Aid.bounce != 0, config[Slot.aids] & Aid.pulse != 0 {
                    RhythmNote(text: t("rhythm_both_note"))
                }
            }
            EditorBlockDivider()
            EditorBlock { RhythmWindowSection(model: model, set: set) }
            EditorBlock {
                motionSection
                if reduceMotion {
                    RhythmNote(text: t("rhythm_note_reduced"))
                    SetupSwitch(isOn: binding(Slot.allowMotion)) { RowText(label: t("rhythm_allow_motion")) }
                }
            }
            // Last: another aid changes its height, never the place of a control above.
            if let selected = enabled.first(where: { $0.bit == selectedAid }) ?? enabled.first {
                EditorBlockDivider()
                EditorBlock(spacing: 14) { aidSettings(enabled, selected: selected) }
            }
            LinkButton(title: t("rhythm_reset"), systemImage: "arrow.counterclockwise") {
                model.endEditingTarget(discard: true)
                model.setRhythm(Customization.rhythmDefault)
            }
            .disabled(config == Customization.rhythmDefault)
            .accessibilityIdentifier("rhythm_reset_button")
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    /// A 0 / 1 config slot as a switch binding.
    private func binding(_ slot: Int) -> Binding<Bool> {
        Binding(get: { config[slot] != 0 }, set: { set([slot: $0 ? 1 : 0]) })
    }

    // MARK: Aid rows

    private func aidRow(_ aid: AidInfo) -> some View {
        let on = config[Slot.aids] & aid.bit != 0
        return SetupSwitch(isOn: Binding(get: { on }, set: { next in
            model.endEditingTarget()
            let mask = model.rhythm[Slot.aids]
            set([Slot.aids: next ? mask | aid.bit : mask & ~aid.bit])
            if next { selectedAid = aid.bit }
        })) {
            HStack(alignment: .center, spacing: 12) {
                if !dynamicType.isAccessibilitySize {
                    AidGlyph(bit: aid.bit, color: on ? palette.accent : palette.ink3)
                        .frame(width: 32, height: 32)
                        .background(on ? palette.pick : palette.surf2, in: RoundedRectangle(cornerRadius: SetupRadius.menuItem, style: .continuous))
                        .accessibilityHidden(true)
                }
                RowText(
                    label: Phrases.phrased(t(aid.label), tag: localization.locale.rawValue),
                    hint: Phrases.phrased(t(aid.desc), tag: localization.locale.rawValue)
                )
            }
        }
        .accessibilityIdentifier("rhythm_aid_\(aid.bit)")
    }

    /// Keep the switches in place when a player enables more aids. The
    /// selected glyph chooses which aid's colour, shape and timing to edit.
    @ViewBuilder
    private func aidSettings(_ enabled: [AidInfo], selected: AidInfo) -> some View {
        if enabled.count > 1 {
            SegmentedChoice(
                label: t("rhythm_title"),
                options: enabled.map { (value: $0.bit, title: t($0.label)) },
                selection: Binding(get: { selected.bit }, set: { bit in
                    // A drag or an open colour picker belongs to the aid it began on.
                    model.endEditingTarget()
                    #if os(macOS)
                    SetupColorPanel.close()
                    #endif
                    selectedAid = bit
                }),
                picture: { bit, on in
                    AnyView(AidGlyph(bit: bit, color: on ? palette.onSlab : palette.ink3).frame(width: 28, height: 28))
                }
            )
            .accessibilityIdentifier("rhythm_inspector")
        }
        CardTitle(text: t(selected.label))
        aidBody(selected.bit).id(selected.bit)
    }

    @ViewBuilder
    private func aidBody(_ bit: Int32) -> some View {
        let opacity = t("rhythm_opacity")
        let size = t("rhythm_size")
        let approach = t("rhythm_approach")
        let generation = model.draft.generation
        switch bit {
        case Aid.accent:
            RhythmColorRow(label: t("rhythm_color"), model: model, config: config, generation: generation, slot: Slot.accentRgb, set: set)
            RhythmRange(label: opacity, model: model, config: config, generation: generation, slot: Slot.accentOpacity)
            RhythmSegment(label: t("rhythm_style"), config: config, slot: Slot.accentStyle, set: set, options: [
                (Customization.AccentStyle.underline, t("rhythm_style_underline")),
                (Customization.AccentStyle.box, t("rhythm_style_box")),
                (Customization.AccentStyle.digits, t("rhythm_style_digits")),
            ])
            // Coloured digits have no size of their own.
            if config[Slot.accentStyle] != Customization.AccentStyle.digits {
                RhythmRange(label: size, model: model, config: config, generation: generation, slot: Slot.accentSize)
            }
            RhythmRange(label: t("rhythm_ready"), hint: t("rhythm_ready_hint"), model: model, config: config, generation: generation, slot: Slot.accentReadyMs, ms: true)
            SetupSwitch(isOn: binding(Slot.accentLightBar)) { RowText(label: t("rhythm_light_bar")) }
        case Aid.highway:
            RhythmColorRow(label: t("rhythm_color"), model: model, config: config, generation: generation, slot: Slot.highwayRgb, set: set)
            RhythmRange(label: opacity, model: model, config: config, generation: generation, slot: Slot.highwayOpacity)
            RhythmShapePicker(config: config, set: set)
            RhythmSegment(label: t("rhythm_bar_side"), config: config, slot: Slot.highwaySide, set: set, options: [
                (0, t("rhythm_side_left")), (1, t("rhythm_side_right")),
            ])
            RhythmSegment(label: t("rhythm_lane"), config: config, slot: Slot.highwayLane, set: set, options: [
                (0, t("rhythm_lane_below")), (1, t("rhythm_lane_above")),
            ])
            RhythmRange(label: approach, model: model, config: config, generation: generation, slot: Slot.highwayApproachMs, ms: true)
            RhythmRange(label: size, model: model, config: config, generation: generation, slot: Slot.highwaySize)
            SetupSwitch(isOn: binding(Slot.highwayZone)) { RowText(label: t("rhythm_zone")) }
        case Aid.brackets:
            RhythmColorRow(label: t("rhythm_color"), model: model, config: config, generation: generation, slot: Slot.bracketsRgb, set: set)
            RhythmRange(label: opacity, model: model, config: config, generation: generation, slot: Slot.bracketsOpacity)
            RhythmRange(label: approach, model: model, config: config, generation: generation, slot: Slot.bracketsApproachMs, ms: true)
            RhythmRange(label: t("rhythm_travel"), model: model, config: config, generation: generation, slot: Slot.bracketsTravel)
            RhythmRange(label: size, model: model, config: config, generation: generation, slot: Slot.bracketsSize)
        case Aid.bounce:
            RhythmColorRow(label: t("rhythm_color"), model: model, config: config, generation: generation, slot: Slot.bounceRgb, set: set)
            RhythmRange(label: opacity, model: model, config: config, generation: generation, slot: Slot.bounceOpacity)
            RhythmRange(label: t("rhythm_fall"), model: model, config: config, generation: generation, slot: Slot.bounceFallMs, ms: true)
            RhythmRange(label: size, model: model, config: config, generation: generation, slot: Slot.bounceSize)
        default:
            RhythmColorRow(label: t("rhythm_color"), model: model, config: config, generation: generation, slot: Slot.pulseRgb, set: set)
            RhythmRange(label: opacity, model: model, config: config, generation: generation, slot: Slot.pulseOpacity)
            RhythmRange(label: t("rhythm_hold"), model: model, config: config, generation: generation, slot: Slot.pulseHoldMs, ms: true)
            RhythmRange(label: t("rhythm_fade"), model: model, config: config, generation: generation, slot: Slot.pulseFadeMs, ms: true)
            RhythmRange(label: size, model: model, config: config, generation: generation, slot: Slot.pulseSize)
            SetupSwitch(isOn: binding(Slot.ring)) { RowText(label: t("rhythm_ring"), hint: t("rhythm_ring_desc")) }
            if config[Slot.ring] != 0 {
                VStack(alignment: .leading, spacing: 14) {
                    RhythmColorRow(label: t("rhythm_color"), model: model, config: config, generation: generation, slot: Slot.ringRgb, set: set)
                    RhythmRange(label: approach, model: model, config: config, generation: generation, slot: Slot.ringApproachMs, ms: true)
                    RhythmRange(label: t("rhythm_ring_start"), model: model, config: config, generation: generation, slot: Slot.ringStart)
                    RhythmRange(label: t("rhythm_ring_width"), model: model, config: config, generation: generation, slot: Slot.ringWidth)
                    RhythmRange(label: opacity, model: model, config: config, generation: generation, slot: Slot.ringOpacity)
                }
                .padding(.leading, 12)
            }
        }
    }

    // MARK: Motion

    private var motionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            RowText(label: t("rhythm_motion_label"))
            SegmentedChoice(
                label: t("rhythm_motion_label"),
                options: Customization.cueFpsPresets.map { ($0, $0 == 0 ? t("rhythm_motion_display") : "\($0) fps") },
                selection: Binding(get: { config[Slot.cueFps] }, set: { set([Slot.cueFps: $0]) }),
            )
            HintText(t("rhythm_motion_hint"))
        }
    }
}

// MARK: - Pieces

/// A warning note (reduced motion, both gutter aids on).
private struct RhythmNote: View {
    let text: String
    @Environment(\.setupPalette) private var palette

    var body: some View {
        Text(text)
            .uiText(SetupType.hint, relativeTo: .footnote)
            .foregroundStyle(palette.warn)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(palette.warnBg))
    }
}

/// A slider over a core range (its bounds and step from the core's specs):
/// every step reaches the preview, the end of the edit is saved. The config and
/// the draft's generation come in as values: with only the model (one unchanging
/// reference) SwiftUI took the row for equal and left its number standing still
/// under the drag, and its generation stale after a Reset.
private struct RhythmRange: View {
    let label: String
    var hint: String?
    let model: TimerAppModel
    let config: [Int32]
    let generation: Int
    let slot: Int
    var ms = false
    @EnvironmentObject private var localization: LocalizationManager

    var body: some View {
        if let spec = Customization.rhythmField(slot) {
            let value = Double(config[slot])
            let shown = Int(value.rounded())
            SetupSlider(
                label: label,
                hint: hint,
                value: value,
                range: Double(spec.min)...Double(spec.max),
                step: Double(max(spec.step, 1)),
                display: ms
                    ? String(format: localization.t("rhythm_ms"), locale: Locale(identifier: "en_US_POSIX"), shown)
                    : "\(shown)%",
                onChange: { model.preview(.rhythm(slot, Int32($0.rounded())), generation: generation) },
                onCommit: { model.settleDraft(generation: generation) },
                current: { Double(model.effectiveRhythm[slot]) }
            )
        }
    }
}

private struct RhythmSegment: View {
    let label: String
    let config: [Int32]
    let slot: Int
    let set: ([Int: Int32]) -> Void
    let options: [(Int32, String)]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            RowText(label: label)
            SegmentedChoice(
                label: label,
                options: options.map { (value: $0.0, title: $0.1) },
                selection: Binding(get: { config[slot] }, set: { set([slot: $0]) }),
            )
        }
    }
}

/// One colour row: the aid's default, the presets and a custom colour (the
/// look editor's swatches).
private struct RhythmColorRow: View {
    let label: String
    let model: TimerAppModel
    let config: [Int32]
    let generation: Int
    let slot: Int
    let set: ([Int: Int32]) -> Void
    @EnvironmentObject private var localization: LocalizationManager

    /// The desktop `AID_COLORS`: blue, ice, white, amber, coral, jade, violet, pink.
    static let presets: [(rgb: Int32, key: String)] = [
        (0x5B8CFF, "rhythm_c_blue"), (0x9DB9FF, "rhythm_c_ice"), (0xF4F7FF, "rhythm_c_white"),
        (0xFFC857, "rhythm_c_amber"), (0xFF8A65, "rhythm_c_coral"), (0x4CC38A, "rhythm_c_jade"),
        (0xC084FC, "rhythm_c_violet"), (0xF472B6, "rhythm_c_pink"),
    ]

    private static func color(_ rgb: Int32) -> Color { LiveLook.color(UInt32(truncatingIfNeeded: rgb) << 8 | 0xFF) }

    var body: some View {
        let fallback = Customization.rhythmDefault[slot]
        let value = config[slot]
        let isDefault = value == fallback
        let hit = Self.presets.first { $0.rgb == value }
        VStack(alignment: .leading, spacing: 8) {
            RowText(label: label)
            ColorChoices(
                name: label,
                color: Self.color(value),
                custom: !isDefault && hit == nil,
                onPick: { model.preview(.rhythm(slot, Int32(truncatingIfNeeded: $0 >> 8)), generation: generation, color: true) },
                onHex: {
                    guard generation == model.draft.generation else { return }
                    set([slot: Int32(truncatingIfNeeded: $0 >> 8)])
                }
            ) {
                SwatchButton(color: Self.color(fallback), label: localization.t("color_default"), selected: isDefault, isDefault: true) {
                    set([slot: fallback])
                }
                ForEach(Self.presets.filter { $0.rgb != fallback }, id: \.key) { preset in
                    SwatchButton(color: Self.color(preset.rgb), label: localization.t(preset.key),
                                 selected: !isDefault && hit?.key == preset.key) {
                        set([slot: preset.rgb])
                    }
                }
            }
            .id(slot)
        }
    }
}

/// The seven note shapes, drawn from the surfaces' own paths.
private struct RhythmShapePicker: View {
    let config: [Int32]
    let set: ([Int: Int32]) -> Void
    @EnvironmentObject private var localization: LocalizationManager

    private static let names = ["capsule", "bar", "disc", "ring", "diamond", "chevron", "star"]

    var body: some View {
        let label = localization.t("rhythm_shape")
        let ink = LiveLook.color(UInt32(truncatingIfNeeded: config[Slot.highwayRgb]) << 8 | 0xFF)
        VStack(alignment: .leading, spacing: 8) {
            RowText(label: label)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 48, maximum: 52), spacing: 6)], alignment: .leading, spacing: 6) {
                ForEach(0..<Self.names.count, id: \.self) { i in
                    let on = config[Slot.highwayShape] == Int32(i)
                    let shape = RoundedRectangle(cornerRadius: SetupRadius.tile, style: .continuous)
                    Button { set([Slot.highwayShape: Int32(i)]) } label: {
                        NoteShapeGlyph(shape: Int32(i), color: ink)
                            .frame(width: 48, height: 48)
                            .background(shape.fill(Color(red: 0x0B / 255, green: 0x0E / 255, blue: 0x15 / 255)))
                            .overlay(alignment: .topTrailing) { TileCheck(on: on).padding(-3) }
                            .contentShape(shape)
                    }
                    .setupButton(.plain, in: shape)
                    .accessibilityLabel(localization.t("rhythm_shape_\(Self.names[i])"))
                    .accessibilityAddTraits(on ? [.isSelected] : [])
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(label)
        }
    }
}

private struct NoteShapeGlyph: View {
    let shape: Int32
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            let w: CGFloat = 20
            let h: CGFloat = shape == Customization.NoteShape.bar || shape == Customization.NoteShape.capsule ? 22 : 20
            let (path, stroke) = CueGeometry.noteShape(shape, w: shape == Customization.NoteShape.bar ? 6 : w, h: h, barRight: false)
            let p = Path(path).offsetBy(dx: size.width / 2, dy: size.height / 2)
            if stroke > 0 {
                ctx.stroke(p, with: .color(color), lineWidth: 3)
            } else {
                ctx.fill(p, with: .color(color))
            }
        }
        .accessibilityHidden(true)
    }
}

/// Small drawn glyphs for the five aids (the desktop icons' shapes).
private struct AidGlyph: View {
    let bit: Int32
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            let w = min(size.width, size.height) * 0.62
            ctx.translateBy(x: (size.width - w) / 2, y: (size.height - w) / 2)
            func rr(_ x: CGFloat, _ y: CGFloat, _ cw: CGFloat, _ ch: CGFloat, _ r: CGFloat) -> Path {
                Path(roundedRect: CGRect(x: x * w, y: y * w, width: cw * w, height: ch * w), cornerRadius: r * w)
            }
            func line(_ a: CGPoint, _ b: CGPoint) -> Path {
                var p = Path()
                p.move(to: CGPoint(x: a.x * w, y: a.y * w))
                p.addLine(to: CGPoint(x: b.x * w, y: b.y * w))
                return p
            }
            func circle(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat) -> Path {
                Path(ellipseIn: CGRect(x: (cx - r) * w, y: (cy - r) * w, width: 2 * r * w, height: 2 * r * w))
            }
            switch bit {
            case Aid.accent:
                ctx.fill(rr(0.08, 0.18, 0.36, 0.52, 0.06), with: .color(color.opacity(0.45)))
                ctx.fill(rr(0.52, 0.18, 0.4, 0.52, 0.06), with: .color(color))
                ctx.fill(rr(0.52, 0.78, 0.4, 0.1, 0.05), with: .color(color))
            case Aid.highway:
                ctx.stroke(line(CGPoint(x: 0, y: 0.5), CGPoint(x: 1, y: 0.5)), with: .color(color.opacity(0.5)), lineWidth: 2)
                ctx.fill(rr(0.12, 0.2, 0.08, 0.6, 0.04), with: .color(color))
                ctx.fill(rr(0.55, 0.35, 0.14, 0.3, 0.07), with: .color(color))
            case Aid.brackets:
                var l = Path()
                l.move(to: CGPoint(x: 0.32 * w, y: 0.15 * w))
                l.addLine(to: CGPoint(x: 0.15 * w, y: 0.15 * w))
                l.addLine(to: CGPoint(x: 0.15 * w, y: 0.85 * w))
                l.addLine(to: CGPoint(x: 0.32 * w, y: 0.85 * w))
                var r = Path()
                r.move(to: CGPoint(x: 0.68 * w, y: 0.15 * w))
                r.addLine(to: CGPoint(x: 0.85 * w, y: 0.15 * w))
                r.addLine(to: CGPoint(x: 0.85 * w, y: 0.85 * w))
                r.addLine(to: CGPoint(x: 0.68 * w, y: 0.85 * w))
                ctx.stroke(l, with: .color(color), lineWidth: 2)
                ctx.stroke(r, with: .color(color), lineWidth: 2)
                ctx.fill(circle(0.5, 0.5, 0.08), with: .color(color))
            case Aid.bounce:
                ctx.stroke(line(CGPoint(x: 0.15, y: 0.88), CGPoint(x: 0.85, y: 0.88)), with: .color(color), lineWidth: 2)
                ctx.fill(circle(0.5, 0.3, 0.14), with: .color(color))
                ctx.stroke(line(CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.5, y: 0.75)), with: .color(color.opacity(0.4)), lineWidth: 1.5)
            default:
                ctx.fill(circle(0.5, 0.5, 0.16), with: .color(color))
                ctx.stroke(circle(0.5, 0.5, 0.36), with: .color(color.opacity(0.6)), lineWidth: 2)
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Window

/// The agreed window: presets, an exact range and the window drawn on one
/// second of countdown.
private struct RhythmWindowSection: View {
    @ObservedObject var model: TimerAppModel
    let set: ([Int: Int32]) -> Void
    @EnvironmentObject private var localization: LocalizationManager
    @Environment(\.setupPalette) private var palette
    @State private var draft: FieldDraft<WindowDraft, WindowDraft>?

    static func pad2(_ n: Int32) -> String { n >= 0 && n < 10 ? "0\(n)" : "\(n)" }

    var body: some View {
        let start = model.rhythm[Slot.windowStartCs]
        let end = model.rhythm[Slot.windowEndCs]
        let presets = Customization.windowPresets
        VStack(alignment: .leading, spacing: 12) {
            RowText(label: localization.t("rhythm_window_label"), hint: localization.t("rhythm_window_hint"))
            SegmentedChoice(
                label: localization.t("rhythm_window_presets"),
                options: presets.indices.map { (value: $0, title: "\(Self.pad2(presets[$0].0))-\(Self.pad2(presets[$0].1))") },
                selection: Binding(
                    // An exact pair of the player's own matches no preset.
                    get: { presets.firstIndex { $0 == (start, end) } ?? -1 },
                    set: { i in
                        guard presets.indices.contains(i) else { return }
                        draft = nil
                        set([Slot.windowStartCs: presets[i].0, Slot.windowEndCs: presets[i].1])
                    }
                ),
                digits: true
            )
            RhythmWindowFields(model: model, draft: $draft) {
                set([Slot.windowStartCs: $0, Slot.windowEndCs: $1])
            }
            RhythmWindowView(start: start, end: end)
        }
    }
}

/// The core returns its default pair for an invalid window. Accept only
/// endpoints that both survived, including windows across a second boundary.
struct WindowDraft: Equatable {
    var from: String
    var to: String

    init(_ from: Int32, _ to: Int32) {
        self.from = RhythmWindowSection.pad2(from)
        self.to = RhythmWindowSection.pad2(to)
    }

    var validPair: (Int32, Int32)? {
        guard let a = Int32(from), let b = Int32(to) else { return nil }
        let geometry = Customization.windowGeometry(startCs: a, endCs: b)
        guard geometry.startCs == a && geometry.endCs == b else { return nil }
        return (a, b)
    }

    var complete: Bool { from.count == 2 && to.count == 2 }

    func showsError(editing: Bool) -> Bool {
        (!editing || complete) && validPair == nil
    }

    mutating func step(_ delta: Int, first: Bool) {
        let current = Int(first ? from : to) ?? 0
        let next = RhythmWindowSection.pad2(Int32((current + delta + 100) % 100))
        if first { from = next } else { to = next }
    }
}

private struct RhythmWindowFields: View {
    @ObservedObject var model: TimerAppModel
    @Binding var draft: FieldDraft<WindowDraft, WindowDraft>?
    let apply: (Int32, Int32) -> Void
    @StateObject private var pair = DigitPair()
    @ScaledMetric(relativeTo: .body) private var digitSize: CGFloat = 17
    @EnvironmentObject private var localization: LocalizationManager
    @Environment(\.setupPalette) private var palette

    // Auto-repeat can deliver multiple presses before the next SwiftUI
    // update. Read the model on each one instead of capturing the old pair.
    private var saved: WindowDraft {
        WindowDraft(model.rhythm[Slot.windowStartCs], model.rhythm[Slot.windowEndCs])
    }

    /// What was typed over the window in use.
    private var typed: WindowDraft? { draft?.current(saved) }

    // Return on a hardware keyboard submits without resigning focus.
    @State private var submitted = false
    private var invalid: Bool { typed?.showsError(editing: pair.shown != nil && !submitted) == true }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .bottom, spacing: 10) {
                field(first: true)
                Image(systemName: "arrow.right")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.ink3)
                    .frame(height: height)
                    .accessibilityHidden(true)
                field(first: false)
            }
            if invalid {
                Text(localization.t("rhythm_window_invalid"))
                    .uiText(SetupType.hint, relativeTo: .footnote)
                    .foregroundStyle(palette.seal)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .fieldBlock()
        .onChange(of: saved) { _ in draft = nil }
        .onDisappear { if let typed { save(typed) } }
    }

    private var size: CGFloat { min(31, digitSize) }
    private var height: CGFloat { max(44, size * 1.5) }

    private func field(first: Bool) -> some View {
        let label = localization.t(first ? "rhythm_window_from" : "rhythm_window_to")
        let current = typed ?? saved
        let focused = pair.shown == first
        return VStack(alignment: .leading, spacing: 5) {
            HintText(label).accessibilityHidden(true)
            HStack(spacing: 0) {
                Text(":").font(FontLoader.timerFont(size: size)).dynamicTypeSize(.large)
                    .foregroundStyle(palette.ink3)
                    .accessibilityHidden(true)
                DigitField(
                    pair: pair, first: first, time: false,
                    label: label, id: first ? "window_from" : "window_to",
                    text: first ? current.from : current.to, size: size,
                    error: invalid ? localization.t("rhythm_window_invalid") : nil
                ) { event in
                    var edit = typed ?? saved
                    switch event {
                    case let .type(text):
                        if first { edit.from = text } else { edit.to = text }
                        submitted = false
                        if edit.complete { save(edit) } else { keep(edit) }
                    case .submit, .blur:
                        submitted = true
                        save(edit)
                    case .cancel: draft = nil
                    case let .step(delta):
                        edit.step(delta, first: first)
                        save(edit)
                    case .delete, .paste: break // Native edits report the resulting string.
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 10)
            .frame(height: height)
            .modifier(EntrySurface(focused: focused, invalid: invalid))
            .contentShape(Rectangle())
            .onTapGesture { pair.focus(first: first) }
        }
        .frame(width: max(76, size * 3.3), alignment: .leading)
    }

    private func keep(_ edit: WindowDraft) { draft = FieldDraft(edit: edit, over: saved) }

    private func save(_ edit: WindowDraft) {
        guard let (a, b) = edit.validPair else { return keep(edit) }
        draft = nil
        if WindowDraft(a, b) != saved { apply(a, b) }
    }
}

/// A call of 56 on the countdown. The left edge is 57:00, the right
/// edge 56:00. Only a window extending past the right edge wraps around.
struct RhythmWindowExample {
    let from: String
    let to: String
    let start: CGFloat
    let width: CGFloat
    let centre: CGFloat

    init(_ w: Customization.RhythmWindow) {
        let pad2 = RhythmWindowSection.pad2
        let fromSec = w.startCs == 0 ? 57 : 56
        from = "00:\(fromSec):\(pad2(w.startCs))"
        to = "00:\(w.crosses ? 55 : 56):\(pad2(w.endCs))"
        start = w.startCs == 0 ? 0 : CGFloat(100 - w.startCs) / 100
        width = CGFloat(w.widthMs) / 1000
        centre = CGFloat((1000 - w.centreMs) % 1000) / 1000
    }
}

/// The window shown clearly: `:90 -> :80`, width and centre, one second of
/// countdown with the window shaded.
private struct RhythmWindowView: View {
    let start: Int32
    let end: Int32
    @EnvironmentObject private var localization: LocalizationManager
    @Environment(\.setupPalette) private var palette

    private func range(_ w: Customization.RhythmWindow) -> some View {
        RhythmCard.windowRange(w.startCs, w.endCs)
            .uiNumber(16)
            .foregroundStyle(palette.ink)
            .fixedSize()
            .accessibilityLabel(RhythmCard.spokenWindowRange(w.startCs, w.endCs, t: { localization.t($0) }))
    }

    private func widthText(_ width: String, _ centre: String) -> some View {
        Text("\(width) · \(centre)")
            .uiText(SetupType.hint, relativeTo: .footnote)
            .foregroundStyle(palette.ink3)
            .fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        let w = Customization.windowGeometry(startCs: start, endCs: end)
        let centreCs = Int32(((Double(w.centreMs) / 10).rounded()).truncatingRemainder(dividingBy: 100) + 100) % 100
        let pad2 = RhythmWindowSection.pad2
        let posix = Locale(identifier: "en_US_POSIX")
        let width = String(format: localization.t("rhythm_window_width"), locale: posix, Int(w.widthMs))
        let centre = String(format: localization.t("rhythm_window_centre"), locale: posix, pad2(centreCs))
        let demo = RhythmWindowExample(w)
        var example = String(format: localization.t("rhythm_window_example"), locale: posix, "56", demo.from, demo.to)
        if w.crosses { example = localization.t("rhythm_window_crosses") + " " + example }
        if w.widthMs > 300 { example += " " + localization.t("rhythm_window_wide") }
        let shade = palette.accent
        return VStack(alignment: .leading, spacing: 6) {
            // The width and centre go under the range when they do not fit
            // beside it (a 320 pt column broke "centr-e").
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 10) { range(w); widthText(width, centre) }
                VStack(alignment: .leading, spacing: 2) { range(w); widthText(width, centre) }
            }
            Canvas { ctx, size in
                let track = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 6)
                ctx.fill(track, with: .color(palette.surf2))
                ctx.clip(to: track)
                let band = CGRect(x: demo.start * size.width, y: 0, width: demo.width * size.width, height: size.height)
                ctx.fill(Path(band), with: .color(shade.opacity(0.35)))
                if w.crosses {
                    ctx.fill(Path(band.offsetBy(dx: -size.width, dy: 0)), with: .color(shade.opacity(0.35)))
                }
                let x = max(1, min(size.width - 1, demo.centre * size.width))
                ctx.fill(Path(CGRect(x: x - 1, y: 0, width: 2, height: size.height)), with: .color(shade))
                ctx.stroke(track, with: .color(palette.line2), lineWidth: 1)
            }
            .frame(height: 18)
            .accessibilityHidden(true)
            HStack {
                ForEach(0...4, id: \.self) { i in
                    Text([":00", ":75", ":50", ":25", ":00"][i])
                        .uiNumber(11).foregroundStyle(palette.ink3)
                    if i < 4 { Spacer(minLength: 0) }
                }
            }
            .accessibilityHidden(true)
            HintText(example)
        }
    }
}
