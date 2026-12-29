import Combine
import NanahoCoreC
import SwiftUI

/// Pinned format locale for the sync-status uncertainty readings.
/// Foundation's ``String(format:)`` is locale-sensitive: on a French or
/// German region ``%.1f`` renders ``"12,3"``, which looks broken inside the
/// translated status text. All four UI locales use a dot.
private let posixLocale = Locale(identifier: "en_US_POSIX")

/// Panels a caller can open.
enum SetupPanel: String, CaseIterable {
    case look, size, calibration, rhythm
}

/// The setup column and its sheets share the wizard's editors. Live actions
/// stay in the viewport, in front of the corner figure.
///
/// Colours come from ``SetupPalette`` (one value per theme, set at the root),
/// words from the rounded UI faces (``UIFaces``, per-locale stacks), timer
/// digits from the timer faces. Glass is a background layer of each card
/// (``SetupCardBackground``), so the theme-keyed glass rebuild never resets
/// the state of the card's content.
struct ContentView: View {
    @StateObject private var model: TimerAppModel
    /// Neither ``SharedRemoteClock`` nor its per-frame ``live`` clock is
    /// observed at this scope: a frame would re-evaluate the whole screen.
    /// Leaves observe them (``LiveSyncChip``, ``LiveStatusLine``,
    /// ``ResyncButton``: the slow status; ``LiveSyncedClockTile``,
    /// ``SetupPreviewStage``, ``OffsetPreviewText``: ``live``), which runs at
    /// ``setupLiveFps`` and stops when nobody can see it.
    @StateObject private var localization = LocalizationManager.shared
    @StateObject private var theme = ThemeManager.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var showingFullscreen = false
    @ObservedObject private var battleWindow = PiPTimerController.BattleWindow.shared
    private var pipController: PiPTimerController { battleWindow.current }
    @State private var pipActive = PiPTimerController.BattleWindow.shared.current.isActive
    /// Captured at button-tap time so the `.fullScreenCover` body never
    /// re-reads `model.composedBattleTime` during a clock tick
    /// (re-publishing view-model state inside a view update freezes the
    /// main thread). Every other setting is read live from the model.
    @State private var presentedBattleTime: String?
    /// The surface the preview and the look editor show.
    @State private var previewSurface: PreviewSurface = .pip
    #else
    @Environment(\.controlActiveState) private var controlActiveState
    /// The window is on screen (the wizard's guide figure pauses otherwise).
    @State private var windowVisible = true
    /// Observed for its rarely-changing ``isShowing`` flag only.
    @ObservedObject private var macOverlay = MacOverlayController.shared
    #endif
    @State private var languageChoice = ChoiceOpenState()
    @State private var editor: SetupEditor?
    @State private var resizingOverlay = false
    /// VoiceOver returns to the row whose sheet closed.
    @AccessibilityFocusState private var returnRow: SetupEditor?
    private let inlinePanels: Set<SetupPanel>
    /// The rhythm aid selected at first (snapshots: an aid bit, 0 = default).
    private let rhythmAid: Int32

    /// Snapshots: a fixed clock and status, no sync bootstrap.
    private let frozen: SetupFrozenState?
    /// Snapshots: the theme (the shared ``ThemeManager`` stays untouched).
    private let forcedDark: Bool?
    /// Snapshots render the whole column without a scroll view, at
    /// the width they give the columns rule (the app reads its window's).
    private let scrolls: Bool
    private let fixedColumns: SetupColumns?

