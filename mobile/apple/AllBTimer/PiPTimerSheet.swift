import CoreText
import SwiftUI

/// Modal sheet that hosts the compact live timer and hands it to the PiP
/// controller.
///
/// On iPad / iPhone this sheet is shown once, the user taps "Start
/// floating", and PiP pops the timer out into a small floating card they
/// can drag around while playing the game in another window or on a
/// different device.
///
/// Surface contract: only the timer and a minimal start/stop control.
/// No phase labels, no sync badge — that lives only on the setup screen.
///
/// Preview-overlap contract: the
/// ``AVSampleBufferDisplayLayer`` must stay attached to the visible view
/// hierarchy for ``startPictureInPicture()`` to work, and
/// ``configure(...)`` renders one frame into it so the system has
/// content to grab — but that pre-rendered frame must NEVER be visible
/// to the user underneath the live SwiftUI preview text (stacking
/// translucent text straight over the layer would produce two
/// misaligned timer readouts at once). An opaque cover panel
/// therefore always sits between the layer and the preview content:
/// live timer text while inline, a "floating" placeholder while PiP has
/// the layer. Do not remove the cover or make it translucent.
struct PiPTimerSheet: View {
    let battleTime: String
    let timeZoneId: String
    let pipFrameRate: PiPFrameRate
    let offsetsMs: [Int64]
    let showMs: Bool
    /// Per-device recommended buffer size, used to drive the "Reset to
    /// recommended" action.
    let recommendedPipSize: CGSize
    /// Persist a manual size, or reset to the recommended size when `nil`.
    let onPipSizeChange: (CGSize?) -> Void
    /// Persist the advanced-mode offset-readout size (drives the reserved
    /// band thickness). Only meaningful while advanced mode is on.
    let onPipOffsetScaleChange: (CGFloat) -> Void
    /// Persist the advanced-mode offset-readout layout (auto / bottom / sides).
    let onPipOffsetLayoutChange: (PiPOffsetLayout) -> Void
    let onDismiss: () -> Void
    @StateObject private var localization = LocalizationManager.shared
    // ``timeline`` is a *value-type* property derived from the
    // battle-time + timezone-id inputs. SwiftUI re-runs ``init`` every
    // time the parent passes a different ``timeZoneId``, so this stays
    // current for the inline view's ``timerText`` reads. The PiP
    // controller — a long-lived ``@StateObject`` — also needs to be
    // told about the new timeline; ``.onChange`` modifiers below
    // re-issue ``configure(...)`` so the cardTextProvider closure
    // captures the freshly-built timeline.
    private let timeline: SessionTimeline

    @StateObject private var pipController = PiPTimerController()
    @ObservedObject private var remote = SharedRemoteClock.shared
    @Environment(\.colorScheme) private var colorScheme

    /// Live PiP render-buffer size, seeded from the persisted value and
    /// driven by the Width + Height sliders. Drives the controller's
    /// ``configure`` and the inline preview so both stay a faithful model of
    /// the floating card.
    @State private var pipSize: CGSize
    /// Whether the (default-collapsed) size controls are expanded, so the
    /// sheet keeps its minimal surface unless the user opts in to tuning.
    @State private var showSizeControls: Bool = false
    /// Whether an explicit size override is currently stored. Tracked
    /// locally (not via value-equality with the preset) so the user can
    /// always clear an override back to the "follow preset" sentinel - even
    /// if they dialled the sliders to exactly the recommended values.
    @State private var hasSizeOverride: Bool
    /// Live advanced-mode offset-readout size (drives the reserved band).
    /// Seeded from the persisted value; the slider drives it and
    /// ``configurePiPController`` hands it to the controller so the floating
    /// card re-renders live.
    @State private var offsetScale: CGFloat
    /// Live advanced-mode offset-readout layout (auto / bottom / sides).
    @State private var offsetLayout: PiPOffsetLayout

    private var isDark: Bool { colorScheme == .dark }

    /// Aspect ratio of the inline preview, derived from the live buffer size
    /// so the preview and the floating card never disagree.
    private var previewAspectRatio: CGFloat {
        pipSize.width / max(pipSize.height, 1)
    }

