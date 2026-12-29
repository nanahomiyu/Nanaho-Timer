/*
 * C ABI of the Nanaho Timer shared core (core/bindings/c, spec
 * docs/core-contracts.md). Hand-written, no_std, static library; the Swift
 * facade is mobile/apple/AllBTimer/NanahoCore.swift.
 *
 * Every function takes primitives, caller-owned buffers with an explicit
 * length, or byte strings as (pointer, length) - never NUL-terminated. A null
 * pointer with a non-zero length reads as empty. Nothing unwinds. The timer
 * functions allocate nothing and are safe to call from any thread. The sync
 * engine and round clock are malloc'd once by their `_new` and freed by their
 * `_free` (their per-call paths allocate nothing). A `NanahoSyncEngine *` /
 * `NanahoRoundClock *` is an opaque handle (slot, type, generation), never a
 * pointer the core dereferences: a NULL, forged, other-type, freed or
 * double-freed handle is refused (the call returns false / 0 / -1 / 4 and
 * changes nothing), two calls on one object at once run one after the other,
 * and a `_free` waits for a call in progress. NULL from `_new`: out of memory,
 * or more than 128 live objects of that type.
 */
#ifndef NANAHO_CORE_H
#define NANAHO_CORE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define NANAHO_FRAME_OFFSET_CAPACITY 8
#define NANAHO_TEXT_CAPACITY 24
/* Slots written by nanaho_constants. */
#define NANAHO_CONSTANT_COUNT 13

/* One rendered frame (section 7). `text` holds `text_len` ASCII bytes
 * (MM:SS:CC or MM:SS), not NUL-terminated. */
typedef struct NanahoFrame {
    int64_t remaining_ms;
    uint8_t phase; /* 0 WAITING, 1 PREP, 2 BATTLE, 3 DONE */
    uint8_t offset_count;
    uint8_t text_len;
    uint8_t offset_seconds[NANAHO_FRAME_OFFSET_CAPACITY];
    uint8_t text[NANAHO_TEXT_CAPACITY];
} NanahoFrame;

/* The per-frame call: classify `now_ms` against the battle starting at
 * `battle_start_ms`, format the readout and the seconds field of up to
 * NANAHO_FRAME_OFFSET_CAPACITY offsets into `*out`. No-op when `out` is null. */
void nanaho_render_frame(int64_t now_ms, int64_t battle_start_ms, bool show_centiseconds,
                         const int64_t *offsets, size_t offset_count, NanahoFrame *out);

/* [PREP, BATTLE, OFFSET_LIMIT, MAX_OFFSETS, CAL_LIMIT, CAL_STEP,
 * FRAME_OFFSET_CAPACITY, ...FPS_PRESETS(5), FPS_DEFAULT] into `out`; returns the number of
 * slots (NANAHO_CONSTANT_COUNT), writing at most `capacity`. */
size_t nanaho_constants(int64_t *out, size_t capacity);

int64_t nanaho_choose_battle_start_ms(int64_t yesterday_ms, int64_t today_ms,
                                      int64_t tomorrow_ms, int64_t now_ms);
bool nanaho_schedule_needs_refresh(int64_t now_ms, int64_t computed_at_ms,
                                   int64_t battle_start_ms);

/* hour * 60 + minute, or -1 outside the grammar (or not UTF-8). */
int32_t nanaho_parse_battle_time(const uint8_t *text, size_t len);
/* Packed battle time, or -1 hour / -2 minute / -3 meridiem / -4 not UTF-8. */
int32_t nanaho_compose_battle_time(const uint8_t *hour_12, size_t hour_len,
                                   const uint8_t *minute, size_t minute_len,
                                   const uint8_t *meridiem, size_t meridiem_len);
/* Packed next full hour after `local_hour` (taken mod 24). */
int32_t nanaho_default_battle_time(uint8_t local_hour);
/* Canonical `hh:mm AM` of a packed time into `out`; returns its length, 0
 * when out of range or `capacity` is too small (8 bytes suffice). */
size_t nanaho_battle_time_text(int32_t minutes_of_day, uint8_t *out, size_t capacity);

/* Readout of `remaining_ms` into `out`; returns its length, 0 when `capacity`
 * is too small (NANAHO_TEXT_CAPACITY always suffices). */
