import Foundation
import NanahoCoreC

/// Swift facade over the shared Rust core's hand-written C ABI
/// (`core/bindings/c`, header `nanaho_core.h`, module `NanahoCoreC`, built into
/// `NanahoCore.xcframework` by `core/scripts/build_xcframework.sh`). Every
/// timer rule lives in the core (spec `docs/core-contracts.md`); callers go
/// through `SessionTimeline` and `TimerFrameRenderer`.
///
/// Strings cross as (pointer, length) UTF-8, never NUL-terminated; outputs land
/// in caller-owned buffers. The per-frame call, `nanaho_render_frame`, is made
/// directly by `TimerFrameRenderer` and `SessionTimeline` (pointer arguments, no
/// closure).
enum NanahoCore {
    /// `[PREP, BATTLE, OFFSET_LIMIT, MAX_OFFSETS, CAL_LIMIT, CAL_STEP,
    /// FRAME_OFFSET_CAPACITY, ...FPS_PRESETS, FPS_DEFAULT]`.
    static let constants: [Int64] = {
        var out = [Int64](repeating: 0, count: Int(NANAHO_CONSTANT_COUNT))
        let written = out.withUnsafeMutableBufferPointer { nanaho_constants($0.baseAddress, $0.count) }
        precondition(written == out.count, "nanaho_core constants layout mismatch")
        precondition(out[6] == Int64(NANAHO_FRAME_OFFSET_CAPACITY), "nanaho_core frame layout mismatch")
        return out
    }()

    static let frameOffsetCapacity = Int(NANAHO_FRAME_OFFSET_CAPACITY)

    static func formatTimer(remainingMs: Int64, showCentiseconds: Bool) -> String {
        var frame = NanahoFrame()
        let len = withUnsafeMutableBytes(of: &frame.text) { buf in
            nanaho_format_timer(remainingMs, showCentiseconds, buf.baseAddress?.assumingMemoryBound(to: UInt8.self), buf.count)
        }
        frame.text_len = UInt8(truncatingIfNeeded: len)
        return text(of: &frame)
    }

    /// The readout of `frame` as a String (allocates: call it only when the
    /// bytes changed).
    static func text(of frame: inout NanahoFrame) -> String {
        let len = Int(frame.text_len)
        return withUnsafeBytes(of: &frame.text) { String(decoding: UnsafeRawBufferPointer(rebasing: $0.prefix(len)), as: UTF8.self) }
    }

    static func offsetSeconds(remainingMs: Int64, offsetMs: Int64) -> UInt8 {
        nanaho_offset_seconds(remainingMs, offsetMs)
    }

    static func chooseBattleStartMs(yesterdayMs: Int64, todayMs: Int64, tomorrowMs: Int64, nowMs: Int64) -> Int64 {
        nanaho_choose_battle_start_ms(yesterdayMs, todayMs, tomorrowMs, nowMs)
    }

    static func scheduleNeedsRefresh(nowMs: Int64, computedAtMs: Int64, battleStartMs: Int64) -> Bool {
        nanaho_schedule_needs_refresh(nowMs, computedAtMs, battleStartMs)
    }

    /// `hour * 60 + minute`, or -1 outside the grammar.
    static func parseBattleTime(text: String) -> Int32 {
        var copy = text
        return copy.withUTF8 { nanaho_parse_battle_time($0.baseAddress, $0.count) }
    }

    /// Packed battle time, or -1 hour / -2 minute / -3 meridiem / -4 other.
    static func composeBattleTime(hour12: String, minute: String, meridiem: String) -> Int32 {
        var h = hour12
        var m = minute
        var p = meridiem
        return h.withUTF8 { hb in
            m.withUTF8 { mb in
                p.withUTF8 { pb in
                    nanaho_compose_battle_time(hb.baseAddress, hb.count, mb.baseAddress, mb.count, pb.baseAddress, pb.count)
                }
            }
        }
    }

    static func defaultBattleTime(localHour: UInt8) -> Int32 {
        nanaho_default_battle_time(localHour)
    }

    /// Canonical `hh:mm AM` of a packed battle time, `nil` when out of range.
    static func battleTimeText(minutesOfDay: Int32) -> String? {
        var frame = NanahoFrame()
        let len = withUnsafeMutableBytes(of: &frame.text) { buf in
            nanaho_battle_time_text(minutesOfDay, buf.baseAddress?.assumingMemoryBound(to: UInt8.self), buf.count)
        }
        guard len > 0 else { return nil }
        frame.text_len = UInt8(truncatingIfNeeded: len)
        return text(of: &frame)
    }

