import AVFoundation
import Combine
import Metal
import QuartzCore
import SwiftUI
#if canImport(UIKit)
import UIKit
import UIKit.UIGestureRecognizerSubclass
#else
import AppKit
#endif

/*
 * The platform half of her stage: her assets in the bundle, her voice
 * (AVAudioPlayer), the wake of her loop (display link / one-shot timer), the
 * Metal view in SwiftUI and the finger / pointer watch that turns her gaze.
 * Nothing here runs while she is absent.
 */

/// Her built assets in the app bundle (`Mascot/`, copied by the build unless it is told not to).
enum MascotAssets {
    /// Her folder in the bundle, or nil: a build without her (no header button, no corner).
    static let folder: URL? = {
        guard let url = Bundle.main.url(forResource: "Mascot", withExtension: nil),
              FileManager.default.fileExists(atPath: url.appendingPathComponent("figure.json").path),
              FileManager.default.fileExists(atPath: url.appendingPathComponent("manifest.json").path)
        else { return nil }
        return url
    }()

    /// Suppress automatic startup inside an XCTest host to avoid creating a second stage.
    static let underTests = AppDefaults.underTests

    /// Shown in this run at all (bundled, and not the unit-test host).
    static var bundled: Bool { folder != nil && !underTests }

    /// Her manifest, parsed once (about 45 KB; the corner's size rule reads her box and hit mask).
    @MainActor static var manifest: MascotManifest? = {
        guard let folder else { return nil }
        return try? MascotManifest.parse(Data(contentsOf: folder.appendingPathComponent("manifest.json")))
    }()

    /// The header button's picture (the app icon, 96 px).
    static let icon: CGImage? = {
        guard let data = folder.flatMap({ try? Data(contentsOf: $0.appendingPathComponent("icon.webp")) }) else { return nil }
        return MascotRenderer.decodeImage(data)
    }()

    /// What her live stage needs, read and decoded off the main thread.
    struct Loaded: @unchecked Sendable {
        let figure: MascotFigure
        let image: CGImage
        let staging: MascotStaging?
        /// Her shader and texture on the system's device (nil: no Metal).
        let gpu: MascotGPU?
    }

    static func load(_ folder: URL) throws -> Loaded {
        let figure = try MascotFigure.load(Data(contentsOf: folder.appendingPathComponent("figure.json")))
        guard let image = MascotRenderer.decodeImage(try Data(contentsOf: folder.appendingPathComponent("figure.webp"))) else {
            throw SpineFormatError("figure texture does not decode")
        }
        let staging = (try? Data(contentsOf: folder.appendingPathComponent("staging.json"))).flatMap { try? MascotStaging.load($0) }
        let gpu = MTLCreateSystemDefaultDevice().flatMap { try? MascotGPU(device: $0, image: image) }
        return Loaded(figure: figure, image: image, staging: staging, gpu: gpu)
    }
}

/**
 * Her read-only parts (the parsed figure, the decoded texture, the compiled shader), made
 * once off the main thread and shared by the stages: the setup guide takes her corner's
 * place and gives it back, and each used to load, decode, compile and upload it all again.
 * Kept `keepS` after the last stage has gone, then released (hidden, she costs nothing).
 */
@MainActor
final class MascotShared {
    static let current = MascotShared()
    private let keepS: Double
    private let load: @Sendable (URL) throws -> MascotAssets.Loaded
    private var loaded: Task<MascotAssets.Loaded, Error>?
    private var loadId = 0
    private var users = 0
    private var expiry: Task<Void, Never>?

    init(keepS: Double = 10, load: @escaping @Sendable (URL) throws -> MascotAssets.Loaded = { try MascotAssets.load($0) }) {
        self.keepS = keepS
        self.load = load
    }

    /// Her parts for one more stage; each call is paired with a `release`.
    func hold(_ folder: URL) -> Task<MascotAssets.Loaded, Error> {
        users += 1
        expiry?.cancel()
        expiry = nil
        if let loaded { return loaded }
        let load = load
        loadId += 1
        let id = loadId
        let task = Task {
            do {
                return try await Task.detached(priority: .userInitiated) { try load(folder) }.value
            } catch {
                // Not kept: the next stage that needs her tries again. A newer load stays.
                if id == loadId { loaded = nil }
                throw error
            }
        }
        loaded = task
        return task
    }

