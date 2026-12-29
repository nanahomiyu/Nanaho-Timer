import Combine
import QuartzCore

/// A practice page under a back swipe, on iPhone, iPad and the Mac: it follows the fingers off
/// the court, then the page before it fades in (or practice closes, from its first page). With
/// reduced motion or under the landscape message nothing follows and the step is plain. The
/// layer's own contents move, not the view: a moved view gets new safe areas and lays its page
/// out again under the finger.
///
/// One step at a time: a gesture holds the number ``begin()`` gave it until it has gone back or
/// settled. Another one gets none, and a page or the message that changes meanwhile (a key, a
/// report, a turn) takes the number away and puts the layer back.
@MainActor
final class PracticeBackSwipe {
    private enum Phase { case idle, following, leaving }

    private let page: CALayer
    private let controller: PracticeController
    private var phase = Phase.idle
    private var gesture = 0
    private var changes = Set<AnyCancellable>()

    init(page: CALayer, controller: PracticeController) {
        self.page = page
        self.controller = controller
        controller.$screen.removeDuplicates().dropFirst().sink { [weak self] _ in self?.cancel() }.store(in: &changes)
        controller.$portrait.removeDuplicates().dropFirst().sink { [weak self] _ in self?.cancel() }.store(in: &changes)
    }

    /// Whether a drag of `x` let go at `speed` (points a second) goes back.
    static func goes(x: CGFloat, speed: CGFloat, width: CGFloat) -> Bool {
        x > 0 && x + speed * 0.2 > width * 0.4
    }

    /// The new gesture's number; nil where there is no way back or a step is under way.
    func begin() -> Int? {
        guard phase == .idle, controller.mayStepBack else { return nil }
        gesture += 1
        phase = .following
        return gesture
    }

    func follow(_ g: Int, _ x: CGFloat) {
        guard g == gesture, phase == .following else { return }
        slide(to: max(0, x), animated: false)
    }

    /// The fingers are up: the rest of the way off and then back, or into its place again.
    func release(_ g: Int, goes: Bool, width: CGFloat) {
        guard g == gesture, phase == .following else { return }
        guard goes else {
            phase = .idle
            return slide(to: 0, animated: true)
        }
        phase = .leaving
        guard !still, page.sublayerTransform.m41 < width else { return arrive(g) }
        slide(to: width, animated: true) { [weak self] in self?.arrive(g) }
    }

    private func arrive(_ g: Int) {
        guard g == gesture, phase == .leaving else { return }
        phase = .idle
        guard !still else {
            controller.stepBack()
            return
        }
        // Practice closes over the bare court.
        let closes = controller.screen == .home
        controller.stepBack(animated: false)
        guard !closes else { return }
        slide(to: 0, animated: false)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.duration = 0.22
        page.add(fade, forKey: "back")
    }

    private func cancel() {
        guard phase != .idle else { return }
        phase = .idle
        slide(to: 0, animated: false)
    }

    private var still: Bool { controller.reducedMotion || controller.portrait }

    private func slide(to x: CGFloat, animated: Bool, then: (() -> Void)? = nil) {
        let x = still ? 0 : x
        let now = page.presentation()?.sublayerTransform ?? page.sublayerTransform
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let then { CATransaction.setCompletionBlock { MainActor.assumeIsolated(then) } }
        page.removeAnimation(forKey: "slide")
        page.sublayerTransform = CATransform3DMakeTranslation(x, 0, 0)
        if animated {
            let move = CABasicAnimation(keyPath: "sublayerTransform")
            move.fromValue = now
            move.duration = 0.2
            move.timingFunction = CAMediaTimingFunction(name: .easeOut)
            page.add(move, forKey: "slide")
        }
        CATransaction.commit()
    }
}

#if os(macOS)
/// Which way two fingers on the trackpad go: decided once, on their first few points.
struct PracticeSwipeStart {
    private var sum = CGSize.zero
    private var open = true

    /// True once, when they go right (back) rather than up, down or left.
    mutating func goesBack(dx: CGFloat, dy: CGFloat) -> Bool {
        guard open else { return false }
        sum.width += dx
        sum.height += dy
        guard max(abs(sum.width), abs(sum.height)) >= 4 else { return false }
        open = false
        return sum.width > 2 * abs(sum.height)
    }
}
#endif
