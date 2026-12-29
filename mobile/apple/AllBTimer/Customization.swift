import Foundation
import NanahoCoreC

/// Stored settings for the Apple apps follow the shared core's rules
/// in `docs/core-contracts.md` sections 11-13.
/// `TimerAppModel` persists the values edited in setup.
enum Customization {
    private static let k = NanahoCore.customConstants

    /// Stored colour / opacity value meaning "unset" (the built-in look).
    static let unset: Int64 = k[0]
    static let outlineBelowOpacityPct = Int(k[2])
    static let contrastLowX100 = Int(k[3])
    static let rhythmConfigLen = Int(k[4])
    static let cuePlanFlatLen = Int(k[5])
    static let rhythmMaxTargets = Int(k[6])
    static let digitPresets: [Int64] = Array(k[8..<15])
    static let groundPresets: [Int64] = Array(k[15..<23])
    /// Timer face ids in core order (assets/fonts/manifest.json); index 0 is the default.
    static let timerFontIds: [String] = (0..<Int(k[7])).map { NanahoCore.timerFontId($0) }

    /// Core surface codes.
    enum Surface: UInt8 {
        case overlay = 0
        case fullscreen = 1
        /// The iOS PiP card: always opaque (the sample buffer has no
        /// transparency), so its opacity setting is ignored and never stored.
        case pip = 2

        /// Whether a look editor offers this surface's opacity: never for the
        /// PiP card, which cannot be transparent (stored as unset, resolved opaque).
        var offersOpacity: Bool { self != .pip }
    }

    struct HostLook: Equatable {
        var digitRgba: UInt32
        var groundRgba: UInt32
        var opacityPct: UInt8
    }

    /// Built-in looks (what an unset field resolves to): the PiP card
    /// (`PiPTimerController.makePipeline`) and fullscreen view draw white on
    /// black; the macOS overlay card is black at 82 %.
    static let pipHostLook = HostLook(digitRgba: 0xFFFF_FFFF, groundRgba: 0x0000_00FF, opacityPct: 100)
    static let fullscreenHostLook = HostLook(digitRgba: 0xFFFF_FFFF, groundRgba: 0x0000_00FF, opacityPct: 100)
    static let macOverlayHostLook = HostLook(digitRgba: 0xFFFF_FFFF, groundRgba: 0x0000_00FF, opacityPct: 82)

    /// Stored appearance of one surface (colours / opacity `unset` = built-in).
    struct SurfaceLook: Equatable {
        var font: String = "inter"
        var digitRgba: Int64 = Customization.unset
        var groundRgba: Int64 = Customization.unset
        var opacityPct: Int64 = Customization.unset

        /// Every field through the core sanitizers; the PiP look never keeps an opacity.
        func sanitized(for surface: Surface) -> SurfaceLook {
            SurfaceLook(
                font: Customization.timerFontIds[NanahoCore.timerFontIndex(font)],
                digitRgba: NanahoCore.sanitizeRgba(digitRgba),
                groundRgba: NanahoCore.sanitizeGroundRgba(groundRgba),
                opacityPct: surface == .pip ? Customization.unset : NanahoCore.sanitizeOpacityPct(opacityPct)
            )
        }

        /// From a stored property-list dictionary; any missing or bad field is unset.
        init(plist: Any?, surface: Surface) {
            let d = plist as? [String: Any] ?? [:]
            func int(_ key: String) -> Int64 { Customization.storedInteger(d[key]) ?? Customization.unset }
            self = SurfaceLook(
                font: d["font"] as? String ?? "inter",
                digitRgba: int("digitRgba"),
                groundRgba: int("groundRgba"),
                opacityPct: int("opacityPct")
            ).sanitized(for: surface)
        }

        init(font: String = "inter", digitRgba: Int64 = Customization.unset,
             groundRgba: Int64 = Customization.unset, opacityPct: Int64 = Customization.unset) {
            self.font = font
            self.digitRgba = digitRgba
            self.groundRgba = groundRgba
            self.opacityPct = opacityPct
        }

