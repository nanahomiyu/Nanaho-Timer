#if os(macOS)
import AppKit
import Combine
import ColorSync
import QuartzCore
import SwiftUI

/// macOS-only live-timer surface: a clean always-on-top floating overlay
/// window, the desktop analogue of the Windows overlay and the replacement
/// for the iOS Picture-in-Picture card.
///
/// Architecture mirrors the iOS PiP pipeline's separation of concerns without
/// any of its plumbing (no `AVSampleBufferDisplayLayer`, no `CVPixelBuffer` -
/// macOS can simply host a borderless SwiftUI panel over everything):
///
/// * ``MacOverlayModel`` self-drives the timer text at the user's frame-rate
///   cap (``PiPFrameRate``) on the frame grid of the single
///   ``SharedRemoteClock`` (contracts section 9), reading the clock directly
///   at each wake. It only republishes when the text actually changes, so a
///   capped rate genuinely throttles redraws.
/// * ``MacOverlayContentView`` renders the dark rounded card.
/// * ``MacOverlayController`` owns the floating ``NSPanel`` and keeps it
///   hugging the timer text (re-fitting only when the digit count changes,
///   anchored top-centre like the Android `TOP | CENTER_HORIZONTAL` overlay).
@MainActor
final class MacOverlayController: ObservableObject {
    static let shared = MacOverlayController()

    /// Whether the overlay is up (shown and not hidden). Published so the
    /// setup window stops its own live text while the overlay is the timer
    /// and the window is not key (``LiveClock.setupRate``).
    @Published private(set) var isShowing = false

    private let model = MacOverlayModel()
    var commands: SetupWindowCoordinator?
    #if DEBUG
    private(set) var panelOrders = 0
    #endif
    private var panel: NSPanel?

    /// The display the timer floats on (the main one before it has).
    var screenSize: CGSize { (panel?.screen ?? NSScreen.main)?.frame.size ?? .zero }
    private var hostingView: MacOverlayHost?
    /// The panel's re-fit around its kept top-centre anchor.
    private var fit: OverlayPanelFit?

