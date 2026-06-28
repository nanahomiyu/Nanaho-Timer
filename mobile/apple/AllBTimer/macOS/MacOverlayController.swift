#if os(macOS)
import AppKit
import Combine
import SwiftUI

/// macOS-only live-timer surface: a clean always-on-top floating overlay
/// window, the desktop analogue of the Windows overlay and the replacement
/// for the iOS Picture-in-Picture card.
///
/// Architecture mirrors the iOS PiP pipeline's separation of concerns without
/// any of its plumbing (no `AVSampleBufferDisplayLayer`, no `CVPixelBuffer` -
/// macOS can simply host a borderless SwiftUI panel over everything):
///
/// * ``MacOverlayModel`` self-drives the timer text at the user's frame-rate
///   cap (``PiPFrameRate``), reading the single ``SharedRemoteClock`` exactly
///   like every other timer surface. It only republishes when the text
///   actually changes, so a capped rate genuinely throttles redraws.
/// * ``MacOverlayContentView`` renders the dark rounded card.
/// * ``MacOverlayController`` owns the floating ``NSPanel`` and keeps it
///   hugging the timer text (re-fitting only when the digit count changes,
///   anchored top-centre like the Android `TOP | CENTER_HORIZONTAL` overlay).
@MainActor
final class MacOverlayController {
    static let shared = MacOverlayController()

    private let model = MacOverlayModel()
    private var panel: NSPanel?
    private var hostingView: NSHostingView<MacOverlayContentView>?

    private init() {
        // Re-fit the panel to the timer text whenever its width changes - that
        // is, when the minute field grows past 99 (a battle hours out renders
        // `240:00:00`) or the show-ms toggle drops the `:CC` field. The async
        // hop lets SwiftUI publish the new intrinsic size before we read
        // ``fittingSize``. Monospaced digits keep every other tick the same
        // width, so this fires rarely.
        model.onLayoutChange = { [weak self] in
            Task { @MainActor in self?.refitPanel() }
        }
    }

    /// Show (or refresh) the overlay with the committed battle time and the
    /// current display settings. Calibration is already folded into
    /// ``SharedRemoteClock.nowUtcMs``, so it is intentionally absent here.
    func show(
        battleTime: String,
        timeZoneId: String,
        offsetsMs: [Int64],
        showMs: Bool,
        frameRate: PiPFrameRate,
        scalePercent: Int,
    ) {
        model.configure(
            battleTime: battleTime,
            timeZoneId: timeZoneId,
            offsetsMs: offsetsMs,
            showMs: showMs,
            frameRate: frameRate,
            scalePercent: scalePercent,
        )
        let panel = ensurePanel()
        refitPanel()
        panel.orderFrontRegardless()
    }

    /// Whether the floating overlay is currently on screen.
    var isVisible: Bool { panel?.isVisible ?? false }

    /// Re-apply the latest setup settings to a **live** overlay - battle
    /// time, zone, advanced-mode offsets, show-ms, and the frame-rate cap -
    /// so editing the setup screen updates the floating overlay in real time,
    /// the macOS analogue of the Windows live overlay and the iOS PiP
    /// ``ConfigureOnInputChange`` reconfigure. No-op while the overlay is
    /// hidden (the next ``show`` adopts the current settings anyway), so it
    /// never pops a dismissed overlay back up. Scale has its own live path
    /// (``updateScale``) and calibration is folded into the shared clock, so
    /// neither needs to route through here.
    func refresh(
        battleTime: String,
        timeZoneId: String,
        offsetsMs: [Int64],
        showMs: Bool,
        frameRate: PiPFrameRate,
        scalePercent: Int,
    ) {
        guard isVisible else { return }
        show(
            battleTime: battleTime,
            timeZoneId: timeZoneId,
            offsetsMs: offsetsMs,
            showMs: showMs,
            frameRate: frameRate,
            scalePercent: scalePercent,
        )
    }

    /// Live-rescale the floating overlay as the setup slider moves,
    /// mirroring the Windows overlay menu's live-resize slider and the
    /// Android ``OverlayScaleBus``. Publishing the new scale re-lays the
    /// hosting view; the model's ``onLayoutChange`` then re-fits the panel
    /// (a no-op while the overlay is hidden, since ``refitPanel`` guards on
    /// a live panel). Safe to call before the overlay is ever shown - the
    /// next ``show`` adopts the stored scale either way.
    func updateScale(_ percent: Int) {
        model.setScalePercent(percent)
    }

    /// Hide the overlay and stop its render loop (the panel is retained so a
    /// later ``show`` reuses it and its last position).
    func hide() {
        model.stop()
        panel?.orderOut(nil)
    }

