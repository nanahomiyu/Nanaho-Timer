import SwiftUI

/// Entry point for Nanaho Timer on macOS.
///
/// The setup screen (``ContentView``), sync and timer model are the iOS app's;
/// the live surface is an always-on-top overlay (``MacOverlayController``).
/// ``SetupWindowCoordinator`` keeps the session while the window is closed, so
/// the overlay runs on and the Dock icon brings the setup window back.
@main
struct NanahoTimerMacApp: App {
    @NSApplicationDelegateAdaptor(SetupWindowCoordinator.self) private var setup
    @ObservedObject private var localization = LocalizationManager.shared
    @ObservedObject private var lock = MacOverlayLock.shared
    @ObservedObject private var placed = MacOverlayPlaced.shared

    var body: some Scene {
        WindowGroup(id: "setup") {
            ContentView(model: setup.model)
                .frame(minWidth: 480, idealWidth: 600, minHeight: 560, idealHeight: 1000)
                .modifier(OpenTitleBar())
                .background(SetupWindowRegistration(coordinator: setup).frame(width: 0, height: 0))
        }
        .windowResizability(.contentMinSize)
        .commands {
            // One setup window: the clock and the overlay are app-wide.
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .windowArrangement) {
                Button(localization.t("mac_show_setup")) { setup.showSetup() }
                    .keyboardShortcut("0", modifiers: .command)
                Toggle(localization.t("position_lock_label"), isOn: $lock.on)
                Button(localization.t("position_reset")) { setup.resetPlace() }
                    .disabled(!placed.saved)
            }
            CommandGroup(replacing: .help) {
                Button(localization.t("wizard_reopen")) { setup.showSetup(guide: true) }
            }
        }
    }
}

/// The page's own sky runs up behind the window buttons; its header already
/// names the app. The window keeps its title for the Window menu and VoiceOver.
private struct OpenTitleBar: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content
                .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
                .toolbar(removing: .title)
        } else {
            content
        }
    }
}