    init(
        model: TimerAppModel? = nil,
        frozen: SetupFrozenState? = nil,
        forcedDark: Bool? = nil,
        open: Set<SetupPanel> = [],
        rhythmAid: Int32 = 0,
        scrolls: Bool = true,
        width: CGFloat? = nil,
        initialEditor: SetupEditor? = nil
    ) {
        self.scrolls = scrolls
        fixedColumns = width.flatMap { SetupColumns(width: $0) }
        _model = StateObject(wrappedValue: model ?? TimerAppModel())
        self.frozen = frozen
        self.forcedDark = forcedDark
        var panels = open
        var aid = rhythmAid
        #if DEBUG
        // `-setupOpen look,size,calibration` opens the selected panels.
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-setupOpen"), i + 1 < args.count {
            for name in args[i + 1].split(separator: ",") {
                if let panel = SetupPanel(rawValue: String(name)) { panels.insert(panel) }
            }
        }
        // `-setupRhythmAid 2` expands the settings for that aid.
        if let i = args.firstIndex(of: "-setupRhythmAid"), i + 1 < args.count, let bit = Int32(args[i + 1]) { aid = bit }
        #endif
        self.rhythmAid = aid
        // Frozen scrolling forms exercise preview pinning and focus too.
        let inline = !scrolls || frozen != nil
        inlinePanels = inline ? panels : []
        let initial = SetupPanel.allCases.first(where: panels.contains)
        _editor = State(initialValue: initialEditor ?? (inline ? nil : initial.flatMap { SetupEditor(rawValue: $0.rawValue) }))
    }

    private var isDark: Bool {
        if let forcedDark { return forcedDark }
        switch theme.mode {
        case .light: return false
        case .dark: return true
        case .system: return colorScheme == .dark
        }
    }

    private var palette: SetupPalette { SetupPalette(isDark: isDark) }

    private func t(_ key: String) -> String { localization.t(key) }

    var body: some View {
        ZStack {
            SetupBackground()
                #if os(iOS)
                .background {
                    if frozen == nil {
                        PiPBackdropHost(model: model, pipController: .battle)
                    }
                }
                #endif
            // A press outside a text field ends its edit (the wizard's fields too).
            EditingEndsOutside()
            // The setup page and the guide alike.
            KeyNavigationWatch()
            #if os(macOS)
            WindowVisibilityReader(visible: $windowVisible).frame(width: 0, height: 0)
            #endif
            if let session = model.wizard {
                WizardScreen(
                    model: model, session: session, host: .current, overlayActive: wizardOverlayActive,
                    paused: !wizardFocused
                ) { step, wide in
                    wizardPage(step, wide: wide)
                }
            } else if scrolls {
                GeometryReader { geo in
                    let columns = SetupColumns(width: geo.size.width)
                    ZStack(alignment: .topLeading) {
                        ScrollViewReader { proxy in
                            PreviewScrollView(layout: columns != nil, topInset: geo.safeAreaInsets.top) {
                                page(columns)
                                    .modifier(MascotScrollPadding())
                            }
                            .scrollDismissesKeyboard(.interactively)
                            #if DEBUG
                            .task { await DebugSetupDemo.scroll(proxy) }
                            #endif
                        }
                        // Outside the scroll view, so it never scrolls away.
                        if let columns { sideStage(columns) }
                    }
                }
                .modifier(MascotScene(model: model, dock: dock))
            } else {
                page(fixedColumns).overlay(alignment: .topLeading) {
                    if let fixedColumns { sideStage(fixedColumns) }
                }
            }
        }
        // Set inside the presentation: a sheet's own controls never inherit it.
        .environment(\.setupHoverBlocked, editingSetup || languageChoice.open)
        .modifier(SetupEditorPresentation(selection: $editor, model: model, didDismiss: { closed in
            resizingOverlay = false
            returnRow = closed
        }, card: editorSheet))
        // An edit in progress is kept when the app leaves the screen.
        .modifier(MascotOnChange(value: scenePhase) { if $0 == .background { model.settleDraft() } })
        .onDisappear { model.settleDraft() }
        .modifier(ReadsWindowControls())
        .environment(\.setupPalette, palette)
        .uiLanguage(localization.locale)
        .environment(\.setupFrozen, frozen)
        .environmentObject(localization)
        .environmentObject(theme)
        .tint(palette.accent)
        .preferredColorScheme(forcedDark.map { $0 ? .dark : .light } ?? theme.preferredColorScheme)
        // The setup screen is not a timer surface: its live text runs at the
        // surface rate only while it is the screen being looked at.
        .liveClockDemand(.setup, fps: frozen == nil ? setupLiveFps : nil)
        // The sync chip's re-read, one owner for both chips (setup and the
        // wizard's sync page): every 2 s while the setup screen is looked at
        // (its live text runs), none while hidden.
        .task(id: frozen == nil && setupLiveFps != nil) {
            guard frozen == nil, setupLiveFps != nil else { return }
            while !Task.isCancelled {
                SharedRemoteClock.shared.refreshStatus()
                try? await Task.sleep(nanoseconds: Self.syncRereadNs)
            }
        }
        .task {
            guard frozen == nil else { return }
            FontLoader.registerBundledFonts()
            await model.bootstrap()
        }
        #if DEBUG
        .task { await DebugSetupDemo.run(theme: theme, editor: $editor, model: model) }
        #if os(iOS)
        .task {
            var prepared = false
            await DebugPiPMeasure.prepare(model: model) {
                guard let battleTime = model.commit() else { return }
                if !pipController.practiceTakeoverActive {
                    pipController.follow(model, battleTime: battleTime)
                }
                prepared = true
            }
            if prepared {
                await DebugPiPMeasure.run(model: model, controller: pipController)
            }
        }
        #endif
        .task {
            await DebugSetupDemo.liveOpen(model: model) {
                #if os(iOS)
                guard let battleTime = model.commit() else { return }
                presentedBattleTime = battleTime
                showingFullscreen = true
                #else
                startMacOverlay()
                #endif
            }
        }
        #endif
        #if os(iOS)
        .fullScreenCover(isPresented: $showingFullscreen) {
            if let battleTime = presentedBattleTime {
                FullscreenTimerView(
                    battleTime: battleTime,
                    timeZoneId: model.timeZoneId,
                    offsetsMs: model.effectiveOffsets,
                    showMs: model.showMs,
                    frameRate: model.pipFrameRate,
                    look: model.fullscreenLook,
                    offsetLayout: model.pipOffsetLayout,
                    offsetTags: model.offsetTags,
                    rhythm: model.rhythm,
                    onDismiss: { showingFullscreen = false }
                )
                .tellsMascot()
            }
        }
        .onReceive(pipController.$isActive) { if pipActive != $0 { pipActive = $0 } }
        // The system's floating-window size, for the PiP size panel.
        .onReceive(pipController.$windowSize) { size in
            if model.pipWindowSize != size { model.pipWindowSize = size }
        }
        #endif
    }

    /// The controls: one centred column, or on a wide screen the left one
    /// beside the preview (``SetupColumns``). One tree for both, so a resize
    /// across the breakpoint keeps every card's own state.
    private func page(_ columns: SetupColumns?) -> some View {
        column(stage: columns == nil)
            .padding(.leading, columns?.leading ?? 0)
            .frame(maxWidth: .infinity, alignment: columns == nil ? .center : .leading)
    }

    /// The screen's column; `stage`: the preview in the display card.
    /// Sections carry ids for the debug scroll anchors (`-setupScroll
    /// display`) and keep their place across the breakpoint.
    private func column(stage: Bool) -> some View {
        VStack(alignment: .leading, spacing: SetupSize.cardGap) {
            header.modifier(SetupHeaderHeight()).scrollKeep("header").zIndex(0.5)
            syncCard.scrollKeep("tiles").id("actions")
            battleCard.scrollKeep("battle").id("battle")
            displayCard(stage: stage).scrollKeep("display").id("display").modifier(PreviewLayer())
            PracticeEntryCard(model: model).scrollKeep("practice").id("practice").zIndex(-1)
            toolsCard.scrollKeep("tools")
            footer.scrollKeep("footer").id("footer")
            if !scrolls {
                // The full-height capture has no viewport to attach the dock to.
                GeometryReader { geo in
                    dock(size: geo.size)
                }
                .frame(height: 64)
                .padding(.horizontal, -20)
            }
        }
        .padding(.horizontal, SetupColumns.padding)
        .padding(.top, 12)
        .padding(.bottom, 28)
        // One column: iPad and iPhone landscape read as a sheet of
        // controls, not edge-to-edge fields.
        .frame(maxWidth: SetupColumns.column)
    }

    /// The wide screen's preview: the one stage, at the top of its column.
    /// The controls take every press and come first in the focus order.
    private func sideStage(_ columns: SetupColumns) -> some View {
        previewStage
            .frame(width: columns.sideWidth)
            .allowsHitTesting(false)
            .padding(.leading, columns.side)
            .padding(.top, SetupColumns.top)
    }

    static let syncRereadNs: UInt64 = 2_000_000_000

    /// Frame rate of the setup screen's live text (``LiveClock.setupRate``).
    /// iOS: focused = the scene is active; stopped under the fullscreen cover
    /// and in the background; a floating PiP card counts as the timer. macOS:
    /// focused = the window is key; the floating overlay is the timer while
    /// it shows.
    private var setupLiveFps: Int64? {
        let fps = Int64(model.pipFrameRate.rawValue)
        #if os(iOS)
        return LiveClock.setupRate(
            fps: fps,
            focused: scenePhase == .active,
            visible: scenePhase != .background && !showingFullscreen,
            overlayActive: pipActive
        )
        #else
        return LiveClock.setupRate(
            fps: fps,
            focused: controlActiveState == .key,
            visible: windowVisible && scenePhase != .background,
            overlayActive: macOverlay.isShowing
        )
        #endif
    }

    // MARK: Header

    /// Version from the bundle (`MARKETING_VERSION`), never a literal.
    private static let appVersionLabel: String = {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return version.map { "v\($0)" } ?? ""
    }()

    /// Keep the brand legible. When the controls would crowd it, give them
    /// a separate row, still at the trailing edge.
    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                headerTitle()
                Spacer(minLength: 0)
                headerPickers
            }
            HStack(spacing: 12) {
                headerTitle(compact: true)
                Spacer(minLength: 0)
                headerPickers
            }
            VStack(alignment: .leading, spacing: 8) {
                headerTitle()
                headerPickers.frame(maxWidth: .infinity, alignment: .trailing)
            }
            // The largest text: the whole name, then the version under it.
            VStack(alignment: .leading, spacing: 8) {
                headerTitle(stacked: true)
                headerPickers.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .modifier(ClearsWindowControls())
    }

    private func headerTitle(compact: Bool = false, stacked: Bool = false) -> some View {
        let name = localization.locale.appName
        let layout = compact || stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 1))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        return layout {
            Text(name)
                .uiText(compact ? 19 : SetupType.display, bold: true, relativeTo: .title)
                // Between words, never inside one.
                .lineLimit(name.contains(" ") ? 2 : 1)
                .minimumScaleFactor(0.6)
                .foregroundStyle(palette.ink)
                .accessibilityAddTraits(.isHeader)
            // Hidden in snapshot renders, which must not change with a
            // version bump.
            if !Self.appVersionLabel.isEmpty, frozen == nil {
                Text(Self.appVersionLabel)
                    .uiText(SetupType.chip, bold: true, relativeTo: .caption)
                    .foregroundStyle(palette.ink3)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var headerPickers: some View {
        AdaptiveGlassGroup(spacing: 6, isDark: isDark) {
            HStack(spacing: 8) {
                MascotHeaderSlot()
                themeSwitch(compact: true)
                HeaderPicker(
                    systemImage: "globe",
                    label: t("language_tooltip"),
                    options: AppLocale.allCases.map { ($0, $0.displayName) },
                    selection: Binding(get: { localization.locale }, set: { localization.setLocale($0) }),
                    optionFont: { UIFaces.singleFace(UIFaces.endonymFace($0), bold: true, size: 15) },
                    identifier: "language_button", choice: $languageChoice
                )
            }
        }
    }

    private func themeSwitch(compact: Bool) -> some View {
        SegmentedChoice(
            label: t("theme_tooltip"),
            options: ThemeManager.Mode.allCases.map { ($0, t("theme_\($0.rawValue)")) },
            selection: Binding(get: { theme.mode }, set: { theme.setMode($0, animated: true) }),
            symbol: { $0.iconName },
            iconsOnly: compact
        )
        .accessibilityIdentifier(compact ? "theme_button" : "wizard_theme")
    }

    private var syncCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            tiles
            RowDivider()
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    LiveSyncChip()
                    Spacer(minLength: 0)
                    ResyncButton()
                }
                VStack(alignment: .leading, spacing: 4) {
                    LiveSyncChip()
                    ResyncButton()
                }
            }
            LiveStatusLine()
        }
        .setupCard()
    }

    // MARK: Tiles

    private var wideTiles: Bool {
        if dynamicTypeSize.isAccessibilitySize { return false }
        #if os(iOS)
        return horizontalSizeClass == .regular
        #else
        return true
        #endif
    }

    private var tiles: some View {
        let zone = InfoTile(title: t("current_timezone"), value: model.timezoneLabel)
        let clock = LiveSyncedClockTile(title: t("synced_local_time"), timeZoneId: model.timeZoneId)
        return Group {
            if wideTiles {
                HStack(alignment: .top, spacing: 16) {
                    clock
                    Rectangle().fill(palette.line).frame(width: 1).accessibilityHidden(true)
                    zone
                }
                // The divider takes the tiles' height, not the offered one.
                .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    clock
                    zone
                }
            }
        }
    }

    // MARK: Battle start

    private var battleCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            CardTitle(text: t("battle_start"))
            BattleTimeField(model: model)
            if model.invalidInputMessage != nil {
                // The model's message is a non-localized sentinel; the
                // four-locale text lives in the catalogue.
                Text(t("invalid_battle_time"))
                    .uiText(SetupType.hint, bold: true, relativeTo: .footnote)
                    .foregroundStyle(palette.seal)
            }
        }
        .fieldBlock()
        .setupCard()
    }

    // MARK: Display

    private var surface: PreviewSurface {
        #if os(iOS)
        return previewSurface
        #else
        return .overlay
        #endif
    }

    /// With the edit in progress: only the leaves that follow the draft
    /// (``DraftContent``) redraw while one is being dragged.
    private var currentLook: Customization.SurfaceLook { model.effectiveLook(for: surface.lookSurface) }

    private var previewInputs: PreviewInputs {
        let rhythm = model.effectiveRhythm
        #if os(iOS)
        let card = model.pipCard, layout = surface == .pip ? card.layout : model.pipOffsetLayout
        let pipWindow = surface == .pip ? model.pipWindowSize : nil
        #else
        let card = (size: model.effectivePipSize, offsetScale: model.effectivePipOffsetScale), layout = model.pipOffsetLayout
        let pipWindow: CGSize? = nil
        #endif
        return PreviewInputs(
            surface: surface,
            look: LiveLook.resolve(currentLook, surface: surface.lookSurface, host: surface.hostLook),
            offsetsMs: model.effectiveOffsets,
            showMs: model.showMs,
            layout: layout,
            tags: model.offsetTags,
            pipSize: card.size,
            pipOffsetScale: card.offsetScale,
            overlayScalePercent: model.effectiveOverlayScale,
            rhythm: CueSurfaceInput.on(rhythm) ? rhythm : nil,
            pipWindow: pipWindow
        )
    }

    private var previewMeter: String {
        let fps = model.pipFrameRate.label
        #if os(macOS)
        return "\(model.effectiveOverlayScale)% · \(fps)"
        #else
        return fps
        #endif
    }

    private var lookSummary: String {
        let resolved = currentLook.resolved(surface: surface.lookSurface, host: surface.hostLook)
        let name = LookEditor.faceName(Customization.timerFontIds[Int(resolved.font)], t: t)
        return surface.lookSurface.offersOpacity ? "\(name) · \(resolved.opacity_pct)%" : name
    }

    /// The wizard's surface step includes size in place and leaves the
    /// appearance editor to the following step.
    private func displayCard(stage: Bool = true, wizard: Bool = false, fpsHint: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            CardTitle(text: t("display_section_title"))
            #if os(iOS)
            surfaceChoice
            #endif
            if stage { previewStage }
            SetupSwitch(isOn: Binding(get: { model.showMs }, set: { model.setShowMs($0) })) {
                RowText(label: t("show_ms_label"), hint: t("show_ms_hint_short"))
            }
            .accessibilityIdentifier("show_ms_switch")
            RowDivider()
            frameRateRow(hint: fpsHint ?? t("frame_rate_hint_short"))

            VStack(alignment: .leading, spacing: 0) {
                if !wizard {
                    RowDivider()
                    draftSummary(.look, lookSummary)
                    if inlinePanels.contains(.look) { lookEditor.padding(.vertical, 12) }
                }
                if surface != .fullscreen {
                    VStack(alignment: .leading, spacing: 0) {
                        RowDivider()
                        if wizard {
                            #if os(iOS)
                            CardTitle(text: t(SetupEditor.size.titleKey)).padding(.vertical, 12)
                            #endif
                        } else {
                            draftSummary(.size, sizeSummary)
                        }
                        if wizard || inlinePanels.contains(.size) { sizeEditor.padding(.vertical, 12) }
                    }
                    .transition(reduceMotion ? .identity : .opacity)
                }
                #if os(macOS)
                if !wizard {
                    RowDivider()
                    MacOverlayPlaceRow().padding(.vertical, 6)
                }
                #endif
            }
        }
        .setupCard()
    }

    private func frameRateRow(hint: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            RowText(label: t(frameRateLabelKey), hint: hint)
            // All five rates at a glance, the same width each, at every size.
            SegmentedChoice(
                label: t(frameRateLabelKey),
                options: PiPFrameRate.allCases.map { ($0, String($0.rawValue)) },
                selection: $model.pipFrameRate,
                digits: true,
                spoken: \.label
            )
            .accessibilityIdentifier("frame_rate_field")
        }
    }

    private var sizeSummary: String {
        #if os(iOS)
        return pipSizeSummary
        #else
        return "\(model.effectiveOverlayScale)%"
        #endif
    }

    private var sizeEditor: some View {
        #if os(iOS)
        PiPSizePanel(model: model)
        #else
        DraftContent(draft: model.draft) {
            MacOverlaySizeRow(model: model, percent: model.effectiveOverlayScale, generation: model.draft.generation,
                              resizing: $resizingOverlay)
        }
        #endif
    }

    private var lookEditor: some View {
        LookEditor(model: model, surface: surface.lookSurface, host: surface.hostLook)
    }

    #if os(iOS)
    /// One choice for the preview, the look and the guide: which timer is being set up.
    private var surfaceChoice: some View {
        SegmentedChoice(
            label: t("apple_surface_label"),
            options: [(PreviewSurface.pip, t("apple_surface_pip")), (PreviewSurface.fullscreen, t("apple_surface_fullscreen"))],
            selection: Binding(get: { previewSurface }, set: { next in
                guard next != previewSurface else { return }
                // A drag or an open colour picker belongs to the surface it began on.
                model.endEditingTarget()
                withAnimation(SetupMotion.disclosure(opening: next == .pip, reduceMotion: reduceMotion)) {
                    previewSurface = next
                }
            })
        )
        .accessibilityIdentifier("surface_choice")
    }
    #endif

    private var previewStage: some View { preview(inSheet: false) }

    private func preview(inSheet: Bool, aidsLive: Bool? = nil) -> some View {
        DraftContent(draft: model.draft) {
            stage(inSheet: inSheet, aidsLive: aidsLive)
        }
    }

    private func stage(inSheet: Bool, aidsLive: Bool?) -> some View {
        let stage = SetupPreviewStage(
            inputs: previewInputs,
            caption: t("preview_caption"),
            meter: previewMeter,
            accessibilityLabel: t("preview_caption"),
            // The aids move only while the screen runs at its full rate (focused).
            aidsLive: aidsLive ?? (!editingSetup && setupLiveFps == Int64(model.pipFrameRate.rawValue)),
            resizing: resizingOverlay,
            inSheet: inSheet
        )
        return Group {
            if inSheet {
                stage
            } else {
                stage.modifier(PreviewPlace()).modifier(PreviewLayer())
            }
        }
    }

    #if os(iOS)
    private var pipSizeSummary: String {
        let size = model.pipCard.size
        return "\(Int(size.width)) × \(Int(size.height))"
    }
    #endif

    // MARK: Advanced

    private var advancedEditor: some View {
        VStack(alignment: .leading, spacing: 14) {
            EditorBlock {
                SetupSwitch(isOn: Binding(
                    get: { model.advancedModeEnabled },
                    set: { on in
                        withAnimation(SetupMotion.disclosure(opening: on, reduceMotion: reduceMotion)) {
                            model.setAdvancedMode(on)
                        }
                    }
                )) {
                    RowText(label: t("advanced_mode"), hint: t("advanced_mode_hint_six"))
                }
                .accessibilityIdentifier("advanced_mode_switch")
            }
            if model.advancedModeEnabled {
                OffsetsEditor(model: model)
                    .transition(reduceMotion ? .identity : .asymmetric(
                        insertion: .opacity.combined(with: .offset(y: -4)), removal: .opacity
                    ))
            }
        }
    }

    // MARK: Setup editors

    private var editingSetup: Bool { editor != nil }

    private func summary(_ item: SetupEditor, _ value: String, display: Text? = nil) -> some View {
        SetupSummaryRow(editor: item, value: value, display: display) {
            editor = item
        }
        .accessibilityFocused($returnRow, equals: item)
    }

    /// A row whose editor has a slider: its value follows the drag, not only the save.
    private func draftSummary(_ item: SetupEditor, _ value: @autoclosure @escaping () -> String) -> some View {
        DraftContent(draft: model.draft) { summary(item, value()) }
    }

    private var toolsCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            summary(
                .rhythm, RhythmCard.spokenWindowSummary(model.rhythm, t: t),
                display: RhythmCard.windowSummary(model.rhythm, t: t)
            ).id("rhythm")
            if inlinePanels.contains(.rhythm) {
                RhythmCard(model: model, openAid: rhythmAid).padding(.vertical, 12)
            }
            RowDivider()
            summary(.advanced, offsetSummary).id("advanced")
            if !scrolls && model.advancedModeEnabled { advancedEditor.padding(.vertical, 12) }
            RowDivider()
            summary(.region, regionName(model.syncRegion)).id("region")
            RowDivider()
            draftSummary(.calibration, calibrationValueText).id("calibration")
            if inlinePanels.contains(.calibration) { calibrationEditor.padding(.vertical, 12) }
            RowDivider()
            WizardSectionSlot(model: model).padding(.top, 12)
        }
        .setupCard()
    }

    private var offsetSummary: String {
        guard model.advancedModeEnabled else { return t("rhythm_off") }
        if model.offsetsInvalid { return t("offset_invalid") }
        return "\(model.effectiveOffsets.count) / \(SessionTimeline.maxOffsets)"
    }

    /// Done waits for an offset that is not a number: its row takes the cursor.
    private func closeEditor() {
        guard editor != .advanced || model.validateOffsets() else { return }
        editor = nil
    }

    private func editorSheet(_ selection: SetupEditor) -> some View {
        SetupEditorSheet(editor: selection, fps: Int64(model.pipFrameRate.rawValue), close: closeEditor) { aidsLive in
            preview(inSheet: true, aidsLive: aidsLive)
        } controls: {
            switch selection {
            case .look:
                VStack(alignment: .leading, spacing: SetupSize.cardGap) {
                    #if os(iOS)
                    surfaceChoice
                    #endif
                    lookEditor
                }
            case .size: sizeEditor
            case .rhythm: RhythmCard(model: model, openAid: rhythmAid)
            case .advanced: advancedEditor
            case .region: regionEditor
            case .calibration: calibrationEditor
            }
        }
    }

    /// Every region in view, one tap each; the check moves and the sheet stays,
    /// so a second thought costs one more tap.
    private var regionEditor: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 0) {
                ForEach(SyncRegion.allCases, id: \.self) { region in
                    if region != SyncRegion.allCases.first { RowDivider().padding(.leading, 16) }
                    RegionRow(name: regionName(region), selected: region == model.syncRegion) {
                        if region != model.syncRegion { model.setSyncRegion(region) }
                    }
                }
            }
            .background(SetupCardBackground())
            HintText(t("region_hint")).padding(.horizontal, 16)
        }
    }

    private func regionName(_ region: SyncRegion) -> String {
        if region == .detect, let detected = SyncRegion.detectedRegion(forTzId: model.timeZoneId) {
            return String(format: t("region_auto_detected"), locale: posixLocale, t(detected.localizationKey))
        }
        return t(region.localizationKey)
    }

    // MARK: Floating actions

    private func dock(size: CGSize) -> some View {
        SetupDock(size: size) {
            #if os(iOS)
            toggleBattlePiP()
            #else
            toggleMacOverlay()
            #endif
        } secondary: {
            guard let battleTime = commitForLaunch() else { return }
            #if os(iOS)
            presentedBattleTime = battleTime
            showingFullscreen = true
            #else
            OrdersTrackerController.shared.show(battleTime: battleTime, timeZoneId: model.timeZoneId)
            #endif
        }
        #if os(macOS)
        .background {
            if !editingSetup {
                MacSetupShortcuts(live: macOverlay.isShowing, start: startMacOverlay) {
                    MacOverlayController.shared.hide()
                }
                .frame(width: 0, height: 0)
            }
        }
        #endif
    }

    #if os(iOS)
    /// 1-tap floating PiP start/stop directly from the setup dock. Stopping
    /// an active card always succeeds even with an incomplete offset draft.
    private func toggleBattlePiP() {
        if pipController.isActive {
            pipController.stopPictureInPicture()
        } else {
            guard pipController.isSupported, let battleTime = commitForLaunch() else { return }
            startBattlePiP(battleTime: battleTime)
        }
    }

    private func startBattlePiP(battleTime: String) {
        guard pipController.isSupported else { return }
        if !pipController.practiceTakeoverActive {
            pipController.follow(model, battleTime: battleTime)
        }
        pipController.startPictureInPicture()
    }
    #endif

    /// The committed battle time, or nil with the reason in view: an offset
    /// that is not a number opens its editor at that row.
    private func commitForLaunch() -> String? {
        if let time = model.commitForLaunch() { return time }
        if model.firstInvalidOffset != nil, model.wizard == nil { editor = .advanced }
        return nil
    }

    #if os(macOS)
    private func toggleMacOverlay() {
        if macOverlay.isShowing {
            macOverlay.hide()
        } else {
            startMacOverlay()
        }
    }

    private func startMacOverlay() {
        guard let battleTime = commitForLaunch() else { return }
        showMacOverlay(battleTime)
    }

    /// Later edits reach a shown overlay through ``SetupWindowCoordinator``,
    /// with this window open or closed.
    private func showMacOverlay(_ battleTime: String) {
        MacOverlayController.shared.show(
            battleTime: battleTime,
            timeZoneId: model.timeZoneId,
            offsetsMs: model.effectiveOffsets,
            showMs: model.showMs,
            frameRate: model.pipFrameRate,
            scalePercent: model.overlayScalePercent,
            look: model.overlayLook,
            offsetLayout: model.pipOffsetLayout,
            offsetTags: model.offsetTags,
            rhythm: model.rhythm
        )
    }
    #endif

    private var footerHintKey: String {
        #if os(macOS)
        return "mac_footer_hint"
        #else
        return "footer_hint"
        #endif
    }

    private var frameRateLabelKey: String {
        #if os(macOS)
        return "overlay_frame_rate"
        #else
        return "pip_frame_rate"
        #endif
    }

    // MARK: Calibration

    private var calibrationEditor: some View {
        DraftContent(draft: model.draft) { calibrationControls }
    }

    private var calibrationControls: some View {
        let generation = model.draft.generation
        let limit = SessionTimeline.calibrationMsLimit
        let step = SessionTimeline.calibrationStepMs
        let ms = model.effectiveCalibration
        return VStack(alignment: .leading, spacing: 14) {
            EditorBlock {
                HStack(spacing: 12) {
                    Text(calibrationValueText)
                        .uiNumber(26)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .foregroundStyle(palette.ink)
                        .accessibilityHidden(true)
                    Spacer(minLength: 0)
                    StepPill(
                        label: t("calibration_label"), value: calibrationValueText,
                        canDecrease: ms > -limit, canIncrease: ms < limit, identifier: "calibration"
                    ) { delta in
                        model.endEditingTarget(discard: true)
                        model.setCalibration(model.calibrationMs + Int64(delta) * step)
                    }
                }
                SetupSlider(
                    label: t("calibration_label"),
                    showsHeader: false,
                    value: Double(ms),
                    range: Double(-limit)...Double(limit),
                    step: Double(step),
                    display: calibrationValueText,
                    // Every step moves the clock at once; the end is saved.
                    onChange: { model.preview(.calibration(Int64($0.rounded())), generation: generation) },
                    onCommit: { model.settleDraft(generation: generation) },
                    current: { Double(model.effectiveCalibration) }
                )
                .accessibilityIdentifier("calibration_slider")
            }
            VStack(alignment: .leading, spacing: 6) {
                HintText(t("calibration_hint"))
                HintText(t("calibration_sync_hint"))
            }
            LinkButton(title: t("calibration_reset"), systemImage: "arrow.counterclockwise") {
                model.endEditingTarget(discard: true)
                model.setCalibration(0)
            }
            .disabled(ms == 0)
            .accessibilityIdentifier("calibration_reset")
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private var calibrationValueText: String {
        let ms = model.effectiveCalibration
        return "\(ms > 0 ? "+" : "")\(ms) \(t("calibration_unit"))"
    }

    // MARK: Footer

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            HintText(t(footerHintKey))
        }
        .padding(.horizontal, 4)
    }
}