    private init() {
        // Re-fit the panel synchronously inside a zero-duration transaction
        // whenever card dimensions change (digit count, show-ms, scale, look,
        // offsets, aids) so the hosting view and panel frame commit together
        // on the same compositor frame with zero jiggle.
        model.onLayoutChange = { [weak self] in
            self?.refitPanel()
        }
        observePlace()
        lockObserver = MacOverlayLock.shared.$on.sink { [weak self] in self?.lock($0) }
        coverObserver = MacPracticeWindow.roundActive.removeDuplicates().sink { [weak self] in self?.cover($0) }
        // Reduce Motion changes the rhythm aids' room in the card: the panel
        // owns its size, so it re-fits here too.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main,
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refitPanel() }
        }
    }

    /// Show the overlay with the committed battle time and the
    /// current display settings. Calibration is already folded into
    /// ``SharedRemoteClock.frameTick``, so it is intentionally absent here.
    func show(
        battleTime: String,
        timeZoneId: String,
        offsetsMs: [Int64],
        showMs: Bool,
        frameRate: PiPFrameRate,
        scalePercent: Int,
        look: Customization.SurfaceLook = Customization.SurfaceLook(),
        offsetLayout: PiPOffsetLayout = .defaultValue,
        offsetTags: Int = 0,
        rhythm: [Int32]? = nil,
    ) {
        configure = { [model] in
            model.configure(
                battleTime: battleTime,
                timeZoneId: timeZoneId,
                offsetsMs: offsetsMs,
                showMs: showMs,
                frameRate: frameRate,
                scalePercent: scalePercent,
                look: look,
                offsetLayout: offsetLayout,
                offsetTags: offsetTags,
                rhythm: rhythm,
            )
        }
        if !covered { bringUp() }
        if !isShowing { isShowing = true }
    }

    private func bringUp() {
        configure?()
        let panel = ensurePanel()
        refitPanel()
        panel.orderFrontRegardless()
        #if DEBUG
        panelOrders += 1
        #endif
    }

    /// One timer in a practice round: the round draws its own at this panel's place, so the panel
    /// is off the screen and renders nothing until the round ends. A round ends with its window
    /// losing the keyboard, being minimised or closed, so the real timer is back wherever the
    /// player goes. It takes the settings as they are then.
    private func cover(_ on: Bool) {
        guard on != covered else { return }
        covered = on
        guard isShowing else { return }
        if on {
            hostingView?.finishDragIfMoved()
            model.stop()
            panel?.orderOut(nil)
        } else {
            bringUp()
        }
    }

    private(set) var covered = false
    private var coverObserver: AnyCancellable?
    /// The last settings shown, for the way back after a round.
    private var configure: (() -> Void)?

    /// The practice voice gate asks the real overlay at the instant the
    /// call is due. It may still show the last valid setup time during edits.
    var currentPhase: MascotVoiceRules.RealPhase {
        model.realPhase(utcNs: SharedRemoteClock.shared.utcNs())
    }

    /// Whether the floating overlay is currently on screen.
    var isVisible: Bool { panel?.isVisible ?? false }

    /// Re-apply the latest setup settings to a **live** overlay - battle
    /// time, zone, advanced-mode offsets, show-ms, and the frame-rate cap -
    /// so editing the setup screen updates the floating overlay in real time,
    /// the macOS analogue of the Windows live overlay and the iOS PiP
    /// ``ConfigureOnInputChange`` reconfigure. No-op while the overlay is
    /// hidden (the next ``show`` adopts the current settings anyway), so it
    /// never pops a dismissed overlay back up. Scale has its own live path
    /// (``updateScale``) and calibration is folded into the shared clock, so
    /// neither needs to route through here.
    func refresh(
        battleTime: String,
        timeZoneId: String,
        offsetsMs: [Int64],
        showMs: Bool,
        frameRate: PiPFrameRate,
        scalePercent: Int,
        look: Customization.SurfaceLook = Customization.SurfaceLook(),
        offsetLayout: PiPOffsetLayout = .defaultValue,
        offsetTags: Int = 0,
        rhythm: [Int32]? = nil,
    ) {
        guard isShowing, isVisible || covered else { return }
        configure = { [model] in
            model.configure(
                battleTime: battleTime,
                timeZoneId: timeZoneId,
                offsetsMs: offsetsMs,
                showMs: showMs,
                frameRate: frameRate,
                scalePercent: scalePercent,
                look: look,
                offsetLayout: offsetLayout,
                offsetTags: offsetTags,
                rhythm: rhythm,
            )
        }
        if !covered { configure?() }
    }

    /// Live-rescale the floating overlay as the setup slider moves,
    /// mirroring the Windows overlay menu's live-resize slider and the
    /// Android ``OverlayScaleBus``. Publishing the new scale re-lays the
    /// hosting view; the model's ``onLayoutChange`` then re-fits the panel
    /// (a no-op while the overlay is hidden, since ``refitPanel`` guards on
    /// a live panel). Safe to call before the overlay is ever shown - the
    /// next ``show`` adopts the stored scale either way.
    func updateScale(_ percent: Int) {
        guard isShowing, isVisible else { return }
        model.setScalePercent(percent)
    }

    /// Hide the overlay and stop its render loop (the panel is retained so a
    /// later ``show`` reuses it and its last position).
    func hide() {
        hostingView?.finishDragIfMoved()
        model.stop()
        panel?.orderOut(nil)
        if isShowing { isShowing = false }
    }

    // MARK: Panel lifecycle

    func ensurePanel() -> NSPanel {
        if let panel { return panel }

        let hosting = MacOverlayHost(rootView: MacOverlayContentView(model: model))
        hosting.makeMenu = { [weak self] in self?.commands?.panelMenu() }
        // The controller owns the panel's size (``refitPanel``): the standard
        // min / max bounds let the hosting view resize the window itself
        // during layout, from its bottom-left corner, so the top-centre
        // anchor was already lost when the re-fit read the frame.
        hosting.sizingOptions = [.intrinsicContentSize]
        self.hostingView = hosting

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 260, height: 120),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false,
        )
        // Float above ordinary windows and follow the user across every Space
        // and into full-screen games (where most overlays vanish). A
        // non-activating panel never steals key focus from the game.
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        // The overlay is the timer over a game: hiding the setup app
        // (Command-H) must not hide it (its frame loop kept running for a
        // hidden card); Stop is the way to remove it.
        panel.canHide = false
        panel.contentView = hosting

        self.panel = panel
        if locked { panel.ignoresMouseEvents = true }
        place(panel, size: hosting.fittingSize)
        let fit = OverlayPanelFit(panel: panel, content: hosting)
        let saveDraggedPlace: (CGPoint) -> Void = { [weak self, weak panel] anchor in
            guard let self, let panel, let screen = panel.screen else { return }
            MacOverlayPlace.save(
                MacOverlayPlace.place(anchor: anchor, visible: screen.visibleFrame),
                sender: self, display: OverlayDisplay(screen).id
            )
        }
        // The user's drag is the panel's place, kept across launches and shared with the
        // practice card ([MacOverlayPlace]).
        fit.onMove = { [weak self, weak panel, weak hosting] anchor in
            // AppKit also posts moves while reconciling displays. Save only
            // the user drag, never an automatic fallback to another display.
            guard let self, let panel, !self.placing else { return }
            if let hosting, hosting.userDragging {
                hosting.recordDragMove()
                return
            }
            guard Self.shouldSaveMove(
                placing: self.placing,
                userDragging: false,
                panel: panel,
                event: NSApp.currentEvent
            ) else { return }
            saveDraggedPlace(anchor)
        }
        hosting.onDragEnded = { [weak self, weak fit] in
            guard let self, !self.placing, let fit else { return }
            fit.adoptPlacedFrame()
            saveDraggedPlace(fit.anchor)
        }
        fit.onScreensChanged = { [weak self] in self?.adoptSavedPlace() }
        self.fit = fit
        return panel
    }

    /// Save only a real user drag (including WindowServer background drags
    /// whose current event is `.appKitDefined` / `.windowMoved`), never a
    /// programmatic placement, refit, or display-reconciliation clamp.
    static func shouldSaveMove(
        placing: Bool,
        userDragging: Bool,
        panel: NSWindow,
        event: NSEvent?
    ) -> Bool {
        guard !placing else { return false }
        if userDragging { return true }
        guard let event, event.window === panel else { return false }
        return [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(event.type)
    }

    /// Resize the panel to the timer card's current intrinsic size, keeping
    /// its top edge and horizontal centre fixed so the box visibly hugs the
    /// digits (matching the Windows narrow-box / Android WRAP_CONTENT
    /// behaviour) without drifting across the screen.
    private func refitPanel() {
        fit?.refit()
    }

    /// `size` (grown to whole points) placed with `old`'s top edge and
    /// horizontal centre, then shifted back inside `visible` (its screen's
    /// visible frame) on each axis where it fits, so growing at a display edge
    /// never pushes the card off it.
    nonisolated static func refitFrame(old: NSRect, size fitting: CGSize, visible: NSRect?) -> NSRect {
        let size = CGSize(width: fitting.width.rounded(.up), height: fitting.height.rounded(.up))
        var x = (old.midX - size.width / 2).rounded()
        var y = (old.maxY - size.height).rounded()
        if let v = visible {
            if size.width <= v.width { x = min(max(x, v.minX), v.maxX - size.width) }
            if size.height <= v.height { y = min(max(y, v.minY), v.maxY - size.height) }
        }
        return NSRect(x: x, y: y, width: size.width, height: size.height)
    }

    /// The panel at its saved place, or top centre 48 pt under the menu bar.
    private func place(_ panel: NSPanel, size: CGSize) {
        hostingView?.cancelDrag()
        let fitted = (size.width > 0 && size.height > 0) ? size : panel.frame.size
        let visible = OverlayDisplay.visibleFrame(
            saved: MacOverlayPlace.displayID(),
            screens: NSScreen.screens.map(OverlayDisplay.init),
            preferred: panel.isVisible ? panel.screen?.visibleFrame : nil,
            main: NSScreen.main?.visibleFrame,
            fallback: panel.screen?.visibleFrame
        )
        placing = true
        panel.setFrame(MacOverlayPlace.frame(MacOverlayPlace.load(), size: fitted, visible: visible), display: true)
        placing = false
    }

    /// Placing from the saved place is no user move (nothing to store).
    private var placing = false

    /// Practice moved the card (the panel's own place): a panel that exists follows it.
    private func adoptSavedPlace() {
        guard let panel, let hostingView else { return }
        place(panel, size: hostingView.fittingSize)
        fit?.adoptPlacedFrame()
    }

    /// Locked, the panel takes no mouse event: a click, a right click or a scroll goes to what
    /// is under it. Unlocked, a new panel takes its place: once the property was ever set, AppKit
    /// no longer lets clicks through the card's clear corners and ground.
    private func lock(_ on: Bool) {
        guard on != locked else { return }
        locked = on
        guard let old = panel else { return }
        hostingView?.finishDragIfMoved()
        guard !on else {
            old.ignoresMouseEvents = true
            return
        }
        panel = nil
        let next = ensurePanel()
        placing = true
        next.setFrame(old.frame, display: true)
        placing = false
        fit?.adoptPlacedFrame()
        guard old.isVisible else { return }
        next.orderFrontRegardless()
        old.orderOut(nil)
    }

    private var locked = false
    private var lockObserver: AnyCancellable?
    private var placeObserver: NSObjectProtocol?

    fileprivate func observePlace() {
        placeObserver = NotificationCenter.default.addObserver(
            forName: MacOverlayPlace.didChange, object: nil, queue: .main,
        ) { note in
            MainActor.assumeIsolated {
                guard (note.object as AnyObject?) !== MacOverlayController.shared else { return }
                MacOverlayController.shared.adoptSavedPlace()
            }
        }
    }
}

