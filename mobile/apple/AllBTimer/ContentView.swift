import SwiftUI

/// Pinned format locale for the sync-status uncertainty readings.
/// Foundation's ``String(format:)`` is locale-sensitive — on a French
/// or German iOS region ``%.1f`` renders ``"12,3"`` with a comma,
/// which looks broken inside the otherwise-translated status text.
/// All four supported UI locales render the millisecond number with
/// a dot, so we pin a POSIX locale for the numeric portion only.
private let posixLocale = Locale(identifier: "en_US_POSIX")

/// Setup screen for Nanaho Timer on iOS / iPadOS.
///
/// Top-right header chrome (mirrors Windows + Android):
///  * Globe icon `Menu` -> live language switcher.
///  * Sun / moon `Menu` -> light / dark / system.
///
/// Visual language: frosted glass cards (`GlassStyles.swift`) over a
/// layered aurora background, content column capped at 640 pt so iPad
/// doesn't stretch fields edge-to-edge. All surfaces adapt to the
/// resolved color scheme.
struct ContentView: View {
    @StateObject private var model = TimerAppModel()
    /// Note: ``SharedRemoteClock`` is intentionally NOT observed at this
    /// scope. ``$nowUtcMs`` publishes at 100 Hz, and ``@ObservedObject``
    /// on the shared clock would invalidate the entire ``ContentView``
    /// body on every centisecond tick — the whole header, picker card,
    /// status row, and footer would re-evaluate even though only a
    /// handful of derived values actually change. ``TimerAppModel`` is
    /// also free of per-tick ``@Published`` mirrors of ``$nowUtcMs``
    /// for the same reason. Leaf views (``LiveSyncQualityChip``,
    /// ``LiveStatusRow``, ``LiveSyncedClockTile``) take their own
    /// observers so 100 Hz updates only invalidate the Text leaves
    /// that read the live clock state.
    @StateObject private var localization = LocalizationManager.shared
    @StateObject private var theme = ThemeManager.shared
    @Environment(\.colorScheme) private var colorScheme
    // Increase Contrast (accessibility): strengthens the muted body ink and
    // the hairline card dividers, which otherwise sit at 0.06-0.08 opacity.
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    #if os(iOS)
    @State private var showingFullscreen = false
    @State private var showingPiPCard = false
    #endif
    /// One-shot snapshot of the bundled-font-available bool, captured
    /// after ``FontLoader.registerBundledFonts()`` resolves in the
    /// ``.task`` below. Held as ``@State`` so the footer Text picks up
    /// the value when it flips from the default ``false`` to whatever
    /// the FontLoader returned, but does NOT cause 100 Hz invalidation
    /// the way observing ``SharedRemoteClock`` would.
    @State private var bundledFontReady: Bool = false
    /// Collapsed state of the manual-calibration section (collapsed by
    /// default; lives near the bottom of the screen).
    @State private var calibrationExpanded = false
    #if os(iOS)
    // Captured at button-tap time so the `.sheet` / `.fullScreenCover`
    // bodies never re-read `model.composedBattleTime` during every clock
    // tick — that would re-publish view-model state from inside a view
    // update and freeze the main thread.
    @State private var presentedBattleTime: String?
    /// Captured alongside ``presentedBattleTime`` so the floating PiP
    /// card or the fullscreen view sees a stable snapshot of advanced
    /// mode rather than a moving target the user can mid-edit while the
    /// sheet is up.
    @State private var presentedOffsets: [Int64] = []
    #endif

    private var isDark: Bool {
        switch theme.mode {
        case .light: return false
        case .dark: return true
        case .system: return colorScheme == .dark
        }
    }

    private var titleColor: Color { GlassPalette.titleColor(isDark: isDark) }
    private var bodyColor: Color {
        GlassPalette.bodyColor(
            isDark: isDark,
            increasedContrast: colorSchemeContrast == .increased,
        )
    }

