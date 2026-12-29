import Combine
import Foundation

/// Nanaho's three settings, persisted beside the timer
/// settings: shown (the header button), her voice (the bubble toggle) and the topics
/// whose intro she has given. Absent keys: shown, voice on, nothing seen; only an
/// explicit false hides. One store for the header button and her corner.
@MainActor
final class MascotSettings: ObservableObject {
    static let shared = MascotSettings(storage: AppDefaults.store)

    static let shownKey = "allbtimer.apple.mascot-shown.v1"
    static let voiceKey = "allbtimer.apple.mascot-voice.v1"
    static let seenKey = "allbtimer.apple.mascot-seen.v1"

    @Published private(set) var shown: Bool
    @Published private(set) var voice: Bool
    private(set) var seen: Set<MascotTopic>
    /// The setup screen's open editor (what covers her is ``MascotCover``'s to say).
    let editor = CurrentValueSubject<SetupEditor?, Never>(nil)
    private let storage: UserDefaults

    init(storage: UserDefaults) {
        self.storage = storage
        shown = storage.object(forKey: Self.shownKey) as? Bool != false
        voice = storage.object(forKey: Self.voiceKey) as? Bool != false
        seen = Set((storage.array(forKey: Self.seenKey) as? [String] ?? []).compactMap(MascotTopic.init(rawValue:)))
    }

    func setShown(_ on: Bool) {
        guard on != shown else { return }
        shown = on
        storage.set(on, forKey: Self.shownKey)
    }

    func setVoice(_ on: Bool) {
        guard on != voice else { return }
        voice = on
        storage.set(on, forKey: Self.voiceKey)
    }

    /// Marks a topic's intro given (it never repeats, even after a restart).
    func markSeen(_ topic: MascotTopic) {
        guard seen.insert(topic).inserted else { return }
        storage.set(MascotTopic.allCases.filter(seen.contains).map(\.rawValue), forKey: Self.seenKey)
    }
}

/// The corner keeps listening while a resize releases the renderer or its assets load.
/// No view observes these edits. The director spends the first topic on its next free wake.
@MainActor
final class MascotIntroQueue: ObservableObject {
    private var subscriptions = Set<AnyCancellable>()
    private var pending: [MascotTopic] = [] {
        didSet { if pending.first != oldValue.first { next.send(pending.first) } }
    }
    let next = CurrentValueSubject<MascotTopic?, Never>(nil)

    func observe(_ model: TimerAppModel, settings: MascotSettings) {
        guard subscriptions.isEmpty else { return }
        MascotTopic.uses(of: model, clock: .shared)
            .sink { [weak self, weak settings, weak model] topic in
                guard let self, let settings, settings.shown, model?.wizard == nil,
                      !settings.seen.contains(topic), !pending.contains(topic) else { return }
                pending.append(topic)
            }.store(in: &subscriptions)
        model.$advancedModeEnabled.filter { !$0 }.sink { [weak self] _ in
            self?.remove(.advanced)
        }.store(in: &subscriptions)
        model.$showMs.filter { $0 }.sink { [weak self] _ in
            self?.remove(.showMs)
        }.store(in: &subscriptions)
        settings.$shown.filter { !$0 }.sink { [weak self] _ in
            self?.pending.removeAll()
        }.store(in: &subscriptions)
    }

    /// Her line about a Re-sync asks to wait for it: only while one runs. Too late it is dropped
    /// and stays due for the next one.
    var resyncing: () -> Bool = { SharedRemoteClock.shared.isResyncing }
    func inTime(_ topic: MascotTopic) -> Bool {
        guard topic == .resync, !resyncing() else { return true }
        remove(topic)
        return false
    }

    func remove(_ topic: MascotTopic) {
        pending.removeAll { $0 == topic }
    }
}

extension MascotTopic {
    @MainActor private static var editedElsewhere = false

    /// Runs an edit made outside the setup screen and its sheets (the overlay's menu, a practice
    /// report): she does not introduce it.
    @MainActor
    static func elsewhere(_ edit: () -> Void) {
        editedElsewhere = true
        edit()
        editedElsewhere = false
    }

    /**
     * The user's own edits of each topic's settings, read from the setup model's
     * published state (no hook in the model: its first values and loads are dropped,
     * only later changes count). Two switches count one way only: show-ms when the
     * user turns it OFF (her intro explains the compact readout) and advanced mode
     * when the user turns it ON (or edits the offsets, their layout or tags); the
     * other direction says nothing. Re-sync is the user's press only
     * (``SharedRemoteClock/manualResyncs``): the rounds the clock starts itself (a
     * resume from HOLDOVER, a Sync Region change) are not uses.
     */
    @MainActor
    static func uses(of model: TimerAppModel, clock: SharedRemoteClock) -> AnyPublisher<MascotTopic, Never> {
        uses(of: model, resyncs: clock.manualResyncs.eraseToAnyPublisher())
    }

    @MainActor
    static func uses(of model: TimerAppModel, resyncs: AnyPublisher<Void, Never>) -> AnyPublisher<MascotTopic, Never> {
        func on<V: Equatable>(_ p: Published<V>.Publisher, _ topic: MascotTopic) -> AnyPublisher<MascotTopic, Never> {
            p.removeDuplicates().dropFirst().map { _ in topic }.eraseToAnyPublisher()
        }
        // `@Published` emits the new value (in willSet): filter on it, never on the model.
        func turned(_ p: Published<Bool>.Publisher, to value: Bool, _ topic: MascotTopic) -> AnyPublisher<MascotTopic, Never> {
            p.removeDuplicates().dropFirst().filter { $0 == value }.map { _ in topic }.eraseToAnyPublisher()
        }
        // Dismissing Offsets also trims empty draft rows. Only changed values count.
        let offsets = model.$offsetRows
            .compactMap { TimerAppModel.parseOffsetRows($0.map(\.text)) }
            .removeDuplicates().dropFirst().map { _ in MascotTopic.advanced }
        let advancedEdits = Publishers.Merge3(offsets, on(model.$pipOffsetLayout, .advanced), on(model.$offsetTags, .advanced))
            .filter { [weak model] _ in model?.advancedModeEnabled == true }
            .eraseToAnyPublisher()
        let all: [AnyPublisher<MascotTopic, Never>] = [
            on(model.$battle, .battleTime),
            on(model.$pipFrameRate, .fps),
            turned(model.$showMs, to: false, .showMs),
            turned(model.$advancedModeEnabled, to: true, .advanced),
            advancedEdits,
            on(model.$overlayScalePercent, .size), on(model.$pipSizeOverride, .size), on(model.$pipOffsetScale, .size),
            on(model.$pipLook, .look), on(model.$fullscreenLook, .look), on(model.$overlayLook, .look),
            on(model.$rhythm, .rhythm),
            on(model.$syncRegion, .region),
            on(model.$calibrationMs, .calibration),
            resyncs.map { MascotTopic.resync }.eraseToAnyPublisher(),
        ]
        return Publishers.MergeMany(all).filter { _ in !editedElsewhere }.eraseToAnyPublisher()
    }
}