/// The card is display-only. Neither its SwiftUI layers nor an embedded
/// cue view should win right-clicks or prevent background dragging.
final class MacOverlayHost: NSHostingView<MacOverlayContentView> {
    var makeMenu: (() -> NSMenu?)?
    /// True while a WindowServer drag started by ``mouseDown(with:)`` is in
    /// progress (including asynchronous moves after ``NSWindow/performDrag(with:)``
    /// returns, until the left button is up and moves have settled).
    private(set) var userDragging = false
    /// True once the window has moved during the active drag.
    private(set) var dragMoved = false
    /// Invoked once when a drag that moved settles (or flushes before hiding).
    var onDragEnded: (() -> Void)?
    /// Window drag driver (defaults to ``NSWindow/performDrag(with:)``).
    var performWindowDrag: (NSWindow, NSEvent) -> Void = { window, event in
        window.performDrag(with: event)
    }
    /// Live pressed mouse button mask (defaults to ``NSEvent/pressedMouseButtons``).
    var pressedMouseButtons: () -> Int = { NSEvent.pressedMouseButtons }
    /// Quiet period after the last move (once the left button is up) before
    /// finalizing the drag and clearing ``userDragging``.
    var dragSettleDelay: TimeInterval = 0.12

    private var dragGeneration: UInt64 = 0
    private var dragSettleWork: DispatchWorkItem?

    deinit {
        dragSettleWork?.cancel()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(convert(point, from: superview)) ? self : nil
    }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            super.mouseDown(with: event)
            return
        }
        guard let window else {
            super.mouseDown(with: event)
            return
        }
        finishDragIfMoved()
        let startOrigin = window.frame.origin
        dragGeneration &+= 1
        userDragging = true
        dragMoved = false
        performWindowDrag(window, event)
        guard userDragging else { return }
        if window.frame.origin != startOrigin { dragMoved = true }
        scheduleDragSettle()
    }

    /// Record a window move observed while ``userDragging`` is active and
    /// reschedule the settle check.
    func recordDragMove() {
        guard userDragging else { return }
        dragMoved = true
        scheduleDragSettle()
    }

    /// Persist a drag that actually moved, then clear drag state and cancel
    /// any pending settle timer.
    func finishDragIfMoved() {
        let shouldSave = userDragging && dragMoved
        cancelDrag()
        if shouldSave { onDragEnded?() }
    }

    /// Clear drag state and cancel any pending settle timer without saving.
    func cancelDrag() {
        dragGeneration &+= 1
        dragSettleWork?.cancel()
        dragSettleWork = nil
        userDragging = false
        dragMoved = false
    }

    private func scheduleDragSettle() {
        dragSettleWork?.cancel()
        dragGeneration &+= 1
        let generation = dragGeneration
        let delay = max(0, dragSettleDelay)
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.userDragging, self.dragGeneration == generation else { return }
                if (self.pressedMouseButtons() & 1) != 0 {
                    self.scheduleDragSettle()
                    return
                }
                self.finishDragIfMoved()
            }
        }
        dragSettleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    override func menu(for event: NSEvent) -> NSMenu? { makeMenu?() }
}

struct OverlayDisplay: Equatable {
    let id: UUID?
    let frame: CGRect

    init(id: UUID?, frame: CGRect) {
        self.id = id
        self.frame = frame
    }

    @MainActor init(_ screen: NSScreen) {
        frame = screen.visibleFrame
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() else {
            id = nil
            return
        }
        id = UUID(uuidString: CFUUIDCreateString(nil, uuid) as String)
    }

    static func visibleFrame(
        saved: UUID?,
        screens: [Self],
        preferred: CGRect? = nil,
        main: CGRect?,
        fallback: CGRect?
    ) -> CGRect {
        if let saved, let match = screens.first(where: { $0.id == saved }) { return match.frame }
        return preferred ?? main ?? screens.first?.frame ?? fallback ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
    }
}

/// Whether the floating timer lets clicks through and stays put ("Lock position", as on
/// Windows: off until the user turns it on, kept across launches). Practice's timer shares it
/// with the place. A locked panel takes no right click, so its own menu cannot unlock it: the
/// setup screen and the Window menu always can.
@MainActor
final class MacOverlayLock: ObservableObject {
    static let shared = MacOverlayLock()
    private static let key = "allbtimer.apple.mac-overlay-locked.v1"
    private let defaults: UserDefaults
    @Published var on: Bool { didSet { defaults.set(on, forKey: Self.key) } }

    init(_ defaults: UserDefaults = AppDefaults.store) {
        self.defaults = defaults
        on = defaults.bool(forKey: Self.key)
    }
}

/// Whether the panel has a saved place, for the controls that put it back.
@MainActor
final class MacOverlayPlaced: ObservableObject {
    static let shared = MacOverlayPlaced()
    @Published private(set) var saved = MacOverlayPlace.load() != nil
    private var watch: AnyCancellable?

    private init() {
        watch = NotificationCenter.default.publisher(for: MacOverlayPlace.didChange).sink { [weak self] _ in
            let now = MacOverlayPlace.load() != nil
            if let self, self.saved != now { self.saved = now }
        }
    }
}

/// The floating panel's saved place, shared with the practice card: its top centre as shares
/// of its screen's visible frame (x across, y down from the top; ``MacTimerPlace``), stored on
/// the user's drag of either. None saved: top centre, ``defaultTop`` under the menu bar.
enum MacOverlayPlace {
    /// The default card's top edge under the top of the usable screen area (the menu bar).
    static let defaultTop: CGFloat = 48
    static let didChange = Notification.Name("NanahoMacOverlayPlaceDidChange")
    private static let displayKey = "allbtimer.apple.mac-overlay-display.v1"

    static func displayID(_ defaults: UserDefaults = AppDefaults.store) -> UUID? {
        defaults.string(forKey: displayKey).flatMap(UUID.init(uuidString:))
    }

    private static let xKey = "allbtimer.apple.mac-overlay-x.v1"
    private static let yKey = "allbtimer.apple.mac-overlay-y.v1"

    static func load(_ defaults: UserDefaults = AppDefaults.store) -> MacTimerPlace? {
        guard let x = defaults.object(forKey: xKey) as? Int, let y = defaults.object(forKey: yKey) as? Int else { return nil }
        return MacTimerPlace(xPermille: min(max(x, 0), 1000), yPermille: min(max(y, 0), 1000))
    }