    func release() {
        users = max(0, users - 1)
        guard users == 0 else { return }
        expiry = Task { [weak self, keepS] in
            try? await Task.sleep(nanoseconds: UInt64(keepS * 1e9))
            guard !Task.isCancelled else { return }
            self?.drop()
        }
    }

    /// Forgets the parts (their device was removed): the next stage loads them anew.
    func drop() {
        loaded = nil
    }
}

#if canImport(UIKit)
/**
 * iOS: something presented over the setup screen, read from the window's root controller.
 * A sheet, an alert, a popover (the pickers) or a full-screen cover covers her (absent under
 * the last). Everything the app presents says so as it opens and
 * closes (`tellsMascot`, `PracticePresenter`), and her stage reads it when the screen
 * returns. Only the system's own panels (Look Up, Translate and Share on a selected text)
 * open unannounced: a look twice a second finds those, only while she is drawn.
 */
@MainActor
final class MascotCover: ObservableObject {
    static let shared = MascotCover()
    /// A sheet, an alert, a menu or a full-screen cover is over the setup screen.
    @Published private(set) var covered = false
    /// It hides the setup screen whole (a full-screen cover): she pauses.
    @Published private(set) var hidesSetup = false
    private var timer: DispatchSourceTimer?
    var watching: Bool { timer != nil }

    func watch(_ on: Bool) {
        if on { checkNow() }
        guard on != watching else { return }
        if on {
            let t = DispatchSource.makeTimerSource(queue: .main)
            t.schedule(deadline: .now() + .milliseconds(500), repeating: .milliseconds(500), leeway: .milliseconds(100))
            t.setEventHandler { [weak self] in MainActor.assumeIsolated { _ = self?.checkNow() } }
            t.resume()
            timer = t
        } else {
            timer?.cancel()
            timer = nil
        }
    }

    /// What `presented` (the setup root's presented controller) means for her.
    static func read(_ p: UIViewController?) -> (covered: Bool, hidesSetup: Bool) {
        guard let p else { return (false, false) }
        // An alert has a style of its own choosing: always a dialog, never a whole cover.
        let dialog = p is UIAlertController
        let whole = !dialog && (p.modalPresentationStyle == .fullScreen || p.modalPresentationStyle == .overFullScreen)
        return (true, whole)
    }

    /// Looks now (her start call reads it at its instant); returns whether something covers her.
    /// `closing`: said by a presentation as it goes, while UIKit may still hold it.
    @discardableResult
    func checkNow(closing: Bool = false) -> Bool {
        let p = MascotPointerWatch.keyWindow()?.rootViewController?.presentedViewController
        let r = Self.read(closing && p?.isBeingDismissed == true ? nil : p)
        if r.covered != covered { covered = r.covered }
        if r.hidesSetup != hidesSetup { hidesSetup = r.hidesSetup }
        return r.covered
    }

    /// The sheet over the setup screen hides all of `canvas` (window points) as it stands on the
    /// screen now, halfway up or under a finger too.
    func conceals(_ canvas: CGRect) -> Bool {
        guard let window = MascotPointerWatch.keyWindow(), let p = window.rootViewController?.presentedViewController,
              p.presentationController is UISheetPresentationController, let sheet = p.viewIfLoaded, sheet.window === window
        else { return false }
        let shown = sheet.layer.presentation() ?? sheet.layer
        let rect = shown.convert(shown.bounds, to: window.layer.presentation() ?? window.layer)
        return MascotLayout.hides(rect, canvas, window: window.bounds)
    }
}
#else
/**
 * macOS: an open popover (the pickers), or a sheet or an alert attached to the setup window,
 * covers her. Every popover and sheet posts
 * its opening and its close.
 */
@MainActor
final class MascotPopovers: ObservableObject {
    private struct WeakPopover {
        weak var popover: NSPopover?
    }

