import NanahoCoreC
import SwiftUI

// The setup editors read the model through the caller and write through
// the model's setters so persistence and sanitizing stay in one place.

// MARK: - Look editor

/// Timer face, digit and background colour, background opacity of one live
/// surface. Every value is resolved by the core (unset = the built-in look,
/// the outline below 45 %, the WCAG contrast); this editor only picks and
/// explains. Presets equal to the surface's built-in colour are left out
/// (the "Default" swatch already is that colour).
struct LookEditor: View {
    @ObservedObject var model: TimerAppModel
    let surface: Customization.Surface
    let host: Customization.HostLook
    @EnvironmentObject private var localization: LocalizationManager
    @Environment(\.setupPalette) private var palette

    private var look: Customization.SurfaceLook { model.effectiveLook(for: surface) }

    static let digitPresetKeys = ["sky", "blush", "lilac", "lemon", "mint", "seal", "ink"]
    static let groundPresetKeys = ["black", "navy", "slate", "plum", "forest", "crimson", "mist", "cloud"]

    static func faceName(_ id: String, t: (String) -> String) -> String {
        switch id {
        case "flex": return "Google Sans Flex"
        case "chiron": return t("font_name_chiron")
        case "atkinson": return "Atkinson Mono"
        case "b612": return "B612 Mono"
        case "overpass": return "Overpass Mono"
        case "jetbrains": return "JetBrains Mono"
        case "seg7": return t("font_name_seg7")
        default: return "Inter"
        }
    }

    /// Presets with their keys, minus the one equal to the built-in colour.
    static func presets(_ values: [Int64], keys: [String], hiding builtIn: UInt32) -> [(key: String, rgba: Int64)] {
        zip(keys, values)
            .map { (key: $0.0, rgba: $0.1) }
            .filter { UInt32(truncatingIfNeeded: $0.rgba) | 0xFF != builtIn | 0xFF }
    }

    var body: some View {
        // A drag and an open colour picker redraw this editor, not the page.
        DraftContent(draft: model.draft) { controls }
    }

    private var controls: some View {
        let resolved = look.resolved(surface: surface, host: host)
        return VStack(alignment: .leading, spacing: 16) {
            EditorBlock { faces(resolved: resolved) }
            EditorBlock {
                colorRow(
                    label: localization.t("digit_color"),
                    contrast: resolved,
                    stored: look.digitRgba,
                    builtIn: host.digitRgba,
                    presets: Self.presets(Customization.digitPresets, keys: Self.digitPresetKeys, hiding: host.digitRgba),
                    key: \.digitRgba
                )
            }
            EditorBlock {
                colorRow(
                    label: localization.t("ground_color"),
                    contrast: nil,
                    stored: look.groundRgba,
                    builtIn: host.groundRgba,
                    presets: Self.presets(Customization.groundPresets, keys: Self.groundPresetKeys, hiding: host.groundRgba),
                    key: \.groundRgba
                )
                if surface.offersOpacity {
                    RowDivider()
                    opacity(resolved: resolved)
                } else {
                    HintText(localization.t("apple_pip_opaque_note"))
                }
            }
            LinkButton(title: localization.t("look_reset"), systemImage: "arrow.counterclockwise") {
                model.endEditingTarget(discard: true)
                model.setLook(.init(), for: surface)
            }
            .disabled(look == Customization.SurfaceLook())
            .accessibilityIdentifier("look_reset_button")
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private func contrastNote(_ resolved: NanahoLook) -> String {
        let value = String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), Double(resolved.contrast_x100) / 100)
        var note = localization.t("contrast_value").replacingOccurrences(of: "%s", with: value)
        if Int(resolved.contrast_x100) < Customization.contrastLowX100 { note += " · " + localization.t("contrast_low") }
        if resolved.opacity_pct < 100 { note += " · " + localization.t("contrast_at_full") }
        return note
    }

    // MARK: Faces