    var body: some View {
        ZStack {
            AuroraBackground(isDark: isDark)

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    contextTiles
                    pickerCard
                    statusRow
                    actionButtons
                    calibrationCard
                    footer
                }
                .padding(20)
                // Cap the content column so iPad (and iPhone landscape)
                // reads as a centred sheet of controls instead of
                // edge-to-edge full-bleed fields.
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
        }
        .environmentObject(localization)
        .environmentObject(theme)
        .preferredColorScheme(theme.preferredColorScheme)
        .task {
            FontLoader.registerBundledFonts()
            // Capture the one-shot result so the footer can render
            // "Font: Inter (bundled)" vs "Font: system fallback"
            // without observing ``SharedRemoteClock`` at this scope.
            bundledFontReady = FontLoader.bundledFontAvailable
            await model.bootstrap()
        }
        #if os(macOS)
        // Stream setup edits to a live floating overlay in real time, the
        // macOS analogue of the Windows live overlay and the iOS PiP
        // reconfigure: battle time, show-ms, frame rate, and advanced-mode
        // offsets. Scale rides its own slider path (``updateScale``),
        // calibration is folded into ``SharedRemoteClock``, and timezone
        // changes are handled by the overlay's own observer, so none of those
        // are watched here. No-op while the overlay is hidden.
        .modifier(
            MacOverlayLiveRefresh(inputKey: macOverlayInputKey, action: refreshMacOverlay),
        )
        #endif
        #if os(iOS)
        .fullScreenCover(isPresented: $showingFullscreen) {
            if let battleTime = presentedBattleTime {
                FullscreenTimerView(
                    battleTime: battleTime,
                    timeZoneId: model.timeZoneId,
                    offsetsMs: presentedOffsets,
                    showMs: model.showMs,
                    onDismiss: { showingFullscreen = false },
                )
            }
        }
        .sheet(isPresented: $showingPiPCard) {
            if let battleTime = presentedBattleTime {
                let recommendedPipSize = PiPTimerController.defaultPipSize()
                PiPTimerSheet(
                    battleTime: battleTime,
                    timeZoneId: model.timeZoneId,
                    pipFrameRate: model.pipFrameRate,
                    offsetsMs: presentedOffsets,
                    showMs: model.showMs,
                    // The sheet derives its initial size + override flag from
                    // these two; ``pipSizeOverride`` is already sanitised in
                    // the model and the preset is step-aligned.
                    pipSizeOverride: model.pipSizeOverride,
                    recommendedPipSize: recommendedPipSize,
                    pipOffsetScale: model.pipOffsetScale,
                    pipOffsetLayout: model.pipOffsetLayout,
                    // nil => reset to the per-device recommended size.
                    onPipSizeChange: { newSize in
                        if let newSize {
                            model.setPipSize(newSize)
                        } else {
                            model.resetPipSize()
                        }
                    },
                    onPipOffsetScaleChange: { model.setPipOffsetScale($0) },
                    onPipOffsetLayoutChange: { model.setPipOffsetLayout($0) },
                    onDismiss: { showingPiPCard = false },
                )
            }
        }
        #endif
    }

    // MARK: Header

    /// "v1.2.1" from the bundle's `CFBundleShortVersionString`
    /// (`MARKETING_VERSION` in project.yml) - single-sourced from the build,
    /// never a hand-written literal.
    private static let appVersionLabel: String = {
        let version = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString",
        ) as? String
        return version.map { "v\($0)" } ?? ""
    }()

    private var header: some View {
        HStack(alignment: .center, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(localization.locale.appName)
                    .font(FontLoader.uiFont(size: 30, weight: .bold))
                    .foregroundStyle(
                        LinearGradient(
                            colors: [titleColor, titleColor.opacity(0.75)],
                            startPoint: .top,
                            endPoint: .bottom,
                        ),
                    )
                if !Self.appVersionLabel.isEmpty {
                    Text(Self.appVersionLabel)
                        .font(FontLoader.uiFont(size: 12, weight: .semibold))
                        .foregroundStyle(bodyColor.opacity(0.8))
                }
            }
            Spacer(minLength: 8)
            // Grouped so the two adjacent glass circles share one sampling
            // region (glass can't sample glass) and fuse cleanly on iOS 26.
            AdaptiveGlassGroup(spacing: 6, isDark: isDark) {
                HStack(spacing: 8) {
                    ThemeMenuButton(isDark: isDark)
                    LanguageMenuButton(isDark: isDark)
                }
            }
        }
    }

    // MARK: Context tiles

    private var contextTiles: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                Text(localization.t(subtitleKey))
                    .font(FontLoader.uiFont(size: 12))
                    .foregroundStyle(bodyColor)
                Spacer(minLength: 12)
                // Leaf view that owns its own ``@ObservedObject`` so
                // sync-state changes only invalidate the chip itself.
                LiveSyncQualityChip(isDark: isDark)
            }
            InfoTile(
                title: localization.t("current_timezone"),
                value: model.timezoneLabel,
                isDark: isDark,
            )
            // Leaf view that owns its own ``$nowUtcMs`` observer. The
            // per-centisecond invalidation is contained here instead of
            // propagating through the entire setup screen body.
            LiveSyncedClockTile(
                title: localization.t("synced_local_time"),
                timeZoneId: model.timeZoneId,
                isDark: isDark,
            )
        }
    }

    // MARK: Setup card

    private var pickerCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionLabel("battle_start")

            HStack(spacing: 10) {
                PickerField(label: localization.t("picker_hour"), selection: $model.hour, options: SessionTimeline.hourOptions(), isDark: isDark)
                PickerField(label: localization.t("picker_minute"), selection: $model.minute, options: SessionTimeline.minuteOptions(), isDark: isDark)
                PickerField(label: localization.t("picker_meridiem"), selection: $model.meridiem, options: SessionTimeline.meridiemOptions, isDark: isDark)
            }

            cardDivider

            // Display group: everything that shapes the live timer surface
            // (overlay size on macOS, frame rate, show-ms) sits under one
            // label, mirroring the Windows and Android display groups. The
            // sync region — a network concern — gets its own group below
            // instead of sharing a row with a display control.
            sectionLabel("display_section_title")

            #if os(macOS)
            // Overlay-size slider (macOS only): rescales the floating
            // overlay 50–300 %, the desktop analogue of the Windows overlay
            // menu's live-resize slider and the Android scale bus. iOS sizes
            // its PiP card via explicit Width/Height in the PiP sheet instead.
            OverlaySizeSection(model: model, isDark: isDark, titleColor: titleColor, bodyColor: bodyColor)
            #endif

            PiPFrameRateField(
                label: localization.t(frameRateLabelKey),
                selection: $model.pipFrameRate,
                isDark: isDark,
            )

            // "Show ms" toggle. Off → the PiP card + fullscreen timer drop
            // the centisecond field to MM:SS (the fixed PiP buffer keeps
            // its size and the shorter line recentres automatically).
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center) {
                    Text(localization.t("show_ms_label"))
                        .font(FontLoader.uiFont(size: 14, weight: .bold))
                        .foregroundStyle(titleColor)
                    Spacer(minLength: 8)
                    Toggle(
                        "",
                        isOn: Binding(
                            get: { model.showMs },
                            set: { model.setShowMs($0) },
                        ),
                    )
                    .labelsHidden()
                    .tint(GlassPalette.accent)
                }
                Text(localization.t("show_ms_hint"))
                    .font(FontLoader.uiFont(size: 11))
                    .foregroundStyle(bodyColor)
            }

            cardDivider

            SyncRegionField(
                label: localization.t("region_label"),
                model: model,
                isDark: isDark,
            )
            Text(localization.t("region_hint"))
                .font(FontLoader.uiFont(size: 11))
                .foregroundStyle(bodyColor)

            cardDivider

            AdvancedModeSection(
                enabled: $model.advancedModeEnabled,
                offsetOneText: $model.offsetOneText,
                offsetTwoText: $model.offsetTwoText,
                invalid: $model.offsetsInvalid,
                isDark: isDark,
                titleColor: titleColor,
                bodyColor: bodyColor,
                battleTime: model.composedBattleTime,
                timeZoneId: model.timeZoneId,
            )

            if model.invalidInputMessage != nil {
                // Rendered from the shared catalogue (the model's message is
                // a non-localized sentinel; the four-locale contract lives in
                // the .strings files).
                Text(localization.t("invalid_battle_time"))
                    .font(FontLoader.uiFont(size: 12))
                    .foregroundStyle(.red)
            }
        }
        .padding(16)
        .glassCard(isDark: isDark)
    }

    private func sectionLabel(_ key: String) -> some View {
        Text(localization.t(key))
            .font(FontLoader.uiFont(size: 15, weight: .bold))
            .foregroundStyle(titleColor)
    }

    private var cardDivider: some View {
        Rectangle()
            .fill(
                GlassPalette.divider(
                    isDark: isDark,
                    increasedContrast: colorSchemeContrast == .increased,
                ),
            )
            .frame(height: 1)
    }

    // MARK: Status + re-sync

    private var statusRow: some View {
        // ``LiveStatusRow`` owns its own ``@ObservedObject`` on
        // ``SharedRemoteClock``. Lifting this back into ``ContentView``
        // would re-introduce 100 Hz invalidations of the entire body.
        LiveStatusRow(isDark: isDark)
    }

    // MARK: Actions

    private var actionButtons: some View {
        VStack(spacing: 10) {
            #if os(iOS)
            PrimaryButton(title: localization.t("start_pip")) {
                guard let battleTime = model.commit() else { return }
                presentedBattleTime = battleTime
                presentedOffsets = model.effectiveOffsets
                showingPiPCard = true
            }
            SecondaryButton(title: localization.t("open_fullscreen"), isDark: isDark) {
                guard let battleTime = model.commit() else { return }
                presentedBattleTime = battleTime
                presentedOffsets = model.effectiveOffsets
                showingFullscreen = true
            }
            #else
            // macOS replaces the iOS PiP card with a clean always-on-top
            // floating overlay window (the Windows model). "Start overlay"
            // shows / refreshes it with the committed battle time + the
            // current display settings; "Stop overlay" hides it.
            // Calibration is folded into ``SharedRemoteClock.nowUtcMs``
            // centrally, so the overlay only needs battle time, zone,
            // offsets, show-ms, and the frame-rate cap.
            PrimaryButton(title: localization.t("start_overlay")) {
                guard let battleTime = model.commit() else { return }
                MacOverlayController.shared.show(
                    battleTime: battleTime,
                    timeZoneId: model.timeZoneId,
                    offsetsMs: model.effectiveOffsets,
                    showMs: model.showMs,
                    frameRate: model.pipFrameRate,
                    scalePercent: model.overlayScalePercent,
                )
            }
            .accessibilityIdentifier("overlay_start_button")
            // ⌘↩ starts the overlay — the default-action shortcut Mac users
            // expect on the screen's primary button.
            .keyboardShortcut(.defaultAction)
            SecondaryButton(title: localization.t("stop_overlay"), isDark: isDark) {
                MacOverlayController.shared.hide()
            }
            .accessibilityIdentifier("overlay_stop_button")
            // ⌘. is the conventional macOS "stop the running thing" chord.
            .keyboardShortcut(".", modifiers: .command)
            #endif
        }
    }

    #if os(macOS)
    /// Composite key over every setup input the floating overlay renders.
    /// SwiftUI re-evaluates this on each body pass; ``MacOverlayLiveRefresh``
    /// fires ``refreshMacOverlay`` whenever the joined value changes.
    private var macOverlayInputKey: String {
        [
            model.hour, model.minute, model.meridiem,
            String(model.showMs),
            String(model.pipFrameRate.rawValue),
            String(model.advancedModeEnabled),
            model.offsetOneText, model.offsetTwoText,
        ].joined(separator: "|")
    }

    /// Re-apply the current setup settings to a live floating overlay (no-op
    /// when hidden). Skips while the battle-time picker is in an invalid
    /// mid-state so the overlay keeps its last good timeline.
    private func refreshMacOverlay() {
        guard let battleTime = model.composedBattleTime else { return }
        MacOverlayController.shared.refresh(
            battleTime: battleTime,
            timeZoneId: model.timeZoneId,
            offsetsMs: model.effectiveOffsets,
            showMs: model.showMs,
            frameRate: model.pipFrameRate,
            scalePercent: model.overlayScalePercent,
        )
    }
    #endif

    // Platform-divergent copy: the iOS strings name PiP / the fullscreen
    // second-iPad surface, neither of which exists on macOS, so the Mac
    // build swaps in overlay-flavoured wording. Everything else in the
    // setup screen is shared verbatim.
    private var subtitleKey: String {
        #if os(macOS)
        return "mac_subtitle"
        #else
        return "subtitle"
        #endif
    }

    private var footerHintKey: String {
        #if os(macOS)
        return "mac_footer_hint"
        #else
        return "footer_hint"
        #endif
    }

    private var frameRateLabelKey: String {
        #if os(macOS)
        return "overlay_frame_rate"
        #else
        return "pip_frame_rate"
        #endif
    }

    // MARK: Footer

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(bundledFontReady ? localization.t("font_bundled") : localization.t("font_fallback"))
                .font(FontLoader.uiFont(size: 11))
                .foregroundStyle(bodyColor)
            Text(localization.t(footerHintKey))
                .font(FontLoader.uiFont(size: 11))
                .foregroundStyle(bodyColor)
                .lineLimit(3)
        }
    }

    // MARK: Manual calibration
    //
    // Collapsed by default, lives at the bottom. A signed ms nudge to the
    // *displayed* time; dragging applies in real time (and persists) via
    // ``model.setCalibration``. Default 0 with a one-line "no need to
    // change" note. Mirrors the Windows / Android collapsible section.

    private var calibrationCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { calibrationExpanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    sectionLabel("calibration_label")
                    Spacer(minLength: 8)
                    Text(calibrationValueText)
                        .font(FontLoader.timerFont(size: 14))
                        .foregroundStyle(titleColor)
                    Image(systemName: calibrationExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(bodyColor)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if calibrationExpanded {
                HStack(spacing: 12) {
                    Slider(
                        value: Binding(
                            get: { Double(model.calibrationMs) },
                            set: { model.setCalibration(Int64($0.rounded())) },
                        ),
                        in: Double(-SessionTimeline.calibrationMsLimit)...Double(SessionTimeline.calibrationMsLimit),
                        step: Double(SessionTimeline.calibrationStepMs),
                    )
                    Button(localization.t("calibration_reset")) {
                        model.setCalibration(0)
                    }
                    .font(FontLoader.uiFont(size: 12))
                    .disabled(model.calibrationMs == 0)
                }
                Text(localization.t("calibration_hint"))
                    .font(FontLoader.uiFont(size: 11))
                    .foregroundStyle(bodyColor)
                Text(localization.t("calibration_sync_hint"))
                    .font(FontLoader.uiFont(size: 11))
                    .foregroundStyle(bodyColor)
            }
        }
        .padding(16)
        .glassCard(isDark: isDark)
    }

    private var calibrationValueText: String {
        let ms = model.calibrationMs
        let sign = ms > 0 ? "+" : ""
        return "\(sign)\(ms) \(localization.t("calibration_unit"))"
    }
}