    static let shared = MascotPopovers()
    /// A popover is open, or a sheet (an editor, an alert) is attached to the setup window.
    @Published private(set) var covered = false
    /// The setup window: only its own sheets cover her (practice and the tracker have theirs).
    weak var setup: NSWindow?
    private var shown = Set<ObjectIdentifier>()
    private var popovers: [ObjectIdentifier: WeakPopover] = [:]
    private var observers: [NSObjectProtocol] = []
    private var publishScheduled = false

    /// Synchronous snapshot of whether any popover or sheet is currently open
    /// (safe to read from AppKit key monitors before the deferred `@Published`
    /// notification lands on the next run-loop turn).
    var hasOpenPresentation: Bool { !shown.isEmpty }

    @discardableResult
    func dismissOpenPopovers() -> Bool {
        let live = popovers.values.compactMap(\.popover)
        guard !live.isEmpty else { return false }
        for popover in live {
            popover.performClose(nil)
        }
        return true
    }

    private func schedulePublish() {
        guard !publishScheduled else { return }
        publishScheduled = true
        // Defer `@Published` writes out of AppKit's synchronous popover/sheet
        // notifications, which can fire during a SwiftUI layout/view update.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.publishScheduled = false
            self.checkNow()
        }
    }

    /// Reads what is open now; returns whether it covers her.
    @discardableResult
    func checkNow() -> Bool {
        let now = popovers.values.contains { $0.popover != nil } || setup?.attachedSheet != nil
        if covered != now { covered = now }
        return now
    }

    /// The attached sheet hides all of `canvas` (window points): only in a small setup window.
    func conceals(_ canvas: CGRect) -> Bool {
        guard let setup, let sheet = setup.attachedSheet, let content = setup.contentView else { return false }
        let f = setup.convertFromScreen(sheet.frame)
        let rect = CGRect(x: f.minX, y: content.bounds.height - f.maxY, width: f.width, height: f.height)
        return MascotLayout.hides(rect, canvas, window: content.bounds)
    }

    init() {
        let center = NotificationCenter.default
        let popoverObs = [(NSPopover.willShowNotification, true), (NSPopover.didCloseNotification, false)].map { name, on in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let popover = note.object as? NSPopover else { return }
                let id = ObjectIdentifier(popover)
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if on {
                        self.shown.insert(id)
                        self.popovers[id] = WeakPopover(popover: popover)
                    } else {
                        self.shown.remove(id)
                        self.popovers.removeValue(forKey: id)
                    }
                    self.schedulePublish()
                }
            }
        }
        let sheetObs = [(NSWindow.willBeginSheetNotification, true), (NSWindow.didEndSheetNotification, false)].map { name, on in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let win = note.object as? NSWindow else { return }
                let id = ObjectIdentifier(win)
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if on { self.shown.insert(id) } else { self.shown.remove(id) }
                    self.schedulePublish()
                }
            }
        }
        observers = popoverObs + sheetObs
    }
}

/// One name for what covers her, on both systems.
typealias MascotCover = MascotPopovers
#endif

extension View {
    /// On the content of everything the app presents over the setup screen: her cover is read as
    /// it opens and as it goes. (The Mac's sheets and popovers post that themselves.)
    @ViewBuilder
    func tellsMascot() -> some View {
        #if os(iOS)
        onAppear { MascotCover.shared.checkNow() }
            .onDisappear { MascotCover.shared.checkNow(closing: true) }
        #else
        self
        #endif
    }
}

/// Her voice: one AVAudioPlayer at a time, released when the line ends.
@MainActor
final class MascotAudioVoice: NSObject, MascotVoice, AVAudioPlayerDelegate {
    /// A voice stopped while it sounds fades out over this long (s): no click.
    static let fadeS = 0.15

    private(set) var player: AVAudioPlayer?
    private var ended: (() -> Void)?
    /// A clip loaded for a line that waits for her body.
    private var ready: AVAudioPlayer?
    /// The replaced voice, over for everyone, while it fades.
    private(set) var fading: AVAudioPlayer?