// MARK: - The setup wizard's pages

extension ContentView {
    /// Her figure moves while the setup screen is on screen (not
    /// paused by the floating timer or another focused window).
    private var wizardFocused: Bool {
        #if os(iOS)
        return scenePhase != .background && !showingFullscreen
        #else
        return windowVisible && scenePhase != .background
        #endif
    }

    /// A timer surface is the timer: she is absent from the wizard and its done page offers no start.
    private var wizardOverlayActive: Bool {
        #if os(iOS)
        return showingFullscreen || pipActive
        #else
        return macOverlay.isShowing
        #endif
    }

    private func phrased(_ text: String) -> String { Phrases.phrased(text, tag: localization.locale.rawValue) }

    private func wizardHint(_ text: String) -> some View {
        HintText(phrased(text)).padding(.horizontal, 4)
    }

    /// One wizard page from the setup screen's own cards (every control writes through the model's setters).
    @ViewBuilder
    private func wizardPage(_ step: WizardStep, wide: Bool) -> some View {
        switch step {
        case .welcome:
            wizardWelcome
        case .whatsnew:
            ForEach(WizardModel.whatsNewItems(.current), id: \.self) { item in
                VStack(alignment: .leading, spacing: 4) {
                    CardTitle(text: phrased(t(item.titleKey)))
                    HintText(phrased(t(item.bodyKey(.current))))
                    if item == .fps {
                        frameRateRow(hint: phrased(t("wizard_fps_hint"))).padding(.top, 8)
                    }
                }
                .setupCard()
            }
        case .battle:
            battleCard
            wizardHint("\(t("current_timezone")): \(model.timezoneLabel)")
        case .sync:
            VStack(alignment: .leading, spacing: 10) {
                LiveSyncChip()
                LiveStatusLine()
                WizardSyncWait(text: phrased(t("wizard_sync_wait")))
            }
            .setupCard()
            tiles.setupCard()
            wizardHint(t("wizard_sync_zone_hint"))
        case .surface:
            displayCard(wizard: true, fpsHint: phrased(t("wizard_fps_hint"))).modifier(PreviewLayer())
        case .look:
            VStack(alignment: .leading, spacing: 14) {
                #if os(iOS)
                surfaceChoice
                #endif
                previewStage
                lookEditor
            }
            .setupCard()
            .modifier(PreviewLayer())
        case .offsets:
            VStack(alignment: .leading, spacing: 14) {
                previewStage
                advancedEditor
            }
            .setupCard()
            .modifier(PreviewLayer())
        case .rhythm:
            previewStage.setupCard().modifier(PreviewLayer())
            RhythmCard(model: model, guide: true)
            wizardHint(t("wizard_rhythm_more"))
        case .done:
            wizardSummaryCard
            if !wizardOverlayActive { wizardStart }
        }
    }