    static func sanitizeCalibrationMs(value: Double) -> Int64 { nanaho_sanitize_calibration_ms(value) }
    static func sanitizeOverlayFps(value: Int64) -> Int64 { nanaho_sanitize_overlay_fps(value) }
    static func offsetInRange(offsetMs: Int64) -> Bool { nanaho_offset_in_range(offsetMs) }
    static func snapUtcMsToCentisecond(utcMs: Int64) -> Int64 { nanaho_snap_utc_ms_to_centisecond(utcMs) }

    /// Display instant of a raw clock reading: floor to ms, add the
    /// calibration lead, centisecond snap (core `display_utc_ms`).
    static func displayUtcMs(utcNs: Int64, leadMs: Int64) -> Int64 { nanaho_display_utc_ms(utcNs, leadMs) }

    /// One frame-grid decision (core `frame_tick`, contracts section 9):
    /// render `render_ms`, then sleep `wait_ns` (rounded up) to the next
    /// frame start on the synced second's grid.
    static func frameTick(utcNs: Int64, leadMs: Int64, fps: Int64) -> NanahoFrameTick {
        var tick = NanahoFrameTick()
        nanaho_frame_tick(utcNs, leadMs, fps, &tick)
        return tick
    }
}

/// Per-frame renderer for one live surface (PiP card, macOS overlay): one C
/// call per frame into a frame buffer allocated once, the readout `String`
/// rebuilt only when its bytes change (at most 15 UTF-8 bytes: a Swift small
/// string, no heap) and the offset labels updated in place only when a
/// seconds value changes (labels come from a static table). No frame
/// allocates, changed or not, in Debug and Release alike (raw pointers, no
/// closures on the per-frame path), as long as the consumer does not keep
/// `offsetTexts` across frames. Not thread-safe: one render
/// loop owns it.
final class TimerFrameRenderer {
    private static let textOffset = MemoryLayout<NanahoFrame>.offset(of: \NanahoFrame.text)!
    private static let secondsOffset = MemoryLayout<NanahoFrame>.offset(of: \NanahoFrame.offset_seconds)!

    private let timeline: SessionTimeline
    private let showCentiseconds: Bool
    private let offsets: UnsafeMutablePointer<Int64>
    private let offsetCount: Int
    private let frame: UnsafeMutablePointer<NanahoFrame>
    private let lastText: UnsafeMutablePointer<UInt8>
    private var lastTextLen = -1
    private let lastOffsetSeconds: UnsafeMutablePointer<UInt8>

    /// Readout of the last `render` (`MM:SS:CC` or `MM:SS`).
    private(set) var text: String = ""
    /// "SS" labels of the offset readouts of the last `render`.
    private(set) var offsetTexts: [String]
    /// The same labels stored inline (``OffsetReadoutTexts``), for consumers
    /// that keep them across frames (the macOS overlay publishes them): a
    /// value copy, so the next in-place label write copies nothing.
    private(set) var offsetLabels = OffsetReadoutTexts()
    var phase: SessionPhase { SessionTimeline.phase(code: frame.pointee.phase) }
    var remainingMs: Int64 { frame.pointee.remaining_ms }

    init(timeline: SessionTimeline, offsetsMs: [Int64], showCentiseconds: Bool) {
        self.timeline = timeline
        self.showCentiseconds = showCentiseconds
        offsetCount = min(offsetsMs.count, NanahoCore.frameOffsetCapacity)
        offsets = .allocate(capacity: max(offsetCount, 1))
        for i in 0..<offsetCount { (offsets + i).initialize(to: offsetsMs[i]) }
        frame = .allocate(capacity: 1)
        frame.initialize(to: NanahoFrame())
        lastText = .allocate(capacity: Int(NANAHO_TEXT_CAPACITY))
        lastText.initialize(repeating: 0, count: Int(NANAHO_TEXT_CAPACITY))
        lastOffsetSeconds = .allocate(capacity: max(offsetCount, 1))
        lastOffsetSeconds.initialize(repeating: .max, count: max(offsetCount, 1))
        offsetTexts = Array(repeating: "00", count: offsetCount)
        offsetLabels = OffsetReadoutTexts(offsetTexts)
    }

    deinit {
        offsets.deallocate()
        frame.deallocate()
        lastText.deallocate()
        lastOffsetSeconds.deallocate()
    }

