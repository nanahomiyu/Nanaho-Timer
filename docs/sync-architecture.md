# Sync architecture

This document explains how Nanaho Timer keeps a Windows PC, an Android phone
in Tokyo, and an iPad in Sydney all showing **the same centisecond** of
the same live timer.

## Goal

> The visible difference between any two devices showing the same battle
> timer should land inside **one centisecond tick** (10 ms), even when the
> devices are on different operating systems and different continents.

That is a tight target. The only way to hit it reliably is to:

1. **Anchor every device to true UTC**, not to each other. If both devices
   independently converge to within ±5 ms of UTC, they are automatically
   within ~10 ms of each other.
2. **Compute timer values from absolute UTC phase boundaries**, not from a
   locally decremented counter. A late-joining device must see the
   correct remaining time.
3. **Discipline the local monotonic clock** with the NTP offset + drift,
   so the timer keeps running between syncs and does not visibly re-jump
   on the next sync.
4. **Snap the display to centisecond boundaries** so 10 ms is the
   visible resolution. Two devices one millisecond apart will always
   show the same tick.

The rest of this document walks through the implementation.

## 1. NTP pool

We query multiple operator-diverse stratum-1 anycast services in parallel.
The list is identical on every platform (Python `sync.py`, Kotlin
`NtpSyncClient.kt`, Swift `NTPClient.swift`).

| Endpoint | Operator | Why it's in the pool |
|----------|----------|---------------------|
| time.cloudflare.com | Cloudflare | Global anycast, usually the lowest-RTT reply. |
| time.google.com | Google | Leap-smeared stratum-1 anycast; useful diversity. |
| time1/2.google.com | Google | Extra load paths to google's anycast. |
| time.apple.com | Apple | Widely peered; good Apple-region diversity. |
| time.nist.gov | NIST | US government reference; independent of the cloud vendors. |
| ntp.nict.jp | NICT (Japan) | Japan regional anchor for Tokyo / Seoul / Taipei users. |
| ntp.aliyun.com | Aliyun | Mainland China regional anchor. |

For a user in Japan, a query to Cloudflare may RTT 30 ms while NICT RTTs
5 ms — the weighted median pulls heavily toward the low-RTT regional
source, but Cloudflare + Google + Apple provide the cross-check that
prevents one operator's glitch from dominating the answer.

### Regional pool selection on cold start

The universal 8-server pool above is used in two places: (1) as the
steady-state "wide fallback" when Cloudflare-only returns no consensus,
and (2) as the cold-start probe when the OS timezone doesn't match a
regional anchor. For every other timezone we probe a **regional subset
first**, then fall back to the universal pool if the subset fails to
produce a synced consensus.

| Timezone prefix / id | Family | Hosts added beyond the universal pool |
|---|---|---|
| `Asia/Shanghai` (+ `Urumqi`, `Chongqing`, `Harbin`, `PRC`) | `cn` | `ntp.tencent.com`, `cn.pool.ntp.org`. **Google and NIST are dropped** because they are GFW-unreliable. |
| `Asia/Hong_Kong` | `hk` | `stdtime.gov.hk` (Hong Kong Observatory atomic clock) |
| `Asia/Tokyo` / `Japan` | `jp` | `ntp.nict.jp` promoted to primary |
| `Asia/Taipei` | `tw` | `time.stdtime.gov.tw`, `tock.stdtime.gov.tw` (Chunghwa Telecom stratum-1) |
| `Australia/*` / `Antarctica/Macquarie` | `au` | `0.au.pool.ntp.org`, `1.au.pool.ntp.org` (GeoDNS to nearest AU host) |
| anything else (UTC, US, EU, VPN egress, …) | `auto` | n/a — uses the universal pool |

This is a **cross-platform contract** — the mapping lives in
`sync.py::REGIONAL_POOLS` + `select_pool_by_tz`, Kotlin
`NtpSyncClient.selectPoolByTz`, and Swift `NTPClient.selectPoolByTz`.
Any change must land on all three. The fallback to `auto` self-corrects
VPN users with spoofed timezones — their regional subset returns no
consensus, the next round widens the pool, and RTT-weighted selection
picks whatever is actually fast from their egress.