        var plist: [String: Any] {
            ["font": font, "digitRgba": digitRgba, "groundRgba": groundRgba, "opacityPct": opacityPct]
        }

        func resolved(surface: Surface, host: HostLook) -> NanahoLook {
            NanahoCore.resolveLook(
                surface: surface.rawValue, font: NanahoCore.timerFontIndex(font),
                digitRgba: digitRgba, groundRgba: groundRgba, opacityPct: opacityPct,
                hostDigitRgba: host.digitRgba, hostGroundRgba: host.groundRgba, hostOpacityPct: host.opacityPct
            )
        }
    }

    /// Offset tags setting (core `OFFSET_TAGS_*`: 0 off, the default; 1 on).
    static func sanitizeOffsetTags(_ value: Int64) -> Int { Int(NanahoCore.sanitizeOffsetTags(value)) }

    /// The core offset-layout code of the PiP placement picker (auto 0,
    /// bottom = below 1, sides 2); the stored `pip-offset-layout.v1` string is
    /// the Apple form of the shared setting.
    static func offsetLayoutCode(_ layout: PiPOffsetLayout) -> Int64 {
        switch layout {
        case .auto: return 0
        case .bottom: return 1
        case .sides: return 2
        }
    }

    /// A stored integer: an `NSNumber` that is not a Boolean and has no
    /// fractional part, else nil. Foundation hands a stored Boolean back as
    /// an NSNumber (`int64Value` 1) and truncates 44.9 to 44; the core rules,
    /// Windows and the browser reject both (TS `Number.isInteger`).
    static func storedInteger(_ value: Any?) -> Int64? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        switch String(cString: n.objCType) {
        case "f", "d":
            return Int64(exactly: n.doubleValue)
        case "Q", "L", "I":
            return n.uint64Value <= UInt64(Int64.max) ? Int64(n.uint64Value) : nil
        default:
            return n.int64Value
        }
    }

    // MARK: Rhythm aids (docs/core-contracts.md section 13)

    private static let r = NanahoCore.rhythmConstants
    static let rhythmVersion = Int32(r[0])
    static let rhythmV1ConfigLen = Int(r[2])
    static let cuePlanHeaderLen = Int(r[5])
    static let cueSegmentLen = Int(r[7])
    static let cueMaxCopies = Int(r[9])
    static let cueSampleLen = Int(r[11])
    /// A sampled element copy that is not drawn.
    static let cueSampleNone = Int32(truncatingIfNeeded: r[13])

    /// Packed config slots the Apple host reads (core `CFG_*`).
    enum RhythmSlot {
        static let version = 0
        static let aids = 1
        static let when = 2
        static let windowStartCs = 3
        static let windowEndCs = 4
        static let cueFps = 5
        static let allowMotion = 6
        static let targetRgb = 7
        static let accentRgb = 8
        static let accentOpacity = 9
        static let accentSize = 10
        static let accentStyle = 11
        static let accentReadyMs = 12
        static let accentLightBar = 13
        static let highwayRgb = 14
        static let highwayOpacity = 15
        static let highwaySize = 16
        static let highwayApproachMs = 17
        static let highwayShape = 18
        static let highwaySide = 19
        static let highwayLane = 20
        static let highwayZone = 21
        static let bracketsRgb = 22
        static let bracketsOpacity = 23
        static let bracketsSize = 24
        static let bracketsApproachMs = 25
        static let bracketsTravel = 26
        static let bounceRgb = 27
        static let bounceOpacity = 28
        static let bounceSize = 29
        static let bounceFallMs = 30
        static let pulseRgb = 31
        static let pulseOpacity = 32
        static let pulseSize = 33
        static let pulseHoldMs = 34
        static let pulseFadeMs = 35
        static let ring = 36
        static let ringApproachMs = 37
        static let ringRgb = 38
        static let ringOpacity = 39
        static let ringWidth = 40
        static let ringStart = 41
        static let targetCount = 42
        static let targets = 43
    }

    /// `RhythmSlot.accentStyle` values (core `ACCENT_*`).
    enum AccentStyle {
        static let underline: Int32 = 0
        static let box: Int32 = 1
        static let digits: Int32 = 2
    }

    /// `RhythmSlot.highwayShape` values (core `SHAPE_*`), in picker order.
    enum NoteShape {
        static let capsule: Int32 = 0
        static let bar: Int32 = 1
        static let disc: Int32 = 2
        static let ring: Int32 = 3
        static let diamond: Int32 = 4
        static let chevron: Int32 = 5
        static let star: Int32 = 6
        static let count: Int32 = 7
    }

    /// `RhythmSlot.cueFps` presets (core `CUE_FPS_PRESETS`; 0 = the display rate).
    static let cueFpsPresets: [Int32] = [30, 60, 0]
    /// Window presets (core `WINDOW_PRESETS`, `[start_cs, end_cs]`).
    static let windowPresets: [(Int32, Int32)] = [(90, 80), (95, 85), (0, 90), (95, 80), (50, 40)]

    /// `drawnAids` flag: the approach circle is drawn (core `drawn_aids`).
    static let drawnRing: Int32 = 1 << 8

    /// The aid bits a surface draws under `env` (reduced motion without
    /// allow-motion turns the moving aids into the beat pulse), `| drawnRing`
    /// when the approach circle is drawn.
    static func drawnAids(_ config: [Int32], env: Int32) -> Int32 {
        NanahoCore.drawnAids(config, env: env)
    }

    /// `[min, max, step, default]` of config slot `slot` (core `FIELD_SPECS`).
    static func rhythmField(_ slot: Int) -> RhythmFieldSpec? {
        rhythmFieldSpecs.first { $0.slot == slot }
    }

    /// `config` with `edits` applied, back through the core sanitizer.
    static func rhythm(_ config: [Int32], with edits: [Int: Int32]) -> [Int32] {
        var next = config
        for (slot, value) in edits where slot < next.count { next[slot] = value }
        return NanahoCore.rhythmSanitize(next)
    }

    /// Aid bits of `RhythmSlot.aids` (core `AID_*`).
    enum RhythmAid {
        static let accent: Int32 = 1
        static let highway: Int32 = 2
        static let brackets: Int32 = 4
        static let bounce: Int32 = 8
        static let pulse: Int32 = 16
    }

    /// `RhythmSlot.when` values (core `WHEN_*`).
    enum RhythmWhen {
        static let everySecond: Int32 = 0
        static let targetsOnly: Int32 = 1
    }

    /// Flat cue plan codes (core `EL_*`, `PROP_*`, `EASE_*`, `PLAN_*`, `SEG_*`).
    enum CueElement {
        static let accent: Int32 = 0
        static let ready: Int32 = 1
        static let note: Int32 = 2
        static let bracket: Int32 = 3
        static let bracketFlash: Int32 = 4
        static let dot: Int32 = 5
        static let floorFlash: Int32 = 6
        static let pip: Int32 = 7
        static let ring: Int32 = 8
        static let count: Int32 = 9
    }

    enum CueProp {
        static let opacity: Int32 = 0
        static let tx: Int32 = 1
        static let ty: Int32 = 2
        static let scale: Int32 = 3
    }

    enum CueEase {
        static let linear: Int32 = 0
        static let step: Int32 = 1
        static let quadIn: Int32 = 2
        static let quadOut: Int32 = 3
    }

    /// Plan header flags and segment flags.
    enum CuePlanFlag {
        static let reduced: Int32 = 1
        static let syncVoid: Int32 = 2
        static let segEmph: Int32 = 1
    }

    /// `RhythmFieldSpec.kind` values (core `KIND_*`).
    enum RhythmFieldKind {
        static let fixed: Int32 = 0
        static let range: Int32 = 1
        static let choice: Int32 = 2
        static let rgb: Int32 = 3
        static let mask: Int32 = 4
        static let fps: Int32 = 5
        static let window: Int32 = 6
    }

    /// Runtime `env` bits of the cue calls (core `ENV_*`).
    enum CueEnv {
        static let reducedMotion: Int32 = 1
        static let syncVoid: Int32 = 2
    }

    /// Negative results of `parseTarget` / `targetAddCheck` (core `TARGET_ERR_*`).
    enum TargetError {
        static let empty: Int32 = -1
        static let format: Int32 = -2
        static let seconds: Int32 = -3
        static let range: Int32 = -4
        static let duplicate: Int32 = -5
        static let full: Int32 = -6
    }

    /// One config field's sanitizer row, for building controls.
    struct RhythmFieldSpec: Equatable {
        var slot: Int
        var kind: Int32
        var min: Int32
        var max: Int32
        var step: Int32
        var defaultValue: Int32
    }

    static let rhythmFieldSpecs: [RhythmFieldSpec] = {
        let flat = NanahoCore.rhythmFieldSpecs()
        precondition(Int(r[14]) == 6, "nanaho_core rhythm field spec layout mismatch")
        return stride(from: 0, to: flat.count, by: 6).map {
            RhythmFieldSpec(slot: Int(flat[$0]), kind: flat[$0 + 1], min: flat[$0 + 2], max: flat[$0 + 3],
                            step: flat[$0 + 4], defaultValue: flat[$0 + 5])
        }
    }()

    /// A target window after the shared window sanitizer.
    struct RhythmWindow: Equatable {
        var startCs: Int32
        var endCs: Int32
        var widthMs: Int32
        /// Contact (window centre) in ms into the second; negative when the
        /// window crosses into the next second down.
        var centreMs: Int32
        var crosses: Bool
    }

    static func windowGeometry(startCs: Int32, endCs: Int32) -> RhythmWindow {
        let g = NanahoCore.windowGeometry(startCs: startCs, endCs: endCs)
        return RhythmWindow(startCs: g[0], endCs: g[1], widthMs: g[2], centreMs: g[3], crosses: g[4] != 0)
    }

    /// Seconds left 1-899 for a typed `M:SS` / `MM:SS`, or a `TargetError` code.
    static func parseTarget(_ text: String) -> Int32 { NanahoCore.parseTarget(text) }

    /// 0 when `seconds` can join `existing`, else a `TargetError` code.
    static func targetAddCheck(existing: [Int32], seconds: Int32) -> Int32 {
        NanahoCore.targetAddCheck(existing: existing, seconds: seconds)
    }

    /// The default packed rhythm config (v2): Window Accent on, every other aid off.
    static let rhythmDefault: [Int32] = NanahoCore.rhythmSanitize([])

    /// Keep the v1 defaults from pre-release builds as the fallback for a
    /// malformed slot of a stored v1 array, whose slots mean v1 fields.
    static let rhythmV1Default: [Int32] = [0, 0, 90, 100, 4, 1000, 60, 0, 400, 0, 60, 0,
                                           300, 50, 150, 0, 0, 0, 0, 0, 0, 0, 0, 0]

    /// A stored packed config back through the core sanitizer. The ints go to
    /// the core at their stored length, never padded or truncated: the core's
    /// one length rule (exactly `rhythmConfigLen` with the version is v2,
    /// exactly `rhythmV1ConfigLen` is v1 and migrates, any other length the
    /// default) is the same on every host. A malformed slot takes its own
    /// default, a Boolean slot is 0 / 1 (as the Windows and browser named
    /// fields read it).
    static func rhythm(plist: Any?) -> [Int32] {
        guard let raw = plist as? [Any] else { return rhythmDefault }
        guard raw.count == rhythmConfigLen || raw.count == rhythmV1ConfigLen else { return rhythmDefault }
        let defaults = raw.count == rhythmV1ConfigLen ? rhythmV1Default : rhythmDefault
        var values: [Int32] = []
        values.reserveCapacity(raw.count)
        for (i, v) in raw.enumerated() {
            let fallback = i < defaults.count ? defaults[i] : 0
            if let n = v as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() {
                values.append(n.boolValue ? 1 : 0)
            } else {
                values.append(storedInteger(v).map { Int32(clamping: $0) } ?? fallback)
            }
        }
        return NanahoCore.rhythmSanitize(values)
    }
}