size_t nanaho_format_timer(int64_t remaining_ms, bool show_centiseconds, uint8_t *out,
                           size_t capacity);
uint8_t nanaho_offset_seconds(int64_t remaining_ms, int64_t offset_ms);

int64_t nanaho_sanitize_calibration_ms(double value);
int64_t nanaho_sanitize_overlay_fps(int64_t value);
bool nanaho_offset_in_range(int64_t offset_ms);
int64_t nanaho_snap_utc_ms_to_centisecond(int64_t utc_ms);
/* Display instant: floor(utc_ns / 1e6) + lead_ms (saturating), snapped. */
int64_t nanaho_display_utc_ms(int64_t utc_ns, int64_t lead_ms);

/* Frame grid (section 9): from a raw synced reading, the calibration lead and
 * the overlay fps, the frame to render now (`render_ms`, already snapped) and
 * the wait until the next frame start (`wait_ns`, at least 1; round up).
 * No-op when `out` is null. */
typedef struct NanahoFrameTick {
    int64_t frame_ms;
    int64_t render_ms;
    int64_t next_frame_ms;
    int64_t wait_ns;
} NanahoFrameTick;
void nanaho_frame_tick(int64_t utc_ns, int64_t lead_ms, int64_t fps, NanahoFrameTick *out);

/* ------------------------------------------------------------ customisation
 * Sections 11-13: appearance, overlay position, rhythm aids. A stored colour,
 * opacity or position axis of -1 (UNSET) means the surface's built-in look /
 * default placement. Colours are 0xRRGGBBAA. Surfaces: 0 overlay,
 * 1 fullscreen, 2 PiP. */
#define NANAHO_RHYTHM_CONFIG_LEN 51
#define NANAHO_RHYTHM_V1_CONFIG_LEN 24
#define NANAHO_RHYTHM_MAX_TARGETS 8
#define NANAHO_RHYTHM_CONSTANT_COUNT 16
#define NANAHO_RHYTHM_FIELD_SPECS_LEN 252 /* 42 fields x 6 */
#define NANAHO_CUE_PLAN_FLAT_LEN 1660     /* 4 + 72 segments x 23 */
#define NANAHO_CUE_SAMPLE_LEN 288         /* 72 segments x 4 copies */
#define NANAHO_RHYTHM_WINDOW_LEN 5
/* Slots written by nanaho_custom_constants. */
#define NANAHO_CUSTOM_CONSTANT_COUNT 23

/* [UNSET, POSITION_SCALE, OUTLINE_BELOW_OPACITY_PCT, CONTRAST_LOW_X100,
 * RHYTHM_CONFIG_LEN, CUE_PLAN_FLAT_LEN, RHYTHM_MAX_TARGETS, FONT_COUNT,
 * ...DIGIT_PRESETS(7), ...GROUND_PRESETS(8)]; returns the count, writing at
 * most `capacity`. */
size_t nanaho_custom_constants(int64_t *out, size_t capacity);

/* Timer face index of a stored id; unknown or not UTF-8 gives 0 (inter). */
uint8_t nanaho_timer_font_index(const uint8_t *id, size_t len);
/* Stored id of a face index into `out`; returns its length, 0 when
 * `capacity` is too small (16 bytes suffice). */
size_t nanaho_timer_font_id(int64_t index, uint8_t *out, size_t capacity);
int64_t nanaho_sanitize_rgba(int64_t value);
int64_t nanaho_sanitize_ground_rgba(int64_t value);
int64_t nanaho_sanitize_opacity_pct(int64_t value);

typedef struct NanahoLook {
    uint32_t digit_rgba;
    uint32_t ground_rgba; /* alpha byte = effective opacity */
    uint16_t contrast_x100;
    uint8_t font;
    uint8_t opacity_pct;
    bool outline;
} NanahoLook;
/* Resolves a stored look against the surface's built-in one. No-op when
 * `out` is null. */
void nanaho_resolve_look(uint8_t surface, uint8_t font, int64_t digit_rgba, int64_t ground_rgba,
                         int64_t opacity_pct, uint32_t host_digit_rgba, uint32_t host_ground_rgba,
                         uint8_t host_opacity_pct, NanahoLook *out);
