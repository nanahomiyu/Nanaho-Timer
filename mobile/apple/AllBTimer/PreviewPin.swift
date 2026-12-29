import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// The wide setup screen (the same rule on every host): from 960 pt the
/// controls keep their column on the left and the one preview stands in a
/// column beside them, always in view. Below it nothing changes.
struct SetupColumns: Equatable {
    static let minWidth: CGFloat = 960
    /// The controls column, its 20 pt side padding included.
    static let column: CGFloat = 640
    static let padding: CGFloat = 20
    static let gap: CGFloat = 12
    static let sideMax: CGFloat = 440
    static let trailing: CGFloat = 20
    /// The preview's top: the column's own top padding.
    static let top: CGFloat = 12
    /// The tallest stage.
    static let stageMax = PreviewSizePlan.maxHeight

    /// The controls column's x.
    let leading: CGFloat
    /// The side column's x and width.
    let side: CGFloat
    let sideWidth: CGFloat

    init?(width: CGFloat) {
        guard width >= Self.minWidth else { return nil }
        sideWidth = min(Self.sideMax, width - Self.column - Self.gap - Self.trailing)
        leading = ((width - Self.column - Self.gap - sideWidth - Self.trailing) / 2).rounded(.down)
        side = leading + Self.column + Self.gap
    }
}

/// Where a layout change leaves the reader: the first section that starts
/// in view keeps its distance from the top (the web's scroll anchoring).
/// Read on every layout, in the viewport (y down).
struct ScrollKeep: Equatable {
    struct Section: Equatable {
        var id: String
        var minY: CGFloat
        var maxY: CGFloat
    }

    /// The arrangement it was read in, the viewport's height, the content's
    /// top (negative once scrolled) and its sections.
    var layout: Bool
    var viewport: CGFloat
    var top: CGFloat
    var sections: [Section]

    /// The section the reader holds: the first that starts in view, else the
    /// last one started above it.
    var held: Section? {
        let shown = sections.filter { $0.maxY > 0 && $0.minY < viewport }
        return shown.first { $0.minY >= 0 } ?? shown.last
    }

    /// The content offset that puts the held section of `old` back where it
    /// was after the content became `self` (nil: it did not move).
    func offset(keeping old: Self) -> CGFloat? {
        guard let held = old.held,
              let now = sections.first(where: { $0.id == held.id }) else { return nil }
        let moved = (now.minY - top) - (held.minY - old.top)
        guard abs(moved) >= 0.5 else { return nil }
        return max(0, now.minY - top - held.minY)
    }
}

/// Pin for the rest of this page once the stage's top reaches the strip's
/// place: it changes to the strip whole, before any of it scrolls away. A short
/// landscape viewport with a keyboard still needs room for a field.
enum PreviewPosition: Equatable {
    case hidden, inline, pinned(height: CGFloat)

    static let gap: CGFloat = 8
    static let band: CGFloat = 18

    var stripHeight: CGFloat? {
        if case let .pinned(height) = self { return height }
        return nil
    }

    /// The top of the scrolling area the strip covers: its gap, itself and
    /// the band under it. Only a focused control's reveal keeps clear of it
    /// (``PreviewReserve``): the pin never moves layout or the scroll view's
    /// insets, so no scroll state can shift the content when it engages.
    var reserve: CGFloat { stripHeight.map { Self.gap + $0 + Self.band } ?? 0 }

    static func resolve(slot: CGRect, viewport: CGSize, scrollY: CGFloat = 0) -> Self {
        let height: CGFloat = viewport.width < 600 ? 92 : 112
        let edge = gap + height
        let bottom = viewport.height + scrollY
        if viewport.height >= edge + band + 44, slot.minY <= gap + scrollY {
            return .pinned(height: height)
        }
        return slot.maxY > scrollY && slot.minY < bottom ? .inline : .hidden
    }
}

private struct ScrollKeepControllerKey: EnvironmentKey {
    static let defaultValue: ScrollKeepController? = nil
}

private struct PreviewPinControllerKey: EnvironmentKey {
    static let defaultValue: PreviewPinController? = nil
}

extension EnvironmentValues {
    fileprivate var scrollKeepController: ScrollKeepController? {
        get { self[ScrollKeepControllerKey.self] }
        set { self[ScrollKeepControllerKey.self] = newValue }
    }

    fileprivate var previewPinController: PreviewPinController? {
        get { self[PreviewPinControllerKey.self] }
        set { self[PreviewPinControllerKey.self] = newValue }
    }
}