    /// Renders the frame at `nowUtcMs` (display instant, already snapped).
    /// Returns true when `text` or `offsetTexts` changed.
    @discardableResult
    func render(nowUtcMs: Int64) -> Bool {
        render(nowUtcMs: nowUtcMs, battleStartUtcMs: timeline.battleStartUtcMs(nowUtcMs: nowUtcMs))
    }

    /// Renders the frame at `nowUtcMs` against an explicit battle start
    /// instead of the timeline's daily schedule (battle practice: its battle
    /// starts at `round start + Practice.battleStartElapsed`, spec 14.1).
    /// Same allocation rules as ``render(nowUtcMs:)``.
    @discardableResult
    func render(nowUtcMs: Int64, battleStartUtcMs: Int64) -> Bool {
        nanaho_render_frame(
            nowUtcMs,
            battleStartUtcMs,
            showCentiseconds,
            offsets,
            offsetCount,
            frame
        )
        let raw = UnsafeMutableRawPointer(frame)
        let textBytes = raw + Self.textOffset
        var changed = false
        let len = Int(frame.pointee.text_len)
        if len != lastTextLen || memcmp(textBytes, lastText, len) != 0 {
            memcpy(lastText, textBytes, len)
            lastTextLen = len
            text = String(decoding: UnsafeRawBufferPointer(start: textBytes, count: len), as: UTF8.self)
            changed = true
        }
        let seconds = (raw + Self.secondsOffset).assumingMemoryBound(to: UInt8.self)
        let count = min(Int(frame.pointee.offset_count), offsetCount)
        // `while`, not `for in 0..<n`: an unoptimised Range loop heap-allocates
        // its iterator on every pass, and Debug builds run this too.
        var offsetsChanged = false
        var i = 0
        while i < count {
            if seconds[i] != lastOffsetSeconds[i] {
                lastOffsetSeconds[i] = seconds[i]
                offsetsChanged = true
            }
            i += 1
        }
        if offsetsChanged {
            // In place: the labels are static-table strings and the array was
            // sized once (`init`), so a consumer that compares or copies the
            // elements (never keeps the array) leaves it unique and nothing is
            // allocated. A consumer that keeps the array pays one copy here.
            if offsetTexts.count != count {
                offsetTexts = Array(repeating: "00", count: count)
                offsetLabels = OffsetReadoutTexts(offsetTexts)
            }
            i = 0
            while i < count {
                let label = SessionTimeline.twoDigitLabel(lastOffsetSeconds[i])
                offsetTexts[i] = label
                offsetLabels.set(i, label)
                i += 1
            }
            changed = true
        }
        return changed
    }
}

// MARK: - Customisation (docs/core-contracts.md sections 11-13)

/// Appearance and rhythm-aid rules from the core; `Customization.swift` holds
/// the stored shapes. Colours are sRGB `0xRRGGBBAA` in an `Int64` (`unset` =
/// -1). The cue calls (`cuePlan`, `cueSample`, `cueNextMotion`) write into
/// caller-owned storage and allocate nothing, so a self-driven surface can
/// call them per frame.
extension NanahoCore {
    /// `[UNSET, POSITION_SCALE, OUTLINE_BELOW_OPACITY_PCT, CONTRAST_LOW_X100,
    /// RHYTHM_CONFIG_LEN, CUE_PLAN_FLAT_LEN, RHYTHM_MAX_TARGETS, FONT_COUNT,
    /// ...DIGIT_PRESETS(7), ...GROUND_PRESETS(8)]`.
    static let customConstants: [Int64] = {
        var out = [Int64](repeating: 0, count: Int(NANAHO_CUSTOM_CONSTANT_COUNT))
        let written = out.withUnsafeMutableBufferPointer { nanaho_custom_constants($0.baseAddress, $0.count) }
        precondition(written == out.count, "nanaho_core custom constants layout mismatch")
        precondition(out[4] == Int64(NANAHO_RHYTHM_CONFIG_LEN) && out[5] == Int64(NANAHO_CUE_PLAN_FLAT_LEN)
                     && out[6] == Int64(NANAHO_RHYTHM_MAX_TARGETS),
                     "nanaho_core rhythm layout mismatch")
        return out
    }()

