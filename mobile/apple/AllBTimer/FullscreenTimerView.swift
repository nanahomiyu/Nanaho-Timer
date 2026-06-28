import SwiftUI
import UIKit

/// Full-screen landscape timer, intended for use on a second iPad placed
/// beside the device that runs the game.
///
/// Surface contract: nothing but the timer text. No phase label, no
/// progress bar, no sync state badge. Tap or swipe to dismiss.
///
/// Advanced-mode offsets: when ``offsetsMs`` is non-empty, render small
/// "SS" readouts in the bottom-left (and bottom-right when 2 are set).
/// They sit inside the same screen rectangle as the main timer — no
/// separate window — to satisfy the cross-platform contract that the
/// timer surface stays a single frame.
struct FullscreenTimerView: View {
    let battleTime: String
    let offsetsMs: [Int64]
    let showMs: Bool
    let onDismiss: () -> Void

    /// Live timezone — bootstrapped from the caller's snapshot but
    /// updated in-place when the OS broadcasts a tz change. Without
    /// this observer the fullscreen view stayed anchored to the zone
    /// captured at presentation time, so a user who travelled across
    /// a tz boundary or hit a DST transition while the view was on
    /// screen saw the timer render against the wrong zone until they
    /// dismissed and re-presented. Mirrors ``PiPTimerSheet``'s
    /// ``onChange(of: timeZoneId)`` and the cross-platform contract
    /// sync contract.
    @State private var liveTimeZoneId: String
    @State private var timeline: SessionTimeline

    @ObservedObject private var remote = SharedRemoteClock.shared

    /// iPhone vs iPad split. ``horizontalSizeClass`` is unreliable here
    /// because iPhone Pro / Pro Max in landscape report
    /// ``.regular`` for horizontal — exactly the device that motivated
    /// this fix in the first place. ``UIDevice.userInterfaceIdiom`` is
    /// the cleanest "is this a phone" signal and aligns with the
    /// "iPad UI must keep working" constraint: the iPad branch keeps
    /// the dramatic 180 pt sizing it shipped with.
    private var isPhone: Bool {
        UIDevice.current.userInterfaceIdiom == .phone
    }

    init(
        battleTime: String,
        timeZoneId: String,
        offsetsMs: [Int64] = [],
        showMs: Bool = true,
        onDismiss: @escaping () -> Void,
    ) {
        self.battleTime = battleTime
        self.offsetsMs = SessionTimeline.sanitizeOffsets(offsetsMs.map { Optional($0) })
        self.showMs = showMs
        self.onDismiss = onDismiss
        _liveTimeZoneId = State(initialValue: timeZoneId)
        _timeline = State(
            initialValue: SessionTimeline(battleTime: battleTime, timeZoneId: timeZoneId),
        )
    }

    var body: some View {
        ZStack {
            // Pure black, not the (0.05, 0.07, 0.10) dark-blue tint
            // — matches the PiP card so a user using both surfaces
            // side-by-side sees a single consistent dark surface.
            Color.black.ignoresSafeArea()

            // 8-character ``MM:SS:CC`` at 180 pt + 4 pt kerning is
            // ~820 pt wide with Inter Bold's monospaced digits, which
            // overflows iPhone Pro Max landscape (~852 pt minus safe
            // areas) and clips the centiseconds to an ellipsis.
            // ``minimumScaleFactor`` does not reliably account for
            // ``.kerning`` so the safe fix is to lower the baseline
            // size and kerning on phone idiom; iPad keeps 180 pt.
            // ``minimumScaleFactor(0.5)`` is still kept as the safety
            // net for portrait phone orientation.
            Text(timerText)
                .font(FontLoader.timerFont(size: isPhone ? 120 : 180))
                .foregroundStyle(.white)
                .monospacedDigit()
                .kerning(isPhone ? 2 : 4)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .padding(.horizontal, isPhone ? 12 : 24)
                .accessibilityLabel("Battle timer")

            if !offsetsMs.isEmpty {
                offsetCorners
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2, perform: onDismiss)
        .gesture(
            DragGesture(minimumDistance: 40)
                .onEnded { value in
                    if abs(value.translation.height) > 80 {
                        onDismiss()
                    }
                }
        )
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
            let newId = TimeZone.current.identifier
            if newId != liveTimeZoneId {
                liveTimeZoneId = newId
                timeline = SessionTimeline(battleTime: battleTime, timeZoneId: newId)
            }
        }
    }

    private var timerText: String {
        return timeline.formatRemaining(nowUtcMs: remote.nowUtcMs, showCentiseconds: showMs)
    }

    private var offsetCorners: some View {
        // ``offsetsMs`` is at most two entries by construction (the model
        // sanitises before presentation). Index 0 → bottom-leading,
        // index 1 → bottom-trailing. iPad renders at ~36 pt; phone
        // drops to ~26 pt with tighter padding so the corners do not
        // crowd the centred 120 pt main timer on a narrower screen.
        let offsetSize: CGFloat = isPhone ? 26 : 36
        let offsetKerning: CGFloat = isPhone ? 1 : 2
        let hPadding: CGFloat = isPhone ? 20 : 32
        let vPadding: CGFloat = isPhone ? 14 : 24
        return VStack {
            Spacer()
            HStack {
                if let firstOffset = offsetsMs.first {
                    Text(timeline.formatOffsetSeconds(nowUtcMs: remote.nowUtcMs, offsetMs: firstOffset))
                        .font(FontLoader.timerFont(size: offsetSize))
                        .foregroundStyle(Color(red: 0.61, green: 0.69, blue: 0.83))
                        .monospacedDigit()
                        .kerning(offsetKerning)
                }
                Spacer(minLength: 0)
                if offsetsMs.count >= 2 {
                    Text(timeline.formatOffsetSeconds(nowUtcMs: remote.nowUtcMs, offsetMs: offsetsMs[1]))
                        .font(FontLoader.timerFont(size: offsetSize))
                        .foregroundStyle(Color(red: 0.61, green: 0.69, blue: 0.83))
                        .monospacedDigit()
                        .kerning(offsetKerning)
                }
            }
            .padding(.horizontal, hPadding)
            .padding(.bottom, vPadding)
        }
    }
}