extension View {
    /// Marks the wizard's mascot figure so its Metal loop pauses once scrolled
    /// completely above the viewport (0 callbacks during 120 Hz scrolling).
    func wizardFigureBounds() -> some View {
        modifier(WizardFigureBoundsModifier())
    }

    /// A section the scroll position keeps across a layout change (``ScrollKeep``).
    /// Measures in the scroll content's own coordinate space (invariant during
    /// scrolling, so 120 Hz scroll frames trigger zero geometry callbacks and
    /// zero preference reductions). Skipped on iPhones, which can never cross
    /// ``SetupColumns/minWidth`` (960 pt).
    @ViewBuilder
    func scrollKeep(_ id: String) -> some View {
        if ScrollKeepSupport.enabled {
            modifier(ScrollKeepSectionModifier(id: id))
        } else {
            self
        }
    }
}

private struct WizardFigureBoundsModifier: ViewModifier {
    @Environment(\.previewPinController) private var controller

    @ViewBuilder
    func body(content: Content) -> some View {
        if let controller {
            content
                .onGeometryChange(for: CGRect.self) { proxy in
                    proxy.frame(in: .named("preview-content"))
                } action: { rect in
                    controller.updateFigure(rect)
                }
                .onDisappear { controller.updateFigure(nil) }
        } else {
            content
        }
    }
}

private struct ScrollKeepSectionModifier: ViewModifier {
    let id: String
    @Environment(\.scrollKeepController) private var controller

    @ViewBuilder
    func body(content: Content) -> some View {
        if let controller {
            content.onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .named("preview-content"))
            } action: { rect in
                controller.updateSection(id, minY: rect.minY, maxY: rect.maxY)
            }
        } else {
            content
        }
    }
}

private enum ScrollKeepSupport {
    static var enabled: Bool {
        #if os(iOS)
        return UIDevice.current.userInterfaceIdiom != .phone || AppDefaults.underTests
        #else
        return true
        #endif
    }
}

#if os(iOS)
typealias KeepPlatformScroll = UIScrollView
#else
typealias KeepPlatformScroll = NSScrollView
#endif

/// Tracks section frames in content coordinates (which do NOT change while
/// scrolling!) and only reads the native scroll offset / restores position
/// when `layout` actually crosses ``SetupColumns/minWidth``.
@MainActor
final class ScrollKeepController {
    private var sectionsById: [String: (minY: CGFloat, maxY: CGFloat)] = [:]
    private var currentLayout: Bool?
    private var pendingOld: ScrollKeep?
    private var pendingRetries = 0
    private var restoreScheduled = false
    private weak var scrollView: KeepPlatformScroll?
    /// Content-space sections stay fixed during scrolling, so this count should stay at zero.
    private(set) var sectionUpdateCount = 0

    func attach(_ scroll: KeepPlatformScroll?) {
        scrollView = scroll
    }

    func updateSection(_ id: String, minY: CGFloat, maxY: CGFloat) {
        if let old = sectionsById[id], abs(old.minY - minY) < 0.5, abs(old.maxY - maxY) < 0.5 {
            return
        }
        sectionsById[id] = (minY, maxY)
        sectionUpdateCount += 1
        if pendingOld != nil { scheduleRestore() }
    }

    func syncLayout(_ layout: Bool) {
        guard let previous = currentLayout else {
            currentLayout = layout
            return
        }
        guard previous != layout else { return }
        pendingOld = snapshot(layout: previous)
        pendingRetries = 0
        currentLayout = layout
        if pendingOld != nil { scheduleRestore() }
    }

    private func metrics() -> (scrollY: CGFloat, viewport: CGFloat)? {
        guard let scroll = scrollView else { return nil }
        #if os(iOS)
        let inset = scroll.adjustedContentInset.top
        return (scroll.contentOffset.y + inset, scroll.bounds.height)
        #else
        let inset = scroll.contentInsets.top
        return (scroll.contentView.bounds.minY + inset, scroll.contentView.bounds.height)
        #endif
    }

    private func snapshot(layout: Bool) -> ScrollKeep? {
        guard let (scrollY, viewport) = metrics(), !sectionsById.isEmpty else { return nil }
        let top = -scrollY
        let list = sectionsById
            .map { ScrollKeep.Section(id: $0.key, minY: $0.value.minY + top, maxY: $0.value.maxY + top) }
            .sorted { $0.minY < $1.minY }
        return ScrollKeep(layout: layout, viewport: viewport, top: top, sections: list)
    }