// MARK: - Live (sync-observing) leaf views
//
// These views own their own ``@ObservedObject`` reference to
// ``SharedRemoteClock``. They invalidate at 100 Hz (because
// ``$nowUtcMs`` ticks that fast), but because they're leaves the
// invalidation no longer propagates to the parent ``ContentView`` body.

private struct LiveSyncQualityChip: View {
    @ObservedObject private var remote = SharedRemoteClock.shared
    @EnvironmentObject var localization: LocalizationManager
    let isDark: Bool

    var body: some View {
        SyncQualityChip(status: remote.status, isDark: isDark)
            .environmentObject(localization)
    }
}

/// Live "Synced local time" tile. Owns its own ``$nowUtcMs`` observer so
/// the 100 Hz tick storm invalidates only this tile's ``Text`` leaf
/// instead of the full setup screen body.
///
/// The cached ``DateFormatter`` lives on a tiny ``@StateObject`` holder
/// (a reference type) keyed on the supplied ``timeZoneId``. ``@State``
/// would not fit because mutating ``@State`` inside the ``body``-derived
/// computed property would trigger "Modifying state during view update".
/// The cache MUST NOT use ``lazy``: a lazy formatter captures the
/// *initial* tz id and never rebuilds even if the identifier later
/// changes.
@MainActor
private final class ClockFormatterCache: ObservableObject {
    private var cachedTzId: String?
    private var cachedFormatter: DateFormatter?

