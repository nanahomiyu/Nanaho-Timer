/**
 * Setup window — the Windows control surface: battle-time picker,
 * sync-quality chip + body text, timezone / synced clock tiles, timer-size
 * segmented control, advanced-mode offsets with live preview, theme cycle +
 * language picker (top-right), start/stop + re-sync + order-tracker actions.
 * Stays visible alongside the floating overlay so edits stream to it live.
 */

import { useEffect, useRef, useState } from "react";
import { ScaleSlider } from "../components/ScaleSlider";
import { api, type SyncRegion, type SyncStatus } from "../lib/bridge";
import { clockReady, utcNowMs } from "../lib/clock";
import {
  LOCALE_DISPLAY_NAMES,
  SUPPORTED_LOCALES,
  appName,
  type Locale,
  type Translate,
} from "../lib/i18n";
import { nextTheme, themeGlyph } from "../lib/theme";
import {
  CALIBRATION_MS_LIMIT,
  CALIBRATION_STEP_MS,
  MAX_OFFSETS,
  OFFSET_MS_LIMIT,
  OVERLAY_FPS_PRESETS,
  classifyPhase,
  formatOffsetSeconds,
  snapUtcMsToCentisecond,
  type Boundaries,
} from "../lib/timer";
import { useAppCore } from "../lib/useAppCore";
import { APP_VERSION } from "../lib/version";

const HOURS = Array.from({ length: 12 }, (_, i) =>
  String(i + 1).padStart(2, "0"),
);
const MINUTES = Array.from({ length: 60 }, (_, i) =>
  String(i).padStart(2, "0"),
);

function splitBattleTime(value: string): {
  hour: string;
  minute: string;
  meridiem: string;
} {
  const m = value.match(/^(\d{2}):(\d{2}) (AM|PM)$/);
  if (!m) return { hour: "08", minute: "00", meridiem: "PM" };
  return { hour: m[1], minute: m[2], meridiem: m[3] };
}

function syncChip(
  t: Translate,
  sync: SyncStatus | null,
): { text: string; cls: string } {
  if (!sync || sync.state === "UNSYNCED") {
    return { text: t("status_searching"), cls: "chip-grey" };
  }
  if (sync.state === "HOLDOVER")
    return { text: t("status_holdover"), cls: "chip-yellow" };
  if (sync.state === "GREEN") {
    return { text: t("status_locked", sync.uncertaintyMs), cls: "chip-green" };
  }
  if (sync.state === "YELLOW") {
    return {
      text: t("status_syncing", sync.uncertaintyMs),
      cls: "chip-yellow",
    };
  }
  return { text: t("status_degraded", sync.uncertaintyMs), cls: "chip-red" };
}

/** Selectable region overrides, in display order. "detect" is rendered
 *  separately as "Auto (detected)" so it stays first and dynamic. */
const REGION_OPTIONS: SyncRegion[] = [
  "hk",
  "mo",
  "cn",
  "tw",
  "jp",
  "my",
  "au",
  "us",
  "global",
];

/** Human label for a pool-family key. Unknown / non-regional ("auto")
 *  folds into "Global / Other". */
function regionName(t: Translate, key: string): string {
  switch (key) {
    case "hk":
      return t("region_hk");
    case "mo":
      return t("region_mo");
    case "cn":
      return t("region_cn");
    case "tw":
      return t("region_tw");
    case "jp":
      return t("region_jp");
    case "my":
      return t("region_my");
    case "au":
      return t("region_au");
    case "us":
      return t("region_us");
    default:
      return t("region_global");
  }
}

function syncBody(t: Translate, sync: SyncStatus | null): string {
  if (!sync) return t("syncing_remote");
  if (sync.kind === "manual-failed") return t("status_manual_fail");
  if (sync.kind === "manual") {
    if (sync.state === "UNSYNCED") return t("status_manual_fail");
    if (sync.uncertaintyMs <= 10.0)
      return t("status_manual_locked_body", sync.uncertaintyMs);
    return t("status_manual_body", sync.uncertaintyMs);
  }
  if (sync.state === "UNSYNCED") return t("status_searching_body");
  // HOLDOVER must not fall through to the uncertainty branches — the
  // uncertainty reflects the *last* good sample, so "locked" body text
  // under a HOLDOVER chip would lie (same bug class Android fixed).
  if (sync.state === "HOLDOVER") return t("status_holdover_body");
  if (sync.uncertaintyMs <= 10.0)
    return t("status_locked_body", sync.uncertaintyMs);
  if (sync.uncertaintyMs <= 25.0)
    return t("status_syncing_body", sync.uncertaintyMs);
  return t("status_degraded_body", sync.uncertaintyMs);
}