    private func scheduleRestore() {
        guard !restoreScheduled else { return }
        restoreScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.applyPendingRestore()
        }
    }

    private func applyPendingRestore() {
        restoreScheduled = false
        guard let old = pendingOld, let layout = currentLayout,
              let now = snapshot(layout: layout) else {
            pendingOld = nil
            return
        }
        guard let offset = now.offset(keeping: old) else {
            if pendingRetries < 2 {
                pendingRetries += 1
                scheduleRestore()
            } else {
                pendingOld = nil
            }
            return
        }
        pendingOld = nil
        guard let scroll = scrollView else { return }
        #if os(iOS)
        let inset = scroll.adjustedContentInset
        let maxY = max(0, scroll.contentSize.height + inset.bottom - scroll.bounds.height)
        let clamped = min(max(0, offset), maxY)
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: clamped - inset.top), animated: false)
        #else
        let clip = scroll.contentView
        let inset = scroll.contentInsets.top
        let maxY = max(0, (scroll.documentView?.bounds.height ?? 0) - clip.bounds.height)
        let clamped = min(max(0, offset), maxY)
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clamped - inset))
        scroll.reflectScrolledClipView(clip)
        #endif
    }
}

/// Native offsets keep her on the full animation grid through deceleration
/// without publishing the scroll position to SwiftUI.
@MainActor
enum MascotScrollActivity {
    static var onScroll: (() -> Void)?
}

/// Resolves ``PreviewPosition`` and wizard-figure visibility from content-space
/// geometry (invariant during scroll) + native scroll-offset observation, so
/// 120 Hz scrolling triggers zero SwiftUI preference reductions or body diffs
/// except on the exact frame a state transition occurs.
@MainActor
final class PreviewPinController {
    var onPosition: ((PreviewPosition) -> Void)?
    var onFigureVisible: ((Bool) -> Void)?
    var onScroll: (() -> Void)?

    private var enabled = true
    private var slot: CGRect?
    private var slotOwner: UUID?
    private var figure: CGRect?
    private var viewport: CGSize = .zero
    private var lastScrollY: CGFloat = .nan
    private(set) var position = PreviewPosition.inline
    private var figureVisible = true

    private weak var scrollView: KeepPlatformScroll?
    #if os(iOS)
    var tracking: Bool {
        guard let scrollView else { return false }
        return scrollView.isTracking || scrollView.isDragging || scrollView.isDecelerating
    }

    private var offsetObservation: NSKeyValueObservation?
    #else
    private var boundsObserver: NSObjectProtocol?
    private var frameObserver: NSObjectProtocol?
    #endif

    deinit {
        #if os(macOS)
        if let o = boundsObserver { NotificationCenter.default.removeObserver(o) }
        if let o = frameObserver { NotificationCenter.default.removeObserver(o) }
        #endif
    }

    func setEnabled(_ on: Bool) {
        guard enabled != on else { return }
        enabled = on
        resolve(fromScroll: false)
    }

    func updateViewport(_ size: CGSize) {
        guard abs(size.width - viewport.width) >= 0.5 || abs(size.height - viewport.height) >= 0.5 else { return }
        viewport = size
        resolve(fromScroll: false)
    }

    func updateSlot(_ rect: CGRect?, owner: UUID) {
        // An outgoing step can disappear after the incoming one laid out.
        guard rect != nil || owner == slotOwner else { return }
        slotOwner = rect == nil ? nil : owner
        if let old = slot, let rect,
           abs(old.minX - rect.minX) < 0.5, abs(old.minY - rect.minY) < 0.5,
           abs(old.width - rect.width) < 0.5, abs(old.height - rect.height) < 0.5 {
            return
        }
        slot = rect
        resolve(fromScroll: false)
    }

    /// Cancel momentum as well as clearing the strip. A scroll-to request
    /// alone can race with a decelerating page or its old slot disappearing.
    func resetForPage() {
        position = .inline
        onPosition?(.inline)
        guard let scroll = scrollView else { return }
        #if os(iOS)
        scroll.setContentOffset(CGPoint(x: 0, y: -scroll.adjustedContentInset.top), animated: false)
        #else
        scroll.contentView.scroll(to: CGPoint(x: 0, y: -scroll.contentInsets.top))
        scroll.reflectScrolledClipView(scroll.contentView)
        #endif
        resolve(fromScroll: false)
    }