    private var wizardWelcome: some View {
        VStack(alignment: .leading, spacing: 10) {
            RowText(label: t("language_menu_title"))
            // The four endonyms as a 2 x 2 choice grid, each in its own face.
            EqualTiles(columns: 2, spacing: 10) {
                ForEach(AppLocale.allCases) { locale in
                    WizardLocaleButton(locale: locale, on: locale == localization.locale) { localization.setLocale(locale) }
                }
            }
            RowText(label: t("theme_tooltip")).padding(.top, 6)
            themeSwitch(compact: false)
        }
        .setupCard()
    }

    private var wizardSummary: [(String, String)] {
        var rows = [(t("battle_start"), model.composedBattleTime ?? "-")]
        #if os(macOS)
        rows.append((t("overlay_size_label"), "\(model.overlayScalePercent)%"))
        #else
        rows.append((t("pip_size_title"), pipSizeSummary))
        #endif
        rows.append((t(frameRateLabelKey), model.pipFrameRate.label))
        rows.append((t("look_label"), lookSummary))
        rows.append((t("rhythm_title"), RhythmCard.summary(model.rhythm, t: t)))
        return rows
    }

    private var wizardSummaryCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(wizardSummary.enumerated()), id: \.offset) { i, row in
                if i > 0 { RowDivider() }
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(row.0)
                        .uiText(SetupType.label, bold: true, relativeTo: .subheadline)
                        .foregroundStyle(palette.ink3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(row.1)
                        .uiText(SetupType.row, bold: true, relativeTo: .subheadline)
                        .foregroundStyle(palette.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 8)
                .accessibilityElement(children: .combine)
            }
        }
        .setupCard()
    }

    /// The done page's main action: the wizard closes, then the timer starts the screen's own way.
    @ViewBuilder
    private var wizardStart: some View {
        #if os(iOS)
        let supported = frozen != nil || pipController.isSupported
        if !supported { wizardHint(t("pip_unsupported")) }
        PrimaryPillButton(title: t("start_pip"), systemImage: "pip.enter") {
            guard pipController.isSupported, let battleTime = commitForLaunch() else { return }
            model.closeWizard()
            startBattlePiP(battleTime: battleTime)
        }
        .disabled(!supported)
        .accessibilityIdentifier("wizard_start")
        SecondaryPillButton(labels: [t("open_fullscreen")], systemImage: "arrow.up.left.and.arrow.down.right") {
            guard let battleTime = commitForLaunch() else { return }
            model.closeWizard()
            presentedBattleTime = battleTime
            showingFullscreen = true
        }
        #else
        PrimaryPillButton(title: t("start_overlay"), systemImage: "play.fill") {
            guard let battleTime = commitForLaunch() else { return }
            model.closeWizard()
            showMacOverlay(battleTime)
        }
        .accessibilityIdentifier("wizard_start")
        #endif
    }
}

