import Combine
import Foundation
import SwiftUI

/// Setup-screen view model for the simplified Apple app.
///
/// Responsibility is deliberately narrow:
/// - Owns the persisted battle-time / PiP frame-rate settings.
/// - Exposes the current timezone identifier + display label.
/// - Delegates all NTP plumbing to ``SharedRemoteClock.shared``.
///
/// **Notably absent**: per-tick formatted clock text and any other
/// derived read-out that depends on ``SharedRemoteClock.$nowUtcMs``.
/// Mirroring the 100 Hz clock as ``@Published`` fields here would force
/// every observer of this model — including the entire setup screen
/// body — to re-render at 100 Hz. Live derived text lives in dedicated
/// leaf views (``LiveSyncedClockTile`` in ``ContentView``) that own
/// their own observers, so 100 Hz tick storms invalidate only the Text
/// leaves that actually display the live value.
///
/// The older coordinator / strict-mode / deep-link fields are gone. If
/// you need them back, bring them back behind a hidden settings toggle
/// — the main user flow must stay minimal.
@MainActor
final class TimerAppModel: ObservableObject {
    @Published var hour: String
    @Published var minute: String
    @Published var meridiem: String
    @Published var pipFrameRate: PiPFrameRate
    /// "Show ms" toggle for the PiP card + fullscreen timer. Default
    /// `true` renders the full `MM:SS:CC`; `false` drops the centisecond
    /// field to `MM:SS`. Persisted immediately on change (like the sync
    /// region) via ``setShowMs`` so it survives without waiting for
    /// ``commit()``. Cross-platform contract.
    @Published private(set) var showMs: Bool
    @Published var invalidInputMessage: String?
    @Published var advancedModeEnabled: Bool
    /// Raw text-field values for the two offsets. Persisting the raw
    /// text (instead of parsed `Int64?`) keeps the user's last input
    /// visible even when they leave a half-typed value (e.g. "-" while
    /// they're about to type the rest of a negative number) — the
    /// validator only enforces values when ``commit()`` runs.
    @Published var offsetOneText: String
    @Published var offsetTwoText: String
    @Published var offsetsInvalid: Bool = false
    /// Manual-calibration lead in ms (signed, snapped/clamped). Default 0
    /// = render the disciplined clock unchanged. Unlike the offsets it is
    /// applied + persisted immediately (like the sync region) so a change
    /// takes effect on the live timer surface right away.
    @Published private(set) var calibrationMs: Int64
    /// User override for the PiP render-buffer size (width × height in px).
    /// ``nil`` (the default) means "use the per-device idiom preset", kept as
    /// a sentinel so improving the presets later still reaches users who
    /// never dialled in a custom size. The PiP card is iOS-only; this value
    /// is inert on macOS. Persisted immediately via ``setPipSize`` /
    /// ``resetPipSize``.
    @Published private(set) var pipSizeOverride: CGSize?
    /// Advanced-mode offset-readout size for the PiP card, as a fraction of the
    /// band the centred timer leaves (see ``PiPTimerController.drawCard``).
    /// Defaults to ``defaultPipOffsetScale``; persisted immediately via
    /// ``setPipOffsetScale``. iOS-only (inert on macOS, which has no PiP).
    @Published private(set) var pipOffsetScale: CGFloat
    /// Where the advanced-mode offset readouts sit on the PiP card (auto /
    /// bottom / sides). Persisted immediately via ``setPipOffsetLayout``.
    /// iOS-only (inert on macOS, which has no PiP).
    @Published private(set) var pipOffsetLayout: PiPOffsetLayout
    /// User-selected overlay scale (percent, 50–300, default 100). Drives
    /// the macOS floating overlay's size, mirroring the Windows 50–300 %
    /// slider (``AppSettings.overlay_scale``) and the Android
    /// ``OverlayScaleBus``. Inert on iOS (PiP uses explicit W/H instead).
    /// Persisted immediately on change via ``setOverlayScale`` so a drag
    /// survives without waiting for ``commit()``.
    @Published private(set) var overlayScalePercent: Int

    @Published private(set) var timeZoneId: String
    @Published private(set) var timezoneLabel: String
    /// Manual NTP sync-region override. ``detect`` (default) follows the
    /// OS timezone; any other value forces the matching regional pool.
    /// Persisted immediately on change (not deferred to ``commit()``)
    /// because — like the Windows Region picker — a change must take
    /// effect on the live sync loop right away.
    @Published private(set) var syncRegion: SyncRegion

