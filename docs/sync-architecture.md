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
   within about 10 ms of each other.
2. **Compute timer values from absolute UTC phase boundaries**, not from a
   locally decremented counter. A late-joining device must see the
   correct remaining time.
3. **Discipline the local monotonic clock** with the NTP offset + drift,
   so the timer keeps running between syncs and does not visibly re-jump
   on the next sync.
4. **Snap the display to centisecond boundaries** so 10 ms is the
   visible resolution, and **redraw on a grid locked to the synced
   second** (section 7a) so every device changes the same digit at the
   same instant whatever its frame rate.

Since v2.0.0 every sync rule (packet checks, sample filter, disciplined clock,
pools, round policy, server rate limits, warm-start cache validation, the browser's
HTTPS samples) is specified once in `docs/core-contracts.md` section 10 and
implemented once in the shared Rust core (`nanaho_core::sync`). This document
explains how the pieces fit together and what each host does; section 10 has the
exact numbers and wins wherever the two disagree.

## 1. Architecture: a sans-IO core, one I/O driver per host

The core never touches a socket, a clock, a file or a thread. Each host feeds it
readings and carries out what it asks for:

| Lives in the core (`core/crates/nanaho_core/src/sync/`) | Lives in each host |
|---|---|
| `packet.rs`: NTP request / reply codec, reply validation, era mapping, offset / delay | DNS resolution and the UDP send / receive (HTTPS `fetch` in the browser) |
| `pools.rs`: the 17-server table, pool families, `select_pool_by_tz`, the Sync Region mapping, per-server courtesy limits | Reading the monotonic and the wall clock (t1 / t4 stamps, `poll` times) |
| `filter.rs`: one round's samples to one observation (per-server estimate, falseticker rejection) | Persisting the warm-start cache record and loading it at launch |
| `clock.rs`: the disciplined clock (`Discipline`), its copyable render model `ClockModel`, status, warm-cache seed / snapshot, and `RoundClock` (a clock fed sample by sample) | Lifecycle events: resume, OS zone change, Sync Region change, Re-sync button |
| `engine.rs`: `SyncEngine`, the round policy (kinds, bursts, spacing, timeouts, widen, retry, ladder), courtesy enforcement, KoD backoff, the persist throttle | UI: the sync chip, labels and wording on the setup screen |

The engine is a state machine the host drives:

1. `poll(now_mono)` returns `Send { host, token, timeout_ms }` (probe that server
   now), `Done` (a round finished: read `last_report()`), or `Wait { until }`
   (nothing to do before that monotonic instant).
2. For each `Send` the host builds `request_packet(t1_wall)` at the moment of the
   send, sends it, and reports the reply bytes with both stamps through
   `on_reply(token, bytes, t1_wall, t1_mono, t4_wall, t4_mono)`, or `on_no_reply(token)`
   on a timeout, DNS or socket failure. The engine validates the reply itself.
3. A round report carries the round kind, the family probed, the status, the kept
   servers (`kept_mask`), the sample count and whether the host should persist
   `snapshot()` now.

One round runs at a time and nothing in the engine blocks or allocates. The render
path reads the clock, never the policy: Android and Apple copy the engine's
`ClockModel` (reference instants, drift, slew) after every round and evaluate it with
the pure core function (`clockUtcNs` / `nanaho_clock_utc_ns`) on the render thread,
so a frame never waits on the engine's lock. The desktop Rust host
(`desktop/src-tauri`) links `nanaho_core` directly, publishes `ClockModel` into
`SharedClock` (locked only to copy), and exposes `get_clock_model`
(`ClockModelSnapshot` + monotonic revision counters). Each desktop WebView page
(`ui/src/desktop/desktopClock.ts`) runs the core's synchronous WASM `ClockModel`
export (`core/bindings/wasm`, `+331 B` gz) to project drift and mid-slew curves
locally with zero per-frame IPC: a 10 s watchdog (`WATCHDOG_MS = 10_000`) confirms
the `performance.now()` <-> host `mono_ns` mapping while visible (**18 IPC/min**
across all 3 visible windows (Setup, Overlay, Orders) and **0 IPC/min** when
hidden or minimized, while Tauri `clock-changed` wire pushes (dispatched as
`clockChanged` in the renderer) trigger an immediate 3-probe re-anchor. The
browser app has no engine at all; it reads its page's `SyncClock` (a
`RoundClock`, section 2.4).

## 2. Host drivers

### 2.1 Driver rules (every native host)

The native Rust desktop host
(`desktop/src-tauri/src/{sync_driver,probe,time_source,zone,schedule,windows_zones_data}.rs`),
Android (`SyncDriver.kt`), and Apple (`SyncDriver.swift`) implement the same driver
contract.

- **One driver thread** (`nanaho-sync`) alone calls `poll`, `on_reply` and
  `on_no_reply` (on desktop, a dedicated OS thread runs a single-threaded Tokio
  `LocalSet` owning `SyncEngine` and `Prober<OsNetwork>`, while a separate
  `nanaho-reports` thread pushes events and writes the warm cache so disk or
  UI work never delays receive stamps). Probe tasks/workers only do I/O: they stamp
  t1 next to the send and t4 next to the receive, then deliver the outcome. The
  driver waits until the engine's `until`, clamped to 60 s, or a wake (reply,
  Re-sync, region change, zone change, resume, stop). Each step is caught and
  logged; a failing step never kills the loop.
- **One datagram per engine `Send`** (core-contracts 10.2), so the courtesy limits
  hold for what actually leaves the device:
  - resolved addresses are cached per host name (`getaddrinfo` / `getAllByName`
    with no family hint, so NAT64 networks get their synthesized IPv6 addresses);
  - a Send starts at the address that last answered;
  - it falls through to the next address only when nothing left the device (no
    socket or no path for that address, the send failed locally), with a fresh t1
    and a fresh request;
  - a Send that went out and got no answer is spent, and moves the host's next Send
    to an address not yet tried since the last answer, of the other family first (a
    black-holed IPv6 route recovers on IPv4 one Send later; with `[v6-A, v6-B,
    v4-C]` and only B reachable, B still gets its turn);
  - a local failure spends its address for the cycle too, and every attempt skips
    spent addresses (with `[v4 failing locally, v6-A silent, v6-B reachable]` the
    next Send reaches B instead of falling through to A again);
  - addresses are resolved again after a resolve error, once every one of them is
    spent since the last answer, or when a Send found none it could send on (a
    network change left the cache without a route);
  - a Send that cannot leave within **500 ms of its poll** (slow DNS, a saturated
    probe pool, a slow socket call, a network path that is not ready) is reported as
    no reply instead of being sent late, and keeps the cached addresses; the check
    is made on the `t1_mono` stamp handed to the send (after the socket call, the
    `t1_wall` read and the packet), on every fallback attempt;
  - a datagram whose originate field does not echo the request is ignored (a stray
    or late reply); the core checks everything else.
- **Courtesy on the wire.** Because a Send may leave up to 500 ms after its poll,
  the engine spaces rate-limited servers by their minimum interval plus that window
  (core-contracts 10.6), preserving minimum spacing at the socket boundary even behind
  slow DNS lookups or fallback address attempts.