    func updateFigure(_ rect: CGRect?) {
        if let old = figure, let rect,
           abs(old.minY - rect.minY) < 0.5, abs(old.maxY - rect.maxY) < 0.5 {
            return
        }
        figure = rect
        resolve(fromScroll: false)
    }

    func attach(_ scroll: KeepPlatformScroll?) {
        guard scroll !== scrollView else { return }
        detach()
        scrollView = scroll
        guard let scroll else { return }
        #if os(iOS)
        offsetObservation = scroll.observe(\.contentOffset, options: [.initial, .new]) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.resolve(fromScroll: true) }
        }
        // The viewport size already comes from onGeometryChange. Observing
        // bounds as well would process the origin a second time on each scroll.
        #else
        let clip = scroll.contentView
        clip.postsBoundsChangedNotifications = true
        clip.postsFrameChangedNotifications = true
        let center = NotificationCenter.default
        boundsObserver = center.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.resolve(fromScroll: true) }
        }
        frameObserver = center.addObserver(forName: NSView.frameDidChangeNotification, object: clip, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.resolve(fromScroll: false) }
        }
        resolve(fromScroll: false)
        #endif
    }

    func detach() {
        #if os(iOS)
        offsetObservation?.invalidate()
        offsetObservation = nil
        #else
        if let o = boundsObserver { NotificationCenter.default.removeObserver(o) }
        if let o = frameObserver { NotificationCenter.default.removeObserver(o) }
        boundsObserver = nil
        frameObserver = nil
        #endif
        scrollView = nil
    }

    private func scrollMetrics() -> (scrollY: CGFloat, size: CGSize) {
        guard let scroll = scrollView else { return (0, viewport) }
        #if os(iOS)
        let scrollY = scroll.contentOffset.y + scroll.adjustedContentInset.top
        let fallback = scroll.bounds.size
        #else
        let scrollY = scroll.contentView.bounds.minY + scroll.contentInsets.top
        let fallback = scroll.contentView.bounds.size
        #endif
        let size = viewport.width > 0 && viewport.height > 0 ? viewport : fallback
        return (scrollY, size)
    }

    private func resolve(fromScroll: Bool) {
        let (scrollY, size) = scrollMetrics()
        if fromScroll {
            if lastScrollY.isFinite, abs(scrollY - lastScrollY) > 0.5 {
                #if os(macOS)
                SetupScrollQuiet.shared.moved()
                #endif
                (onScroll ?? MascotScrollActivity.onScroll)?()
            }
            lastScrollY = scrollY
        }
        if let figure, size.height > 0 {
            let visible = (figure.maxY - scrollY) > 0 && (figure.minY - scrollY) < size.height
            if visible != figureVisible {
                figureVisible = visible
                onFigureVisible?(visible)
            }
        } else if !figureVisible {
            figureVisible = true
            onFigureVisible?(true)
        }
        let next: PreviewPosition
        if !enabled {
            next = .inline
        } else if let slot, size.width > 0, size.height > 0 {
            next = PreviewPosition.resolve(slot: slot, viewport: size, scrollY: scrollY)
        } else {
            next = .inline
        }
        if next != position {
            position = next
            onPosition?(next)
        }
    }
}

private struct PreviewPositionKey: EnvironmentKey {
    static let defaultValue = PreviewPosition.inline
}

extension EnvironmentValues {
    var previewPosition: PreviewPosition {
        get { self[PreviewPositionKey.self] }
        set { self[PreviewPositionKey.self] = newValue }
    }
}

/// Where the preview stands, observed only by the views that move with it: a
/// value in the scrolled content's environment made the whole page pay for
/// each crossing.
@MainActor
final class PreviewPinState: ObservableObject {
    static let idle = PreviewPinState()
    @Published var position = PreviewPosition.inline
}

private struct PreviewPinStateKey: EnvironmentKey {
    // Read on the main actor only (SwiftUI bodies).
    static var defaultValue: PreviewPinState { MainActor.assumeIsolated { .idle } }
}

private struct PreviewPinHeldKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var previewPinState: PreviewPinState {
        get { self[PreviewPinStateKey.self] }
        set { self[PreviewPinStateKey.self] = newValue }
    }

    /// The wide columns, or a page still turning: the preview stays in its place.
    fileprivate var previewPinHeld: Bool {
        get { self[PreviewPinHeldKey.self] }
        set { self[PreviewPinHeldKey.self] = newValue }
    }
}

