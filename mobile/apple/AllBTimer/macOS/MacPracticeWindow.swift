import AppKit
import Combine
import SwiftUI

/// One resizable native stage. Neither the setup window nor the floating
/// battle overlay changes ownership or position while practice is open.
@MainActor
enum PracticePresenter {
    private static var window: MacPracticeWindow?

    static func present(model: TimerAppModel) {
        if window == nil {
            let next = MacPracticeWindow(model: model)
            if let room = NSScreen.main?.visibleFrame.size {
                let size = NSSize(width: min(next.frame.width, room.width), height: min(next.frame.height, room.height))
                next.setFrame(NSRect(origin: next.frame.origin, size: size), display: false)
            }
            next.center()
            next.onClose = { window = nil }
            window = next
        }
        window?.makeKeyAndOrderFront(nil)
    }
}

private final class PracticeScreensHost: NSHostingView<PracticeScreensView> {
    var playing = false
    override func hitTest(_ point: NSPoint) -> NSView? {
        playing ? nil : (super.hitTest(point) ?? self)
    }
}

/// The HOME box's view: a press counts even when it is what brings the window forward.
private final class PracticeBoxView: NSHostingView<PracticeHomeBox> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

class MacPracticeWindow: NSWindow, NSWindowDelegate {
    /// The setup screen can stay visible beside the round, including its HOME box.
    static let roundActive = CurrentValueSubject<Bool, Never>(false)
    let controller: PracticeController
    var onClose: (() -> Void)?
    private var subscriptions = Set<AnyCancellable>()
    private var back: PracticeBackSwipe?
    private var swipe = PracticeSwipeStart()

    static let defaultSize = CGSize(width: 1080, height: 680)

    static func initialContentSize(visibleFrame: NSRect?) -> CGSize {
        guard let visibleFrame else { return defaultSize }
        let width = min(defaultSize.width, max(820, floor(visibleFrame.width)))
        // Leave ~40 pt for the titled window chrome so the full frame fits visibleFrame.
        let height = min(defaultSize.height, max(440, floor(visibleFrame.height - 40)))
        return CGSize(width: width, height: height)
    }

