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
 * Interaction: drag anywhere (pywebview easy_drag), double-click reopens
 * settings, right-click opens the popup menu *window* (the box itself is
 * too small to host a DOM menu — it cropped).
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
  const offsets = settings?.advanced_mode_enabled
    ? settings.offsets_ms.slice(0, 2)
    : [];
  const hasOffsets = offsets.length > 0;

  useEffect(() => {
    if (!boundaries) return;
    let raf = 0;
    let lastMm = "";
    let lastSs = "";
    let lastCc = "";
    const offsetTexts = ["", ""];
    const fit = () => {
      // Fixed window box + growing minutes field: scale-to-fit when the
      // rendered line outgrows the box (the timer scales down to fit
      // instead).
      const row = rowRef.current;
      if (!row) return;
      row.style.transform = "none";
      const overflow = row.scrollWidth / Math.max(row.clientWidth, 1);
      if (overflow > 1) row.style.transform = `scale(${1 / overflow})`;
    };
    const tick = () => {
      raf = requestAnimationFrame(tick);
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
      if (cc !== lastCc && ccRef.current) {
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
    raf = requestAnimationFrame(tick);
    return () => {
      window.removeEventListener("resize", fit);
      cancelAnimationFrame(raf);
    };
    // offsets/scale are derived from settings; key the loop on their
    // serialised value so an edit rebuilds the closure.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [boundaries, JSON.stringify(offsets), scale]);

  const openSettings = () => void api().then((b) => b.open_settings());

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
      onDoubleClick={openSettings}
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
        <OverlayLine mmRef={mmRef} ssRef={ssRef} ccRef={ccRef} />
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
      <span style={colonStyle}>:</span>
      <span ref={props.ccRef}>00</span>
    </span>
  );
}