    private func faces(resolved: NanahoLook) -> some View {
        let selected = Customization.timerFontIds[Int(resolved.font)]
        return VStack(alignment: .leading, spacing: 8) {
            Text(localization.t("font_label"))
                .uiText(SetupType.label, bold: true, relativeTo: .subheadline)
                .foregroundStyle(palette.ink2)
            FaceTiles(selected: selected) { id in
                model.settleDraft()
                var next = look
                next.font = id
                model.setLook(next, for: surface)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(localization.t("font_label"))
        }
    }

    // MARK: Colours

    private func colorRow(
        label: String,
        contrast: NanahoLook?,
        stored: Int64,
        builtIn: UInt32,
        presets: [(key: String, rgba: Int64)],
        key: WritableKeyPath<Customization.SurfaceLook, Int64>
    ) -> some View {
        // A picker can answer after the surface changed under it. Its edits
        // carry the target and the generation they were made for.
        let generation = model.draft.generation
        let target = surface
        func set(_ value: Int64) {
            guard generation == model.draft.generation else { return }
            model.settleDraft()
            var next = model.effectiveLook(for: target)
            next[keyPath: key] = value
            model.setLook(next, for: target)
        }
        let isDefault = stored == Customization.unset
        let presetHit = presets.first { $0.rgba == stored }
        return VStack(alignment: .leading, spacing: 10) {
            AdaptiveRow {
                RowText(label: label)
            } trailing: {
                if let contrast {
                    ContrastBadge(text: contrastNote(contrast), low: Int(contrast.contrast_x100) < Customization.contrastLowX100)
                }
            }
            ColorChoices(
                name: label,
                color: LiveLook.color(isDefault ? builtIn | 0xFF : UInt32(truncatingIfNeeded: stored)),
                custom: !isDefault && presetHit == nil,
                onPick: { model.preview(.look(target, key, $0), generation: generation, color: true) },
                onHex: set
            ) {
                SwatchButton(
                    color: LiveLook.color(builtIn | 0xFF),
                    label: localization.t("color_default"),
                    selected: isDefault,
                    isDefault: true
                ) { set(Customization.unset) }
                ForEach(presets, id: \.key) { preset in
                    SwatchButton(
                        color: LiveLook.color(UInt32(truncatingIfNeeded: preset.rgba)),
                        label: localization.t("color_\(preset.key)"),
                        selected: presetHit?.key == preset.key
                    ) { set(preset.rgba) }
                }
            }
            .id(target)
        }
    }

    // MARK: Opacity

    private func opacity(resolved: NanahoLook) -> some View {
        let generation = model.draft.generation
        let shown = look.opacityPct == Customization.unset ? Int64(resolved.opacity_pct) : look.opacityPct
        return SetupSlider(
            label: localization.t("alpha_label"),
            hint: resolved.outline ? localization.t("outline_on") : localization.t("outline_hint"),
            value: Double(shown),
            range: 0...100,
            step: 1,
            display: "\(shown)%",
            onChange: { v in
                let pct = Int64(v.rounded())
                model.preview(.look(surface, \.opacityPct, pct == Int64(host.opacityPct) ? Customization.unset : pct),
                              generation: generation)
            },
            onCommit: { model.settleDraft(generation: generation) },
            current: { Double(look.resolved(surface: surface, host: host).opacity_pct) }
        )
        .accessibilityIdentifier("look_opacity_slider")
    }
}

/// The measured contrast of the digits on their ground, live as they change.
private struct ContrastBadge: View {
    let text: String
    let low: Bool
    @Environment(\.setupPalette) private var palette

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: low ? "exclamationmark.triangle.fill" : "circle.lefthalf.filled")
                .font(.system(size: 11, weight: .bold))
                .accessibilityHidden(true)
            Text(text)
                .uiText(SetupType.chip, bold: true, relativeTo: .caption)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(low ? palette.soft : palette.ink2)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(low ? palette.softBg : palette.surf2))
        .accessibilityElement(children: .combine)
    }
}

/// The eight faces, every tile one size.
struct FaceTiles: View {
    let selected: String
    let choose: (String) -> Void
    @EnvironmentObject private var localization: LocalizationManager
    @Environment(\.dynamicTypeSize) private var type

    private var minimum: CGFloat {
        #if os(macOS)
        98
        #else
        type.isAccessibilitySize ? 220 : 128
        #endif
    }

    var body: some View {
        EqualTiles(minimum: minimum, spacing: 8) {
            ForEach(Customization.timerFontIds, id: \.self) { id in
                FaceCard(id: id, name: LookEditor.faceName(id, t: localization.t), selected: id == selected) { choose(id) }
            }
        }
    }
}

/// One timer face: "23:45" in the face, its name below. The sample shows what the
/// face looks like, so there is no description; the choice changes the tile's
/// fill and adds the check, so it never moves its neighbours. The faces' lines
/// differ in height, so the sample is boxed by its ink: it and the name stand
/// at the same place in every tile, whether a name takes one line or two.
private struct FaceCard: View {
    let id: String
    let name: String
    let selected: Bool
    let action: () -> Void
    @Environment(\.setupPalette) private var palette

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: SetupRadius.tile, style: .continuous)
        Button(action: action) {
            VStack(spacing: 4) {
                Text("23:45")
                    .font(FontLoader.timerFont(id: id, size: 24))
                    .monospacedDigit()
                    .lineLimit(1)
                    .inkBoxed(TimerInk.forFace(id), size: 24)
                    .frame(height: 24)
                    .accessibilityHidden(true)
                Text(name)
                    .uiText(SetupType.chip, bold: true, relativeTo: .caption)
                    .foregroundStyle(selected ? palette.ink : palette.ink2)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            .padding(.vertical, 14)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 72, maxHeight: .infinity, alignment: .top)
            .overlay(alignment: .topTrailing) { TileCheck(on: selected) }
            .contentShape(shape)
        }
        .setupButton(.tile(on: selected), in: shape)
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityIdentifier("face_\(id)")
    }
}

