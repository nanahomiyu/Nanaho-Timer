import SwiftUI

/// Entry point for Nanaho Timer on iOS / iPadOS.
///
/// The Swift type is deliberately still named ``AllBTimerApp`` so the
/// Xcode target and bundle identifier do not have to be changed. The
/// user-facing product name is declared via ``CFBundleDisplayName`` +
/// ``Localizable.strings`` per language.
@main
struct AllBTimerApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