/* WCAG contrast of two colours' RGB, times 100, rounded half up. */
uint16_t nanaho_contrast_x100(uint32_t a_rgba, uint32_t b_rgba);
int64_t nanaho_sanitize_offset_layout(int64_t value);
int64_t nanaho_sanitize_offset_tags(int64_t value);
bool nanaho_offset_tags_visible(int64_t setting, int64_t offset_count, uint8_t surface);

int64_t nanaho_sanitize_position_axis(int64_t value);
int64_t nanaho_position_from_px(int64_t origin_px, int64_t area_px, int64_t box_px);
int64_t nanaho_position_to_px(int64_t fraction, int64_t area_px, int64_t box_px);
int64_t nanaho_clamp_axis_px(int64_t origin_px, int64_t area_px, int64_t box_px);

/* Rhythm aids v2 (section 13). A config is a packed int32 array of exactly
 * NANAHO_RHYTHM_CONFIG_LEN items with slot 0 = version 2; an array of exactly
 * NANAHO_RHYTHM_V1_CONFIG_LEN items is a v1 config and migrates; any other
 * length or version takes the defaults (`len` is the array's true length).
 * Sanitized on every call. `env` bits: 1 reduced motion, 2 sync void
 * (legacy, ignored: enabled aids always run). The cue plan is flat int32: header [count, wait, flags, never]
 * (never 1: valid until an input changes; never 0: valid for `wait` ms, capped
 * at INT32_MAX, so a far deadline wakes early), then per segment [element,
 * prop, flags, copies, count, period_ms, origin - t, key_count, (at_ms, value,
 * ease) x 5]. */
/* rhythm::CONSTANTS (NANAHO_RHYTHM_CONSTANT_COUNT): [VERSION, CONFIG_LEN,
 * V1_CONFIG_LEN, MAX_TARGETS, PLAN_CAPACITY, PLAN_HEADER_LEN, SEG_HEADER_LEN,
 * SEG_LEN, MAX_KEYS, MAX_COPIES, PLAN_FLAT_LEN, SAMPLE_LEN, ONE_SHOT_LEAD_MS,
 * SAMPLE_NONE, FIELD_SPEC_LEN, FIELD_COUNT]; returns the count, writing at
 * most `capacity`. */
size_t nanaho_rhythm_constants(int64_t *out, size_t capacity);
/* [slot, kind, min, max, step, default] per field; returns the count. */
size_t nanaho_rhythm_field_specs(int32_t *out, size_t capacity);
/* Sanitized config: returns NANAHO_RHYTHM_CONFIG_LEN (the length it needs)
 * and writes all of it into `out` only when `out` is non-null and `capacity`
 * >= NANAHO_RHYTHM_CONFIG_LEN; otherwise writes nothing. (The v1-era
 * nanaho_rhythm_sanitize without a capacity is removed, not reused.) */
size_t nanaho_rhythm_sanitize_v2(const int32_t *config, size_t len, int32_t *out, size_t capacity);
/* The aids drawn under `env` (reduced motion without allow-motion turns the
 * moving aids into the beat pulse): aid bits | 256 when the approach circle is
 * drawn. */
int32_t nanaho_drawn_aids(const int32_t *config, size_t len, int32_t env);
/* The cue plan at display instant `t_ms`, writing at most `capacity` ints
 * (NANAHO_CUE_PLAN_FLAT_LEN always suffices); returns its full length. */
size_t nanaho_cue_plan(int64_t t_ms, int64_t battle_start_ms, const int32_t *config, size_t len,
                       int32_t env, int32_t *out, size_t capacity);
/* Every element copy's value at `t_ms` for the plan of `plan_t_ms` (4 per
 * segment, INT32_MIN = not drawn); returns the full count. */
size_t nanaho_cue_sample(int64_t plan_t_ms, int64_t battle_start_ms, const int32_t *config,
                         size_t len, int32_t env, int64_t t_ms, int32_t *out, size_t capacity);
/* Next instant >= `t_ms` when something moves in the plan of `plan_t_ms`
 * (`t_ms` while moving, INT64_MAX = never; a later instant is at most
 * INT64_MAX - 1, so only at t_ms = INT64_MAX does "never" read as moving). */