- **Reports to UI.** Payload `kind` is `manual` (or `manual-failed` when the manual
  round kept no server, whatever state the clock was already in) for a round the
  user asked for (Re-sync, Sync Region), else `auto`: a resume round is the engine's
  own and reports `auto`, and a detected suspend resets the published `kind` to
  `auto` at once (the setup screen reads `kind` before `state`, so a Re-sync outcome
  must not stay on screen under HOLDOVER); `acceptedServers` = the report's kept hosts. When `report.persist` is set
  the host writes `snapshot()` as its warm-start record. A round's status carries the
  slew still to land (5); hosts that publish status per round publish it again when
  the model's `slew_end` passes. Between rounds the bound keeps growing (holdover,
  the drift bound), so every setup screen refreshes status every 2 s while visible,
  and never while hidden: desktop `Driver::watch_status` (`STATUS_INTERVAL_NS = 2 s`
  while the setup window is shown), Android `rememberChipStatus` (`SetupScreen.kt`),
  Apple `SharedRemoteClock.refreshStatus` from `ContentView`; the browser app's own
  2 s heartbeat pushes it. The re-read changes the reading only: no re-align, and
  the Re-sync outcome follows the rounds' own reports.
- **Lifecycle.** Region change: `set_region(tz, region)`, which queues the manual round
  itself (a follow-up round even during a manual one) and advances `NetworkEpoch` on
  desktop so cached addresses are discarded. OS zone change: `set_zone` /
  `setTimeZone` (it updates the detected family, which only the cold round uses).
  Suspend: every host runs a `SleepWatch` before each poll and before queued replies
  reach the engine, handing a detected suspend to `on_resume` (6.2). On desktop, the
  1 Hz `nanaho-zone` thread (`zone` module in `desktop/src-tauri/src/`) wakes the
  sync driver every second so `SleepWatch::check` runs within 1 s of a device wake
  even during a 60 s engine wait.
- **Only while in use (mobile — PiP/live-surface clock hold).** A phone sends NTP
  only while something of the app is in use; otherwise its driver parks and waits for
  an event, keeping the engine and published model for the next use. NTP sync stays
  continuously active whenever a live timer surface (iOS PiP, fullscreen, or practice;
  Android floating overlay or active Activity) is running.
  - **Apple (iOS):** `ClockUse` (`mobile/apple/AllBTimer/ClockUse.swift`, held at
    `SharedRemoteClock.use`, paired with `IdleTimerHold` for screen-awake) maintains a
    token-based active-owner refcount (`ClockUse.Token`, `acquire()` / `release(_:)`),
    held by `PiPTimerController`, `FullscreenTimerView`, and `PracticeController`.
    `ClockUse` parks the sync driver (`driver.park()`) **only** when `owners.isEmpty`
    AND `ClockUse.isBackground(app.applicationState, scenes:)` confirms the app and
    every connected scene are unambiguously `.background`, after a **10 s grace
    period** that re-verifies both conditions on expiry. While PiP runs in the
    background its token keeps `owners` non-empty so PiP sync never pauses; returning
    to foreground (`willEnterForegroundNotification`) always triggers
    `onDeviceAwake()` for sleep and stale-path checks without disturbing PiP's queued
    video.
  - **Android:** `ClockSeed.users` (`ClockUsers`) counts every started Activity that
    seeds the clock and the floating timer (`OverlayService`) from creation to
    destruction; the driver stops 10 s after the last one leaves, so a rotation or
    screen switch never stops it, and it stays one thread throughout (a quick stop
    and start never runs two loops). On the next use a clock that went HOLDOVER
    publishes that status and gets a manual round at once.
- **One monotonic source everywhere**, one that keeps counting through device sleep
  where the platform has one: Android `SystemClock.elapsedRealtimeNanos()`, Apple
  `mach_continuous_time()`, desktop Rust `desktop/src-tauri/src/time_source.rs`
  (`CLOCK_BOOTTIME` on Linux, `QueryPerformanceCounter` on Windows,
  `CLOCK_MONOTONIC_RAW` via `clock_gettime_nsec_np` on macOS).

### 2.2 Per-host drivers

| Host | Driver (I/O) | Engine binding | Render read | Triggers |
|---|---|---|---|---|
| Desktop (Windows / Linux, Tauri v2) | `desktop/src-tauri/src/{sync_driver,probe,time_source}.rs`: `nanaho-sync` OS thread + Tokio `LocalSet`, `Prober<OsNetwork>` (`tokio::net::UdpSocket`, bounded DNS pool `LOOKUP_THREADS = 8`), separate `nanaho-reports` thread | Direct Rust linking of `nanaho_core::sync::SyncEngine` (zero FFI) | `SharedClock::capture` -> `get_clock_model` -> `ui/src/desktop/desktopClock.ts` projecting synchronous WASM `ClockModel` (`core/bindings/wasm`, `+331 B` gz); 10 s watchdog = **18 IPC/min** across 3 visible windows, **0** when hidden/minimized; immediate refresh on Tauri `clock-changed` (renderer `clockChanged`) | Re-sync -> `Driver::resync`, region -> `Driver::set_region`, 1 Hz `nanaho-zone` thread waking `sync_driver` + updating `LocalZone`, `SleepWatch::check` before every poll and queued outcome |
| Android | `SyncDriver.kt`: driver thread + bounded probe pool; `UdpProbe` on `DatagramSocket` | JNI `NanahoCore.syncEngine*` through `SyncEngine.kt` | `@Volatile ClockModel` copy, `NanahoCore.clockUtcNs` on the `nanaho-clock-tick` thread | `ACTION_TIMEZONE_CHANGED` -> `setTimeZone`, `ACTION_SCREEN_ON` -> `onDeviceAwake` (wakes the driver; manual round from HOLDOVER), `checkResume` before every poll, region -> `setSyncRegion`, `ClockSeed.users` first user / 10 s after last -> `setInUse` (2.1) |
| Apple (iOS + macOS) | `SyncDriver.swift`: driver thread + `OperationQueue` (16 probes, `.userInitiated`); `UdpProbe` over Network framework flows (2.3) | C ABI `nanaho_sync_engine_*` through `SyncEngine.swift` | `OSAllocatedUnfairLock<NanahoClockModel>` copy, `nanaho_clock_utc_ns`, read by `frameTick` off the main actor | iOS `ClockUse` (`ClockUse.swift`: active-owner refcount protecting PiP/fullscreen/practice, 10 s background grace, `willEnterForeground` -> `onDeviceAwake`) / macOS `NSWorkspace.didWake` -> `onDeviceAwake`, `SleepWatch` before every poll (`beforeStep`), `NSSystemTimeZoneDidChange` -> `setTimeZone`, region -> `setSyncRegion` |
| Browser app | HTTPS bursts (2.4) | WASM `SyncClock` from the separate `nanaho_wasm_sync` module | the page's one `SyncClock` | becoming visible, resume heartbeat, Re-sync, Sync Region change |

The Android and Apple wrappers keep their 1.2.x public names where the UI uses them
(`SharedRemoteClock`, `ClockStatus` / `SyncStatus`, `OffsetCache`); the
`SharedRemoteClock` objects now hold the engine, the driver, the model copy, the
published status and warm-cache persistence. `isResyncing` / the disabled Re-sync
button follow the engine's `manual_busy`.

### 2.3 Apple: one Network framework flow per address

