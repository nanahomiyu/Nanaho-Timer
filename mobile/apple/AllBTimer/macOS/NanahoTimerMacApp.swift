import SwiftUI

/// Entry point for Nanaho Timer on macOS.
///
/// The macOS build shares the entire setup screen (``ContentView``) and the
/// full sync / timer model with the iOS app. The only product difference is
/// the live surface: instead of iOS Picture-in-Picture it shows a clean
/// always-on-top floating overlay window (``MacOverlayController``), mirroring
/// the Windows overlay. The iOS-only `@main` (``AllBTimerApp``), the PiP
/// pipeline, and the second-iPad fullscreen view are excluded from this
/// target in `project.yml`.
///
/// Built against the macOS 26 SDK (Liquid Glass) with a backward-compatible
/// deployment target: the shared `AdaptiveGlass` / `GlassStyles` helpers gate
/// `.glassEffect(...)` behind `#available(macOS 26, *)` and fall back to
/// `.ultraThinMaterial` on older macOS, so one binary renders correctly from
/// the deployment floor through macOS 26.
@main
struct NanahoTimerMacApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                // The shared setup column caps its own content at 640 pt; give
                // the host window a comfortable default that shows the whole
                // setup column on first launch (header → tiles → setup card →
                // status → action buttons → calibration → footer) so the user
                // never has to hand-resize to see the controls. The previous
                // 760 pt ideal opened shorter than the content, forcing a
                // manual drag. SwiftUI clamps the ideal to the screen's visible
                // frame, so on smaller displays the ScrollView still handles the
                // overflow gracefully.
                .frame(minWidth: 480, idealWidth: 600, minHeight: 560, idealHeight: 1000)
        }
        .windowResizability(.contentMinSize)
        .commands {
            // A single setup window is all this utility needs; drop the
            // default Cmd-N "New Window" so the user can't spawn duplicate
            // setup screens (the clock + overlay are app-wide singletons).
            CommandGroup(replacing: .newItem) {}
        }
    }
}