int64_t nanaho_cue_next_motion(int64_t plan_t_ms, int64_t battle_start_ms, const int32_t *config,
                               size_t len, int32_t env, int64_t t_ms);
/* A typed target `MM:SS` (UTF-8): seconds left 1-899, or -1 empty, -2 format,
 * -3 seconds field over 59, -4 out of range, -5 duplicate, -6 list full. */
int32_t nanaho_parse_target(const uint8_t *text, size_t len);
int32_t nanaho_target_add_check(const int32_t *existing, size_t len, int32_t seconds);
/* [start_cs, end_cs, width_ms, centre_ms, crosses] of a window pair into
 * `out` (NANAHO_RHYTHM_WINDOW_LEN slots, or null). */
void nanaho_window_geometry(int32_t start_cs, int32_t end_cs, int32_t *out);

/* ------------------------------------------------------------------ time sync
 * Section 10: the sans-IO engine, the NTP codec and the pool tables. Codes:
 * state 0 UNSYNCED, 1 HOLDOVER, 2 GREEN, 3 YELLOW, 4 RED; round kind 0 cold,
 * 1 widen, 2 steady, 3 steady_wide, 4 retry, 5 manual; families 0 auto,
 * 1 cloudflare, 2 cn, 3 hk, 4 mo, 5 jp, 6 tw, 7 my, 8 au, 9 us. */

typedef struct NanahoSyncEngine NanahoSyncEngine;
typedef struct NanahoRoundClock NanahoRoundClock;

/* Copied render model (core ClockModel); read with nanaho_clock_utc_ns. */
typedef struct NanahoClockModel {
    int64_t utc_ref;
    int64_t mono_ref;
    double drift_ppm;
    int64_t slew_start;
    int64_t slew_end;
    int64_t slew_total;
} NanahoClockModel;

typedef struct NanahoSyncStatus {
    uint8_t state;
    double uncertainty_ms;
    double network_bound_ms;
    double drift_bound_ms;
    double drift_ppm;
    double age_ms;
    double last_offset_ms;
} NanahoSyncStatus;

/* One finished round. `kept_mask` bit i = host id i was kept. */
typedef struct NanahoSyncReport {
    uint8_t kind;
    uint8_t family;
    uint8_t accepted;
    uint8_t samples;
    bool persist;
    uint32_t kept_mask;
    int64_t ended;
    NanahoSyncStatus status;
} NanahoSyncReport;

/* kind 0 send (host, token, timeout_ms), 1 round done, 2 wait (until). */
typedef struct NanahoSyncAction {
    uint8_t kind;
    uint8_t host;
    uint32_t token;
    uint32_t timeout_ms;
    int64_t until;
} NanahoSyncAction;

typedef struct NanahoWarmCache {
    double offset_ms;
    double uncertainty_ms;
    double drift_ppm;
    int64_t saved_wall_ms;
} NanahoWarmCache;

/* kind 0 ok (t2, t3, stratum, leap), 1 Kiss-o'-Death (kod_code big-endian,
 * kod_backoff_s), 2 rejected (reject: 1 short .. 9 order). */
typedef struct NanahoNtpReply {
    uint8_t kind;
    uint8_t reject;
    uint8_t stratum;
    uint8_t leap;
    uint32_t kod_code;
    int64_t kod_backoff_s;
    int64_t t2_ns;
    int64_t t3_ns;
} NanahoNtpReply;

/* Name of `code` (kind 0 host, 1 family, 2 round kind, 3 state, 4 reject) into
 * `out`; returns its length, 0 when unknown or too small (32 suffice). */
size_t nanaho_sync_name(uint8_t kind, uint8_t code, uint8_t *out, size_t capacity);
uint8_t nanaho_sync_host_count(void);
uint8_t nanaho_select_pool_by_tz(const uint8_t *tz, size_t len);
/* Family a Sync Region value forces, or -1 (detect, unknown). */
int32_t nanaho_forced_family(const uint8_t *region, size_t len);
/* sizeof of the six structs above, in order; returns 6. */
size_t nanaho_sync_struct_sizes(size_t *out, size_t capacity);

size_t nanaho_sync_request_packet(int64_t t1_wall_ns, uint8_t *out, size_t capacity);
size_t nanaho_sync_encode_timestamp(int64_t utc_ns, uint8_t *out, size_t capacity);
bool nanaho_sync_parse_reply(const uint8_t *bytes, size_t len, int64_t t1_wall_ns,
                             NanahoNtpReply *out);