    func formatter(for timeZoneId: String) -> DateFormatter {
        if let cached = cachedFormatter, cachedTzId == timeZoneId {
            return cached
        }
        let formatter = DateFormatter()
        formatter.timeZone = TimeZone(identifier: timeZoneId) ?? .current
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        cachedFormatter = formatter
        cachedTzId = timeZoneId
        return formatter
    }
}

private struct LiveSyncedClockTile: View {
    @ObservedObject private var remote = SharedRemoteClock.shared
    @StateObject private var formatterCache = ClockFormatterCache()
    let title: String
    let timeZoneId: String
    let isDark: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(FontLoader.uiFont(size: 11, weight: .bold))
                .foregroundStyle(.secondary)
            Text(formattedClock)
                .font(FontLoader.timerFont(size: 17))
                .foregroundStyle(GlassPalette.titleColor(isDark: isDark))
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: 16, isDark: isDark)
    }

    private var formattedClock: String {
        let nowUtcMs = remote.nowUtcMs
        let formatter = formatterCache.formatter(for: timeZoneId)
        let date = Date(timeIntervalSince1970: TimeInterval(nowUtcMs) / 1000)
        let centiseconds = (nowUtcMs % 1000) / 10
        return String(format: "%@.%02lld", formatter.string(from: date), centiseconds)
    }
}