    private let storage: UserDefaults
    private static let settingsKey = "allbtimer.apple.simple-settings.v2"
    private static let pipFrameRateKey = "allbtimer.apple.pip-frame-rate.v1"
    private static let advancedEnabledKey = "allbtimer.apple.advanced-enabled.v1"
    private static let offsetsKey = "allbtimer.apple.advanced-offsets.v1"
    private static let syncRegionKey = "allbtimer.apple.sync-region.v1"
    private static let calibrationKey = "allbtimer.apple.calibration-ms.v1"
    private static let showMsKey = "allbtimer.apple.show-ms.v1"
    private static let pipWidthKey = "allbtimer.apple.pip-width.v1"
    private static let pipHeightKey = "allbtimer.apple.pip-height.v1"
    private static let pipOffsetScaleKey = "allbtimer.apple.pip-offset-scale.v1"
    private static let pipOffsetLayoutKey = "allbtimer.apple.pip-offset-layout.v1"
    /// Mirrors ``PiPTimerController.defaultOffsetScale`` (kept here too so the
    /// macOS target, which excludes the controller, still has a seed value).
    static let defaultPipOffsetScale: CGFloat = 0.25
    private static let overlayScaleKey = "allbtimer.apple.overlay-scale.v1"

    /// Overlay-scale bounds, kept identical to the Windows slider range
    /// (50–300 %, default 100 %) and the Android ``OverlayHudView``
    /// constants so the three platforms scale over the same span.
    static let overlayScaleMin = 50
    static let overlayScaleMax = 300
    static let overlayScaleDefault = 100
    static let overlayScaleStep = 5

    private var cancellables: Set<AnyCancellable> = []
    /// Cancellable for the 1 Hz DST-drift poll. Stored separately so a
    /// second ``bootstrap()`` call (e.g. SwiftUI ``.task`` re-run on
    /// scene re-creation) can cancel and replace it; storing it inside
    /// the general ``cancellables`` set would leak duplicates because
    /// ``Set<AnyCancellable>`` only deduplicates by identity, not by
    /// purpose. Same-zone DST transitions are rare (twice a year per
    /// zone) — checking ``secondsFromGMT()`` every 100 Hz on the main
    /// thread was wasted work, and the previous implementation also
    /// reassigned ``@Published`` fields inside a 100 Hz sink which
    /// propagated invalidations into every view observing this model.
    /// The DST poll now updates ``timezoneLabel`` only when the offset
    /// actually changes, so the view tree only re-renders on real
    /// transitions. Combine's ``Timer.publish`` cancellable is safe to
    /// release from any thread (unlike raw ``Foundation.Timer`` whose
    /// ``invalidate()`` must run on the scheduling RunLoop) so this
    /// works cleanly through ``deinit`` on a ``@MainActor`` class.
    private var dstPollSubscription: AnyCancellable?
    private var cachedZoneOffsetSeconds: Int? = nil