Apple's `UdpProbe` keeps the per-Send address choice of contracts 10.2 but sends
through the Network framework instead of BSD sockets. Apple TN3151 names the Network
framework the best choice for UDP flows and says the resolve-then-connect pattern
does not support on-demand connections such as VPN On Demand. An IP-literal flow is
still resolve-then-connect, so this moves to the recommended API without claiming
VPN On Demand support (connect-by-name would lose the per-address choice of 10.2).

- Addresses still come from `getaddrinfo` with `AF_UNSPEC` and the host name, in
  resolver order. Each send attempt opens an `NWConnection` (`NWNtpSocket`,
  `NWParameters.udp`) to **one resolved IP literal** and port 123.
- The flow must reach `.ready` before t1 is stamped, so the transmit timestamp is
  never stale. Not ready by the 500 ms late-send limit: the Send is reported as no
  reply and the addresses are kept. `.waiting` / `.failed` / `.cancelled`: no path
  to that address, nothing left the device, try the next address.
- The send completion is awaited for up to 200 ms; without a verdict the datagram
  counts as sent (a second datagram is never risked).
- t4 is stamped inside the `receiveMessage` callback, where the datagram is
  delivered, not when the probe thread wakes.
- Caveat: the flow is not connect-by-name (a by-name flow would let the system pick
  the address, which 10.2 forbids), so a VPN On Demand rule that matches on a domain
  is still not triggered by these probes.

### 2.4 Browser app (HTTPS time)

