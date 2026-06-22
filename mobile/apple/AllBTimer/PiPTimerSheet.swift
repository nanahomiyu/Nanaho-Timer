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
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.colorScheme) private var colorScheme

    private var isDark: Bool { colorScheme == .dark }

    init(
        battleTime: String,
        timeZoneId: String,
        pipFrameRate: PiPFrameRate,
        offsetsMs: [Int64] = [],
        onDismiss: @escaping () -> Void,
    ) {
        self.battleTime = battleTime
        self.timeZoneId = timeZoneId
        self.pipFrameRate = pipFrameRate
        self.offsetsMs = SessionTimeline.sanitizeOffsets(offsetsMs.map { Optional($0) })
        self.onDismiss = onDismiss
        self.timeline = SessionTimeline(battleTime: battleTime, timeZoneId: timeZoneId)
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

                Spacer(minLength: 0)
            }
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .onAppear {
            configurePiPController()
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
                action: configurePiPController,
            )
        )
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
                    .contentShape(Circle())
                    // `interactive: false` (default) + `contentShape` — see
                    // ContentView SecondaryButton note for why both are
                    // required on iOS 26 for glass-backed Button labels.
                    .adaptiveGlass(in: Circle(), isDark: isDark)
                    .foregroundStyle(.secondary)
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
                Text(timerText)
                    .font(FontLoader.timerFont(size: sizeClass == .regular ? 76 : 56))
                    .foregroundStyle(.white)
                    .monospacedDigit()
                    .kerning(1)
                    .lineLimit(1)
                    .minimumScaleFactor(0.3)
                    .padding(.horizontal, 18)
                if !offsetsMs.isEmpty {
                    inlineOffsetCorners
                }
            }
        }
        // Match the 420×180 PiP render surface so the preview is a
        // faithful scale model of the floating card.
        .aspectRatio(420.0 / 180.0, contentMode: .fit)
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
                .foregroundStyle(Color(red: 0.61, green: 0.69, blue: 0.83))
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
        pipController.configure(
            cardTextProvider: { liveTimeline.formatRemaining(nowUtcMs: remote.nowUtcMs) },
            offsetTextProvider: {
                capturedOffsets.map { offset in
                    liveTimeline.formatOffsetSeconds(nowUtcMs: remote.nowUtcMs, offsetMs: offset)
                }
            },
            frameRate: pipFrameRate,
        )
    }

    private var timerText: String {
        return timeline.formatRemaining(nowUtcMs: remote.nowUtcMs)
    }

    private var inlineOffsetCorners: some View {
        // Inline preview rendered by SwiftUI while the sheet is still
        // showing; the floating PiP card draws the same offsets via
        // Core Text in ``PiPTimerController.drawCard``.
        VStack {
            Spacer()
            HStack {
                if let firstOffset = offsetsMs.first {
                    Text(timeline.formatOffsetSeconds(nowUtcMs: remote.nowUtcMs, offsetMs: firstOffset))
                        .font(FontLoader.timerFont(size: sizeClass == .regular ? 28 : 22))
                        .foregroundStyle(Color(red: 0.61, green: 0.69, blue: 0.83))
                        .monospacedDigit()
                        .kerning(1)
                }
                Spacer(minLength: 0)
                if offsetsMs.count >= 2 {
                    Text(timeline.formatOffsetSeconds(nowUtcMs: remote.nowUtcMs, offsetMs: offsetsMs[1]))
                        .font(FontLoader.timerFont(size: sizeClass == .regular ? 28 : 22))
                        .foregroundStyle(Color(red: 0.61, green: 0.69, blue: 0.83))
                        .monospacedDigit()
                        .kerning(1)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
        }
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
    let action: () -> Void

    func body(content: Content) -> some View {
        if #available(iOS 17, *) {
            content
                .onChange(of: timeZoneId) { action() }
                .onChange(of: battleTime) { action() }
                .onChange(of: pipFrameRate) { action() }
                .onChange(of: offsetsKey) { action() }
        } else {
            content
                .onChange(of: timeZoneId) { _ in action() }
                .onChange(of: battleTime) { _ in action() }
                .onChange(of: pipFrameRate) { _ in action() }
                .onChange(of: offsetsKey) { _ in action() }
        }
    }
}