/// Hands `content` the live `previewPosition`.
struct PreviewPlace: ViewModifier {
    @Environment(\.previewPinState) private var state

    func body(content: Content) -> some View { content.modifier(Follow(state: state)) }

    private struct Follow: ViewModifier {
        @ObservedObject var state: PreviewPinState
        @Environment(\.previewPinHeld) private var held

        func body(content: Content) -> some View {
            content.environment(\.previewPosition, held ? .inline : state.position)
        }
    }
}

private struct PinnedReserve: View {
    @ObservedObject var state: PreviewPinState
    let held: Bool
    let keep: ScrollKeepController
    let pin: PreviewPinController

    var body: some View {
        PreviewReserve(reserve: held ? 0 : state.position.reserve, keep: keep, pin: pin)
    }
}

struct PreviewScrollView<Content: View>: View {
    /// The content's arrangement (the wide columns): when it changes, the
    /// section in view stays where it was (``scrollKeep(_:)``).
    var layout = false
    var topInset: CGFloat = 0
    var page: String?
    @State private var positionedPage: String?
    /// Called only when the wizard figure crosses into or out of the viewport.
    var onFigureVisible: ((Bool) -> Void)? = nil
    var onScroll: (() -> Void)? = nil
    // Pin changes only move the preview. Build the editors once with the parent.
    @ViewBuilder let content: Content
    @State private var state = PreviewPinState()
    @State private var keep = ScrollKeepController()
    @State private var pin = PreviewPinController()

    var body: some View {
        let _ = keep.syncLayout(layout)
        let _ = pin.setEnabled(!layout)
        let held = layout || positionedPage != page
        ScrollView(showsIndicators: false) {
            content
                .coordinateSpace(name: "preview-content")
                .background(alignment: .top) {
                    PinnedReserve(state: state, held: held, keep: keep, pin: pin).frame(width: 0, height: 0)
                }
        }
        #if os(iOS)
        .modifier(SetupScrollEdge(state: state, held: held, topInset: topInset))
        #endif
        .onGeometryChange(for: CGSize.self) { $0.size } action: { pin.updateViewport($0) }
        .environment(\.scrollKeepController, keep)
        .environment(\.previewPinController, pin)
        .environment(\.previewPinState, state)
        .environment(\.previewPinHeld, held)
        .coordinateSpace(name: "preview-scroll")
        .onAppear {
            positionedPage = page
            pin.onPosition = { [weak owner = pin, state] next in
                // UIKit reveals a new responder from inside its layout pass.
                // Keep tracking synchronous, but defer a programmatic crossing.
                #if os(iOS)
                if let owner, !owner.tracking {
                    DispatchQueue.main.async {
                        guard owner.position == next, state.position != next else { return }
                        state.position = next
                    }
                    return
                }
                #endif
                if owner != nil, state.position != next { state.position = next }
            }
            pin.onFigureVisible = onFigureVisible
            pin.onScroll = onScroll
        }
        .onDisappear {
            pin.detach()
            pin.onPosition = nil
            pin.onFigureVisible = nil
            pin.onScroll = nil
        }
        .modifier(MascotOnChange(value: page) { nextPage in
            pin.resetForPage()
            // Now, not a turn later as `onPosition` has it: the new page never shows the old strip.
            if state.position != .inline { state.position = .inline }
            positionedPage = nextPage
            // AppKit restores its old clip origin after laying out a new
            // document height. Reassert the top after that first layout.
            DispatchQueue.main.async {
                if positionedPage == nextPage { pin.resetForPage() }
            }
        })
        .modifier(MascotOnChange(value: layout) { wide in
            if wide, state.position != .inline { state.position = .inline }
        })
    }
}

/// Only lift the card while the preview crosses its neighbours. Their
/// overlapping shadows must keep the normal stacking order at rest.
struct PreviewLayer: ViewModifier {
    @Environment(\.previewPinState) private var state

    func body(content: Content) -> some View { content.modifier(Lift(state: state)) }

    private struct Lift: ViewModifier {
        @ObservedObject var state: PreviewPinState
        @Environment(\.previewPinHeld) private var held

        func body(content: Content) -> some View {
            content.zIndex(held || state.position.stripHeight == nil ? 0 : 1)
        }
    }
}