/// One region: the whole row is the target, the check says which is on.
private struct RegionRow: View {
    let name: String
    let selected: Bool
    let action: () -> Void
    @Environment(\.setupPalette) private var palette

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Text(name)
                    .uiText(SetupType.body, bold: selected)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "checkmark")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(palette.accent)
                    .opacity(selected ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(minHeight: SetupSize.row)
            .fixedSize(horizontal: false, vertical: true)
            .contentShape(Rectangle())
        }
        .setupButton(.row, in: RoundedRectangle(cornerRadius: SetupRadius.row, style: .continuous), highlight: SetupHighlight(x: 4, y: 2))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// "Waiting for a steady reading" while the sync is not locked yet.
private struct WizardSyncWait: View {
    let text: String
    @ObservedObject private var remote = SharedRemoteClock.shared
    @Environment(\.setupFrozen) private var frozen

    var body: some View {
        if (frozen?.status ?? remote.status).state != .green {
            HintText(text)
        }
    }
}

/// One language of the wizard's welcome grid, its name in its own face.
struct WizardLocaleButton: View {
    let locale: AppLocale
    let on: Bool
    let action: () -> Void
    private static let shape = RoundedRectangle(cornerRadius: SetupRadius.tile, style: .continuous)

    var body: some View {
        Button(action: action) {
            Text(locale.displayName)
                .font(UIFaces.singleFace(UIFaces.endonymFace(locale), bold: true, size: 15))
                .frame(maxWidth: .infinity, minHeight: SetupSize.main, maxHeight: .infinity)
                .overlay(alignment: .topTrailing) { TileCheck(on: on) }
                .contentShape(Self.shape)
        }
        .setupButton(.tile(on: on), in: Self.shape)
        .accessibilityAddTraits(on ? [.isSelected] : [])
        .accessibilityIdentifier("wizard_locale_\(locale.rawValue)")
    }
}

// MARK: - Background

/// The screen's ground, with sky light at the top left and blush at the bottom
/// right. Static: no animation, nothing per frame.
private struct SetupBackground: View {
    @Environment(\.setupPalette) private var palette
    @Environment(\.setupFrozen) private var frozen

    var body: some View {
        if frozen != nil {
            // Snapshot renders: the solid ground (smooth gradients only
            // bloat the baselines).
            palette.bg.ignoresSafeArea().accessibilityHidden(true)
        } else {
            glow
        }
    }