**Windows-only wrinkle.** `datetime.now().astimezone()` on Windows
returns a `datetime.timezone` whose `str()` is the *localized* display
name (`中國標準時間` on a zh-Hant install, `東京 (標準時)` on ja, …) —
not an IANA id. The launcher therefore funnels the local tzinfo
through `core.sync.resolve_local_iana_tz` first, which:

1. Returns `tzinfo.key` if the platform already gave us a `ZoneInfo`
   (Linux / macOS / some Python configs).
2. Otherwise reads the English Windows registry timezone key name via
   `winreg` (`HKLM\SYSTEM\CurrentControlSet\Control\TimeZoneInformation\
   TimeZoneKeyName`, REG_SZ — present since Vista), regardless of the
   system display language, and maps it through `WINDOWS_TZ_TO_IANA`.
   This path avoids spawning `tzutil /g` (a ~126 ms subprocess) — the
   setup-screen poll calls it once per second, so a per-second subprocess
   spawn `--noconsole` PyInstaller build mode is unworkable. The winreg
   read is ~0.014 ms and returns the same English name. Do not regress
   to a `tzutil` subprocess.

   > **Note:** a subprocess-poll mode is *unsupported* under
   > `--noconsole` PyInstaller builds — without `CREATE_NO_WINDOW` it
   > flashes a cmd window per call, and with the flag it freezes the
   > GUI thread per call.
3. Falls back to `str(tzinfo)` if neither path resolves; pool
   selection then quietly downgrades to `auto`.

Microsoft does **not** maintain a separate "Hong Kong Standard Time"
registry zone — Beijing / Chongqing / Hong Kong / Macau / Urumqi all
share one "China Standard Time" entry. Without disambiguation, HK users
would land on the GFW-aware `cn` pool (no Google / NIST) and lose both
`stdtime.gov.hk` (their nearest stratum-1) and global stratum-1
diversity. `_resolve_windows_china_zone_iana` **combines two Windows
signals**, because neither is reliable alone (both are user-set and
frequently disagree): the **home region** (`GetUserDefaultGeoName`, the
ISO code under Settings → Time & language → Region) and the **display
language** (`GetUserDefaultLocaleName`). Decision order:

1. `geo == CN` → `Asia/Shanghai`. Physically on the mainland → the
   GFW-aware pool wins regardless of reading language.
