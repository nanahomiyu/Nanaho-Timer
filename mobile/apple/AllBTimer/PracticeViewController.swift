import SwiftUI
#if os(iOS)
import Combine
import UIKit

/// The practice screen: the persistent battle stage (UIKit / Core
/// Animation) with the SwiftUI screens over it. Presented full screen with
/// a cross-dissolve, landscape only (the battle is never portrait).
///
/// iPhone: ``PracticePresenter`` turns the app's mask to landscape before the
/// presentation, so UIKit presents straight into landscape, and this controller
/// gives the mask back once on dismissal (or a refused presentation). A phone
/// never asks iOS 26 to hold its orientation: a hold taken on the first, still
/// upright frame kept practice sideways under a portrait-shaped window. A round
/// needs the window scene AND the stage landscape (``PracticeController/sceneAdmits``).
///
/// iPad: an app that supports multitasking ignores the mask, so iPadOS lets the
/// window follow the device: upright it gets the landscape message
/// (`PracticeController.portrait`), and once the scene is really landscape
/// practice asks iPadOS 26+ to hold that orientation (`prefersInterfaceOrientationLocked`,
/// honoured while the scene fills the screen; Split View and Stage Manager
/// windows keep the message rule).
///
/// No white or black frame on the way in, out or through the rotation: the
/// view, the window behind it (during the turn) and every screen use the
/// night colour.
final class PracticeViewController: UIViewController, UIGestureRecognizerDelegate {
    let controller: PracticeController
    private var host: UIHostingController<PracticeScreensView>?
    private var cancellables = Set<AnyCancellable>()
    private var windowBackground: UIColor?
    private var windowBackgroundSaved = false
    private var armedFallback: DispatchWorkItem?
    /// Being dismissed: the iPad's hold ends here, not once iPadOS happens to ask again.
    private var leaving = false
    /// The landscape mask is this controller's to give back (iPhone).
    private var ownsOrientationLock = false
    /// The setup screen's controllers, refreshed after the dismissal: by then
    /// `presentingViewController` is already nil.
    private weak var presenter: UIViewController?
    private weak var rootPresenter: UIViewController?
    private var geometryWatch: NSKeyValueObservation?
    private var back: PracticeBackSwipe?
    private var backGesture: Int?
    /// Back with a swipe from the left edge, as from any pushed page. Off during a round: there
    /// HOME asks, and the edge belongs to the timer and the cards.
    let backEdge = UIScreenEdgePanGestureRecognizer()