    init(model: TimerAppModel, store: PracticeStore = PracticeStore()) {
        controller = PracticeController(model: model, store: store)
        let size = Self.initialContentSize(visibleFrame: NSScreen.main?.visibleFrame)
        super.init(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false
        )
        delegate = self
        isReleasedWhenClosed = false
        isRestorable = false
        tabbingMode = .disallowed
        contentMinSize = CGSize(width: 820, height: 440)
        backgroundColor = NSColor(cgColor: PracticeArt.night) ?? .black
        let stage = controller.stage
        stage.setAccessibilityElement(true)
        stage.setAccessibilityRole(.group)
        stage.boxHost.addSubview(PracticeBoxView(rootView: PracticeHomeBox(box: stage.boxHost.state)))
        let screens = PracticeScreensHost(rootView: PracticeScreensView(controller: controller))
        screens.sizingOptions = []
        let container = NSView()
        container.wantsLayer = true
        contentView = container
        for view in [stage, screens] as [NSView] {
            view.frame = container.bounds
            view.autoresizingMask = [.width, .height]
            container.addSubview(view)
        }
        screens.wantsLayer = true
        back = screens.layer.map { PracticeBackSwipe(page: $0, controller: controller) }
        controller.onFinish = { [weak self] in self?.close() }
        controller.$screen.combineLatest(controller.$homeBox, controller.$portrait)
            .sink { [weak self, weak screens, weak stage] screen, box, portrait in
                let active = screen == .playing
                if Self.roundActive.value != active { Self.roundActive.send(active) }
                // The pages follow the theme, the scene's title bar is dark.
                self?.appearance = active ? NSAppearance(named: .darkAqua) : nil
                // The landscape message (a window taller than wide) takes the clicks.
                let playing = screen == .playing && !portrait
                screens?.playing = playing
                guard let screens, let stage else { return }
                // A transparent full-window sibling still exposes its buttons
                // to VoiceOver. Publish only the active subtree.
                self?.contentView?.setAccessibilityChildren(playing ? [box ? stage.boxHost : stage] : [screens])
                if playing && !box { self?.makeFirstResponder(nil) }
            }
            .store(in: &subscriptions)
        // An answer that goes on gives the focus back to HOME, once it takes presses again.
        controller.$homeBox.removeDuplicates().dropFirst().filter { !$0 }.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.focusHome() }
            .store(in: &subscriptions)
        let localization = LocalizationManager.shared
        title = localization.t("practice_title")
        stage.setAccessibilityLabel(title)
        localization.$locale.dropFirst().receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                title = localization.t("practice_title")
                controller.stage.setAccessibilityLabel(title)
                controller.touchSettings()
            }
            .store(in: &subscriptions)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)
            .sink { [weak self] _ in self?.controller.onBackground() }
            .store(in: &subscriptions)
    }

    private func focusHome() {
        guard controller.screen == .playing, !controller.homeBox, controller.stage.inputEnabled,
              KeyNavigation.shared.on || NSWorkspace.shared.isVoiceOverEnabled else { return }
        makeFirstResponder(controller.stage.homeButton)
        NSAccessibility.post(element: controller.stage.homeButton, notification: .focusedUIElementChanged)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        // The setup window can edit the same team window and calibration.
        if controller.screen == .home { controller.touchSettings() }
    }

    func windowDidResignKey(_ notification: Notification) { controller.onBackground() }
    func windowWillMiniaturize(_ notification: Notification) { controller.onBackground() }

    func windowWillClose(_ notification: Notification) {
        controller.onBackground()
        subscriptions.removeAll()
        if Self.roundActive.value { Self.roundActive.send(false) }
        onClose?()
    }

    /// Window-local, before AppKit key interpretation. No process-wide
    /// shortcut monitor or key equivalent competes with the setup fields.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, isKeyWindow, handleKey(event) { return }
        if event.type == .scrollWheel, startsBack(event) { return trackBack(event) }
        super.sendEvent(event)
    }

    /// Only the window in front goes back, and nothing it asks or that asks over it is up.
    var takesBack: Bool { isKeyWindow && attachedSheet == nil && NSApp.modalWindow == nil }

    /// Two fingers to the right on a page, where the system lets them swipe between pages.
    var swipesPages: Bool { NSEvent.isSwipeTrackingFromScrollEventsEnabled }

    private func startsBack(_ event: NSEvent) -> Bool {
        if event.phase == .began { swipe = PracticeSwipeStart() }
        guard event.phase == .began || event.phase == .changed, swipesPages, takesBack, controller.mayStepBack else { return false }
        return swipe.goesBack(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY)
    }

    private func trackBack(_ event: NSEvent) {
        guard let back, let gesture = back.begin() else { return }
        trackSwipe(event) { [weak self] amount, done in
            guard let self else { return }
            let width = contentView?.bounds.width ?? 0
            back.follow(gesture, amount * width)
            if done { back.release(gesture, goes: amount >= 1, width: width) }
        }
    }

    /// `moved`: 0 the page in its place, 1 off the window. The system runs it to either end
    /// once the fingers are up, and then says so.
    func trackSwipe(_ event: NSEvent, _ moved: @escaping @MainActor (CGFloat, Bool) -> Void) {
        event.trackSwipeEvent(options: [.lockDirection, .clampGestureAmount], dampenAmountThresholdMin: 0, max: 1) { amount, _, done, _ in
            MainActor.assumeIsolated { moved(amount, done) }
        }
    }

    /// The same with three fingers, where the system is set so.
    override func swipe(with event: NSEvent) {
        guard event.deltaX > 0, takesBack, controller.mayStepBack else { return super.swipe(with: event) }
        guard let back, let gesture = back.begin() else { return }
        back.release(gesture, goes: true, width: contentView?.bounds.width ?? 0)
    }

    /// The card key's digit: the physical top-row or keypad 1-5 on any layout (AZERTY types
    /// & e " ' ( there, JIS kana ぬ ふ あ う え), else the typed digit.
    static func cardDigit(_ event: NSEvent) -> Int? {
        if let i = [18, 19, 20, 21, 23].firstIndex(of: event.keyCode) ?? [83, 84, 85, 86, 87].firstIndex(of: event.keyCode) {
            return i + 1
        }
        return event.charactersIgnoringModifiers.flatMap { Int($0) }
    }

    func handleKey(_ event: NSEvent) -> Bool {
        guard attachedSheet == nil, !(firstResponder is NSText), !(firstResponder is NSTextField) else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers == .command, event.charactersIgnoringModifiers == "[" {
            if !event.isARepeat { controller.stepBack() }
            return true
        }
        guard modifiers.isEmpty else { return false }
        if event.keyCode == 53 {
            guard !event.isARepeat, !controller.stepBack() else { return true }
            if controller.homeBox { controller.resumeRound() } else { controller.homeKeyed() }
            return true
        }
        guard controller.screen == .playing, !controller.homeBox, controller.stage.inputEnabled,
              let digit = Self.cardDigit(event), (1...PracticeScene.handSize).contains(digit) else { return false }
        if !event.isARepeat { controller.stage.onCardDown?(digit - 1, event.timestamp) }
        return true
    }
}