private struct LiveStatusRow: View {
    @ObservedObject private var remote = SharedRemoteClock.shared
    @EnvironmentObject var localization: LocalizationManager
    let isDark: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(statusMessage)
                .font(FontLoader.uiFont(size: 12))
                .foregroundStyle(GlassPalette.bodyColor(isDark: isDark))
                .lineLimit(3)
            Spacer(minLength: 8)
            Button(action: { remote.requestImmediateResync() }) {
                HStack(spacing: 6) {
                    if remote.isResyncing {
                        ProgressView()
                            .scaleEffect(0.7)
                    }
                    Text(localization.t(remote.isResyncing ? "resync_running" : "resync"))
                        .font(FontLoader.uiFont(size: 12, weight: .semibold))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .contentShape(Capsule())
                // `interactive: false` (default) + `contentShape` — see
                // SecondaryButton note for why both are required on iOS 26.
                .adaptiveGlassCapsule(isDark: isDark)
                .foregroundStyle(isDark ? Color(red: 0.69, green: 0.80, blue: 1.0) : GlassPalette.accentDeep)
            }
            .buttonStyle(PressableButtonStyle())
            // Spam guard, UI half: ``requestImmediateResync`` already
            // serializes itself, but disabling here gives immediate
            // visual feedback that the round is in flight.
            .disabled(remote.isResyncing)
        }
    }

    private var statusMessage: String {
        let status = remote.status
        if status.state == "UNSYNCED" {
            return localization.t("status_searching_body")
        }
        if status.state == "HOLDOVER" {
            return localization.t("status_holdover_body")
        }
        // Cross-platform contract: the setup screen treats sync wording
        // as "locked" only when uncertainty fits inside one centisecond
        // tick (≤ 10 ms). Matches the Python launcher and the Android
        // Compose StatusBlock. ``%.1f`` is locale-sensitive in
        // Foundation — pin to ``en_US_POSIX`` so the numeric portion
        // always uses a dot.
        if status.uncertaintyMs <= 10.0 {
            return String(format: localization.t("status_locked_body"), locale: posixLocale, status.uncertaintyMs)
        }
        if status.uncertaintyMs <= 25.0 {
            return String(format: localization.t("status_syncing_body"), locale: posixLocale, status.uncertaintyMs)
        }
        return String(format: localization.t("status_degraded_body"), locale: posixLocale, status.uncertaintyMs)
    }
}

// MARK: - Header chrome buttons

private struct HeaderIconLabel: View {
    let systemName: String
    let isDark: Bool

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 15, weight: .semibold))
            .frame(width: 34, height: 34)
            .adaptiveGlass(in: Circle(), isDark: isDark, interactive: true)
            // The glass circle stays 34 pt visually, but the tappable area
            // meets the 44 pt HIG minimum.
            .frame(width: 44, height: 44)
            .contentShape(Circle())
    }
}

private struct LanguageMenuButton: View {
    @EnvironmentObject var localization: LocalizationManager
    let isDark: Bool

    var body: some View {
        Menu {
            ForEach(AppLocale.allCases) { option in
                Button {
                    localization.setLocale(option)
                } label: {
                    HStack {
                        Text(option.displayName)
                        if option == localization.locale {
                            Spacer(minLength: 6)
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            HeaderIconLabel(systemName: "globe", isDark: isDark)
        }
        .plainMenuChrome(fixedSize: true)
        .accessibilityLabel(localization.t("language_tooltip"))
    }
}

private struct ThemeMenuButton: View {
    @EnvironmentObject var localization: LocalizationManager
    @EnvironmentObject var theme: ThemeManager
    let isDark: Bool

    var body: some View {
        Menu {
            Button {
                theme.setMode(.light)
            } label: {
                themeOptionLabel(.light)
            }
            Button {
                theme.setMode(.dark)
            } label: {
                themeOptionLabel(.dark)
            }
            Button {
                theme.setMode(.system)
            } label: {
                themeOptionLabel(.system)
            }
        } label: {
            HeaderIconLabel(systemName: theme.iconName, isDark: isDark)
        }
        .plainMenuChrome(fixedSize: true)
        .accessibilityLabel(localization.t("theme_tooltip"))
    }

    @ViewBuilder
    private func themeOptionLabel(_ mode: ThemeManager.Mode) -> some View {
        let key = "theme_\(mode.rawValue)"
        HStack {
            Text(localization.t(key))
            if theme.mode == mode {
                Spacer(minLength: 6)
                Image(systemName: "checkmark")
            }
        }
    }
}

private struct AdvancedModeSection: View {
    @EnvironmentObject var localization: LocalizationManager
    @Binding var enabled: Bool
    @Binding var offsetOneText: String
    @Binding var offsetTwoText: String
    @Binding var invalid: Bool
    let isDark: Bool
    let titleColor: Color
    let bodyColor: Color
    let battleTime: String?
    let timeZoneId: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center) {
                Text(localization.t("advanced_mode"))
                    .font(FontLoader.uiFont(size: 14, weight: .bold))
                    .foregroundStyle(titleColor)
                Spacer(minLength: 8)
                Toggle("", isOn: $enabled)
                    .labelsHidden()
                    .tint(GlassPalette.accent)
                    .onChange(of: enabled) { _ in invalid = false }
            }
            Text(localization.t("advanced_mode_hint"))
                .font(FontLoader.uiFont(size: 11))
                .foregroundStyle(bodyColor)

            if enabled {
                HStack(spacing: 10) {
                    OffsetField(
                        label: localization.t("offset_one_label"),
                        placeholder: localization.t("offset_placeholder"),
                        text: $offsetOneText,
                        invalid: $invalid,
                        isDark: isDark,
                        titleColor: titleColor,
                        battleTime: battleTime,
                        timeZoneId: timeZoneId,
                    )
                    OffsetField(
                        label: localization.t("offset_two_label"),
                        placeholder: localization.t("offset_placeholder"),
                        text: $offsetTwoText,
                        invalid: $invalid,
                        isDark: isDark,
                        titleColor: titleColor,
                        battleTime: battleTime,
                        timeZoneId: timeZoneId,
                    )
                }
                if invalid {
                    Text(localization.t("offset_invalid"))
                        .font(FontLoader.uiFont(size: 11))
                        .foregroundStyle(.red)
                }
            }
        }
    }
}

private struct OffsetField: View {
    let label: String
    let placeholder: String
    @Binding var text: String
    @Binding var invalid: Bool
    let isDark: Bool
    let titleColor: Color
    let battleTime: String?
    let timeZoneId: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(label)
                    .font(FontLoader.uiFont(size: 11, weight: .bold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                if let battleTime {
                    OffsetPreviewText(
                        offsetText: text,
                        battleTime: battleTime,
                        timeZoneId: timeZoneId,
                    )
                }
            }
            TextField(placeholder, text: $text)
                // Numeric keypad with sign so users can type negative
                // values directly. ``.numberPad`` would also work but
                // hides the minus key on iPhone, defeating "any
                // reasonable offset" support. macOS has a hardware
                // keyboard, so the modifier (UIKit-only) is dropped there.
                #if os(iOS)
                .keyboardType(.numbersAndPunctuation)
                #endif
                .font(FontLoader.timerFont(size: 16))
                .foregroundStyle(titleColor)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(
                    GlassPalette.fieldFill(isDark: isDark),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous),
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(
                            invalid
                                ? Color.red.opacity(0.6)
                                : GlassPalette.fieldStroke(isDark: isDark),
                            lineWidth: 1,
                        ),
                )
                .onChange(of: text) { _ in invalid = false }
        }
        .frame(maxWidth: .infinity)
    }
}

