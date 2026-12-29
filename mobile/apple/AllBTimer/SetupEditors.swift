import SwiftUI

/// Keep the capture-only SetupPanel set separate from live presentation.
enum SetupEditor: String, Identifiable {
    case look, size, rhythm, advanced, region, calibration
    var id: Self { self }

    var titleKey: String {
        switch self {
        case .look: return "look_label"
        case .size:
            #if os(iOS)
            return "pip_size_title"
            #else
            return "overlay_size_label"
            #endif
        case .rhythm: return "rhythm_title"
        case .advanced: return "advanced_mode"
        case .region: return "region_label"
        case .calibration: return "calibration_label"
        }
    }

    var symbol: String {
        switch self {
        case .look: return "paintpalette"
        case .size: return "aspectratio"
        case .rhythm: return "metronome"
        case .advanced: return "plus.forwardslash.minus"
        case .region: return "globe"
        case .calibration: return "slider.horizontal.3"
        }
    }

    var identifier: String {
        switch self {
        case .look: return "look_disclosure"
        case .size:
            #if os(iOS)
            return "pip_size_disclosure"
            #else
            return "overlay_size_disclosure"
            #endif
        case .rhythm: return "rhythm_disclosure"
        case .advanced: return "advanced_mode_button"
        case .region: return "sync_region_field"
        case .calibration: return "calibration_disclosure"
        }
    }

    var showsPreview: Bool { self == .look || self == .size || self == .rhythm || self == .advanced }

    /// Live clock rate for an editor sheet's preview: full `fps` while a
    /// preview-bearing sheet is visible and active (even when the floating
    /// overlay or PiP is open), nil otherwise.
    func sheetLiveRate(fps: Int64, active: Bool, visible: Bool) -> Int64? {
        guard showsPreview, visible, active else { return nil }
        return fps
    }
}

struct SetupSummaryRow: View {
    let editor: SetupEditor
    /// The spoken value, and the drawn one unless ``display`` is set.
    let value: String
    var display: Text?
    let action: () -> Void
    @EnvironmentObject private var localization: LocalizationManager
    @Environment(\.setupPalette) private var palette
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let title = localization.t(editor.titleKey)
        Button(action: action) {
            HStack(spacing: 12) {
                if !type.isAccessibilitySize {
                    Image(systemName: editor.symbol)
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(palette.accent)
                        .frame(width: 22)
                        .accessibilityHidden(true)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        RowText(label: title)
                        Spacer(minLength: 0)
                        summary
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        RowText(label: title)
                        summary
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(palette.hint(contrast == .increased))
                    .accessibilityHidden(true)
            }
            .multilineTextAlignment(.leading)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .contentShape(Rectangle())
        }
        .setupButton(.row, in: RoundedRectangle(cornerRadius: SetupRadius.row, style: .continuous), highlight: SetupHighlight(x: -8, y: 2))
        .accessibilityLabel(title)
        .accessibilityValue(value)
        .accessibilityIdentifier(editor.identifier)
    }

    private var summary: some View {
        (display ?? Text(value))
            .uiText(SetupType.label, relativeTo: .subheadline)
            .foregroundStyle(palette.hint(contrast == .increased))
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// One attached sheet at a time on both platforms. Every way out (Done, a
/// swipe, Escape, the parent closing) runs the same clean-up once, for the
/// editor that was actually on screen.
struct SetupEditorPresentation<Card: View>: ViewModifier {
    @Binding var selection: SetupEditor?
    @ObservedObject var model: TimerAppModel
    var didDismiss: (SetupEditor) -> Void = { _ in }
    @ViewBuilder let card: (SetupEditor) -> Card
    @State private var presented: SetupEditor?

    func body(content: Content) -> some View {
        content.sheet(item: $selection, onDismiss: finish) { route in
            card(route)
                .tellsMascot()
                .interactiveDismissDisabled(route == .advanced && model.firstInvalidOffset != nil)
                .onAppear {
                    guard presented == nil else { return }
                    presented = route
                    MascotSettings.shared.editor.send(route)
                }
        }
    }

    private func finish() {
        guard let route = presented else { return }
        presented = nil
        if route == .advanced, model.advancedModeEnabled { model.finishOffsetEditing() }
        model.endEditingTarget()
        #if os(macOS)
        SetupColorPanel.close()
        #endif
        MascotSettings.shared.editor.send(nil)
        didDismiss(route)
    }
}

// MARK: - Blocks

private struct EditorCardsKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True inside an editor's own sheet, whose blocks are cards on its ground.
    var editorCards: Bool {
        get { self[EditorCardsKey.self] }
        set { self[EditorCardsKey.self] = newValue }
    }
}

/// One block of an editor. In its sheet it is a card, like the setup screen's;
/// inside a page's own card (the guide) it stays flat, never a card in a card.
///
/// It holds its rows, not a closure that makes them: SwiftUI took a block whose
/// closure captured only the model for equal, and its numbers stood still
/// under a drag.
struct EditorBlock<Content: View>: View {
    private let spacing: CGFloat
    private let content: Content
    @Environment(\.editorCards) private var cards