/// The height rule the slot last had in the column. An edit made under the
/// strip (an aid, an offset) may change the stage's own height; the rows being
/// edited must not move for it until the stage is back in its place. The rule,
/// not a height: a layout pass asks for several widths, in no fixed order.
private final class KeptHeight {
    private var last: ((CGFloat) -> CGFloat)?

    func rule(pinned: Bool, _ rule: @escaping (CGFloat) -> CGFloat) -> (CGFloat) -> CGFloat {
        if pinned, let last { return last }
        last = rule
        return rule
    }
}

/// Move the original stage inside the scroll view. Its full-height slot,
/// the controls and the demo's anchor stay in place through both transitions.
struct PreviewSlot: ViewModifier {
    /// The stage's height in the column, for its width.
    let height: (CGFloat) -> CGFloat
    @State private var owner = UUID()
    @State private var kept = KeptHeight()
    @Environment(\.previewPosition) private var position
    @Environment(\.previewPinController) private var controller
    @Environment(\.setupPalette) private var palette

    func body(content: Content) -> some View {
        let strip = position.stripHeight
        let decorated = content
            .background {
                if strip != nil {
                    RoundedRectangle(cornerRadius: SetupRadius.tile, style: .continuous)
                        .fill(palette.surf)
                        .shadow(color: palette.cardShadow, radius: 12, y: 6)
                        .background {
                            // The card's own corners: a square band shows over the cards below.
                            UnevenRoundedRectangle(bottomLeadingRadius: SetupRadius.card, bottomTrailingRadius: SetupRadius.card, style: .continuous)
                                .fill(palette.surf)
                                .padding(.horizontal, -SetupSize.card)
                                .padding(.top, -PreviewPosition.gap)
                                .padding(.bottom, -PreviewPosition.band)
                        }
                }
            }
        StageHeight(height: kept.rule(pinned: strip != nil, height)) { pinned(decorated, pinned: strip != nil) }
            .onGeometryChange(for: CGRect.self) { slot in
                slot.frame(in: .named("preview-content"))
            } action: { rect in
                controller?.updateSlot(rect, owner: owner)
            }
            .onDisappear { controller?.updateSlot(nil, owner: owner) }
    }

    @ViewBuilder
    private func pinned<V: View>(_ view: V, pinned: Bool) -> some View {
        if #available(iOS 17, macOS 14, *) {
            // Render-phase offset: tracks UIScrollView / NSScrollView at 120 Hz
            // with zero @State mutations, zero 1-frame lag, and no stale top == 0.
            view.visualEffect { content, proxy in
                let dy = pinned ? PreviewPosition.gap - proxy.frame(in: .named("preview-scroll")).minY : 0
                return content.offset(y: dy)
            }
        } else {
            view.modifier(PinnedOffset(pinned: pinned))
        }
    }
}

/// The strip's place before iOS 17 / macOS 14, which have no render-phase
/// offset. Every scroll step moves the slot, but only a pinned one redraws for
/// it: in the column the place is kept aside, right for the first pinned frame.
struct PinnedOffset: ViewModifier {
    let pinned: Bool
    @State private var top: CGFloat = 0
    @State private var place = Place()
    private final class Place { var top: CGFloat = 0 }
    #if DEBUG
    /// Redraw count.
    static var onBody: (() -> Void)?
    #endif

    func body(content: Content) -> some View {
        #if DEBUG
        let _ = Self.onBody?()
        #endif
        let _ = top
        content
            .offset(y: pinned ? place.top : 0)
            .onGeometryChange(for: CGFloat.self) { slot in
                max(0, PreviewPosition.gap - slot.frame(in: .named("preview-scroll")).minY)
            } action: { [place, pinned] next in
                place.top = next
                if pinned { top = next }
            }
    }
}

/// The web's `scroll-padding-top` for the pinned strip. The strip covers the
/// top of the scrolling area without reserving any layout, so the system's
/// own reveal of a text input that takes focus (a tap that opens the
/// keyboard, Tab or Shift+Tab onto it, the keyboard changing the viewport)
/// can leave it under the strip. One turn later, once that reveal and the
/// keyboard avoidance have landed, scroll it out from under the reserve.
/// Only focus and keyboard events trigger it, never layout or the scroll
/// position.
struct PreviewReserve {
    let reserve: CGFloat
    var keep: ScrollKeepController? = nil
    var pin: PreviewPinController? = nil