    /// Stores `place` and tells a panel that exists (unless it is the `sender`).
    static func save(_ place: MacTimerPlace, _ defaults: UserDefaults = AppDefaults.store, sender: AnyObject? = nil, display: UUID? = nil) {
        if let display { defaults.set(display.uuidString, forKey: displayKey) }
        defaults.set(min(max(place.xPermille, 0), 1000), forKey: xKey)
        defaults.set(min(max(place.yPermille, 0), 1000), forKey: yKey)
        NotificationCenter.default.post(name: didChange, object: sender)
    }

    /// Back to the default place, on the display the card is on.
    static func reset(_ defaults: UserDefaults = AppDefaults.store) {
        for key in [displayKey, xKey, yKey] { defaults.removeObject(forKey: key) }
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    /// The shares of `visible` that store a card whose top centre is `anchor`.
    static func place(anchor: CGPoint, visible: NSRect) -> MacTimerPlace {
        func share(_ v: CGFloat, _ len: CGFloat) -> Int { Int((min(max(v / max(len, 1), 0), 1) * 1000).rounded()) }
        return MacTimerPlace(xPermille: share(anchor.x - visible.minX, visible.width), yPermille: share(visible.maxY - anchor.y, visible.height))
    }

    /// The panel's frame for `place` (nil: the default) and a card of `size`, through the
    /// panel's own re-fit rule (whole points, kept on the display where it fits).
    static func frame(_ place: MacTimerPlace?, size: CGSize, visible: NSRect) -> NSRect {
        let anchor = place.map {
            CGPoint(x: visible.minX + visible.width * CGFloat($0.xPermille) / 1000, y: visible.maxY - visible.height * CGFloat($0.yPermille) / 1000)
        } ?? CGPoint(x: visible.midX, y: visible.maxY - defaultTop)
        return MacOverlayController.refitFrame(old: NSRect(origin: anchor, size: .zero), size: size, visible: visible)
    }
}

/// The overlay panel's size, kept hugging its card around a top-centre
/// anchor that only a move changes (a drag, or AppKit re-placing the card).
/// A re-fit never reads the panel's frame back: AppKit stores a frame on
/// whole points and then lets the hosting view settle the window to its own
/// size, so a card whose fitting size has half points (most scales) came back
/// a point higher than asked, and the next re-fit started from there: every
/// control that touched the overlay lifted it a point.
@MainActor
final class OverlayPanelFit {
    let panel: NSWindow
    let content: NSView
    /// The card's top edge and horizontal centre (screen points).
    private(set) var anchor: CGPoint
    /// A move no re-fit made (the user's drag): the new anchor.
    var onMove: ((CGPoint) -> Void)?
    var onScreensChanged: (() -> Void)?
    private var observers: [NSObjectProtocol] = []
    private var refitting = false

    init(panel: NSWindow, content: NSView) {
        self.panel = panel
        self.content = content
        anchor = CGPoint(x: panel.frame.midX, y: panel.frame.maxY)
        let center = NotificationCenter.default
        // A move the re-fit did not make (a drag, or AppKit re-placing the card)
        // moves the anchor. AppKit settling the size posts no move. Deliver
        // synchronously on the posting main thread so `refitting`, `placing`,
        // and `userDragging` remain accurate during the notification.
        observers.append(center.addObserver(forName: NSWindow.didMoveNotification, object: panel, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.refitting else { return }
                self.adoptFrame()
                self.onMove?(self.anchor)
            }
        })
        // Re-resolve the saved display now and after AppKit has settled
        // window coordinates. A simultaneous resize may not post a move.
        observers.append(center.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main,
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reconcileDisplays() }
            RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { self?.reconcileDisplays() } }
        })
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    private func reconcileDisplays() {
        if let onScreensChanged { onScreensChanged() } else { adoptFrame() }
    }

    private func adoptFrame() {
        anchor = CGPoint(x: panel.frame.midX, y: panel.frame.maxY)
    }

    /// The panel was placed from its saved place: that frame is the anchor (not a user move).
    func adoptPlacedFrame() {
        adoptFrame()
    }

    /// Re-fit the panel to its content's fitting size around the anchor in a
    /// single synchronous, non-animated transaction so SwiftUI layout and the
    /// window frame update on the same compositor frame.
    func refit() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0
            ctx.allowsImplicitAnimation = false
            content.invalidateIntrinsicContentSize()
            content.layoutSubtreeIfNeeded()
            let size = content.fittingSize
            guard size.width > 0, size.height > 0 else { return }
            let at = NSRect(x: anchor.x, y: anchor.y, width: 0, height: 0)
            let next = MacOverlayController.refitFrame(old: at, size: size, visible: panel.screen?.visibleFrame)
            if panel.frame != next {
                refitting = true
                panel.setFrame(next, display: true)
                refitting = false
            }
            content.layoutSubtreeIfNeeded()
        }
        CATransaction.commit()
    }
}

/// Self-driven render model for the macOS overlay. Wakes on the frame grid at
/// the selected frame-rate cap, renders the frame's own instant (never the
/// wake instant) and only republishes when the formatted text changes, so
/// capping the rate genuinely reduces redraw work.
///
/// A synthesized `@Published` setter allocates on each changed frame.
/// Sending a stored publisher from `willSet` still notifies observers
/// before every change and avoids those allocations.
@MainActor
final class MacOverlayModel: ObservableObject {
    nonisolated let objectWillChange = ObservableObjectPublisher()

    private(set) var timerText: String = "--:--" { willSet { objectWillChange.send() } }
    /// Inline labels (``OffsetReadoutTexts``): a value copy of the renderer's,
    /// so publishing and keeping them never copies a shared buffer.
    private(set) var offsetTexts = OffsetReadoutTexts() { willSet { objectWillChange.send() } }
    private(set) var showMs: Bool = true { willSet { objectWillChange.send() } }
    /// Render scale (1.0 = 100 %). Drives every size in
    /// ``MacOverlayContentView`` so font sizes AND padding scale together
    /// and the box keeps hugging the digits at any scale, matching the
    /// Windows window-tracks-the-font and Android scaled-WRAP_CONTENT
    /// behaviour.
    private(set) var scale: CGFloat = 1 { willSet { objectWillChange.send() } }
    /// Appearance (core `resolve_look`, overlay surface), offset layout
    /// "sides" and tags; set by ``configure`` (a settings change), never per
    /// frame. The re-fit after ``configure`` covers every size they change.
    private(set) var look: LiveLook = .builtIn(.overlay) { willSet { objectWillChange.send() } }
    private(set) var sides = false { willSet { objectWillChange.send() } }
    private(set) var tagTexts: [String]? { willSet { objectWillChange.send() } }
    /// Rhythm aids config (nil = none), the battle and whether the overlay
    /// runs: the card's cue layer reads them (they change rarely).
    private(set) var rhythm: [Int32]? { willSet { objectWillChange.send() } }
    private(set) var cueTimeline: SessionTimeline? { willSet { objectWillChange.send() } }
    private(set) var running = false { willSet { objectWillChange.send() } }

