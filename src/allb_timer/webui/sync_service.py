"""Background NTP sync service for the WebView2 UI.

This is the launcher's ``_sync_loop`` / ``_manual_resync_worker`` pair
extracted into a UI-free class. Every cross-platform sync contract is
preserved verbatim:

* Cold start probes the **regional** pool first (``select_pool_by_tz``)
  with the iburst cap (4 packets / host, 2 s spacing) and widens to the
  universal ``auto`` pool when the round lands in UNSYNCED / RED **or**
  produces fewer than :data:`MIN_CONSENSUS_SERVERS` agreeing servers
  (single-server GREEN has no falseticker protection).
* Steady state narrows to Cloudflare; the auto-pool fallback path uses
  ``burst_size=1`` so a user stuck in RED cannot burn NICT Japan's
  ≤20 req/hr/client public-pool budget.
* The warm-start offset cache persists at most once per
  :data:`OFFSET_CACHE_PERSIST_INTERVAL_S` via the
  :class:`~allb_timer.windows.settings.SettingsBus` (the new UI's
  single-writer guard, replacing the Tk ``root.after(0, ...)``
  marshalling).
"""

from __future__ import annotations

import logging
import threading
import time
from typing import Callable

from allb_timer.core.sync import (
    DisciplinedClock,
    IBURST_INTRA_PROBE_SPACING_MS,
    IBURST_PACKETS_PER_HOST,
    STEADY_STATE_SKIP_HOSTS,
    SyncEstimate,
)
from allb_timer.windows.settings import SettingsBus

PRIMARY_PROVIDER_FAMILY = "cloudflare-ntp"
FALLBACK_PROVIDER_FAMILY = "auto"

# Minimum number of agreeing NTP servers required before we trust a sync
# round to honestly reflect "consensus". With fewer than 3 the median has
# no peers to disagree with, so the falseticker filter can't reject a
# stale or spoofed source — the state machine will happily lock GREEN
# onto a single low-RTT operator. Cross-platform contract: same gate is
# applied in Android `SharedRemoteClock.kt` and Apple
# `SharedRemoteClock.swift`.
MIN_CONSENSUS_SERVERS = 3

# Minimum gap between offset-cache writes. Persisting on every round
# would burn unnecessary disk I/O — 30 s is plenty to cover a graceful
# app close.
OFFSET_CACHE_PERSIST_INTERVAL_S = 30.0

# Steady-state sleep ladder. Cross-platform contract — identical values
# on Android ``SharedRemoteClock.kt`` and Apple ``SharedRemoteClock.swift``.
# At 50 ppm drift floor, 60 s adds only 3 ms of drift uncertainty — well
# under the 12 ms GREEN ceiling. At 200 ppm worst-case clamp, 60 s adds
# 12 ms — still within budget. Reference implementations poll much less
# frequently: ntpd 64-1024 s, chrony 64-1024 s, systemd-timesyncd 32-2048 s,
# Android AOSP 18 h. The 15/30/60 s ladder is still more aggressive than
# all of them while being conservative enough to let the cellular radio
# enter idle between polls (TailEnder study: 60% of radio energy is tail).
SLEEP_HIGH_UNCERTAINTY_S = 15.0   # UNSYNCED or uncertainty > 20 ms
SLEEP_MODERATE_UNCERTAINTY_S = 30.0  # uncertainty 10-20 ms
SLEEP_LOW_UNCERTAINTY_S = 60.0    # uncertainty ≤ 10 ms (steady GREEN)


def steady_state_sleep_seconds(state: str, uncertainty_ms: float) -> float:
    """Compute the steady-state sync loop sleep duration.

    Cross-platform contract — the same logic is mirrored in Android
    ``SharedRemoteClock.kt`` and Apple ``SharedRemoteClock.swift``.
    All three platforms switch on uncertainty *value* (not state label)
    so a GREEN state at 11 ms uncertainty sleeps the same as YELLOW at
    11 ms — the label is a UI hint, the cadence is driven by the number.
    """
    if state == "UNSYNCED" or uncertainty_ms > 20.0:
        return SLEEP_HIGH_UNCERTAINTY_S
    if uncertainty_ms > 10.0:
        return SLEEP_MODERATE_UNCERTAINTY_S
    return SLEEP_LOW_UNCERTAINTY_S


def estimate_payload(estimate: SyncEstimate, *, kind: str) -> dict[str, object]:
    """JSON-ready representation of a :class:`SyncEstimate` for the frontend.

    ``kind`` is ``"auto"`` for background-loop rounds, ``"manual"`` for
    user-triggered re-syncs, and ``"manual-failed"`` when a manual round
    could not reach a time source — the frontend picks the matching
    i18n body string (``status_*`` / ``status_manual_*``) from these.
    """
    return {
        "state": estimate.state,
        "uncertaintyMs": estimate.uncertainty_ms,
        "lastGoodSyncAgeMs": estimate.last_good_sync_age_ms,
        "acceptedServers": list(estimate.accepted_servers),
        "providerFamily": estimate.provider_family,
        "kind": kind,
    }


