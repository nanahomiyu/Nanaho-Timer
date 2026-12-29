import Foundation

/// The one preferences store every setting reads and writes: the theme, the
/// language, the setup model, Nanaho's settings, the warm-start cache, practice
/// and the order tracker. Only this store accesses `UserDefaults.standard`.
///
/// XCTest can share the app's bundle ID and therefore its preferences.
/// Use a separate domain, cleared at host startup, to protect the user's
/// settings and start from predictable defaults.
enum AppDefaults {
    /// The unit tests' host process (XCTest sets this for a hosted test bundle).
    /// Debug only: a Release app that inherits the variable stays the app.
    #if DEBUG
    static let underTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    #else
    static let underTests = false
    #endif

    static let store: UserDefaults = {
        #if DEBUG
        if underTests { return unitTestStore() }
        #endif
        return .standard
    }()

    #if DEBUG
    /// A literal name, never derived from the bundle id: emptying it can only ever
    /// touch this domain.
    static let unitTestSuite = "com.nanahotimer.unit-tests"

    private static func unitTestStore() -> UserDefaults {
        // nil only for the app's own id or the global domain; `.standard` would be
        // exactly the leak this store exists to stop.
        guard let store = UserDefaults(suiteName: unitTestSuite) else {
            preconditionFailure("no \(unitTestSuite) defaults")
        }
        // No `register(defaults:)`: the registration domain is process-wide, so
        // every other store would answer it too.
        store.removePersistentDomain(forName: unitTestSuite)
        return store
    }
    #endif
}