    /// Invoked when the rendered card size may have changed (timer text's
    /// character count, or the overlay scale) so the host panel can re-fit
    /// around the new intrinsic size.
    var onLayoutChange: (() -> Void)?

    private var battleTime: String?
    private var liveTimeZoneId: String = TimeZone.current.identifier
    private var offsetsMs: [Int64] = []
    private var frameRate: PiPFrameRate = .defaultValue
    private var scalePercent: Int = TimerAppModel.overlayScaleDefault
    private var timeline: SessionTimeline?
    private var renderer: TimerFrameRenderer?

    /// Wakes and picks frames on its own queue from the clock snapshot; only
    /// the publish runs on the main thread.
    let scheduler: FrameGridScheduler
    private var renderLoopRunning = false
    private var lastTextLength = -1
    private var configuring = false
    #if DEBUG
    private(set) var timelineBuilds = 0
    private(set) var rendererBuilds = 0
    private(set) var schedulerStarts = 0
    #endif

    /// What the card's margins come from (``CueMargins``).
    private var cuePadding: [CGFloat] {
        guard let rhythm else { return [0, 0, 0, 0, 0] }
        let drawn = CueRoom.layoutAids(rhythm, reduced: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        let r = CueRoom.at(config: rhythm, drawn: drawn, fontId: look.font, fs: MacOverlayCard.timerSize * scale, brief: !showMs)
        return [r.left, r.top, r.bottom, r.reach, r.way]
    }
    private var cancellables: Set<AnyCancellable> = []

    init(scheduler: FrameGridScheduler? = nil) {
        self.scheduler = scheduler ?? FrameGridScheduler(
            label: "mac-overlay",
            snapshot: SharedRemoteClock.shared.snapshotSource,
            currentRevision: SharedRemoteClock.shared.revisionSource,
        )
        self.scheduler.onFrame = { [weak self] renderMs in self?.render(atMs: renderMs) }
        // Live timezone refresh: if the user changes the Mac's system timezone
        // (or travels) while the overlay floats, reinterpret the battle time
        // against the new zone. Same-zone DST flips need no handling here -
        // ``SessionTimeline`` resolves battle start through a DST-aware
        // ``TimeZone``/``Calendar``, so the math already follows the
        // transition. Mirrors ``FullscreenTimerView``'s tz observer and the
        // cross-platform "tz change must reach the live overlay" contract.
        NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.handleTimeZoneChange() }
            .store(in: &cancellables)
        // A sync round or a calibration edit can move the display clock under
        // the sleeping loop: re-tick now so the next wake is on the new grid.
        NotificationCenter.default.publisher(for: SharedRemoteClock.didRealign)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.renderLoopRunning else { return }
                self.scheduler.realign()
            }
            .store(in: &cancellables)
    }

    // Voice follows the actual phase, even if a manual display nudge
    // makes the timer look like it is still waiting.
    func realPhase(utcNs: Int64) -> MascotVoiceRules.RealPhase {
        guard let timeline else { return .WAITING }
        let phase = timeline.snapshot(nowUtcMs: practiceFloorDiv(utcNs, 1_000_000)).phase
        return MascotVoiceRules.RealPhase(rawValue: phase.rawValue) ?? .WAITING
    }

    func configure(
        battleTime: String,
        timeZoneId: String,
        offsetsMs: [Int64],
        showMs: Bool,
        frameRate: PiPFrameRate,
        scalePercent: Int,
        look: Customization.SurfaceLook = Customization.SurfaceLook(),
        offsetLayout: PiPOffsetLayout = .defaultValue,
        offsetTags: Int = 0,
        rhythm: [Int32]? = nil,
    ) {
        let offsets = SessionTimeline.sanitizeOffsets(offsetsMs.map(Optional.some))
        let resolved = LiveLook.resolve(look, surface: .overlay, host: Customization.macOverlayHostLook)
        let tags = LiveLook.tagTexts(offsets, setting: offsetTags, surface: .overlay)
        let useSides = offsetLayout == .sides
        let cue = CueSurfaceInput.on(rhythm) ? rhythm : nil
        let clamped = Self.clampScale(scalePercent)
        let scheduleChanged = self.battleTime != battleTime || liveTimeZoneId != timeZoneId
        let frameChanged = scheduleChanged || self.offsetsMs != offsets || self.showMs != showMs
        let rateChanged = self.frameRate != frameRate
        let geometryChanged = self.look.font != resolved.font || self.scalePercent != clamped
            || (sides != useSides && !offsets.isEmpty) || tagTexts != tags || self.offsetsMs.count != offsets.count
        let previousPadding = self.rhythm != cue ? cuePadding : nil
        let previousLength = lastTextLength

        configuring = true
        if scheduleChanged {
            self.battleTime = battleTime
            liveTimeZoneId = timeZoneId
            rebuildTimeline()
        }
        if self.look != resolved { self.look = resolved }
        if sides != useSides { sides = useSides }
        if tagTexts != tags { tagTexts = tags }
        if self.showMs != showMs { self.showMs = showMs }
        if self.scalePercent != clamped {
            self.scalePercent = clamped
            scale = CGFloat(clamped) / 100
        }
        if self.rhythm != cue {
            self.rhythm = cue
            cueTimeline = cue == nil ? nil : timeline
        }
        self.frameRate = frameRate
        if frameChanged {
            self.offsetsMs = offsets
            rebuildRenderer()
        }
        if frameChanged || rateChanged || !renderLoopRunning { render() }
        if rateChanged || !renderLoopRunning { startRenderLoop() }
        configuring = false
        if geometryChanged || previousLength != lastTextLength || (previousPadding.map { $0 != cuePadding } ?? false) {
            onLayoutChange?()
        }
    }

    private func rebuildTimeline() {
        guard let battleTime else { return }
        #if DEBUG
        timelineBuilds += 1
        #endif
        timeline = SessionTimeline(battleTime: battleTime, timeZoneId: liveTimeZoneId)
        if rhythm != nil { cueTimeline = timeline }
    }

    /// Update the render scale live (slider drag) without re-committing the
    /// battle time. Publishing ``scale`` re-lays the hosting view, then the
    /// panel re-fits via ``onLayoutChange``.
    func setScalePercent(_ percent: Int) {
        let clamped = Self.clampScale(percent)
        guard clamped != scalePercent else { return }
        scalePercent = clamped
        scale = CGFloat(clamped) / 100
        onLayoutChange?()
    }

    private static func clampScale(_ percent: Int) -> Int {
        min(max(percent, TimerAppModel.overlayScaleMin), TimerAppModel.overlayScaleMax)
    }

    func stop() {
        renderLoopRunning = false
        if running { running = false }
        scheduler.stop()
    }

    private func startRenderLoop() {
        // The scheduler wakes on the frame grid on its own queue, reading the
        // clock snapshot (core `frame_tick`), and hands the grid frame's
        // instant to ``render(atMs:)`` here, so the seconds digit flips on
        // the synced second whatever the rate and a main-thread stall never
        // shifts a wake. Also the rate change: it re-ticks at once.
        renderLoopRunning = true
        if !running { running = true }
        #if DEBUG
        schedulerStarts += 1
        #endif
        scheduler.start(fps: Int64(frameRate.rawValue))
    }

    /// One renderer per (timeline, offsets, show-ms): one core call per
    /// frame, Strings rebuilt only when the readout or an offset changes.
    private func rebuildRenderer() {
        #if DEBUG
        rendererBuilds += 1
        #endif
        renderer = timeline?.makeRenderer(offsetsMs: offsetsMs, showCentiseconds: showMs)
    }

    /// Render the current grid frame (a re-configure or zone change between
    /// wakes).
    private func render() {
        render(atMs: SharedRemoteClock.shared.frameTick(fps: Int64(frameRate.rawValue)).render_ms)
    }

    /// One frame through the production publish path.
    func renderForTesting(atMs renderMs: Int64) {
        render(atMs: renderMs)
    }

    private func render(atMs renderMs: Int64) {
        guard let renderer else { return }
        guard renderer.render(nowUtcMs: renderMs) else { return }
        let newText = renderer.text
        if newText != timerText {
            timerText = newText
        }
        // A value copy of inline labels: nothing shared with the renderer,
        // so its next in-place label write never copies a buffer.
        if renderer.offsetLabels != offsetTexts { offsetTexts = renderer.offsetLabels }
        if newText.count != lastTextLength {
            lastTextLength = newText.count
            if !configuring { onLayoutChange?() }
        }
    }

    private func handleTimeZoneChange() {
        let newId = TimeZone.current.identifier
        guard newId != liveTimeZoneId, battleTime != nil else { return }
        liveTimeZoneId = newId
        rebuildTimeline()
        rebuildRenderer()
        render()
    }
}

