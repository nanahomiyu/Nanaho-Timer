/**
 * Floating timer overlay — the contract-critical surface.
 *
 * Renders ONLY timer text (no sync state — timer-surface rule). The rAF
 * loop writes snapped `MM:SS:CC` straight into DOM text nodes; React
 * re-renders only on preference changes. Inter's real `tnum` tabular
 * numerals keep every digit in a fixed slot at 100 Hz.
 *
 * Sizing: the window box is computed in Python from `overlay_scale`
 * (compact hug at 100 %); the fonts here derive from the same scale so
 * box and glyphs stay proportional. A scale-to-fit transform still
 * guards the far-out WAITING phase where minutes outgrow two digits.
 *
 * Interaction: drag anywhere (pywebview easy_drag); right-click opens the
 * popup menu *window* (the box itself is too small to host a DOM menu — it
 * cropped). The setup window stays visible while the overlay runs, so there
 * is no double-click-to-reopen-settings anymore - edits there flow to the
 * overlay live.
 */

import { useEffect, useRef } from "react";
import { api } from "../lib/bridge";
import { utcNowMs } from "../lib/clock";
import {
  classifyPhase,
  formatOffsetSeconds,
  formatTimerCentiseconds,
  snapUtcMsToCentisecond,
} from "../lib/timer";
import { useAppCore } from "../lib/useAppCore";

const BASE_MAIN_FONT = 34;
const BASE_OFFSET_FONT = 12;