/// The mark of a chosen tile, at its top trailing corner.
struct TileCheck: View {
    let on: Bool
    @Environment(\.setupPalette) private var palette

    var body: some View {
        if on {
            Image(systemName: "checkmark.circle.fill")
                .resizable()
                .symbolRenderingMode(.palette)
                .foregroundStyle(palette.onAccent, palette.accent)
                .frame(width: SetupSize.check, height: SetupSize.check)
                .padding(6)
                .accessibilityHidden(true)
        }
    }
}

/// A 30 pt colour in a 44 pt target; the chosen one carries a check, dark or
/// light by its contrast.
struct SwatchButton: View {
    let color: Color
    let label: String
    let selected: Bool
    var isDefault = false
    let action: () -> Void
    @Environment(\.setupPalette) private var palette

    var body: some View {
        // Black and white meet at 4.6:1 where the luminance is .179.
        let pale = LiveLook.luminance(color.opaqueRgba.map { UInt32(truncatingIfNeeded: $0) } ?? 0) > 0.179
        Button(action: action) {
            ZStack {
                Circle().fill(color)
                Circle().strokeBorder(palette.line2, lineWidth: 1)
                // The default swatch carries a small "auto" mark, so it never
                // reads as a duplicate preset.
                if selected || isDefault {
                    Image(systemName: selected ? "checkmark" : "sparkle")
                        .font(.system(size: selected ? 13 : 10, weight: .bold))
                        .foregroundStyle((pale ? Color.black : .white).opacity(selected ? 1 : 0.75))
                }
            }
            .frame(width: 30, height: 30)
            .frame(width: 44, height: 44)
            .contentShape(Circle())
        }
        .setupButton(.plain, in: Circle(), highlight: .swatch)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

/// Swatches for one tap, then the system colour picker beside the same colour
/// as `#RRGGBB`. The picker streams while it is open; a typed colour applies
/// when the edit ends.
struct ColorChoices<Swatches: View>: View {
    let name: String
    let color: Color
    let custom: Bool
    let onPick: (Int64) -> Void
    let onHex: (Int64) -> Void
    @ViewBuilder let swatches: () -> Swatches
    @EnvironmentObject private var localization: LocalizationManager
    @Environment(\.setupPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SwatchRows { swatches() }
                // The circles, not their targets, line up with the words above.
                .padding(.horizontal, -5)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(name)
            // At large text the field stands under the word, which never breaks inside.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    picker
                    Spacer(minLength: 0)
                    HexField(name: name, color: color, onHex: onHex)
                }
                VStack(alignment: .leading, spacing: 8) {
                    picker
                    HexField(name: name, color: color, onHex: onHex)
                }
            }
        }
    }

    private var picker: some View {
        HStack(spacing: 10) {
            well
                .accessibilityLabel("\(name), \(localization.t("color_custom"))")
                .accessibilityAddTraits(custom ? .isSelected : [])
            Text(localization.t("color_custom"))
                .uiText(SetupType.row, bold: true, relativeTo: .subheadline)
                .foregroundStyle(custom ? palette.ink : palette.ink2)
                .lineLimit(1)
                .accessibilityHidden(true)
        }
    }

    private var well: some View {
        #if os(iOS)
        ColorPicker(selection: Binding(get: { color }, set: { if let rgba = $0.opaqueRgba { onPick(rgba) } }),
                    supportsOpacity: false) { Text(name) }
            .labelsHidden()
            .frame(width: 44, height: 44)
        #else
        ColorWell(color: color, changed: onPick)
            .frame(width: 44, height: 26)
            .frame(height: 44)
        #endif
    }
}

/// Swatches in one row, or in two even ones: never a full row and a stray pair.
struct SwatchRows: Layout {
    private static var side: CGFloat { 44 }
    private static var narrowest: CGFloat { 42 }

    static func grid(count: Int, width: CGFloat) -> (columns: Int, pitch: CGFloat) {
        let columns = CGFloat(count) * narrowest <= width ? count : max(1, min(Int(width / narrowest), (count + 1) / 2))
        return (columns, min(48, max(narrowest, width / 8)))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let ideal = CGFloat(subviews.count) * 48
        let width = proposal.width.map { $0.isFinite ? $0 : ideal } ?? ideal
        guard !subviews.isEmpty else { return .zero }
        let columns = Self.grid(count: subviews.count, width: width).columns
        let rows = (subviews.count + columns - 1) / columns
        return CGSize(width: width, height: CGFloat(rows) * Self.side + CGFloat(rows - 1) * 4)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (columns, pitch) = Self.grid(count: subviews.count, width: bounds.width)
        for (i, view) in subviews.enumerated() {
            view.place(
                at: CGPoint(x: bounds.minX + CGFloat(i % columns) * pitch, y: bounds.minY + CGFloat(i / columns) * (Self.side + 4)),
                proposal: ProposedViewSize(width: Self.side, height: Self.side)
            )
        }
    }
}