/// The floating panel's root: the card for the model's current frame, pinned
/// top-center so scale changes expand/shrink around the top-center anchor.
struct MacOverlayContentView: View {
    @ObservedObject var model: MacOverlayModel

    var body: some View {
        MacOverlayCard(
            timerText: model.timerText,
            offsetTexts: model.offsetTexts,
            scale: model.scale,
            look: model.look,
            sides: model.sides,
            tagTexts: model.tagTexts,
            rhythm: model.rhythm,
            cueTimeline: model.cueTimeline,
            cueLive: model.running,
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

extension HorizontalAlignment {
    private enum SecondsLeft: AlignmentID { static func defaultValue(in d: ViewDimensions) -> CGFloat { 0 } }
    private enum SecondsRight: AlignmentID { static func defaultValue(in d: ViewDimensions) -> CGFloat { d.width } }
    /// The seconds pair of the digits, wherever they are in a row or a column.
    static let secondsLeft = HorizontalAlignment(SecondsLeft.self), secondsRight = HorizontalAlignment(SecondsRight.self)
}

extension VerticalAlignment {
    private enum Pip: AlignmentID { static func defaultValue(in d: ViewDimensions) -> CGFloat { d.height / 2 } }
    /// The height the approach circle closes in on.
    static let pip = VerticalAlignment(Pip.self)
}

/// The card's margins around the digits and offsets: the even compact ones, the aids' gutter and
/// lane, and at least what a large approach circle and the brackets' way in need (``CueOut``).
struct CueMargins: Layout {
    let padX: CGFloat, padY: CGFloat
    let room: CueRoom
    var laneBetween = false

    private func margins(_ content: LayoutSubviews.Element) -> (EdgeInsets, CGSize) {
        let d = content.dimensions(in: .unspecified), size = CGSize(width: d.width, height: d.height)
        let out = CueOut(reach: room.reach, way: room.way, size: size, pip: d[.pip], from: d[.secondsLeft], to: d[.secondsRight])
        return (EdgeInsets(
            top: max(padY + room.top, out.top), leading: max(padX + room.left, out.left),
            bottom: max(padY + (laneBetween ? 0 : room.bottom), out.bottom), trailing: max(padX, out.right)
        ), size)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let (m, size) = margins(content)
        return CGSize(width: m.leading + size.width + m.trailing, height: m.top + size.height + m.bottom)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let content = subviews.first else { return }
        let m = margins(content).0
        content.place(at: CGPoint(x: bounds.minX + m.leading, y: bounds.minY + m.top), proposal: .unspecified)
    }
}

/// The dark rounded timer card shown inside the floating panel. Deliberately
/// minimal - just the timer text (and optional advanced-mode offset readouts),
/// matching the iOS PiP card / fullscreen surface contract of "nothing but the
/// timer". The card takes its inputs directly so a snapshot needs no live model.
struct MacOverlayCard: View {
    let timerText: String
    let offsetTexts: OffsetReadoutTexts
    let scale: CGFloat
    var look: LiveLook = .builtIn(.overlay)
    var sides: Bool = false
    var tagTexts: [String]?
    /// Rhythm aids (nil = none): their gutter / lane room joins the padding
    /// (the digits and offsets never move) and the cue layer draws over the card.
    var rhythm: [Int32]?
    var cueTimeline: SessionTimeline?
    var cueLive = false
    var cueStillMs: Double?
    /// A fixed cue clock for snapshots.
    var cueTestClock: CueDriver.Clock?
    /// Optional atomic snapshot clock for rhythm cues (nil uses ``SharedRemoteClock/shared``).
    var cueSnapshotClock: CueDriver.SnapshotClock?
    /// The setup preview's demo battle start (display ms), in place of the timeline's.
    var cueBattleStartMs: Int64?
    var practice: PracticeClock?
    /// The preview's demo draws its aids whatever the sync status.
    var cueFollowsSync = true
    var measuring = false
    /// When set (live macOS setup preview), digits and offsets update directly
    /// in AppKit via Combine without invalidating SwiftUI at 10 Hz.
    var liveDemo: MacLivePreviewClock? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Digit size at 100 % (points).
    static let timerSize: CGFloat = 46

    /// Offset readout size at 100 % (points).
    static let offsetSize: CGFloat = 22

    // Every look shares one layout. The digits are boxed
    // by their ink (``TimerInk``) with the even compact margin around them, so
    // the card hugs the digits on every face; the offsets ride a rail under
    // the digits (one or two readouts = the 1.2.x corners) or side columns.
    // Every size scales off ``scale``, like the Windows / Android overlays.
    var body: some View {
        let s = scale
        let size = Self.timerSize * s
        let builtIn = look.isBuiltIn
        let digit = builtIn ? Color.white : LiveLook.color(look.digitRgba)
        // The ground's alpha byte is the resolved opacity (built-in 82 %).
        let ground = builtIn ? Color.black.opacity(0.82) : LiveLook.color(look.groundRgba)
        let borderOpacity = 0.12 * Double(look.opacityPct) / 100
        let useSides = sides && !offsetTexts.isEmpty
        let colonStyle = ColonStyle.forFace(look.font)
        let radius = size * 0.22
        let timerBase = TimerReadoutText(
            text: timerText,
            colon: look.tintsColons ? LiveLook.color(look.colonRgba) : nil,
            style: colonStyle,
            size: size,
            colonFont: colonStyle.reshapes ? FontLoader.timerFont(id: look.font, size: size * colonStyle.scale) : nil,
        )
            .font(FontLoader.timerFont(id: look.font, size: size))
            .foregroundStyle(digit)
            .monospacedDigit()
            .lineLimit(1)
            .inkBoxed(TimerInk.forFace(look.font), size: size)
        let timer = Group {
            if let liveDemo {
                let bleed = ceil(max(look.haloRgba != nil ? 2 * s * 4 : 0, size * 0.25))
                timerBase.hidden().overlay {
                    MacLiveDigitsView(
                        demo: liveDemo,
                        offsetIndex: nil,
                        fontId: look.font,
                        size: size,
                        digitColor: NSColor(digit),
                        colonColor: look.tintsColons ? NSColor(LiveLook.color(look.colonRgba)) : nil,
                        colonStyle: colonStyle,
                        haloColor: look.haloRgba.map { NSColor(LiveLook.color($0)) },
                        haloRadius: 2 * s,
                        bleed: bleed
                    )
                    .padding(-bleed)
                }
            } else {
                timerBase
                    .modifier(LiveHalo(color: look.haloRgba.map(LiveLook.color), radius: 2 * s))
            }
        }
            .anchorPreference(key: CueRowKey.self, value: .bounds) { CueRow(bounds: $0, size: size) }
        let padX = TimerInk.padXEm * size
        let padY = TimerInk.padYEm * size
        let room = (cueTimeline != nil ? rhythm : nil).map {
            CueRoom.at(config: $0, drawn: CueRoom.layoutAids($0, reduced: reduceMotion), fontId: look.font, fs: size,
                       brief: CueRoom.brief(timerText))
        } ?? CueRoom()
        let laneBetween = !useSides && !offsetTexts.isEmpty && room.bottom > 0
        let cue = cueInput(padX: padX, padY: padY, laneBetween: laneBetween)
        let ink = TimerInk.forFace(look.font)
        let secs = room.way > 0 ? CueMetrics.seconds(text: timerText, fontId: look.font, style: colonStyle) : nil
        let digits = timer
            .alignmentGuide(.secondsLeft) { _ in ((secs?.left ?? 0) - ink.left) * size }
            .alignmentGuide(.secondsRight) { d in secs.map { ($0.right - ink.left) * size } ?? d.width }
            .alignmentGuide(.pip) { _ in room.pipCy }
        return CueMargins(padX: padX, padY: padY, room: room, laneBetween: laneBetween) { Group {
            if useSides {
                let columns = OffsetReadoutGrid.sides(texts: offsetTexts, tags: tagTexts, style: readoutStyle)
                HStack(spacing: size * 0.4) {
                    columns.left
                    digits
                    columns.right
                }
            } else {
                VStack(spacing: Self.offsetSize * s * TimerInk.offsetGapEm) {
                    digits
                        .padding(.bottom, laneBetween ? room.bottom : 0)
                    if !offsetTexts.isEmpty {
                        OffsetReadoutGrid(texts: offsetTexts, tags: tagTexts, style: readoutStyle)
                            .frame(maxWidth: .infinity)
                    }
                }
                .fixedSize()
            }
        }
        .transformAnchorPreference(key: CueRowKey.self, value: .bounds) { $0?.content = $1 }
        }
        .background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(ground),
        )
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Color.white.opacity(borderOpacity), lineWidth: 1),
        )
        .fixedSize()
        .overlayPreferenceValue(CueRowKey.self) { row in
            if let cue, !measuring {
                CueOverlay(row: row, input: cue, text: timerText, fontId: look.font, style: colonStyle)
            }
        }
    }