2. `geo ∈ {HK, MO}` → `Asia/Hong_Kong` (Macau shares HK's anchors).
3. Region is absent or **inconsistent with this zone** — e.g. `geo ==
   TW` while the OS reports China Standard Time, which is impossible for
   a real Taiwan user (they get `Asia/Taipei` from a different registry
   zone). The region is noise, so defer to the language: `zh-HK`/`zh-MO`
   → Hong Kong, `*-CN` → mainland.
4. No clear signal → mainland default.

A geo-only version regressed the very common HK configuration of
*region = Taiwan* (shared Traditional Chinese, app-store availability)
with a `zh-HK` display language → it landed on mainland. A locale-only
version (the original) missed HK users on English (`en-US`) Windows.
The union of both signals catches both; the rest fall to the manual
Region override (next paragraph).

**Manual override.** When auto-detection is still wrong (a VPN, a
mis-set region, a country with no regional pool), the Windows setup
screen exposes a **Region** picker backed by `AppSettings.sync_region`
∈ `{detect, cn, hk, jp, tw, au, global}`. `resolve_provider_family`
maps it to a pool family (`detect` → `select_pool_by_tz`, `global` →
`auto`, else the regional family). The override is **NTP-pool-only** —
timer / battle-time math always uses the real OS timezone. A forced
regional choice also re-points the steady-state widen target at that
regional pool, so a mainland-CN user never widens onto GFW hosts even
in steady state. The override is available on all three platforms (iOS /
Android receive a clean IANA id from the OS and rarely misclassify);
both mobile platforms mirror the picker for VPN / travel cases: Apple
`SyncRegion.swift` (persisted at `allbtimer.apple.sync-region.v1`,
applied via `SharedRemoteClock.setSyncRegion`) and Android
`SyncRegion.kt` (persisted as `syncRegion` in the `nanaho_timer`
prefs, applied via `SharedRemoteClock.setSyncRegion`). All three
platforms share the same value set, the same NTP-pool-only semantics,
the same forced steady-state / widen-target behaviour, and an
immediate re-sync on change.

**The same fixed-offset object is unsafe for timer math too.** That
`datetime.timezone(...)` only knows the offset captured at startup —
it does not know the underlying DST rule. A session left running
across a transition (e.g. a Los Angeles user's app open across
March 8, 2026 02:00 → 03:00 PDT) would resolve "08:00 PM local"
against the static UTC-8 offset and shift the timer by exactly one
hour relative to wall-clock truth.

The launcher therefore **also** uses `resolve_local_iana_tz` for the
timer-math path. It builds `self.local_tz = ZoneInfo(iana_name)` via
the `_resolve_dst_aware_zone` helper. `ZoneInfo.utcoffset(dt)` walks
the tzdata table on every conversion, so a session that crosses a
DST boundary follows the rule. If IANA resolution fails (a localized
display name not in `WINDOWS_TZ_TO_IANA`) the helper falls back to
the original `datetime.timezone(...)` — still wrong across DST, but
no worse in that edge.

### Cold-start consensus floor

Even with the right regional pool selected, a cold-start round can
land in a degenerate state: only one fast server replies inside the
iburst window. The post-falseticker filter in
`accept_samples` / `NtpSyncClient.sync` / `NTPClient.sync` would still
return GREEN — the median has nothing to disagree with, so a single
operator with a low RTT and a wrong offset (stale, leap-smeared,
spoofed by an MITM VPN) cannot be rejected. Cold-start callers
therefore widen to the universal `auto` pool when the regional round
produced fewer than `MIN_CONSENSUS_SERVERS = 3` agreeing servers, in
addition to the existing `UNSYNCED` / `RED` widen trigger.

The signal is plumbed through:

- Python: `SyncEstimate.accepted_servers: tuple[str, ...]`
- Android: `ClockStatus.acceptedServerCount: Int`
- Apple: `SyncStatus.acceptedServerCount: Int`

The widen logic lives in the Windows sync loop
(`webui/sync_service.py`),
`SharedRemoteClock.kt::syncLoop`, and
`SharedRemoteClock.swift::runSyncLoop`. The threshold itself is a
**cross-platform contract** — keep `MIN_CONSENSUS_SERVERS` /
`minConsensusServers` aligned. Steady-state rounds (after first sync)
do not apply the floor: by then the disciplined clock has a baseline
and the falseticker filter has multi-round history per server to
compare against.

#### Zero-live-sample case

A regional pool whose hosts are all unreachable produces zero valid
samples in a round. `DisciplinedClock.estimate(accepted_servers=...)`
distinguishes `None` (passive snapshot — fall back to configured pool)
from `()` (a live round produced zero consensus — propagate verbatim):

- `DisciplinedClock.estimate(accepted_servers=...)` now distinguishes
  `None` (passive snapshot — fall back to configured pool) from `()`
  (a live round produced zero consensus — propagate verbatim).

- `DisciplinedClock.estimate(accepted_servers=...)` now distinguishes
  `None` (passive snapshot — fall back to configured pool) from `()`
  (a live round produced zero consensus — propagate verbatim).
- `accept_samples` returns `self.estimate(accepted_servers=())` on
  the no-live-server branch.
- The launcher's cold-start widen gate sees `0 < 3` and widens to
  `auto` even when the state machine still reports HOLDOVER.

Android/Apple already default `acceptedServerCount = 0` on the
zero-sample branch and do not need this fix.

### Sample-history scoping (Python ↔ Android/Apple parity)

Python's `DisciplinedClock` keeps `_sample_history` as a
per-server `deque(maxlen=MAX_SAMPLES_PER_SERVER)` to stabilise
per-server estimates across rounds. The earlier `accept_samples` then
iterated the *full* history dict — every server ever sampled — when
computing consensus. Cold start on a regional pool followed by
steady-state on `cloudflare-ntp` would still fold the regional
hosts' (now-stale) offsets into the consensus median, diverging
from Android `NtpSyncClient.kt::sync` and Apple
`NTPClient.swift::sync`, both of which only consider current-round
samples per server.

Python scopes consensus to `current_round_servers` (the set of
servers that returned a valid sample on the current `accept_samples`
call). The per-server deque is consulted *within* that set so
multi-sample stability is preserved, and stale hosts do not
influence the answer once they fall out of the active pool.

### NTP packet validation

Every incoming reply is checked against the transmit timestamp we echoed
into the outgoing packet. The response's **originate timestamp** (bytes
24–31) must equal the `tx` seconds + fraction we sent, otherwise the
packet is a spoof, a delayed duplicate, or a reply from a stale socket
and is dropped. All three implementations enforce this:

- Python `sync.py` — exact equality on the `(seconds, fraction)` tuple.
- Kotlin `NtpSyncClient.kt` — within 2 ms of the originate monotonic
  stamp (a tolerance band for the int64 conversion loss).
- Swift `NTPClient.swift` — exact equality on the raw `UInt32`
  `(seconds, fraction)` pair.

### Dual-stack address iteration

A hostname like `time.cloudflare.com` resolves to multiple addresses
(typically one IPv6 and one IPv4). When the first address is
unreachable (e.g. an IPv6 entry on a network that only reaches the
public Internet via IPv4) the probe falls back to the next resolved
address inside the same probe.

The earlier Python `sync.NtpClient.probe` and Kotlin
`NtpSyncClient.probe` captured the outgoing transmit timestamp
(`t1_wall_ns`, plus the packet bytes at offset 40) **once before**
the address loop. The IPv4 fallback then computed
`delay = (t4 - t1) - (t3 - t2)` against a `t1` from before the IPv6
attempt began — inflating the delay by the full timeout (1.2 s).
That always exceeded `HARD_MAX_DELAY_MS = 200 ms` so the sample was
silently dropped and the host looked dead, even though the IPv4 path
was perfectly healthy.

Both probes now regenerate the packet (and therefore the transmit
timestamp written at offset 40) inside the per-address loop. Apple's
`NTPClient` is unaffected because `NWConnection` resolves and
fails-over internally, never exposing a per-address loop.

## 2. Per-server estimate

For each endpoint we take up to `MAX_SAMPLES_PER_SERVER = 8` recent
samples. The per-server offset is a **squared-inverse-delay weighted
average** of the three lowest-RTT samples.

```
offset_server = Σ (w_i * offset_i) / Σ w_i
    where w_i = 1 / max(delay_i, 1)²
```

This is the standard "low RTT samples are exponentially more trustworthy"
estimator. The per-server bound is `max(delay/2, MAD(offsets))` so it
never under-reports uncertainty when the samples disagree.

## 3. Cross-server agreement (falseticker rejection)

Given per-server offsets we compute the median offset and the median
absolute deviation (MAD). Any server whose offset disagrees with the
median by more than

```
threshold = max(3 * MAD, 8 ms)
```

is dropped. The `8 ms` floor is tighter than the older `12 ms` floor — it
directly enforces the centisecond goal. If a server drifts by more than a
visible tick from the rest of the pool, we stop listening to it.

If every server ends up rejected (pathological case — network split) we
fall back to the unfiltered list rather than refuse to sync.

## 4. Disciplined local clock

`DisciplinedClock` keeps a local **monotonic reference** alongside a
computed UTC reference. Reading "now" is:

```
utc_now = utc_ref + (mono_now - mono_ref) * (1 + drift_ppm / 1e6) + slew
```

- `drift_ppm` is a rolling linear regression over the last 32 sync
  observations. Clamped to ±200 ppm so a single bad sample cannot push
  it into absurd territory.
- `slew` is a progressive "nudge" of up to ±50 ms applied over 0.75-10s
  after each sync so the visible clock never jumps backwards. Larger
  residuals (> 50 ms) are stepped atomically instead because the user is
  already way off and a slow slew would lie.

## 5. State machine

On every call to `status()` the clock reports one of:

| State    | Meaning | Threshold |
|----------|---------|-----------|
| UNSYNCED | Never got a good sync this session | lastGoodSync is nil |
| HOLDOVER | Last sync was > 60 s ago | ageMs > 60_000 |
| GREEN    | Uncertainty within one centisecond | ≤ 12 ms |
| YELLOW   | Uncertainty within one tick | ≤ 25 ms |
| RED      | Uncertainty above a tick | > 25 ms |

Every UI surface maps these exact strings to a pill/chip — Windows,
Android, and Apple use the same four labels and the same thresholds, so
the user sees a consistent story across platforms.

**Setup-screen wording contract.** All three platforms use the same
numeric rule when rendering the sync message on the setup screen:

| Uncertainty | Wording |
|-------------|---------|
| ≤ 10 ms | `status_locked_body` — "locked" phrasing |
| ≤ 25 ms | `status_syncing_body` — "syncing" phrasing |
| > 25 ms | `status_degraded_body` — "degraded" phrasing |

The state machine label (GREEN/YELLOW/RED) and the setup-screen wording
are decoupled on purpose: GREEN covers up to 12 ms but the user-facing
"locked" wording is reserved for the tighter ≤ 10 ms band so the 10–12 ms
grey zone does not read as "perfectly in sync".

## 5a. Uncertainty model parity

Uncertainty is the sum of four bounds:

```
uncertainty_ms = network_bound + drift_bound + presentation_bound + scheduler_bound
```

Only `network_bound` and `drift_bound` vary with runtime conditions. The
other two are characteristics of the platform's scheduler and render
pipeline, and they must be identical across Python, Kotlin, and Swift,
otherwise the same network gets a different GREEN/YELLOW/RED label on
different platforms. The canonical values are:

| Parameter | Value | Rationale |
|-----------|-------|-----------|
| `frame_rate_hz` | 120.0 | Covers ProMotion iPads, 120 Hz Android flagships, and modern Windows high-refresh monitors. Gives `presentation_bound = 1000 / 120 / 2 = 4.17 ms`. |
| `scheduler_bound_ms` | 0.6 | Empirical worst-case UI scheduler jitter under light load. |

These are instantiated identically in:

- `src/allb_timer/webui/app.py` (current Windows UI) →
  `DisciplinedClock(frame_rate_hz=120.0, scheduler_bound_ms=0.6)`
- `mobile/android/.../SharedRemoteClock.kt` →
  `DisciplinedClock(frameRateHz = 120.0, schedulerBoundMs = 0.6)`
- `mobile/apple/.../SharedRemoteClock.swift` →
  `DisciplinedClock(frameRateHz: 120.0, schedulerBoundMs: 0.6)`

Python clamps `scheduler_bound_ms` to `[0.1, 6.0]` rather than the
earlier `[1.0, 6.0]` so a 0.6 ms value is preserved instead of silently
rounded up to 1.0 — otherwise Windows would report a higher uncertainty
than the mobile clients for the same network.

## 6. Cold-start strategy

The first sync is the hardest. We cannot assume anything about which
operator has the best path from the user's network; we also cannot afford
to make the user stare at a greyed-out Start button for 10 seconds.

Strategy: **first sync uses the full `auto` pool in parallel**, giving
the consensus filter 8 simultaneous data points. Python/Kotlin/Swift all
now issue the burst as concurrent sockets (Python thread pool, Kotlin
`async {} / awaitAll()`, Swift `withTaskGroup`). On a healthy network the
disciplined clock is GREEN in roughly `timeout_ms` + a few milliseconds.