/* The per-frame read: UTC ns at monotonic `mono` from a copied model. */
int64_t nanaho_clock_utc_ns(const NanahoClockModel *model, int64_t mono);

/* `forced` < 0: no forced region. NULL when out of memory. */
NanahoSyncEngine *nanaho_sync_engine_new(int64_t mono, int64_t wall, int32_t detected,
                                         int32_t forced);
void nanaho_sync_engine_free(NanahoSyncEngine *engine);
bool nanaho_sync_engine_seed(NanahoSyncEngine *engine, const NanahoWarmCache *cache,
                             int64_t mono, int64_t wall);
void nanaho_sync_engine_set_detected(NanahoSyncEngine *engine, int32_t detected);
void nanaho_sync_engine_set_region(NanahoSyncEngine *engine, int32_t detected, int32_t forced);
void nanaho_sync_engine_request_resync(NanahoSyncEngine *engine);
bool nanaho_sync_engine_manual_busy(NanahoSyncEngine *engine);
bool nanaho_sync_engine_poll(NanahoSyncEngine *engine, int64_t now, NanahoSyncAction *out);
/* ReplyOutcome: 0 sample, 1 KoD, 2 rejected, 3 too slow, 4 ignored. */
uint8_t nanaho_sync_engine_on_reply(NanahoSyncEngine *engine, uint32_t token,
                                    const uint8_t *bytes, size_t len, int64_t t1_wall,
                                    int64_t t1_mono, int64_t t4_wall, int64_t t4_mono);
void nanaho_sync_engine_on_no_reply(NanahoSyncEngine *engine, uint32_t token);
/* A detected suspend of slept_ns, noticed at monotonic at_mono (mono_counted: the
 * monotonic clock kept counting; the reading moves on by a sleep it missed); true when
 * it counted as one: HOLDOVER + widened bound, the round in flight abandoned, a manual
 * round queued, and every reply to a request sent before at_mono refused from then on
 * (spec 10.1). */
bool nanaho_sync_engine_on_resume(NanahoSyncEngine *engine, int64_t slept_ns, bool mono_counted,
                                  int64_t at_mono);
bool nanaho_sync_engine_clock(NanahoSyncEngine *engine, NanahoClockModel *out);
bool nanaho_sync_engine_status(NanahoSyncEngine *engine, int64_t mono, NanahoSyncStatus *out);
bool nanaho_sync_engine_last_report(NanahoSyncEngine *engine, NanahoSyncReport *out);
bool nanaho_sync_engine_snapshot(NanahoSyncEngine *engine, int64_t mono, int64_t wall,
                                 NanahoWarmCache *out);

/* Sample-by-sample disciplined clock (vector replay). */
NanahoRoundClock *nanaho_round_clock_new(int64_t mono, int64_t wall);
void nanaho_round_clock_free(NanahoRoundClock *clock);
bool nanaho_round_clock_add_exchange(NanahoRoundClock *clock, uint8_t host, int64_t t1_wall,
                                     int64_t t1_mono, int64_t t2, int64_t t3, int64_t t4_wall,
                                     int64_t t4_mono);
/* accepted | applied << 8, or -1. */
int32_t nanaho_round_clock_end_round(NanahoRoundClock *clock);
bool nanaho_round_clock_on_resume(NanahoRoundClock *clock, int64_t slept_ns, bool mono_counted,
                                  int64_t at_mono);
bool nanaho_round_clock_seed(NanahoRoundClock *clock, const NanahoWarmCache *cache,
                             int64_t mono, int64_t wall);
bool nanaho_round_clock_status(NanahoRoundClock *clock, int64_t mono, NanahoSyncStatus *out);
int64_t nanaho_round_clock_utc_ns(NanahoRoundClock *clock, int64_t mono);

/* ---- Battle practice (docs/core-contracts.md section 14) ------------------
 * Records are the core's flat int64_t slot layouts (event, state, report);
 * every `out` buffer is caller-owned and passed with its capacity (at least the
 * length below); a null or short one is refused before the session is touched. Sessions are
 * generation-checked handles (kind 3): a stale, freed or foreign one is
 * refused, never dereferenced. Elapsed instants are whole ms on the true synced
 * clock since the round started. Practice.swift wraps these. */