    /// The aids' inputs (nil without an aid or a battle).
    private func cueInput(padX: CGFloat, padY: CGFloat, laneBetween: Bool) -> CueSurfaceInput? {
        guard let rhythm, let cueTimeline else { return nil }
        return CueSurfaceInput(
            config: rhythm, timeline: cueTimeline, live: cueLive, stillMs: cueStillMs,
            placement: .box(padX: padX, padY: padY, laneBetween: laneBetween),
            // On translucent ground (built-in 82 %) the lane fades by its own alpha.
            seeThrough: look.opacityPct < 100,
            groundRgb: look.isBuiltIn ? 0 : Int32(truncatingIfNeeded: look.groundRgba >> 8),
            testClock: cueTestClock,
            snapshotClock: cueSnapshotClock,
            battleStartMs: cueBattleStartMs,
            practice: practice,
            followsSync: cueFollowsSync,
            demoAnchorMs: liveDemo?.anchorMs,
            demoSeen: cueLive || cueStillMs != nil,
        )
    }

    private var readoutStyle: OffsetReadoutGrid.Style {
        let s = scale
        let builtIn = look.isBuiltIn
        let size = Self.offsetSize * s
        return OffsetReadoutGrid.Style(
            valueFont: FontLoader.timerFont(id: look.font, size: size),
            valueInk: TimerInk.forFace(look.font),
            valueSize: size,
            valueColor: builtIn ? GlassPalette.offsetReadout : LiveLook.color(look.offsetRgba),
            tagFont: .system(size: max(9, 22 * s * 0.62), weight: .bold),
            tagColor: LiveLook.color(look.tagRgba),
            tagGap: 22 * s * 0.24,
            rowGap: size * TimerInk.offsetGapEm,
            columnGap: max(18 * s, 22 * s * 0.9),
            halo: look.haloRgba.map(LiveLook.color),
            haloRadius: 1.5 * s,
            liveDemo: liveDemo,
            fontId: look.font,
        )
    }
}

/// Parameters for the live macOS setup preview's direct AppKit 10 Hz clock sink.
struct MacLivePreviewClock: Equatable {
    let anchorMs: Int64
    let showMs: Bool
    let offsetsMs: [Int64]

    func remaining(at nowMs: Int64) -> Int64 {
        let start = PreviewDemo.start(anchorMs: anchorMs, nowMs: nowMs)
        return PreviewDemo.remaining(nowMs: nowMs, startMs: start)
    }