    private static var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }

    init(model: TimerAppModel, store: PracticeStore = PracticeStore()) {
        controller = PracticeController(model: model, store: store)
        controller.landscapeGateArmed = false
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
        modalTransitionStyle = .crossDissolve
        controller.onFinish = { [weak self] in self?.dismiss(animated: true) }
        if Self.isPhone {
            // Unknown (no scene yet): the stage's size decides.
            controller.sceneAdmits = { [weak self] in self?.sceneIsLandscape ?? true }
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscape }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { .landscapeRight }
    @available(iOS 26.0, *)
    override var prefersInterfaceOrientationLocked: Bool {
        !leaving && Self.locksOrientation(
            phone: Self.isPhone, gateArmed: controller.landscapeGateArmed,
            portrait: controller.portrait, sceneLandscape: sceneIsLandscape
        )
    }
    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { controller.screen != .playing }
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .bottom }

    /// The iOS 26 orientation hold: never on a phone (the mask keeps it landscape; a hold
    /// taken while still upright froze it sideways); on iPad only once the gate is armed,
    /// the stage is landscape and the window scene itself reports landscape (nil: no scene,
    /// no hold). A hold taken upright would keep the message up until practice closes.
    nonisolated static func locksOrientation(phone: Bool, gateArmed: Bool, portrait: Bool, sceneLandscape: Bool?) -> Bool {
        !phone && gateArmed && !portrait && sceneLandscape == true
    }

    /// The window scene's own orientation, landscape or not (nil: not in a window yet).
    var sceneIsLandscape: Bool? {
        // Never loads the view: UIKit reads the hold before it exists.
        guard let scene = viewIfLoaded?.window?.windowScene else { return nil }
        if #available(iOS 26.0, *) {
            return scene.effectiveGeometry.interfaceOrientation.isLandscape
        }
        return scene.interfaceOrientation.isLandscape
    }

    /// Landscape by the view's size and, on a phone, by the scene too (nil scene: the size).
    private var landscapeNow: Bool {
        !PracticeController.isPortrait(view.bounds.size) && (!Self.isPhone || sceneIsLandscape != false)
    }

    override func loadView() {
        let root = UIView()
        root.backgroundColor = PracticeArt.nightUI
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // Its own, not only its window's: a second iPad window has none.
        ThemeManager.shared.$mode.sink { [weak self] in self?.overrideUserInterfaceStyle = ThemeManager.style($0) }
            .store(in: &cancellables)
        let stage = controller.stage
        stage.frame = view.bounds
        stage.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(stage)
        let host = UIHostingController(rootView: PracticeScreensView(controller: controller))
        host.view.backgroundColor = .clear
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addChild(host)
        view.addSubview(host.view)
        host.didMove(toParent: self)
        self.host = host
        back = PracticeBackSwipe(page: host.view.layer, controller: controller)
        backEdge.edges = .left
        backEdge.delegate = self
        backEdge.addTarget(self, action: #selector(backSwiped))
        view.addGestureRecognizer(backEdge)
        let box = UIHostingController(rootView: PracticeHomeBox(box: stage.boxHost.state))
        box.view.backgroundColor = .clear
        addChild(box)
        stage.boxHost.addSubview(box.view)
        box.didMove(toParent: self)
        // While a round plays (and no landscape message is up) the screens layer lets
        // every touch through to the scene; the HOME box is part of the scene.
        controller.$screen.combineLatest(controller.$homeBox, controller.$portrait)
            .sink { [weak self, weak host, weak stage] screen, box, portrait in
                let playing = screen == .playing && !portrait
                self?.backEdge.isEnabled = screen != .playing || portrait
                host?.view.isUserInteractionEnabled = !playing
                host?.view.accessibilityElementsHidden = playing
                stage?.accessibilityElementsHidden = !playing
                stage?.boxHost.accessibilityViewIsModal = playing && box
                // It still folds for a moment after an answer: nothing in it can be reached.
                stage?.boxHost.accessibilityElementsHidden = !box
            }
            .store(in: &cancellables)
        // An answer that goes on gives the focus back to HOME.
        controller.$homeBox.removeDuplicates().dropFirst().filter { !$0 }.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.focusHome() }
            .store(in: &cancellables)
        controller.$screen.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.setNeedsUpdateOfHomeIndicatorAutoHidden()
                self?.setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
            }
            .store(in: &cancellables)
        if #available(iOS 26.0, *) {
            controller.$portrait.removeDuplicates().dropFirst()
                .sink { [weak self] _ in
                    // The published value lands after this sink runs: ask on the next turn.
                    DispatchQueue.main.async { self?.setNeedsUpdateOfPrefersInterfaceOrientationLocked() }
                }
                .store(in: &cancellables)
        }
    }

    @objc private func backSwiped(_ g: UIScreenEdgePanGestureRecognizer) {
        backMoved(g.state, x: g.translation(in: view).x, speed: g.velocity(in: view).x)
    }

    func backMoved(_ state: UIGestureRecognizer.State, x: CGFloat, speed: CGFloat) {
        switch state {
        case .began:
            if let backGesture { back?.release(backGesture, goes: false, width: view.bounds.width) }
            backGesture = presentedViewController == nil ? back?.begin() : nil
        case .changed: if let backGesture { back?.follow(backGesture, x) }
        case .ended, .cancelled, .failed:
            guard let g = backGesture else { return }
            backGesture = nil
            let width = view.bounds.width
            back?.release(g, goes: state == .ended && PracticeBackSwipe.goes(x: x, speed: speed, width: width), width: width)
        default: break
        }
    }

    /// A page's vertical scroll waits for the edge, as under any pushed page.
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        g === backEdge && other.view is UIScrollView
    }

    /// VoiceOver's two finger scrub: back a page, and in a round what HOME does.
    override func accessibilityPerformEscape() -> Bool {
        guard presentedViewController == nil else { return false }
        if !controller.stepBack() { controller.homeBox ? controller.resumeRound() : controller.homeTapped() }
        return true
    }

    /// A keyboard on an iPad: Escape asks to leave (or goes on), 1 to 5 press the cards.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard presentedViewController == nil else { return super.pressesBegan(presses, with: event) }
        var rest = presses
        for press in presses {
            guard let key = press.key, key.modifierFlags.isDisjoint(with: [.command, .control, .alternate]),
                  controller.keyDown(key.keyCode, at: press.timestamp) else { continue }
            rest.remove(press)
        }
        if !rest.isEmpty { super.pressesBegan(rest, with: event) }
    }

    override var canBecomeFirstResponder: Bool { true }

    /// Where VoiceOver was last sent.
    private(set) weak var spokenFocus: UIView?

    private func focusHome() {
        guard controller.screen == .playing, !controller.homeBox, controller.stage.inputEnabled else { return }
        let home = controller.stage.homeButton
        spokenFocus = home
        UIAccessibility.post(notification: .screenChanged, argument: home)
        if KeyNavigation.shared.on { UIFocusSystem.focusSystem(for: view)?.requestFocusUpdate(to: home) }
    }

    /// iPhone, before the presentation (``PracticePresenter``): the app's mask turns
    /// landscape now, so UIKit presents straight into landscape. The window behind goes
    /// night first: the setup screen may turn with it.
    func takeOrientationLock(presenter: UIViewController, root: UIViewController?) {
        self.presenter = presenter
        rootPresenter = root
        guard Self.isPhone else { return }
        if let window = presenter.view.window { saveWindowBackground(window) }
        ownsOrientationLock = true
        AllBTimerAppDelegate.orientationLock = .landscape
        if #available(iOS 16.0, *) {
            root?.setNeedsUpdateOfSupportedInterfaceOrientations()
            if presenter !== root { presenter.setNeedsUpdateOfSupportedInterfaceOrientations() }
        }
    }

    /// UIKit refused the presentation: nothing of practice stays behind.
    func presentationRefused() {
        releaseOrientationLock()
        if windowBackgroundSaved, let window = presenter?.view.window ?? rootPresenter?.view.window {
            window.backgroundColor = windowBackground
            windowBackgroundSaved = false
        }
    }

    private func saveWindowBackground(_ window: UIWindow) {
        guard !windowBackgroundSaved else { return }
        windowBackgroundSaved = true
        windowBackground = window.backgroundColor
        window.backgroundColor = PracticeArt.nightUI
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        leaving = false
        presenter = presenter ?? presentingViewController
        // The rotation into landscape shows the window behind the turning
        // views at the corners: make it night for as long as practice is up.
        if let window = view.window ?? presentingViewController?.view.window { saveWindowBackground(window) }
        if view.window != nil || presentingViewController != nil { requestLandscapeOrientation() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if view.window != nil || presentingViewController != nil { requestLandscapeOrientation() }
        updateWindowAdvice()
        controller.stageDidAppearInWindow()
        becomeFirstResponder()
        watchSceneGeometry()
        if landscapeNow || !Self.isPhone {
            armLandscapeGateNow()
        } else {
            // Allow the iPhone rotation animation to finish before showing the portrait gate.
            armedFallback?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.armLandscapeGateNow() }
            armedFallback = work
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(350), execute: work)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateWindowAdvice()
        if !controller.landscapeGateArmed, landscapeNow {
            armLandscapeGateNow()
        }
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        // The scene's orientation can settle after the last layout: read both again at the end.
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in self?.recheckOrientation() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // The mask goes back with the dismissal, so UIKit turns the setup screen back as part of it.
        if isBeingDismissed {
            releaseOrientationLock()
            leaving = true
            if #available(iOS 26.0, *) { setNeedsUpdateOfPrefersInterfaceOrientationLocked() }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        MascotCover.shared.checkNow(closing: true)
        armedFallback?.cancel()
        armedFallback = nil
        geometryWatch?.invalidate()
        geometryWatch = nil
        let refresh = releaseOrientationLock() || isBeingDismissed || presentingViewController == nil
        controller.stageDidDisappear()
        if windowBackgroundSaved,
           let window = presenter?.view.window ?? rootPresenter?.view.window ?? UIApplication.shared.practiceKeyWindow {
            window.backgroundColor = windowBackground
            windowBackgroundSaved = false
        }
        guard refresh else { return }
        if #available(iOS 26.0, *) {
            // iPadOS keeps the last answer until the controller now in charge asks it to read again.
            for c in [presenter, rootPresenter] { c?.setNeedsUpdateOfPrefersInterfaceOrientationLocked() }
        }
        if Self.isPhone { refreshPresenterGeometry() }
    }

    private func updateWindowAdvice() {
        guard let window = viewIfLoaded?.window, let scene = window.windowScene else { return }
        let space = scene.screen.coordinateSpace
        controller.updateWindow(window: window.convert(window.bounds, to: space), screen: space.bounds,
                                pad: traitCollection.userInterfaceIdiom == .pad)
    }

    /// Re-reads the orientation once a turn or a scene geometry change has landed: the
    /// gate, a round's admission and (iPad) the iOS 26 hold.
    private func recheckOrientation() {
        guard isViewLoaded, view.window != nil else { return }
        updateWindowAdvice()
        if !controller.landscapeGateArmed, landscapeNow {
            armLandscapeGateNow()
        } else {
            controller.stageResized(view.bounds.size)
        }
        if #available(iOS 26.0, *) { setNeedsUpdateOfPrefersInterfaceOrientationLocked() }
    }

    private func watchSceneGeometry() {
        guard geometryWatch == nil, #available(iOS 16.0, *), let scene = view.window?.windowScene else { return }
        geometryWatch = scene.observe(\.effectiveGeometry, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.recheckOrientation() }
        }
    }

    private func requestLandscapeOrientation() {
        guard #available(iOS 16.0, *) else { return }
        guard let scene = view.window?.windowScene
            ?? presentingViewController?.view.window?.windowScene else { return }
        setNeedsUpdateOfSupportedInterfaceOrientations()
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscape)) { [weak self] error in
            #if DEBUG
            NSLog("Practice: landscape geometry request failed: %@", String(describing: error))
            #endif
            // Whatever iOS did instead, the gate and the admission read it again.
            DispatchQueue.main.async { self?.recheckOrientation() }
        }
    }

    private func armLandscapeGateNow() {
        armedFallback?.cancel()
        armedFallback = nil
        guard !controller.landscapeGateArmed else { return }
        controller.landscapeGateArmed = true
        controller.stageResized(view.bounds.size)
        if #available(iOS 26.0, *) { setNeedsUpdateOfPrefersInterfaceOrientationLocked() }
    }

    /// Gives the app's mask back, once. True when this call gave it back.
    @discardableResult
    private func releaseOrientationLock() -> Bool {
        guard ownsOrientationLock else { return false }
        ownsOrientationLock = false
        AllBTimerAppDelegate.orientationLock = .all
        if #available(iOS 16.0, *) {
            rootPresenter?.setNeedsUpdateOfSupportedInterfaceOrientations()
            if presenter !== rootPresenter { presenter?.setNeedsUpdateOfSupportedInterfaceOrientations() }
        }
        return true
    }

    /// After the dismissal: the setup screen asks for its own orientations again and lays
    /// out afresh, so no landscape safe area from practice outlives it (a tap landing a
    /// row below the finger until the app restarted).
    private func refreshPresenterGeometry() {
        guard let root = rootPresenter ?? presenter else { return }
        if #available(iOS 16.0, *) {
            root.setNeedsUpdateOfSupportedInterfaceOrientations()
            if let scene = root.view.window?.windowScene {
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: root.supportedInterfaceOrientations)) { error in
                    #if DEBUG
                    NSLog("Practice: setup geometry request failed: %@", String(describing: error))
                    #endif
                }
            }
        }
        root.view.setNeedsLayout()
        root.view.layoutIfNeeded()
        DispatchQueue.main.async { [weak root] in
            root?.view.setNeedsLayout()
            root?.view.layoutIfNeeded()
        }
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        controller.stage.setNeedsLayout()
    }
}