struct HexField: View {
    let name: String
    let color: Color
    let onHex: (Int64) -> Void
    @State private var draft: FieldDraft<String, String>?
    @FocusState private var focused: Bool
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 15
    @Environment(\.setupEditing) private var editing
    @Environment(\.setupPalette) private var palette

    /// What was typed, without outer spaces and the leading `#`.
    private static func digits(_ raw: String) -> Substring {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("#") ? trimmed.dropFirst() : trimmed[...]
    }

    /// `0xRRGGBBFF` of `RRGGBB` or `#RRGGBB`, nil for anything else.
    static func parse(_ raw: String) -> Int64? {
        let digits = digits(raw)
        guard digits.utf8.count == 6, digits.allSatisfy(\.isHexDigit), let rgb = Int64(digits, radix: 16) else { return nil }
        return rgb << 8 | 0xFF
    }

    private var value: String {
        String(format: "#%06X", UInt32(truncatingIfNeeded: (color.opaqueRgba ?? 0) >> 8))
    }

    /// What was typed over the colour in use. The native field also writes its text back after
    /// Return, when nothing is being typed.
    private var text: String? { draft?.current(value) }

    /// Six digits or more, the `#` aside, that are not a colour (fewer are still being typed).
    static func isInvalid(_ raw: String) -> Bool { digits(raw).count >= 6 && parse(raw) == nil }

    /// A colour is applied; anything else goes back to the colour in use.
    private func settle() {
        defer { draft = nil }
        if let text, let rgba = Self.parse(text), rgba != color.opaqueRgba { onHex(rgba) }
    }

    private func cancel() {
        draft = nil
        focused = false
    }

    var body: some View {
        TextField(text: Binding(get: { text ?? value }, set: { draft = FieldDraft(edit: $0, over: value) }), prompt: Text(verbatim: "#RRGGBB")) {
            Text(verbatim: "\(name) #RRGGBB")
        }
        .font(.system(size: min(24, size), weight: .semibold, design: .monospaced))
        .foregroundStyle(palette.ink)
        .textFieldStyle(.plain)
        .multilineTextAlignment(.center)
        .autocorrectionDisabled()
        #if os(iOS)
        .textInputAutocapitalization(.characters)
        .keyboardType(.asciiCapable)
        .submitLabel(.done)
        #endif
        .focused($focused)
        .padding(.horizontal, 10)
        .frame(width: min(168, max(112, size * 7.6)), height: 44)
        .modifier(EntrySurface(focused: focused, invalid: text.map(Self.isInvalid) ?? false))
        .fieldBlock()
        .onSubmit { settle(); focused = false }
        .modifier(FieldEscape(focused: focused, cancel: cancel))
        // And a colour that comes back later does not bring an old draft with it.
        .modifier(MascotOnChange(value: value) { _ in draft = nil })
        .modifier(MascotOnChange(value: focused) { active in
            if active {
                editing?.begin("hex \(name)", cancel: cancel)
            } else {
                settle()
                editing?.end("hex \(name)")
            }
        })
        .onDisappear {
            settle()
            editing?.end("hex \(name)")
        }
        .accessibilityIdentifier("hex_field")
    }
}

#if os(macOS)
/// The system colour well. AppKit's own, so a colour from the shared panel can
/// be traced to the well that opened it (``SetupColorPanel``).
private struct ColorWell: NSViewRepresentable {
    let color: Color
    let changed: (Int64) -> Void

    final class Well: NSColorWell {
        var changed: ((Int64) -> Void)?

        override func activate(_ exclusive: Bool) {
            SetupColorPanel.owner = self
            NSColorPanel.shared.showsAlpha = false
            super.activate(true)
        }

        @objc func picked() {
            guard let rgba = Color(nsColor: color).opaqueRgba else { return }
            changed?(rgba)
        }
    }

    func makeNSView(context: Context) -> Well {
        let well = Well()
        well.colorWellStyle = .default
        well.target = well
        well.action = #selector(Well.picked)
        return well
    }

    func updateNSView(_ well: Well, context: Context) {
        well.changed = changed
        if Color(nsColor: well.color).opaqueRgba != color.opaqueRgba { well.color = NSColor(color) }
    }

    static func dismantleNSView(_ well: Well, coordinator: ()) {
        if SetupColorPanel.owner === well { SetupColorPanel.close() }
        well.changed = nil
    }
}
#endif

// MARK: - Offsets editor