    func timerString(at nowMs: Int64) -> String {
        NanahoCore.formatTimer(remainingMs: remaining(at: nowMs), showCentiseconds: showMs)
    }

    func offsetString(index: Int, at nowMs: Int64) -> String {
        guard index < offsetsMs.count else { return "00" }
        return SessionTimeline.twoDigitLabel(NanahoCore.offsetSeconds(remainingMs: remaining(at: nowMs), offsetMs: offsetsMs[index]))
    }
}

/// Direct AppKit digit renderer subscribed to ``SharedRemoteClock/live`` via Combine.
/// Updates at 10 Hz without triggering any SwiftUI view-graph pass.
struct MacLiveDigitsView: NSViewRepresentable {
    let demo: MacLivePreviewClock
    let offsetIndex: Int?
    let fontId: String
    let size: CGFloat
    let digitColor: NSColor
    let colonColor: NSColor?
    let colonStyle: ColonStyle
    var haloColor: NSColor? = nil
    var haloRadius: CGFloat = 0
    var bleed: CGFloat = 0

    final class DigitsView: NSView {
        private var sink: AnyCancellable?
        private var text: String = ""
        private var demo = MacLivePreviewClock(anchorMs: 0, showMs: true, offsetsMs: [])
        private var offsetIndex: Int?
        private var font: NSFont = FontLoader.appKitTimerFont(id: "inter", size: 46)
        private var colonFont: NSFont?
        private var digitColor: NSColor = .white
        private var colonColor: NSColor?
        private var colonStyle: ColonStyle = .none
        private var haloColor: NSColor?
        private var haloRadius: CGFloat = 0
        private var bleed: CGFloat = 0
        private var size: CGFloat = 46
        private var ink: TimerInk.Face = TimerInk.inter

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func configure(
            demo: MacLivePreviewClock, offsetIndex: Int?, fontId: String, size: CGFloat,
            digitColor: NSColor, colonColor: NSColor?, colonStyle: ColonStyle,
            haloColor: NSColor?, haloRadius: CGFloat, bleed: CGFloat
        ) {
            self.demo = demo
            self.offsetIndex = offsetIndex
            self.size = size
            self.ink = TimerInk.forFace(fontId)
            self.font = FontLoader.appKitTimerFont(id: fontId, size: size)
            self.colonFont = colonStyle.reshapes ? FontLoader.appKitTimerFont(id: fontId, size: size * colonStyle.scale) : nil
            self.digitColor = digitColor
            self.colonColor = colonColor
            self.colonStyle = colonStyle
            self.haloColor = haloColor
            self.haloRadius = haloRadius
            self.bleed = bleed
            render(SharedRemoteClock.shared.live.nowUtcMs, force: true)
            if window != nil { bind() }
        }

        private func bind() {
            guard sink == nil else { return }
            sink = SharedRemoteClock.shared.live.$nowUtcMs.sink { [weak self] nowUtcMs in
                self?.render(nowUtcMs, force: false)
            }
        }

        private func render(_ nowUtcMs: Int64, force: Bool) {
            let next = offsetIndex.map { demo.offsetString(index: $0, at: nowUtcMs) } ?? demo.timerString(at: nowUtcMs)
            guard force || next != text else { return }
            text = next
            needsDisplay = true
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { bind() } else { sink = nil }
        }

        func stop() { sink = nil }

        override func draw(_ dirtyRect: NSRect) {
            guard !text.isEmpty, let ctx = NSGraphicsContext.current?.cgContext else { return }
            let digitAttrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: digitColor,
            ]
            // Build the exact same runs/advances as TimerReadoutText (HStack of segments + colon).
            var draws: [(line: CTLine, x: CGFloat, y: CGFloat)] = []
            let baseX = bleed - ink.left * size
            let baseY = bleed + ink.top * size
            if colonColor == nil && !colonStyle.reshapes {
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: digitAttrs))
                draws.append((line, baseX, baseY))
            } else {
                var cAttrs = digitAttrs
                if let colonColor { cAttrs[.foregroundColor] = colonColor }
                if let colonFont { cAttrs[.font] = colonFont }
                let lift = (colonStyle.liftEm + colonStyle.aloneLiftEm) * size
                let colonLine = CTLineCreateWithAttributedString(NSAttributedString(string: ":", attributes: cAttrs))
                let colonW = CGFloat(CTLineGetTypographicBounds(colonLine, nil, nil, nil))
                let s = TimerReadoutSegments(text)
                var x = baseX
                func addDigits(_ seg: String) {
                    let l = CTLineCreateWithAttributedString(NSAttributedString(string: seg, attributes: digitAttrs))
                    draws.append((l, x, baseY))
                    x += CGFloat(CTLineGetTypographicBounds(l, nil, nil, nil))
                }
                func addColon() {
                    x += colonStyle.marginLeftEm * size
                    draws.append((colonLine, x, baseY - lift))
                    x += colonW + colonStyle.marginRightEm * size
                }
                addDigits(s.first)
                if s.count > 1 { addColon(); addDigits(s.second) }
                if s.count > 2 { addColon(); addDigits(s.third) }
            }
            func renderLines() {
                for item in draws {
                    ctx.textPosition = CGPoint(x: item.x, y: item.y)
                    CTLineDraw(item.line, ctx)
                }
            }
            ctx.saveGState()
            ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            if let haloColor, haloRadius > 0 {
                let cgHalo = haloColor.cgColor
                ctx.saveGState()
                ctx.setShadow(offset: .zero, blur: haloRadius * 2, color: cgHalo)
                renderLines()
                ctx.restoreGState()

                ctx.saveGState()
                ctx.setShadow(offset: .zero, blur: haloRadius, color: cgHalo)
                renderLines()
                ctx.restoreGState()
            }
            renderLines()
            ctx.restoreGState()
        }
    }

    func makeNSView(context: Context) -> DigitsView {
        let v = DigitsView()
        v.wantsLayer = true
        v.clipsToBounds = false
        v.layer?.masksToBounds = false
        v.configure(
            demo: demo, offsetIndex: offsetIndex, fontId: fontId, size: size,
            digitColor: digitColor, colonColor: colonColor, colonStyle: colonStyle,
            haloColor: haloColor, haloRadius: haloRadius, bleed: bleed
        )
        return v
    }

    func updateNSView(_ v: DigitsView, context: Context) {
        v.configure(
            demo: demo, offsetIndex: offsetIndex, fontId: fontId, size: size,
            digitColor: digitColor, colonColor: colonColor, colonStyle: colonStyle,
            haloColor: haloColor, haloRadius: haloRadius, bleed: bleed
        )
    }

    static func dismantleNSView(_ v: DigitsView, coordinator: ()) {
        v.stop()
    }
}

#endif
