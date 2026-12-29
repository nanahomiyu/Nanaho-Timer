#if os(iOS)
import UIKit

/// App lifetime, independent of SwiftUI display demand. Only an unambiguously
/// backgrounded process with no live owner may park its network worker.
@MainActor
final class ClockUse {
    struct Token: Hashable, Sendable { fileprivate let id = UUID() }
    typealias Schedule = (Int, @escaping @MainActor () -> Void) -> () -> Void

    private let background: @MainActor () -> Bool
    private let schedule: Schedule
    private let park: () -> Void
    private let awake: () -> Void
    private let center: NotificationCenter
    private var observers: [NSObjectProtocol] = []
    private var owners = Set<Token>()
    private var cancel: (() -> Void)?
    private var generation: UInt64 = 0
    private var foregroundWoke = false
    private(set) var parked = false
    var count: Int { owners.count }

    init(
        background: @escaping @MainActor () -> Bool = {
            let app = UIApplication.shared
            return ClockUse.isBackground(app.applicationState, scenes: app.connectedScenes.map { $0.activationState })
        },
        schedule: @escaping Schedule = { ms, callback in
            let work = DispatchWorkItem { MainActor.assumeIsolated { callback() } }
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(ms), execute: work)
            return { work.cancel() }
        },
        center: NotificationCenter = .default,
        park: @escaping () -> Void,
        awake: @escaping () -> Void
    ) {
        self.background = background
        self.schedule = schedule
        self.center = center
        self.park = park
        self.awake = awake
    }

    static func isBackground(_ app: UIApplication.State, scenes: [UIScene.ActivationState]) -> Bool {
        app == .background && scenes.allSatisfy { $0 == .background }
    }

    func observe() {
        guard observers.isEmpty else { return }
        for name in [UIApplication.didEnterBackgroundNotification, UIApplication.willEnterForegroundNotification,
                     UIApplication.didBecomeActiveNotification, UIScene.willEnterForegroundNotification,
                     UIScene.didActivateNotification, UIScene.didEnterBackgroundNotification,
                     UIScene.willConnectNotification, UIScene.willDeactivateNotification,
                     UIScene.didDisconnectNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if name == UIApplication.willEnterForegroundNotification {
                        self?.foreground()
                    } else if name == UIScene.willEnterForegroundNotification {
                        self?.sceneForeground()
                    } else if name == UIApplication.didBecomeActiveNotification {
                        self?.becameActive()
                    } else if name == UIApplication.didEnterBackgroundNotification ||
                                name == UIScene.didEnterBackgroundNotification || name == UIScene.didDisconnectNotification {
                        self?.reconcile()
                    } else {
                        self?.run()
                    }
                }
            })
        }
        reconcile()
    }

    nonisolated deinit {
        for observer in observers { center.removeObserver(observer) }
    }

    func acquire() -> Token {
        let token = Token()
        owners.insert(token)
        run()
        return token
    }

    func release(_ token: Token) {
        guard owners.remove(token) != nil else { return }
        reconcile()
    }

    func foreground() {
        if foregroundWoke {
            foregroundWoke = false
            run()
            return
        }
        // Even an already running PiP needs the sleep and stale-path check.
        run(checkAwake: true)
    }

    private func sceneForeground() {
        if parked { foregroundWoke = true }
        run()
    }

    private func becameActive() {
        foregroundWoke = false
        run()
    }

    private func run(checkAwake: Bool = false) {
        generation &+= 1
        cancel?()
        cancel = nil
        guard parked || checkAwake else { return }
        parked = false
        awake()
    }

    func reconcile() {
        let inBackground = background()
        if inBackground { foregroundWoke = false }
        guard owners.isEmpty, inBackground else { return run() }
        guard !parked, cancel == nil else { return }
        generation &+= 1
        cancel = schedule(10_000) { [weak self, generation] in
            guard let self, self.generation == generation else { return }
            self.cancel = nil
            // The process may have been suspended for the whole grace period.
            guard self.owners.isEmpty, self.background(), !self.parked else { return }
            self.parked = true
            self.park()
        }
    }
}
#endif
