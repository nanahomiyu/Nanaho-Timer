# Core contracts: the canonical timer rules

Status: canonical since v2.0.0. This file is the spec; `core/crates/nanaho_core` is its
only implementation, and the golden vectors in `core/vectors/timer.json` pin it on every
host. When a rule here changes, change the Rust core, regenerate the vectors
(`core/scripts/gen_vectors.sh`), and every host picks the change up through its binding.
No host re-implements any rule below.

Hosts keep only what needs the operating system: reading the clock, the time-zone
database, persistence, and UI.

## 1. Units

- Every instant crossing into the core is an integer count of **UTC milliseconds** since
  the Unix epoch (`i64`). A host with a finer clock floors to ms before calling in
  (Rust desktop host: `raw_ns.div_euclid(1_000_000)`; JS: `Math.floor`), so no host
  flips a phase boundary 1 ms early relative to ms-resolution hosts.
- Durations are integer ms. JavaScript passes `number` (exact for every instant up to
  year 287,396).

## 2. Battle time text

The battle time is a daily local wall-clock time, stored as canonical text
`hh:mm AM` / `hh:mm PM` (two-digit 12-hour hour, two-digit minute, one ASCII space,
upper-case meridiem).

Accepted grammar (`parse_battle_time`). Leading and trailing ASCII whitespace is
ignored, and letters are matched case-insensitively:

```
input     = clock [ WS+ meridiem ]
clock     = hour ":" minute [ ":" second ]
hour      = 1*2DIGIT        ; 0-23 without a meridiem, 1-12 with one
minute    = 1*2DIGIT        ; 0-59
second    = 1*2DIGIT        ; 0-59, accepted and dropped
meridiem  = "AM" / "PM"
WS        = SP / HTAB / LF / VT / FF / CR
```

Anything else is an error: empty text, `8:00PM` (no separator), `8.00`, `007:00`,
`24:00`, `13:00 PM`, `8:00 p.m.`, a 60th second. This matches the set previous desktop
releases accepted in practice (so stored desktop configs are unaffected).
Before this rule, Kotlin rejected `8:00 pm`, `12:30<TAB>pm` and every seconds form and
did not reject `24:00`, Swift accepted a different subset and silently replaced invalid
text with "next full hour", and the browser app silently used 20:00.

Errors are returned to the host, never replaced inside the core. Host policy:

- live UI input: the pickers only compose valid text (`compose_battle_time`);
  anything else is rejected with the existing error message;
- persisted text (settings load, a re-delivered Intent): the grammar first; text it
  rejects goes through that host's 1.2.x migration parser so every string a previous
  release stored or accepted keeps its wall time (for example `08:00\u202fPM` normalized
  to ASCII space by `migrate_battle_time` in `desktop/src-tauri/src/schedule.rs`, `24:00`
  read as midnight by Kotlin's `java.time` SMART resolver); only text no release accepted
  is replaced by the default battle time below. The fallback is per field: a bad battle
  time never resets any other setting.

`default_battle_time(local_hour)` = the next full hour on the local wall clock:
`((local_hour + 1) mod 24):00`.

`compose_battle_time(hour_12, minute, meridiem)`: hour 1-12, minute 0-59,
meridiem AM/PM (case-insensitive, trimmed); returns canonical text.

## 3. Which battle is live (rollover)

Let `T` be the selected wall time, `D` the local calendar date of `now` in the user's
zone.

1. **Host resolves three candidates** with its own time-zone database: the instants of
   wall time `T` on local dates `D - 1`, `D` and `D + 1`. Each date is combined with `T`
   independently (never "today's instant plus 24 h" or `plusDays` on an instant).
   - Wall time inside a spring-forward gap: interpret it with the UTC offset in force
     *before* the gap, which moves it forward by the gap length (02:30 in a 02:00-03:00
     gap becomes 03:30). This is Jiff's `.compatible()` (`desktop/src-tauri/src/schedule.rs`),
     `java.time`'s `atZone`, ECMAScript `new Date(y, m, d, h, min)` and Foundation's default.
   - Wall time inside a fall-back overlap: the **earlier** instant (first occurrence).
2. **Core chooses** (`choose_battle_start_ms`): the earliest candidate whose battle
   window has not ended, i.e. the first `c` with `now_ms <= c + 900_000`. Comparisons
   are on UTC instants, never on wall time.
3. **Unrepresentable candidates.** A candidate the host cannot express as `i64` UTC ms
   (near the ends of the range) is passed as the sentinel `i64::MIN` or `i64::MAX`
   (a non-finite value in the browser). The chooser never picks a sentinel: no real
   candidate equals one (both end in a non-zero millisecond, candidates are whole
   seconds), and treating a clamped instant as a battle start invented a live battle
   (Android at `Long.MIN_VALUE + 10_000`: BATTLE, 890,000 ms left, while the real
   battle was hours away). When no representable candidate qualifies, the result is
   tomorrow's candidate if it is representable, else "no battle": `i64::MIN` (reads
   DONE, 0) when `now_ms >= i64::MIN + 900_000`, otherwise `i64::MAX` (reads WAITING).
   Never PREP or BATTLE.

Why three candidates: a battle that starts between 23:46 and 23:59 ends after midnight.
With only "today" and "tomorrow", every host showed about 23 h 45 min of WAITING for
the first minutes after midnight while the battle was still running. Yesterday's
candidate fixes that.

Bugs this rule fixes (each reproduced on the pre-core code; see section 8):