    // MARK: Panel lifecycle

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }

        let hosting = NSHostingView(rootView: MacOverlayContentView(model: model))
        hosting.sizingOptions = [.standardBounds]
        self.hostingView = hosting

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 260, height: 120),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false,
        )
        // Float above ordinary windows and follow the user across every Space
        // and into full-screen games (where most overlays vanish). A
        // non-activating panel never steals key focus from the game.
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.contentView = hosting

        self.panel = panel
        positionAtTopCentre(panel, size: hosting.fittingSize)
        return panel
    }

    /// Resize the panel to the timer card's current intrinsic size, keeping
    /// its top edge and horizontal centre fixed so the box visibly hugs the
    /// digits (matching the Windows narrow-box / Android WRAP_CONTENT
    /// behaviour) without drifting across the screen.
    private func refitPanel() {
        guard let panel, let hosting = hostingView else { return }
        hosting.layoutSubtreeIfNeeded()
        let newSize = hosting.fittingSize
        guard newSize.width > 0, newSize.height > 0 else { return }
        let old = panel.frame
        let centreX = old.midX
        let topY = old.maxY
        let origin = NSPoint(x: (centreX - newSize.width / 2).rounded(), y: (topY - newSize.height).rounded())
        panel.setFrame(NSRect(origin: origin, size: newSize), display: true)
    }

    private func positionAtTopCentre(_ panel: NSPanel, size: CGSize) {
        let fitted = (size.width > 0 && size.height > 0) ? size : panel.frame.size
        let screen = panel.screen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let originX = visible.midX - fitted.width / 2
        // 48 pt below the top of the usable screen area (under the menu bar).
        let originY = visible.maxY - fitted.height - 48
        panel.setFrame(NSRect(x: originX.rounded(), y: originY.rounded(), width: fitted.width, height: fitted.height), display: true)
    }
}

/// Self-driven render model for the macOS overlay. Polls the shared clock at
/// the selected frame-rate cap and only republishes when the formatted text
/// changes, so capping the rate genuinely reduces redraw work.
@MainActor
final class MacOverlayModel: ObservableObject {
    @Published private(set) var timerText: String = "--:--"
    @Published private(set) var offsetTexts: [String] = []
    @Published private(set) var showMs: Bool = true
    /// Render scale (1.0 = 100 %). Drives every size in
    /// ``MacOverlayContentView`` so font sizes AND padding scale together
    /// and the box keeps hugging the digits at any scale, matching the
    /// Windows window-tracks-the-font and Android scaled-WRAP_CONTENT
    /// behaviour.
    @Published private(set) var scale: CGFloat = 1

    /// Invoked when the rendered card size may have changed (timer text's
    /// character count, or the overlay scale) so the host panel can re-fit
    /// around the new intrinsic size.
    var onLayoutChange: (() -> Void)?

    private var battleTime: String?
    private var liveTimeZoneId: String = TimeZone.current.identifier
    private var offsetsMs: [Int64] = []
    private var frameRate: PiPFrameRate = .defaultValue
    private var scalePercent: Int = TimerAppModel.overlayScaleDefault
    private var timeline: SessionTimeline?

    private var renderTask: Task<Void, Never>?
    private var lastTextLength = -1
    private var cancellables: Set<AnyCancellable> = []