class SyncService:
    """Owns the background sync thread and manual re-sync rounds."""

    def __init__(
        self,
        *,
        clock: DisciplinedClock,
        settings_bus: SettingsBus,
        cold_start_provider_family: str,
        steady_widen_provider_family: str = FALLBACK_PROVIDER_FAMILY,
        on_estimate: Callable[[SyncEstimate, str], None],
    ) -> None:
        self.clock = clock
        self.settings_bus = settings_bus
        self.cold_start_provider_family = cold_start_provider_family
        # Pool the steady-state uncertainty-widen + UNSYNCED retry target.
        # Defaults to the global ``auto`` union; an explicit "Sync region"
        # override points it at the forced regional pool so a mainland-CN
        # user stays off GFW-blackholed Google/NIST even in steady state.
        self.steady_widen_provider_family = steady_widen_provider_family
        self._on_estimate = on_estimate
        self.latest_status: SyncEstimate = clock.estimate()
        self.running = True
        # Non-blocking lock instead of a bare bool: bridge methods run on
        # pywebview worker threads, and a check-then-set flag would let
        # two rapid resync() calls both spawn manual rounds (double-
        # spending the auto pool's NICT burst allowance).
        self._manual_sync_gate = threading.Lock()
        self._last_offset_cache_save_mono = 0.0
        self._thread: threading.Thread | None = None
        # Wakeable sleep gate for the steady-state ladder. The loop blocks
        # on this Event between rounds instead of busy-polling a flag every
        # 0.1 s: it stays fully descheduled for the whole 15/30/60 s sleep
        # (no needless wakeups, so the CPU can reach deeper idle and the
        # cellular radio its tail-idle state), yet ``stop()`` can break the
        # wait the instant a quit arrives. The sleep *durations* are the
        # cross-platform contract (steady_state_sleep_seconds); only the
        # wait mechanism changes here.
        self._wake = threading.Event()

    def start(self) -> None:
        self._thread = threading.Thread(target=self._sync_loop, daemon=True)
        self._thread.start()

    def stop(self) -> None:
        self.running = False
        self._wake.set()

    def set_provider_families(self, *, cold_start: str, steady_widen: str) -> None:
        """Update the pools used by the background loop after a region change.

        ``cold_start`` only matters before the first round completes; the
        live effect of a mid-session change comes from ``steady_widen``
        plus an immediate manual re-sync the caller triggers against the
        new pool. Plain attribute writes — the background loop reads them
        at the top of its next iteration; no lock needed for a single
        reference assignment in CPython.
        """
        self.cold_start_provider_family = cold_start
        self.steady_widen_provider_family = steady_widen

    # ------------------------------------------------------------------
    def _emit(self, estimate: SyncEstimate, kind: str) -> None:
        self.latest_status = estimate
        self._maybe_persist_offset_cache(estimate)
        try:
            self._on_estimate(estimate, kind)
        except Exception:
            logging.exception("sync estimate callback failed; continuing")

    def _maybe_persist_offset_cache(self, estimate: SyncEstimate) -> None:
        """Write the warm-start offset cache, throttled to once per 30 s."""
        if estimate.state in {"UNSYNCED", "HOLDOVER"}:
            return
        now_mono = time.monotonic()
        if now_mono - self._last_offset_cache_save_mono < OFFSET_CACHE_PERSIST_INTERVAL_S:
            return
        cache = self.clock.snapshot_cache()
        if cache is None:
            return

        def _apply(settings) -> None:
            settings.offset_cache = cache

        try:
            self.settings_bus.mutate(_apply)
            self._last_offset_cache_save_mono = now_mono
        except Exception:
            # Non-fatal: a transient write failure just means we'll
            # retry on the next sync round.
            logging.exception("offset cache persist failed; will retry")

    # ------------------------------------------------------------------
    def manual_resync(self, provider_family: str | None = None) -> bool:
        """Kick a user-triggered re-sync. Returns False when one is in flight.

        ``provider_family`` defaults to the global ``auto`` union (the
        re-sync button's broad refresh). A "Sync region" change passes the
        forced pool so the user immediately sees the chosen region take
        effect rather than waiting for the next steady-state round.
        """
        if not self._manual_sync_gate.acquire(blocking=False):
            return False
        family = provider_family or FALLBACK_PROVIDER_FAMILY
        threading.Thread(
            target=self._manual_resync_worker, args=(family,), daemon=True,
        ).start()
        return True

    def _manual_resync_worker(self, provider_family: str) -> None:
        try:
            estimate = self._run_sync_round(
                provider_family=provider_family,
                rounds=2, burst_size=5, timeout_ms=800, intra_probe_spacing_ms=80,
            )
            kind = "manual-failed" if estimate.state == "UNSYNCED" else "manual"
        except Exception:
            logging.exception("manual resync failed; using last-known estimate")
            estimate = self.clock.estimate()
            kind = "manual-failed"
        finally:
            self._manual_sync_gate.release()
        self._emit(estimate, kind)

    # ------------------------------------------------------------------
    def _sync_loop(self) -> None:
        first = True
        while self.running:
            try:
                if first:
                    # iburst on cold start: 4 packets per host spaced 2 s
                    # apart. Regional subset first; fall back to `auto`
                    # whenever the regional subset fails to produce a
                    # *Byzantine* consensus — fewer than 3 servers agreed
                    # within the falseticker threshold, or the estimate
                    # landed in UNSYNCED / RED.
                    estimate = self._run_sync_round(
                        provider_family=self.cold_start_provider_family,
                        rounds=1,
                        burst_size=IBURST_PACKETS_PER_HOST,
                        timeout_ms=1200,
                        intra_probe_spacing_ms=IBURST_INTRA_PROBE_SPACING_MS,
                    )
                    weak_consensus = len(estimate.accepted_servers) < MIN_CONSENSUS_SERVERS
                    needs_widen = estimate.state in {"UNSYNCED", "RED"} or weak_consensus
                    if needs_widen and self.cold_start_provider_family != FALLBACK_PROVIDER_FAMILY:
                        estimate = self._run_sync_round(
                            provider_family=FALLBACK_PROVIDER_FAMILY,
                            rounds=1,
                            burst_size=IBURST_PACKETS_PER_HOST,
                            timeout_ms=1200,
                            intra_probe_spacing_ms=IBURST_INTRA_PROBE_SPACING_MS,
                        )
                else:
                    # Snapshot the cross-thread status field once so the
                    # provider / rounds / burst decisions all reference
                    # the same observation.
                    status = self.latest_status
                    # The widen target is normally the global ``auto`` union;
                    # a forced "Sync region" points it at the regional pool
                    # so a mainland-CN user never widens onto GFW-blackholed
                    # Google/NIST hosts even in steady state.
                    widen_family = self.steady_widen_provider_family
                    provider = PRIMARY_PROVIDER_FAMILY
                    if status.uncertainty_ms > 18.0:
                        provider = widen_family
                    # Steady-state probe: a disciplined clock with drift
                    # history needs at most one fresh sample per round to
                    # refine its offset. Bursting a widened pool here
                    # would burn through NICT Japan's <=20 req/hr/client
                    # public-pool policy in minutes when a user is stuck
                    # in RED (the regional jp/tw/hk pools include NICT too).
                    if provider != PRIMARY_PROVIDER_FAMILY:
                        # Widened path: probe the full pool minus NICT
                        # (STEADY_STATE_SKIP_HOSTS) to respect NICT's
                        # ≤ 20 req/hr/client public-pool policy. burst=5
                        # gives 5 samples per server so the 3-lowest-RTT
                        # filter has spares; spacing=90 ms matches the
                        # Cloudflare path for fast completion.
                        estimate = self._run_sync_round(
                            provider_family=provider,
                            rounds=1,
                            burst_size=5,
                            timeout_ms=800,
                            intra_probe_spacing_ms=90,
                            skip_hosts=STEADY_STATE_SKIP_HOSTS,
                        )
                    else:
                        # Cloudflare-only steady state: 1 server, so
                        # burst=3-4 gives the 3-lowest-RTT filter enough
                        # to discard a bad sample. Cross-platform contract
                        # — values are identical on Android and Apple.
                        estimate = self._run_sync_round(
                            provider_family=provider,
                            rounds=1,
                            burst_size=4 if status.uncertainty_ms > 8.0 else 3,
                            timeout_ms=800,
                            intra_probe_spacing_ms=90,
                        )
                    if estimate.state == "UNSYNCED":
                        # UNSYNCED retry: same widened path with NICT
                        # excluded, burst=5 for robust recovery.
                        estimate = self._run_sync_round(
                            provider_family=widen_family,
                            rounds=1,
                            burst_size=5,
                            timeout_ms=800,
                            intra_probe_spacing_ms=90,
                            skip_hosts=STEADY_STATE_SKIP_HOSTS,
                        )
            except Exception:
                # Surface the traceback to the startup error log rather
                # than silently substituting a stale estimate.
                logging.exception("sync round failed; using last-known estimate")
                estimate = self.clock.estimate()
            self._emit(estimate, "auto")
            first = False
            sleep_seconds = steady_state_sleep_seconds(estimate.state, estimate.uncertainty_ms)
            # Block until the ladder interval elapses or stop() fires. A
            # returned-True means we were woken to quit; bail immediately.
            if self._wake.wait(sleep_seconds):
                return

    def _run_sync_round(
        self, *, provider_family: str, rounds: int, burst_size: int,
        timeout_ms: int, intra_probe_spacing_ms: int,
        skip_hosts: frozenset[str] | None = None,
    ) -> SyncEstimate:
        # Pass ``provider_family`` to ``sync()`` directly instead of
        # mutating ``self.clock.provider_family`` — the manual re-sync
        # worker runs on its own thread, and a shared mutation could
        # steer a concurrent background round at the wrong pool.
        # ``skip_hosts`` excludes specific servers (e.g. NICT from
        # steady-state widened paths) to respect per-provider rate limits.
        return self.clock.sync(
            rounds=rounds, burst_size=burst_size,
            timeout_ms=timeout_ms, intra_probe_spacing_ms=intra_probe_spacing_ms,
            provider_family=provider_family,
            skip_hosts=skip_hosts,
        )
