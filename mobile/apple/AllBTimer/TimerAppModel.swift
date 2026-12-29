import Combine
import Foundation
import SwiftUI

/// Only the editor and its live surfaces subscribe to transient samples.
@MainActor
final class SetupDraft: ObservableObject {
    enum Edit: Equatable {
        case calibration(Int64)
        case look(Customization.Surface, WritableKeyPath<Customization.SurfaceLook, Int64>, Int64)
        case rhythm(Int, Int32)
        case pipSize(CGSize)
        case pipOffsetScale(CGFloat)
        case overlayScale(Int)

        func targetsSameControl(as other: Self) -> Bool {
            switch (self, other) {
            case let (.look(a, k, _), .look(b, l, _)): return a == b && k == l
            case let (.rhythm(a, _), .rhythm(b, _)): return a == b
            case (.calibration, .calibration), (.pipSize, .pipSize),
                 (.pipOffsetScale, .pipOffsetScale), (.overlayScale, .overlayScale): return true
            default: return false
            }
        }
    }

    @Published fileprivate var edit: Edit?
    fileprivate(set) var generation = 0
    fileprivate var colorCommit: Task<Void, Never>?
}

struct DraftContent<Content: View>: View {
    @ObservedObject var draft: SetupDraft
    @ViewBuilder let content: () -> Content
    var body: some View { content() }
}

/// Setup-screen view model for the simplified Apple app: the persisted
/// settings, the current timezone and its label. NTP plumbing belongs to
/// ``SharedRemoteClock``.
///
/// **Notably absent**: per-tick clock text and the samples of a drag. Either
/// one as ``@Published`` here would re-render the entire setup screen at its
/// rate. Clock text lives in leaf views that observe the live clock
/// themselves; a drag publishes through ``draft`` to its editor, the preview
/// and the running surface, and is saved once when it ends.
@MainActor
final class TimerAppModel: ObservableObject {
    let draft = SetupDraft()
    var draftChanges: ObservableObjectPublisher { draft.objectWillChange }
    /// A setting is being dragged and is not saved yet (Nanaho waits for it).
    var isDragging: Bool { draft.edit != nil }

    private func savedLook(for surface: Customization.Surface) -> Customization.SurfaceLook {
        switch surface {
        case .pip: return pipLook
        case .fullscreen: return fullscreenLook
        case .overlay: return overlayLook
        }
    }

    func effectiveLook(for surface: Customization.Surface) -> Customization.SurfaceLook {
        var look = savedLook(for: surface)
        if case let .look(target, key, value) = draft.edit, surface == target {
            look[keyPath: key] = value
            return look.sanitized(for: surface)
        }
        return look
    }

    var effectiveRhythm: [Int32] {
        guard case let .rhythm(slot, value) = draft.edit else { return rhythm }
        return Customization.rhythm(rhythm, with: [slot: value])
    }

    var effectiveCalibration: Int64 {
        guard case let .calibration(ms) = draft.edit else { return calibrationMs }
        return SessionTimeline.sanitizeCalibrationMs(ms)
    }

    var effectivePipSize: CGSize {
        if case let .pipSize(size) = draft.edit { return Self.sanitizedPipSize(size) }
        return savedPipSize
    }

    private var savedPipSize: CGSize {
        #if os(iOS)
        return pipSizeOverride ?? PiPTimerController.defaultPipSize()
        #else
        return pipSizeOverride ?? CGSize(width: 260, height: 135)
        #endif
    }

    var effectivePipOffsetScale: CGFloat {
        guard case let .pipOffsetScale(value) = draft.edit else { return pipOffsetScale }
        return Self.sanitizedPipOffsetScale(value)
    }

    var effectiveOverlayScale: Int {
        guard case let .overlayScale(value) = draft.edit else { return overlayScalePercent }
        return Self.clampOverlayScale(value)
    }