    /// The rhythm layout this facade (and the stored configs) was written
    /// against, in the order of the core's `rhythm::CONSTANTS`: VERSION,
    /// CONFIG_LEN, V1_CONFIG_LEN, MAX_TARGETS, PLAN_CAPACITY, PLAN_HEADER_LEN,
    /// SEG_HEADER_LEN, SEG_LEN, MAX_KEYS, MAX_COPIES, PLAN_FLAT_LEN, SAMPLE_LEN,
    /// ONE_SHOT_LEAD_MS, SAMPLE_NONE, FIELD_SPEC_LEN, FIELD_COUNT. Android,
    /// the desktop and the browser check the same 16 values.
    static let rhythmLayout: [Int64] = [2, 51, 24, 8, 72, 4, 8, 23, 5, 4, 1660, 288, 2000, Int64(Int32.min), 6, 42]

    /// True when `constants` is exactly `rhythmLayout` and agrees with the
    /// header the facade was compiled with.
    static func rhythmLayoutMatches(_ constants: [Int64]) -> Bool {
        constants == rhythmLayout
            && constants[1] == Int64(NANAHO_RHYTHM_CONFIG_LEN) && constants[2] == Int64(NANAHO_RHYTHM_V1_CONFIG_LEN)
            && constants[3] == Int64(NANAHO_RHYTHM_MAX_TARGETS) && constants[10] == Int64(NANAHO_CUE_PLAN_FLAT_LEN)
            && constants[11] == Int64(NANAHO_CUE_SAMPLE_LEN)
            && constants[14] * constants[15] == Int64(NANAHO_RHYTHM_FIELD_SPECS_LEN)
    }

    /// The core's `rhythm::CONSTANTS`, checked whole (version slot included)
    /// against `rhythmLayout` at first use.
    static let rhythmConstants: [Int64] = {
        var out = [Int64](repeating: 0, count: Int(NANAHO_RHYTHM_CONSTANT_COUNT))
        let n = out.withUnsafeMutableBufferPointer { nanaho_rhythm_constants($0.baseAddress, $0.count) }
        precondition(n == out.count && rhythmLayoutMatches(out), "nanaho_core rhythm layout mismatch")
        _ = customConstants
        return out
    }()
    /// Forces the one-time layout check; every rhythm entry point runs it first.
    @inline(__always) static func checkRhythmLayout() { _ = rhythmConstants }

    static func timerFontIndex(_ id: String) -> Int {
        var copy = id
        return Int(copy.withUTF8 { nanaho_timer_font_index($0.baseAddress, $0.count) })
    }

    static func timerFontId(_ index: Int) -> String {
        var buf = [UInt8](repeating: 0, count: 16)
        let len = buf.withUnsafeMutableBufferPointer { nanaho_timer_font_id(Int64(index), $0.baseAddress, $0.count) }
        return String(decoding: buf.prefix(len), as: UTF8.self)
    }

    static func sanitizeRgba(_ value: Int64) -> Int64 { nanaho_sanitize_rgba(value) }
    static func sanitizeGroundRgba(_ value: Int64) -> Int64 { nanaho_sanitize_ground_rgba(value) }
    static func sanitizeOpacityPct(_ value: Int64) -> Int64 { nanaho_sanitize_opacity_pct(value) }

    static func resolveLook(surface: UInt8, font: Int, digitRgba: Int64, groundRgba: Int64, opacityPct: Int64,
                            hostDigitRgba: UInt32, hostGroundRgba: UInt32, hostOpacityPct: UInt8) -> NanahoLook {
        var out = NanahoLook()
        nanaho_resolve_look(surface, UInt8(clamping: font), digitRgba, groundRgba, opacityPct,
                            hostDigitRgba, hostGroundRgba, hostOpacityPct, &out)
        return out
    }

    static func contrastX100(_ a: UInt32, _ b: UInt32) -> UInt16 { nanaho_contrast_x100(a, b) }
    static func sanitizeOffsetLayout(_ value: Int64) -> Int64 { nanaho_sanitize_offset_layout(value) }
    static func sanitizeOffsetTags(_ value: Int64) -> Int64 { nanaho_sanitize_offset_tags(value) }
    static func offsetTagsVisible(setting: Int64, offsetCount: Int64, surface: UInt8) -> Bool {
        nanaho_offset_tags_visible(setting, offsetCount, surface)
    }

    /// `[slot, kind, min, max, step, default]` per config field, flat.
    static func rhythmFieldSpecs() -> [Int32] {
        checkRhythmLayout()
        var out = [Int32](repeating: 0, count: Int(NANAHO_RHYTHM_FIELD_SPECS_LEN))
        let n = out.withUnsafeMutableBufferPointer { nanaho_rhythm_field_specs($0.baseAddress, $0.count) }
        precondition(n == out.count, "nanaho_core rhythm field specs layout mismatch")
        return out
    }