Subsequent syncs narrow to Cloudflare only (saves bandwidth, lower
jitter). If the uncertainty creeps back over 18 ms we automatically
widen back to the full pool.

## 7. Timer surface rules

Derived timer text:

- Computed from **absolute UTC phase boundaries** so a late join produces
  the correct remaining battle time.
- Snapped to 10 ms boundaries before formatting, so two devices one
  millisecond apart render the same tick.
- Rendered with tabular-digit typography so the number never jitters
  horizontally (this is why we ship Inter Bold and fall back to
  monospaced-digit variants of the system font).

Per the simplified UX rule:

- The live timer surface on every platform shows **only the timer text**.
- The sync quality state is surfaced only on the setup screen, as a small
  chip. It is never placed on top of the live timer.

## 8. What this architecture does NOT try to do

- **It does not try to rendezvous through a coordinator.** The older
  coordinator-backed strict mode is on ice. We found that the moment we
  ship a backend that every device must reach, non-technical users
  cannot use the app. True UTC is already a global, free rendezvous
  point; every device converging to it is enough.
- **It does not attempt sub-millisecond accuracy.** The display is
  centisecond-snapped; stretching for 1 ms would not change what a human
  sees and would regress robustness to packet jitter.
- **It does not assume emulator-visible lag equals clock error.** The
  Android build adds a small *presentation* compensation (≈ 120 ms) only
  when running under an emulator — the emulator's composition pipeline is
  visibly late even when the disciplined clock is correct. Real hardware
  paths on Android render the disciplined clock directly, matching the
  Windows launcher and the Apple PiP / fullscreen surfaces. Android does
  NOT apply a real-device display lead — direct render keeps it
  centisecond-aligned with the other platforms.

## 10. Warm-start offset cache

Each client persists the last known-good offset to its settings store,
and on the next launch seeds the disciplined clock before any NTP packet
goes out. The UI then reports `HOLDOVER ±Xms` immediately and the first
real NTP reply collapses `X` to the GREEN band in one round-trip.

| Platform | Storage | Keys |
|---|---|---|
| Windows | `~/.nanaho_timer.json` under `offset_cache` | `offset_ms`, `uncertainty_ms`, `drift_ppm`, `wallclock_at_save_utc_ms`, `host_ips` |
| Android | `nanaho_timer` SharedPreferences | `offsetCache.offsetMs`, `offsetCache.uncertaintyMs`, `offsetCache.driftPpm`, `offsetCache.wallclockAtSaveUtcMs` |
| Apple | `UserDefaults` standard | `NanahoTimer.offsetCache.offsetMs`, `NanahoTimer.offsetCache.uncertaintyMs`, `NanahoTimer.offsetCache.driftPpm`, `NanahoTimer.offsetCache.wallclockAtSaveUtcMs` |

**Freshness rule** (cross-platform contract): a cache older than
**7 days** is discarded and the client falls back to SEARCHING. The
seed uncertainty is inflated by `sqrt(saved² + drift·age²) + 50 ppm·age`
so a device that sat unpowered for a day reports an honest bound rather
than a confidently-wrong small one.

**Persistence cadence**: every successful sync round (state ∈ {GREEN,
YELLOW, RED}) may write the cache, throttled to once per 30 s to avoid
wear on Android flash and Windows disk I/O. Python writes atomically via
`tempfile + os.replace`; Android uses `SharedPreferences.apply()`; Apple
uses `UserDefaults` which is atomic by default.

**State after seeding**: the state machine reports `HOLDOVER` until the
first live observation lands, regardless of how tight the seeded
uncertainty is. This is deliberate — a seeded offset is strictly less
trustworthy than a fresh NTP packet, and the UI should say so.

## 11. iburst cold acquisition