export function OverlayWindow() {
  const core = useAppCore();
  const { settings, boundaries } = core;

  const mmRef = useRef<HTMLSpanElement>(null);
  const ssRef = useRef<HTMLSpanElement>(null);
  const ccRef = useRef<HTMLSpanElement>(null);
  const rowRef = useRef<HTMLDivElement>(null);
  const leftOffsetRef = useRef<HTMLSpanElement>(null);
  const rightOffsetRef = useRef<HTMLSpanElement>(null);

  const scale = (settings?.overlay_scale ?? 100) / 100;
  const overlayFps = settings?.overlay_fps ?? 0;
  const showMs = settings?.show_ms ?? true;
  const offsets = settings?.advanced_mode_enabled
    ? settings.offsets_ms.slice(0, 2)
    : [];
  const hasOffsets = offsets.length > 0;

  useEffect(() => {
    if (!boundaries) return;
    // Render cadence: smooth (0) drives the loop off requestAnimationFrame
    // at the display refresh; a preset throttles to a self-scheduled
    // setTimeout at `1000/fps`, so capped mode genuinely sleeps the CPU
    // between frames instead of waking 60x/s only to skip the work.
    const frameDelayMs = overlayFps > 0 ? 1000 / overlayFps : 0;
    let raf = 0;
    let timeout = 0;
    let lastMm = "";
    let lastSs = "";
    let lastCc = "";
    const offsetTexts = ["", ""];
    const schedule = () => {
      if (frameDelayMs > 0) timeout = window.setTimeout(tick, frameDelayMs);
      else raf = requestAnimationFrame(tick);
    };
    const fit = () => {
      // Fixed window box + growing minutes field: scale-to-fit when the
      // rendered line outgrows the box (legacy truncated instead).
      const row = rowRef.current;
      if (!row) return;
      row.style.transform = "none";
      const overflow = row.scrollWidth / Math.max(row.clientWidth, 1);
      if (overflow > 1) row.style.transform = `scale(${1 / overflow})`;
    };
    const tick = () => {
      schedule();
      const now = utcNowMs();
      if (now === null) return;
      const snapped = snapUtcMsToCentisecond(now);
      const { remainingMs } = classifyPhase(snapped, boundaries);
      const text = formatTimerCentiseconds(remainingMs);
      // "MM:SS:CC" — MM grows beyond two digits during a far-out WAITING
      // phase (e.g. "421:44:12"); SS / CC are bounded two-digit fields.
      const cc = text.slice(-2);
      const ss = text.slice(-5, -3);
      const mm = text.slice(0, -6);
      if (mm !== lastMm && mmRef.current) {
        const lengthChanged = mm.length !== lastMm.length;
        mmRef.current.textContent = mm;
        lastMm = mm;
        if (lengthChanged) fit();
      }
      if (ss !== lastSs && ssRef.current) {
        ssRef.current.textContent = ss;
        lastSs = ss;
      }
      // When "show ms" is off the CC span is unmounted (see OverlayLine);
      // skip the write so we never touch a detached ref.
      if (showMs && cc !== lastCc && ccRef.current) {
        ccRef.current.textContent = cc;
        lastCc = cc;
      }
      if (offsets.length) {
        const refs = [leftOffsetRef, rightOffsetRef];
        for (let i = 0; i < offsets.length; i++) {
          const value = formatOffsetSeconds(remainingMs, offsets[i]);
          if (value !== offsetTexts[i] && refs[i].current) {
            refs[i].current!.textContent = value;
            offsetTexts[i] = value;
          }
        }
      }
    };
    // The window box resizes asynchronously after a scale change — refit
    // whenever the viewport settles on its new size.
    window.addEventListener("resize", fit);
    // Fonts swap in after first paint; a fit computed against the
    // fallback face is stale once Inter loads.
    void document.fonts.ready.then(fit);
    schedule();
    return () => {
      window.removeEventListener("resize", fit);
      cancelAnimationFrame(raf);
      window.clearTimeout(timeout);
    };
    // offsets/scale/fps/show-ms are derived from settings; key the loop on
    // their serialised value so an edit rebuilds the closure (and re-fits
    // the line after the CC span mounts/unmounts).
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [boundaries, JSON.stringify(offsets), scale, overlayFps, showMs]);

  return (
    <div
      style={{
        height: "100vh",
        width: "100vw",
        background: "var(--overlay-bg)",
        border: "1px solid var(--overlay-border)",
        boxSizing: "border-box",
        display: "flex",
        flexDirection: "column",
        overflow: "hidden",
        cursor: "default",
      }}
      onContextMenu={(e) => {
        e.preventDefault();
        void api().then((b) => b.open_overlay_menu());
      }}
    >
      <div
        ref={rowRef}
        className="timer-digits"
        style={{
          flex: 1,
          display: "flex",
          alignItems: "center",
          justifyContent: "center",
          color: "var(--overlay-text)",
          fontSize: BASE_MAIN_FONT * scale,
          lineHeight: 1,
          whiteSpace: "nowrap",
        }}
      >
        <OverlayLine
          mmRef={mmRef}
          ssRef={ssRef}
          ccRef={ccRef}
          showMs={showMs}
        />
      </div>
      {hasOffsets && (
        <div
          className="timer-digits"
          style={{
            display: "flex",
            justifyContent: "space-between",
            padding: `0 ${Math.round(8 * scale)}px ${Math.round(3 * scale)}px`,
            color: "var(--overlay-muted)",
            fontSize: BASE_OFFSET_FONT * scale,
            lineHeight: 1,
          }}
        >
          <span ref={leftOffsetRef}>00</span>
          {offsets.length > 1 ? <span ref={rightOffsetRef}>00</span> : <span />}
        </div>
      )}
    </div>
  );
}

function OverlayLine(props: {
  mmRef: React.RefObject<HTMLSpanElement | null>;
  ssRef: React.RefObject<HTMLSpanElement | null>;
  ccRef: React.RefObject<HTMLSpanElement | null>;
  showMs: boolean;
}) {
  const colonStyle = {
    color: "var(--overlay-colon)",
    fontSize: "0.9em",
    position: "relative" as const,
    top: "-0.04em",
    margin: "0 0.06em",
  };
  return (
    <span>
      <span ref={props.mmRef}>00</span>
      <span style={colonStyle}>:</span>
      <span ref={props.ssRef}>00</span>
      {/* "show ms" off → drop the centisecond field and its colon; the
          window box narrows in Python to hug the shorter MM:SS line. */}
      {props.showMs && (
        <>
          <span style={colonStyle}>:</span>
          <span ref={props.ccRef}>00</span>
        </>
      )}
    </span>
  );
}