Browsers cannot send UDP. The browser app (served from the project website) bursts
HTTPS requests to two time authorities (Vercel
`/api/time*`, and Cloudflare's `speed.cloudflare.com/__down?bytes=0` receipt stamp)
and feeds each answer into the core's filter and clock as an NTP-style exchange
(`SyncClock.addExchange`, `endRound`). The sync WASM is a second wasm-bindgen
module, `core/bindings/wasm_sync` (`nanaho_wasm_sync`: `SyncClock` over
`RoundClock`, `hostId`, `selectPoolByTz`; i64 ns cross as BigInt), used only by the
browser app, so the Windows app's WebView2 bundle does not carry it.

The host keeps the native shape: 4 samples per authority 120 ms apart (plus one
discarded warm-up request on the first round), the native 15 / 30 / 57 s ladder
(`SyncClock.ladderMs`), one round at a time, a warm-start cache in `localStorage`
(`nanaho.web.syncCache.v1`, same record keys as Windows), a round on becoming visible
and on resume, rounds while an overlay is up even when the page is hidden, and the
Detect label from the core's `selectPoolByTz`. Cloudflare's worker dwell
(`cfSpeedWorker` in `server-timing`) becomes `t3 - t2`; the core refuses a server time
outside 2020 to 2100. Each Re-sync is numbered and answered by its own round, and every
frame reads the clock synchronously (`clock_projector`). A Sync Region change starts a
round against the new authority and keeps the current clock. Exact stamping rules:
core-contracts 10.9.

Resume detection runs in the core, not the page: the WASM `SyncClock` wraps a
`BrowserClock` (a `RoundClock` behind `watch::SuspendWatch`), and every call the page
makes (`observe` on the heartbeat, a visibility change or a status read,
`addExchange`, `endRound`) passes `(Date.now(), performance.now(), visible)`, so the
watch runs before the call does anything else. A wall clock that outran
`performance.now()` by at least 1 s is an uncounted sleep; a visible heartbeat at
least 5 s late is a counted one (browsers whose `performance.now()` counts sleep).
Hiding the page drops the heartbeat baseline and showing it starts a new one, so a
throttled hidden tab does not read as a sleep on its return. The resume reads
HOLDOVER at once and sets the boundary (core-contracts 10.1): the round waits until a
request would be stamped strictly past it, exchanges at or before it are refused, and
one recovery round runs per burst of resumes. A round's samples span at most 10 s
(`ROUND_SPAN_NS`), so a round stretched by hidden-tab throttling cannot fold minutes
of drift into one observation.

## 3. Pools, Sync Region and forced regions

### 3.1 Pools

The core holds one table of 17 servers (`HOSTS`, the host id crossing every FFI) and
ten families. Each regional family is a standalone list in cold-start order, not a
delta on `auto`:

| Family | Chosen for (`select_pool_by_tz`) | Hosts, cold-start order |
|---|---|---|
| `auto` | anything without a regional anchor (UTC, Europe, non-US `America/*`, VPN egress) | time.cloudflare.com, time.google.com, time.apple.com, time.nist.gov, ntp.nict.jp, ntp.aliyun.com |
| `cloudflare-ntp` | steady rounds only | time.cloudflare.com |
| `cn` | `Asia/Shanghai`, `Asia/Urumqi`, `Asia/Chongqing`, `Asia/Harbin`, `PRC` | ntp.aliyun.com, ntp.tencent.com, time.apple.com, time.cloudflare.com, cn.pool.ntp.org |
| `hk` | `Asia/Hong_Kong` | stdtime.gov.hk, time.cloudflare.com, time.apple.com, time.google.com, ntp.nict.jp |
| `mo` | `Asia/Macau` | time.smg.gov.mo, stdtime.gov.hk, time.cloudflare.com, time.google.com, time.apple.com |
| `jp` | `Asia/Tokyo`, `Japan` | ntp.nict.jp, time.cloudflare.com, time.google.com, time.apple.com |
| `tw` | `Asia/Taipei` | time.stdtime.gov.tw, tock.stdtime.gov.tw, time.cloudflare.com, time.google.com, ntp.nict.jp |
| `my` | `Asia/Kuala_Lumpur`, `Asia/Kuching` | mst.sirim.my, 0.my.pool.ntp.org, time.cloudflare.com, time.google.com, time.apple.com |
| `au` | `Australia/*`, `Antarctica/Macquarie` | 0.au.pool.ntp.org, 1.au.pool.ntp.org, time.cloudflare.com, time.google.com, time.apple.com |
| `us` | an explicit list of US zones plus `US/*` (`America/*` is shared with Canada and Latin America, so never a prefix) | time.nist.gov, time.cloudflare.com, time.google.com, time.apple.com, 0.us.pool.ntp.org |

`auto` is six independent operators. Google appears under one name only
(`time.google.com`): its servers smear leap seconds over 24 h, and the 1.2.x pool
listed `time1` / `time2.google.com` as well, which gave one smeared upstream three
votes (core-contracts 10.7). `cn` carries no Google, NIST or NICT
(CN-international UDP throttling pushes their round trips past the 200 ms cap);
`mo.pool.ntp.org` has no servers and is not used. Cloudflare is in every pool, which
is what lets steady rounds stay Cloudflare-only under any forced region.

### 3.2 Sync Region (manual override)

Values `detect` (default: follow the OS zone), `global` (force `auto`), or a family
name (`cn`, `hk`, `mo`, `jp`, `tw`, `my`, `au`, `us`). The core maps them
(`forced_family`; an unknown value means `detect`, so a hand-edited setting can never
strand a user on no pool). On native builds (Windows, Linux, Android, Apple) the
override selects UDP NTP pools only; on the browser app it selects the regional
Vercel `/api/time*` HTTPS endpoint while continuing to burst Cloudflare
(`speed.cloudflare.com/__down?bytes=0`) over HTTPS on every round (2.4). Timer and
battle-time math always use the real OS zone. Persisted as desktop
`Settings.sync_region` (`~/.nanaho_timer.json` on Windows,
`$XDG_CONFIG_HOME/NanahoTimer/settings.json` with `~/.config` fallback on Linux,
`desktop/src-tauri/src/settings.rs`), Android `syncRegion` in the `nanaho_timer`
prefs (`SyncRegion.kt`), Apple `allbtimer.apple.sync-region.v1` (`SyncRegion.swift`),
and browser storage on the web. A change calls `set_region`, which runs a manual
round against the new pool at once (or right after the round in flight).

### 3.3 Forced regions (native builds)

On native builds (Windows, Linux, Android, Apple), a forced region (anything but
`detect`) confines the UDP NTP engine identically on every host:

- the cold round probes the forced pool and **never widens** to `auto`;
- normal steady rounds at <= 18 ms stay **Cloudflare-only** (`cloudflare-ntp`), as
  without a forced region (Cloudflare is present in every pool);
- steady-wide (uncertainty > 18 ms), retry and manual rounds use the forced pool
  (`global` = `auto`).

(In the browser app, forced regions pick the regional Vercel `/api/time*` HTTPS
route and still query both Vercel and Cloudflare over HTTPS on each round, 2.4.)

So on native builds a mainland-CN user who forces `cn` never sends a packet to
Google, NIST or NICT, and a forced `jp` / `tw` / `hk` / `global` user does not spend
NICT's hourly budget on routine rounds. Before v2.0.0 Windows widened a forced cold
start and re-synced manually against `auto`, while Android and Apple probed the
forced pool (NICT included) on every steady round.

## 4. Rounds

### 4.1 Round kinds and cadence

| Kind | When | Pool | Burst per host | Spacing | Timeout | NICT |
|---|---|---|---|---|---|---|
| cold | first round after launch (a resume before or during it replaces it with one manual round) | forced region, else the zone's family | 4 | 2000 ms | 1200 ms | probed |
| widen | cold round UNSYNCED / RED / fewer than 3 kept servers, not forced, pool not `auto` | `auto` | 4 | 2000 ms | 1200 ms | probed |
| steady | later rounds, uncertainty <= 18 ms | `cloudflare-ntp` | 3, or 4 above 8 ms | 90 ms | 800 ms | - |
| steady wide | uncertainty > 18 ms | forced region, else `auto` | 5 | 90 ms | 800 ms | skipped |
| retry | a steady round ended UNSYNCED or with 0 kept servers | forced region, else `auto` | 5 | 90 ms | 800 ms | skipped |
| manual | Re-sync button, Sync Region change, resume (6.2) | forced region, else `auto` | 2 x 5 | 80 ms | 800 ms | probed |

Cold-start consensus floor: `MIN_CONSENSUS_SERVERS = 3`, counted in operators now
that `auto` has one name per operator. A manual request during a round runs right
after it; a second Re-sync while one is queued or running is ignored
(`manual_busy`). A Sync Region change or a resume always queues one follow-up round
planned from the latest selection, even during a manual round. The policy (kind,
widen, retry, ladder) reads the settled status, without the slew still to land.

The next steady round starts **15 s** after the last observation (never before the
round ended; from its end when it had no observation) when the status is
UNSYNCED or above 20 ms, **30 s** above 10 ms, else **57 s** (`ladder_ms`, keeping
3 s of headroom below the 60 s `HOLDOVER` threshold so a healthy steady round
completes before holdover). At 50 ppm drift, 57 s adds ~2.85 ms of error, inside the
12 ms GREEN ceiling, and the long gaps let a cellular radio idle between polls
(TailEnder study: 60% of radio energy is tail at < 30 s intervals).

### 4.2 Server courtesy and Kiss-o'-Death

Every planned probe is checked against the server's published rules when the round is
planned; a probe that would break one is dropped and the round uses the other servers.
When a probe falls due, the KoD backoff and the NICT budget are checked again and a
minimum spacing delays it:

| Server | Rule |
|---|---|
| time.nist.gov | at least 4 s between packets (NIST Internet Time Service) |
| ntp.nict.jp | at most 20 packets per rolling hour, every round kind counted (NICT NTP FAQ) |
| `*.pool.ntp.org` | at least 2 s between packets (ntpd's default rate limit, a conservative assumption) |
| every server | Kiss-o'-Death (stratum 0): `RATE` and unknown codes back off 1 h, `DENY` / `RSTR` 24 h (RFC 8633 / 5905); the server's remaining probes in the round are dropped |

The send history and the backoffs live in the engine for the process lifetime; a later
KoD never shortens a backoff (the later expiry wins). The origin check runs before the
KoD check, so a spoofed KoD cannot back a server off.

The rules hold **on the wire**, not at dispatch: a datagram may leave up to 500 ms
after its poll (DNS, a busy probe pool, a fallback address), so the minimum spacing is
reserved as the interval plus 500 ms and NICT's rolling hour is counted over 1 h plus
500 ms. Before this, a 490 ms first lookup let NIST datagrams leave 3.51 s apart.

### 4.3 Packets

Request: 48 bytes, byte 0 `0x23` (LI 0, version 4, client mode), transmit field =
`t1_wall`, everything else zero. A reply is checked in this order and the first
failure names the rejection: at least 48 bytes (`short`), originate equals the
request's transmit field bit for bit (`origin`), server mode (`mode`), version 3 or 4
(`version`), stratum 0 = KoD (`kod`), LI not 3 (`unsynchronized`), stratum 1-15
(`stratum`), non-zero receive and transmit timestamps (`zero_timestamp`), transmit >=
receive (`order`). Timestamps map to Unix ns in the NTP era nearest to `t1_wall`, so
replies after 2036-02-07 decode. `offset = ((t2 - t1) + (t3 - t4)) / 2`,
`delay = max((t4 - t1) - (t3 - t2), 0)`, with the local interval `t4 - t1` taken
from the monotonic stamps (`t4_wall` is ignored), so a wall-clock step between send
and receive cannot move the clock; a sample whose server dwell `t3 - t2` is not
below that interval (not causal) or is negative, whose server time an i64 cannot hold
against the local clock, or with `delay > 200 ms` (`HARD_MAX_DELAY_NS = 200_000_000`) is
dropped.

### 4.4 Sample filter (one round)

Only the current round's samples count; nothing carries over between rounds (a
cross-round history moves the clock the wrong way after an OS wall-clock step and lags
after a sleep).

1. Each sample becomes a monotonic-anchored reading (true UTC at its `t4_mono`), and
   all are compared at one instant, so a wall-clock step inside the round cannot move
   the answer.
2. Per server: the three lowest-delay samples weighted `1 / max(delay_ms, 1)^2`;
   server bound = `max(best delay / 2, MAD of the kept readings, 1 ms)`. Two honest
   readings are never further apart than half their delays together, so one of three
   that disagrees (past that and 8 ms) with two that agree is dropped, and kept readings
   that still cannot both be right widen the bound to the furthest (core-contracts 10.3
   has the exact rule and what no rule can tell apart).
3. Falseticker rejection: drop every server further than `max(3 * MAD, 8 ms)` from
   the median (if that drops all, keep all). The 8 ms floor is the centisecond goal:
   a server more than a visible tick away from the rest is not listened to.
4. Round reading = bound-weighted mean of the kept servers; network bound = the larger
   of the median kept bound and the largest kept residual; `accepted` = kept servers.
5. No valid sample: no observation, `accepted = 0`, the clock is untouched (a cold
   round then widens where 4.1 allows it, a steady round retries).

### 4.5 Disciplined clock

`utc(mono) = utc_ref + (mono - mono_ref) * (1 + drift_ppm / 1e6) + slew(mono)`.

- A residual of up to 4 ms slews over 750 ms, up to 50 ms over 1-10 s (4 ms per
  second); a larger one steps at once and clears the drift history (a step means the
  model was wrong: sleep, an OS clock step, the first sync). The visible clock never
  jumps for small corrections.
- Drift is the least-squares slope of the last 32 observations, clamped to ±200 ppm.
  The clamp protects the correction from a noisy short-baseline estimate; the bound
  does not rely on it (section 5, rate evidence).
- An observation older than the current reference is ignored (a late round).

## 5. Status, uncertainty and UI labels

The core computes the status at any monotonic instant:

| State | Meaning | UI label |
|---|---|---|
| `UNSYNCED` | no observation this session (and no usable warm cache) | `SEARCHING` |
| `HOLDOVER` | last observation more than 60 s old, seeded from the warm cache, or a suspend reported since the last observation | `HOLDOVER` |
| `GREEN` | uncertainty <= 12 ms | `LOCKED ±Nms` |
| `YELLOW` | uncertainty <= 25 ms | `SYNCING ±Nms` |
| `RED` | uncertainty > 25 ms | `DEGRADED ±Nms` |

```
uncertainty_ms = network_bound + drift_bound
               + |slew not yet applied| + resume bound
               + 4.1667 (presentation: 120 Hz, half a frame) + 0.6 (scheduler)
drift_bound    = |drift_ppm| * age_ms / 1e6, or with rate evidence the larger of that and
                 ((|measured - drift_ppm| + tolerance) * age_ms
                  + (|measured| + tolerance) * carry_ms) / 1e6
```

**Rate evidence** (core-contracts 10.4): a host clock outside the ±200 ppm clamp needs
its own bound. A drifting VM clock (for example at +34,760 ppm) steps about 0.5 s
every 15 s round, and a step clears the drift history, so the model's drift stays 0;
the clock measures the rate from the observations themselves instead, at least 10 s of
monotonic time apart (`RATE_BASELINE_NS`; a Re-sync tap right after a round keeps the
older anchor), using each observation's point on the true line `(M - carry, U - carry)`
(the filter carries samples to the round's end with no drift term, 10.3). A
measurement outside the clamp, repeated on the same side by the next one, is evidence
(one offset jump between rounds reads outside once and is not): the bound then grows
with the drift the
model leaves uncorrected and covers the bias the carry put in the last observation,
both widened by the measurement's tolerance (the two observations' network bounds over
its span). Such a clock's bound is true whenever it is read: it reads close to the
network bound right at a round and grows with age (DEGRADED within about 2 s at
+34,760 ppm). A status pushed only at round end shows that round-end value until the
next push, so a host that shows a fast clock's status between rounds must read it
again. A
clock inside the clamp has no evidence: its bound and its traffic are those of the
model alone. The policy reads the settled status without the evidence, so a fast clock
sends no more packets (more or wider rounds cannot fix a local oscillator). Until two
agreeing measurements (about 30 s after start on the 15 s ladder) the rate is
unknowable and the bound is the model's.

The slew term keeps the reported bound honest while a correction lands (a 45 ms
correction used to read GREEN ±5.77 ms while the display was still 45 ms off). The
resume bound is `50 ppm x slept` when the monotonic clock counted the sleep, or the
whole sleep when it did not (6.2); it clears at the next observation.

The presentation and scheduler bounds are core constants (`PRESENTATION_BOUND_MS`,
`SCHEDULER_BOUND_MS`), so the same network gets the same label on every host; no host
constructs a clock with its own values any more.

**Setup-screen wording** uses a tighter, deliberately decoupled rule on every
platform: <= 10 ms `status_locked_body`, <= 25 ms `status_syncing_body`, else
`status_degraded_body`. GREEN covers up to 12 ms, but "locked" is reserved for <= 10
ms so the 10-12 ms band does not read as perfectly in sync. HOLDOVER always uses
`status_holdover_body`, never the locked wording, however small the uncertainty. The
sync chip appears only on the setup screen; live timer surfaces show only the timer.

Start needs a clock reading. Before the first remote observation, the device clock
provides that reading and SEARCHING explains its source. A previous manual success
must yield to HOLDOVER after sleep. The message describes continued use of the last
sync, since neither a warm start nor a resume implies that a minute has elapsed.

## 6. Warm start and lifecycle

### 6.1 Warm-start cache

Each host persists the last known-good state, and on the next launch seeds the engine
before any packet goes out, so the UI chip reports plain `HOLDOVER` (without `±Nms`)
at once while the clock runs on the cached offset until the first live round locks in.

| Host | Storage | Keys |
|---|---|---|
| Windows / Linux | `~/.nanaho_timer.json` (Windows) or `$XDG_CONFIG_HOME/NanahoTimer/settings.json` (`~/.config` fallback on Linux) under `offset_cache` | `offset_ms`, `uncertainty_ms`, `drift_ppm`, `wallclock_at_save_utc_ms` |
| Android | `nanaho_timer` SharedPreferences | `offsetCache.offsetMs`, `offsetCache.uncertaintyMs`, `offsetCache.driftPpm`, `offsetCache.wallclockAtSaveUtcMs` (doubles as `Long` bits; a 1.2.x `Float` still loads) |
| Apple | `UserDefaults` standard | `NanahoTimer.offsetCache.offsetMs`, `.uncertaintyMs`, `.driftPpm`, `.wallclockAtSaveUtcMs` |
| Browser | `localStorage` | `nanaho.web.syncCache.v1`, same record keys as Windows |

- **What is saved**: `offset_ms` is the slew target (the disciplined clock plus the
  slew not yet applied) minus the host wall clock at save time (a 1.2.x cache held the last residual; it still loads and the first live
  round corrects it).
- **When**: the engine sets `report.persist` after a round with a state other than
  UNSYNCED / HOLDOVER (manual rounds included), throttled to once per 30 s.
- **Load**: hosts only parse the record shape; the core discards the whole cache when
  any field is non-finite or out of bounds (`|offset| <= 24 h`, `uncertainty <= 24 h`,
  `|drift| <= 1000 ppm`, saved time not in the future) or when it is 7 days old or
  older. The seed bound grows with age: `sqrt(u^2 + (|drift| * age)^2) + 50 ppm * age`.
- The state stays `HOLDOVER` until the first live observation, however tight the
  seeded bound.

### 6.2 Resume, zone and region triggers

- **Suspend / resume** (core-contracts 10.1): every host measures a suspend itself and
  calls `on_resume(slept_ns, mono_counted, at_mono)` at once, before the engine plans
  its next Send and before queued replies reach it, which (a) reads HOLDOVER with an
  honest bound until the next observation and moves the reading on by a sleep the
  monotonic clock missed (`mono_counted` false), so the right phase shows at the wake,
  offline too, (b) refuses every exchange whose request
  was stamped at or before the resume boundary (the largest `at_mono` reported, on
  the mono clock; ties are refused, and `poll` waits until 1 ns past it before the
  next Send; a reply in flight across the sleep carries a pre-sleep offset), (c)
  abandons the round in flight without a report, and (d) runs exactly one recovery
  round (manual, also when the resume lands during the cold start) next. The rule
  lives once in the core (`clock::before_resume`). Gaps under 1 s are ignored. Each check reads its two clocks
  bracketed (reference, engine clock, reference) and retries when a stall separates
  them, so a preemption between the reads is not a sleep.

  | Host | Suspend measure | `mono_counted` | Checked |
  |---|---|---|---|
  | Android | `elapsedRealtimeNanos` - `uptimeMillis` | true | `SleepWatch` before every driver poll and before queued replies; `ACTION_SCREEN_ON` wakes the driver |
  | Apple | `mach_continuous_time` - `mach_absolute_time` | true | `SleepWatch` before every driver poll and before queued replies; `willEnterForeground` / `NSWorkspace.didWake` wake the driver |
  | Desktop (Linux) | `CLOCK_BOOTTIME` - `CLOCK_MONOTONIC` (`time_source.rs`) | true | `SleepWatch::check` before every driver poll and before queued probe outcomes reach `SyncEngine`; 1 Hz `nanaho-zone` thread wakes `sync_driver` |
  | Desktop (Windows) | `QueryPerformanceCounter` - `QueryUnbiasedInterruptTime` (`time_source.rs`) | true | same |
  | Desktop (macOS) | `CLOCK_MONOTONIC_RAW` - `CLOCK_UPTIME_RAW` (`time_source.rs`) | true | same |
  | Desktop, no awake clock | `wall_ns()` - `mono_ns()` (fallback when `awake_ns()` fails) | false | same |
  | Browser | wall clock - `performance.now()`; a visible heartbeat at least 5 s late where `performance.now()` counts sleep (baseline reset on hide / show) | false; true for the late heartbeat | in the core, on every call the page makes: heartbeat, visibility change, status read, each exchange, round end |

  The OS resume events still call `request_resync` when the status is HOLDOVER, which
  covers an app that was only backgrounded while the device stayed awake (no suspend
  measured, but more than 60 s without an observation).
- **OS zone change**: the zone's family becomes the cold-start family
  (`set_tz` / `setTimeZone`); it does not start a round or move later rounds, which
  follow 4.1. The timer surfaces re-read the zone themselves (section 10).
- **Sync Region change**: `set_region`, a manual round on the new pool (3.2).

## 7. Timer surface rules

Derived timer text:

- Computed from **absolute UTC phase boundaries** so a late join produces
  the correct remaining battle time.
- Snapped to the nearest 10 ms before formatting, so two devices that
  read the same instant render the same text (two readings 1 ms apart can
  still straddle a snap boundary; section 7a makes every device read the
  same instants). The display instant is the core's
  `display_utc_ms` on Android and Apple: floor the raw reading to whole ms
  (never truncate toward zero), add the calibration lead, snap; Windows and
  the browser floor their fractional ms before the same snap.
- Rendered with tabular-digit typography so the number never jitters
  horizontally (this is why we ship Inter Bold and fall back to
  monospaced-digit variants of the system font).

Per the simplified UX rule:

- The live timer surface on every platform shows **only the timer text**.
- The sync quality state is surfaced only on the setup screen, as a small
  chip. It is never placed on top of the live timer.

Note Highway contacts stay on the window centre. The core extends each path
beyond both ends so hosts can clip the moving shape and window at the digit edges,
past the judgement bar without changing the digit grid (core contracts, section 13).

## 7a. Frame grid: when a surface redraws

Snapping the display (section 7) makes two devices that read the same instant show
the same text. It does not make them read the same instants: a render loop that
sleeps `1000 / fps` from whenever it started samples at its own arbitrary phase, so
at 10 fps two devices could change the seconds digit up to 100 ms apart even with
perfectly synced clocks. Every live surface therefore wakes on the core's **frame
grid** (`docs/core-contracts.md` section 9, `frame_tick`):

- the grid restarts every second of the calibrated display clock at 5 ms past the
  whole UTC second, the instant the nearest-centisecond display flips its seconds
  field; frame starts are `floor(j * 1000 / rate)` ms after that (rate = fps for
  1-99, the centisecond grid for 120);
- a wake renders its frame's own instant (`render_ms`), never the instant it woke
  at, and re-arms for the core's `wait_ns` to the next frame start (rounded up);
- a loop re-ticks at once when the clock may have moved under it: after a sync
  round, a calibration or frame-rate edit, app resume or becoming visible.

So the seconds digit flips on the same true instant on every device at every rate,
up to sync error plus display latency (below). Lower rates only make the
centiseconds coarser.

Per platform: desktop / browser `packages/shared/src/timer/frameLoop.ts` (re-exported
by `ui/src/lib/frameLoop.ts`, one `setTimeout` to each frame deadline; re-ticks on a
re-anchor and on `visibilitychange`); Android `SharedRemoteClock` tick loop through `GridTicker`
(parks with no collector, re-aligns through a conflated channel); iOS PiP a one-shot
`DispatchSourceTimer` re-armed per frame; macOS overlay a `Task.sleep` grid loop;
Apple SwiftUI text (setup, fullscreen, PiP preview) through the demand-driven
`LiveClock`. Native render loops read the copied clock model (section 1) on their own
thread, never a value published on the main thread and never the engine.

**Default rate 10 fps everywhere** (`OVERLAY_FPS_DEFAULT`), picker 10 / 15 / 30 / 60 /
120 on every platform. There is no smooth (native cadence) option anywhere since
v2.0.0; a stored 1.2.x smooth pick loads as 10.

**Setup screens are not timer surfaces.** Their live text (synced-clock tile,
offset previews) runs on the same grid at the surface rate while focused, 1 Hz while
visible but not focused, and stops while hidden / backgrounded, or while the overlay
/ PiP / fullscreen is the timer and the setup screen is not focused.

### Display latency (measure, do not compensate)

Every pipeline presents a frame some time after the render (compositor, vsync,
the PiP host process), and that delay differs per platform and device. The sync
layer cannot see it, and the app ships **no compensation constant** for it: an
unmeasured constant is a guess that is wrong somewhere (the removed
`EMULATOR_DISPLAY_COMPENSATION_MS = 120`, section 8). The user lever is the manual
calibration. To measure a surface:

1. Put the devices side by side with a reference: a device already measured, or
   a phone showing the timer at the centisecond grid (120 fps) with a known
   latency.
2. Set every device to the same battle time, show-ms ON, calibration 0, and let
   each reach LOCKED (setup chip `GREEN` <= 12 ms; setup body locked wording <= 10 ms).
3. Film all screens in one frame with a 240 fps camera (slow-motion mode on a
   phone) for at least 10 seconds of countdown.
4. Step through the video frame by frame. For each seconds-digit change, note the
   video frame where each screen first shows the new digit. At 240 fps one frame is
   4.2 ms; average over at least 10 changes.
5. The mean difference to the reference is that surface's display latency (plus its
   residual sync error, shown on the setup chip). Repeat at 10 fps and at 120 fps:
   on the grid the flip instant is the same at both rates, so the two means should
   match; a gap points at a render-loop bug, not latency.