    init(
        battleTime: String,
        timeZoneId: String,
        pipFrameRate: PiPFrameRate,
        offsetsMs: [Int64] = [],
        showMs: Bool = true,
        pipSizeOverride: CGSize?,
        recommendedPipSize: CGSize,
        pipOffsetScale: CGFloat = PiPTimerController.defaultOffsetScale,
        pipOffsetLayout: PiPOffsetLayout = .defaultValue,
        onPipSizeChange: @escaping (CGSize?) -> Void,
        onPipOffsetScaleChange: @escaping (CGFloat) -> Void = { _ in },
        onPipOffsetLayoutChange: @escaping (PiPOffsetLayout) -> Void = { _ in },
        onDismiss: @escaping () -> Void,
    ) {
        self.battleTime = battleTime
        self.timeZoneId = timeZoneId
        self.pipFrameRate = pipFrameRate
        self.offsetsMs = SessionTimeline.sanitizeOffsets(offsetsMs.map { Optional($0) })
        self.showMs = showMs
        self.recommendedPipSize = recommendedPipSize
        self.onPipSizeChange = onPipSizeChange
        self.onPipOffsetScaleChange = onPipOffsetScaleChange
        self.onPipOffsetLayoutChange = onPipOffsetLayoutChange
        self.onDismiss = onDismiss
        self.timeline = SessionTimeline(battleTime: battleTime, timeZoneId: timeZoneId)
        // Seed the live size from the override (falling back to the preset)
        // and remember whether an explicit override exists so the Reset
        // button can always clear back to the follow-preset sentinel.
        _pipSize = State(initialValue: pipSizeOverride ?? recommendedPipSize)
        _hasSizeOverride = State(initialValue: pipSizeOverride != nil)
        _offsetScale = State(initialValue: PiPTimerController.sanitizeOffsetScale(pipOffsetScale))
        _offsetLayout = State(initialValue: pipOffsetLayout)
    }

    var body: some View {
        ZStack {
            AuroraBackground(isDark: isDark)

            VStack(spacing: 18) {
                header

                previewCard
                    .frame(maxWidth: 560)

                toggleButton
                    .frame(maxWidth: 560)

                Text(hintText)
                    .font(FontLoader.uiFont(size: 12))
                    .foregroundStyle(GlassPalette.bodyColor(isDark: isDark))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .frame(maxWidth: 560)

                if pipController.isSupported {
                    sizePanel
                        .frame(maxWidth: 560)
                }

                Spacer(minLength: 0)
            }
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .onAppear {
            configurePiPController()
        }
        // Safety net: persist the final size on dismiss in case the slider's
        // drag-end callback was missed (it can be, when a drag releases at a
        // min/max boundary). No-op when no override is set (Reset already
        // wrote the nil sentinel).
        .onDisappear {
            if hasSizeOverride { onPipSizeChange(pipSize) }
            onPipOffsetScaleChange(offsetScale)
        }
        // Re-issue ``configure(...)`` whenever the parent hands us a
        // different timezone, battle, or frame-rate. Without these
        // observers the ``cardTextProvider`` closure captured on first
        // ``.onAppear`` keeps formatting against the *original*
        // ``timeline`` value — so a mid-session timezone change (or a
        // user re-entering the picker) updates the inline view but
        // leaves the floating PiP card stale until the sheet is
        // dismissed and reopened.
        //
        // The single-parameter ``.onChange(of:) { _ in ... }`` form is
        // soft-deprecated on iOS 17+ in favour of a no-arg or
        // ``oldValue, newValue`` closure. Use the new form via
        // ``if #available`` so we silence the iOS 17+ warning while
        // keeping the iOS 16 deployment target.
        .modifier(
            ConfigureOnInputChange(
                timeZoneId: timeZoneId,
                battleTime: battleTime,
                pipFrameRate: pipFrameRate,
                offsetsKey: offsetsMs.map(String.init).joined(separator: ","),
                showMs: showMs,
                // Drives a live reconfigure (and PiP window re-fit) as the
                // size sliders move; persistence is deferred to drag-end.
                sizeKey: "\(Int(pipSize.width))x\(Int(pipSize.height))",
                // Re-renders the offset readouts live as the offset slider moves.
                offsetScaleKey: Int((offsetScale * 100).rounded()),
                // Re-renders live when the placement picker changes.
                offsetLayoutKey: offsetLayout.rawValue,
                action: configurePiPController,
            )
        )
        // The placement picker is a discrete choice (no drag), so persist it
        // immediately; the live reconfigure is handled by ``offsetLayoutKey``.
        .modifier(OnChangePersist(value: offsetLayout, action: onPipOffsetLayoutChange))
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center) {
            Text(localization.t("pip_sheet_title"))
                .font(FontLoader.uiFont(size: 20, weight: .bold))
                .foregroundStyle(GlassPalette.titleColor(isDark: isDark))
            Spacer()
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .frame(width: 32, height: 32)
                    // `interactive: false` (default) + `contentShape` — see
                    // ContentView SecondaryButton note for why both are
                    // required on iOS 26 for glass-backed Button labels.
                    .adaptiveGlass(in: Circle(), isDark: isDark)
                    .foregroundStyle(.secondary)
                    // Glass circle stays 32 pt; the hit area meets the
                    // 44 pt HIG minimum.
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(PressableButtonStyle())
        }
    }