extension UIApplication {
    var practiceKeyWindow: UIWindow? {
        connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow }
    }
}

/// Opens battle practice over whatever is on screen.
@MainActor
enum PracticePresenter {
    static func present(model: TimerAppModel) {
        guard let window = UIApplication.shared.practiceKeyWindow, var top = window.rootViewController else { return }
        while let next = top.presentedViewController { top = next }
        if top is PracticeViewController { return }
        let practice = PracticeViewController(model: model)
        // iPhone: the mask is landscape before UIKit starts the presentation.
        practice.takeOrientationLock(presenter: top, root: window.rootViewController)
        top.present(practice, animated: true)
        MascotCover.shared.checkNow()
        // UIKit sets the presenter at once when it accepts; nil: refused (already presenting).
        if practice.presentingViewController == nil { practice.presentationRefused() }
    }
}

#endif

/// Featured practice entry, shared by the phone, tablet and Mac.
struct PracticeEntryCard: View {
    let model: TimerAppModel
    @ObservedObject private var localization = LocalizationManager.shared
    @Environment(\.setupPalette) private var palette
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "target")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(palette.onPrimary)
                    .frame(width: 44, height: 44)
                    .background(palette.primary, in: RoundedRectangle(cornerRadius: SetupRadius.tile, style: .continuous))
                    .accessibilityHidden(true)
                Text(localization.t("practice_entry_title"))
                    .uiText(20, bold: true, relativeTo: .title2)
                    .foregroundStyle(palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
            Text(localization.t("practice_entry_body"))
                .uiText(SetupType.body, relativeTo: .body)
                .foregroundStyle(contrast == .increased ? palette.ink : palette.ink2)
                .fixedSize(horizontal: false, vertical: true)
            PrimaryPillButton(standalone: false, title: localization.t("practice_entry_button"), systemImage: "play.fill") {
                PracticePresenter.present(model: model)
            }
            .fixedSize()
            .accessibilityLabel(localization.t("practice_entry_button"))
            .accessibilityHint(localization.t("practice_entry_body"))
            .accessibilityIdentifier("practice_entry_button")
        }
        .padding(SetupSize.card)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            SetupCardBackground().overlay {
                RoundedRectangle(cornerRadius: SetupRadius.card, style: .continuous)
                    .inset(by: 1)
                    .fill(LinearGradient(
                        stops: [.init(color: palette.pick, location: 0), .init(color: palette.pick.opacity(0), location: 0.6)],
                        startPoint: .leading, endPoint: .trailing
                    ))
                    .allowsHitTesting(false)
            }
        }
        #if DEBUG
        .onAppear {
            // Once per launch: the card reappears when practice closes.
            if ProcessInfo.processInfo.arguments.contains("-practiceOpen"), !Self.debugOpened {
                Self.debugOpened = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { PracticePresenter.present(model: model) }
            }
        }
        #endif
    }

    #if DEBUG
    private static var debugOpened = false
    #endif
}