    func prepare(_ url: URL) {
        stop()
        guard let p = try? AVAudioPlayer(contentsOf: url) else { return }
        Self.settleSession()
        p.prepareToPlay()
        ready = p
    }

    func play(_ url: URL, from offset: Double, ended: @escaping () -> Void) -> Bool {
        let loaded = ready?.url == url ? ready : nil
        stop()
        guard let p = loaded ?? (try? AVAudioPlayer(contentsOf: url)) else { return false }
        Self.settleSession()
        p.delegate = self
        if offset > 0 { p.currentTime = offset }
        // Never two at once: one that still fades is silent now.
        endFade()
        guard p.play() else { return false }
        player = p
        self.ended = ended
        return true
    }

    private static func settleSession() {
        #if os(iOS)
        // Her voice mixes with the user's audio and follows the ring / silent switch when
        // no PiP card floats: the launch's `.soloAmbient` becomes `.ambient`. A PiP card
        // keeps `.playback` from its Start until it stops; iOS ends a floating card whose
        // session leaves `.playback`, so never switch away from `.playback` while it holds.
        let session = AVAudioSession.sharedInstance()
        if session.category == .soloAmbient || (session.category == .playback && !PiPTimerController.sessionIsPlayback) {
            try? session.setCategory(.ambient)
        }
        #endif
    }

    var time: Double? {
        guard let p = player, p.isPlaying else { return nil }
        return p.currentTime
    }

    /**
     * Nanaho stays audible while PiP floats rather than silencing her lines and
     * practice start calls. The `.playback` session stays held for the card's
     * life (above) so iOS never ends PiP.
     */
    static var silenced: Bool { false }

    func pause() {
        player?.pause()
        // Loaded again when its line begins: nothing of hers holds the audio while she is away.
        ready = nil
        endFade()
    }

    func resume() { player?.play() }

    /// Over at once for its host; what sounds fades out first.
    func stop() {
        ready = nil
        ended = nil
        guard let p = player else { return }
        player = nil
        p.delegate = nil
        endFade()
        guard p.isPlaying else { return p.stop() }
        fading = p
        p.setVolume(0, fadeDuration: Self.fadeS)
        // Holds the player, not this voice: a stage that is gone still ends its sound.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.fadeS) { [weak self] in
            p.stop()
            MainActor.assumeIsolated { if self?.fading === p { self?.fading = nil } }
        }
    }

    func hush() { endFade() }

    private func endFade() {
        fading?.stop()
        fading = nil
    }

    /// A finished player on its way to the main thread (only compared there).
    private struct Report: @unchecked Sendable { let player: AVAudioPlayer }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        // Held until then: another player cannot get its address meanwhile.
        let report = Report(player: player)
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard self.player === report.player else { return }
                let done = self.ended
                self.ended = nil
                done?()
            }
        }
    }
}

/// Her loop's wake: waits of 34 ms or less ride the display's frames (a one-shot
/// display link, paced at most 60 Hz), longer ones a one-shot main-queue timer.
/// macOS 13 has no view display link: the timer only.
@MainActor
final class MascotFramePump: NSObject, MascotWake {
    private var timer: DispatchSourceTimer?
    private var fire: (() -> Void)?
    #if canImport(UIKit)
    private(set) var link: CADisplayLink?
    #else
    /// The view whose screen paces the link (macOS 14+).
    weak var view: NSView?
    private var link: AnyObject?
    #endif

    private(set) var displayTime: Double?
    private var lastLinkFps: Float = 0
    private var requestedVsync = false