    /// A paired window field shows its label above it, as AppKit's own
    /// reveal of it does (``DigitTextField``).
    @MainActor static func room(above view: AnyObject) -> CGFloat {
        guard let field = view as? DigitTextField, let input = field.input else { return 0 }
        return input.time ? 0 : 40
    }

    /// How far to scroll towards the content's start so a control at
    /// `top ..< bottom` in the viewport clears `reserve`, plus `room` above
    /// it where that fits; its bottom never passes `visible` (the keyboard's
    /// edge), which the pin's own minimum viewport leaves room for.
    /// `message`: what of the field's block stands under it (buttons, explanation). It comes along
    /// wherever both fit; the field itself goes first.
    static func adjustment(field: CGRect, room: CGFloat, reserve: CGFloat, visible: CGFloat,
                           keyboard: CGRect? = nil, message: CGFloat = 0) -> CGFloat {
        var bottom = visible
        if let keyboard, keyboard.maxX > field.minX, keyboard.minX < field.maxX,
           keyboard.maxY > field.minY, keyboard.minY < visible {
            if keyboard.minY >= field.height {
                bottom = min(bottom, keyboard.minY)
            } else if visible - keyboard.maxY >= field.height {
                return min(0, field.minY - keyboard.maxY)
            }
        }
        let strip = bottom >= reserve + 44 ? reserve : 0
        var field = field
        if field.height + message <= bottom - strip { field.size.height += message }
        if field.maxY > bottom { return field.maxY - bottom }
        return -lift(top: field.minY, bottom: field.maxY, room: room, reserve: strip, visible: bottom)
    }

    static func lift(top: CGFloat, bottom: CGFloat, room: CGFloat, reserve: CGFloat, visible: CGFloat) -> CGFloat {
        guard reserve > 0 else { return 0 }
        return max(0, min(reserve + room - top, visible - bottom))
    }
}

extension View {
    /// This view is a field with what belongs to it: its buttons and, while one shows, its error
    /// message under it.
    @ViewBuilder func fieldBlock() -> some View {
        #if os(iOS)
        background { FieldBlock() }
        #else
        self
        #endif
    }
}

#if os(iOS)
extension PreviewReserve: UIViewRepresentable {
    func makeUIView(context: Context) -> PreviewReserveView { PreviewReserveView() }
    func updateUIView(_ view: PreviewReserveView, context: Context) {
        view.reserve = reserve
        view.keep = keep
        view.pin = pin
        view.attachScroll()
    }
}

/// Lies behind a field, its buttons and its error message: revealing the field reveals them all
/// (``PreviewReserveView``).
struct FieldBlock: UIViewRepresentable {
    func makeUIView(context: Context) -> FieldBlockView { FieldBlockView() }
    func updateUIView(_ view: FieldBlockView, context: Context) {}
}

final class FieldBlockView: UIView {
    static let laidOut = Notification.Name("nanaho.field-block")

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.height > 0 { NotificationCenter.default.post(name: Self.laidOut, object: self) }
    }
}

