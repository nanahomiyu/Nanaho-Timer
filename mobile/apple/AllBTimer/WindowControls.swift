import SwiftUI

/// The room the system's window buttons take in the leading top corner: an iPadOS 26 window has
/// them over the app's own content. Zero on a phone, a full screen and before iPadOS 26.
private struct WindowControlsKey: EnvironmentKey {
    static let defaultValue: CGSize = .zero
}

enum WindowControls {
    /// How far the buttons reach once a press has opened them, from the window's corner. The system
    /// reports only the folded ones (`containerCornerInsets`), and it takes every press on these.
    /// The expanded controls occupy about 125.75 x 53.75 pt across window sizes.
    static let opened = CGSize(width: 126, height: 54)

    /// How much lower they open in a window that stands at the very top of the screen, under the menu
    /// bar. Such a window has no top safe area; one below the top has 10 pt.
    static let lower: CGFloat = 19

    /// `reach` for a window with the safe area `top`.
    static func reach(_ area: CGSize, top: CGFloat) -> CGSize {
        area == .zero || top > 0 ? area : CGSize(width: area.width, height: max(area.height, opened.height + lower))
    }

    /// The area nothing that takes presses may touch, folded or open, for the reported `corner`.
    static func reach(_ corner: CGSize) -> CGSize {
        corner == .zero ? .zero : CGSize(width: max(corner.width, opened.width), height: max(corner.height, opened.height))
    }
}

extension EnvironmentValues {
    var windowControls: CGSize {
        get { self[WindowControlsKey.self] }
        set { self[WindowControlsKey.self] = newValue }
    }
}

/// Reads the corner once for a whole screen, so nothing moves with a scroll.
struct ReadsWindowControls: ViewModifier {
    /// Optional corner override for window layouts the system does not currently report.
    @Environment(\.windowControls) private var given
    @State private var corner: CGSize = .zero

    func body(content: Content) -> some View {
        #if os(iOS)
        content
            .environment(\.windowControls, given == .zero ? corner : given)
            .background {
                if #available(iOS 26, *), UIDevice.current.userInterfaceIdiom == .pad {
                    Color.clear
                        .onGeometryChange(for: CGSize.self) { proxy in
                            // Both top corners are given the screen's rounding; the buttons are on one side only.
                            let corners = proxy.containerCornerInsets
                            guard corners.topLeading.width > corners.topTrailing.width + 1 else { return .zero }
                            return CGSize(width: corners.topLeading.width, height: corners.topLeading.height)
                        } action: { corner = $0 }
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }
            }
        #else
        content
        #endif
    }
}

/// A screen's top row starts beside the window buttons where it would lie under them; one that begins with a
/// button, beside the opened ones.
struct ClearsWindowControls: ViewModifier {
    var button = false
    @Environment(\.windowControls) private var controls
    @State private var left: CGFloat = 0
    private static let gap: CGFloat = 6

    func body(content: Content) -> some View {
        #if os(iOS)
        let width = (button ? WindowControls.reach(controls) : controls).width
        content
            .padding(.leading, width > 0 ? max(0, width + Self.gap - left) : 0)
            // The row's place without that room: the row fills its column, so the room cannot move
            // what is measured here, and whole points keep a rounding from asking again.
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minX.rounded(.down) } action: { left = $0 }
        #else
        content
        #endif
    }
}