    init(storage: UserDefaults = .standard) {
        self.storage = storage
        let saved = storage.string(forKey: Self.settingsKey) ?? SessionTimeline.defaultBattleTime()
        let split = SessionTimeline.splitBattleTime(saved) ?? ("08", "00", "PM")
        self.hour = split.hour
        self.minute = split.minute
        self.meridiem = split.meridiem
        if let savedFrameRate = storage.object(forKey: Self.pipFrameRateKey) as? Int,
           let pipFrameRate = PiPFrameRate(rawValue: savedFrameRate) {
            self.pipFrameRate = pipFrameRate
        } else {
            self.pipFrameRate = .defaultValue
        }

        self.advancedModeEnabled = storage.bool(forKey: Self.advancedEnabledKey)
        // Unrecognized / absent persisted value degrades to ``detect``
        // so a hand-edited or restored defaults file can never strand
        // the user on a non-existent pool (mirrors Python
        // ``resolve_provider_family``'s defensive fallback).
        if let storedRegion = storage.string(forKey: Self.syncRegionKey),
           let parsedRegion = SyncRegion(rawValue: storedRegion) {
            self.syncRegion = parsedRegion
        } else {
            self.syncRegion = .detect
        }
        let savedOffsets = storage.array(forKey: Self.offsetsKey) as? [Int64] ?? []
        let normalised = savedOffsets + Array(repeating: Int64.min, count: max(0, 2 - savedOffsets.count))
        self.offsetOneText = normalised[0] == Int64.min ? "" : String(normalised[0])
        self.offsetTwoText = normalised[1] == Int64.min ? "" : String(normalised[1])

        let storedCalibration = storage.object(forKey: Self.calibrationKey) as? Int
        self.calibrationMs = SessionTimeline.sanitizeCalibrationMs(storedCalibration.map { Int64($0) })

        // Default ON when the key is absent (``bool(forKey:)`` returns
        // ``false`` for a missing key, so gate on object presence).
        if storage.object(forKey: Self.showMsKey) != nil {
            self.showMs = storage.bool(forKey: Self.showMsKey)
        } else {
            self.showMs = true
        }

        // A present-but-degenerate pair (0 / negative from a hand-edited or
        // restored defaults file) degrades to "no override" so the PiP card
        // falls back to the per-device preset instead of a 0-size buffer.
        let storedPipWidth = storage.double(forKey: Self.pipWidthKey)
        let storedPipHeight = storage.double(forKey: Self.pipHeightKey)
        if storedPipWidth > 0, storedPipHeight > 0 {
            // Sanitise on load (mirroring calibration) so the published
            // source of truth never disagrees with the size the controller
            // actually renders - a hand-edited / migrated defaults pair that
            // is positive but out of range gets clamped here, not silently
            // accepted.
            self.pipSizeOverride = Self.sanitizedPipSize(CGSize(width: storedPipWidth, height: storedPipHeight))
        } else {
            self.pipSizeOverride = nil
        }

        if let storedOffsetScale = storage.object(forKey: Self.pipOffsetScaleKey) as? Double {
            self.pipOffsetScale = Self.sanitizedPipOffsetScale(CGFloat(storedOffsetScale))
        } else {
            self.pipOffsetScale = Self.defaultPipOffsetScale
        }

        if let storedLayout = storage.string(forKey: Self.pipOffsetLayoutKey),
           let parsedLayout = PiPOffsetLayout(rawValue: storedLayout) {
            self.pipOffsetLayout = parsedLayout
        } else {
            self.pipOffsetLayout = .defaultValue
        }

        // Overlay scale: a present-but-out-of-range value (hand-edited or
        // migrated defaults) is clamped to the supported span; an absent
        // key falls back to 100 %.
        if storage.object(forKey: Self.overlayScaleKey) != nil {
            let stored = storage.integer(forKey: Self.overlayScaleKey)
            self.overlayScalePercent = Self.clampOverlayScale(stored)
        } else {
            self.overlayScalePercent = Self.overlayScaleDefault
        }

        let zone = TimeZone.current
        self.timeZoneId = zone.identifier
        self.timezoneLabel = Self.formatZoneLabel(zone)
    }

    /// Clamp a candidate overlay-scale percent into the supported span.
    private static func clampOverlayScale(_ percent: Int) -> Int {
        min(max(percent, overlayScaleMin), overlayScaleMax)
    }

    /// Apply a new overlay-scale percent: clamp, publish (so the slider
    /// reflects the snapped value), and persist the committed value. Called per
    /// slider step and on Reset - the single live source of truth, mirroring
    /// the calibration slider - so a boundary-released drag can never leave the
    /// committed value stale for a later ``show(scalePercent:)``. The live
    /// overlay resize is driven alongside it by ``MacOverlayController`` so a
    /// running overlay rescales as the slider moves.
    func setOverlayScale(_ percent: Int) {
        let clamped = Self.clampOverlayScale(percent)
        if clamped != overlayScalePercent {
            overlayScalePercent = clamped
        }
        storage.set(clamped, forKey: Self.overlayScaleKey)
    }

    /// Call from SwiftUI `.task` on the main screen.
    func bootstrap() async {
        // Seed the warm-start cache + regional pool *before* the sync
        // loop starts, so the first round picks the right hosts and the
        // disciplined clock reports HOLDOVER on cold launch instead of
        // SEARCHING. Idempotent — subsequent ``bootstrap()`` calls (e.g.
        // from a scene re-creation) are no-ops inside configureWarmStart.
        await SharedRemoteClock.shared.configureWarmStart(
            seedCache: OffsetCacheStore.load(),
            tzId: TimeZone.current.identifier,
            syncRegion: syncRegion,
            persist: { cache in OffsetCacheStore.save(cache) },
        )
        // Seed the manual-calibration lead before the first tick so the
        // displayed time is already nudged on cold launch.
        SharedRemoteClock.shared.setCalibrationMs(calibrationMs)
        SharedRemoteClock.shared.ensureStarted()

        // Mid-session timezone changes: the user travelling, editing
        // system tz settings, or a network-derived tz update must
        // reinterpret "08:00 PM battle" against the new zone and
        // refresh the surfaced tz label. Foundation posts
        // ``NSSystemTimeZoneDidChange`` when the current zone
        // identifier changes; observe it on main and recompute the
        // cached ids + label. The cached ``DateFormatter`` and
        // ``SessionTimeline`` (held by ``LiveSyncedClockTile`` /
        // ``LiveTimerCardPreview`` leaf views in ContentView) are keyed
        // on ``timeZoneId`` and rebuild themselves automatically when
        // it changes.
        NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.handleSystemTimeZoneChange() }
            .store(in: &cancellables)