6. To line a surface up, set its manual calibration to the measured latency
   (rounded to 5 ms). Record measured values per device model rather than baking
   them into the app.

## 8. What this architecture does NOT try to do

- **It does not remember server courtesy across a restart (known limit).** The
  spacing of 4.2, NICT's hourly budget and a Kiss-o'-Death backoff live in the running
  engine only. Quitting and starting again within seconds can ask NIST or a pool server
  sooner than its spacing, six launches in an hour can pass NICT's 20 packets, and a
  restart forgets a backoff. No normal use does this; keeping it would mean one more
  stored record on every platform.
- **It does not try to rendezvous through a coordinator.** True UTC is
  already a global, free rendezvous point; every device converging to it
  is enough. A coordinator-backed mode was considered and rejected
  because a backend that every device must reach prevents non-technical
  users from using the app.
- **It does not attempt sub-millisecond accuracy.** The display is
  centisecond-snapped; stretching for 1 ms would not change what a human
  sees and would regress robustness to packet jitter.
- **It does not assume emulator-visible lag equals clock error.** The
  Android emulator's composition pipeline is visibly late even when the
  disciplined clock is correct. The manual calibration control (default 0
  on every device) covers any per-device display lag; there is no
  emulator-specific detection or hardcoded compensation constant. The
  Android timer renders the disciplined clock directly, matching the
  Windows app and the Apple PiP / fullscreen surfaces.