    func preview(_ edit: SetupDraft.Edit, generation: Int, color: Bool = false) {
        guard generation == draft.generation, edit != draft.edit else { return }
        if let current = draft.edit, !edit.targetsSameControl(as: current) { settleDraft() }
        let lead = effectiveCalibration
        draft.edit = edit
        if effectiveCalibration != lead {
            SharedRemoteClock.shared.setCalibrationMs(effectiveCalibration)
        }
        if color {
            // Native wells stream changes but have no drag-ended callback.
            draft.colorCommit?.cancel()
            draft.colorCommit = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard !Task.isCancelled else { return }
                self?.settleDraft()
            }
        }
    }

    func settleDraft(generation: Int) {
        guard draft.generation == generation else { return }
        settleDraft()
    }

    func settleDraft() {
        guard let edit = draft.edit else { return }
        // Rebase on the latest saved slots. Publish the saved value before
        // withdrawing the temporary one so observers never see an old frame.
        // A drag that came back to where it began saves and publishes nothing.
        switch edit {
        case .calibration:
            if effectiveCalibration != calibrationMs { setCalibration(effectiveCalibration) }
        case let .look(surface, _, _):
            let look = effectiveLook(for: surface)
            if look != savedLook(for: surface) { setLook(look, for: surface) }
        case .rhythm:
            if effectiveRhythm != rhythm { setRhythm(effectiveRhythm) }
        case .pipSize:
            if effectivePipSize != savedPipSize { setPipSize(effectivePipSize) }
        case .pipOffsetScale:
            if effectivePipOffsetScale != pipOffsetScale { setPipOffsetScale(effectivePipOffsetScale) }
        case .overlayScale:
            if effectiveOverlayScale != overlayScalePercent { setOverlayScale(effectiveOverlayScale) }
        }
        draft.colorCommit?.cancel()
        draft.colorCommit = nil
        draft.edit = nil
    }

    func endEditingTarget(discard: Bool = false) {
        draft.generation &+= 1
        draft.objectWillChange.send()
        if discard {
            draft.colorCommit?.cancel()
            draft.colorCommit = nil
            if case .calibration = draft.edit { SharedRemoteClock.shared.setCalibrationMs(calibrationMs) }
            if draft.edit != nil { draft.edit = nil }
        } else {
            settleDraft()
        }
    }

    func changeRhythm(_ edits: [Int: Int32]) {
        settleDraft()
        setRhythm(Customization.rhythm(rhythm, with: edits))
    }

    var firstInvalidOffset: OffsetRow.ID? {
        offsetRows.first { Self.isInvalidOffset($0.text) }?.id
    }
    let invalidOffsetFocus = PassthroughSubject<OffsetRow.ID, Never>()

    @discardableResult
    func validateOffsets() -> Bool {
        guard advancedModeEnabled, let id = firstInvalidOffset else { return true }
        offsetsInvalid = true
        invalidOffsetFocus.send(id)
        return false
    }

    func commitForLaunch() -> String? {
        if advancedModeEnabled, !finishOffsetEditing() { return nil }
        settleDraft()
        return commit()
    }

    /// A pasted time is one edit. Neither storage nor observers should see
    /// a mix of the new hour and the old minute or meridiem.
    @Published var battle: BattleTimeValue {
        didSet { persistBattleTime() }
    }
    var hour: String {
        get { battle.hour }
        set { battle.hour = newValue }
    }
    var minute: String {
        get { battle.minute }
        set { battle.minute = newValue }
    }
    var meridiem: String {
        get { battle.meridiem }
        set { battle.meridiem = newValue }
    }
    @Published var pipFrameRate: PiPFrameRate {
        didSet { storage.set(pipFrameRate.rawValue, forKey: Self.pipFrameRateKey) }
    }
    /// "Show ms" toggle for the PiP card + fullscreen timer. Default
    /// `true` renders the full `MM:SS:CC`; `false` drops the centisecond
    /// field to `MM:SS`. Persisted immediately on change (like the sync
    /// region) via ``setShowMs`` so it survives without waiting for
    /// ``commit()``. Cross-platform contract.
    @Published private(set) var showMs: Bool
    @Published var invalidInputMessage: String?
    /// Advanced mode (the offset readouts). Persisted immediately via
    /// ``setAdvancedMode`` so a running live surface follows the switch.
    @Published private(set) var advancedModeEnabled: Bool
    /// Up to ``SessionTimeline/maxOffsets`` drafts. While editing, keep raw
    /// text so a half-typed value ("-" before the digits) stays visible. A
    /// valid list persists on every edit (live surfaces follow it); an
    /// invalid row keeps the last valid list and flags the editor.
    @Published private(set) var offsetRows: [OffsetRow]
    /// The last valid list (the stored one): what the live surfaces show
    /// while a row is invalid, like Android's `storedOffsets`.
    private var storedOffsets: [Int64]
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
    /// Appearance per surface (core section 11, unset fields = the
    /// built-in look): the iOS PiP card (always opaque), the iOS fullscreen
    /// timer and the macOS floating overlay. Persisted immediately.
    @Published private(set) var pipLook: Customization.SurfaceLook
    @Published private(set) var fullscreenLook: Customization.SurfaceLook
    @Published private(set) var overlayLook: Customization.SurfaceLook
    /// Offset tags (core `OFFSET_TAGS_*`: 0 off, the default; 1 on); the
    /// offset layout is ``pipOffsetLayout``.
    @Published private(set) var offsetTags: Int
    /// Rhythm aids as the sanitized packed v2 config (Window Accent on by default).
    @Published private(set) var rhythm: [Int32]
    /// The setup wizard while it is open (nil: closed). Its steps write through the setters here.
    @Published private(set) var wizard: WizardSession?
    /// Bumped each time the wizard closes (the setup screen moves focus back to its reopen button).
    @Published private(set) var wizardClosed = 0
    /// The wizard version finished or skipped ("" = never: it opens on launch).
    private(set) var wizardSeen: String
    /// The stored settings came from 1.2.x: the launch wizard is the short "what's new" walk.
    let wizardUpgrade: Bool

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
    private static let pipLookKey = "allbtimer.apple.look-pip.v1"
    private static let fullscreenLookKey = "allbtimer.apple.look-fullscreen.v1"
    private static let overlayLookKey = "allbtimer.apple.look-overlay.v1"
    private static let offsetTagsKey = "allbtimer.apple.offset-tags.v1"
    /// The key keeps its `.v1` name but holds the packed v2 config; a stored
    /// 24-int array is a v1 config from pre-release builds that the core migrates on load.
    private static let rhythmKey = "allbtimer.apple.rhythm.v1"
    static let wizardSeenKey = "allbtimer.apple.wizard-seen.v1"
    static let wizardUpgradeKey = "allbtimer.apple.wizard-upgrade.v1"
    /// Every key 1.2.x wrote (the setup screen's, the theme, the language, the warm-start cache).
    static let legacyKeys = [
        settingsKey, pipFrameRateKey, advancedEnabledKey, offsetsKey, syncRegionKey, calibrationKey, showMsKey,
        pipWidthKey, pipHeightKey, pipOffsetScaleKey, pipOffsetLayoutKey, overlayScaleKey,
        "NanahoTimer.theme", "NanahoTimer.locale",
        "NanahoTimer.offsetCache.offsetMs", "NanahoTimer.offsetCache.uncertaintyMs",
        "NanahoTimer.offsetCache.driftPpm", "NanahoTimer.offsetCache.wallclockAtSaveUtcMs",
    ]
    /// Keys absent from 1.2.x (looks, tags, rhythm aids and Nanaho's settings).
    static let wizardMarkerKeys = [
        pipLookKey, fullscreenLookKey, overlayLookKey, offsetTagsKey, rhythmKey,
        "allbtimer.apple.mascot-shown.v1", "allbtimer.apple.mascot-voice.v1", "allbtimer.apple.mascot-seen.v1",
    ]

    /// Overlay-scale bounds, kept identical to the Windows slider range
    /// (50–300 %, default 100 %) and the Android ``OverlayHudView``
    /// constants so the three platforms scale over the same span.
    static let overlayScaleMin = 50
    static let overlayScaleMax = 300
    static let overlayScaleDefault = 100
    static let overlayScaleStep = 5

    /// The ``NSSystemTimeZoneDidChange`` sink, replaced (never added to) by
    /// each ``bootstrap()``: the macOS setup window runs it on every reopen.
    private var zoneSubscription: AnyCancellable?
    /// Cancellable for the 1 Hz DST-drift poll. Stored separately so a
    /// second ``bootstrap()`` call (e.g. SwiftUI ``.task`` re-run on
    /// scene re-creation) can cancel and replace it; storing it in a
    /// ``Set<AnyCancellable>`` would leak duplicates because a set only
    /// deduplicates by identity, not by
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
    private var cachedZoneOffsetSeconds: Int

    /// `timeZone`: the zone the screen starts in. The app follows
    /// the system zone from ``bootstrap()``.
    init(storage: UserDefaults = AppDefaults.store, timeZone: TimeZone = .current) {
        self.storage = storage
        // Decide the wizard state before writing any new keys. Otherwise those
        // keys would hide a 1.2.x upgrade on the next launch.
        let wizardState = WizardModel.decide(
            { storage.object(forKey: $0) }, seenKey: Self.wizardSeenKey, upgradeKey: Self.wizardUpgradeKey,
            legacyKeys: Self.legacyKeys, markerKeys: Self.wizardMarkerKeys
        )
        self.wizardSeen = wizardState.seen
        self.wizardUpgrade = wizardState.upgrade
        if storage.object(forKey: Self.wizardSeenKey) == nil {
            storage.set(wizardState.seen, forKey: Self.wizardSeenKey)
            storage.set(wizardState.upgrade, forKey: Self.wizardUpgradeKey)
        }
        let saved = storage.string(forKey: Self.settingsKey) ?? SessionTimeline.defaultBattleTime()
        let split = SessionTimeline.splitBattleTime(saved) ?? ("08", "00", "PM")
        self.battle = BattleTimeValue(hour: split.hour, minute: split.minute, meridiem: split.meridiem)
        var savedFrameRate = storage.object(forKey: Self.pipFrameRateKey) as? Int
        #if DEBUG
        // The system stores launch arguments as strings. Honour a requested
        // measurement rate without changing how persisted settings decode.
        if let argument = storage.volatileDomain(forName: UserDefaults.argumentDomain)[Self.pipFrameRateKey] as? String {
            savedFrameRate = Int(argument)
        }
        #endif
        self.pipFrameRate = savedFrameRate.flatMap(PiPFrameRate.init(rawValue:)) ?? .defaultValue

        self.advancedModeEnabled = storage.bool(forKey: Self.advancedEnabledKey)
        // Unrecognized / absent persisted value degrades to ``detect``
        // so a hand-edited or restored defaults file can never strand
        // the user on a non-existent pool (mirrors the core's
        // ``resolve_provider_family``'s defensive fallback).
        if let storedRegion = storage.string(forKey: Self.syncRegionKey),
           let parsedRegion = SyncRegion(rawValue: storedRegion) {
            self.syncRegion = parsedRegion
        } else {
            self.syncRegion = .detect
        }
        let savedOffsets = SessionTimeline.sanitizeOffsets(
            (storage.array(forKey: Self.offsetsKey) as? [Int64] ?? []).map { Optional($0) })
        self.storedOffsets = savedOffsets
        self.offsetRows = Self.rows(for: savedOffsets)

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
        let storedPipWidth = Self.storedNumber(storage, Self.pipWidthKey) ?? 0
        let storedPipHeight = Self.storedNumber(storage, Self.pipHeightKey) ?? 0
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

        if let storedOffsetScale = Self.storedNumber(storage, Self.pipOffsetScaleKey) {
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

        // Overlay scale: a number out of range (hand-edited or migrated
        // defaults) is clamped to the supported span; no number is 100 %.
        self.overlayScalePercent = Customization.storedInteger(storage.object(forKey: Self.overlayScaleKey))
            .map { Self.clampOverlayScale(Int(clamping: $0)) } ?? Self.overlayScaleDefault

        // Absent or malformed customisation keys give the 1.2.x look.
        self.pipLook = Customization.SurfaceLook(plist: storage.object(forKey: Self.pipLookKey), surface: .pip)
        self.fullscreenLook = Customization.SurfaceLook(
            plist: storage.object(forKey: Self.fullscreenLookKey), surface: .fullscreen)
        self.overlayLook = Customization.SurfaceLook(plist: storage.object(forKey: Self.overlayLookKey), surface: .overlay)
        self.offsetTags = Customization.sanitizeOffsetTags(
            Customization.storedInteger(storage.object(forKey: Self.offsetTagsKey)) ?? 0)
        self.rhythm = Customization.rhythm(plist: storage.object(forKey: Self.rhythmKey))

        let zone = timeZone
        self.timeZoneId = zone.identifier
        // The device's own clock: nothing has synced yet.
        let offset = zone.secondsFromGMT()
        self.cachedZoneOffsetSeconds = offset
        self.timezoneLabel = Self.formatZoneLabel(zone, offsetSeconds: offset)
    }

    // MARK: - The setup wizard

    /// The launch check: opens the wizard when no finished version is stored (the short walk for an upgrader).
    func autoOpenWizard() {
        guard wizard == nil, WizardModel.due(wizardSeen) else { return }
        wizard = WizardSession(state: WizardState(flow: wizardUpgrade ? .upgrade : .new, index: 0),
                               run: WizardSession.nextRun(), manual: false)
    }

    /// The setup screen's reopen button: always the full walk.
    func openWizard() {
        guard wizard == nil, validateOffsets() else { return }
        wizard = WizardSession(state: WizardState(flow: .new, index: 0), run: WizardSession.nextRun(), manual: true)
    }

    private func settleWizardPage(_ session: WizardSession) -> Bool {
        guard validateOffsets() else { return false }
        if WizardModel.stepAt(session.state) == .offsets, advancedModeEnabled { finishOffsetEditing() }
        endEditingTarget()
        return true
    }

    /// Next on the last step closes the guide.
    func moveWizard(_ action: WizardAction) {
        guard let w = wizard else { return }
        guard let next = WizardModel.move(w.state, action) else { return closeWizard() }
        guard settleWizardPage(w) else { return }
        wizard?.state = next
    }

    /// Skip, Done, Start or Back on the first page: it is finished for this version.
    func closeWizard() {
        guard let current = wizard else { return }
        guard settleWizardPage(current) else { return }
        wizard = nil
        wizardSeen = WizardModel.version
        storage.set(WizardModel.version, forKey: Self.wizardSeenKey)
        wizardClosed += 1
    }

    /// Clamp a candidate overlay-scale percent into the supported span.
    private static func clampOverlayScale(_ percent: Int) -> Int {
        min(max(percent, overlayScaleMin), overlayScaleMax)
    }

    /// A drag resizes the live panel through the draft. Only the final
    /// percentage, a menu step or Reset reaches storage.
    func setOverlayScale(_ percent: Int) {
        let clamped = Self.clampOverlayScale(percent)
        if clamped != overlayScalePercent {
            overlayScalePercent = clamped
        }
        storage.set(clamped, forKey: Self.overlayScaleKey)
    }

    /// Persist a surface look (sanitized; the PiP look drops any opacity).
    func setLook(_ look: Customization.SurfaceLook, for surface: Customization.Surface) {
        let clean = look.sanitized(for: surface)
        switch surface {
        case .pip:
            pipLook = clean
            storage.set(clean.plist, forKey: Self.pipLookKey)
        case .fullscreen:
            fullscreenLook = clean
            storage.set(clean.plist, forKey: Self.fullscreenLookKey)
        case .overlay:
            overlayLook = clean
            storage.set(clean.plist, forKey: Self.overlayLookKey)
        }
    }

    func setOffsetTags(_ value: Int) {
        offsetTags = Customization.sanitizeOffsetTags(Int64(value))
        storage.set(offsetTags, forKey: Self.offsetTagsKey)
    }

    /// Persist the rhythm aids (sanitized by the core per field spec).
    func setRhythm(_ config: [Int32]) {
        rhythm = NanahoCore.rhythmSanitize(config)
        storage.set(rhythm.map { Int($0) }, forKey: Self.rhythmKey)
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
        zoneSubscription = NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.handleSystemTimeZoneChange() }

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
        dstPollSubscription?.cancel()
        dstPollSubscription = Timer.publish(every: 1.0, tolerance: 0.5, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in self?.pollDstTransition() }
    }

    /// Uses the timer's synced clock unless given `now`. A device
    /// clock minutes off must not flip the label early or late.
    func pollDstTransition(now: Date? = nil) {
        let zone = TimeZone(identifier: timeZoneId) ?? .current
        let currentOffsetSeconds = zone.secondsFromGMT(for: now ?? Self.syncedNow())
        guard currentOffsetSeconds != cachedZoneOffsetSeconds else { return }
        cachedZoneOffsetSeconds = currentOffsetSeconds
        timezoneLabel = Self.formatZoneLabel(zone, offsetSeconds: currentOffsetSeconds)
    }

    /// The device's own clock until the first sync.
    static func syncedNow() -> Date {
        Date(timeIntervalSince1970: Double(SharedRemoteClock.shared.utcNs()) / 1e9)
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

    /// A stored number; a Boolean is none (it would read as 1 or 0).
    private static func storedNumber(_ storage: UserDefaults, _ key: String) -> Double? {
        guard let value = storage.object(forKey: key), CFGetTypeID(value as CFTypeRef) != CFBooleanGetTypeID() else { return nil }
        return storage.double(forKey: key)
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
        adoptTimeZone(.current)
    }

    /// The device's zone changed: battle times are read against `zone` from now on.
    func adoptTimeZone(_ zone: TimeZone) {
        let newId = zone.identifier
        guard newId != timeZoneId else { return }
        timeZoneId = newId
        // Reset the DST cache to the new zone's current offset so the
        // 1 Hz poll doesn't immediately fire a redundant
        // ``timezoneLabel`` rewrite by comparing the new zone's offset
        // against the stale offset from the old zone.
        cachedZoneOffsetSeconds = zone.secondsFromGMT(for: Self.syncedNow())
        timezoneLabel = Self.formatZoneLabel(zone, offsetSeconds: cachedZoneOffsetSeconds)
        // The detected NTP pool follows the zone (travel).
        SharedRemoteClock.shared.setTimeZone(newId)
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

    /// Last valid edit while a picker field is incomplete.
    var savedBattleTime: String {
        storage.string(forKey: Self.settingsKey) ?? SessionTimeline.defaultBattleTime()
    }

    private func persistBattleTime() {
        guard let composed = composedBattleTime else { return }
        storage.set(composed, forKey: Self.settingsKey)
    }

    /// Parse the offset rows into a clean `[Int64]` (empty rows skipped).
    /// Returns `nil` when any non-empty row is unparseable or out of range;
    /// the caller flips ``offsetsInvalid`` so the UI can show an inline error.
    func parsedOffsets() -> [Int64]? {
        Self.parseOffsetRows(offsetRows.map(\.text))
    }

    /// One row's value: nil for an empty row, `.failure` for an invalid or
    /// unfinished one.
    static func parseOffset(_ raw: String) -> Result<Int64, OffsetParseError>? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        // A lone sign is a value being typed: no error shown, but not a value
        // either (the desktop's rule), so it neither persists nor launches.
        if trimmed == "-" || trimmed == "+" { return .failure(.incomplete) }
        // `Int64(String)` takes one optional sign and digits only (the
        // desktop editor's /^[-+]?\d+$/).
        guard let ms = Int64(trimmed) else { return .failure(.invalid) }
        guard NanahoCore.offsetInRange(offsetMs: ms) else { return .failure(.invalid) }
        return .success(ms)
    }

    /// A row to flag while typing (an unfinished lone sign is not).
    static func isInvalidOffset(_ raw: String) -> Bool {
        if case .failure(.invalid) = parseOffset(raw) { return true }
        return false
    }

    static func parseOffsetRows(_ rows: [String]) -> [Int64]? {
        var out: [Int64] = []
        for raw in rows {
            switch parseOffset(raw) {
            case nil: continue
            case .failure: return nil
            case let .success(ms): out.append(ms)
            }
        }
        return Array(out.prefix(SessionTimeline.maxOffsets))
    }

    /// Rows for a stored list: one per value, at least two (the editor
    /// opens with two rows, like the desktop editor).
    static func rows(for offsets: [Int64]) -> [OffsetRow] {
        var rows = offsets.prefix(SessionTimeline.maxOffsets).map { OffsetRow(text: String($0)) }
        while rows.count < 2 { rows.append(OffsetRow(text: "")) }
        return rows
    }

    func setAdvancedMode(_ enabled: Bool) {
        guard enabled != advancedModeEnabled else { return }
        if !enabled, !finishOffsetEditing(disableEmpty: false) { return }
        if enabled, offsetRows.isEmpty { offsetRows = Self.rows(for: storedOffsets) }
        advancedModeEnabled = enabled
        offsetsInvalid = false
        storage.set(enabled, forKey: Self.advancedEnabledKey)
    }

    func setOffsetText(id: OffsetRow.ID, _ text: String) {
        guard let i = offsetRows.firstIndex(where: { $0.id == id }), offsetRows[i].text != text else { return }
        offsetRows[i].text = text
        persistOffsetsIfValid()
    }

    /// Adds an empty row (no-op at the limit); returns its id for focus.
    @discardableResult
    func addOffsetRow() -> OffsetRow.ID? {
        guard offsetRows.count < SessionTimeline.maxOffsets else { return nil }
        let row = OffsetRow(text: "")
        offsetRows.append(row)
        return row.id
    }

    func removeOffsetRow(id: OffsetRow.ID) {
        offsetRows.removeAll { $0.id == id }
        persistOffsetsIfValid()
    }

    /// Keep incomplete text while the field is active. On leaving the editor
    /// settle the surviving rows together, preserving their order and identity.
    @discardableResult
    func finishOffsetEditing(disableEmpty: Bool = true) -> Bool {
        guard validateOffsets() else { return false }
        let valid = offsetRows.filter {
            if case .success = Self.parseOffset($0.text) { return true }
            return false
        }
        if valid.count != offsetRows.count { offsetRows = valid }
        persistOffsetsIfValid()
        if disableEmpty, valid.isEmpty, advancedModeEnabled {
            advancedModeEnabled = false
            storage.set(false, forKey: Self.advancedEnabledKey)
        }
        return true
    }

    private func persistOffsetsIfValid() {
        guard let list = parsedOffsets() else {
            offsetsInvalid = offsetRows.contains { Self.isInvalidOffset($0.text) }
            return
        }
        offsetsInvalid = false
        guard list != storedOffsets else { return }
        storedOffsets = list
        storage.set(list, forKey: Self.offsetsKey)
    }

    /// The window size the system last reported for the floating PiP card
    /// (iOS; not persisted, nil until a card has floated this session).
    @Published var pipWindowSize: CGSize?

    /// Offsets actually applied to the timer surface right now: the last
    /// valid list (an invalid row mid-edit keeps the readouts), empty when
    /// advanced mode is off.
    var effectiveOffsets: [Int64] {
        advancedModeEnabled ? storedOffsets : []
    }

    /// The current battle time for the PiP card or the fullscreen view, or
    /// nil with the error surfaced (``invalidInputMessage`` /
    /// ``offsetsInvalid``). Every setting persists on its own edit (an
    /// invalid offset row keeps the stored list); Start stores the battle
    /// time too, so an untouched default (it follows the launch hour) is the
    /// one the next launch shows.
    func commit() -> String? {
        guard let composed = composedBattleTime else {
            // Non-nil is the signal; the view renders the four-locale
            // "invalid_battle_time" catalogue string, never this sentinel
            // (the model has no LocalizationManager on purpose).
            invalidInputMessage = "invalid_battle_time"
            return nil
        }
        // Validate offsets only when advanced mode is on. Otherwise the raw
        // text and the stored list stay as they are, so toggling back on
        // restores the user's values without re-typing.
        if !validateOffsets() || (advancedModeEnabled && parsedOffsets() == nil) {
            offsetsInvalid = true
            invalidInputMessage = nil
            return nil
        }
        offsetsInvalid = false
        invalidInputMessage = nil
        storage.set(composed, forKey: Self.settingsKey)
        return composed
    }

    // MARK: Private

    private static func formatZoneLabel(_ zone: TimeZone, offsetSeconds: Int) -> String {
        let totalMinutes = offsetSeconds / 60
        let sign = totalMinutes >= 0 ? "+" : "-"
        let hours = abs(totalMinutes) / 60
        let minutes = abs(totalMinutes) % 60
        return String(format: "%@ • UTC%@%02d:%02d", zone.identifier, sign, hours, minutes)
    }
}

/// One row of the offset editor. The id is stable for the row's life (focus,
/// removal, list animation); text is the raw input.
struct OffsetRow: Identifiable, Equatable {
    private static var nextId = 0
    let id: Int
    var text: String

    init(text: String) {
        Self.nextId += 1
        id = Self.nextId
        self.text = text
    }
}

enum OffsetParseError: Error {
    case invalid
    /// A lone sign: still being typed.
    case incomplete
}