/// Live offset readout preview for the setup screen. Shows the
/// two-digit "SS" string that the PiP/fullscreen will display for this
/// offset, updating in real time. Mirrors the Windows
/// ``OffsetFieldPreview`` (``ui/src/app/SetupWindow.tsx``) but without
/// the "Preview" label — on mobile the number alone sits next to the
/// field label to save horizontal space.
///
/// Leaf view: observes ``SharedRemoteClock`` here so the 100 Hz
/// ``@Published nowUtcMs`` only invalidates this ``Text``, not the
/// entire ContentView. Same pattern as ``LiveSyncedClockTile`` /
/// ``LiveStatusRow``.
private struct OffsetPreviewText: View {
    let offsetText: String
    let battleTime: String
    let timeZoneId: String

    @ObservedObject private var remote = SharedRemoteClock.shared

    private var previewText: String? {
        guard let offsetMs = Int64(offsetText.trimmingCharacters(in: .whitespaces)) else {
            return nil
        }
        let timeline = SessionTimeline(battleTime: battleTime, timeZoneId: timeZoneId)
        return timeline.formatOffsetSeconds(nowUtcMs: remote.nowUtcMs, offsetMs: offsetMs)
    }

    var body: some View {
        if let text = previewText {
            Text(text)
                .font(FontLoader.timerFont(size: 13))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }
}

/// Strips the native macOS pop-up-button chrome from a `Menu` so only our
/// own label surface shows.
///
/// On macOS a SwiftUI `Menu` defaults to the bordered `NSPopUpButton`
/// look - its own rounded border plus a tinted disclosure box - which
/// double-draws on top of our custom `FieldValueLabel` glass chrome (we
/// already paint the fill, stroke, and a `chevron.up.chevron.down`) and
/// stretches the header icon `Menu`s into wide pills instead of hugging
/// the 34 pt glass circle. `.borderlessButton` drops the native border and
/// `.menuIndicator(.hidden)` removes the duplicate arrow, leaving just our
/// label. `fixedSize` makes the header icon buttons hug their circle; the
/// field selectors instead pin `maxWidth: .infinity` because
/// `.borderlessButton` otherwise collapses the menu to its label's content
/// width (the native bordered style filled the column for free), which
/// would leave the hour / minute / meridiem fields ragged instead of an
/// even row.
///
/// No-op on iOS, where `Menu` already renders the bare label - keep the
/// iOS path byte-identical (apple-platform invariant).
extension View {
    @ViewBuilder
    func plainMenuChrome(fixedSize: Bool = false) -> some View {
        #if os(macOS)
        if fixedSize {
            self.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        } else {
            self.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(maxWidth: .infinity)
        }
        #else
        self
        #endif
    }
}

/// Shared chrome for the menu-backed selector fields (battle time,
/// PiP frame rate, sync region) so every dropdown reads as the same
/// control family.
private struct FieldChrome<Content: View>: View {
    let label: String
    let isDark: Bool
    let content: Content

    init(label: String, isDark: Bool, @ViewBuilder content: () -> Content) {
        self.label = label
        self.isDark = isDark
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(FontLoader.uiFont(size: 11, weight: .bold))
                .foregroundStyle(.secondary)
            content
        }
        .frame(maxWidth: .infinity)
    }
}