- **Manual calibration is a cross-platform contract.** All three platforms
  expose a collapsible, default-0 calibration control (±1 s, 5 ms step,
  the core's `sanitize_calibration_ms`, linked directly in `desktop/src-tauri`
  and wrapped by `@nanaho/shared/timer` / `SessionTimeline.sanitizeCalibrationMs`)
  that adds a signed ms nudge to the displayed "now" before the centisecond snap.
  The phase boundaries never move; only the rendered clock shifts, and which day's
  battle is shown follows that clock (core-contracts 3). Default 0 leaves
  every platform rendering the disciplined clock unchanged.

## 9. Desktop time-zone resolution (Windows & POSIX)

The pool rule and the DST-aware timer math both need an IANA zone id and live zone
rules. The desktop Rust host resolves them in the `zone` and `schedule` modules under
`desktop/src-tauri/src/` (backed by `jiff` with `tzdb-bundle-always`):

1. **On Windows** (`zone::read_windows`): reads the English registry key name
   `TimeZoneKeyName` (`RegGetValueW`, `RRF_RT_REG_SZ`) and
   `DynamicDaylightTimeDisabled` (`RegGetValueW`, `RRF_RT_REG_DWORD`) directly from
   `HKLM\SYSTEM\CurrentControlSet\Control\TimeZoneInformation` regardless of the
   display language, the current OS offset from `GetTimeZoneInformation`, the display
   locale from `GetUserDefaultLocaleName`, and the user's home region from dynamically
   resolved `GetUserDefaultGeoName` (`GetProcAddress` on `kernel32.dll`, so Windows 10
   versions before 1709 still start). Maps the Windows key + territory with
   `windows_to_iana` over CLDR's `windowsZones` table. This avoids spawning
   `tzutil /g`: the 1 Hz zone watcher reads the registry directly in microseconds
   without spawning a console subprocess.
