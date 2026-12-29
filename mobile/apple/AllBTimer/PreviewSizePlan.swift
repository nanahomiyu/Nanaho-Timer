import SwiftUI

/// Every host uses the same preview scale. The close-up reaches the edge
/// of the stage at 300 %. On macOS the map shows the timer's true share
/// of the screen. Keep all dimensions in points without rounding.
/// Nothing but the close-up's scale and the map's bar depends on the percentage.
struct PreviewSizePlan: Equatable {
    /// The stage, its height already resolved (``pageHeight(width:face:)`` or fixed).
    let stage: CGSize
    /// The timer at 100 %, with its offsets and aids.
    let face: CGSize
    let screen: CGSize
    /// Compact: the map beside the close-up instead of under it.
    let strip: Bool
    /// Where the close-up may draw, and its middle.
    let room: CGSize
    let centre: CGPoint
    let map: CGRect

    static let maxPercent: CGFloat = 3
    /// The page's tallest stage.
    static let maxHeight: CGFloat = 232

    static func pageHeight(width: CGFloat, face: CGSize) -> CGFloat {
        min(maxHeight, max(168, 88 + 3 * face.height * min(1, (width - 32) / (3 * max(face.width, 1)))))
    }

    /// Stage without a screen map (iOS PiP preview): skips screen bounds and map geometry.
    init(stage: CGSize, face: CGSize) {
        self.stage = stage
        self.face = CGSize(width: max(face.width, 1), height: max(face.height, 1))
        self.screen = .zero
        strip = stage.height < 132
        room = CGSize(
            width: max(1, strip ? stage.width - 24 : stage.width - 32),
            height: max(1, strip ? stage.height - 16 : stage.height - 88)
        )
        centre = strip
            ? CGPoint(x: 12 + room.width / 2, y: stage.height / 2)
            : CGPoint(x: stage.width / 2, y: 12 + room.height / 2)
        map = .zero
    }

    init(stage: CGSize, face: CGSize, screen: CGSize) {
        self.stage = stage
        self.face = CGSize(width: max(face.width, 1), height: max(face.height, 1))
        self.screen = screen
        let aspect = screen.width / screen.height
        let mw = min(124, 56 * aspect)
        let mh = mw / aspect
        strip = stage.height < 132
        room = CGSize(
            width: max(1, strip ? stage.width - mw - 36 : stage.width - 32),
            height: max(1, strip ? stage.height - 16 : stage.height - 88)
        )
        centre = strip
            ? CGPoint(x: 12 + room.width / 2, y: stage.height / 2)
            : CGPoint(x: stage.width / 2, y: 12 + room.height / 2)
        map = CGRect(
            x: stage.width - 12 - mw, y: strip ? (stage.height - (mh + 18)) / 2 : stage.height - 12 - mh,
            width: mw, height: mh
        )
    }

    /// The close-up's one transform at `p` (1 = 100 %).
    func scale(_ p: CGFloat) -> CGFloat {
        let most = min(Self.maxPercent, room.width / face.width, room.height / face.height)
        let real = min(1, most / 1.25)
        return p <= 1 ? p * real : real + (most - real) * (p - 1) / 2
    }

    /// The scale that fills the room (a card whose size has no percentage).
    var fill: CGFloat { min(room.width / face.width, room.height / face.height) }

    /// A timer of `size` points on the map, at the top centre of its screen.
    func bar(_ size: CGSize) -> CGRect {
        let k = map.width / screen.width
        let w = min(map.width, max(2, size.width * k))
        let h = min(0.96 * map.height, max(2, size.height * k))
        return CGRect(x: map.minX + (map.width - w) / 2, y: map.minY + 0.04 * map.height, width: w, height: h)
    }
}

/// One child across the proposed width, as tall as the rule says for that
/// width: the stage and its slot agree in the same layout pass, with no
/// measurement fed back through state.
struct StageHeight: Layout {
    let height: (CGFloat) -> CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        return CGSize(width: width, height: height(width))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for s in subviews { s.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size)) }
    }
}