private struct FieldValueLabel: View {
    let text: String
    let isDark: Bool
    var mono: Bool = true
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        HStack {
            Text(text)
                .font(mono ? FontLoader.timerFont(size: 16) : FontLoader.uiFont(size: 14, weight: .semibold))
                .foregroundStyle(GlassPalette.titleColor(isDark: isDark))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Spacer(minLength: 6)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        // 16 pt text + 2×10 pt padding lands around 40 pt; hold the
        // 44 pt HIG minimum for the tappable field row.
        .frame(minHeight: 44)
        .background(
            GlassPalette.fieldFill(isDark: isDark),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous),
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(
                    GlassPalette.fieldStroke(
                        isDark: isDark,
                        increasedContrast: colorSchemeContrast == .increased,
                    ),
                    lineWidth: 1,
                ),
        )
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct PiPFrameRateField: View {
    let label: String
    @Binding var selection: PiPFrameRate
    let isDark: Bool

    var body: some View {
        FieldChrome(label: label, isDark: isDark) {
            Menu {
                ForEach(PiPFrameRate.allCases) { option in
                    Button(option.label) { selection = option }
                }
            } label: {
                FieldValueLabel(text: selection.label, isDark: isDark)
            }
            .plainMenuChrome()
        }
    }
}

/// Manual NTP sync-region override picker. Mirrors the Windows setup
/// screen's Region control: ``Auto`` shows what timezone detection
/// chose (e.g. "Auto (Hong Kong)"); any other choice forces the pool
/// and fires an immediate re-sync via ``TimerAppModel.setSyncRegion``.
private struct SyncRegionField: View {
    @EnvironmentObject var localization: LocalizationManager
    let label: String
    @ObservedObject var model: TimerAppModel
    let isDark: Bool

    var body: some View {
        FieldChrome(label: label, isDark: isDark) {
            Menu {
                ForEach(SyncRegion.allCases) { option in
                    Button {
                        model.setSyncRegion(option)
                    } label: {
                        HStack {
                            Text(displayName(option))
                            if option == model.syncRegion {
                                Spacer(minLength: 6)
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                FieldValueLabel(text: displayName(model.syncRegion), isDark: isDark, mono: false)
            }
            .plainMenuChrome()
        }
    }

    private func displayName(_ region: SyncRegion) -> String {
        if region == .detect,
           let detected = SyncRegion.detectedRegion(forTzId: model.timeZoneId) {
            return String(
                format: localization.t("region_auto_detected"),
                localization.t(detected.localizationKey),
            )
        }
        return localization.t(region.localizationKey)
    }
}

#if os(macOS)
/// macOS overlay-size control: a 50–300 % slider that rescales the floating
/// overlay in real time, the desktop analogue of the Windows overlay menu's
/// live-resize slider and the Android ``OverlayScaleBus``.
///
/// ``TimerAppModel.overlayScalePercent`` is the single live source of truth,
/// exactly like the sibling calibration slider: every step writes the model
/// (which persists to UserDefaults) AND pushes the live overlay resize via
/// ``MacOverlayController.updateScale``. There is no deferred-persist local
/// state, so a drag released at the 50 % / 300 % boundary - where SwiftUI may
/// skip ``onEditingChanged(false)`` - can never leave the committed value
/// stale, which would otherwise let a later ``show(scalePercent:)`` snap a
/// live-resized overlay back to the old scale.
private struct OverlaySizeSection: View {
    @EnvironmentObject var localization: LocalizationManager
    @ObservedObject var model: TimerAppModel
    let isDark: Bool
    let titleColor: Color
    let bodyColor: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                Text(localization.t("overlay_size_label"))
                    .font(FontLoader.uiFont(size: 14, weight: .bold))
                    .foregroundStyle(titleColor)
                Spacer(minLength: 8)
                Text("\(model.overlayScalePercent)%")
                    .font(FontLoader.timerFont(size: 14))
                    .foregroundStyle(titleColor)
                Button(localization.t("overlay_size_reset")) {
                    applyScale(TimerAppModel.overlayScaleDefault)
                }
                .font(FontLoader.uiFont(size: 12))
                .disabled(model.overlayScalePercent == TimerAppModel.overlayScaleDefault)
            }
            Slider(
                value: Binding(
                    get: { Double(model.overlayScalePercent) },
                    // Per-step model write mirrors the calibration slider and
                    // is intentional: re-rendering this static column is cheap,
                    // and deferring the persist would let show(scalePercent:)
                    // desync from a boundary-released drag.
                    set: { applyScale(Int($0.rounded())) },
                ),
                in: Double(TimerAppModel.overlayScaleMin)...Double(TimerAppModel.overlayScaleMax),
                step: Double(TimerAppModel.overlayScaleStep),
            )
            .tint(GlassPalette.accent)
            Text(localization.t("overlay_size_hint"))
                .font(FontLoader.uiFont(size: 11))
                .foregroundStyle(bodyColor)
        }
    }

    /// Commit the scale to the model (persists to UserDefaults) and live-resize
    /// a running overlay; the resize is a no-op while the overlay is hidden.
    private func applyScale(_ percent: Int) {
        model.setOverlayScale(percent)
        MacOverlayController.shared.updateScale(percent)
    }
}
#endif

// MARK: - Re-usable subviews

private struct SyncQualityChip: View {
    @EnvironmentObject var localization: LocalizationManager
    let status: SyncStatus
    let isDark: Bool