2. **On Linux / POSIX** (`zone::read_posix`): resolves `$TZ` (empty -> UTC, `:name`,
   `/path`, IANA name, or POSIX rule) else `/etc/localtime` (path, first symlink hop,
   canonical path; for a copied `/etc/localtime`, verifies `/etc/timezone` against the
   zone bytes before adopting its name), loading installed system `TZif` files first
   and falling back to Jiff's bundled database, plus `libc::tzset()` + `localtime_r`
   for the OS offset. An invalid `$TZ` yields nothing rather than falling back to
   `/etc/localtime`.
3. If no IANA name resolves, falls back to the zone abbreviation; pool selection then
   quietly downgrades to `auto`.

**The CLDR table.** `desktop/src-tauri/src/windows_zones_data.rs` is generated from
Unicode CLDR `release-49` (`common/supplemental/windowsZones.xml`, with CLDR ids
rewritten to current IANA names from `common/bcp47/timezone.xml`), embedding the
Unicode License v3 text verbatim. Per Windows zone the `001` row is the primary IANA
id; a two-letter territory row is kept only where it differs. `windows_to_iana` uses
`GetUserDefaultGeoName` as the territory so its row wins where present (Singapore
Standard Time is `Asia/Kuala_Lumpur` in `MY`, reaching the `my` pool, and
`Asia/Singapore` elsewhere), returning only zones present in the bundled tzdb. Every
Windows zone maps (US and European users get DST-aware zones and the `us` pool), and
AUS Central Standard Time is `Australia/Darwin` (no DST), not Adelaide.

**China Standard Time keeps its own rule.** Microsoft has no separate Hong Kong
registry zone: Beijing / Chongqing / Hong Kong / Macau / Urumqi share "China Standard
Time". `zone::china_zone(territory, locale)` combines the **home region**
(`GetUserDefaultGeoName`, Settings > Time & language > Region) and the **display
language** (`GetUserDefaultLocaleName`). Decision order:

1. `geo == CN` -> `Asia/Shanghai`. Physically on the mainland: the CN-aware pool wins
   regardless of reading language.
2. `geo == HK` -> `Asia/Hong_Kong`; `geo == MO` -> `Asia/Macau`.
3. Region absent or inconsistent with this zone (e.g. `geo == TW`, impossible for a
   real Taiwan user, who gets `Asia/Taipei` from a different registry zone): defer to
   the language: `zh-MO` -> Macau, `zh-HK` -> Hong Kong, else mainland.
4. No clear signal -> mainland default; the Sync Region override covers the rest.

A geo-only decision mislabels the very common HK configuration of *region = Taiwan*
with a `zh-HK` display language; a locale-only decision misses HK users on English
(`en-US`) Windows. The union of both signals catches both.

**DST-aware timer math.** A fixed offset captured at startup would shift a battle by
one hour across a DST transition. `zone::choose_rules(rules, os_offset, dst_disabled,
os_now)` keeps the IANA `TimeZone` rules whenever `!dst_disabled` and
`rules.to_offset(os_now) == os_offset`. When Windows' "Adjust for daylight saving time
automatically" is turned off (`DynamicDaylightTimeDisabled != 0`), `choose_rules`
always uses `TimeZone::fixed(os_offset)`: comparing offsets alone would pick DST rules
in winter (when both read standard time) and then shift a battle one hour early after
spring-forward. When the flag is off/absent, the offset check still guards against
manual offset overrides; if IANA resolution fails, it also falls back to
`TimeZone::fixed(os_offset)`.

## 10. Live timezone refresh

The disciplined clock works in UTC, but every timer surface renders
*local* wall clock, so a mid-session zone change (travelling, edits to
OS tz settings, network-derived tz update, DST flip within the same
zone) must reach the timer math, the surfaces, and the displayed
`UTC±HH:MM` label without restarting the app.