    init(spacing: CGFloat = 12, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        let stack = VStack(alignment: .leading, spacing: spacing) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
        if cards {
            stack.setupCard()
        } else {
            stack
        }
    }
}

/// The hairline between two flat blocks; cards are already apart.
struct EditorBlockDivider: View {
    @Environment(\.editorCards) private var cards
    var body: some View { if !cards { RowDivider() } }
}

// MARK: - Sheet

/// The preview and the title stay outside the scrolling controls, so the
/// setting being changed is always in view beside its effect.
struct SetupEditorSheet<Preview: View, Editor: View>: View {
    let editor: SetupEditor
    let fps: Int64
    let close: () -> Void
    @ViewBuilder let preview: (_ aidsLive: Bool) -> Preview
    @ViewBuilder let controls: () -> Editor
    @StateObject private var localization = LocalizationManager.shared
    @StateObject private var theme = ThemeManager.shared
    @StateObject private var editing = SetupEditing()
    @Environment(\.setupPalette) private var palette
    @Environment(\.setupFrozen) private var frozen
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var type
    #if os(macOS)
    @Environment(\.controlActiveState) private var controlActiveState
    #else
    @State private var detent: PresentationDetent
    #endif

    init(
        editor: SetupEditor, fps: Int64, close: @escaping () -> Void,
        @ViewBuilder preview: @escaping (_ aidsLive: Bool) -> Preview,
        @ViewBuilder controls: @escaping () -> Editor
    ) {
        self.editor = editor
        self.fps = fps
        self.close = close
        self.preview = preview
        self.controls = controls
        #if os(iOS)
        // The short editor opens at half height, over the clock it moves.
        _detent = State(initialValue: editor == .calibration ? .medium : .large)
        #endif
    }

    private var title: String { localization.t(editor.titleKey) }

    private var sheetLiveFps: Int64? {
        guard frozen == nil else { return nil }
        #if os(macOS)
        let active = controlActiveState != .inactive
        #else
        let active = scenePhase == .active
        #endif
        return editor.sheetLiveRate(fps: fps, active: active, visible: scenePhase != .background)
    }

    var body: some View {
        chrome
            .environment(\.setupEditing, editing)
            .environment(\.editorCards, true)
            .uiLanguage(localization.locale)
            .environmentObject(localization)
            .environmentObject(theme)
            .tint(palette.accent)
            .preferredColorScheme(theme.preferredColorScheme)
            .liveClockDemand(.sheet, fps: sheetLiveFps)
    }