        // Poll for same-zone DST transitions ("America/Los_Angeles"
        // stays identical when PST -> PDT flips at 02:00 March 8) — the
        // ``NSSystemTimeZoneDidChange`` observer never fires for those.
        // 1 Hz is plenty: a missed DST flip surfaces within one second,
        // avoiding the per-100ms-tick @Published-mutation tax a
        // ``refresh(from:)`` sink would impose.
        //
        // ``bootstrap()`` is documented as idempotent. A second call
        // (scene re-creation, ``.task`` re-run) MUST replace any
        // existing subscription rather than leak a duplicate Combine
        // pipeline. Cancel first, then re-subscribe.
        cachedZoneOffsetSeconds = TimeZone(identifier: timeZoneId)?.secondsFromGMT() ?? TimeZone.current.secondsFromGMT()
        dstPollSubscription?.cancel()
        dstPollSubscription = Timer.publish(every: 1.0, tolerance: 0.5, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in self?.pollDstTransition() }
    }

    private func pollDstTransition() {
        let zone = TimeZone(identifier: timeZoneId) ?? .current
        let currentOffsetSeconds = zone.secondsFromGMT()
        guard currentOffsetSeconds != cachedZoneOffsetSeconds else { return }
        cachedZoneOffsetSeconds = currentOffsetSeconds
        timezoneLabel = Self.formatZoneLabel(zone)
    }

    /// Persist a region override and re-point the live sync loop. The
    /// override governs the NTP pool only — timer math keeps using the
    /// real OS timezone — and triggers an immediate re-sync against the
    /// newly-chosen pool, matching the Windows Region picker semantics.
    func setSyncRegion(_ region: SyncRegion) {
        guard region != syncRegion else { return }
        syncRegion = region
        storage.set(region.rawValue, forKey: Self.syncRegionKey)
        SharedRemoteClock.shared.setSyncRegion(region)
    }

    /// Apply a new manual-calibration value: sanitise, publish (so the
    /// slider reflects the snapped value), push it to the shared clock for
    /// a real-time shift, and persist immediately. Called per drag frame
    /// from the setup slider; UserDefaults writes coalesce in memory so
    /// per-frame calls are cheap.
    func setCalibration(_ ms: Int64) {
        let sanitized = SessionTimeline.sanitizeCalibrationMs(ms)
        if sanitized != calibrationMs {
            calibrationMs = sanitized
        }
        SharedRemoteClock.shared.setCalibrationMs(sanitized)
        storage.set(Int(sanitized), forKey: Self.calibrationKey)
    }

    /// Toggle the "show ms" preference and persist immediately so the next
    /// PiP/fullscreen launch (and the next app start) honours it.
    func setShowMs(_ value: Bool) {
        guard value != showMs else { return }
        showMs = value
        storage.set(value, forKey: Self.showMsKey)
    }

    /// Persist a manual PiP buffer-size override immediately so the next
    /// configure / launch honours it. Called once per slider drag-end (the
    /// sheet coalesces the gesture), then sanitised so the published value
    /// matches what the controller renders.
    func setPipSize(_ size: CGSize) {
        let value = Self.sanitizedPipSize(size)
        pipSizeOverride = value
        storage.set(Double(value.width), forKey: Self.pipWidthKey)
        storage.set(Double(value.height), forKey: Self.pipHeightKey)
    }

    /// Clamp a candidate PiP size on iOS (where the card exists); a no-op on
    /// macOS, which has no PiP. Single home for the platform split shared by
    /// the load path and ``setPipSize``.
    private static func sanitizedPipSize(_ size: CGSize) -> CGSize {
        #if os(iOS)
        return PiPTimerController.sanitizePipSize(size)
        #else
        return size
        #endif
    }

    /// Persist the advanced-mode offset-readout size immediately (coalesced to
    /// slider drag-end by the sheet) so the next configure / launch honours it.
    func setPipOffsetScale(_ value: CGFloat) {
        let sanitized = Self.sanitizedPipOffsetScale(value)
        pipOffsetScale = sanitized
        storage.set(Double(sanitized), forKey: Self.pipOffsetScaleKey)
    }

    /// Clamp the offset-size fraction on iOS via the controller; on macOS
    /// (no PiP) clamp to the same nominal range so a restored value is sane.
    private static func sanitizedPipOffsetScale(_ value: CGFloat) -> CGFloat {
        #if os(iOS)
        return PiPTimerController.sanitizeOffsetScale(value)
        #else
        guard value.isFinite else { return defaultPipOffsetScale }
        return min(max(value, 0.1), 1.0)
        #endif
    }

    /// Persist the offset-readout layout choice immediately so the next
    /// configure / launch honours it.
    func setPipOffsetLayout(_ layout: PiPOffsetLayout) {
        pipOffsetLayout = layout
        storage.set(layout.rawValue, forKey: Self.pipOffsetLayoutKey)
    }

    /// Clear the override so the PiP card falls back to the per-device
    /// recommended size.
    func resetPipSize() {
        guard pipSizeOverride != nil else { return }
        pipSizeOverride = nil
        storage.removeObject(forKey: Self.pipWidthKey)
        storage.removeObject(forKey: Self.pipHeightKey)
    }

    private func handleSystemTimeZoneChange() {
        let zone = TimeZone.current
        let newId = zone.identifier
        guard newId != timeZoneId else { return }
        timeZoneId = newId
        timezoneLabel = Self.formatZoneLabel(zone)
        // Reset the DST cache to the new zone's current offset so the
        // 1 Hz poll doesn't immediately fire a redundant
        // ``timezoneLabel`` rewrite by comparing the new zone's offset
        // against the stale offset from the old zone.
        cachedZoneOffsetSeconds = zone.secondsFromGMT()
    }

    /// Current battle-time string in `HH:MM AM/PM` form. `nil` if the
    /// picker state is not a valid time.
    ///
    /// IMPORTANT: This is a *pure* computed property. It must not mutate
    /// `@Published` state, because it is read from SwiftUI view bodies
    /// (including `.sheet` / `.fullScreenCover` builders). Mutating
    /// `@Published` state during body evaluation triggers "publishing
    /// changes from within view updates" feedback loops that freeze the
    /// app — validation side effects happen in ``commit()`` instead.
    var composedBattleTime: String? {
        SessionTimeline.composeBattleTime(
            hour: hour,
            minute: minute,
            meridiem: meridiem,
        )
    }

    /// Parse the raw offset text fields into a clean `[Int64]`.
    /// Returns `nil` when any non-empty field is unparseable or out of
    /// range; the caller flips ``offsetsInvalid`` so the UI can show an
    /// inline error.
    func parsedOffsets() -> [Int64]? {
        var out: [Int64] = []
        for raw in [offsetOneText, offsetTwoText] {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            guard let ms = Int64(trimmed) else { return nil }
            if ms < -SessionTimeline.offsetMsLimit || ms > SessionTimeline.offsetMsLimit {
                return nil
            }
            out.append(ms)
        }
        return out
    }

    /// Offsets actually applied to the timer surface right now. Empty
    /// when advanced mode is off or the raw input is invalid.
    var effectiveOffsets: [Int64] {
        guard advancedModeEnabled, let parsed = parsedOffsets() else { return [] }
        return parsed
    }

    /// Persist and return the current battle time so callers can hand it
    /// to the PiP card or the fullscreen view. Persists the current PiP
    /// frame-rate preset at the same time and surfaces validation errors
    /// via ``invalidInputMessage``.
    func commit() -> String? {
        guard let composed = composedBattleTime else {
            invalidInputMessage = "Pick a valid battle start like 08:00 PM."
            return nil
        }
        // Validate offsets only when advanced mode is on. Otherwise we
        // leave the raw text untouched so toggling back on restores the
        // user's previous values without re-typing.
        let resolvedOffsets = parsedOffsets()
        if advancedModeEnabled && resolvedOffsets == nil {
            offsetsInvalid = true
            invalidInputMessage = nil
            return nil
        }
        offsetsInvalid = false
        invalidInputMessage = nil
        storage.set(composed, forKey: Self.settingsKey)
        storage.set(pipFrameRate.rawValue, forKey: Self.pipFrameRateKey)
        storage.set(advancedModeEnabled, forKey: Self.advancedEnabledKey)
        storage.set(resolvedOffsets ?? [], forKey: Self.offsetsKey)
        return composed
    }

    // MARK: Private

    private static func formatZoneLabel(_ zone: TimeZone) -> String {
        let offsetSeconds = zone.secondsFromGMT()
        let totalMinutes = offsetSeconds / 60
        let sign = totalMinutes >= 0 ? "+" : "-"
        let hours = abs(totalMinutes) / 60
        let minutes = abs(totalMinutes) % 60
        return String(format: "%@ • UTC%@%02d:%02d", zone.identifier, sign, hours, minutes)
    }
}