| Surface | Listener | Action |
|---------|----------|--------|
| Desktop (Windows / Linux) | `nanaho-zone` 1 Hz thread (`zone` module in `desktop/src-tauri/src/`, `zone::refresh` also callable from OS tz notifications) | Reads `LocalZone` (`iana`, `named`, `rules`, `offset`, incorporating `DynamicDaylightTimeDisabled` on Windows). If changed: increments `zone_revision`, calls `sync_driver::zone_changed` on an IANA change, and pushes Tauri `boundaries-changed` (dispatched as `boundariesChanged` in the renderer, `schedule::changed`) to all Tauri windows (re-interpreting the battle wall-clock in the live overlay too). Every tick also calls `sync_driver::wake` so `SleepWatch::check` detects suspends within 1 s (6.2). |
| Android `OverlayService` + `FullscreenTimerActivity` | `BroadcastReceiver` on `Intent.ACTION_TIMEZONE_CHANGED` | Rebuild `SessionTimeline` with the same `battleTime` against `ZoneId.systemDefault()`. The sync side listens separately (`ClockSeed.kt` -> `SharedRemoteClock.setTimeZone`). |
| Apple `TimerAppModel` | Combine subscription on `.NSSystemTimeZoneDidChange` (zone identifier change) + 1 Hz `secondsFromGMT(for:)` poll (`TimerAppModel.swift`) for same-zone DST flips | Update `timeZoneId` + `timezoneLabel`. Cached `DateFormatter` and `SessionTimeline` invalidate via their cache keys and rebuild on the next tick. |
| Apple iOS PiP (`PiPTimerController`) / macOS overlay (`SetupWindowCoordinator`) | Combine subscriptions (`PiPTimerController.follow` on `TimerAppModel`; `SetupWindowCoordinator` watching `MacOverlayInputs` even with Setup closed) | Reconfigure the live PiP card and macOS overlay panel directly from the model without relying on SwiftUI view `.onChange` callbacks (which pause when sheets or windows close). |
| Browser app | 1 Hz zone watch in the web bridge | Watch state = the `Intl` zone id and the offset in force now. If either changed: push `boundariesChanged` (the battle re-read in the new zone) to the setup screen and the overlay. The zone tile and the synced local clock carry the offset in force now, not the battle instant's. |

`NSSystemTimeZoneDidChange` does *not* fire for same-zone DST
transitions; that is why Apple also polls `secondsFromGMT(for:)`. Desktop
similarly compares the full `LocalZone` so both IANA and offset flips trigger
`schedule::changed`.

Every one of these watches reads the offset at the disciplined clock (the device clock
until the first sync), so a device clock minutes off does not flip the label or the
local clock early or late. Desktop holds the system's own offset against the rules at
the system's own clock, the instant that offset belongs to (section 9).

## 11. Thread safety (desktop)

The Tauri v2 Rust host (`desktop/src-tauri`) separates time sync, settings I/O,
and native window management onto dedicated owners with short lock scopes:

- **Dedicated sync thread + copy-only `SharedClock`.** The `nanaho-sync` OS thread
  alone owns `SyncEngine` and `Prober<OsNetwork>` (no lock is ever held across UDP
  or DNS I/O). `SharedClock` holds `Mutex<Published>` (`ClockModel`, revision
  counters, calibration), locked only to copy a few integers; a separate
  `nanaho-reports` thread pushes Tauri wire events (`clock-changed`, `sync-status`,
  dispatched in the renderer by `ui/src/desktop/tauriBridge.ts` as `clockChanged`
  and `syncStatus`) and writes the warm-start cache.
- **Single-writer `settings::Store` (`desktop/src-tauri/src/settings.rs`).** Every
  read-modify-write of the desktop settings file (`~/.nanaho_timer.json` on Windows,
  `$XDG_CONFIG_HOME/NanahoTimer/settings.json` with `~/.config` fallback on Linux:
  UI edits, warm-cache persist, placement, order prefs, practice records) goes
  through `settings::Store` with atomic temp-file + rename writes, retry backoff,
  `.bad` backup + `.bak` recovery for damaged files, and unknown-key preservation.
- **Single-owner window thread (`desktop/src-tauri/src/` `windows` module).**
  `Controller` runs on its own thread so no lock is held across native calls and no
  WebView is created on the main thread (avoiding Windows WebView2 deadlocks).

## 12. Defensive parsing

Persisted user input may be malformed (corruption, restore from older
format). Each platform falls back to a default rather than crashing the
first composition path:

- **Android `MainActivity`**: wraps `SessionTimeline.splitBattleTime(savedConfig.battleTime)`
  in `runCatching` and falls back to `splitBattleTime(defaultBattleTime())`.
- **Desktop `settings::Store` / `migration.rs`** and **Apple `TimerAppModel`**:
  persisted values are validated per field when read (one bad field never moves
  another); both gate composition behind the core parser.
- **Warm-start cache**: hosts parse the record shape only (`cache_from_json` in
  `sync_driver.rs`); the core rejects out-of-range or stale values as a whole (6.1).

## 13. File map

| Concern | Where |
|---------|-------|
| Spec | `docs/core-contracts.md` section 10 |
| Codec, pools, filter, clock + `RoundClock`, engine | `core/crates/nanaho_core/src/sync/{packet,pools,filter,clock,engine,watch}.rs` |
| Bindings | Direct Rust linking in `desktop/src-tauri`; WASM `ClockModel` in `core/bindings/wasm/src/lib.rs`; JNI `core/bindings/jni/src/sync.rs`; C ABI `core/bindings/c/src/sync.rs` + `core/bindings/c/include/nanaho_core.h`; browser sync WASM `core/bindings/wasm_sync/` |
| Vectors | `core/vectors/sync.json` (generated by `core/tools/gen_vectors`, `core/scripts/gen_vectors.sh`); every host replays them through its binding |
| Desktop Rust driver & tz/schedule | `desktop/src-tauri/src/{sync_driver,probe,time_source,zone,schedule,windows_zones_data}.rs` (plus `settings.rs`, `commands.rs`, `events.rs`) |
| Desktop WebView clock projection | `ui/src/desktop/desktopClock.ts`, `ui/src/desktop/tauriBridge.ts`, `packages/shared/src/timer/{anchor,frameLoop}.ts` |
| Android | `SyncEngine.kt` (JNI wrapper, `ClockModel`, `ClockStatus`, `OffsetCache`, `SyncNames`), `SyncDriver.kt` (driver + `UdpProbe`), `SharedRemoteClock.kt`, `ClockSeed.kt` (zone / screen-on receivers + `ClockUsers`), `SyncRegion.kt`, `ConfigStore.kt` (cache + region prefs) under `mobile/android/app/src/main/java/com/allbtimer/overlay/` |
| Apple | `SyncEngine.swift` (C ABI facade, `SyncEngine`, `RoundClock`), `SyncDriver.swift` (driver, `UdpProbe`, `NWNtpSocket`), `SharedRemoteClock.swift`, `ClockUse.swift` (iOS PiP/fullscreen/practice active-owner refcount), `IdleTimerHold.swift`, `OffsetCache.swift` (record + `UserDefaults` store), `SyncRegion.swift` under `mobile/apple/AllBTimer/` |
| Timer math | shared Rust core `core/crates/nanaho_core` (spec `docs/core-contracts.md`), linked directly by `desktop/src-tauri` and wrapped by `packages/shared/src/timer/timer.ts`, `ui/src/lib/timer.ts`, `SessionTimeline.kt`, `SessionTimeline.swift` |

A rule change goes into the core and the spec, never into one host. A driver change
(address handling, stamping, lifecycle hooks) lands on all three native drivers
together.