    private var glow: some View {
        GeometryReader { geo in
            let r = max(geo.size.width, geo.size.height)
            ZStack {
                palette.bg
                RadialGradient(colors: [palette.bgSky, palette.bgSky.opacity(0)], center: .init(x: 0.05, y: 0.0), startRadius: 0, endRadius: r * 0.6)
                RadialGradient(colors: [palette.bgBlush, palette.bgBlush.opacity(0)], center: .init(x: 1.0, y: 0.85), startRadius: 0, endRadius: r * 0.55)
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

#if os(iOS)
/// The column's meeting with the status bar. The ground runs unbroken to the
/// top of the screen; iOS 26 softens what scrolls under the clock, and older
/// systems stop it there. Under a pinned preview it always stops: the stage is
/// the edge, and a blur over it would hide the digits being set.
///
/// The top safe-area band is covered by a non-interactive overlay copy of
/// ``SetupBackground`` rather than a dynamic `.clipShape` on `ScrollView`:
/// toggling a shape that changes safe-area overlap directly on a `ScrollView`
/// during tracking on iOS 26+ makes `UIScrollView` accumulate `safeAreaInsets.top`
/// onto `adjustedContentInset.top` on every unpin crossing.
struct SetupScrollEdge: ViewModifier {
    @ObservedObject var state: PreviewPinState
    let held: Bool
    let topInset: CGFloat
    @Environment(\.setupFrozen) private var frozen

    private var pinned: Bool { !held && state.position.reserve > 0 }

    private var soft: Bool {
        if #available(iOS 26, *) { return !pinned && frozen == nil && topInset > 0 }
        return false
    }

    func body(content: Content) -> some View {
        Group {
            if #available(iOS 26, *) {
                content
                    .scrollEdgeEffectStyle(.soft, for: .top)
                    .scrollEdgeEffectHidden(!soft, for: .top)
                    .scrollEdgeEffectHidden(true, for: .bottom)
            } else {
                content
            }
        }
        .overlay(alignment: .top) {
            if topInset > 0 {
                GeometryReader { screen in
                    SetupBackground()
                        .frame(width: screen.size.width, height: screen.size.height)
                        .clipShape(TopBand(height: topInset))
                }
                .ignoresSafeArea()
                .opacity(soft ? 0 : 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }

    /// Clips the overlay copy of ``SetupBackground`` to the top safe-area strip
    /// without altering the `ScrollView`'s own clip or safe-area insets.
    private struct TopBand: Shape {
        let height: CGFloat
        func path(in rect: CGRect) -> Path {
            Path(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: height))
        }
    }
}

/// Hosts `PiPTimerController.battle.sampleBufferDisplayLayer` behind the
/// opaque setup background at a real non-zero aspect-correct frame so 1-tap
/// Start can float real system Picture in Picture directly without a modal
/// sheet. Stays completely idle (no render loop, no audio session, no cue
/// timer) until the user taps Start.
struct PiPBackdropHost: View {
    @ObservedObject var model: TimerAppModel
    @ObservedObject var pipController: PiPTimerController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let hostSize = Self.hostFrameSize(
            renderSize: pipController.inputs?.size ?? model.pipCard.size,
            showMs: pipController.inputs?.showMs ?? model.showMs,
            offsetCount: (pipController.inputs?.offsetsMs ?? model.effectiveOffsets).count,
            offsetScale: pipController.inputs?.offsetScale ?? model.pipCard.offsetScale,
            offsetLayout: pipController.inputs?.offsetLayout ?? model.pipCard.layout,
            fontId: (pipController.inputs?.look ?? LiveLook.resolve(model.pipLook, surface: .pip, host: Customization.pipHostLook)).font,
            rhythm: pipController.inputs?.rhythm ?? model.rhythm,
            reducedMotion: reduceMotion
        )
        SampleBufferLayerView(layer: pipController.sampleBufferDisplayLayer)
            .frame(width: hostSize.width, height: hostSize.height)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// The inputs ``hostFrameSize`` measures from: the host re-renders on every
    /// setup edit (it observes the model), but only these change its size.
    private struct SizeKey: Equatable {
        let renderSize: CGSize
        let showMs: Bool
        let offsetCount: Int
        let offsetScale: CGFloat
        let offsetLayout: PiPOffsetLayout
        let fontId: String
        let rhythm: [Int32]
        let reducedMotion: Bool
    }

    private static var lastSize: (key: SizeKey, size: CGSize)?

    static func hostFrameSize(
        renderSize: CGSize,
        showMs: Bool,
        offsetCount: Int,
        offsetScale: CGFloat,
        offsetLayout: PiPOffsetLayout,
        fontId: String,
        rhythm: [Int32],
        reducedMotion: Bool
    ) -> CGSize {
        let key = SizeKey(
            renderSize: renderSize, showMs: showMs, offsetCount: offsetCount, offsetScale: offsetScale,
            offsetLayout: offsetLayout, fontId: fontId, rhythm: rhythm, reducedMotion: reducedMotion
        )
        if let last = lastSize, last.key == key { return last.size }
        let size = measuredHostFrameSize(key)
        lastSize = (key, size)
        return size
    }

    private static func measuredHostFrameSize(_ key: SizeKey) -> CGSize {
        let renderSize = key.renderSize, showMs = key.showMs, offsetCount = key.offsetCount
        let offsetScale = key.offsetScale, offsetLayout = key.offsetLayout, fontId = key.fontId
        let rhythm = key.rhythm, reducedMotion = key.reducedMotion
        let sanitized = PiPTimerController.sanitizePipSize(renderSize)
        let activeRhythm = CueSurfaceInput.on(rhythm) ? rhythm : nil
        let layoutAids = activeRhythm.map { CueRoom.layoutAids($0, reduced: reducedMotion) } ?? 0
        let fit = PiPTimerController.cardFit(
            renderSize: sanitized,
            colons: showMs ? 2 : 1,
            offsetCount: min(offsetCount, OffsetReadoutTexts.capacity),
            offsetScale: offsetScale,
            offsetLayout: offsetLayout,
            fontId: fontId,
            config: activeRhythm,
            layoutAids: layoutAids
        )
        let w = max(1, fit.size.width)
        let h = max(1, fit.size.height)
        let scale = min(1, 320 / w, 220 / h)
        return CGSize(
            width: max(16, (w * scale).rounded()),
            height: max(16, (h * scale).rounded())
        )
    }
}
#endif

// MARK: - Header picker

/// The language button opens a choice popover.
private struct HeaderPicker<Value: Hashable>: View {
    let systemImage: String
    let label: String
    let options: [(value: Value, title: String)]
    @Binding var selection: Value
    var optionFont: ((Value) -> Font?)?
    let identifier: String
    @Binding var choice: ChoiceOpenState
    @Environment(\.setupPalette) private var palette

    var body: some View {
        Button { choice.press() } label: {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .semibold))
                .headerCircle()
        }
        .setupButton(.glass, in: Circle())
        .accessibilityLabel(label)
        .accessibilityValue(options.first { $0.value == selection }?.title ?? "")
        .accessibilityIdentifier(identifier)
        .choicePopover(isPresented: ChoiceOpenState.binding($choice)) {
            ChoiceGrid(
                label: label, options: options, selection: $selection,
                optionFont: optionFont, palette: palette, dismiss: { choice.dismissed() }
            )
        }
    }
}

// MARK: - Live (sync-observing) leaves
//
// Each owns its observer so an update invalidates only the leaf. Status
// leaves observe ``SharedRemoteClock`` (changes once per sync round); the
// clock tile observes ``SharedRemoteClock.live`` (per frame, setup rate).

/// The sync chip: state + uncertainty in the state's colours.
private struct LiveSyncChip: View {
    @ObservedObject private var remote = SharedRemoteClock.shared
    @EnvironmentObject private var localization: LocalizationManager
    @Environment(\.setupFrozen) private var frozen
    @Environment(\.setupPalette) private var palette

    var body: some View {
        let status = frozen?.status ?? remote.status
        let (fg, bg) = colors(status.state)
        let text = label(status)
        // One line while it fits; at the largest text sizes on a narrow phone
        // it wraps instead, so it never widens the column past the screen.
        ViewThatFits(in: .horizontal) {
            chip(text, fg, bg, shape: Capsule())
                .lineLimit(1)
                .fixedSize()
            chip(text, fg, bg, shape: RoundedRectangle(cornerRadius: 15, style: .continuous))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func chip<S: InsettableShape>(_ text: String, _ fg: Color, _ bg: Color, shape: S) -> some View {
        Text(text)
            .uiText(SetupType.chip, bold: true, relativeTo: .caption)
            .foregroundStyle(fg)
            .padding(.horizontal, 12)
            .frame(minHeight: SetupSize.chip)
            .background(shape.fill(bg))
            .accessibilityIdentifier("sync_chip")
    }

    private func label(_ status: SyncStatus) -> String {
        switch status.state {
        case .unsynced: return localization.t("chip_searching")
        case .holdover: return localization.t("chip_holdover")
        case .green: return String(format: localization.t("chip_locked"), locale: posixLocale, status.uncertaintyMs)
        case .yellow: return String(format: localization.t("chip_syncing"), locale: posixLocale, status.uncertaintyMs)
        case .red: return String(format: localization.t("chip_degraded"), locale: posixLocale, status.uncertaintyMs)
        }
    }

    private func colors(_ state: SyncState) -> (Color, Color) {
        switch state {
        case .green: return (palette.ok, palette.okBg)
        case .yellow: return (palette.warn, palette.warnBg)
        case .unsynced, .holdover: return (palette.idle, palette.idleBg)
        case .red: return (palette.soft, palette.softBg)
        }
    }
}

/// The cached ``DateFormatter`` of the clock tile, keyed on the zone (a
/// reference holder: mutating ``@State`` from the body is not allowed; never
/// `lazy`, which would keep the first zone forever).
@MainActor
private final class ClockFormatterCache: ObservableObject {
    private var cachedTzId: String?
    private var cachedFormatter: DateFormatter?
    private var cachedSecond: Int64 = .min
    private var cachedPrefix = ""

    func secondPrefix(for nowUtcMs: Int64, timeZoneId: String) -> String {
        let second = nowUtcMs >= 0 ? nowUtcMs / 1000 : (nowUtcMs - 999) / 1000
        if cachedTzId == timeZoneId, cachedSecond == second, !cachedPrefix.isEmpty {
            return cachedPrefix
        }
        let formatter: DateFormatter
        if let cached = cachedFormatter, cachedTzId == timeZoneId {
            formatter = cached
        } else {
            let f = DateFormatter()
            f.locale = posixLocale
            f.timeZone = TimeZone(identifier: timeZoneId) ?? .current
            f.dateFormat = "yyyy-MM-dd HH:mm:ss"
            cachedFormatter = f
            cachedTzId = timeZoneId
            formatter = f
        }
        cachedSecond = second
        cachedPrefix = formatter.string(from: Date(timeIntervalSince1970: TimeInterval(second)))
        return cachedPrefix
    }
}

private struct InfoTile: View {
    let title: String
    let value: String
    @Environment(\.setupPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .uiText(SetupType.label, bold: true, relativeTo: .subheadline)
                .foregroundStyle(palette.ink3)
                .fixedSize(horizontal: false, vertical: true)
            Text(value)
                .uiText(SetupType.body, bold: true, relativeTo: .body)
                .foregroundStyle(palette.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// The reading is drawn over room its digits reserve once: a tick that changed
/// a measured text would have the whole scrolling page measured again.
struct LiveSyncedClockTile: View {
    @Environment(\.setupPalette) private var palette
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.setupFrozen) private var frozen
    @Environment(\.uiLocale) private var locale
    let title: String
    let timeZoneId: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .uiText(SetupType.label, bold: true, relativeTo: .subheadline)
                .foregroundStyle(palette.ink3)
                .fixedSize(horizontal: false, vertical: true)
            // Date and time wrap onto two lines at the accessibility sizes
            // rather than truncating.
            reading(Text(verbatim: "0000-00-00 00:00:00.00"))
                .hidden()
                .overlay(alignment: .topLeading) {
                    #if os(macOS)
                    if frozen == nil {
                        MacLiveSyncedClockView(
                            timeZoneId: timeZoneId,
                            locale: locale,
                            color: NSColor(palette.ink),
                            maxLines: dynamicType.isAccessibilitySize ? 2 : 1
                        )
                    } else {
                        reading(SyncedClockText(timeZoneId: timeZoneId))
                    }
                    #else
                    reading(SyncedClockText(timeZoneId: timeZoneId))
                    #endif
                }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func reading<V: View>(_ text: V) -> some View {
        text
            .uiNumber(21)
            .foregroundStyle(palette.ink)
            .lineLimit(dynamicType.isAccessibilitySize ? 2 : 1)
            .minimumScaleFactor(0.6)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

#if os(macOS)
/// Direct AppKit label subscribed to ``SharedRemoteClock/live`` so 10 Hz
/// setup-clock ticks update only this `NSTextField` without invalidating
/// the setup window's SwiftUI view graph during scrolling.
private struct MacLiveSyncedClockView: NSViewRepresentable {
    let timeZoneId: String
    let locale: AppLocale
    let color: NSColor
    let maxLines: Int

    final class ClockField: NSTextField {
        private static let referenceSample = "0000-00-00 00:00:00.00"
        private static let baseFontSize: CGFloat = 21
        private static let minScaleFactor: CGFloat = 0.6
        private let cache = ClockFormatterCache()
        private var sink: AnyCancellable?
        var timeZoneId: String = TimeZone.current.identifier
        private var locale: AppLocale = .english
        private var fittedWidth: CGFloat = -1
        private var fittedLocale: AppLocale?
        private var fittedMaxLines: Int = -1

        override var intrinsicContentSize: NSSize {
            NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
        }
        override func invalidateIntrinsicContentSize() {}

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            fitFontIfNeeded()
        }

        func applyFormat(timeZoneId: String, locale: AppLocale, color: NSColor, maxLines: Int) {
            self.timeZoneId = timeZoneId
            self.locale = locale
            self.textColor = color
            self.maximumNumberOfLines = maxLines
            fitFontIfNeeded()
            render(SharedRemoteClock.shared.live.nowUtcMs)
        }

        private func fontFor(size: CGFloat) -> NSFont {
            UIFaces.numberCTFont(locale: locale, size: size).map { $0 as NSFont }
                ?? FontLoader.appKitTimerFont(id: "inter", size: size)
        }

        /// Fits the font to the available width using the reference string and
        /// the same 0.6 minimum scale factor as SwiftUI's placeholder. Runs only
        /// on resize or format change, never on 10 Hz ticks.
        func fitFontIfNeeded() {
            let width = bounds.width
            let lines = maximumNumberOfLines
            guard abs(width - fittedWidth) > 0.5 || fittedLocale != locale || fittedMaxLines != lines else { return }
            fittedWidth = width
            fittedLocale = locale
            fittedMaxLines = lines
            let base = fontFor(size: Self.baseFontSize)
            guard lines == 1, width > 0 else {
                font = base
                return
            }
            // Account for NSTextFieldCell's 2 pt horizontal padding on each side.
            let avail = max(1, width - 4)
            let fullWidth = (Self.referenceSample as NSString).size(withAttributes: [.font: base]).width
            guard fullWidth > avail else {
                font = base
                return
            }
            var scale = max(Self.minScaleFactor, avail / fullWidth)
            var candidate = fontFor(size: Self.baseFontSize * scale)
            let candWidth = (Self.referenceSample as NSString).size(withAttributes: [.font: candidate]).width
            if candWidth > avail, scale > Self.minScaleFactor {
                scale = max(Self.minScaleFactor, scale * (avail / candWidth) * 0.99)
                candidate = fontFor(size: Self.baseFontSize * scale)
            }
            font = candidate
        }

        func bind() {
            guard sink == nil else { return }
            render(SharedRemoteClock.shared.live.nowUtcMs)
            sink = SharedRemoteClock.shared.live.$nowUtcMs.sink { [weak self] nowUtcMs in
                self?.render(nowUtcMs)
            }
        }

        func render(_ nowUtcMs: Int64) {
            let prefix = cache.secondPrefix(for: nowUtcMs, timeZoneId: timeZoneId)
            let subMs = ((nowUtcMs % 1000) + 1000) % 1000
            let cs = subMs / 10
            let next = String(format: "%@.%02lld", locale: posixLocale, prefix, cs)
            if stringValue != next { stringValue = next }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { bind() } else { sink = nil }
        }

        func stop() { sink = nil }
    }

    func makeNSView(context: Context) -> ClockField {
        let f = ClockField(labelWithString: "")
        f.isEditable = false
        f.isSelectable = false
        f.isBezeled = false
        f.drawsBackground = false
        f.lineBreakMode = .byTruncatingTail
        f.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        configure(f)
        return f
    }

    func updateNSView(_ f: ClockField, context: Context) {
        configure(f)
    }

    static func dismantleNSView(_ f: ClockField, coordinator: ()) {
        f.stop()
    }

    private func configure(_ f: ClockField) {
        f.applyFormat(timeZoneId: timeZoneId, locale: locale, color: color, maxLines: maxLines)
    }
}
#endif

private struct SyncedClockText: View {
    @ObservedObject private var live = SharedRemoteClock.shared.live
    @StateObject private var formatterCache = ClockFormatterCache()
    @Environment(\.setupFrozen) private var frozen
    let timeZoneId: String

    var body: some View { Text(formattedClock) }

    private var formattedClock: String {
        let nowUtcMs = frozen?.nowUtcMs ?? live.nowUtcMs
        let prefix = formatterCache.secondPrefix(for: nowUtcMs, timeZoneId: timeZoneId)
        let subMs = ((nowUtcMs % 1000) + 1000) % 1000
        let centiseconds = subMs / 10
        return String(format: "%@.%02lld", locale: posixLocale, prefix, centiseconds)
    }
}

/// The sync card's status sentence (the setup-body wording rule:
/// locked at <= 10 ms, syncing at <= 25 ms).
private struct LiveStatusLine: View {
    @ObservedObject private var remote = SharedRemoteClock.shared
    @EnvironmentObject private var localization: LocalizationManager
    @Environment(\.setupFrozen) private var frozen
    @Environment(\.setupPalette) private var palette
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Text(message)
            .uiText(SetupType.hint, relativeTo: .footnote)
            .foregroundStyle(palette.hint(contrast == .increased))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("status_line")
    }

    private var message: String {
        let status = frozen?.status ?? remote.status
        if status.state == .unsynced { return localization.t("status_searching_body") }
        if status.state == .holdover { return localization.t("status_holdover_body") }
        if status.uncertaintyMs <= 10.0 {
            return String(format: localization.t("status_locked_body"), locale: posixLocale, status.uncertaintyMs)
        }
        if status.uncertaintyMs <= 25.0 {
            return String(format: localization.t("status_syncing_body"), locale: posixLocale, status.uncertaintyMs)
        }
        return String(format: localization.t("status_degraded_body"), locale: posixLocale, status.uncertaintyMs)
    }
}

/// Re-sync: one fixed-width button whose label swaps while a round runs
/// (both labels share one cell, so nothing moves).
private struct ResyncButton: View {
    @ObservedObject private var remote = SharedRemoteClock.shared
    @EnvironmentObject private var localization: LocalizationManager
    @Environment(\.setupFrozen) private var frozen

    var body: some View {
        let busy = frozen?.isResyncing ?? remote.isResyncing
        Button {
            remote.requestImmediateResync()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 14, weight: .semibold))
                    .accessibilityHidden(true)
                ZStack {
                    Text(localization.t("resync")).opacity(busy ? 0 : 1)
                    Text(localization.t("resync_running")).opacity(busy ? 1 : 0)
                }
                .uiText(SetupType.control, bold: true, relativeTo: .footnote)
                .unanimated()
            }
            .padding(.horizontal, 16)
            .frame(minHeight: SetupSize.control)
            .fixedSize(horizontal: false, vertical: true)
            .contentShape(Capsule())
        }
        .setupButton(.quiet, in: Capsule())
        .accessibilityLabel(localization.t(busy ? "resync_running" : "resync"))
        // Spam guard, UI half (the request serializes itself too).
        .disabled(busy)
        .accessibilityIdentifier("resync_button")
    }
}

#if os(macOS)
/// Lock and reset of the floating timer's place.
private struct MacOverlayPlaceRow: View {
    @ObservedObject private var lock = MacOverlayLock.shared
    @EnvironmentObject private var localization: LocalizationManager
    @ObservedObject private var placed = MacOverlayPlaced.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SetupSwitch(isOn: $lock.on) {
                RowText(label: localization.t("position_lock_label"),
                        hint: Phrases.phrased(localization.t("position_lock_hint"), tag: localization.locale.rawValue))
            }
            .accessibilityIdentifier("position_lock_switch")
            LinkButton(standalone: false, title: localization.t("position_reset"), systemImage: "arrow.counterclockwise") { MacOverlayPlace.reset() }
                .disabled(!placed.saved)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .accessibilityIdentifier("position_reset")
        }
    }
}

/// macOS overlay size (50-300 %): every step resizes a running overlay, the
/// end of the drag is saved.
private struct MacOverlaySizeRow: View {
    @ObservedObject var model: TimerAppModel
    /// Values, not reads of the model: a drag publishes through the draft only.
    let percent: Int
    let generation: Int
    @Binding var resizing: Bool
    @EnvironmentObject private var localization: LocalizationManager
    @Environment(\.setupPalette) private var palette
    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            EditorBlock(spacing: 6) {
                // Put title + monospaced percentage on its own header row and keep
                // the hint full-width underneath so 2-digit ("85%") <-> 3-digit
                // ("160%") value changes never shift or re-wrap the hint text.
                let headerLayout = dynamicType.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                    : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
                headerLayout {
                    RowText(label: localization.t("overlay_size_label"))
                    if !dynamicType.isAccessibilitySize { Spacer(minLength: 8) }
                    Text("\(percent)%")
                        .uiNumber(14)
                        .foregroundStyle(palette.ink)
                        .accessibilityHidden(true)
                }
                HintText(localization.t("overlay_size_hint"))
                SetupSlider(
                    label: localization.t("overlay_size_label"),
                    showsHeader: false,
                    value: Double(percent),
                    range: Double(TimerAppModel.overlayScaleMin)...Double(TimerAppModel.overlayScaleMax),
                    step: Double(TimerAppModel.overlayScaleStep),
                    display: "\(percent)%",
                    onChange: {
                        model.preview(.overlayScale(Int($0.rounded())), generation: generation)
                        MacOverlayController.shared.updateScale(model.effectiveOverlayScale)
                    },
                    onCommit: { model.settleDraft(generation: generation) },
                    current: { Double(model.effectiveOverlayScale) },
                    onEditingChanged: { resizing = $0 }
                )
                .accessibilityIdentifier("overlay_size_slider")
            }
            LinkButton(title: localization.t("overlay_size_reset"), systemImage: "arrow.counterclockwise") {
                model.endEditingTarget(discard: true)
                model.setOverlayScale(TimerAppModel.overlayScaleDefault)
                MacOverlayController.shared.updateScale(TimerAppModel.overlayScaleDefault)
            }
            .disabled(percent == TimerAppModel.overlayScaleDefault)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}
#endif

#if DEBUG
/// `-setupDemo`: a scripted pass for debug demonstrations (open and close
/// the timer look, flip the theme both ways, open calibration). Debug builds
/// only.
@MainActor
enum DebugSetupDemo {
    /// `-setupScroll <section id>` opens setup at a specific section.
    static func scroll(_ proxy: ScrollViewProxy) async {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-setupScroll"), i + 1 < args.count else { return }
        try? await Task.sleep(nanoseconds: 600_000_000)
        proxy.scrollTo(args[i + 1], anchor: .top)
    }

    /// All surfaces in a comparison receive the same instant. Deriving
    /// the minute independently let launches straddle a minute boundary.
    static func setBattleTime(
        _ model: TimerAppModel, lead: TimeInterval,
        arguments: [String] = ProcessInfo.processInfo.arguments
    ) {
        let startMs = arguments.firstIndex(of: "-measureStartMs").flatMap { i in
            i + 1 < arguments.count ? Int64(arguments[i + 1]) : nil
        }
        let date = startMs.map { Date(timeIntervalSince1970: Double($0) / 1000) } ?? Date().addingTimeInterval(lead)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: model.timeZoneId) ?? .current
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let h = parts.hour ?? 0
        let m = parts.minute ?? 0
        model.hour = String(format: "%02d", h % 12 == 0 ? 12 : h % 12)
        model.minute = String(format: "%02d", m)
        model.meridiem = h < 12 ? "AM" : "PM"
    }

    /// `-liveOpen <off|accent|all|all30>` sets the rhythm
    /// config (persisted: back up the app's defaults first on a Mac), puts
    /// the battle 2-3 minutes ahead (PREP now, BATTLE next) and opens the
    /// fullscreen cover (iOS) or the floating overlay (macOS). `-liveOpenAfter <s>`
    /// waits that long first (default 1.5), so Nanaho is up before the surface opens.
    static func liveOpen(model: TimerAppModel, open: () -> Void) async {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-liveOpen"), i + 1 < args.count else { return }
        let after = args.firstIndex(of: "-liveOpenAfter").flatMap { $0 + 1 < args.count ? Double(args[$0 + 1]) : nil } ?? 1.5
        try? await Task.sleep(nanoseconds: UInt64(max(0, after) * 1_000_000_000))
        typealias S = Customization.RhythmSlot
        let all = Customization.rhythm(Customization.rhythmDefault, with: [S.aids: 31, S.ring: 1])
        switch args[i + 1] {
        case "off": model.setRhythm(Customization.rhythm(Customization.rhythmDefault, with: [S.aids: 0]))
        case "all": model.setRhythm(all)
        case "all30": model.setRhythm(Customization.rhythm(all, with: [S.cueFps: 30]))
        default: model.setRhythm(Customization.rhythmDefault)
        }
        setBattleTime(model, lead: 180)
        open()
    }

    static func run(theme: ThemeManager, editor: Binding<SetupEditor?>, model: TimerAppModel) async {
        #if os(iOS)
        // `-setupLandscape` requests a landscape scene at launch.
        if ProcessInfo.processInfo.arguments.contains("-setupLandscape"),
           let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight)) { _ in }
        }
        #endif
        guard ProcessInfo.processInfo.arguments.contains("-setupDemo") else { return }
        func pause(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
        await pause(2.5)
        editor.wrappedValue = .look
        await pause(2.0)
        editor.wrappedValue = nil
        await pause(1.2)
        editor.wrappedValue = .advanced
        model.setAdvancedMode(true)
        await pause(1.6)
        model.setAdvancedMode(false)
        editor.wrappedValue = nil
        await pause(1.2)
        theme.setMode(.dark, animated: true)
        await pause(1.8)
        theme.setMode(.light, animated: true)
        await pause(1.8)
        theme.setMode(.dark, animated: true)
        await pause(1.5)
        editor.wrappedValue = .calibration
        await pause(1.6)
        editor.wrappedValue = nil
        await pause(1.0)
        theme.setMode(.system, animated: true)
    }
}
#endif