#define NANAHO_PRACTICE_CONSTANT_COUNT 16
#define NANAHO_PRACTICE_EVENT_LEN 17
#define NANAHO_PRACTICE_STATE_LEN 16
#define NANAHO_PRACTICE_REPORT_LEN 21
#define NANAHO_PRACTICE_HIST_LEN 52
#define NANAHO_PRACTICE_SANITIZED_LEN 5
#define NANAHO_PRACTICE_RECO_CAPACITY 12 /* 4 x (code, a, b) */

typedef struct NanahoPracticeSession NanahoPracticeSession;

/* One distraction event (kind 0 flash / 1 bloom / 2 shake, start, duration,
 * centre %, bloom size and hue, flash amplitude permille). */
typedef struct NanahoDistractionEvent {
    int32_t kind;
    int32_t at_ms;
    int32_t dur_ms;
    int32_t x_pct;
    int32_t y_pct;
    int32_t size;
    int32_t hue;
    int32_t amp_permille;
} NanahoDistractionEvent;

/* Layout constants (core CONSTANTS order); returns the count, writing at most
 * `capacity`. */
size_t nanaho_practice_constants(int64_t *out, size_t capacity);
/* A new round (config sanitized by the core); null when every slot is taken. */
NanahoPracticeSession *nanaho_practice_new(uint32_t seed, int64_t minutes, bool cooldown,
                                           int64_t start_cs, int64_t end_cs);
void nanaho_practice_free(NanahoPracticeSession *session);
/* One schedule event at `elapsed` (NANAHO_PRACTICE_EVENT_LEN); false for a bad
 * handle or a null / short out. Loop until the kind is idle (0) or finished (3). */
bool nanaho_practice_poll(NanahoPracticeSession *session, int64_t elapsed, int64_t *out,
                          size_t out_len);
/* A card tap (NANAHO_PRACTICE_EVENT_LEN); kind 7 (behind): poll first. */
bool nanaho_practice_tap(NanahoPracticeSession *session, int64_t slot, int64_t elapsed,
                         int64_t *out, size_t out_len);
bool nanaho_practice_state(NanahoPracticeSession *session, int64_t *out, size_t out_len);
bool nanaho_practice_report(NanahoPracticeSession *session, int64_t *report, size_t report_len,
                            int32_t *histogram, size_t hist_len);
int64_t nanaho_practice_remaining_ms(int64_t r0, int64_t elapsed);
int64_t nanaho_practice_battle_start_elapsed(int64_t r0, int64_t elapsed);
bool nanaho_practice_sanitize(int64_t minutes, int64_t start_cs, int64_t end_cs, int64_t *out,
                             size_t out_len);
/* Judged taps more than the histogram range off for `report` (`len` slots, missing ones 0). */
int64_t nanaho_practice_far_off(const int64_t *report, size_t len);
/* Recommendations for `report` (`len` slots) into `out` (NANAHO_PRACTICE_RECO_CAPACITY);
 * returns the count, -1 for a null or short out. Codes 1-11 (spec 14.6): 9 nothing
 * to change, 10 too many calls missed (missed, calls), 11 calibration at its limit
 * (current ms, nudge). */
int32_t nanaho_practice_recommend(const int64_t *report, size_t len, int64_t calibration_ms,
                                  bool highway_on, int64_t highway_approach_ms,
                                  int32_t distraction, int64_t *out, size_t out_len);
int32_t nanaho_practice_card_element(int32_t kind);
bool nanaho_practice_card_has_effect(int32_t kind);
size_t nanaho_distraction_capacity(int32_t level, int64_t session_ms);
/* The plan into `out` (`capacity` events); the count, or -1 when `out` is null
 * or `capacity` < nanaho_distraction_capacity(level, session_ms); 0 without touching
 * `out` when that capacity is 0 (level off, or a duration outside 1..900000 ms). */
int64_t nanaho_distraction_plan(uint32_t seed, int32_t level, int64_t session_ms,
                                NanahoDistractionEvent *out, size_t capacity);

#ifdef __cplusplus
}
#endif

#endif /* NANAHO_CORE_H */