    // MARK: Preview

    private var previewCard: some View {
        ZStack {
            // Hosts the AVSampleBufferDisplayLayer inside the visible
            // view tree so AVPictureInPictureController can start.
            // Always covered by the opaque panel below — the user reads
            // the SwiftUI preview, never the layer's pre-rendered frame.
            SampleBufferLayerView(layer: pipController.sampleBufferDisplayLayer)

            // Opaque cover. Pure black to match the rendered PiP card,
            // so what the user sees inline is exactly what the floating
            // card will look like.
            Color.black

            if pipController.isActive {
                floatingPlaceholder
            } else {
                // Faithful preview: lay out the timer + offset readouts with
                // the SAME ``PiPCardLayout`` the floating card uses, scaled from
                // card points to the preview's pixel size. So the reserved
                // band, the timer's centring + size, the layout switch, and the
                // corner-anchored offsets all match what the user will get.
                GeometryReader { geo in
                    let layout = PiPCardLayout.compute(
                        cardSize: pipSize,
                        timerText: timerText,
                        offsetTexts: offsetTexts,
                        offsetScale: offsetScale,
                        offsetLayout: offsetLayout,
                    )
                    let scale = geo.size.width / max(pipSize.width, 1)
                    ZStack {
                        previewElement(layout.timer, color: .white, scale: scale)
                        ForEach(Array(layout.offsets.enumerated()), id: \.offset) { _, element in
                            previewElement(element, color: offsetReadoutColor, scale: scale)
                        }
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                }
            }
        }
        // Match the PiP render surface so the preview is a faithful scale
        // model of the floating card. The buffer narrows (width only) when
        // show-ms is off; the dimensions come from ``PiPTimerController`` so
        // the preview can never drift from the actual render size.
        .aspectRatio(previewAspectRatio, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(GlassPalette.edge(isDark: isDark), lineWidth: 1),
        )
        .shadow(color: Color.black.opacity(0.30), radius: 18, y: 10)
    }

    private var floatingPlaceholder: some View {
        VStack(spacing: 10) {
            Image(systemName: "pip.fill")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(Color(red: 0.55, green: 0.63, blue: 0.78))
            Text(localization.t("pip_active_placeholder"))
                .font(FontLoader.uiFont(size: 13, weight: .semibold))
                .foregroundStyle(GlassPalette.offsetReadout)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
        }
    }

    // MARK: Start / stop

    private var toggleButton: some View {
        Button(action: {
            if pipController.isActive {
                pipController.stopPictureInPicture()
            } else {
                pipController.startPictureInPicture()
            }
        }) {
            Label(
                localization.t(pipController.isActive ? "pip_stop_floating" : "pip_start_floating"),
                systemImage: pipController.isActive ? "pip.exit" : "pip.enter",
            )
            .font(FontLoader.uiFont(size: 15, weight: .bold))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .foregroundStyle(pipController.isActive ? GlassPalette.accent : Color.white)
            .background(
                buttonBackground,
                in: RoundedRectangle(cornerRadius: 16, style: .continuous),
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(
                        pipController.isActive
                            ? GlassPalette.accent.opacity(0.4)
                            : Color.white.opacity(0.25),
                        lineWidth: 1,
                    ),
            )
            .shadow(
                color: pipController.isActive ? Color.clear : GlassPalette.accentDeep.opacity(0.35),
                radius: 14,
                y: 8,
            )
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(!pipController.isSupported)
        .opacity(pipController.isSupported ? 1.0 : 0.5)
    }

    private var buttonBackground: AnyShapeStyle {
        if pipController.isActive {
            return AnyShapeStyle(.ultraThinMaterial)
        }
        return AnyShapeStyle(
            LinearGradient(
                colors: [GlassPalette.accent, GlassPalette.accentDeep],
                startPoint: .top,
                endPoint: .bottom,
            ),
        )
    }

    private var hintText: String {
        if !pipController.isSupported {
            return localization.t("pip_unsupported")
        }
        return localization.t(pipController.isActive ? "pip_hint_active" : "pip_hint_ready")
    }

    // MARK: PiP size control

    /// Collapsible Width + Height controls for the PiP render buffer. The
    /// floating card resizes in real time as the sliders move (the new sample
    /// buffer is enqueued live), including while it is already floating.
    /// Default collapsed to keep the sheet minimal.
    private var sizePanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) { showSizeControls.toggle() }
            } label: {
                HStack {
                    Text(localization.t("pip_size_title"))
                        .font(FontLoader.uiFont(size: 13, weight: .bold))
                        .foregroundStyle(GlassPalette.titleColor(isDark: isDark))
                    Spacer()
                    Text("\(Int(pipSize.width)) × \(Int(pipSize.height))")
                        .font(FontLoader.uiFont(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(GlassPalette.bodyColor(isDark: isDark))
                    Image(systemName: showSizeControls ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(GlassPalette.bodyColor(isDark: isDark))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showSizeControls {
                tuningSlider(
                    label: localization.t("pip_size_width"),
                    value: $pipSize.width,
                    range: Double(PiPTimerController.minPipWidth)...Double(PiPTimerController.maxPipWidth),
                    step: Double(PiPTimerController.pipSizeStep),
                    display: "\(Int(pipSize.width))",
                    markOverride: { hasSizeOverride = true },
                    commit: { onPipSizeChange(pipSize) },
                )
                tuningSlider(
                    label: localization.t("pip_size_height"),
                    value: $pipSize.height,
                    range: Double(PiPTimerController.minPipHeight)...Double(PiPTimerController.maxPipHeight),
                    step: Double(PiPTimerController.pipSizeStep),
                    display: "\(Int(pipSize.height))",
                    markOverride: { hasSizeOverride = true },
                    commit: { onPipSizeChange(pipSize) },
                )

                // Offset controls: only relevant while advanced mode is on (the
                // readouts only render then). The size slider drives the
                // reserved band thickness; the placement picker chooses where
                // the band sits (auto flips to the sides on a thin-wide card).
                if !offsetsMs.isEmpty {
                    tuningSlider(
                        label: localization.t("pip_offset_size"),
                        value: $offsetScale,
                        range: Double(PiPTimerController.minOffsetScale)...Double(PiPTimerController.maxOffsetScale),
                        step: Double(PiPTimerController.offsetScaleStep),
                        display: "\(Int((offsetScale * 100).rounded()))%",
                        commit: { onPipOffsetScaleChange(offsetScale) },
                    )
                    HStack(spacing: 10) {
                        Text(localization.t("pip_offset_placement"))
                            .font(FontLoader.uiFont(size: 12, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(width: 64, alignment: .leading)
                            .foregroundStyle(GlassPalette.titleColor(isDark: isDark))
                        Picker(localization.t("pip_offset_placement"), selection: $offsetLayout) {
                            ForEach(PiPOffsetLayout.allCases) { layout in
                                Text(localization.t(layout.titleKey)).tag(layout)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }
                }

                HStack(alignment: .firstTextBaseline) {
                    Text(localization.t("pip_size_apply_hint"))
                        .font(FontLoader.uiFont(size: 11))
                        .foregroundStyle(GlassPalette.bodyColor(isDark: isDark))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button(localization.t("pip_size_reset")) {
                        // Restore the full recommended PiP appearance: size,
                        // plus the offset size + layout (back to the original
                        // small bottom-corner readouts). Each assignment flips
                        // its live-reconfigure key so the card re-fits at once;
                        // clear the size override so we follow the preset again.
                        pipSize = recommendedPipSize
                        hasSizeOverride = false
                        onPipSizeChange(nil)
                        offsetScale = PiPTimerController.defaultOffsetScale
                        onPipOffsetScaleChange(PiPTimerController.defaultOffsetScale)
                        // OnChangePersist persists the layout change.
                        offsetLayout = .defaultValue
                    }
                    .font(FontLoader.uiFont(size: 12, weight: .semibold))
                    .foregroundStyle(GlassPalette.accent)
                    // Enabled whenever there is anything to reset: a size
                    // override / off-preset geometry, or a non-default offset
                    // size or layout.
                    .disabled(isAtRecommendedDefaults)
                }
            }
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    /// Whether the live size matches the per-device recommended preset. Both
    /// are step-snapped integers, so plain ``CGSize`` equality is exact here.
    private var isAtRecommended: Bool {
        pipSize == recommendedPipSize
    }

    /// Whether the whole PiP appearance is already at the recommended defaults
    /// (size + offset size + offset layout), so "Reset to recommended" has
    /// nothing to do. ``offsetScale`` is step-snapped, so the compare is exact.
    private var isAtRecommendedDefaults: Bool {
        !hasSizeOverride
            && isAtRecommended
            && offsetScale == PiPTimerController.defaultOffsetScale
            && offsetLayout == .defaultValue
    }

    /// One labelled tuning slider. The slider drives a live ``CGFloat`` binding
    /// (a card dimension or the offset size); changing it flips the matching
    /// ``ConfigureOnInputChange`` key so ``configure`` re-renders in real time.
    /// PERSISTENCE to the model is deferred to drag-end (``commit``) - persisting
    /// per frame would re-render the presenting setup screen dozens of times
    /// mid-drag. ``markOverride`` runs on every value change (not only on
    /// drag-end) because SwiftUI does not reliably fire ``onEditingChanged(false)``
    /// when a drag releases at a min/max boundary.
    private func tuningSlider(
        label: String,
        value: Binding<CGFloat>,
        range: ClosedRange<Double>,
        step: Double,
        display: String,
        markOverride: @escaping () -> Void = {},
        commit: @escaping () -> Void,
    ) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .font(FontLoader.uiFont(size: 12, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(width: 64, alignment: .leading)
                .foregroundStyle(GlassPalette.titleColor(isDark: isDark))
            Slider(
                value: Binding(
                    get: { Double(value.wrappedValue) },
                    set: { value.wrappedValue = CGFloat($0); markOverride() },
                ),
                in: range,
                step: step,
                onEditingChanged: { editing in
                    guard !editing else { return }
                    commit()
                },
            )
            .tint(GlassPalette.accent)
            Text(display)
                .font(FontLoader.uiFont(size: 12, weight: .semibold).monospacedDigit())
                .frame(width: 44, alignment: .trailing)
                .foregroundStyle(GlassPalette.bodyColor(isDark: isDark))
        }
    }

    private func configurePiPController() {
        // The controller owns its own user-selected PiP render timer —
        // SwiftUI ``.onChange(of: remote.nowUtcMs)`` is intentionally
        // NOT wired here because those events stop firing when the app
        // backgrounds or the sheet is no longer actively rendering,
        // which would freeze the floating PiP card. The closure
        // captures the *current* ``timeline`` value-type, so re-running
        // this on input changes recaptures the freshly-built timeline.
        let liveTimeline = timeline
        let remote = remote
        let capturedOffsets = offsetsMs
        let capturedShowMs = showMs
        pipController.configure(
            cardTextProvider: { liveTimeline.formatRemaining(nowUtcMs: remote.nowUtcMs, showCentiseconds: capturedShowMs) },
            offsetTextProvider: {
                capturedOffsets.map { offset in
                    liveTimeline.formatOffsetSeconds(nowUtcMs: remote.nowUtcMs, offsetMs: offset)
                }
            },
            offsetScale: offsetScale,
            offsetLayout: offsetLayout,
            frameRate: pipFrameRate,
            renderSize: pipSize,
        )
    }

    private var timerText: String {
        return timeline.formatRemaining(nowUtcMs: remote.nowUtcMs, showCentiseconds: showMs)
    }

    /// Live offset readouts, in the same order ``PiPCardLayout`` expects
    /// (index 0 → leading, 1 → trailing).
    private var offsetTexts: [String] {
        offsetsMs.map { timeline.formatOffsetSeconds(nowUtcMs: remote.nowUtcMs, offsetMs: $0) }
    }

    /// Offset-readout tint, matching ``PiPCardLayout.offsetReadoutColor``.
    private var offsetReadoutColor: Color {
        Color(
            red: PiPCardLayout.offsetReadoutColor.red,
            green: PiPCardLayout.offsetReadoutColor.green,
            blue: PiPCardLayout.offsetReadoutColor.blue,
        )
    }

    /// Render one ``PiPCardLayout.Element`` in the preview: the same font the
    /// floating card uses, scaled from card points to preview pixels, centred
    /// on the element's centre. ``fixedSize`` keeps the glyph at its natural
    /// size so the centre lines up with the Core Text optical-bounds centre.
    private func previewElement(_ element: PiPCardLayout.Element, color: Color, scale: CGFloat) -> some View {
        // ``Font`` has no public ``init(UIFont)``; bridge through ``CTFont``
        // (toll-free) which ``Font(_:)`` accepts. The UIFont already carries
        // ``tnum``; ``.monospacedDigit()`` re-asserts it for good measure.
        let scaled = element.font.withSize(element.font.pointSize * scale)
        return Text(element.text)
            .font(Font(scaled as CTFont))
            .monospacedDigit()
            .foregroundStyle(color)
            .lineLimit(1)
            .fixedSize()
            .position(x: element.center.x * scale, y: element.center.y * scale)
    }
}

/// Wraps three ``.onChange`` observers and picks the right syntax for
/// the runtime SDK. Pre-iOS-17 the single-parameter closure
/// ``.onChange(of:) { _ in ... }`` is the only form available; iOS 17+
/// soft-deprecates it in favour of ``.onChange(of:) { ... }`` (no-arg)
/// or ``.onChange(of:) { oldValue, newValue in ... }``. Branching here
/// keeps both deployment targets quiet.
private struct ConfigureOnInputChange: ViewModifier {
    let timeZoneId: String
    let battleTime: String
    let pipFrameRate: PiPFrameRate
    let offsetsKey: String
    let showMs: Bool
    let sizeKey: String
    let offsetScaleKey: Int
    let offsetLayoutKey: String
    let action: () -> Void

    func body(content: Content) -> some View {
        if #available(iOS 17, *) {
            content
                .onChange(of: timeZoneId) { action() }
                .onChange(of: battleTime) { action() }
                .onChange(of: pipFrameRate) { action() }
                .onChange(of: offsetsKey) { action() }
                .onChange(of: showMs) { action() }
                .onChange(of: sizeKey) { action() }
                .onChange(of: offsetScaleKey) { action() }
                .onChange(of: offsetLayoutKey) { action() }
        } else {
            content
                .onChange(of: timeZoneId) { _ in action() }
                .onChange(of: battleTime) { _ in action() }
                .onChange(of: pipFrameRate) { _ in action() }
                .onChange(of: offsetsKey) { _ in action() }
                .onChange(of: showMs) { _ in action() }
                .onChange(of: sizeKey) { _ in action() }
                .onChange(of: offsetScaleKey) { _ in action() }
                .onChange(of: offsetLayoutKey) { _ in action() }
        }
    }
}

/// Fires ``action`` with the new value whenever ``value`` changes, picking the
/// iOS-16 vs iOS-17 ``onChange`` syntax (mirrors ``ConfigureOnInputChange``).
/// Used to persist the discrete offset-layout picker immediately.
private struct OnChangePersist<Value: Equatable>: ViewModifier {
    let value: Value
    let action: (Value) -> Void

    func body(content: Content) -> some View {
        if #available(iOS 17, *) {
            content.onChange(of: value) { _, newValue in action(newValue) }
        } else {
            content.onChange(of: value) { newValue in action(newValue) }
        }
    }
}