/// Up to six offsets (core `MAX_OFFSETS`): one row each with its live
/// readout, add / remove, readout placement and tags. Edits apply to the
/// running surfaces at once (the model persists every valid list).
struct OffsetsEditor: View {
    @ObservedObject var model: TimerAppModel
    @EnvironmentObject private var localization: LocalizationManager
    @Environment(\.setupEditing) private var editing
    @Environment(\.setupPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: OffsetRow.ID?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            EditorBlock(spacing: 14) { rows }
            EditorBlockDivider()
            EditorBlock(spacing: 14) { placement }
        }
        // A blocked Done, step or Start puts the cursor in the row to fix;
        // the focus scrolls it into view.
        .onReceive(model.invalidOffsetFocus) { focused = $0 }
        // Opened because of that row: the sheet has to be in place first.
        .onAppear {
            guard let row = model.firstInvalidOffset else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { focused = row }
        }
        .modifier(MascotOnChange(value: focused) { row in
            if row != nil { editing?.begin("offset") { focused = nil } } else { editing?.end("offset") }
        })
        .onDisappear { editing?.end("offset") }
        #if os(iOS)
        .modifier(NumberPadDone(focused: $focused, title: localization.t("keyboard_done")))
        #endif
    }

    @ViewBuilder private var rows: some View {
        let seconds = model.offsetRows.map { OffsetRowView.seconds($0.text, localization) ?? "" }
        VStack(spacing: 12) {
            ForEach(Array(model.offsetRows.enumerated()), id: \.element.id) { index, row in
                OffsetRowView(
                    index: index,
                    row: row,
                    column: seconds,
                    battleTime: model.composedBattleTime,
                    timeZoneId: model.timeZoneId,
                    canRemove: model.offsetRows.count > 1,
                    focused: $focused,
                    onText: { model.setOffsetText(id: row.id, $0) },
                    onRemove: {
                        withAnimation(SetupMotion.stateChange(reduceMotion: reduceMotion)) {
                            model.removeOffsetRow(id: row.id)
                        }
                    }
                )
                .transition(reduceMotion ? .identity : .opacity.combined(with: .move(edge: .top)))
            }
        }
        addButton
    }

    @ViewBuilder private var placement: some View {
        VStack(alignment: .leading, spacing: 8) {
            RowText(label: localization.t("place_label"))
            SegmentedChoice(
                label: localization.t("place_label"),
                options: [
                    (PiPOffsetLayout.auto, localization.t("place_auto")),
                    (PiPOffsetLayout.bottom, localization.t("place_below")),
                    (PiPOffsetLayout.sides, localization.t("place_sides")),
                ],
                selection: Binding(get: { model.pipOffsetLayout }, set: { model.setPipOffsetLayout($0) })
            )
        }
        RowDivider()
        SetupSwitch(isOn: Binding(get: { model.offsetTags == 1 }, set: { model.setOffsetTags($0 ? 1 : 0) })) {
            RowText(label: localization.t("tags_label"), hint: localization.t("tags_hint"))
        }
        .accessibilityIdentifier("offset_tags_switch")
    }

    private var addButton: some View {
        let count = model.offsetRows.count
        let max = SessionTimeline.maxOffsets
        let full = count >= max
        let title = full
            ? String(format: localization.t("offset_limit"), max)
            : String(format: localization.t("offset_add"), count, max)
        return LinkButton(title: title, systemImage: full ? nil : "plus") {
            withAnimation(SetupMotion.stateChange(reduceMotion: reduceMotion)) {
                if let id = model.addOffsetRow() { focused = id }
            }
        }
        .disabled(full)
        .accessibilityIdentifier("offset_add_button")
    }
}

#if os(iOS)
/// The iPhone number pad has no return key: a keyboard Done item closes it
/// (scrolling the screen does too). iPad shows its full keyboard, with its own
/// dismiss key, and there the toolbar's full-width bar covered the focused
/// row and swallowed taps on its +/- button, so iPad gets none.
private struct NumberPadDone: ViewModifier {
    var focused: FocusState<OffsetRow.ID?>.Binding
    let title: String

    func body(content: Content) -> some View {
        if UIDevice.current.userInterfaceIdiom == .phone {
            content.toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    if focused.wrappedValue != nil {
                        Spacer()
                        Button(title) { focused.wrappedValue = nil }
                            .accessibilityIdentifier("offset_keyboard_done")
                    }
                }
            }
        } else {
            content
        }
    }
}
#endif

/// Flips the sign of an offset being typed: the iOS number pad has no minus
/// key (same as Android). Empty -> "-", "-" -> "",
/// "+500" -> "-500", "-500" -> "500", "500" -> "-500".
func toggledOffsetSign(_ text: String) -> String {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.hasPrefix("-") { return String(trimmed.dropFirst()) }
    if trimmed.hasPrefix("+") { return "-" + trimmed.dropFirst() }
    return "-" + trimmed
}

/// Signed seconds of an offset: up to three decimals, no trailing zeros.
func offsetSeconds(_ ms: Int64) -> String {
    var text = String(format: "%+.3f", locale: Locale(identifier: "en_US_POSIX"), Double(ms) / 1_000)
    while text.last == "0" { text.removeLast() }
    if text.last == "." { text.removeLast() }
    return text
}