    /// The sanitized packed config (`NANAHO_RHYTHM_CONFIG_LEN` slots). The
    /// core decides by the input's length: exactly `NANAHO_RHYTHM_CONFIG_LEN`
    /// with slot 0 = the version is v2, exactly `NANAHO_RHYTHM_V1_CONFIG_LEN`
    /// is a v1 config and migrates, anything else gives the default.
    static func rhythmSanitize(_ config: [Int32]) -> [Int32] {
        checkRhythmLayout()
        var out = [Int32](repeating: 0, count: Int(NANAHO_RHYTHM_CONFIG_LEN))
        let n = config.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer {
                nanaho_rhythm_sanitize_v2(src.baseAddress, src.count, $0.baseAddress, $0.count)
            }
        }
        precondition(n == out.count, "nanaho_core rhythm config layout mismatch")
        return out
    }

    /// Aid bits drawn under `env` (core `drawn_aids`), `| 256` when the
    /// approach circle is drawn.
    static func drawnAids(_ config: [Int32], env: Int32) -> Int32 {
        checkRhythmLayout()
        return config.withUnsafeBufferPointer { nanaho_drawn_aids($0.baseAddress, $0.count, env) }
    }

    /// The flat cue plan at display instant `tMs` into `out`
    /// (`NANAHO_CUE_PLAN_FLAT_LEN` always suffices); returns its full length.
    static func cuePlan(tMs: Int64, battleStartMs: Int64, config: UnsafeBufferPointer<Int32>, env: Int32,
                        out: UnsafeMutableBufferPointer<Int32>) -> Int {
        checkRhythmLayout()
        return nanaho_cue_plan(tMs, battleStartMs, config.baseAddress, config.count, env, out.baseAddress, out.count)
    }

    /// Every element copy's value at `tMs` for the plan of `planTMs` into
    /// `out` (two per segment, `Int32.min` = not drawn;
    /// `NANAHO_CUE_SAMPLE_LEN` always suffices); returns the full count.
    static func cueSample(planTMs: Int64, battleStartMs: Int64, config: UnsafeBufferPointer<Int32>, env: Int32,
                          tMs: Int64, out: UnsafeMutableBufferPointer<Int32>) -> Int {
        checkRhythmLayout()
        return nanaho_cue_sample(planTMs, battleStartMs, config.baseAddress, config.count, env, tMs,
                                 out.baseAddress, out.count)
    }

    /// The next instant at or after `tMs` when something moves in the plan of
    /// `planTMs`: `tMs` while moving, `Int64.max` = never (a later instant is
    /// at most `Int64.max - 1`; at `tMs = Int64.max` "never" reads as moving).
    static func cueNextMotion(planTMs: Int64, battleStartMs: Int64, config: UnsafeBufferPointer<Int32>, env: Int32,
                              tMs: Int64) -> Int64 {
        checkRhythmLayout()
        return nanaho_cue_next_motion(planTMs, battleStartMs, config.baseAddress, config.count, env, tMs)
    }

    /// A typed target (`M:SS` / `MM:SS`): seconds left 1-899, or a negative
    /// `TARGET_ERR_*` code.
    static func parseTarget(_ text: String) -> Int32 {
        checkRhythmLayout()
        var copy = text
        return copy.withUTF8 { nanaho_parse_target($0.baseAddress, $0.count) }
    }

    /// 0 when `seconds` can join `existing`, else a negative `TARGET_ERR_*` code.
    static func targetAddCheck(existing: [Int32], seconds: Int32) -> Int32 {
        checkRhythmLayout()
        return existing.withUnsafeBufferPointer { nanaho_target_add_check($0.baseAddress, $0.count, seconds) }
    }

    /// `[start_cs, end_cs, width_ms, centre_ms, crosses]` of a window pair
    /// after the shared window sanitizer.
    static func windowGeometry(startCs: Int32, endCs: Int32) -> [Int32] {
        checkRhythmLayout()
        var out = [Int32](repeating: 0, count: Int(NANAHO_RHYTHM_WINDOW_LEN))
        out.withUnsafeMutableBufferPointer { nanaho_window_geometry(startCs, endCs, $0.baseAddress) }
        return out
    }
}