    func schedule(after ms: Double, fps: Float?, _ fire: @escaping () -> Void) {
        self.fire = fire
        if let fps, startLink(fps: fps) {
            if !requestedVsync { timer?.schedule(deadline: .distantFuture, repeating: .never) }
            requestedVsync = true
            return
        }
        requestedVsync = false
        pauseLink()
        let source: DispatchSourceTimer
        if let timer {
            source = timer
        } else {
            source = DispatchSource.makeTimerSource(queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !self.requestedVsync else { return }
                    self.wake()
                }
            }
            source.resume()
            timer = source
        }
        source.schedule(deadline: .now() + .nanoseconds(Int(max(0, ms) * 1e6)), repeating: .never, leeway: .nanoseconds(500_000))
    }

    func cancel() {
        // wake() already consumed this callback. Let tick pause the link
        // only if the director doesn't request another frame during it.
        guard fire != nil else { return }
        fire = nil
        requestedVsync = false
        timer?.schedule(deadline: .distantFuture, repeating: .never)
        pauseLink()
    }

    /// Stops for good (she is going away).
    func invalidate() {
        cancel()
        timer?.cancel()
        timer = nil
        #if canImport(UIKit)
        link?.invalidate()
        link = nil
        #else
        if #available(macOS 14, *) { (link as? CADisplayLink)?.invalidate() }
        link = nil
        #endif
    }

    private func wake() {
        let f = fire
        fire = nil
        f?()
    }

    #if canImport(UIKit)
    /// Run loop mode used for the display link (`.common` keeps Nanaho alive during scroll tracking).
    static let linkRunLoopMode: RunLoop.Mode = .common

    private func startLink(fps: Float) -> Bool {
        if link == nil {
            let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
            // `.common` mode keeps Nanaho animating and tracking finger gaze smoothly
            // during UIScrollView tracking and deceleration. Core Animation composites
            // at the highest requested rate, so ProMotion 120 Hz scrolling is unaffected
            // while her link wakes at 30/60 Hz.
            l.add(to: .main, forMode: Self.linkRunLoopMode)
            link = l
            lastLinkFps = 0
        }
        if let l = link, fps != lastLinkFps {
            lastLinkFps = fps
            l.preferredFrameRateRange = fps <= 30
                ? CAFrameRateRange(minimum: 24, maximum: 30, preferred: 30)
                : CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        }
        if link?.isPaused != false { link?.isPaused = false }
        return true
    }

    private func pauseLink() { link?.isPaused = true }

    #else
    private func startLink(fps: Float) -> Bool {
        guard #available(macOS 14, *) else { return false }
        let l: CADisplayLink
        if let existing = link as? CADisplayLink {
            l = existing
        } else {
            guard let view else { return false }
            l = view.displayLink(target: self, selector: #selector(tick(_:)))
            l.add(to: .main, forMode: .common)
            link = l
            lastLinkFps = 0
        }
        if fps != lastLinkFps {
            lastLinkFps = fps
            l.preferredFrameRateRange = fps <= 30
                ? CAFrameRateRange(minimum: 24, maximum: 30, preferred: 30)
                : CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        }
        if l.isPaused { l.isPaused = false }
        return true
    }

    private func pauseLink() {
        if #available(macOS 14, *) { (link as? CADisplayLink)?.isPaused = true }
    }

    #endif

    @available(macOS 14, *)
    @objc func tick(_ link: CADisplayLink) {
        guard requestedVsync else { return }
        displayTime = link.targetTimestamp * 1000
        wake()
        displayTime = nil
        if fire == nil { requestedVsync = false }
        if !requestedVsync && !link.isPaused { link.isPaused = true }
    }
}

extension MascotMetalView: MascotPictureSink {}

/// Her Metal view in SwiftUI (the stage model owns it; its frame is her canvas).
#if canImport(UIKit)
struct MascotFigureHost: UIViewRepresentable {
    let view: MascotMetalView

    func makeUIView(context: Context) -> MascotMetalView { view }
    func updateUIView(_ uiView: MascotMetalView, context: Context) {}
}
#else
struct MascotFigureHost: NSViewRepresentable {
    let view: MascotMetalView

    func makeNSView(context: Context) -> MascotMetalView { view }
    func updateNSView(_ nsView: MascotMetalView, context: Context) {}
}
#endif

/**
 * Her gaze and the bubble's scroll rule need the finger / pointer anywhere on the
 * setup screen, which her own views never see. iOS: a window-level recogniser that
 * only watches (it never recognises, cancels or delays a touch). macOS: local event
 * monitors for pointer moves, drags and scrolls. Installed only while she is live.
 */