    #if os(iOS)
    private var chrome: some View {
        NavigationStack {
            page
                .background(palette.bg.ignoresSafeArea())
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        Text(title)
                            .uiText(17, bold: true, relativeTo: .headline)
                            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .accessibilityAddTraits(.isHeader)
                    }
                    ToolbarItem(placement: .topBarTrailing) { SheetDone(action: close) }
                }
        }
        .presentationDetents(resizable ? [.medium, .large] : [.large], selection: $detent)
        .presentationDragIndicator(.visible)
        // Typing and the largest text both need the full height.
        .modifier(MascotOnChange(value: editing.active) { if $0 { detent = .large } })
        .onAppear { if type.isAccessibilitySize { detent = .large } }
    }

    private var resizable: Bool {
        !type.isAccessibilitySize && (editor == .region || editor == .size || editor == .calibration)
    }
    #else
    private var chrome: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(title)
                    .uiText(20, bold: true, relativeTo: .title2)
                    .foregroundStyle(palette.ink)
                    .accessibilityAddTraits(.isHeader)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                SheetDone(action: close)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            page
        }
        .background(palette.bg)
        // A press beside a field ends its edit; this window has its own.
        .background(EditingEndsOutside())
        .background(MacOutsideClickDismiss {
            editing.escape()
            close()
        }.frame(width: 0, height: 0))
        .background(SheetOpensUnfocused().frame(width: 0, height: 0))
        .frame(minWidth: 400, idealWidth: 510, maxWidth: 560, minHeight: 280, idealHeight: height, maxHeight: 760)
        .onExitCommand { if !editing.escape() { close() } }
    }

    private var height: CGFloat {
        switch editor {
        case .calibration: return 372
        case .size: return 470
        case .region: return 600
        default: return 680
        }
    }
    #endif

    private var page: some View {
        let aidsLive = sheetLiveFps == fps
        return GeometryReader { geo in
            VStack(spacing: 0) {
                // Leave room for the keyboard in very short landscape windows.
                if editor.showsPreview, geo.size.height >= 180 {
                    #if os(macOS)
                    let height = editor == .size
                        ? min(190, max(108, geo.size.height * 0.40))
                        : min(148, max(84, geo.size.height * 0.26))
                    #else
                    let height = min(148, max(84, geo.size.height * 0.26))
                    #endif
                    preview(aidsLive)
                        .environment(\.previewPosition, .pinned(height: height))
                        .frame(height: height, alignment: .top)
                        .padding(.top, 4)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 12)
                }
                ScrollView {
                    controls()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                        .padding(.top, 4)
                        .padding(.bottom, 24)
                        // The field being typed in comes over the keyboard as in the guide.
                        .background(alignment: .top) { PreviewReserve(reserve: 0).frame(width: 0, height: 0) }
                }
                .scrollDismissesKeyboard(.interactively)
                // Under the preview, but on past the home indicator.
                .clipShape(OpenBelow())
            }
        }
    }
}

private struct OpenBelow: Shape {
    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height + 200))
    }
}

#if os(macOS)
/// AppKit gives a new sheet's first text field the caret, so a stray key would
/// change a colour or an offset. A sheet opens with nothing being edited.
private struct SheetOpensUnfocused: NSViewRepresentable {
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {}

    final class Probe: NSView {
        private var key: NSObjectProtocol?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            release()
            guard let window else { return }
            DispatchQueue.main.async { [weak window] in window.map(Self.clear) }
            key = NotificationCenter.default.addObserver(
                forName: NSWindow.didBecomeKeyNotification, object: window, queue: nil
            ) { [weak self, weak window] _ in
                MainActor.assumeIsolated {
                    self?.release()
                    window.map(Self.clear)
                }
            }
        }

        private static func clear(_ window: NSWindow) {
            if EditingFocus.editing(in: window) != nil { window.makeFirstResponder(nil) }
        }

        private func release() {
            key.map(NotificationCenter.default.removeObserver)
            key = nil
        }
    }
}
#endif

/// Done, the sheet's one filled action: Liquid Glass in the iOS 26 bar, a matching
/// custom capsule on Mac, a filled pill before 26.
struct SheetDone: View {
    let action: () -> Void
    @EnvironmentObject private var localization: LocalizationManager
    @Environment(\.setupPalette) private var palette
    @Environment(\.setupFrozen) private var frozen
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        surface
            .id(themeRebuildKey(isDark: palette.isDark, colorScheme: colorScheme))
            .accessibilityIdentifier("setup_editor_done")
    }

    private var word: some View {
        Text(localization.t("practice_done"))
            .uiText(SetupType.body, bold: true, relativeTo: .headline)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .foregroundStyle(palette.ink)
    }

    @ViewBuilder private var surface: some View {
        #if os(iOS)
        if #available(iOS 26, *), frozen == nil {
            Button(action: action) { word.padding(.horizontal, 4) }
                .buttonStyle(.glassProminent)
                .tint(palette.pick)
        } else {
            pill
        }
        #else
        pill
            // Return finishes the sheet; Escape is its exit command.
            .keyboardShortcut(.defaultAction)
        #endif
    }

    private var pill: some View {
        ActionButton(paint: .pick, shape: Capsule(style: .circular), action: action) {
            word
                .padding(.horizontal, 18)
                .frame(minHeight: SetupSize.control)
                .contentShape(Capsule())
        }
        .fixedSize()
    }
}

#if os(macOS)
/// The shared colour panel belongs to the well that opened it. Closing a sheet
/// or changing what it edits closes it, and a late colour finds no owner.
@MainActor
enum SetupColorPanel {
    static weak var owner: NSColorWell?

    static func close() {
        guard let well = owner else { return }
        owner = nil
        guard well.isActive else { return }
        well.deactivate()
        if NSColorPanel.sharedColorPanelExists { NSColorPanel.shared.close() }
    }
}
#endif
