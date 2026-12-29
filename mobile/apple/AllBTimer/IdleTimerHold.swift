#if os(iOS)
import UIKit

/// UIKit's idle timer is process-wide, even with multiple scenes.
@MainActor
final class IdleTimerHold {
    struct Token: Hashable, Sendable { fileprivate let id = UUID() }
    static let shared = IdleTimerHold(
        read: { UIApplication.shared.isIdleTimerDisabled },
        write: { UIApplication.shared.isIdleTimerDisabled = $0 }
    )

    private let read: () -> Bool
    private let write: (Bool) -> Void
    private var owners = Set<Token>()
    private var previous = false

    init(read: @escaping () -> Bool, write: @escaping (Bool) -> Void) {
        self.read = read
        self.write = write
    }

    func acquire() -> Token {
        let token = Token()
        if owners.isEmpty {
            previous = read()
            write(true)
        }
        owners.insert(token)
        return token
    }

    func release(_ token: Token) {
        guard owners.remove(token) != nil, owners.isEmpty else { return }
        write(previous)
    }
}
#endif
