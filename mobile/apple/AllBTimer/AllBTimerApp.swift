import SwiftUI
#if os(iOS)
import UIKit

/// App delegate providing process-level orientation locking so Battle Practice
/// reliably rotates into and stays in landscape on iPhone even when Info.plist
/// supports both portrait and landscape for the setup screen.
final class AllBTimerAppDelegate: NSObject, UIApplicationDelegate {
    @MainActor static var orientationLock: UIInterfaceOrientationMask = .all

    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        MainActor.assumeIsolated { Self.orientationLock }
    }
}
#endif

/// Entry point for Nanaho Timer on iOS / iPadOS.
///
/// The Swift type is deliberately still named ``AllBTimerApp`` so the
/// Xcode target and bundle identifier do not have to be changed. The
/// user-facing product name is declared via ``CFBundleDisplayName`` +
/// ``InfoPlist.strings`` per language.
@main
struct AllBTimerApp: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor(AllBTimerAppDelegate.self) private var appDelegate
    #endif
    /// The setup screen's model, created here so Nanaho's corner can follow its edits.
    private let model: TimerAppModel

    init() {
        let model = TimerAppModel()
        // First launch of this version: the setup wizard is open from the first frame
        // (her corner never comes up, nor greets, under it). Never in the unit tests' host.
        if !MascotAssets.underTests { model.autoOpenWizard() }
        self.model = model
    }

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
        }
    }
}
