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

        let zone = TimeZone.current
        self.timeZoneId = zone.identifier
        self.timezoneLabel = Self.formatZoneLabel(zone)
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