final class PreviewReserveView: UIView {
    var reserve: CGFloat = 0
    weak var keep: ScrollKeepController?
    weak var pin: PreviewPinController?
    private weak var editing: UIView?
    private var keyboardFrame: CGRect?
    /// Air between a field's block and the keyboard.
    static let blockGap: CGFloat = 8

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(began(_:)), name: UITextField.textDidBeginEditingNotification, object: nil)
        center.addObserver(self, selector: #selector(began(_:)), name: UITextView.textDidBeginEditingNotification, object: nil)
        center.addObserver(self, selector: #selector(keyboard(_:)), name: UIResponder.keyboardDidChangeFrameNotification, object: nil)
        center.addObserver(self, selector: #selector(explained(_:)), name: FieldBlockView.laidOut, object: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        attachScroll()
    }

    func attachScroll() {
        let s = scroll
        keep?.attach(s)
        pin?.attach(s)
    }

    private var scroll: UIScrollView? {
        var view = superview
        while let next = view, !(next is UIScrollView) { view = next.superview }
        return view as? UIScrollView
    }

    @objc private func began(_ note: Notification) {
        guard let field = note.object as? UIView, let scroll, field.isDescendant(of: scroll) else { return }
        editing = field
        DispatchQueue.main.async { [weak self, weak field] in
            guard let field, field.isFirstResponder else { return }
            self?.reveal(field)
        }
    }

    @objc private func keyboard(_ note: Notification) {
        guard let window, let scene = window.windowScene, editing?.window === window else { return }
        if let screen = note.object as? UIScreen, screen !== scene.screen { return }
        if let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect {
            keyboardFrame = window.convert(end, from: scene.screen.coordinateSpace).intersection(window.bounds)
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, let field = editing, field.isFirstResponder else { return }
            reveal(field)
        }
    }

    /// The block of the field being edited came up or changed its size (its message).
    @objc private func explained(_ note: Notification) {
        guard let block = note.object as? UIView, let field = editing, field.isFirstResponder, holds(block, field) else { return }
        DispatchQueue.main.async { [weak self, weak field] in
            if let field, field.isFirstResponder { self?.reveal(field) }
        }
    }

    private func holds(_ block: UIView, _ field: UIView) -> Bool {
        block.window != nil && block.window === field.window && block.convert(block.bounds, to: nil).insetBy(dx: -1, dy: -1)
            .contains(field.convert(CGPoint(x: field.bounds.midX, y: field.bounds.midY), to: nil))
    }

    /// How far the field's block reaches below it, 0 with none.
    private func rest(under field: UIView, in root: UIView) -> CGFloat {
        if root is FieldBlockView {
            return holds(root, field) ? max(0, root.convert(root.bounds, to: nil).maxY - field.convert(field.bounds, to: nil).maxY) + Self.blockGap : 0
        }
        for v in root.subviews {
            let found = rest(under: field, in: v)
            if found > 0 { return found }
        }
        return 0
    }

    private func reveal(_ field: UIView) {
        guard let scroll else { return }
        let rect = field.convert(field.bounds, to: scroll).offsetBy(dx: 0, dy: -scroll.bounds.minY)
        let obstruction = keyboardFrame.flatMap { frame -> CGRect? in
            guard let window, !frame.isEmpty else { return nil }
            return scroll.convert(frame, from: window).offsetBy(dx: 0, dy: -scroll.bounds.minY)
        }
        let inset = scroll.adjustedContentInset
        let change = PreviewReserve.adjustment(
            field: rect, room: PreviewReserve.room(above: field), reserve: reserve,
            visible: scroll.bounds.height - inset.bottom, keyboard: obstruction, message: rest(under: field, in: scroll)
        )
        guard abs(change) > 0.5 else { return }
        let limit = scroll.contentSize.height + inset.bottom - scroll.bounds.height
        let y = max(-inset.top, min(scroll.contentOffset.y + change, limit))
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: y), animated: true)
    }
}
#else
extension PreviewReserve: NSViewRepresentable {
    func makeNSView(context: Context) -> PreviewReserveView { PreviewReserveView() }
    func updateNSView(_ view: PreviewReserveView, context: Context) {
        view.reserve = reserve
        view.keep = keep
        view.pin = pin
        view.attachScroll()
    }
}

final class PreviewReserveView: NSView {
    var reserve: CGFloat = 0
    weak var keep: ScrollKeepController?
    weak var pin: PreviewPinController?
    private var watch: NSKeyValueObservation?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func attachScroll() {
        let s = enclosingScrollView
        keep?.attach(s)
        pin?.attach(s)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        attachScroll()
        // AppKit scrolls the new first responder into view itself (key-view
        // traversal, a click, `makeFirstResponder`); correct it afterwards.
        watch = window?.observe(\.firstResponder) { [weak self] _, _ in
            DispatchQueue.main.async { self?.revealFocused() }
        }
    }

    private func revealFocused() {
        guard reserve > 0, let scroll = enclosingScrollView, var view = window?.firstResponder as? NSView else { return }
        // A text field edits in the window's field editor, which it delegates.
        if let editor = view as? NSText, editor.isFieldEditor, let field = editor.delegate as? NSView { view = field }
        guard view !== scroll.documentView, view.isDescendant(of: scroll.contentView) else { return }
        let rect = view.convert(view.bounds, to: scroll).offsetBy(dx: 0, dy: -scroll.bounds.minY)
        let lift = PreviewReserve.lift(top: rect.minY, bottom: rect.maxY, room: PreviewReserve.room(above: view), reserve: reserve,
                                       visible: scroll.bounds.height - scroll.contentInsets.bottom)
        guard lift > 0 else { return }
        let clip = scroll.contentView
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: max(-scroll.contentInsets.top, clip.bounds.minY - lift)))
        scroll.reflectScrolledClipView(clip)
    }
}
#endif