@MainActor
final class MascotPointerWatch {
    /// A finger or the pointer moved, in window points (y down).
    var moved: ((CGPoint) -> Void)?
    /// A finger or a click went down anywhere (never consumed).
    var pressed: (() -> Void)?
    /// A key or activity elsewhere in this app resets idle without touching the bubble.
    var interacted: (() -> Void)?

    #if canImport(UIKit)
    private var recognizer: Watcher?
    private var hoverRecognizer: HoverWatcher?
    private weak var window: UIWindow?

    /// Watches `preferred` (or the key window); false when there is none yet.
    @discardableResult
    func install(in preferred: UIWindow? = nil) -> Bool {
        guard let target = preferred ?? Self.keyWindow() else { return false }
        if recognizer != nil, window === target { return true }
        remove()
        let r = Watcher()
        r.owner = self
        target.addGestureRecognizer(r)
        let hover = HoverWatcher(target: self, action: #selector(handleHover(_:)))
        target.addGestureRecognizer(hover)
        recognizer = r
        hoverRecognizer = hover
        self.window = target
        return true
    }

    func remove() {
        if let r = recognizer { window?.removeGestureRecognizer(r) }
        if let h = hoverRecognizer { window?.removeGestureRecognizer(h) }
        recognizer = nil
        hoverRecognizer = nil
        window = nil
    }

    @objc private func handleHover(_ gr: UIHoverGestureRecognizer) {
        guard gr.state == .began || gr.state == .changed, let view = gr.view else { return }
        moved?(gr.location(in: view))
    }

    static func keyWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first { $0.isKeyWindow }
    }

    private final class HoverWatcher: UIHoverGestureRecognizer, UIGestureRecognizerDelegate, MascotPassiveRecognizer {
        override init(target: Any?, action: Selector?) {
            super.init(target: target, action: action)
            delegate = self
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }
    }

    final class Watcher: UIGestureRecognizer, UIGestureRecognizerDelegate, MascotPassiveRecognizer {
        weak var owner: MascotPointerWatch?
        /// A second finger never steals the gaze target.
        private weak var tracked: UITouch?

        override init(target: Any?, action: Selector?) {
            super.init(target: target, action: action)
            cancelsTouchesInView = false
            delaysTouchesBegan = false
            delaysTouchesEnded = false
            delegate = self
        }

        convenience init() { self.init(target: nil, action: nil) }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            if tracked == nil, let t = touches.first {
                tracked = t
                let p = t.location(in: view)
                owner?.moved?(p)
            }
            owner?.pressed?()
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
            guard let t = tracked, touches.contains(t) else { return }
            let p = t.location(in: view)
            owner?.moved?(p)
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            lift(touches)
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
            lift(touches)
        }

        override func reset() {
            super.reset()
            tracked = nil
        }

        private func lift(_ touches: Set<UITouch>) {
            if let t = tracked, touches.contains(t) {
                tracked = nil
                state = .failed
            } else if tracked == nil {
                state = .failed
            }
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }
    }
    #else
    private var monitor: Any?
    private weak var window: NSWindow?
    private var acceptedMoves = false

    /// Only the window containing her figure supplies gaze coordinates and bubble presses.
    @discardableResult
    func install(in window: NSWindow?) -> Bool {
        if monitor != nil { return true }
        guard let window else { return false }
        self.window = window
        acceptedMoves = window.acceptsMouseMovedEvents
        window.acceptsMouseMovedEvents = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: [
            .mouseMoved, .leftMouseDragged, .scrollWheel, .leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown,
        ]) { [weak self] e in
            MainActor.assumeIsolated { self?.observe(e) }
            return e
        }
        return true
    }

    func observe(_ event: NSEvent) {
        guard let window, event.window === window, let content = window.contentView else {
            interacted?()
            return
        }
        switch event.type {
        case .mouseMoved, .leftMouseDragged:
            let p = event.locationInWindow
            moved?(CGPoint(x: p.x, y: content.bounds.height - p.y))
        case .leftMouseDown: pressed?()
        default: interacted?()
        }
    }

    func remove() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        window?.acceptsMouseMovedEvents = acceptedMoves
        monitor = nil
        window = nil
    }
    #endif
}