private struct OffsetRowView: View {
    let index: Int
    let row: OffsetRow
    /// Every row's seconds: the widest sets one column, so the fields end together.
    let column: [String]
    let battleTime: String?
    let timeZoneId: String
    let canRemove: Bool
    var focused: FocusState<OffsetRow.ID?>.Binding
    let onText: (String) -> Void
    let onRemove: () -> Void
    @EnvironmentObject private var localization: LocalizationManager
    @Environment(\.setupPalette) private var palette
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @ScaledMetric(relativeTo: .body) private var digitSize: CGFloat = 16

    private static let fieldMinWidth: CGFloat = 104

    private var parsed: Result<Int64, OffsetParseError>? { TimerAppModel.parseOffset(row.text) }

    private var invalid: Bool { TimerAppModel.isInvalidOffset(row.text) }

    static func seconds(_ text: String, _ localization: LocalizationManager) -> String? {
        guard case let .success(ms) = TimerAppModel.parseOffset(text) else { return nil }
        return offsetSeconds(ms) + localization.t("offset_seconds_unit")
    }

    var body: some View {
        let label = String(format: localization.t("offset_row_label"), index + 1)
        #if os(iOS)
        let shape = RoundedRectangle(cornerRadius: SetupRadius.field, style: .continuous)
        #endif
        let field = TextField(localization.t("offset_placeholder"), text: Binding(get: { row.text }, set: onText))
            #if os(iOS)
            .keyboardType(UIDevice.current.userInterfaceIdiom == .phone ? .numberPad : .default)
            #endif
            .uiNumber(min(31, digitSize))
            .foregroundStyle(palette.ink)
            .textFieldStyle(.plain)
            .focused(focused, equals: row.id)
            .padding(.horizontal, 12)
            // Room for the widest value ("-3600000"); a row that cannot give
            // the field this much moves its readout below.
            .frame(minWidth: Self.fieldMinWidth, minHeight: 44)
            .modifier(EntrySurface(focused: focused.wrappedValue == row.id, invalid: invalid))
            .modifier(FieldEscape(focused: focused.wrappedValue == row.id) { focused.wrappedValue = nil })
            .accessibilityLabel(label)
            .accessibilityIdentifier("offset_field_\(index)")

        let entry = HStack(spacing: 6) {
            // The iPhone number pad has no minus key; a Mac keyboard does.
            #if os(iOS)
            Button { onText(toggledOffsetSign(row.text)) } label: {
                Image(systemName: "plus.forwardslash.minus")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(shape)
            }
            .setupButton(.quiet, in: shape)
            .accessibilityLabel(String(format: localization.t("offset_sign_toggle"), index + 1))
            .accessibilityValue(localization.t(row.text.trimmingCharacters(in: .whitespaces).hasPrefix("-") ? "offset_sign_negative" : "offset_sign_positive"))
            .accessibilityIdentifier("offset_sign_\(index)")
            #endif
            field
        }

        let readout = HStack(spacing: 8) {
            ZStack(alignment: .trailing) {
                ForEach(Array(column.enumerated()), id: \.offset) { Text($0.element).hidden() }
                Text(Self.seconds(row.text, localization) ?? "")
            }
            .uiText(SetupType.hint, relativeTo: .footnote)
            .foregroundStyle(palette.ink3)
            .fixedSize()
            if let battleTime {
                // Half-typed: the readout is gone, its place is not.
                let ms = try? parsed?.get()
                OffsetPreviewText(offsetMs: ms ?? 0, battleTime: battleTime, timeZoneId: timeZoneId)
                    .opacity(ms == nil ? 0 : 1)
                    .accessibilityHidden(ms == nil)
            }
            if canRemove {
                Button(action: onRemove) {
                    Image(systemName: "minus.circle.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(palette.ink3)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .setupButton(.plain, in: Circle())
                .accessibilityLabel(String(format: localization.t("offset_remove"), index + 1))
                .accessibilityIdentifier("offset_remove_\(index)")
            }
        }

        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .uiText(SetupType.label, bold: true, relativeTo: .subheadline)
                .foregroundStyle(palette.ink2)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(true)
            if dynamicTypeSize.isAccessibilitySize {
                entry
                readout
            } else {
                #if os(macOS)
                HStack(spacing: 10) {
                    entry
                    readout.fixedSize()
                }
                #else
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        entry
                        readout.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        entry
                        readout
                    }
                }
                #endif
            }
            if invalid {
                Label(localization.t("offset_invalid"), systemImage: "exclamationmark.circle.fill")
                    .uiText(SetupType.hint, bold: true, relativeTo: .footnote)
                    .foregroundStyle(palette.seal)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("offset_invalid_text")
            }
        }
        .fieldBlock()
    }
}

/// The live "SS" readout of one offset (a leaf: it alone observes the
/// per-frame clock, at the setup rate).
struct OffsetPreviewText: View {
    let offsetMs: Int64
    let battleTime: String
    let timeZoneId: String
    @ObservedObject private var live = SharedRemoteClock.shared.live
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 17
    @Environment(\.setupFrozen) private var frozen
    @Environment(\.setupPalette) private var palette