/** Live synced-local-time readout — isolated leaf so the rAF loop only
 * re-renders this one text node, never the whole window. */
function SyncedClockValue({ offsetMinutes }: { offsetMinutes: number }) {
  const ref = useRef<HTMLDivElement>(null);
  useEffect(() => {
    let raf = 0;
    const tick = () => {
      const now = utcNowMs();
      if (now !== null && ref.current) {
        const snapped = snapUtcMsToCentisecond(now);
        const local = new Date(snapped + offsetMinutes * 60_000);
        const p2 = (n: number) => String(n).padStart(2, "0");
        ref.current.textContent =
          `${local.getUTCFullYear()}-${p2(local.getUTCMonth() + 1)}-${p2(local.getUTCDate())} ` +
          `${p2(local.getUTCHours())}:${p2(local.getUTCMinutes())}:${p2(local.getUTCSeconds())}.` +
          p2(Math.floor(local.getUTCMilliseconds() / 10));
      }
      raf = requestAnimationFrame(tick);
    };
    raf = requestAnimationFrame(tick);
    return () => cancelAnimationFrame(raf);
  }, [offsetMinutes]);
  return (
    <div
      ref={ref}
      className="timer-digits"
      style={{ fontSize: 17, letterSpacing: "0.02em" }}
    >
      &nbsp;
    </div>
  );
}

/** Per-field live preview: shows exactly what this offset's readout
 * displays on the overlay right now, labelled so the number is no
 * longer a mystery ("Preview 32" instead of a bare "32 · 35"). */
function OffsetFieldPreview({
  offset,
  boundaries,
  label,
}: {
  offset: number | null;
  boundaries: Boundaries | null;
  label: string;
}) {
  const ref = useRef<HTMLSpanElement>(null);
  useEffect(() => {
    if (offset === null || !boundaries) return;
    let raf = 0;
    // The "SS" readout changes once a second, but rAF fires at the display
    // refresh (60-144 Hz). Guard the write so we only touch the DOM text node
    // on a real change instead of re-assigning the identical string every
    // frame - same change-guard discipline the live overlay uses
    // (OverlayWindow.tsx) and the Android setup preview's flow throttle.
    let lastText = "";
    const tick = () => {
      const now = utcNowMs();
      if (now !== null && ref.current) {
        const snapped = snapUtcMsToCentisecond(now);
        const { remainingMs } = classifyPhase(snapped, boundaries);
        const text = formatOffsetSeconds(remainingMs, offset);
        if (text !== lastText) {
          ref.current.textContent = text;
          lastText = text;
        }
      }
      raf = requestAnimationFrame(tick);
    };
    raf = requestAnimationFrame(tick);
    return () => cancelAnimationFrame(raf);
  }, [offset, boundaries]);
  if (offset === null || !boundaries) return <span />;
  return (
    <span style={{ fontSize: 11, color: "var(--text-faint)" }}>
      {label}{" "}
      <span
        className="timer-digits"
        style={{ fontSize: 13, color: "var(--accent)" }}
        ref={ref}
      />
    </span>
  );
}

