import Foundation

/*
 * The first-run setup wizard, its pure half (no SwiftUI): the desktop / browser
 * wizardModel.ts step for step, plus the stored-state rule of the
 * desktop's settings.rs and the guide's no-repeat cue rule. Android: WizardModel.kt.
 *
 * Who sees it: a stored seen version of "" opens it on launch (a new user, or the
 * first 2.0.0 launch on a 1.2.x install; the upgrade flag is decided once, from the
 * stored keys, before any 2.0.0 write: TimerAppModel.init). Finishing, skipping or
 * closing it stores `WizardModel.version`, so it never opens on its own again; the
 * setup screen re-opens it on request (always the full walk).
 *
 * Every step writes through the setup screen's own setters (TimerAppModel); the
 * wizard keeps no settings of its own.
 */

enum WizardStep: String, CaseIterable {
    case welcome, whatsnew, battle, sync, surface, look, offsets, rhythm, done
}

enum WizardFlow: String {
    case new, upgrade
}

/// What the host offers: a floating window (desktop), the browser's in-page box, or the phones' choice of surfaces.
enum WizardSurface {
    case desktop, web, native
}

struct WizardHost: Equatable {
    let surface: WizardSurface
    let practice: Bool

    /// iOS: PiP or full screen, battle practice ships.
    static let iOS = WizardHost(surface: .native, practice: true)
    /// macOS: the floating overlay and native battle practice.
    static let mac = WizardHost(surface: .desktop, practice: true)

    static var current: WizardHost {
        #if os(iOS)
        return .iOS
        #else
        return .mac
        #endif
    }
}

enum WhatsNewItem: String, CaseIterable {
    case fps, offsets, look, rhythm, practice

    var titleKey: String { self == .fps ? "wizard_new_apple_fps_title" : "wizard_new_\(rawValue)_title" }

    func bodyKey(_ host: WizardHost) -> String {
        if self == .fps { return host.surface == .native ? "wizard_new_ios_fps_body" : "wizard_new_mac_fps_body" }
        return "wizard_new_\(rawValue)_body"
    }
}

enum WizardAction {
    case next, back
}

struct WizardState: Equatable {
    var flow: WizardFlow
    var index: Int
}

/// One opening of the wizard: where it stands, its guide run (her stage stages each step once per run) and whether the user asked for it.
struct WizardSession: Equatable {
    var state: WizardState
    let run: Int
    let manual: Bool

    private static var runs = 0

    /// A new run number (process-wide: a reopened wizard stages its first step again).
    static func nextRun() -> Int {
        runs += 1
        return runs
    }
}

enum WizardModel {
    static let version = "2.0.0"

    private static let newSteps: [WizardStep] = [.welcome, .battle, .sync, .surface, .look, .offsets, .rhythm, .done]
    private static let upgradeSteps: [WizardStep] = [.whatsnew, .look, .rhythm, .done]

    /// New users walk every step; upgraders get what's new, the two new things worth trying and the end.
    static func steps(_ flow: WizardFlow) -> [WizardStep] { flow == .upgrade ? upgradeSteps : newSteps }

    static func whatsNewItems(_ host: WizardHost) -> [WhatsNewItem] {
        host.practice ? [.fps, .offsets, .look, .rhythm, .practice] : [.fps, .offsets, .look, .rhythm]
    }

    /// Opens on launch: no finished version stored yet. An absent value never opens it.
    static func due(_ seen: String?) -> Bool { seen == "" }

    /// One move; nil = the wizard ends (Next on the last step). Back on the first step stays put; a stale index is clamped.
    static func move(_ s: WizardState, _ action: WizardAction) -> WizardState? {
        let last = steps(s.flow).count - 1
        let index = min(max(s.index, 0), last)
        switch action {
        case .back: return WizardState(flow: s.flow, index: max(0, index - 1))
        case .next: return index >= last ? nil : WizardState(flow: s.flow, index: index + 1)
        }
    }

    static func stepAt(_ s: WizardState) -> WizardStep {
        let list = steps(s.flow)
        return list[min(max(s.index, 0), list.count - 1)]
    }

    /// Each step's line, by i18n key: the guide shows its text, her staging reads its record.
    static func lineKey(_ step: WizardStep, host: WizardHost, flow: WizardFlow) -> String {
        switch step {
        case .whatsnew: return "wizard_new_line"
        case .surface:
            switch host.surface {
            case .desktop: return "wizard_surface_line"
            case .web: return "wizard_surface_line_web"
            case .native: return "wizard_surface_line_native"
            }
        case .done:
            if flow == .upgrade { return "wizard_done_line_upgrade" }
            return host.surface == .native ? "wizard_done_line_native" : "wizard_done_line"
        default: return "wizard_\(step.rawValue)_line"
        }
    }

    /// The last page's line while the timer already runs: without its second sentence, which offers
    /// to start it (the same place in every language; wizardModel.ts lineWithoutStart).
    static func lineWithoutStart(_ line: String) -> String {
        line.replacingOccurrences(of: #"^([^.!。！]+[.!。！]\s*)[^.!。！]+[.!。！]\s*(?=\S)"#, with: "$1", options: .regularExpression)
    }

    /// A stored version like "2.0.0", else "" (never finished).
    static func sanitizeSeen(_ value: Any?) -> String {
        guard let s = value as? String, s.range(of: #"^\d{1,3}\.\d{1,3}\.\d{1,3}$"#, options: .regularExpression) != nil else {
            return ""
        }
        return s
    }

    /**
     * (seen, upgrade) from the stored keys, decided ONCE before the first 2.0.0 write
     * (every 2.0.0 build writes keys 1.2.x never did, which would erase the evidence):
     * stored keys -> theirs; else an upgrader when a key 1.2.x wrote is stored and no
     * 2.0.0 marker is; else a new user. Named keys only: UserDefaults also answers
     * with the global domain's keys, so "anything stored" means nothing here.
     */
    static func decide(_ stored: (String) -> Any?, seenKey: String, upgradeKey: String,
                       legacyKeys: [String], markerKeys: [String]) -> (seen: String, upgrade: Bool) {
        if let seen = stored(seenKey) {
            return (sanitizeSeen(seen), stored(upgradeKey) as? Bool == true)
        }
        let legacy = legacyKeys.contains { stored($0) != nil }
        let marked = markerKeys.contains { stored($0) != nil }
        return ("", legacy && !marked)
    }
}

/// Where her figure stands on a guide page (the desktop guideLayout.ts; points for css px).
struct GuideLayout: Equatable {
    /// The page column stands to her right (else only the bubble does, the body below her feet).
    let side: Bool
    let figH: Int

    /// Her box's width over its height (143 x 380).
    static let figureAR = 143.0 / 380.0
    static let sideGap = 18.0
    private static let figMaxH = 378.0
    private static let sideMinPageW = 460.0

    var figW: Double { Double(figH) * Self.figureAR }

    static func of(width w: Double, height h: Double) -> GuideLayout {
        let phone = w < 600
        var fig = 0.4 * min(min(h, 945), (phone ? 2.2 : 1.4) * w)
        if h <= 500 && w > h { fig = max(fig, 0.55 * h) }
        let figH = Int(max(0, min(min(fig, figMaxH), h - 120)).rounded(.toNearestOrAwayFromZero))
        let side = w - 2 * pad(w) - Double(figH) * figureAR - sideGap >= sideMinPageW
        return GuideLayout(side: side, figH: figH)
    }

    /// The page's side padding.
    static func pad(_ w: Double) -> Double { w < 640 ? 16 : 24 }
}