    var body: some View {
        // Reused across ticks (keyed on battle time and zone), so the
        // battle-start cache holds and each tick is one core call.
        let timeline = SessionTimeline.cached(battleTime: battleTime, timeZoneId: timeZoneId)
        let text = timeline.formatOffsetSeconds(nowUtcMs: frozen?.nowUtcMs ?? live.nowUtcMs, offsetMs: offsetMs)
        Text(text)
            .uiNumber(min(31, size))
            .monospacedDigit()
            .foregroundStyle(palette.accent)
            .frame(minWidth: 28)
            .accessibilityHidden(true)
    }
}

// MARK: - PiP size (iOS)

#if os(iOS)
extension TimerAppModel {
    /// The readouts, tags and aids the floating card has to hold, with the edit in progress.
    var pipShape: PiPCardLayout.Shape {
        var shape = savedPipShape
        shape.offsetScale = pipCard.offsetScale
        return shape
    }

    private var savedPipShape: PiPCardLayout.Shape {
        let offsets = effectiveOffsets, rhythm = effectiveRhythm
        return PiPCardLayout.Shape(
            timerText: showMs ? "00:00:00" : "00:00", offsetCount: offsets.count, offsetScale: effectivePipOffsetScale,
            offsetLayout: pipOffsetLayout,
            fontId: LiveLook.resolve(effectiveLook(for: .pip), surface: .pip, host: Customization.pipHostLook).font,
            tags: LiveLook.tagTexts(offsets, setting: offsetTags, surface: .pip),
            cue: CueSurfaceInput.on(rhythm) ? (rhythm, CueRoom.layoutAids(rhythm, reduced: UIAccessibility.isReduceMotionEnabled)) : nil
        )
    }

    private static var lastPipCard: (size: CGSize, shape: PiPCardLayout.Shape, card: PiPCardLayout.Card)?

    /// The floating card as it is drawn everywhere: the saved one, or the nearest that shows every
    /// readout. The saved one is kept until a slider is moved.
    var pipCard: PiPCardLayout.Card {
        let size = effectivePipSize, shape = savedPipShape
        if let last = Self.lastPipCard, last.size == size, last.shape == shape { return last.card }
        let card = PiPCardLayout.settled(size, shape)
        Self.lastPipCard = (size, shape, card)
        return card
    }

    /// Before one of its values is edited: what is drawn becomes what is saved, so the others stay.
    func keepPipCard() {
        let card = pipCard
        if card.size != effectivePipSize { setPipSize(card.size) }
        if card.offsetScale != effectivePipOffsetScale { setPipOffsetScale(card.offsetScale) }
    }

    /// A sample of the width or height slider. A step that would lose a number is passed over.
    func previewPip(size: CGSize, generation: Int) {
        guard generation == draft.generation, PiPCardLayout.showsAll(size, pipShape) else { return }
        keepPipCard()
        preview(.pipSize(size), generation: generation)
    }

    func previewPip(offsetScale: CGFloat, generation: Int) {
        var shape = pipShape
        shape.offsetScale = offsetScale
        guard generation == draft.generation, PiPCardLayout.showsAll(pipCard.size, shape) else { return }
        keepPipCard()
        preview(.pipOffsetScale(offsetScale), generation: generation)
    }
}

/// The floating card's render size (manual width + height, the size the
/// system reports for the floating window, Fit to digits) and, with
/// offsets, the readout size. Edits the model, which the card follows
/// live, so a floating card re-fits as the sliders move.
struct PiPSizePanel: View {
    @ObservedObject var model: TimerAppModel
    @EnvironmentObject private var localization: LocalizationManager
    @Environment(\.setupPalette) private var palette

    private var recommended: CGSize { PiPTimerController.defaultPipSize() }
    private var size: CGSize { model.pipCard.size }
    private var shape: PiPCardLayout.Shape { model.pipShape }

    private var fitted: CGSize { PiPCardLayout.fitted(width: size.width, shape) }

    private var atDefaults: Bool {
        model.pipSizeOverride == nil && size == recommended
            && model.pipCard.offsetScale == PiPTimerController.defaultOffsetScale
    }

    var body: some View {
        DraftContent(draft: model.draft) { sliders }
    }

    private func sizeSlider(
        _ key: String, id: String, value: CGFloat, range: ClosedRange<CGFloat>, resized: @escaping (CGFloat) -> CGSize,
        current: @escaping () -> CGFloat
    ) -> some View {
        let generation = model.draft.generation
        return SetupSlider(
            label: localization.t(key),
            value: Double(value),
            range: Double(range.lowerBound)...Double(range.upperBound),
            step: Double(PiPTimerController.pipSizeStep),
            display: "\(Int(value))",
            onChange: { model.previewPip(size: resized(CGFloat($0)), generation: generation) },
            onCommit: { model.settleDraft(generation: generation) },
            current: { Double(current()) }
        )
        .accessibilityIdentifier(id)
    }