On cold start (first sync round after launch) every client uses an
**iburst** cadence of **4 packets per host spaced 2 s apart** against
the regional pool chosen in §1. The iburst cap is a cross-platform
constant — `IBURST_PACKETS_PER_HOST = 4`,
`IBURST_INTRA_PROBE_SPACING_MS = 2000` — and stays comfortably inside
NICT Japan's public-pool policy of ≤20 requests/hour/client.

## 12. Steady-state cadence

After the first sync round, the sync loop enters steady state. Three
cross-platform contracts govern steady-state behaviour:

### 12.1 Sleep ladder (15 / 30 / 60 s)

The sync loop sleeps between rounds based on the disciplined clock's
current state and uncertainty:

| Condition | Sleep | Rationale |
|---|---|---|
| `UNSYNCED` or uncertainty > 20 ms | 15 s | Need a fresh sample urgently |
| uncertainty > 10 ms | 30 s | Tightening, but not critical |
| uncertainty ≤ 10 ms (steady GREEN) | 60 s | Clock is stable; no rush |

At 50 ppm drift (worst-case crystal spec), 60 s adds only 3 ms of
error — well under the 12 ms GREEN ceiling. The 15/30/60 s ladder
also lets the cellular radio enter idle between polls (TailEnder
study: 60% of radio energy is tail at <30 s intervals), cutting
battery drain ~70-80% versus the old 4/7/15 s cadence.

This is identical on all three platforms — Python
`sync_service.py::steady_state_sleep_seconds`, Kotlin
`SharedRemoteClock.kt`, Swift `SharedRemoteClock.swift`.

### 12.2 Burst parameters

| Path | Rounds | Burst | Skip hosts | Spacing |
|---|---|---|---|---|
| Cold-start iburst (regional pool) | 1 | 4 | — | 2000 ms |
| Manual re-sync (user taps Re-sync) | 2 | 5 | — | 80-90 ms |
| Steady-state Cloudflare primary | 1 | 3-4 (4 if uncertainty > 8 ms) | — | 90 ms |
| Steady-state widened (uncertainty > 18 ms) | 1 | 5 | `STEADY_STATE_SKIP_HOSTS` | 90 ms |
| UNSYNCED retry (auto pool) | 1 | 5 | `STEADY_STATE_SKIP_HOSTS` | 90 ms |

`STEADY_STATE_SKIP_HOSTS` is an immutable set containing `ntp.nict.jp` — excludes
NICT from the widened and UNSYNCED-retry paths to respect its
≤20 req/hr/client public-pool policy. NICT is still used during
cold-start iburst (4 packets, well under the cap) and manual re-sync
(rare, user-initiated).

### 12.3 Kiss-o'-Death detection (RFC 8633 §5.4)

If an NTP server returns a packet with `stratum == 0`, the 4-byte
ASCII "kiss code" at byte offset 12 tells the client to back off:

| Kiss code | Backoff | Constant |
|---|---|---|
| `RATE` | 1 hour | `KOD_BACKOFF_RATE_S = 3600` |
| `DENY` / `RSTR` | 24 hours | `KOD_BACKOFF_DENY_S = 86400` |
| any other | 1 hour (conservative default) | `KOD_BACKOFF_RATE_S` |