| Case | Old behaviour | Canonical |
|---|---|---|
| UTC, battle `11:50 PM`, now 00:02 next day | all hosts: WAITING 85,500,000 ms | BATTLE 180,000 ms |
| Los Angeles 2026-03-08, battle `02:30 AM` (in the gap), now 03:00 PDT | pre-core desktop host: WAITING 84,420,000 ms (wall-time compare said today's battle was over) | WAITING 1,620,000 ms (battle at 03:30 PDT) |
| Los Angeles 2026-03-08 03:50 PDT, same battle time | Kotlin / Swift: next battle 2026-03-09 03:30 PDT, one hour late (`plusDays` on the gap-shifted instant) | 2026-03-09 02:30 PDT |
| Browser app at exactly `battleEnd` | rolled to tomorrow (`>=`) | today, DONE (`<=` end is still today) |

**Caching.** A chosen start `S` computed at `t0` stays correct for every `now` in
`[t0, S + 900_000]` (earlier candidates had already ended at `t0`, and `S` has not).
Hosts may cache `S` and must recompute when `now` leaves that window, or when the
battle time or zone changes (`schedule_needs_refresh(now, computed_at, S)`). A sentinel
`S` ("no battle", rule 3) is never cached: its end saturates, so the window would never
close.

**Which clock is `now`.** Every surface chooses with the calibrated clock, the one the
user sees, and compares the kept choice with it too (`computedAtUtcMs` is that
instant). A raw choice let the shown clock sit past the end, or a second short of it,
beside the other battle. The zone's offset, and with it the label, is read at the raw
disciplined clock: calibration nudges the picture, not the time of day a zone changes
at. An order's stamp is raw as well, with the battle chosen by the raw clock.

## 4. Phases

With `S` the chosen battle start:

| `now` | Phase | `remaining_ms` |
|---|---|---|
| `now < S - 180_000` | `WAITING` | `S - 180_000 - now` |
| `S - 180_000 <= now < S` | `PREP` | `S - now` |
| `S <= now < S + 900_000` | `BATTLE` | `S + 900_000 - now` |
| `now >= S + 900_000` | `DONE` | `0` |

Phase codes across the FFI: `0 WAITING`, `1 PREP`, `2 BATTLE`, `3 DONE`. (Kotlin's enum
value was historically called `FINISHED`; it maps to `DONE`.)

## 5. Display formatting

- Main readout: `cs = max(floor((remaining_ms + 5) / 10), 0)`; minutes `cs / 6000`
  (at least two digits, **grows without limit**: `240:00:00`), seconds
  `(cs mod 6000) / 100`, centiseconds `cs mod 100`. `MM:SS:CC`, or `MM:SS` when the
  show-ms toggle is off (the same minutes and seconds, the `:CC` pair dropped).
- Offset readout (advanced mode): `x = remaining_ms - offset_ms`; `x <= 0` gives `00`;
  otherwise the seconds field of `x` under the same snap, two digits. The core returns
  the number 0-59; hosts map it to `"00"`..`"59"`.
- Calibration is applied by the host clock to `now` before the core sees it (unchanged).
- `snap_utc_ms_to_centisecond(ms) = floor((ms + 5) / 10) * 10`.
- `display_utc_ms(utc_ns, lead_ms) = snap_utc_ms_to_centisecond(floor(utc_ns / 1e6) +
  lead_ms)`: the render clock's display instant from a raw nanosecond reading and the
  calibration lead. Every host floors finer-than-ms readings (never truncates toward
  zero), so a reading of -6 ms shows -10 everywhere.

## 6. Settings rules carried by the core

| Rule | Function | Behaviour |
|---|---|---|
| Calibration | `sanitize_calibration_ms(f64)` | non-finite gives 0; snap to 5 ms, half away from zero; clamp to plus or minus 1,000. Hosts pass the raw value as a double, so `Long.MIN_VALUE` / `Int64.min` no longer overflow (the earlier Kotlin port returned the wrong sign there and the Swift port trapped). |
| Overlay fps | `sanitize_overlay_fps(i64)` | 10/15/30/60/120 are kept; anything else, 0 (the 1.2.x "smooth" value, removed in v2.0.0) included, gives `OVERLAY_FPS_DEFAULT = 10` |
| Offsets | `offset_in_range(ms)`, `MAX_OFFSETS = 6` (2 before v2.0.0), `OFFSET_MS_LIMIT = 3_600_000` | hosts keep their own type coercion, then keep in-range values, first `MAX_OFFSETS`; a 0-2 entry list from 1.2.x loads unchanged. Every setup screen and every live surface supports all six offsets |

## 7. Per-frame call shape and host bindings

One coarse call per rendered frame: `render_frame(now_ms, battle_start_ms, show_ms,
offsets)` classifies once and fills a fixed-size, allocation-free `Frame`
(`phase`, `remaining_ms`, the ASCII readout bytes, one seconds value per offset, up to
`FRAME_OFFSET_CAPACITY = 8`). Each host calls it without per-frame heap allocation
except the host string the UI needs when the text changes:

- **Desktop Rust host** (`desktop/src-tauri`): links `nanaho_core` directly as a Cargo
  path dependency (zero FFI overhead).
- **WebView / browser UI** (`core/bindings/wasm`, `nanaho_wasm`, built by
  `packages/shared/scripts/build-core.mjs` into `ui/src/lib/core/generated/`): exposes
  `FrameRenderer`, `CueTrack`, appearance/rhythm/settings helpers, and **`ClockModel`**
  (`new ClockModel(utc_ref, mono_ref, drift_ppm, slew_start, slew_end, slew_total)` and
  `utcNs(mono_ns)` over `i64` / JS `BigInt`, `+331 B` gzipped). The desktop WebView
  pages (`ui/src/desktop/desktopClock.ts`) project the Rust host's disciplined clock
  synchronously across drift and mid-slew curves through this `ClockModel` export
  without per-frame IPC.
- **Android** (`core/bindings/jni`): JNI into caller-owned primitive arrays.
- **Apple** (`core/bindings/c`): `no_std` C ABI (`nanaho_render_frame` into a
  caller-owned `NanahoFrame`).

A host that needs only one offset's seconds field (a setup-screen preview) has a
primitive call for it (no buffer).

## 8. Golden vectors

`core/vectors/timer.json` is generated by `core/tools/gen_vectors` (the Rust core for
every expected output, `chrono-tz` only to turn `(zone, date, wall time)` into the three
candidate instants with the section 3 gap/overlap rule). DST cases are pinned to
historical transitions (2024-2026: Los Angeles, London, St John's, Lord Howe's 30 min
shift, plus Shanghai, Tokyo, Kolkata, UTC). Families:

- `parse`, `format_timer`, `format_offset`, `calibration`, `fps`, `snap`, `choose`
  (core only);
- `candidates`: `(zone, local date, wall time) -> UTC ms`, replayed by each host's
  native tz resolver;
- `schedule`: `(zone, battle_time, now_ms) -> (battle_start_ms, phase, remaining_ms,
  display)`, replayed end to end through each host's public wrapper.
- `grid`: `(utc_ms, sub_ms_ns, lead_ms, fps) -> (frame_ms, render_ms, next_frame_ms,
  wait_ns)` (section 9; the nanosecond reading is split so JavaScript stays exact);
- `grid_scenario`: one scripted scheduler run (late and early wakes, a backward
  re-anchor step, a forward jump, a calibration edit, rates 10/15/30/60/120) with
  the text and offset seconds each wake shows, replayed through each host's own
  scheduler step.

`core/vectors/custom.json` (same generator) pins sections 6 and 11-13: `constants` and
`names` (every code, slot and flag, so hosts read indices from the vectors),
`offsets6` (one frame, six offsets), `fonts`, `rgba`, `opacity`, `look`, `contrast`,
`offset_tags`, `offset_layout`, `position`, `position_pairs`, `rhythm_sanitize` (v2
and v1 configs -> sanitized v2 + window geometry), `rhythm_configs`, `cue_plan`
(`config, env, t -> flat plan`), `cue_sample` (`config, env, plan_t, t -> values`),
`cue_motion` (`config, env, plan_t, t -> moving, next`), `cue_wide_plan` /
`cue_wide_sample` / `cue_wide_motion` (the same with a per-row battle start, instants as
decimal strings: finite deadlines past `i32::MAX` ms, battles next to `i64::MIN` /
`i64::MAX`, a next motion at -1 ms; `next` is `next - t`; the browser runs the rows whose
instants are exact JS numbers), `target_parse`, `target_add` and `window`. The WASM binding leaves out the position rules (Android only).

`core/vectors/practice.json` (same generator) pins section 14: the practice PRNG, card
kinds, config sanitizing, the practice clock, scripted rounds poll by poll and tap by tap,
reports, recommendations and distraction plans.

Every host replays them through its binding (or direct Rust dependency in
`desktop/src-tauri`).

## 9. Frame grid (when a live surface wakes, what it renders)

Every live timer surface (Windows WebView overlay, browser-app overlay, Android overlay
and fullscreen, iOS PiP card and fullscreen, macOS floating overlay, the setup screens'
live text) wakes on one grid, so every device on every rate changes the same digit at
the same true instant.

- **Display clock.** `display = utc_ns + lead_ms * 1e6` (the synced clock plus the
  manual-calibration lead), floored to ms for the grid.
- **Grid second.** Each grid second starts `GRID_PHASE_MS = 5` ms past a whole UTC
  second of the display clock: the instant the section 5 nearest-centisecond display
  `floor((ms + 5) / 10)` flips its seconds field. The display rule itself is
  unchanged (nearest centisecond, `(remaining_ms + 5) // 10`).
- **Rate.** `grid_rate_hz(fps)`: fps 1-99 run their own grid; the 120 preset
  (anything >= 100) and anything invalid (0 included) run the centisecond grid,
  `GRID_MAX_HZ = 100` (the readout cannot change faster).
- **Frame starts.** `second_start + floor(j * 1000 / rate)` for `j = 0..rate-1`
  (15 fps: 0, 66, 133, ... ms). The frame containing offset `into` (0-999) into the
  grid second is `j = floor(((into + 1) * rate - 1) / 1000)`. Every preset's first
  frame is the seconds flip, so 10/15/30/60/120 all contain the second boundary.
- **Per wake.** `frame_tick(utc_ns, lead_ms, fps) -> {frame_ms, render_ms,
  next_frame_ms, wait_ns}`. The host renders `render_ms = snap(frame_ms)` (the frame's
  own instant, never the instant it woke at, so a late or early wake inside the frame
  shows the same text on every device) and sleeps `wait_ns = next_frame_ms * 1e6 -
  display_ns`, clamped to `[1, 1e9]`, rounded UP to its timer's unit (ms-resolution
  hosts take the ceiling; Apple's timers take ns). The wait counts from the clock
  read, not from the end of the render: a host that arms its timer after rendering
  subtracts the time spent since the read (or arms the absolute deadline), so
  render time never shifts the grid. The core computes `wait_ns` from the whole-ms
  distance and the sub-ms remainder, exact even where the deadline in ns would not
  fit an i64.
- **No smooth.** Every surface runs a preset on this grid; there is no native-cadence
  (rAF) mode on any platform since v2.0.0. 120 fps is the centisecond grid.
- **Re-alignment.** A sleeping loop re-ticks at once (cancel the pending wake, call
  `frame_tick` again) when the display clock may have moved under it: a sync round
  that steps or re-anchors the clock, a calibration edit, a frame-rate change, and
  (desktop / browser) becoming visible. On desktop (`desktop/src-tauri` +
  `ui/src/desktop/desktopClock.ts`), the Rust host pushes the Tauri wire event
  `clock-changed` (`ClockChange` revision counters) whenever a sync round updates
  the clock model; `tauriBridge.ts` dispatches `clockChanged` in the renderer,
  prompting each visible window to fetch `ClockModelSnapshot` (`get_clock_model`),
  rebuild its WASM `ClockModel`, and realign its frame loops; in the browser each
  anchor change pushes `clockChanged` (never the status heartbeat), dropping any
  sampling round that started before the push. After an app resume or wake from sleep, the
  next wake is at most one frame period away (`wait_ns` is capped at one second and
  each wake re-reads the clock), so a loop is back on the grid within one frame.

Known exception (documented, not a bug): the one-centisecond display state at each
phase boundary (`03:00:00` at PREP start, `15:00:00` at BATTLE start: the display
instant that snaps to the boundary itself) is visible only on the centisecond grid. A
capped grid's frame at the boundary second renders `boundary + 10`, so it steps from
the last frame before it (`00:00:09` at 10 fps) straight to `02:59:99` / `14:59:99`.
Every other seconds-field change lands on the same instant at every rate.

Cosmetic note: at 10 fps the frames render at `.005, .105, ...` past the second, so the
`:CC` field of a counting-down readout always ends in 9 (`00:41:89`, `00:41:79`, ...).

## 10. Time sync (NTP)

Status: canonical since v2.0.0. The NTP codec, the sample filter, the
disciplined clock and the sync policy live in `nanaho_core::sync`. Hosts keep only I/O:
DNS, UDP send / receive with their timestamps, monotonic and wall-clock reads,
persistence of the warm-start cache, lifecycle events and UI. The browser app feeds
HTTPS samples into the same filter and clock (10.9). Traces: `core/vectors/sync.json`.

### 10.1 Units and host readings

- Every instant crossing into the core is an `i64` nanosecond count: **wall** = the
  host's UTC wall clock (Unix epoch), **mono** = a monotonic clock that keeps counting
  through device sleep where the platform has one (Android `elapsedRealtimeNanos`,
  Apple `mach_continuous_time`, desktop Rust `desktop/src-tauri/src/time_source.rs`:
  `CLOCK_BOOTTIME` on Linux, `QueryPerformanceCounter` on Windows,
  `CLOCK_MONOTONIC_RAW` via `clock_gettime_nsec_np` on macOS; the browser has only
  `performance.now()`). The core never reads a clock.
- A probe is stamped twice: `(t1_wall, t1_mono)` immediately before the send and
  `(t4_wall, t4_mono)` immediately after the reply arrives. The core takes the local
  interval from the monotonic pair: the reply's wall stamp is `t1_wall + max(t4_mono -
  t1_mono, 0)`, so a wall-clock step inside one exchange cannot bend the sample.
  `t4_wall` still crosses the FFI and is ignored.
- Suspend / resume: every host measures a suspend itself and calls
  `on_resume(slept_ns, mono_counted, at_mono)` as soon as it sees one, before the
  engine plans its next Send and before any queued reply reaches it; `at_mono` is the
  monotonic reading of the check that saw the wake. The measure is a sleep-inclusive clock against one that stops in sleep
  (Android `elapsedRealtimeNanos` vs `uptimeMillis`; Apple `mach_continuous_time` vs
  `mach_absolute_time`; desktop `time_source.rs`: `CLOCK_BOOTTIME` vs `CLOCK_MONOTONIC`
  on Linux, `QueryPerformanceCounter` vs `QueryUnbiasedInterruptTime` on Windows,
  `CLOCK_MONOTONIC_RAW` vs `CLOCK_UPTIME_RAW` on macOS), which gives `mono_counted =
  true`, or the wall clock outrunning a monotonic clock that stopped (desktop without
  an awake clock, browser: between two 2 s heartbeats), which gives `mono_counted =
  false`. The two clocks of one check are read bracketed (the reference clock, the
  engine clock, the reference clock again) and the check is retried when the
  brackets are more than 50 ms apart, so a preemption between the reads is never
  reported as a sleep; with an awake clock the wall clock is not consulted (an OS
  clock edit is not a suspend). The driver checks before every poll and before it
  hands queued replies to the engine, and the OS resume events (screen on,
  foreground, system wake) wake the driver so the check runs at once. A gap under
  `RESUME_MIN_NS` (1 s, inclusive at 1 s) is scheduling noise and is ignored. The
  core then (a) reads
  `HOLDOVER` until the next observation, with the bound widened by `50 ppm x slept`
  when mono counted the sleep (an unobserved interval) or by the whole sleep when it
  did not. A sleep mono missed also moves the reading on by `slept_ns` there and then
  (before the first observation too), as a counted one does by itself: offline, the
  browser used to count down a battle long over. Drift points from before it are dropped.
  A device clock set forward by hand looks the same to a host without an awake clock
  (the page can be visible and its timers on time in both), so the reading is then ahead
  by that step until the recovery round. That is rarer than a sleep, ends with the next
  round, and the bound covers it; one set back is never a sleep and moves nothing; (b) refuses every exchange sent at
  or before the **resume boundary** (below; `on_reply` reads `Ignored`,
  `RoundClock::add_exchange` false): a reply that was in flight across the sleep, or
  captured before it and submitted after, carries an offset from before the sleep and
  must not clear the bound; only an exchange sent after the wake ends the HOLDOVER;
  (c) abandons the round in flight without a report (its samples straddle the sleep);
  and (d) runs exactly one recovery round, a manual one, next: it supersedes the
  retry or widen the abandoned round would have planned, and the cold round too when
  the resume lands before or during it (the cold start is then over: a cold round
  whose samples straddle a sleep says nothing about the zone family). An app that
  was only backgrounded while the device stayed awake measures no suspend; on resume
  it still re-syncs when the status is HOLDOVER (last observation more than 60 s old).
- **Resume boundary** (one rule, enforced only in the core: `clock::before_resume`,
  used by `SyncEngine::on_reply`, `SyncEngine::poll`, `RoundClock::add_exchange` and
  the browser's `BrowserClock`). The boundary is the largest `at_mono` of every
  `on_resume` the clock accepted, on the **mono** clock (the same clock as `t1_mono`;
  the wall clock never takes part). An exchange is refused when `t1_mono <= boundary`
  (inclusive: a request stamped at the very reading that saw the wake is refused, the
  tie goes to refusal) and kept only when `t1_mono > boundary`. The engine never hands
  out a Send that could tie it: `poll(now)` with `now <= boundary` returns `Wait {
  until: boundary + 1 }`, so the first Send after a wake carries a stamp strictly past
  the boundary. A later resume only raises the boundary: a smaller `at_mono` (from a
  check that raced another) leaves it where it is. Hosts have one obligation: report a
  resume before delivering anything stamped after it (the driver's check before each
  poll and before queued replies). After that, no order of replies, resumes and
  polls can land a pre-boundary exchange.

### 10.2 Packets (untrusted bytes)

Request: 48 bytes, byte 0 = `0x23` (LI 0, version 4, mode 3), transmit timestamp
(bytes 40-47) = `t1_wall` in NTP format (seconds since 1900 modulo 2^32, fraction =
`floor(ns * 2^32 / 1e9)`), everything else zero. Built at the moment of each send
attempt (`request_packet(t1_wall)`).

One engine `Send` puts at most one datagram on the wire, so the courtesy limits of
10.6 hold for what actually leaves the device. Hosts cache resolved addresses per host
name, start at the address that last answered, and fall through to the next address
only when nothing left the machine (no socket or no path for that address, the send
failed locally); a fresh stamp and request are built for that attempt. A Send that went
out and got no answer moves the host's next Send to an address not yet tried since the
last answer, of the other family first (a black-holed IPv6 route recovers on IPv4 one
Send later, and with `[v6-A, v6-B, v4-C]` and only B reachable, B gets its turn). A
local failure spends its address for the cycle too, and every attempt skips spent
addresses (with `[v4 failing locally, v6-A silent, v6-B reachable]` the next Send goes
to B). The addresses are
resolved again once every one of them is spent since the last answer, or when a Send
found none it could send on (a network change left the cached addresses without a
route). A Send whose datagram cannot leave within `LATE_SEND_NS` (500 ms) of the poll
(slow DNS, a busy probe pool, a slow socket call, a flow not ready) is reported with
`on_no_reply` instead of being sent late, and keeps the addresses. The check is made
on the `t1_mono` stamp handed to the send, after the socket call, the `t1_wall` read
and the packet, on every fallback attempt.

A reply is checked in this order; the first failing check names the rejection:

| Check | Rejection |
|---|---|
| at least 48 bytes (extension fields / MAC beyond 48 are ignored) | `short` |
| originate (bytes 24-31) equals the request's transmit field bit for bit | `origin` |
| mode (byte 0 bits 0-2) is 4 (server) | `mode` |
| version (bits 3-5) is 3 or 4 | `version` |
| stratum 0: Kiss-o'-Death, code = bytes 12-15 | `kod` (backoff, 10.6) |
| LI (bits 6-7) is not 3 (alarm: server unsynchronized) | `unsynchronized` |
| stratum is 1-15 | `stratum` |
| receive and transmit timestamps are non-zero | `zero_timestamp` |
| transmit >= receive (a sample from any transport is held to it too, 10.3) | `order` |

The origin check runs before the KoD check, so a spoofed KoD cannot back a server off.
NTP timestamps are mapped to Unix ns in the era nearest to `t1_wall` (RFC 5905
section 6), so replies after 2036-02-07 decode correctly. `offset = ((t2 - t1) + (t3 -
t4)) / 2` and `delay = max((t4 - t1) - (t3 - t2), 0)` are computed in i64 ns with the
halving floored; each difference is halved before the sum, so it cannot overflow. A
sample whose server time is further from the local clock than an i64 can tell is dropped,
never saturated into an offset, and so is one with `t3 < t2`. A sample whose server dwell `t3 - t2` is not below the local round trip
`t4 - t1` is dropped (not causal: its delay would clamp to 0 and outweigh every honest
sample; the browser drops such a dwell too, 10.9), and so is one with `delay > 200 ms`
(`HARD_MAX_DELAY_NS = 200_000_000`).

Every host validates mode, version, LI, stratum 1-15, non-zero timestamps, and RFC 5905
era mapping through this single parser so replies after 2036-02-07 decode identically on
every platform.

### 10.3 Sample filter (one round)

A round is every sample of one burst plan (10.5). Only the current round counts: no
sample from a previous round is reused (a cross-round history moves the clock the wrong
way after an OS wall-clock step, lags after a sleep, and reports HOLDOVER on healthy
60 s rounds).

1. Each valid sample becomes a monotonic-anchored reading: true UTC at `t4_mono` is
   `t4_wall + offset`. Readings are compared at one instant `M` (the latest `t4_mono`
   of the round) as `u_i = t4_wall_i + offset_i + (M - t4_mono_i)`, so a wall-clock
   step inside the round cannot move the answer.
2. Per server (servers in pool order, samples in arrival order, ties to the earlier):
   the three lowest-delay samples, weights `1 / max(delay_ms, 1)^2`; server reading =
   weighted mean of `u_i`; server bound = `max(best delay / 2, MAD of the kept
   readings, 1 ms)`. An honest reading is within `delay / 2` of the truth, so two
   honest ones are at most `reach = (delay_x + delay_y) / 2` apart:
   - Of three samples, two *agree* when they are at most `max(reach, 8 ms)` apart. When
     exactly one pair agrees, the third sample is dropped.
   - When two kept readings are still further apart than their reach, one of them is
     wrong and nothing says which: the bound also covers the kept reading furthest from
     the server reading.

   So one bad reply of three no longer moves the reading by tens of ms under a GREEN
   bound, and a slow reply is no evidence against a fast one: on honest networks every
   round reads the same as without the rule. **Limits**: a fast wrong reply between two
   slow honest ones, within their reach, looks exactly like a good reply between two
   delayed ones (it can pass the bound by at most the slower honest half-delay twice);
   and when losses or the 200 ms cap leave the bad reply alone or with one other that it
   agrees with, there is nothing to outvote it.
3. Falseticker rejection across servers: median and MAD of the server readings, drop
   every server further than `max(3 * MAD, 8 ms)` from the median (if that drops all,
   keep all).
4. Round reading = mean of the kept readings weighted `1 / max(bound, 1)^2`; network
   bound = `max(median of kept bounds, largest |kept reading - round reading|)`;
   `accepted` = number of kept servers. The observation also carries `carry` = how far
   its samples were carried to `M`, weighted as the reading is (within a server by the
   sample weights, across kept servers by the server weights). The carry in step 1 has
   no drift term, so on a host clock running `D` ppm the reading is off by `D * carry`,
   while `(M - carry, U - carry)` lies on the true line (linear in `D`, the weights sum
   to one); 10.4 uses both.
5. Zero valid samples: the round has no observation, `accepted = 0`, the clock is not
   touched.

### 10.4 Disciplined clock

`utc(mono) = utc_ref + (mono - mono_ref) * (1 + drift_ppm / 1e6) + slew(mono)`; the
render path reads a small copyable model (refs, drift, slew), never the engine. The
drift and slew terms are summed before their one truncation to whole ns, so between
corrections the reading never goes back (each moves well under 1 ns per ns; two
separate truncations could drop 1 ns on the same step).

- An observation `(M, U)` with `M < mono_ref` is ignored (a late round).
- Otherwise re-anchor at `M` (`utc_ref = utc(M)`, slew folded in), residual `r = U -
  utc_ref`:
  `|r| <= 4 ms` slews over 750 ms; `|r| <= 50 ms` slews over `clamp(|r| / 4 ms * 1 s,
  1 s, 10 s)`; larger residuals step at once **and clear the drift history**
  (a step means the model was wrong: sleep, an OS clock step, the first sync).
- Drift = least-squares slope of the last 32 `(M, U)` points, `(slope - 1) * 1e6`,
  clamped to +-200 ppm.
- Rate evidence (bound only, never the correction): each live observation gives the
  point `P = (M - carry, U - carry)` and its network bound. The first one is the anchor;
  a later one at least `RATE_BASELINE_NS` (10 s) of monotonic time past the anchor
  measures `measured = ((U' - U0) - (M' - M0)) / (M' - M0) * 1e6` and `tolerance =
  (bound' + bound0) / (M' - M0) * 1e6` (ppm), then becomes the anchor; a closer one
  leaves the anchor where it is (a Re-sync tap cannot measure noise as drift). A
  measurement with `|measured| > 200` can become evidence; one inside the clamp clears
  it. Evidence needs this and the previous measurement both outside the clamp on the
  same side: a drift repeats, while one offset jump or outlier between rounds (a path
  change, a missed sub-second pause) reads outside once, then inside or on the other
  side (a 30 ms jump would otherwise widen an in-clamp clock's bound). The points come
  from the observations alone, so a step, which clears the drift history, does not
  lose the rate. A reported suspend (10.1) clears the anchor, keeps the evidence and
  the last measurement; neither is part of the warm cache.
- Status at `mono`: `UNSYNCED` before the first observation; `HOLDOVER` when the last
  observation is more than 60 s old or a suspend was reported since it (10.1); else by
  `uncertainty = network_bound + drift_bound + |slew not yet applied| + resume bound +
  4.1667 (presentation, 120 Hz) + 0.6 (scheduler)`, with `drift_bound = |drift_ppm| *
  age_ms / 1e6`, or with rate evidence the larger of that and `((|measured - drift_ppm|
  + tolerance) * age_ms + (|measured| + tolerance) * carry_ms) / 1e6` (the drift the
  model leaves uncorrected over the age, plus the clock's whole drift over the last
  observation's carry): `GREEN <= 12`,
  `YELLOW <= 25`, `RED` above. Labels and thresholds are unchanged from 1.2.x. The
  reported bound covers the slew still to land: while the reading converges on an
  observation it is that far from it (a 45 ms correction used to read GREEN +-5.77 ms
  at its start). Hosts that publish the status per round publish it again when the
  slew lands (`slew_end` of the model). The rate evidence keeps the bound true on a
  host clock outside the clamp (for example, a drifting VM monotonic clock at +34,760 ppm steps
  about 0.5 s every 15 s round, so the drift history never survives; without the
  evidence it would read DEGRADED +-60-70 ms while 0.5 s off). For any drift up to +-50,000
  ppm, honest servers and any round schedule: if every observation is within its
  network bound, `|measured - D| <= tolerance`, so the term covers `|D - drift_ppm| *
  age` and the `D * carry` the observation carries.
  A clock inside the clamp has no evidence and keeps the bound it always had. **Gap**:
  until two agreeing measurements (three live observations, each pair at least 10 s
  apart, after start: about 30 s on the 15 s ladder) nothing can know the rate, and the
  bound is the model's; the evidence then holds across resumes and steps. Noise that
  makes two consecutive pairs read outside on the same side (each observation off by
  more than 200 ppm x 10 s) widens an in-clamp clock's bound until the next
  measurement: two observations cannot tell that from a drift.
  **Limit (a rate that changes)**: the bound is true only while the host clock's rate
  varies by at most `(PRESENTATION_BOUND_MS + SCHEDULER_BOUND_MS) / HOLDOVER_AFTER_MS`
  = 4.77 ms / 60 s = 79 ppm over the span the estimate rests on (the 32-point drift
  history and the last two measurements). No rule that leaves an in-clamp clock alone
  can do better: a rate that jumps right after a round has a steady clock's history
  until the next observation, and only those two terms cover it (-100 ppm right after a
  round reads GREEN +-5.77 ms 5.98 ms off at 59.9 s). Inside the clamp a change the drift history still
  averages with the old rate reads past the bound by up to 3 ms (200 ppm), 11 ms (500
  ppm), 43 ms (1,000 ppm); a rate that keeps changing outside it (no two measurements
  agree) gets no evidence at all. A steady drifting VM clock far outside the clamp
  (for example +34,400 ppm) is inside the limit.
- The policy (round kind, steady widen, retry, ladder, persist health) decides on the
  **settled** status, without the slew and without the rate evidence (the model's
  drift only): a local correction in progress and a host clock outside the clamp say
  nothing about the network, counting the slew would widen every round after a 20-50
  ms correction, and counting the evidence would triple the packets of a +34,760 ppm
  clock for a bound that is RED at any cadence. The browser's ladder
  (`RoundClock::ladder_ms`) reads it too.

### 10.5 Pools and the sync policy

Pools (cold-start order; hosts are indices into one static table):

| Family | Hosts |
|---|---|
| `auto` | time.cloudflare.com, time.google.com, time.apple.com, time.nist.gov, ntp.nict.jp, ntp.aliyun.com |
| `cn` | ntp.aliyun.com, ntp.tencent.com, time.apple.com, time.cloudflare.com, cn.pool.ntp.org |
| `hk` / `mo` / `jp` / `tw` / `my` / `au` / `us` | unchanged from 1.2.x |

`select_pool_by_tz` (IANA id to family) and the Sync Region values (`detect`,
`global` = `auto`, or a family) are core functions with the 1.2.x tables.

Round kinds (timeout per probe, burst = probes per host, spacing between bursts):

| Kind | When | Pool | Burst | Spacing | Timeout | Skips NICT |
|---|---|---|---|---|---|---|
| cold | first round (a resume before or during it replaces it with one manual round, 10.1) | forced region, else tz family | 4 | 2000 ms | 1200 ms | no |
| widen | cold round UNSYNCED / RED / fewer than 3 accepted, **not forced**, pool not `auto` | `auto` | 4 | 2000 ms | 1200 ms | no |
| steady | later rounds, uncertainty <= 18 ms | `cloudflare-ntp` (every region) | 3, or 4 above 8 ms | 90 ms | 800 ms | - |
| steady wide | uncertainty > 18 ms | forced region, else `auto` | 5 | 90 ms | 800 ms | yes |
| retry | a steady round ended UNSYNCED **or with 0 accepted servers** | forced region, else `auto` | 5 | 90 ms | 800 ms | yes |
| manual | Re-sync button, Sync Region change, resume (10.1) | forced region, else `auto` | 2 x 5 | 80 ms | 800 ms | no |

One round runs at a time; a manual request during a round runs right after it. A
Re-sync tap while a manual round is queued or running is ignored (`manual_busy`), but a
Sync Region change or a resume always queues one follow-up round planned from the
latest selection, even during a manual round (a JP to CN switch mid-round used to end
with the JP round, and steady Cloudflare-only rounds never sampled the CN pool). The
next steady round starts 15 s after the last observation when the result is UNSYNCED or
above 20 ms, 30 s above 10 ms, else 57 s (keeping 3 s of headroom below the 60 s
`HOLDOVER` threshold so healthy steady rounds finish before holdover). It counts from
the observation because the age does: a round that waited out lost replies ended up to
seconds after its observation, and the clock read HOLDOVER before the next one. Never
earlier than the round's own end; a round that gave the clock no observation counts from
its end. The courtesy limits (10.6) hold whatever the ladder asks for.

Forced region (closes the 1.2.x "Known gap"): a forced region never widens to `auto`;
steady state at <= 18 ms is Cloudflare-only on every host (Cloudflare is in every pool);
everything wider and the manual round use the forced pool. Before, Windows widened a
forced `cn` cold start onto Google / NIST / NICT and re-synced manually against `auto`,
while mobile probed the forced pool (NICT included) on every steady round.

### 10.6 Server courtesy (published rate policies)

Every planned probe is checked against the host's own rules at plan time; a probe that
would break one is dropped from the plan (the round uses the other servers). The limits
hold **on the wire**: a datagram may leave up to `LATE_SEND_NS` (500 ms) after its poll
(10.2), so the engine spaces Sends to a rate-limited host by the minimum interval plus
that window, and counts NICT's rolling hour over 1 h plus that window. Wherever in the
window the datagram leaves (DNS, retries, a fallback address), consecutive datagrams
keep the spacing (the dispatch-time check let NIST leave 3.51 s apart behind a 490 ms
lookup).

| Host | Rule | Source |
|---|---|---|
| time.nist.gov | at least 4 s between packets | NIST Internet Time Service |
| ntp.nict.jp | at most 20 packets per rolling hour, all round kinds | NICT NTP FAQ |
| `*.pool.ntp.org` | at least 2 s between packets | ntpd's default rate limit, which pool volunteers commonly run (conservative assumption) |
| every host | Kiss-o'-Death: `RATE` and unknown codes back off 1 h, `DENY` / `RSTR` 24 h | RFC 8633 / 5905 |

The backoff and the send history live in the engine for the process lifetime. A later KoD
never shortens a backoff: the expiry is the later of the existing and the new one.

### 10.7 Leap seconds and the Google smear

Google's servers smear a leap second over 24 h (noon to noon UTC); the others step.
`time.google.com`, `time1` and `time2` are one smeared upstream, so 1.2.x's `auto` gave
that operator three of eight votes, and with two other servers silent the bloc moved
every host's clock by the smear (trace `smear_bloc_wins`). v2.0.0 keeps **one Google
name per pool** (`time.google.com`, the name the regional pools already used).

Quorum after the change: `auto` has six independent operators. The cold-start floor
(`MIN_CONSENSUS_SERVERS = 3`) now counts operators, not names of one operator, so it is
stricter in substance. In steady wide rounds NICT is skipped and NIST answers at most
once per round, leaving five operators; one smeared or broken operator is always a
minority. With the 8-name list, three agreeing Google names alone met the floor.

Leap guard (designed, not built; no leap second is scheduled through 2026, IERS
Bulletin C 72): when an accepted non-Google reply carries LI = 1 or 2 (a leap second at
the end of the current UTC month, RFC 5905), the policy excludes Google from every round
from 12:00 UTC on the month's last day until 12:00 UTC the day after, the window in
which Google's smear differs from stepped UTC.

### 10.8 Warm-start cache

`{offset_ms, uncertainty_ms, drift_ppm, saved_wall_ms}` as doubles, written by the host
after any round with a state other than UNSYNCED / HOLDOVER (manual rounds included),
throttled to once per 30 s. `offset_ms` is the slew target (the disciplined clock plus
the slew not yet applied) minus the host wall clock at save time, so a save right after
an observation stores where the clock is going, not where it still is (1.2.x saved the last round's residual, a few ms, so a device whose
wall clock was 230 ms off started HOLDOVER 230 ms wrong). Load: discard the whole cache when any field is non-finite
or out of bounds (`|offset| <= 24 h`, `uncertainty <= 24 h`, `|drift| <= 1000 ppm`,
`saved_wall` not in the future), or when it is 7 days old or older. Seed: offset folded
in like an observation (slew within 50 ms, step beyond), `network_bound = sqrt(u^2 +
(|drift| * age_s / 1e3)^2) + 50 ppm * age_s / 1e3`, state `HOLDOVER` until the first
live round. A 1.2.x cache loads unchanged: its residual reads as a small wall-clock
offset, the 1.2.x seed behaviour, and the first live round corrects it.

### 10.9 Browser app (HTTPS time)

Browsers cannot send UDP. The browser app bursts HTTPS requests to its two authorities
(Vercel `/api/time*`, `{"utcMs": Date.now()}` from the handler; Cloudflare
`speed.cloudflare.com/__down?bytes=0`, the receipt time in `cf-meta-request-time`) and
feeds each answer to the same filter and clock (`RoundClock`, one per page, from the
separate `nanaho_wasm_sync` module) as an NTP sample:

- `t1` = `performance.now()` right before `fetch`, `t4` = when `fetch` resolves (response
  headers in, before any body read); `mono` = `performance.now()`, and the exchange's
  wall stamps are the same reading shifted to the epoch, so a device-clock step inside a
  request cannot bend a sample.
- The server stamp is an integer ms, read as the middle of that ms (+0.5 ms), and is
  `t2`. Vercel answers right after stamping: `t3 = t2`. Cloudflare stamps on receipt
  and answers after its worker ran: `t3 = t2 + cfSpeedWorker dur` from the CORS-exposed
  `server-timing` header, when that is finite, non-negative and below the round trip
  (else `t3 = t2`). Dwell correction removes the worker-processing early bias and
  reduces scatter compared with the bare receipt stamp.
- The page hands the server's ms and the dwell over as the numbers it read; the core
  alone (`BrowserClock::add_exchange`) decides whether they can be true. A server time
  that is not finite or outside 2020-01-01 to 2100-01-01, or a dwell that is not finite
  or is negative, refuses the exchange, so nothing wraps into a plausible i64.
- Bursts: one discarded warm-up request per authority on the first round, then 4 samples
  per authority 120 ms apart, on the native 15 / 30 / 57 s ladder (`ladder_ms`, settled
  status) while the page is visible or an overlay is up, plus a round on becoming
  visible (not within 5 s of the last one, unless a resume is still owed its round)
  and on resume. One round at a time; a Re-sync or Sync Region change during a round
  runs right after it; a round that was in flight across a resume is followed by
  exactly one recovery round (on becoming visible if the page is hidden then).
- Re-sync answers: each accepted Re-sync has a number, and the status names the one its
  outcome belongs to (`manual_request_id`, as on the desktop). A second one while the user
  still waits is refused. The outcome is that of the first round started after the
  request that no resume cut short: the round in flight at the tap is not it, and a
  resume during the round makes the recovery round the answer, not a failure.
- Every frame reads the clock synchronously (`clock_projector`, as on the desktop), so a
  slew is drawn as it runs, not along a line through one reading a second.
- Resume: detected **in the core** (`watch::SuspendWatch` inside `BrowserClock`, the
  object behind the WASM `SyncClock`), not in the page. Every entry point the page
  calls (`observe` for a heartbeat, a visibility change or a status read,
  `addExchange`, `endRound`) passes the page's current `(Date.now(),
  performance.now(), visible)`, and the watch runs before the call does anything
  else, so a resume is reported and its boundary set before the exchange or round
  end that follows it, whatever order the page's callbacks fire in. Two rules: the
  wall clock outran `performance.now()` by at least 1 s since the last reading
  (`mono_counted = false`, slept = the gap); and, where `performance.now()` keeps
  counting through sleep (Windows browsers) and the clocks never diverge, a heartbeat
  at least 5 s late (7 s or more after the previous one) with the page visible at
  both beats, which reads as a counted sleep of that lateness. Hiding the page drops
  the heartbeat baseline and showing it starts a new one, so a throttled hidden tab
  (timers as rare as once a minute) never reads as a late heartbeat on its return.
  A sleep while hidden is still seen by the gap rule on the first reading after it,
  and the clock drifts at most 50 ppm of it meanwhile. A long main-thread task on a
  visible page reads the same as a counted sleep and costs one round.
- Resume burst and recovery: the page reads `resumes()` once a round's warm-up and
  pre-send wait are over (the wait polls `fresh(performance.now())` until a request
  would be stamped strictly past the boundary). Resumes reported while that round
  runs, any number of them, are one burst: the core refuses the round's later
  exchanges and abandons its end, and exactly one recovery round follows (on
  becoming visible if the page is hidden then). A resume reported while no round
  runs starts the recovery round itself.
- A round's samples span at most 10 s (`ROUND_SPAN_NS`): an exchange older than that
  against the newest is dropped before the filter, in whichever order they arrive. A hidden tab's throttled timers
  can stretch one round over minutes, and drift over that span is not in the bound.
- Before the first round the clock reads the device clock (UNSYNCED) or the warm-start
  cache (10.8, browser storage, same record keys as Windows); a Sync Region change starts
  a new round and keeps the current clock (no fallback to the unsynced device clock).
  Corrections slew like native ones, and the 200 ms round-trip cap applies.
- Two authorities can never outvote each other (the falseticker threshold always covers
  both), so `acceptedServers` lists the authorities that kept a sample in the round.

### 10.10 Native object handles (C ABI and JNI)

The engine, round clock and practice session (section 14) that the C ABI (Apple) and JNI
(Android) hand out are entries in a generation-checked table
(`core/bindings/c/src/handles.rs`, shared by both bindings), never pointers. A handle
encodes the slot index, the object type and the slot's generation; the object lives in a
block only the table knows. A zero, forged, foreign (other type), freed, double-freed or
reused-slot handle is refused by comparing integers, without reading memory behind it:
calls return their failure value, a free is a no-op. Each slot carries a busy bit held
for a whole call, so concurrent calls on one object are serialised and a free waits for
the call in progress before it releases the block. 128 slots per object type; `new`
returns 0 when they are taken. A generation never wraps: a slot's generation has 30
bits, and the free that would take it past the last one retires the slot for the life of
the process (it stays busy and not live, so no lookup, free or insert ever matches it
again). A wrapped generation would make a handle from 2^30 frees ago valid again, and an
old free could then destroy the current object.

## 11. Appearance

Every field is optional: `UNSET = -1` (colours, opacity) or the default font means "the
surface's built-in look", so a settings file without these keys renders exactly as
before. Hosts store the raw fields and resolve them per surface; the core never knows the
built-in colours, the host passes them (`HostLook`).

| Rule | Function | Behaviour |
|---|---|---|
| Timer face | `timer_font_index(id)`, `TIMER_FONT_IDS` | `inter, flex, chiron, atkinson, b612, overpass, jetbrains, seg7` (the `assets/fonts/manifest.json` timer faces, append-only); ASCII whitespace trimmed, case-sensitive; unknown or empty gives 0 (`inter`) |
| Colour | `sanitize_rgba(i64)` | sRGB `0xRRGGBBAA` in `0..=0xFFFFFFFF`, alpha forced `FF` (see-through digits are never a look, and the contrast check ignores alpha), else `UNSET` |
| Background colour | `sanitize_ground_rgba(i64)` | same rule as `sanitize_rgba` (the opacity setting is the only source of background transparency) |
| Opacity | `sanitize_opacity_pct(i64)` | `0..=100`, else `UNSET` |
| Resolve | `resolve_look(surface, stored, host)` | each unset field takes the host's; background alpha = `round(pct * 255 / 100)`; `outline` = opacity `< OUTLINE_BELOW_OPACITY_PCT` (45) and not PiP; `contrast_x100` of digits against the opaque background |
| PiP | `Surface::Pip` (code 2) | the sample buffer has no transparency: opacity is forced to 100, never an outline; the UI hides the control and hosts never store it |
| Contrast | `contrast_x100(a, b)` | WCAG 2.x ratio of the RGB parts times 100, rounded half up (integer sRGB-to-linear table); the setup screen warns below `CONTRAST_LOW_X100` (450) |
| Offset layout | `sanitize_offset_layout` | 0 auto, 1 below, 2 sides; else 0 (Apple stores it as the existing `pip-offset-layout.v1` auto / bottom / sides) |
| Offset tags | `sanitize_offset_tags`, `offset_tags_visible(setting, count, surface)` | 0 off (default), 1 on; anything else 0 (pre-release builds stored 0 auto / 2 off, both read off). On shows the `+Ns` tags on every surface with at least one offset; `surface` no longer changes the answer |

Presets (`DIGIT_PRESETS`, 7; `GROUND_PRESETS`, 8: black, navy, slate, plum, forest, crimson, mist, cloud) are data for the pickers (no white digit and no near-black ground: every host's built-in look is that colour, shown as the picker's "default" swatch). Surfaces:
0 overlay / floating window, 1 fullscreen, 2 iOS PiP. Persisted per surface: Windows /
browser `appearance.overlay`; Android `look.overlay.*`, `look.fullscreen.*`; Apple
`look-pip.v1`, `look-fullscreen.v1`, `look-overlay.v1` (macOS).

## 12. Overlay position (Android, 2.0.0)

Core helpers convert between pixel coordinates and fractions `0..=POSITION_SCALE`
(10,000) over an axis `area - box`. `sanitize_position` keeps both axes or neither
(`UNSET`, that orientation's default placement); `position_from_px(origin, area, box)`
clamps then rounds half up (no free travel gives 5,000), `position_to_px` maps back
(invalid gives the centre), `clamp_axis_px` keeps a box inside the usable area. Both
conversions hold over the whole i64 range: the far edge of any travel is 10,000 and maps
back to the full travel, and both round exactly (`position_from_px` switches to a
four-digit long division past about 4.6e14 px of travel, where `origin * 10,000` would
overflow; no 128-bit arithmetic). For a span up to 10,000 px every pixel coordinate
round-trips exactly through its fraction, so a host's 1 px nudge always moves the box 1 px.

Host rules (Android): the usable area is the whole display minus the display cutout's safe
insets (`areaW x areaH`; the game runs immersive, so the status-bar strip is usable).
Android stores the box's **top centre** as shares `0..=10,000` of the usable area
(`x = centre / areaW`, `y = top / areaH`), calling `position_from_px` / `position_to_px`
with `box = 0`. There is one pair per orientation (portrait, landscape), stored and reset
independently. Clamping to the usable area (`clamp_axis_px` with the current box size)
happens only when drawing and never mutates the saved place, so size, font, ms, offset
and aid changes grow the box evenly to both sides and downward only. With no saved
position, landscape centres the box horizontally in the usable area with its top at
0.8 % of the usable height (`LANDSCAPE_TOP_PERMILLE = 8`), and portrait puts top centre at
`max(top cutout, 12 dp, status bar)`.
`OVERLAY_LOCKED_DEFAULT = true`: the overlay stays untouchable
(`FLAG_NOT_TOUCHABLE`) until the user unlocks it. Reset clears the current (or edited)
orientation's pair and keeps the lock. Android persists `overlayPosition.portrait.x/.y`,
`overlayPosition.landscape.x/.y` and `overlayLocked`.

## 13. Rhythm aids (v2)

Cues that help a team act inside one agreed window, drawn **independently of the
digits**: the core describes every cue as keyframed segments on the display clock, the
host hands them to its compositor (CSS transforms / WAAPI, Core Animation, Android
animators), and the digits keep their own section 9 grid. Integer ms only, no
allocation, no panics.

### 13.1 Config

Packed `i32[RHYTHM_CONFIG_LEN = 51]`, `CFG_*` order, slot 0 = `RHYTHM_CONFIG_VERSION`
(2). Only an array of exactly 51 slots with slot 0 = 2 is a v2 config (exactly 24 is v1,
below); any other length or version loads the default, so every host passes its stored
array at its true length, never padded or truncated (the JNI and C bindings copy at most 51
slots and hand the true length to `RhythmConfig::from_packed_len`). Hosts that store named
fields (desktop Rust host, browser) put the stored `version` in slot 0 (no key = 2, a value that is
not an integer number = 0), so an unknown version loads the default too. `RhythmConfig::from_packed` sanitizes every slot by its `FIELD_SPECS` row
`[slot, kind, min, max, step, default]` (exported to every host, so a host builds its
controls from it): `RANGE` clamps then snaps to `step` (half up), `CHOICE` keeps
`min..=max` else the default, `RGB` keeps `0..=0xFFFFFF` else the default, `MASK` keeps
the aid bits, `FPS` keeps `CUE_FPS_PRESETS` (30, 60, 0 = display rate) else 60, `WINDOW`
goes through the shared window sanitizer (section 14, `practice::sanitize_window`:
`start_cs`/`end_cs` 0-99, width 30-990 ms, else `:90-:80`).

| Field | Default | Range |
|---|---|---|
| `aids` | 1 (Window Accent) | bits 1 accent, 2 note highway, 4 closing brackets, 8 bounce dot, 16 beat pulse |
| `when` | 0 every second | legacy compatibility slot (always sanitized to 0 every second; enabled aids run every second in every phase regardless of sync state) |
| `window_start_cs` / `window_end_cs` | 90 / 80 | the window `:SS.start -> :SS.end` (the end may be in the next second down: `:05 -> :95`) |
| `cue_fps` | 60 | 30, 60, 0 = the display rate (the moving-aid cap; digits keep their own fps) |
| `allow_motion` | 0 | 1 = moving aids keep moving under reduced motion |
| `target_rgb` | `0xFFC857` | colour of a target's emphasised cue |
| accent `rgb` / `opacity` / `size` / `style` / `ready_ms` / `light_bar` | `0x5B8CFF` / 100 / 100 / underline / 0 (off) / 1 | any / 20-100 step 5 / 50-250 step 10 / underline, box, digits / 0-500 step 50 / bool |
| highway `rgb` / `opacity` / `size` / `approach_ms` / `shape` / `side` / `lane` / `zone` | `0xF4F7FF` / 90 / 100 / 700 / capsule / left / below / 1 | / 20-100 / 50-150 / 300-1500 step 50 / 7 shapes (capsule, bar, disc, ring, diamond, chevron, star) / left, right / below, above / bool |
| brackets `rgb` / `opacity` / `size` / `approach_ms` / `travel` | `0xF4F7FF` / 85 / 100 / 500 / 100 | / 20-100 / 50-150 / 250-1500 step 50 / 50-200 step 10 (% of the base travel) |
| bounce `rgb` / `opacity` / `size` / `fall_ms` | `0xF4F7FF` / 60 / 100 / 400 | / 20-100 / 50-150 / 250-450 step 25 |
| pulse `rgb` / `opacity` / `size` / `hold_ms` / `fade_ms` | `0xF4F7FF` / 60 / 100 / 50 / 150 | / 20-100 / 50-150 / 0-200 step 10 / 0-500 step 10 |
| approach circle `ring` / `approach_ms` / `rgb` / `opacity` / `width` / `start` | 0 / 600 / `0xF4F7FF` / 80 / 100 / 300 | bool (needs the pulse) / 300-1500 step 50 / / 20-100 / 50-200 / 150-500 (% of the closed size it starts at) |
| `target_count`, `targets[8]` | none | legacy compatibility slots (always sanitized to 0 / empty; legacy configs clear target lists on load while preserving the editable centisecond window) |

Colours live in the config (one sanitizer for every host). Opacity values in the plan
are levels (1000 = the aid's own opacity; the host multiplies).

**Migration from v1** (a packed array of exactly `RHYTHM_V1_CONFIG_LEN = 24`, the 2.0.0
pre-release layout; any other length or a slot 0 other than 2 is not a v2 config and
loads the default): Window Accent is turned on; v1 cue bits map 1 pulse -> pulse,
2 bounce -> bounce, 4 brackets -> brackets, 8 sweep -> note highway; legacy mode and
target slots clear to every-second with no targets; the window keeps its start and
`end = (start - width / 10) mod 100`; `allow_motion`, fall, pulse hold / fade carry over;
everything else (lead beats, aid offset, rebound, motion fps, opacity, ready) takes the
v2 default. The v1 default config migrates to exactly the v2 default. Hosts that stored
v1 as named fields rebuild the 24-int v1 array and let the core migrate it.

**Window geometry** (`window_geometry(start, end)` -> `[start_cs, end_cs, width_ms,
centre_ms, crosses]`): `W = ((start - end) mod 100) * 10`, `start_ms = 1000` when
`start == 0` (the top edge of the called second, e.g. `:00-:90` for a call of `56` is
`00:57:00` down to `00:56:90`), else `start * 10`, and contact (centre)
`c = start_ms - W / 2` ms into the second (`950` for `:00-:90`, `850` for `:90-:80`;
negative when a non-`:00` window crosses into the next second down, `crosses`). Presets
(`WINDOW_PRESETS`): `:90-:80`, `:95-:85`, `:00-:90`, `:95-:80`, `:50-:40`; anything else
is the manual range.

**Targets** are typed as remaining time `M:SS` / `MM:SS` (ASCII or full-width colon,
surrounding ASCII spaces ignored). `parse_target(bytes)` -> seconds 1-899 or an error:
`-1` empty, `-2` format (a bare number, `0:56.5`, letters: the host message says "type
it as mm:ss, e.g. 00:56"), `-3` seconds field over 59, `-4` outside 00:01-14:59.
`target_add_check(existing, seconds)` adds `-5` duplicate and `-6` list full.

### 13.2 The cue plan

`cue_plan(t, battle_start, cfg, env) -> CuePlan {t_ms, valid_until_ms, flags,
segments}`: everything a host draws from `t` until `valid_until_ms` (then it asks
again). Each `Segment` animates one property of one element:

- elements `EL_ACCENT` (opacity: the accent mark, also the highway judgement-bar light
  and the bounce-dot / floor tint; beat pulse keeps its own `pulse_rgb`), `EL_READY` (opacity: the ready outline before a target window),
  `EL_NOTE` (translate-x in permille of the lane travel from the judgement bar: 1000 far
  end, 0 on the bar, negative past it; the window zone rides with it),
  `EL_BRACKET` (translate-x, 1000 open, 0 closed on the seconds digits; mirrored for the
  right bracket; and opacity), `EL_BRACKET_FLASH`, `EL_DOT` (translate-y, 1000 top, 0 on
  the floor; and opacity), `EL_FLOOR_FLASH`, `EL_PIP` (opacity and scale, 1000 = rest
  size), `EL_RING` (scale, 1000 = closed on the popped pip; and opacity);
- up to `MAX_KEYS = 5` keys `(at_ms, value, ease)` from 0 to `period_ms`, ease to the
  next key: linear, step (hold), quad-in `cubic-bezier(1/3, 0, 2/3, 1/3)` (exactly
  `y = x^2`), quad-out `cubic-bezier(1/3, 2/3, 2/3, 1)`;
- timing: copy `k` of `copies` (1, 2 or `MAX_COPIES = 4`) starts at `origin_ms + k * 1000`
  and plays `ceil((count - k) / copies)` iterations of `period_ms`; outside them it is
  not drawn. A life over one second uses two staggered copies, over two seconds
  four copies, with a period of `copies * 1000` ms. A one-shot has `count 1`.
  Flag `SEG_EMPH`: a target's emphasised cue (target colour, larger).

**Contacts.** Every aid lands on the contact `c`, the window centre: every-second
contacts are congruent to `battle_start - c_ms (mod 1000)` and run continuously across
every phase (WAITING, PREP, BATTLE, DONE) and every sync state (SEARCHING, HOLDOVER,
LOCKED) whenever at least one aid is turned on. Legacy "targets only" and target list
slots sanitize to every-second with no targets. For target windows starting at `:00`
(such as `:00-:90`), `:00` is the top edge of the called second (`1000 ms`, e.g.
`00:57:00` down to `00:56:90` for a call of `56`, centre `950 ms`).

| Aid | Keys (relative to its origin) | Origin, life |
|---|---|---|
| Window Accent | opacity 1000 for `W` ms; with `ready_ms > 0` (default 0 = off) the ready outline lights for `min(ready_ms, max(0, 1000 - W))` before every window (capped to the gap between two windows) | `c - W/2`, `W` |
| Note highway | tx linear at 1000 per `A` ms, 1000 at `c - A`, 0 at `c`, opacity 1000 until the end of travel | `c - A - L`, `A + 2L + 0.34A` |
| Closing brackets | tx 1000 -> 0 linear over `A` (constant rate: one approach time, no frame-rate dependence), opacity fade-in over `min(80, A/4)`, hidden after `c`; flash 80 ms at `c` | `c - A`, `A + 1` |
| Bounce dot | ty 1000 -> 0 quad-in over `f`, 0 -> 1000 quad-out over `f`, rests at the top; floor flash 50 ms at `c` | `c - f`, `2f` |
| Beat pulse | pip pops at `c`: scale 1300, opacity 1000, held `hold`, linear back over `fade` to the rest (opacity 260, scale 1000; hold + fade at least 20 ms); target pop 1500 for 220 ms | `c` |
| Approach circle | ring scale `start * 10` -> 1000 linear over `A_ring`, opacity fade-in over `min(100, A/4)`; closes exactly at `c` (drawn through `[c - A, c]` inclusive) | `c - A_ring`, `A_ring + 1` |

**Highway edges.** Extend travel at both ends by `L = max(A/5, W/2)` ms with the
window shown or `A/5` without it. Round the lead up to a multiple of `A/50` so the
integer permille endpoints keep the exact speed (20 permille per step). Keep the
judgement bar at its usual inset `p` from the near end, capped at a quarter of
the line width `D`. Travel is `D - p` from the far end to the bar. The extra
distance from the bar to the near edge is at most a third of travel, so add
17 more steps (340 permille) to the exit. The widest shape at 150 % is the
rotated diamond (half-width `0.34 * 1.5 * 0.78 * 0.78 / sqrt(2) < 0.22 em`).
Even a compact four-digit row spans over 2 em, leaving at least 1.5 em of
travel. A fifth of that covers the shape, including the minimum-width bar
(half-width at most 2.25 px on a 16 px or wider line).

Clip only the moving shape and its centred window (width `W/A` of travel)
at both ends of the full line, aligned with the digit row. Keep the fixed
target, bar and light whole. Fade the far edge only on opaque ground.
The window reaches the bar at `c - W/2` and clears it at `c + W/2`.

**Bounce dot + beat pulse together**: they share the contact
instant and nothing else. Hosts draw them in two gutter columns beside the digits (pulse
outermost with its approach circle, bounce inside it with its floor); the ring belongs
to the pip only, never to the moving dot, and neither aid changes the other's geometry.

**Plan lifetime.** Every-second segments are written over a rolling 1-hour horizon
(`PLAN_HORIZON_MS = 3_600_000` ms, anchored mod 4000 ms for notes and 2000 ms otherwise to preserve
copy-slot parity across replans), so `valid_for_ms` is `Some(3_600_000)` whenever an aid
is enabled and `None` when all aids are off. Every plan time is relative to `t`, and
phases are reduced modulo 4000 ms before subtraction, so a plan is exact and
translation-invariant over all of `i64`. A plan held until `valid_until_ms` draws
exactly what a fresh plan at any instant draws. Hosts also re-plan on a config, battle-time,
calibration or clock re-anchor change.

**Runtime env**: 1 reduced motion (without `allow_motion`: the moving aids become the
Beat Pulse and the approach circle is off; plan flag `PLAN_REDUCED`). Bit 2
(`ENV_SYNC_VOID`) is kept in the ABI for compatibility and ignored (aids remain visible
while unsynced or in holdover). Battle Practice: the aids on the player's timer take bit 1
from the system setting, as on the real overlay, not from practice's own Reduce motion
switch, which rules the scene and the pages (Android alone passes that switch).

### 13.3 Frame hosts and motion gating

`cue_sample(plan, t)` gives every element copy's value at `t` (`SAMPLE_NONE` = not
drawn), for hosts that draw frames themselves and for the vectors. `cue_moving(plan, t)`
and `cue_next_motion(plan, t)` say whether a non-opacity property is changing at `t`
and when it next starts (`None` = nothing moves later in the plan; no instant is reused
as "never": Rust `Option<i64>` `None`, WASM `Infinity`, C / JNI `cue_next_motion_ms` = `t` while moving, `i64::MAX`
for none, a later instant capped at `i64::MAX - 1`, so only at `t = i64::MAX` does none
read as moving). The `cue_fps` cap draws motion on every `m`-th vsync (`m =
ceil(hz / cap - 0.1)`, only when the display is faster than `1.1 * cap`), counted from the
vsync nearest the contact so one cue frame shows it. A frame host runs a display-rate loop
only inside motion spans (no display link when nothing moves). A compositor host keyframes
each segment over one period and closes both ends with the held first / last value (Web
Animations would otherwise interpolate to the element's base style); under the cap it bakes
each run of motion into step-end keyframes on the grid vsyncs (each flipping half a vsync
before its vsync and holding the curve's value at it, keys away from motion exact), with the
vsync phase and period locked from display frame stamps and re-locked while a capped plan
moves; a display whose grid cannot repeat every second within 0.25 ms draws the curves as
planned. Opacity-only and step segments are never capped. The digits never move:
gutters take room from the surface's left padding, and the note highway sits directly
below (or above) the digits so the vertical order on every surface is digits, note
highway, offsets (side-column offsets stay beside the digits). What an aid draws further out is whole too: on every
surface the padding grows (on Apple's PiP card and full screen the digits give way instead) by what a large approach circle needs above and below the
pip, and by the brackets' whole way in on both sides of the seconds. The brackets start
1.2 em out at 100 % travel. Without milliseconds there are no digits to pass over on the
right, so both start 0.25 em out at 100 % (0.125 em at 50 %, at most 0.5 em at 200 %) and the
box grows by only what that needs (every surface).
The accent's coloured seconds lie over the digits. An
underline ends at most 0.14 em below the digits, so a thick one grows upwards behind them and
never reaches the offsets.

A setup or guide preview that is in view but slow (1 Hz) or stopped shows every aid that is on
as a still picture, drawn only with the digits and with nothing waking between: the plan at
the middle of the target window in the second the digits show, the one instant at which each
aid is seen (the accent is lit about a tenth of a second). The room the aids keep is the same.

### 13.4 FFI

Flat plan: header `[count, wait, flags, never]` (`never` 1: valid until an input changes;
`never` 0: valid for `wait = min(valid_for_ms, i32::MAX)` ms, so a far deadline wakes the
host early and is never read as "never")
(`PLAN_HEADER_LEN = 4`), then per segment `[element, prop, flags, copies, count,
period_ms, origin - t, key_count, (at_ms, value, ease) x 5]` (`SEG_LEN = 23`), at most
`PLAN_CAPACITY = 72` segments (`PLAN_FLAT_LEN = 1660`). Samples use four slots per
segment (`SAMPLE_LEN = 288`), with `SAMPLE_NONE` for unused copies. `rhythm::CONSTANTS` (16 layout
constants) is compared whole, version slot included, with each host's own literals at load
(TS module load, Swift first use, Kotlin class init; `desktop/src-tauri` links
`nanaho_core` directly at compile time). Bindings: direct Rust (`nanaho_core::rhythm`
in `desktop/src-tauri`); WASM (`core/bindings/wasm`, class `CueTrack(t, battle_start,
config, env)` holds one plan: `flat`, `sample`, `moving`, `nextMotion`, so motion queries
never re-plan) plus `rhythmSanitize`, `drawnAids` (the aids drawn under an env, and
whether the approach circle is), `parseTarget`, `targetAddCheck`, `windowGeometry`,
`rhythmFieldSpecs`, `rhythmConstants` (the `FrameRenderer` is the plain section 9 grid
again, and `ClockModel` carries the desktop clock projection); JNI `NanahoCore.rhythmSanitize`,
`cuePlan`, `cueSample`, `cueNextMotion`, `parseTargetUtf8`, `targetAddCheck`,
`windowGeometry`, `rhythmFieldSpecs`, `rhythmConstants` (into caller arrays); C
`nanaho_rhythm_sanitize_v2` (input length + out capacity: returns 51 and writes all of
it only when the capacity holds it, nothing otherwise; the v1-era `nanaho_rhythm_sanitize`
without a capacity is removed, so a stale caller fails to link instead of overrunning),
`nanaho_rhythm_{constants,field_specs}`, `nanaho_cue_{plan,sample,next_motion}`,
`nanaho_parse_target`, `nanaho_target_add_check`, `nanaho_window_geometry`,
`nanaho_drawn_aids` (the aid bits, plus `1 << 8` when the approach circle is drawn: the
JNI `drawnAids` packing; a host lays its surface out from it before any plan exists).

## 14. Battle practice

A solo drill of the team's habit: the screen calls a second ("43"), the player uses a card
so the use lands in that second's window, and the round reports how far off the taps
were. Every rule below is in `nanaho_core::practice`, so a seed plays the same card
stream, call schedule, cooldowns, judgements, report and recommendations on every host.
Sans-IO, integer only, no allocation, every session method O(1) (the distraction plan is
built once per round, into a caller buffer).

The host owns the clock and the screen. It feeds the session two things: **elapsed ms on
the true synced clock** since the round started (`poll`), and **card taps** with the
input event's own instant on that clock (`tap`). Taps are judged against the true clock,
never the calibrated display clock: calibration moves what the player sees, and the
report measures what that does to their taps. Haptics are not part of practice.

Practice is **landscape only** (the game is never portrait). A host whose practice
surface is taller than wide (height > width; a square is landscape) covers every practice
screen with one message, starts no round and pauses a running one (below) until the surface
is landscape again. Hosts lock the orientation where the platform allows.

**HOME pauses the round.** From the instant HOME is accepted (the button, Escape, Back, a
swipe), before Go too, until "Keep playing", and under the landscape message, the round stands
still. At Time there is no box. The core knows nothing of it: a session only sees elapsed ms,
and the host's one round clock leaves out the time it stood still.

- Everything that is time reads that clock: `poll`, the practice timer with its offsets and
  rhythm aids (its PiP too), calls and their expiry, the cards' rest and motion, words, CALL,
  the scene's effects. Nothing else asks whether the round is paused.
- What was due by HOME still happens first, and may end the round. Then no loop, timer or
  frame is scheduled until the round goes on, at once and from the same frame.
- An input's own time stamp goes through the same clock: made before HOME it counts at its
  time, also when it is delivered under the box; made while the round stood still it is no tap.
- "End and see report" ends the round at the instant of HOME; a call still open stays
  uncounted. Going to the background or closing practice ends the round as without a box.
- The start call, its subtitle and pending lines end for good; no call is announced meanwhile.
- The box lies over the player's timer, the timer over the darkened field. Beside the box the
  timer can still be dragged (unless its lock holds it), a drag under way goes on, and nothing
  else of the field takes a press; every press on the box is the box's. Under the landscape
  message nothing takes one.
- A round ended by such a late input goes on to Time at once: the box closes and its time runs.
- The screen stays on from Start to the end of the round, also while it stands still: the phone
  and tablet apps, and the browser app and the desktop app by a screen wake lock. Where that is
  missing or refused nothing is said and the round plays on. The Mac app leaves the display to
  the system.

So a round with pauses gives the report, calls and scores of the same taps without them.

The places and text sizes of the battle scene come from one pure rule outside the core,
`practiceLayout` (`packages/shared/src/practice/layout.ts`): surface size, safe-area
insets and the resting timer in, every rectangle out. Android and Apple port it; no host
computes a place of its own. The round's shade is painted into the court once (stops in
`ui/src/app/practice/court.ts`, equal on every host).

### 14.1 Config and the practice clock

| Field | Rule |
|---|---|
| `seed` | u32; the host draws it (any source) and may show or replay it |
| `minutes` | 1-15 whole minutes, else 3 (session length `minutes * 60000` ms) |
| `cooldown` | bool, default on: the whole row rests 4000 ms after any card use (always 4 s; off = never) |
| `window_start_cs`, `window_end_cs` | the `:CC` the target window opens and closes at, counting down; both 0-99 and the width `W = ((start - end) mod 100) * 10` in 30-990 ms, else `:90`-`:80` (W 100) |

Window centre within its second, in remaining-ms terms: `c = start_ms - W / 2` where
`start_ms = 1000` when `window_start_cs == 0` (top edge of the called second: `:00-:90`
for a call of `56` is `00:57:00` to `00:56:90`, centre `950`), else `start_cs * 10` (`850`
for `:90-:80`; negative when a non-`:00` window like `:05-:95` crosses into the next
second down, which the call arithmetic below handles modulo the battle).

The practice clock is a BATTLE readout that starts at a random value and counts down:
`R0 = 60000 + 10 * rand(84001)` (01:00.00 to 15:00.00 in 10 ms steps, stream 2, first
draw), and `R(e) = (R0 - e - 1) mod 900000 + 1` (always 1..900000: past 00:00 it rolls
to a new battle at 15:00). `practice_battle_start_elapsed(R0, e) = e + R(e) - 900000` is
the elapsed instant the battle shown at `e` began, so a host renders the practice timer
on its normal renderer with battle start `round_start_utc + that`. Both are exact over all
of i64 (`R0` and `e` are reduced modulo 900000 before the subtraction, no wide
arithmetic); the battle start saturates to `i64::MIN` only within one battle of it, where
the exact instant is not representable. The WASM carries instants as f64, so its domain
is plus or minus `2^53 - 1` (the vectors' rows beyond it replay on the other hosts).

### 14.2 PRNG

xoshiro128** over u32 words, every multiplication wrapping at 32 bits. Stream `k` of a
seed: `a = seed ^ (k * 0x9E3779B9)`; then four times `a += 0x9E3779B9; z = a; z = (z ^
z >> 16) * 0x85EBCA6B; z = (z ^ z >> 13) * 0xC2B2AE35; word = z ^ z >> 16` gives
`s0..s3` (an all-zero state becomes `[1, 0, 0, 0]`). Output `rotl(s1 * 5, 7) * 9`, then
the standard xoshiro128 state step (`t = s1 << 9`, `s2 ^= s0`, `s3 ^= s1`, `s1 ^= s2`,
`s0 ^= s3`, `s2 ^= t`, `s3 = rotl(s3, 11)`). `rand(n)`: exactly uniform in `0..n` by
rejecting outputs below `(2^32 - n) mod n`, then `output mod n` (no floats); `rand(0)`
is 0 and draws nothing. Streams: 1 cards, 2 clock start and call schedule, 3 distraction
plan. Each stream is consumed only by its own rule, so a change to one (say a tap that
draws a card) never shifts another.

### 14.3 Cards, rings and the row

A draw is `rand(20)` (stream 1), the card kind: 0-7 wind and 8-15 fire with the element
effect, 16 water with the effect, 17 plain fire, 18 plain wind, 19 plain water (shares
40 / 40 / 5 / 15 %, effect / plain). `card_element(kind)` maps 0-7 and 18 to wind (1),
8-15 and 17 to fire (0), 16 and 19 to water (2), and any out-of-range kind (`>= 20`) to
`-1` (`ELEMENT_NONE`). Each draw is independent (no deck, no reshuffle).
The hand is five draws at round start, slots 0-4 left to right.

- **Use.** A tap on slot `i` uses that card: the cards to its right move one left to close
  the gap and the next draw enters at slot 4. The used card's element becomes the last
  used element, plain cards included.
- **Ring.** A card shows a ring when it has the effect, a card has been used before, and
  its element differs from the last used element. The ring is cosmetic: no score bonus.
- **Rest.** With cooldown on, every use sets `unlock = tap + 4000`; the row rests while
  `e < unlock`. A tap on a resting row does nothing (no card leaves, no judgement, the
  rest is not extended): it reports `Locked`.

### 14.4 Calls

The first call is scheduled at elapsed 1500 ms. A call is issued **at its scheduled
instant `t`**, not at the instant the host happens to poll, so wake jitter never changes
a call:

1. `lead = 3 + rand(8)` (stream 2); called second `S = floor(R(t) / 1000) - lead` (3-10 s
   behind the readout).
2. Its window centre on the practice clock is `rc = S * 1000 + c`, reached at elapsed
   `ec = t + ((R(t) - rc) mod 900000)`.
3. **Usable in time.** While the row would still rest or leave less than 750 ms of ready
   margin before the window opens (`ec - W/2 < unlock + 750`), take `S - 1` instead (at
   most 40 steps).
4. If `ec + 600` is past the session end, no call is issued and the round is finished.

The call carries its index, the label `S mod 60` (the two digits the player hears), the
centre as remaining ms (`(rc - 1) mod 900000 + 1`), the centre as elapsed `ec`, and `t`.

A call is open until it is judged or expires. A tap at `e` with `ec - 1000 <= e <= ec +
600` (both ends inclusive) is judged against it; a tap outside that range is a **stray**
(counted, not scored; it still uses the card and starts the rest). The call **expires**
(a MISS) once elapsed passes `ec + 600`; its reason is *row resting* when cooldown is on
and a card used at or after the call was issued still rested the row when the window opened
(`tap >= t` and `tap + 4000 > ec - W/2`, covering a tap made just before issue whose
delivery was clamped to `t`), else *no tap*. After a judgement or an expiry
the next call is scheduled at `ec + 600 + 400 + rand(1201)` (stream 2) with cooldown off,
and at `ec + max(600, W/2 + 201) + 400 + rand(1201)` with cooldown on, so for inputs
processed in time order (before the next call's issue poll) a card used up to 600 ms after
the window closes (`ec + W/2 + 600`) lands before the next call is issued even on wide
windows (`W >= 800 ms`) and is covered by the 750 ms ready margin; a delayed tap delivered
after a poll at or past `next_issue` counts at the polled instant per the poll-instant rule
below. When even the nearest call that instant `t` could give would end past the session,
`max(t + 3000 - c, unlock + 750 + W/2) + 600 > session` (the readout on a whole second and
the smallest lead, plus the known ready-margin bound when cooldown is on and a card was
used; checked both after each closed call and after any later stray tap between calls that
updates `unlock`), the round is finished there and then, with no draw. This bound is
conservative: it ignores the whole-second grid, so a round may still wait until the next
issue poll (up to about 2.2 s) when only the grid rules out the last call, and hosts poll
after every card use
(strays included) to observe an immediate finish. Any tap after the round finishes (any
tap past the session end included) is `Ended`: no card leaves, nothing is counted.

`poll(e)` returns one event per call (Idle with the next wake instant, CallIssued,
CallExpired, Finished); the host loops until Idle or Finished, then sleeps to the wake
instant (or until a tap). Elapsed never runs back: an instant before the latest one
processed counts as that one. Every poll and every tap result except `Behind` and
`NotStarted` moves the processed instant to its own (`BadSlot`, `Locked` and `Ended`
included), so a tap stamped earlier than a rejected one is judged at the rejected one's
instant, never backdated. A `tap` whose instant has a `poll` event due (a passed
deadline or a scheduled call) returns `Behind` and changes nothing: the host drains
`poll` up to that instant and taps again, so a session is a pure function of its config
and the tap log `(slot, instant)`, whatever the host's wake pattern. The wake pattern is
free on one condition: no poll may run past the instant of a tap still to come, because
a tap stamped before an instant already polled counts as that instant. So a host polls
with the wake instant (`EV_WAKE`) itself once its clock reaches it, or with a tap's own
instant, and never with a frame loop's current time: input delivery latency would then
move taps late and bias the mean and the calibration advice. Other tap results: `Ended`
(finished), `BadSlot` (not 0-4; a binding whose slot is a float or a wider integer passes anything
but an exact integer 0-4, NaN, the infinities and fractions included, to the core as an
invalid index, so the core still applies this precedence and the processed-instant rule), `NotStarted` (negative instant, during the countdown).

### 14.5 Judgement, score and report

Offset `off = tap - ec` (positive = late). Inside the window (`-W/2 <= off < W/2`) a tap
is a hit: PERFECT (300) when `4 * |off| <= W`, else GREAT (200). Outside it, GOOD (50)
when `|off| <= W`, else MISS (0). Ties sit on the inclusive side as written.

The report is computed from integer totals (calls, timed taps, hits, score, the four
judgement counts, no-tap and row-resting misses kept apart, strays, `sum` and `sum_sq` of
the timed offsets, W) and a 52-bin histogram (10 ms bins over -250..250, `(off + 250) /
10`, then below and above).

**Timed and far-off taps.** A judged tap is *timed* when its offset lies in the
histogram range, `-250 <= off < 250` (the bin rule above, so the picture and the
numbers count the same taps). Only timed taps feed `taps`, `sum`, `sum_sq`, the mean, SD
and SE, and every recommendation of 14.6. A judged tap outside that range is *far off*
(a misread second, about 500-1000 ms early or 250-600 ms late): it is judged, scored and
counted like any tap (calls, hits, score, judgement counts, the edge bin of the
histogram), and left out of the timing figures. The far-off count is not a stored slot:
every call ends tapped, unanswered or row resting, so it is `calls - taps - no tap - row
resting` (`PracticeTotals::far_off`; on a fresh report also the two edge bins). In a
window wider than 500 ms a far-off tap can be a GREAT hit and still be far off. Hosts
draw the two edge bins distinctly and may show the count beside the strays; they read it
from the core over the report slots (`far_off_slots`, vectors `far_off`), never derive it.
Why the mean and SD of the timed taps, not the median and MAD: the cut alone removes
the misread seconds that skewed the figures (a cluster at -27 ms plus three taps at
-520 ms read as -116 ms before); on normal taps the mean is the better estimate (RMS
error 8.0 ms against 9.6 for the median at SD 30, 14 taps), the median wins only with
uniform strays inside the range, and a median needs every offset or the 10 ms bins (a
coarser step than the 5 ms calibration), while `recommend` must work from the 21 stored
slots. The 2-SE gate and the `n + 10` shrinkage below keep the nudge conservative.

| Figure | Rule |
|---|---|
| max score | `300 * calls` |
| accuracy, hit rate | `score / max`, `hits / calls` in permille, rounded half away from zero (0 with no calls) |
| mean | `100 * sum / taps` over the timed taps, rounded half away from zero (x100 ms) |
| SD | `floor(sqrt(10^4 * dev / den))` with `dev = taps * sum_sq - sum^2`, `den = taps * (taps - 1)` (sample SD x100; 0 below two taps) |
| SE | the same with `den * taps` (SD / sqrt(taps), x100) |
| grade | S when score >= 90 % of max, A >= 80 %, B >= 65 %, C >= 50 %, else D (D with no calls) |

Ending a round early reports what was judged so far; an open call is not counted.

### 14.6 Recommendations

`recommend(report, calibration_ms, highway_on, highway_approach_ms, distraction)` reads
the report's totals (a stored report works the same) and returns at most four `(code, a,
b)` entries in this order. `taps`, `sum` and `dev` are those of the timed taps (14.5), so
from 8 timed taps on, adding far-off taps never changes codes 2-5 or their parameters; codes 6 and 7 also read the hit rate,
which a far-off tap judged as a hit or miss does move. Below 8 timed taps the only entry
is *more taps* `(1, taps, 8)`, unless more taps were far off than timed: a player who
tapped every call half a second off is not told that nothing was recorded. Such a round
gets *missed calls* `(10, missed, calls)` alone when its rule (below) holds, else (the
calls were hit in a window wider than 500 ms) *more taps* below 8 calls and the rules
below without 1-3 from 8 on. Otherwise:

1. **Calibration** `(2, new, nudge)`: when `|sum| >= 10 * taps` and `sum^2 * (taps - 1) > 4
   * dev` (mean at least 10 ms and above two standard errors). `nudge` = `sum / (taps + 10)`
   rounded to 5 ms (half away from zero), capped at plus or minus 100 ms; `new` = the
   sanitized current calibration plus `nudge`, clamped to plus or minus 1000; emitted only
   when `nudge` is non-zero and `new` differs. Late taps give a positive nudge. When
   `nudge` is non-zero, `new == current` (already at the +-1000 ms limit), and
   `|sum| >= 15 * taps`, this is recorded for the limit fallback below.
2. **Spread** when SD > 45 ms (`dev > 2025 * den`): highway off -> *highway on* `(3, 700,
   0)`; on with an approach outside 550-900 ms -> *highway approach* `(4, 700, current)`.
3. **Window fit**: `need = ceil(sd_x100 * 25632 / 10^7) * 10` (the width that catches 80 %
   of normal taps). `need > W` -> *window wider* `(5, need, W)`, informational (a team
   decision). Else when `W > 30` (`WINDOW_MIN_MS`), `0 < SD <= 25 ms`, and hits >= 85 % of
   calls -> *window tighter* `(6, sd_x100, hit_rate_permille)`.
   Totals whose spread cannot be computed (damaged data) emit no rules 1-3 timing advice.
4. **Distraction**: below real and hits >= 80 % of calls -> *next level* `(7, level, 0)`
   (off and low offer medium, medium offers real).
5. **Row resting** `(8, count, 0)` when any call was missed that way.

When none of rules 1-5 fired:

- **Missed calls** `(10, missed, calls)` (`RECO_MISSED_CALLS`): when `calls > 0` and
  either `min(calls - taps, calls - hits)` >= 25 % of `calls` (the calls neither hit nor
  tapped in time) or hits < 60 % of `calls`, with `missed = calls - hits`: a call that was
  hit is never a missed one, also when its tap was too far off to be timed.
- **Calibration at limit** `(11, current, nudge)` (`RECO_CALIBRATION_LIMIT`): when the
  calibration bias rule above hit the +-1000 ms limit (`|sum| >= 15 * taps`).
- **No change** `(9, 0, 0)`: only when neither of those fallbacks applies.

Hosts localise the sentence per code and map codes 2, 3, 4 and 7 to one-tap actions.

### 14.7 Distraction plan

The visual noise of a real battle, drawn up front from stream 3:
`distraction_plan(seed, level, session_ms)` into a caller buffer of at least
`distraction_capacity(level, session_ms) = ms / 334 + ms / 1000 + ms / 60000 + 3` events.
The plan is empty, and its capacity 0, when the level is off or `session_ms` is outside
`1..=900000` (`DISTRACTION_MAX_MS`, the 15-minute round): the core decides that before
anything is sized, so no host allocates for an unchecked duration (at most 3612 events
otherwise), and an empty plan needs no buffer at all (C and JNI accept none). Levels
0 off (empty), 1 low, 2 medium (default), 3 real; anything else sanitizes to medium, in
the planner itself (`distraction_plan(9, 4, 60000)` is the medium plan, not an empty one). An
event is eight i32: kind (0 flash, 1 effect bloom, 2 shake), start elapsed ms, duration,
x and y in % of the field, bloom size (vmax) and hue (0-3), flash amplitude (permille).

| Level | Burst every (mean) | Flashes per second | Amplitude | Bloom every (mean) | Shake every (mean) |
|---|---|---|---|---|---|
| low | 20000 ms | 1 | 150 | 20000/3 ms | none |
| medium | 200000/21 ms | 1-2 | 250 | 10000/3 ms | 240000 ms |
| real | 100000/21 ms | 1-3 | 350 | 2000 ms | 120000 ms |

Intervals are jittered: `max(1, floor(num * (500 + rand(1001)) / (den * 1000)))` for a
mean `num / den`. Generation order (one draw sequence): bursts (length
`[1,2,2,2,3,3,4,5][rand(8)]` s; per second `1 + rand(max)` flashes at `start + s * 1000 +
i * 1000 / f + rand(120)`, centre `15 + rand(71)` %, `25 + rand(46)` %; a flash past the
end or less than 334 ms after the last accepted one is dropped, its draws still made;
170 ms), then blooms (centre `10 + rand(81)`, `22 + rand(51)`, size `18 + rand(23)`,
duration `400 + rand(401)`, hue `rand(4)`), then shakes (130 ms). **Budget:** walking
flashes and blooms by (peak, start), where a bloom peaks 35 % into its duration (floored)
and a flash at its start, one is kept only while fewer than three kept peaks lie in
`(peak - 1000, peak]`; shakes are always kept. The plan comes back sorted by (start,
kind). No cut-ins at any level.

### 14.8 Records and bindings

Everything crosses the FFI as flat integer records whose layout the binding checks at
load against `CONSTANTS` (`[EVENT_LEN 17, STATE_LEN 16, REPORT_LEN 21, HIST_LEN 52,
RECO_LEN 3, MAX_RECOMMENDATIONS 4, DISTRACTION_EVENT_LEN 8, HAND_SIZE 5, SANITIZED_LEN 5,
COOLDOWN_MS 4000, EARLY_MS 1000, LATE_MS 600, MINUTES_MIN 1, MINUTES_MAX 15,
MINUTES_DEFAULT 3, DISTRACTION_DEFAULT 2]`):

- **Event** `i64[17]` (`EV_*`): kind (0 idle, 1 call, 2 expired, 3 finished, 4 judged, 5
  stray, 6 locked, 7 behind, 8 ended, 9 bad slot, 10 not started), wake (idle: next wake;
  card use: unlock instant or -1), call index, label, centre remaining, centre elapsed,
  issued, reason (0 tapped, 1 no tap, 2 row resting), offset, judgement (0 perfect, 1
  great, 2 good, 3 miss), points, hit, slot, card, drawn card, ringed, streak (14.9; on
  expired and judged only). Slots that do not apply to the kind are -1.
- **State** `i64[16]` (`ST_*`): R0, last element (-1 none, 0 fire, 1 wind, 2 water),
  unlock (-1 none), finished, calls issued, call open, five card kinds, five ring flags.
- **Report** `i64[21]` (`RP_*`): calls, taps, hits, score, max score, accuracy permille,
  hit-rate permille, mean x100, SD x100, SE x100, grade (0 S .. 4 D), perfect, great, good,
  miss, no tap, row resting, strays, sum, sum of squares, W; plus the histogram `[52]`.
  These 21 values are what a host stores per round (history and personal bests are host
  storage); `recommend` takes them back. Since 2.0.0 `taps`, `sum` and `sum of squares`
  (and so mean, SD, SE) cover the timed taps only (14.5). A row stored before that rule
  keeps its own figures: its `taps` counted every judged tap, so its far-off count reads
  0 and hosts show its stored mean and SD as recorded (no migration, no slot added).
- **Sanitized** `i64[5]`: minutes, start cs, end cs, W, centre.

Bindings: direct Rust linking (`nanaho_core::practice` in `desktop/src-tauri`, while
desktop and browser practice UI runs in the WebView through `nanaho_wasm_practice`);
WASM module `nanaho_wasm_practice` (`core/bindings/wasm_practice`, lazily loaded, class
`PracticeSession` with records as number arrays); JNI `NanahoCore.practice*` /
`distraction*` into caller arrays (wrapper `Practice.Session`); C `nanaho_practice_*` /
`nanaho_distraction_*` (wrapper `Practice.Session` in Swift). Every fixed-record C call
takes its out capacity next to the pointer and refuses a null or short buffer before it
touches the session (a refused poll or tap never advances the round); the Swift wrapper
runs the layout check before any C call, its standalone helpers included. JNI and C sessions are
handles in the section 10.10 table (object kind 3; 128 live sessions).

Golden vectors: `core/vectors/practice.json` (same generator): `constants`, 21 session
`configs` (12 random or edge scripts, plus targeted edge traces: a bad slot moving time, a
finished round taking no card, the expiry-side `Behind` protocol, seeds across the
signed 32-bit boundary up to `u32::MAX`, a round with three far-off taps beside a tight
cluster, and a 900 ms window where 300 ms off is a far-off GREAT hit), `steps` (every poll, tap and state read of scripted rounds, `[session, op, a,
b, out...]`), `reports` (report and histogram), `recommend`, `sanitize`, `remaining`,
`cards`, `prng`, `bounded`, `plan_counts` and `plan_events`.

### 14.9 Streak

The in-window streak is session state, so every host shows the same count. It starts at
0 each round. Each closed call sets it: a call judged inside the window (`hit`) adds one;
any other closed call, judged outside the window or expired for any reason (no tap, row
resting), resets it to 0. A stray, a locked tap or any other tap result leaves it.
Hosts read it from the event that closed the call (`EV_STREAK`, the value after that
call; -1 on every other kind) or `PracticeSession::streak`, and only draw it (the ring,
the count, the pop on an increase). It is not stored in the report.