    var body: some View {
        Text(label)
            .font(FontLoader.uiFont(size: 11, weight: .bold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(background, in: Capsule())
            .overlay(Capsule().strokeBorder(foreground.opacity(0.25), lineWidth: 1))
    }

    private var label: String {
        // Pinned to ``en_US_POSIX`` so the centisecond reading always
        // uses a dot — see ``statusBody`` in ContentView for context.
        switch status.state {
        case "UNSYNCED": return localization.t("chip_searching")
        case "HOLDOVER": return localization.t("chip_holdover")
        case "GREEN":    return String(format: localization.t("chip_locked"), locale: posixLocale, status.uncertaintyMs)
        case "YELLOW":   return String(format: localization.t("chip_syncing"), locale: posixLocale, status.uncertaintyMs)
        default:         return String(format: localization.t("chip_degraded"), locale: posixLocale, status.uncertaintyMs)
        }
    }

    private var foreground: Color {
        if isDark {
            switch status.state {
            case "GREEN":    return Color(red: 0.72, green: 0.92, blue: 0.79)
            case "YELLOW":   return Color(red: 0.96, green: 0.86, blue: 0.63)
            case "HOLDOVER": return Color(red: 0.96, green: 0.86, blue: 0.63)
            case "UNSYNCED": return Color(red: 0.76, green: 0.80, blue: 0.88)
            default:         return Color(red: 0.94, green: 0.71, blue: 0.71)
            }
        }
        switch status.state {
        case "GREEN":    return Color(red: 0.09, green: 0.38, blue: 0.23)
        case "YELLOW":   return Color(red: 0.50, green: 0.35, blue: 0.10)
        case "HOLDOVER": return Color(red: 0.50, green: 0.35, blue: 0.10)
        case "UNSYNCED": return Color(red: 0.29, green: 0.34, blue: 0.44)
        default:         return Color(red: 0.54, green: 0.12, blue: 0.12)
        }
    }

    private var background: Color {
        if isDark {
            switch status.state {
            case "GREEN":    return Color(red: 0.12, green: 0.29, blue: 0.20)
            case "YELLOW":   return Color(red: 0.29, green: 0.23, blue: 0.08)
            case "HOLDOVER": return Color(red: 0.29, green: 0.23, blue: 0.08)
            case "UNSYNCED": return Color(red: 0.18, green: 0.20, blue: 0.28)
            default:         return Color(red: 0.29, green: 0.12, blue: 0.12)
            }
        }
        switch status.state {
        case "GREEN":    return Color(red: 0.87, green: 0.96, blue: 0.91)
        case "YELLOW":   return Color(red: 1.00, green: 0.95, blue: 0.84)
        case "HOLDOVER": return Color(red: 1.00, green: 0.95, blue: 0.84)
        case "UNSYNCED": return Color(red: 0.92, green: 0.93, blue: 0.96)
        default:         return Color(red: 0.99, green: 0.89, blue: 0.89)
        }
    }
}

private struct InfoTile: View {
    let title: String
    let value: String
    var mono: Bool = false
    let isDark: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(FontLoader.uiFont(size: 11, weight: .bold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(mono ? FontLoader.timerFont(size: 14) : FontLoader.uiFont(size: 14))
                .foregroundStyle(GlassPalette.titleColor(isDark: isDark))
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: 16, isDark: isDark)
    }
}

private struct PickerField: View {
    let label: String
    @Binding var selection: String
    let options: [String]
    let isDark: Bool

    var body: some View {
        FieldChrome(label: label, isDark: isDark) {
            Menu {
                ForEach(options, id: \.self) { option in
                    Button(option) { selection = option }
                }
            } label: {
                FieldValueLabel(text: selection, isDark: isDark)
            }
            .plainMenuChrome()
        }
    }
}

private struct PrimaryButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(FontLoader.uiFont(size: 15, weight: .bold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 15)
                .foregroundStyle(.white)
                .background(
                    LinearGradient(
                        colors: [GlassPalette.accent, GlassPalette.accentDeep],
                        startPoint: .top,
                        endPoint: .bottom,
                    ),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous),
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.25), lineWidth: 1),
                )
                .shadow(color: GlassPalette.accentDeep.opacity(0.35), radius: 14, y: 8)
        }
        .buttonStyle(PressableButtonStyle())
    }
}

// Button labels backed by `adaptiveGlass` / `adaptiveGlassCapsule` need
// TWO things on iOS 26 to be tappable across their full glass surface:
//
//  1. `interactive: false` (the default). `.glassEffect(.regular.interactive())`
//     installs its own gesture recognizer on the glass, which competes with
//     the Button's tap recognition — taps on the empty glass area are captured
//     by the interactive effect for its pressed animation and never reach the
//     Button action, so the button only fires when the tap lands directly on
//     the Text glyphs (and SwiftUI's hit-test fallthrough can even deliver the
//     stray tap to the sibling button above — this was the "Open Fullscreen
//     Timer" → "Start PiP Timer" misfire). `PressableButtonStyle` already
//     supplies the pressed feedback, so the glass stays a static visual.
//
//  2. `.contentShape(shape)` BEFORE `.adaptiveGlass(in: shape, ...)`. On iOS
//     26 `.glassEffect` only paints the glass material + edge highlights; it
//     does NOT extend the view's hit-test shape (confirmed by Apple engineer
//     answers on the Developer Forums and by production code in Telegram-iOS
//     / NodePassProject-Anywhere). Without an explicit `contentShape` the
//     Button's tap region falls back to the Text/Image glyph bounds, so taps
//     on the empty glass area (the padding / frame region) silently miss.
//     `contentShape` is iOS 13+ so it is a no-op cost on the iOS 16-25
//     `.ultraThinMaterial` fallback path.
private struct SecondaryButton: View {
    let title: String
    let isDark: Bool
    let action: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        Button(action: action) {
            Text(title)
                .font(FontLoader.uiFont(size: 15, weight: .semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 15)
                .foregroundStyle(isDark
                    ? Color(red: 0.69, green: 0.80, blue: 1.0)
                    : GlassPalette.accentDeep)
                .contentShape(shape)
                .adaptiveGlass(in: shape, isDark: isDark)
        }
        .buttonStyle(PressableButtonStyle())
    }
}