    private var sliders: some View {
        let generation = model.draft.generation
        let size = size
        // Every size on offer shows the whole time, every offset and every aid.
        func range(width: Bool) -> ClosedRange<CGFloat> { PiPCardLayout.sideRange(width: width, now: size, shape) }
        let scales = PiPCardLayout.offsetRange(size, shape)
        func scale() -> CGFloat { min(max(model.pipCard.offsetScale, scales.lowerBound), scales.upperBound) }
        return VStack(alignment: .leading, spacing: 16) {
            EditorBlock {
                sizeSlider(
                    "pip_size_width", id: "pip_width_slider", value: size.width,
                    range: range(width: true),
                    resized: { CGSize(width: $0, height: model.pipCard.size.height) }, current: { model.pipCard.size.width }
                )
                RowDivider()
                sizeSlider(
                    "pip_size_height", id: "pip_height_slider", value: size.height,
                    range: range(width: false),
                    resized: { CGSize(width: model.pipCard.size.width, height: $0) }, current: { model.pipCard.size.height }
                )
                if !model.effectiveOffsets.isEmpty {
                    RowDivider()
                    SetupSlider(
                        label: localization.t("pip_offset_size"),
                        value: Double(scale()),
                        range: Double(scales.lowerBound)...Double(scales.upperBound),
                        step: Double(PiPTimerController.offsetScaleStep),
                        display: "\(Int((scale() * 100).rounded()))%",
                        onChange: { model.previewPip(offsetScale: CGFloat($0), generation: generation) },
                        onCommit: { model.settleDraft(generation: generation) },
                        current: { Double(scale()) }
                    )
                }
            }
            // Side by side from the leading edge while both fit, else stacked.
            AdaptiveGlassGroup(spacing: 6, isDark: palette.isDark) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { fitButton; resetButton; Spacer(minLength: 0) }
                    VStack(alignment: .leading, spacing: 8) { fitButton; resetButton }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                // The system's own window size, once a card floats (the buffer
                // size is already the disclosure summary).
                if let window = model.pipWindowSize {
                    HintText("\(localization.t("pip_size_window")) \(Int(window.width)) × \(Int(window.height))")
                }
                HintText(localization.t("pip_size_apply_hint"))
            }
        }
    }

    private var fitButton: some View {
        let fitted = fitted
        return LinkButton(title: localization.t("pip_size_fit"), systemImage: "arrow.up.and.down.text.horizontal") {
            model.settleDraft()
            let fitted = self.fitted
            model.keepPipCard()
            model.setPipSize(fitted)
        }
        .disabled(size == fitted)
    }

    private var resetButton: some View {
        LinkButton(title: localization.t("pip_size_reset"), systemImage: "arrow.counterclockwise") {
            model.endEditingTarget(discard: true)
            model.resetPipSize()
            model.setPipOffsetScale(PiPTimerController.defaultOffsetScale)
        }
        .disabled(atDefaults)
    }
}
#endif

// MARK: - Mascot and wizard controls

/// The header's show / hide button for Nanaho (her icon
/// filling a circle like the theme and language buttons beside it, before
/// the theme button, like the desktop header); her voice toggle lives in her speech bubble. She draws on the
/// foreground setup screen only (it never fights the game for
/// resources). None in a build without her, nor in a frozen (snapshot) screen.
struct MascotHeaderSlot: View {
    @ObservedObject private var settings = MascotSettings.shared
    @EnvironmentObject private var localization: LocalizationManager
    @Environment(\.setupFrozen) private var frozen

    @Environment(\.mascotStill) private var still

    var body: some View {
        if (MascotAssets.bundled && frozen == nil) || still != nil {
            MascotHeaderButton(
                shown: settings.shown, label: localization.t("mascot_show_label"), icon: MascotAssets.icon
            ) { settings.setShown(!settings.shown) }
        }
    }
}

/// The setup wizard's way back, near the bottom of the setup screen: the bind rune
/// and "Open the setup guide" in a pill. The screen is rebuilt when the wizard
/// closes, so focus lands here then (VoiceOver and the keyboard carry on from it).
struct WizardSectionSlot: View {
    @ObservedObject var model: TimerAppModel
    @EnvironmentObject private var localization: LocalizationManager
    @AccessibilityFocusState private var focused: Bool

    var body: some View {
        HStack {
            Spacer(minLength: 0)
            Button { model.openWizard() } label: {
                HStack(spacing: 10) {
                    BindRune(size: 20).accessibilityHidden(true)
                    Text(localization.t("wizard_reopen"))
                        .uiText(SetupType.control, bold: true, relativeTo: .headline)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .frame(minHeight: SetupSize.control)
                .contentShape(Capsule())
            }
            .setupButton(.quiet, in: Capsule())
            .accessibilityFocused($focused)
            .accessibilityIdentifier("wizard_reopen")
            Spacer(minLength: 0)
        }
        .padding(.top, 4)
        .onAppear { if model.wizardClosed > 0 { focused = true } }
    }
}