Backed-off servers are skipped at the `probe()` level until the
backoff expires (monotonic-clock-based, per-server). Without this, a
rate-limited server gets re-probed at the same rate, escalating to a
potential permanent ban (NICT: "we may reject the use of the
service").

This is identical on all three platforms — Python `sync.py::NtpClient`,
Kotlin `NtpSyncClient.kt`, Swift `NTPClient.swift`.

## 13. File map

| Concern | Windows | Android | Apple |
|---------|---------|---------|-------|
| NTP probe | `src/allb_timer/core/sync.py` | `mobile/android/.../NtpSyncClient.kt` | `mobile/apple/.../NTPClient.swift` |
| Disciplined clock | `src/allb_timer/core/sync.py::DisciplinedClock` | `mobile/android/.../DisciplinedClock.kt` | `mobile/apple/.../DisciplinedClock.swift` |
| Shared tick stream | `src/allb_timer/webui/app.py` (owns one clock instance) | `mobile/android/.../SharedRemoteClock.kt` | `mobile/apple/.../SharedRemoteClock.swift` |
| Timer math | `src/allb_timer/core/simple_timer.py` | `mobile/android/.../SessionTimeline.kt` | `mobile/apple/.../SessionTimeline.swift` |

When changing any of these, change all three — the visible-delta
guarantee only holds if the platforms agree semantically.

## 13. Live timezone refresh

The disciplined clock works in UTC, but every timer surface renders
*local* wall clock — so a mid-session zone change (travelling, edits to
OS tz settings, network-derived tz update, DST flip within the same
zone) must reach the timer math, the surfaces, and the displayed
`UTC±HH:MM` label without restarting the app.

| Surface | Listener | Action |
|---------|----------|--------|
| Windows launcher | tz watcher daemon thread (`webui/app.py`) | If IANA changed: rebuild `self.local_tz` via `_resolve_dst_aware_zone`, refresh tile, push new zone into the floating overlay via `update_preferences(local_tz=...)` / re-push boundaries to all WebView2 windows. If only the offset changed (same-zone DST flip): refresh the tile only — `ZoneInfo` already follows the rule for math. |
| Android `OverlayService` + `FullscreenTimerActivity` | `BroadcastReceiver` on `Intent.ACTION_TIMEZONE_CHANGED` | Rebuild `SessionTimeline` with the same `battleTime` against `ZoneId.systemDefault()`. |
| Apple `TimerAppModel` | Combine subscription on `.NSSystemTimeZoneDidChange` (zone identifier change) + per-tick `secondsFromGMT()` poll inside `refresh(from:)` (same-zone DST flip) | Update `timeZoneId` + `timezoneLabel`. Cached `DateFormatter` and `SessionTimeline` invalidate via their cache keys and rebuild on next 100 Hz tick. |
| Apple `PiPTimerSheet` | `.onChange(of: timeZoneId / battleTime / pipFrameRate)` | Re-issue `pipController.configure(...)` so the long-lived `cardTextProvider` closure recaptures a fresh `SessionTimeline`. |

`NSSystemTimeZoneDidChange` does *not* fire for same-zone DST
transitions — that is why Apple also polls `secondsFromGMT()`. Windows
similarly only triggers a tile refresh when the IANA name *or* the
offset changed.

## 14. Thread-safety contracts (Python-only)

The Windows app persists settings and runs NTP rounds from two
threads (pywebview worker threads + background sync loop, plus the
manual re-sync worker). Two contracts keep this race-free:

- **`_atomic_write_json` per-call temp suffix.** The temp filename
  embeds `pid + uuid_hex`, so concurrent saves from the UI handler and
  `_maybe_persist_offset_cache` cannot race on a shared `.tmp` path.
  `os.replace` collapses concurrent successful writes to last-writer-
  wins.
- **`SettingsBus` is the single-writer guard.** pywebview invokes bridge
  methods on worker threads and the sync daemon persists the offset
  cache from its own thread; every read-modify-write of `AppSettings`
  goes through `SettingsBus.mutate` (RLock held across mutation + save).
- **`DisciplinedClock.sync(provider_family=...)` keyword.** Per-round
  pool selection is stack-local; the sync loop does not mutate
  `clock.provider_family`. The returned `SyncEstimate` is stamped with
  the resolved family so labels match what was actually probed.

## 15. Defensive parsing

Persisted user input may be malformed (corruption, restore from older
format). Each platform falls back to a default rather than crashing the
first composition path:

- **Android `MainActivity`**: wraps `SessionTimeline.splitBattleTime(savedConfig.battleTime)`
  in `runCatching` and falls back to `splitBattleTime(defaultBattleTime())`.
- **Windows `AppSettings`** and **Apple `TimerAppModel`**: persisted
  values are validated when read; both already gate composition behind
  the parser.