export function SetupWindow() {
  const core = useAppCore();
  const { settings, sync, boundaries, overlayActive, t, locale } = core;

  const [picker, setPicker] = useState({
    hour: "08",
    minute: "00",
    meridiem: "PM",
  });
  const [offsetTexts, setOffsetTexts] = useState<[string, string]>(["", ""]);
  const [offsetError, setOffsetError] = useState(false);
  const [resyncInFlight, setResyncInFlight] = useState(false);
  const [sawSync, setSawSync] = useState(false);
  const [fontBundled, setFontBundled] = useState(true);
  // Manual calibration: collapsed by default; `calibDrag` holds the live
  // value while the slider is held (settings pushes are ignored mid-drag).
  const [calibOpen, setCalibOpen] = useState(false);
  const [calibDrag, setCalibDrag] = useState<number | null>(null);
  const calibDragging = useRef(false);
  const hydrated = useRef(false);

  // Hydrate local edit state from settings exactly once (later pushes
  // must not clobber in-progress edits).
  useEffect(() => {
    if (!settings || hydrated.current) return;
    hydrated.current = true;
    setPicker(splitBattleTime(settings.battle_time));
    const offs = settings.offsets_ms;
    setOffsetTexts([
      offs[0] !== undefined ? String(offs[0]) : "",
      offs[1] !== undefined ? String(offs[1]) : "",
    ]);
  }, [settings]);

  useEffect(() => {
    if (!sync) return;
    setSawSync(true);
    if (sync.kind === "manual" || sync.kind === "manual-failed")
      setResyncInFlight(false);
  }, [sync]);

  // Footer "font" line. `document.fonts.check` returns false for a face
  // that is merely declared-but-not-yet-loaded, so checking on mount (before
  // any timer-digits glyph has triggered the bundled Inter load) reported
  // "system fallback" even though the timer surface renders Inter fine.
  // Force the load first, then report its real outcome (rejects -> fallback).
  useEffect(() => {
    let cancelled = false;
    document.fonts.load('700 16px "Inter"').then(
      (faces) => {
        if (!cancelled) setFontBundled(faces.length > 0);
      },
      () => {
        if (!cancelled) setFontBundled(false);
      },
    );
    return () => {
      cancelled = true;
    };
  }, []);

  // Once a settings push lands (and we're not mid-drag), let the pushed
  // value become authoritative again — mirrors ScaleSlider's drag model.
  useEffect(() => {
    if (!calibDragging.current) setCalibDrag(null);
  }, [settings?.calibration_ms]);

  if (!settings) {
    // First settings push in flight — name the state instead of a blank
    // window (mirrors the Orders window's named loading state).
    return (
      <div
        style={{
          display: "grid",
          placeItems: "center",
          height: "100%",
          color: "var(--text-muted)",
          fontSize: 13,
        }}
      >
        {t("setup_loading")}
      </div>
    );
  }

  const commitBattleTime = (next: typeof picker) => {
    setPicker(next);
    void api().then((b) =>
      b.set_battle_time(`${next.hour}:${next.minute} ${next.meridiem}`),
    );
  };

  const parseOne = (raw: string): number | null | "invalid" => {
    const text = raw.trim();
    if (!text) return null;
    if (!/^-?\d+$/.test(text)) return "invalid";
    const ms = Number(text);
    if (
      !Number.isSafeInteger(ms) ||
      ms < -OFFSET_MS_LIMIT ||
      ms > OFFSET_MS_LIMIT
    ) {
      return "invalid";
    }
    return ms;
  };

  const parseOffsets = (texts: [string, string]): number[] | null => {
    const out: number[] = [];
    for (const raw of texts) {
      const parsed = parseOne(raw);
      if (parsed === "invalid") return null;
      if (parsed !== null) out.push(parsed);
    }
    return out.slice(0, MAX_OFFSETS);
  };

  const commitOffsets = (texts: [string, string]) => {
    const parsed = parseOffsets(texts);
    setOffsetError(parsed === null);
    if (parsed !== null) void api().then((b) => b.set_offsets(parsed));
  };

  const calibValue = calibDrag ?? settings.calibration_ms;
  const previewCalib = (v: number) => {
    calibDragging.current = true;
    setCalibDrag(v);
    void api().then((b) => b.set_calibration(v, false));
  };
  const commitCalib = () => {
    calibDragging.current = false;
    if (calibDrag !== null) {
      const v = calibDrag;
      void api().then((b) => b.set_calibration(v, true));
    }
    setCalibDrag(null);
  };
  const resetCalib = () => {
    calibDragging.current = false;
    setCalibDrag(null);
    void api().then((b) => b.set_calibration(0, true));
  };

  const chip = syncChip(t, sync);
  const startEnabled = sawSync && clockReady();

  return (
    <div style={{ height: "100%", overflowY: "auto" }}>
      <div
        style={{ maxWidth: 660, margin: "0 auto", padding: "12px 26px 14px" }}
      >
        {/* header */}
        <header style={{ display: "flex", alignItems: "center", gap: 10 }}>
          <h1
            style={{
              flex: 1,
              fontSize: 24,
              fontWeight: 700,
              margin: 0,
              letterSpacing: "-0.01em",
            }}
          >
            {appName(locale)}{" "}
            <span
              style={{
                fontSize: 12,
                fontWeight: 600,
                opacity: 0.55,
                letterSpacing: 0,
              }}
            >
              v{APP_VERSION}
            </span>
          </h1>
          <button
            className="btn btn-ghost btn-icon"
            title={t("theme_tooltip")}
            aria-label={t("theme_tooltip")}
            onClick={() =>
              void api().then((b) => b.set_theme(nextTheme(settings.theme)))
            }
          >
            {themeGlyph(settings.theme)}
          </button>
          <span aria-hidden style={{ fontSize: 16, marginLeft: 4 }}>
            🌐
          </span>
          <select
            className="select"
            style={{ width: 140 }}
            value={locale}
            aria-label={t("language_tooltip")}
            onChange={(e) => {
              // Read synchronously: React restores a controlled <select> to
              // its prop value right after the handler returns, so reading
              // e.target.value inside the api() promise saw the OLD locale.
              const value = e.target.value;
              void api().then((b) => b.set_locale(value));
            }}
          >
            {SUPPORTED_LOCALES.map((loc) => (
              <option key={loc} value={loc}>
                {LOCALE_DISPLAY_NAMES[loc as Locale]}
              </option>
            ))}
          </select>
        </header>

        {/* subtitle + sync chip */}
        <div
          style={{
            display: "flex",
            alignItems: "center",
            gap: 14,
            marginTop: 6,
          }}
        >
          <p
            style={{
              flex: 1,
              margin: 0,
              color: "var(--text-muted)",
              fontSize: 13,
            }}
          >
            {t("subtitle")}
          </p>
          <span className={`chip ${chip.cls}`}>
            <span className="chip-dot" />
            {resyncInFlight ? t("status_resyncing") : chip.text}
          </span>
        </div>

        {/* info tiles */}
        <div
          style={{
            display: "grid",
            gridTemplateColumns: "1fr 1fr",
            gap: 10,
            marginTop: 8,
          }}
        >
          <div className="card" style={{ padding: "9px 14px" }}>
            <div className="caption">{t("current_timezone")}</div>
            <div style={{ marginTop: 4, fontSize: 14, fontWeight: 600 }}>
              {boundaries?.tzLabel ?? "—"}
            </div>
          </div>
          <div className="card" style={{ padding: "9px 14px" }}>
            <div className="caption">{t("synced_local_time")}</div>
            <div style={{ marginTop: 4 }}>
              {boundaries ? (
                <SyncedClockValue offsetMinutes={boundaries.tzOffsetMinutes} />
              ) : (
                <span style={{ color: "var(--text-faint)" }}>
                  {t("preparing_synced_time")}
                </span>
              )}
            </div>
          </div>
        </div>

        {/* battle time picker */}
        <section
          className="card"
          style={{ marginTop: 8, padding: "10px 16px 12px" }}
        >
          <h2 style={{ margin: 0, fontSize: 14, fontWeight: 700 }}>
            {t("battle_start")}
          </h2>
          <div
            style={{
              display: "grid",
              gridTemplateColumns: "1fr 1fr 1fr",
              gap: 10,
              marginTop: 8,
            }}
          >
            <label>
              <div className="caption" style={{ marginBottom: 5 }}>
                {t("picker_hour")}
              </div>
              <select
                className="select"
                value={picker.hour}
                onChange={(e) =>
                  commitBattleTime({ ...picker, hour: e.target.value })
                }
              >
                {HOURS.map((h) => (
                  <option key={h}>{h}</option>
                ))}
              </select>
            </label>
            <label>
              <div className="caption" style={{ marginBottom: 5 }}>
                {t("picker_minute")}
              </div>
              <select
                className="select"
                value={picker.minute}
                onChange={(e) =>
                  commitBattleTime({ ...picker, minute: e.target.value })
                }
              >
                {MINUTES.map((m) => (
                  <option key={m}>{m}</option>
                ))}
              </select>
            </label>
            <label>
              <div className="caption" style={{ marginBottom: 5 }}>
                {t("picker_meridiem")}
              </div>
              <select
                className="select"
                value={picker.meridiem}
                onChange={(e) =>
                  commitBattleTime({ ...picker, meridiem: e.target.value })
                }
              >
                <option>AM</option>
                <option>PM</option>
              </select>
            </label>
          </div>
        </section>

        {/* display group — everything that shapes the live overlay surface
            (scale, frame-rate cap, show-ms) under one heading; "Timer Size"
            alone mislabelled the frame-rate and ms rows. Mirrors the
            Android/Apple display groups. */}
        <section
          className="card"
          style={{ marginTop: 8, padding: "10px 16px 4px" }}
        >
          <h2 style={{ margin: 0, fontSize: 14, fontWeight: 700 }}>
            {t("display_section_title")}
          </h2>
          <div className="caption" style={{ marginTop: 8 }}>
            {t("timer_size")}
          </div>
          <ScaleSlider
            value={settings.overlay_scale}
            label={t("timer_size")}
            onPreview={(v) =>
              void api().then((b) => b.set_overlay_scale(v, false))
            }
            onCommit={(v) =>
              void api().then((b) => b.set_overlay_scale(v, true))
            }
          />
          {/* overlay render-rate cap — Smooth (0) by default; a preset
              throttles the overlay redraw to save power. */}
          <div
            style={{
              marginTop: 10,
              paddingTop: 10,
              borderTop: "1px solid var(--border)",
              display: "flex",
              alignItems: "center",
              gap: 12,
            }}
            title={t("frame_rate_hint")}
          >
            <span className="caption" style={{ flex: 1, minWidth: 0 }}>
              {t("frame_rate_label")}
            </span>
            <select
              className="select"
              style={{ width: 140, flexShrink: 0 }}
              value={settings.overlay_fps}
              aria-label={t("frame_rate_label")}
              title={t("frame_rate_hint")}
              onChange={(e) => {
                // Read synchronously — React restores a controlled <select>
                // to its prop value before the api() promise resolves.
                const value = Number(e.target.value);
                void api().then((b) => b.set_overlay_fps(value));
              }}
            >
              <option value={0}>{t("frame_rate_smooth")}</option>
              {OVERLAY_FPS_PRESETS.map((fps) => (
                <option key={fps} value={fps}>
                  {t("frame_rate_value", String(fps))}
                </option>
              ))}
            </select>
          </div>
          {/* show-ms toggle — off renders MM:SS and the overlay box narrows
              to hug it (Python picks the no-ms base width). The whole row
              is a hit target, not just the 44px switch. */}
          <div
            style={{
              marginTop: 10,
              paddingTop: 10,
              borderTop: "1px solid var(--border)",
              display: "flex",
              alignItems: "center",
              gap: 12,
              cursor: "pointer",
            }}
            title={t("show_ms_hint")}
            onClick={() =>
              void api().then((b) => b.set_show_ms(!settings.show_ms))
            }
          >
            <span className="caption" style={{ flex: 1, minWidth: 0 }}>
              {t("show_ms_label")}
            </span>
            <button
              className="switch"
              role="switch"
              aria-checked={settings.show_ms}
              aria-label={t("show_ms_label")}
              onClick={(e) => {
                // The row handles the toggle; stop the bubble so a direct
                // switch click doesn't fire it twice.
                e.stopPropagation();
                void api().then((b) => b.set_show_ms(!settings.show_ms));
              }}
            />
          </div>
        </section>

        {/* advanced mode */}
        <section
          className="card"
          style={{ marginTop: 8, padding: "10px 16px 12px" }}
        >
          <div
            style={{ display: "flex", alignItems: "center", cursor: "pointer" }}
            onClick={() =>
              void api().then((b) =>
                b.set_advanced_mode(!settings.advanced_mode_enabled),
              )
            }
          >
            <h2 style={{ flex: 1, margin: 0, fontSize: 14, fontWeight: 700 }}>
              {t("advanced_mode")}
            </h2>
            <button
              className="switch"
              role="switch"
              aria-checked={settings.advanced_mode_enabled}
              aria-label={t("advanced_mode")}
              onClick={(e) => {
                // Row-level handler owns the toggle; see show-ms row.
                e.stopPropagation();
                void api().then((b) =>
                  b.set_advanced_mode(!settings.advanced_mode_enabled),
                );
              }}
            />
          </div>
          <p
            style={{
              margin: "5px 0 0",
              fontSize: 12,
              color: "var(--text-muted)",
            }}
          >
            {t("advanced_mode_hint")}
          </p>
          <div
            style={{
              display: "grid",
              gridTemplateColumns: "1fr 1fr",
              gap: 10,
              marginTop: 8,
            }}
          >
            {([0, 1] as const).map((i) => {
              const parsed = parseOne(offsetTexts[i]);
              const invalid =
                settings.advanced_mode_enabled && parsed === "invalid";
              return (
                <label key={i}>
                  <div
                    style={{
                      display: "flex",
                      alignItems: "baseline",
                      justifyContent: "space-between",
                      marginBottom: 5,
                      minHeight: 16,
                    }}
                  >
                    <span className="caption">
                      {t(i === 0 ? "offset_one_label" : "offset_two_label")}
                    </span>
                    {settings.advanced_mode_enabled && (
                      <OffsetFieldPreview
                        offset={typeof parsed === "number" ? parsed : null}
                        boundaries={boundaries}
                        label={t("offset_preview_label")}
                      />
                    )}
                  </div>
                  <input
                    className={invalid ? "input input-error" : "input"}
                    inputMode="numeric"
                    placeholder={t("offset_placeholder")}
                    disabled={!settings.advanced_mode_enabled}
                    aria-invalid={invalid}
                    aria-describedby={invalid ? "offset-error" : undefined}
                    value={offsetTexts[i]}
                    onChange={(e) => {
                      const next: [string, string] = [...offsetTexts];
                      next[i] = e.target.value;
                      setOffsetTexts(next);
                      setOffsetError(parseOffsets(next) === null);
                    }}
                    onBlur={() => commitOffsets(offsetTexts)}
                  />
                </label>
              );
            })}
          </div>
          {settings.advanced_mode_enabled && offsetError && (
            <p
              id="offset-error"
              style={{
                margin: "8px 0 0",
                fontSize: 12,
                color: "var(--danger)",
              }}
            >
              {t("offset_invalid")}
            </p>
          )}
        </section>

        {/* sync region override — grouped with the sync body sentence below
            so the network story reads in one place (the advanced picker no
            longer sits above the battle-time input, the screen's single
            most important control). Compact single line; full explanation
            lives in the hover tooltip so it never costs vertical space. */}
        <div
          className="card"
          style={{
            marginTop: 8,
            padding: "7px 14px",
            display: "flex",
            alignItems: "center",
            gap: 12,
          }}
          title={t("region_hint")}
        >
          <span className="caption" style={{ flex: 1, minWidth: 0 }}>
            {t("region_label")}
          </span>
          <select
            className="select"
            // width:auto sizes to the longest region name — a fixed width
            // clipped long detected labels like 自動（中國大陸） (same fix
            // the orders category select already carries).
            style={{ width: "auto", maxWidth: 240, flexShrink: 0 }}
            value={settings.sync_region}
            aria-label={t("region_label")}
            title={t("region_hint")}
            onChange={(e) => {
              // Read synchronously — React restores a controlled <select>
              // to its prop value before the api() promise resolves.
              const value = e.target.value as SyncRegion;
              void api().then((b) => b.set_sync_region(value));
            }}
          >
            <option value="detect">
              {boundaries
                ? t(
                    "region_auto_detected",
                    regionName(t, boundaries.detectedRegion),
                  )
                : t("region_auto")}
            </option>
            {REGION_OPTIONS.map((key) => (
              <option key={key} value={key}>
                {regionName(t, key)}
              </option>
            ))}
          </select>
        </div>

        {/* sync body */}
        <p
          style={{
            margin: "8px 2px 0",
            fontSize: 13,
            color: "var(--text-muted)",
          }}
        >
          {syncBody(t, sync)}
        </p>

        {/* actions */}
        <div style={{ display: "flex", gap: 10, marginTop: 10 }}>
          {/* The overlay and setup screen coexist: while the overlay is
              live the setup stays open for editing, so the primary button
              toggles to "stop" (start is gated on a ready sync; stop is
              always available). */}
          <button
            className="btn btn-primary"
            style={{ flex: 1 }}
            disabled={!overlayActive && !startEnabled}
            onClick={() =>
              void api().then((b) =>
                overlayActive ? b.stop_overlay() : b.start_overlay(),
              )
            }
          >
            {overlayActive
              ? t("stop_floating_timer")
              : t("start_floating_timer")}
          </button>
          <button
            className="btn btn-ghost"
            style={{ height: 46, minWidth: 120 }}
            disabled={resyncInFlight}
            onClick={() => {
              setResyncInFlight(true);
              void api().then((b) => b.resync());
            }}
          >
            {resyncInFlight ? t("resync_in_flight") : t("resync")}
          </button>
        </div>
        {/* Opens the order tracker in its own pywebview window. */}
        <button
          className="btn btn-ghost"
          style={{ width: "100%", marginTop: 8, height: 40 }}
          onClick={() => void api().then((b) => b.open_order_tracker())}
        >
          {t("order_tracker_open")}
        </button>

        {/* manual calibration — collapsed by default, lives at the bottom;
            nudges the displayed time, never the box geometry */}
        <section className="card" style={{ marginTop: 8, padding: "6px 16px" }}>
          <button
            className="disclosure-row"
            aria-expanded={calibOpen}
            onClick={() => setCalibOpen((v) => !v)}
          >
            <span
              aria-hidden
              style={{
                fontSize: 11,
                color: "var(--text-faint)",
                transform: calibOpen ? "rotate(90deg)" : "none",
                transition: "transform var(--duration-fast) var(--ease-out)",
              }}
            >
              ▶
            </span>
            <span
              style={{
                flex: 1,
                textAlign: "left",
                fontSize: 14,
                fontWeight: 700,
              }}
            >
              {t("calibration_label")}
            </span>
            <span
              className="timer-digits"
              style={{ fontSize: 13, color: "var(--text-faint)" }}
            >
              {calibValue > 0 ? "+" : ""}
              {calibValue} {t("calibration_unit")}
            </span>
          </button>
          {calibOpen && (
            <div style={{ marginTop: 6, marginBottom: 4 }}>
              <div style={{ display: "flex", alignItems: "center", gap: 12 }}>
                <input
                  type="range"
                  className="range"
                  style={{ flex: 1 }}
                  min={-CALIBRATION_MS_LIMIT}
                  max={CALIBRATION_MS_LIMIT}
                  step={CALIBRATION_STEP_MS}
                  value={calibValue}
                  aria-label={t("calibration_label")}
                  onChange={(e) => previewCalib(Number(e.target.value))}
                  onPointerUp={commitCalib}
                  onKeyUp={commitCalib}
                  onBlur={commitCalib}
                />
                <button
                  className="btn btn-ghost"
                  style={{ height: 32, minWidth: 92, fontSize: 12 }}
                  disabled={calibValue === 0}
                  onClick={resetCalib}
                >
                  {t("calibration_reset")}
                </button>
              </div>
              <p
                style={{
                  margin: "6px 0 0",
                  fontSize: 12,
                  color: "var(--text-muted)",
                }}
              >
                {t("calibration_hint")}
              </p>
              <p
                style={{
                  margin: "6px 0 0",
                  fontSize: 12,
                  color: "var(--text-muted)",
                }}
              >
                {t("calibration_sync_hint")}
              </p>
            </div>
          )}
        </section>

        {/* footer */}
        <p
          style={{
            margin: "8px 2px 0",
            fontSize: 12,
            color: "var(--text-faint)",
          }}
        >
          {t("hint_double_click")}
        </p>
        <p
          style={{
            margin: "3px 2px 0",
            fontSize: 12,
            color: "var(--text-faint)",
          }}
        >
          {fontBundled ? t("font_bundled") : t("font_fallback")}
        </p>
      </div>
    </div>
  );
}