/// The real face and the map's bar at one percentage: a jump's while it runs.
struct PreviewCloseUp<Face: View>: View {
    let percent: Int
    let jump: PreviewSizeJump?
    let plan: PreviewSizePlan
    /// The scale `face` is laid out at. It never follows the slider.
    let reference: CGFloat
    /// What stands on the map at 100 % (nil: no map).
    let shown: CGSize?
    /// The percentage moves the size (false: the card fills its room).
    var sized = true
    let face: Face

    var body: some View {
        TimelineView(.explicit(jump?.frames ?? [.distantPast])) { frame in
            let p = (jump?.value(at: max(frame.date, Date())) ?? CGFloat(percent)) / 100
            ZStack {
                #if os(macOS)
                if let shown {
                    PreviewMap(plan: plan, bar: plan.bar(CGSize(width: shown.width * p, height: shown.height * p)))
                }
                #endif
                face
                    .scaledTimerFace((sized ? plan.scale(p) : plan.fill) / reference)
                    .position(plan.centre)
            }
        }
    }
}

#if os(macOS)
/// The screen in outline with the timer's true share of it (macOS only;
/// iPhone and iPad never show a screen map in any state).
private struct PreviewMap: View {
    let plan: PreviewSizePlan
    let bar: CGRect

    var body: some View {
        let frame = plan.map
        ZStack {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(Color(rgba: 0x0A18_26FF).opacity(0.72))
                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.white.opacity(0.55), lineWidth: 1))
                .frame(width: frame.width, height: frame.height)
                .position(x: frame.midX, y: frame.midY)
            // A path keeps the bar's fractions; a frame would snap to pixels.
            Path(roundedRect: bar, cornerRadius: min(1, bar.height / 2)).fill(Color(rgba: 0x84C3_EDFF))
        }
        .accessibilityHidden(true)
    }
}
#endif

/// A far change of the size, eased over its own few frames. Not a SwiftUI
/// animation: a later value without one leaves the running one to finish
/// under it, so a step during a Reset showed neither size.
struct PreviewSizeJump: Equatable {
    static let duration: TimeInterval = 0.18
    let from: CGFloat, to: CGFloat
    let start: Date

    /// Its frames end with it: nothing ticks afterwards.
    var frames: [Date] {
        (0...22).map { start.addingTimeInterval(Self.duration * Double($0) / 22) }
    }

    func value(at now: Date) -> CGFloat {
        let x = now.timeIntervalSince(start) / Self.duration
        // Before its start only when the wall clock was set back.
        guard x >= 0, x < 0.9999 else { return to }
        return from + (to - from) * Self.ease(x)
    }

    /// cubic-bezier(0.2, 0, 0, 1).
    static func ease(_ x: Double) -> CGFloat {
        var low = 0.0, high = 1.0
        for _ in 0..<24 {
            let t = (low + high) / 2
            if 0.6 * t * (1 - t) * (1 - t) + t * t * t < x { low = t } else { high = t }
        }
        return CGFloat(low * low * (3 - 2 * low))
    }
}

/// Eases a jump (Reset, a tap far along the track) and nothing else: a drag, a
/// key or a step lands in its own frame and ends a running jump. Read in a
/// body, so it keeps its answer until the percentage changes again.
@MainActor
final class PreviewSizeMotion {
    private var last: (percent: Int, resizing: Bool)?
    private(set) var jump: PreviewSizeJump?

    func follow(percent: Int, resizing: Bool, still: Bool, now: Date = Date()) -> PreviewSizeJump? {
        if let old = last, old.percent != percent {
            let far = abs(percent - old.percent) > 10 && !(old.resizing && resizing)
            jump = far && !still
                ? PreviewSizeJump(from: jump?.value(at: now) ?? CGFloat(old.percent), to: CGFloat(percent), start: now) : nil
        }
        if still { jump = nil }
        last = (percent, resizing)
        return jump
    }
}

#if os(macOS)
/// The screen the map stands for (macOS only; iOS never shows or computes a screen map).
@MainActor
enum PreviewScreen {
    /// Pinned in snapshots: they never depend on the machine.
    static let frozen = CGSize(width: 1920, height: 1080)

    static func size(frozen: Bool) -> CGSize {
        if frozen { return Self.frozen }
        let size = MacOverlayController.shared.screenSize
        guard size.width > 0, size.height > 0 else { return Self.frozen }
        return size
    }
}
#endif