    init() {
        // Live timezone refresh: if the user changes the Mac's system timezone
        // (or travels) while the overlay floats, reinterpret the battle time
        // against the new zone. Same-zone DST flips need no handling here -
        // ``SessionTimeline`` resolves battle start through a DST-aware
        // ``TimeZone``/``Calendar``, so the math already follows the
        // transition. Mirrors ``FullscreenTimerView``'s tz observer and the
        // cross-platform "tz change must reach the live overlay" contract.
        NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.handleTimeZoneChange() }
            .store(in: &cancellables)
    }

    func configure(
        battleTime: String,
        timeZoneId: String,
        offsetsMs: [Int64],
        showMs: Bool,
        frameRate: PiPFrameRate,
        scalePercent: Int,
    ) {
        self.battleTime = battleTime
        self.liveTimeZoneId = timeZoneId
        self.offsetsMs = SessionTimeline.sanitizeOffsets(offsetsMs.map { Optional($0) })
        self.showMs = showMs
        self.frameRate = frameRate
        let clampedScale = Self.clampScale(scalePercent)
        self.scalePercent = clampedScale
        self.scale = CGFloat(clampedScale) / 100
        self.timeline = SessionTimeline(battleTime: battleTime, timeZoneId: timeZoneId)
        render()
        startRenderLoop()
        // A re-show after a scale change may leave the text length unchanged,
        // so render()'s length-based ``onLayoutChange`` would not fire; ask
        // for a re-fit unconditionally so the panel always tracks the freshly
        // published scale. The async hop in ``onLayoutChange`` lets SwiftUI
        // publish the new intrinsic size first (and tolerates the panel not
        // existing yet on the very first show).
        onLayoutChange?()
    }

    /// Update the render scale live (slider drag) without re-committing the
    /// battle time. Publishing ``scale`` re-lays the hosting view, then the
    /// panel re-fits via ``onLayoutChange``.
    func setScalePercent(_ percent: Int) {
        let clamped = Self.clampScale(percent)
        guard clamped != scalePercent else { return }
        scalePercent = clamped
        scale = CGFloat(clamped) / 100
        onLayoutChange?()
    }

    private static func clampScale(_ percent: Int) -> Int {
        min(max(percent, TimerAppModel.overlayScaleMin), TimerAppModel.overlayScaleMax)
    }

    func stop() {
        renderTask?.cancel()
        renderTask = nil
    }

    private func startRenderLoop() {
        renderTask?.cancel()
        // Floor at 1 ms; 120 fps → ~8 ms, 10 fps → 100 ms. The unstructured
        // Task is created from a @MainActor context so its body stays on the
        // main actor - ``render`` and the shared-clock read need no hop.
        let intervalMs = max(1, Int(frameRate.intervalNs / 1_000_000))
        renderTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.render()
                do {
                    try await Task.sleep(for: .milliseconds(intervalMs))
                } catch {
                    return
                }
            }
        }
    }

    private func render() {
        guard let timeline else { return }
        let now = SharedRemoteClock.shared.nowUtcMs
        let newText = timeline.formatRemaining(nowUtcMs: now, showCentiseconds: showMs)
        if newText != timerText {
            timerText = newText
        }
        if offsetsMs.isEmpty {
            if !offsetTexts.isEmpty { offsetTexts = [] }
        } else {
            let newOffsets = offsetsMs.map { timeline.formatOffsetSeconds(nowUtcMs: now, offsetMs: $0) }
            if newOffsets != offsetTexts { offsetTexts = newOffsets }
        }
        if newText.count != lastTextLength {
            lastTextLength = newText.count
            onLayoutChange?()
        }
    }

    private func handleTimeZoneChange() {
        let newId = TimeZone.current.identifier
        guard newId != liveTimeZoneId, let battleTime else { return }
        liveTimeZoneId = newId
        timeline = SessionTimeline(battleTime: battleTime, timeZoneId: newId)
        render()
    }
}

/// The dark rounded timer card shown inside the floating panel. Deliberately
/// minimal - just the timer text (and optional advanced-mode offset readouts),
/// matching the iOS PiP card / fullscreen surface contract of "nothing but the
/// timer".
private struct MacOverlayContentView: View {
    @ObservedObject var model: MacOverlayModel

    var body: some View {
        // Every size scales off ``model.scale`` so the box hugs the digits
        // at any overlay scale, matching the Windows / Android behaviour.
        let s = model.scale
        VStack(spacing: 6 * s) {
            Text(model.timerText)
                .font(FontLoader.timerFont(size: 46 * s))
                .foregroundStyle(.white)
                .monospacedDigit()
                .kerning(2 * s)
                .lineLimit(1)
                .fixedSize()

            // Advanced-mode offset readouts sit in the BOTTOM CORNERS of the
            // card (offset 1 bottom-left, offset 2 bottom-right), matching the
            // Android `OverlayHudView` two-corner layout and the Windows
            // launcher's two-row pack rather than a centred cluster. The row
            // spans the timer's width (`.frame(maxWidth: .infinity)`), so a
            // `Spacer` pushes the two readouts to opposite edges; a lone offset
            // stays pinned bottom-left with the right slot empty.
            if !model.offsetTexts.isEmpty {
                HStack(spacing: 0) {
                    offsetLabel(model.offsetTexts[0], scale: s)
                    Spacer(minLength: 18 * s)
                    if model.offsetTexts.count > 1 {
                        offsetLabel(model.offsetTexts[1], scale: s)
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, 22 * s)
        .padding(.vertical, 16 * s)
        .background(
            RoundedRectangle(cornerRadius: 18 * s, style: .continuous)
                .fill(Color.black.opacity(0.82)),
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18 * s, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1),
        )
        .fixedSize()
    }

    private func offsetLabel(_ text: String, scale s: CGFloat) -> some View {
        Text(text)
            .font(FontLoader.timerFont(size: 22 * s))
            .foregroundStyle(Color(red: 0.61, green: 0.69, blue: 0.83))
            .monospacedDigit()
            .kerning(1 * s)
            .fixedSize()
    }
}

/// Drives ``MacOverlayController/refresh`` whenever any setup input the
/// floating overlay renders changes (battle time, show-ms, frame rate,
/// advanced-mode offsets, collapsed into a single string key by the caller),
/// so a live overlay tracks setup edits in real time - the macOS analogue of
/// the iOS PiP ``ConfigureOnInputChange``. Handles the macOS 14 `onChange`
/// signature change (macOS 13 deployment target) the same way the iOS sheet
/// branches on iOS 17.
struct MacOverlayLiveRefresh: ViewModifier {
    let inputKey: String
    let action: () -> Void

    func body(content: Content) -> some View {
        if #available(macOS 14, *) {
            content.onChange(of: inputKey) { action() }
        } else {
            content.onChange(of: inputKey) { _ in action() }
        }
    }
}
#endif
