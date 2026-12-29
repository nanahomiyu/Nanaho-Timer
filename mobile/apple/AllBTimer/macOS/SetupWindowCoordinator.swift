import AppKit
import Combine
import SwiftUI

/// Owns the setup session and its commands independently of any one window.
@MainActor
final class SetupWindowCoordinator: NSObject, NSApplicationDelegate {
    let model: TimerAppModel
    private(set) weak var window: NSWindow?
    private var opener: (() -> Void)?
    private var opening = false
    private var openGeneration: UInt64 = 0
    private var openTimeoutWork: DispatchWorkItem?
    /// Safety reset if `openWindow` produces no window registration.
    var openTimeoutInterval: TimeInterval = 1.0
    private var pendingGuide = false
    private var closing: AnyCancellable?
    private var updates: AnyCancellable?
    private var previous: MacOverlayInputs?

    override convenience init() {
        let model = TimerAppModel()
        if !MascotAssets.underTests { model.autoOpenWizard() }
        self.init(model: model)
    }

    init(model: TimerAppModel) {
        self.model = model
        super.init()
    }

    deinit {
        openTimeoutWork?.cancel()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        MacOverlayController.shared.commands = self
        // Both publishers announce before assignment. Read the coherent value
        // on the next main turn, including when setup has been closed.
        updates = model.objectWillChange.merge(with: model.draftChanges)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.refresh() }
    }

    private func refresh() {
        let inputs = MacOverlayInputs(model, previousTime: previous?.battleTime)
        guard inputs != previous else { return }
        if inputs.battleTime != previous?.battleTime || inputs.zone != previous?.zone {
            OrdersTrackerController.shared.update(battleTime: inputs.battleTime, timeZoneId: inputs.zone)
        }
        previous = inputs
        guard let time = inputs.battleTime else { return }
        MacOverlayController.shared.refresh(
            battleTime: time, timeZoneId: inputs.zone, offsetsMs: inputs.offsets,
            showMs: inputs.showMs, frameRate: inputs.rate, scalePercent: inputs.scale,
            look: inputs.look, offsetLayout: inputs.layout, offsetTags: inputs.tags, rhythm: inputs.rhythm
        )
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSetup()
        return false
    }

    func installOpener(_ open: @escaping () -> Void) { opener = open }

    func register(_ candidate: NSWindow) {
        if let window {
            if window !== candidate {
                candidate.close()
                present(window)
            }
            return
        }
        window = candidate
        MascotCover.shared.setup = candidate
        closing = NotificationCenter.default.publisher(for: NSWindow.willCloseNotification, object: candidate)
            .sink { [weak self] _ in
                self?.window = nil
                self?.closing = nil
            }
        if opening {
            opening = false
            cancelOpenTimeout()
            present(candidate)
        } else {
            cancelOpenTimeout()
        }
    }

    func showSetup(guide: Bool = false) {
        pendingGuide = pendingGuide || guide
        if let window { present(window); return }
        guard !opening, let opener else { return }
        opening = true
        armOpenTimeout()
        opener()
    }

    private func armOpenTimeout() {
        cancelOpenTimeout()
        let generation = openGeneration
        let delay = max(0, openTimeoutInterval)
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.openGeneration == generation, self.opening, self.window == nil else { return }
                self.openTimeoutWork = nil
                self.opening = false
            }
        }
        openTimeoutWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func cancelOpenTimeout() {
        openGeneration &+= 1
        openTimeoutWork?.cancel()
        openTimeoutWork = nil
    }

    var activateApplication: () -> Void = {
        NSApp.unhide(nil)
        if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
    }

    private func present(_ window: NSWindow) {
        activateApplication()
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        guard pendingGuide else { return }
        pendingGuide = false
        guard window.attachedSheet == nil, MascotSettings.shared.editor.value == nil,
              model.wizard == nil else { return }
        model.openWizard()
    }

    @objc func showFromPanel() { showSetup() }

    @objc func showOrders() {
        guard OrdersTrackerController.isAvailable else { return }
        guard let time = model.commitForLaunch() else {
            showSetup()
            return
        }
        OrdersTrackerController.shared.show(battleTime: time, timeZoneId: model.timeZoneId)
    }

    @objc func resize(_ item: NSMenuItem) {
        let value = item.tag == 0 ? TimerAppModel.overlayScaleDefault : model.effectiveOverlayScale + item.tag
        model.settleDraft()
        MascotTopic.elsewhere { model.setOverlayScale(value) }
        MacOverlayController.shared.updateScale(model.overlayScalePercent)
    }

    @objc func toggleLock() { MacOverlayLock.shared.on.toggle() }

    @objc func resetPlace() { MacOverlayPlace.reset() }

    @objc func stop() { MacOverlayController.shared.hide() }

    func panelMenu(trackerAvailable: Bool = OrdersTrackerController.isAvailable) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let t = LocalizationManager.shared.t
        func add(_ title: String, _ action: Selector, tag: Int = 0, enabled: Bool = true) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.tag = tag
            item.isEnabled = enabled
            menu.addItem(item)
        }
        add(t("mac_show_setup"), #selector(showFromPanel))
        add(t("position_lock_label"), #selector(toggleLock))
        menu.items.last?.state = MacOverlayLock.shared.on ? .on : .off
        let scale = model.effectiveOverlayScale
        let step = TimerAppModel.overlayScaleStep
        add("\(t("overlay_size_label"))  \(scale)%", #selector(resize(_:)), enabled: false)
        add("−\(step)%", #selector(resize(_:)), tag: -step, enabled: scale > TimerAppModel.overlayScaleMin)
        add("+\(step)%", #selector(resize(_:)), tag: step, enabled: scale < TimerAppModel.overlayScaleMax)
        add(t("overlay_size_reset"), #selector(resize(_:)), enabled: scale != TimerAppModel.overlayScaleDefault)
        add(t("position_reset"), #selector(resetPlace), enabled: MacOverlayPlace.load() != nil)
        if trackerAvailable { add(t("menu_order_tracker"), #selector(showOrders)) }
        add(t("stop_overlay"), #selector(stop))
        return menu
    }
}

struct MacOverlayInputs: Equatable {
    let battleTime: String?
    let zone: String
    let offsets: [Int64]
    let showMs: Bool
    let rate: PiPFrameRate
    let scale: Int
    let look: Customization.SurfaceLook
    let layout: PiPOffsetLayout
    let tags: Int
    let rhythm: [Int32]

    @MainActor init(_ model: TimerAppModel, previousTime: String?) {
        battleTime = model.composedBattleTime ?? previousTime
        zone = model.timeZoneId
        offsets = model.effectiveOffsets
        showMs = model.showMs
        rate = model.pipFrameRate
        scale = model.effectiveOverlayScale
        look = model.effectiveLook(for: .overlay)
        layout = model.pipOffsetLayout
        tags = model.offsetTags
        rhythm = model.effectiveRhythm
    }
}

struct SetupWindowRegistration: NSViewRepresentable {
    let coordinator: SetupWindowCoordinator
    @Environment(\.openWindow) private var openWindow

    func makeNSView(context: Context) -> Probe {
        let view = Probe()
        view.coordinator = coordinator
        return view
    }

    func updateNSView(_ view: Probe, context: Context) {
        coordinator.installOpener { [openWindow] in openWindow(id: "setup") }
    }

    final class Probe: NSView {
        weak var coordinator: SetupWindowCoordinator?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in
                guard let self, let window else { return }
                coordinator?.register(window)
            }
        }
    }
}
