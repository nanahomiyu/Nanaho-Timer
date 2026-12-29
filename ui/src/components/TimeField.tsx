/**
 * The battle-time entry: one field that reads like the
 * time it holds, `09 : 00`, with an AM / PM switch beside it. No popover and
 * no grid of numbers. Rules (ui/src/lib/timeEntry.ts):
 *
 *  - Click or tab into the hour or the minute and type: type-ahead fills the
 *    segment and moves on ("9" -> 09, then the minute; "1" waits for 10-12).
 *  - Arrow Up / Down and the mouse wheel (while the segment has focus) step
 *    and wrap; Arrow Left / Right move between the segments; Backspace drops
 *    a pending digit; "a" / "p" pick AM / PM from either segment. While a
 *    digit is pending nothing is saved, and Escape gives the whole last
 *    saved time back, AM / PM too.
 *  - A phone gets its number pad (`inputMode="numeric"`); the digits arrive
 *    through the input event there, so both paths feed the same rule.
 *  - An IME's provisional text and its keys do nothing; its final text is
 *    read once, when the composition ends. A paste is a whole time or
 *    nothing (the core's battle-time grammar). Chords (Select All, copy,
 *    paste) and a zoom wheel belong to the host.
 *  - Each segment is a spinbutton (value, range, name); the field commits
 *    when a segment completes, steps, or loses focus, and only on change.
 */
import { useEffect, useLayoutEffect, useRef, useState } from "react";
import {
  digitsOf,
  pad2,
  segmentText,
  settle,
  stepSegment,
  typeDigit,
  type SegmentState,
  type TimeSegment,
} from "../lib/timeEntry";
import { imeKey } from "../lib/shortcuts";
import { normalizeBattleTime } from "../lib/timer";
import { Segmented } from "./controls";
import { cancelDraft, useDraft } from "./layers";
import { selectOnPress } from "./selectOnPress";

export type Meridiem = "AM" | "PM";
export interface TimeValue {
  hour: number;
  minute: number;
  meridiem: Meridiem;
}

/** Wheel travel (px) per step for pixel-precise wheels and trackpads. */
const WHEEL_STEP_PX = 40;

const sameTime = (a: TimeValue, b: TimeValue) =>
  a.hour === b.hour && a.minute === b.minute && a.meridiem === b.meridiem;

export function TimeField(props: {
  value: TimeValue;
  onCommit: (next: TimeValue) => void;
  label: string;
  hourLabel: string;
  minuteLabel: string;
  meridiemLabel: string;
}) {
  // The live state sits in a ref: a completed segment moves focus inside
  // the same key event, and the blur that follows must see the new value.
  const live = useRef<{
    hour: SegmentState;
    minute: SegmentState;
    meridiem: Meridiem;
  }>({
    hour: { value: props.value.hour, pending: "" },
    minute: { value: props.value.minute, pending: "" },
    meridiem: props.value.meridiem,
  });
  const [, rerender] = useState(0);
  const groupRef = useRef<HTMLDivElement>(null);
  const hourRef = useRef<HTMLInputElement>(null);
  const minuteRef = useRef<HTMLInputElement>(null);
  const sent = useRef(props.value);
  const lastProp = useRef(props.value);
  const deferred = useRef<TimeValue | null>(null);

  /** The field shows `time`, which is what is saved. */
  const show = (time: TimeValue) => {
    deferred.current = null;
    sent.current = time;
    live.current = {
      hour: { value: time.hour, pending: "" },
      minute: { value: time.minute, pending: "" },
      meridiem: time.meridiem,
    };
    rerender((n) => n + 1);
  };

  const commit = () => {
    const { hour, minute, meridiem } = live.current;
    const last = sent.current;
    if (
      hour.pending ||
      minute.pending ||
      (last.hour === hour.value &&
        last.minute === minute.value &&
        last.meridiem === meridiem)
    )
      return;
    sent.current = { hour: hour.value, minute: minute.value, meridiem };
    deferred.current = null;
    props.onCommit(sent.current);
  };

  const apply = (which: TimeSegment, s: SegmentState, done: boolean) => {
    live.current = { ...live.current, [which]: s };
    rerender((n) => n + 1);
    commit();
    if (done && which === "hour") minuteRef.current?.focus();
  };
  const typeAll = (which: TimeSegment, digits: string) => {
    let s = live.current[which];
    let done = false;
    for (const ch of digits) {
      const r = typeDigit(which, s, Number(ch));
      s = r.state;
      done = r.done;
    }
    apply(which, s, done);
  };
  const step = (which: TimeSegment, delta: number) => {
    const s = settle(which, live.current[which]);
    apply(
      which,
      { value: stepSegment(which, s.value, delta), pending: "" },
      false,
    );
  };
  const pickMeridiem = (m: Meridiem) => {
    live.current = { ...live.current, meridiem: m };
    rerender((n) => n + 1);
    commit();
  };

  // Escape gives up a half-typed edit before it may close anything.
  useDraft({
    owns: (target) =>
      target !== null &&
      (target === hourRef.current || target === minuteRef.current),
    cancel: () => {
      const { hour, minute } = live.current;
      if (!hour.pending && !minute.pending) return false;
      show(deferred.current ?? sent.current);
      return true;
    },
  });

  const onKey = (which: TimeSegment) => (e: React.KeyboardEvent) => {
    const k = e.key;
    if (e.ctrlKey || e.metaKey || e.altKey || imeKey(e.nativeEvent)) return;
    if (k === "Escape" && !e.defaultPrevented && cancelDraft(e.target)) {
      e.preventDefault();
      return;
    }
    if (/^\d$/.test(k)) {
      e.preventDefault();
      typeAll(which, k);
    } else if (k === "ArrowUp" || k === "ArrowDown") {
      e.preventDefault();
      step(which, k === "ArrowUp" ? 1 : -1);
    } else if (k === "ArrowRight" && which === "hour") {
      e.preventDefault();
      minuteRef.current?.focus();
    } else if (k === "ArrowLeft" && which === "minute") {
      e.preventDefault();
      hourRef.current?.focus();
    } else if (k === "Backspace" || k === "Delete") {
      e.preventDefault();
      apply(which, { ...live.current[which], pending: "" }, false);
    } else if (k === "a" || k === "A" || k === "p" || k === "P") {
      e.preventDefault();
      pickMeridiem(k.toLowerCase() === "a" ? "AM" : "PM");
    } else if (k === "Enter") {
      apply(which, settle(which, live.current[which]), false);
    } else if (k.length === 1) {
      // nothing else ever lands in the field
      e.preventDefault();
    }
  };

  // An IME's text while it composes: the segment shows it as the IME wrote
  // it (putting the segment's own text back mid-composition ends the
  // composition) and reads its digits once, when it ends.
  const [composing, setComposing] = useState<{
    which: TimeSegment;
    text: string;
  } | null>(null);
  const composingRef = useRef(composing);
  composingRef.current = composing;

  // Remote updates repaint an unfocused, pristine field without clobbering
  // active typing; an update that lands mid-focus is applied on blur unless
  // the user commits an edit first.
  const {
    hour: propHour,
    minute: propMinute,
    meridiem: propMeridiem,
  } = props.value;
  useLayoutEffect(() => {
    const next: TimeValue = {
      hour: propHour,
      minute: propMinute,
      meridiem: propMeridiem,
    };
    if (sameTime(next, lastProp.current)) return;
    lastProp.current = next;
    const active = groupRef.current?.ownerDocument.activeElement;
    const focused =
      active !== null &&
      active !== undefined &&
      (groupRef.current?.contains(active) ?? false);
    const editing =
      focused ||
      composingRef.current !== null ||
      live.current.hour.pending !== "" ||
      live.current.minute.pending !== "";
    if (editing) {
      deferred.current = next;
      return;
    }
    show(next);
  }, [propHour, propMinute, propMeridiem]);
  // A phone keyboard reports its keys as "Unidentified": its digits and its
  // backspace come in through the input event instead (keydown already took
  // the rest). A paste and a drop never land as typing.
  const onInput = (which: TimeSegment) => (e: React.ChangeEvent) => {
    const ev = e.nativeEvent as InputEvent;
    if (composing?.which === which) {
      setComposing({ which, text: (e.target as HTMLInputElement).value });
    } else if (ev.inputType === "insertText") {
      const digits = digitsOf(ev.data ?? "");
      if (digits) typeAll(which, digits);
    } else if (ev.inputType.startsWith("delete")) {
      apply(which, { ...live.current[which], pending: "" }, false);
    }
  };
  const onCompositionEnd =
    (which: TimeSegment) => (e: React.CompositionEvent) => {
      setComposing(null);
      const digits = digitsOf(e.data);
      if (digits) typeAll(which, digits);
    };
  const onPaste = (e: React.ClipboardEvent) => {
    e.preventDefault();
    const time = normalizeBattleTime(e.clipboardData.getData("text"));
    if (!time) return;
    live.current = {
      hour: { value: Number(time.slice(0, 2)), pending: "" },
      minute: { value: Number(time.slice(3, 5)), pending: "" },
      meridiem: time.slice(6) as Meridiem,
    };
    rerender((n) => n + 1);
    commit();
  };

  // The wheel steps a focused segment and never scrolls the page under it
  // (a native listener: React's wheel handler is passive).
  const stepRef = useRef(step);
  useEffect(() => {
    stepRef.current = step;
  });
  useEffect(() => {
    const els: [TimeSegment, HTMLInputElement | null][] = [
      ["hour", hourRef.current],
      ["minute", minuteRef.current],
    ];
    const offs = els.map(([which, el]) => {
      let acc = 0;
      const onWheel = (e: WheelEvent) => {
        // Ctrl / Cmd + wheel (and a trackpad pinch) zooms
        if (
          !el ||
          el.ownerDocument.activeElement !== el ||
          e.ctrlKey ||
          e.metaKey ||
          // a sideways scroll is not a step
          Math.abs(e.deltaX) > Math.abs(e.deltaY)
        )
          return;
        e.preventDefault();
        if (e.deltaMode !== 0) {
          stepRef.current(which, e.deltaY < 0 ? 1 : -1);
          return;
        }
        acc += e.deltaY;
        while (Math.abs(acc) >= WHEEL_STEP_PX) {
          stepRef.current(which, acc < 0 ? 1 : -1);
          acc -= Math.sign(acc) * WHEEL_STEP_PX;
        }
      };
      el?.addEventListener("wheel", onWheel, { passive: false });
      return () => el?.removeEventListener("wheel", onWheel);
    });
    return () => offs.forEach((off) => off());
  }, []);

  const input = (which: TimeSegment, label: string) => {
    const s = live.current[which];
    const max = which === "hour" ? 12 : 59;
    return (
      <input
        ref={which === "hour" ? hourRef : minuteRef}
        className="tf-seg num"
        type="text"
        inputMode="numeric"
        autoComplete="off"
        spellCheck={false}
        role="spinbutton"
        aria-label={label}
        aria-valuemin={which === "hour" ? 1 : 0}
        aria-valuemax={max}
        aria-valuenow={s.value}
        aria-valuetext={pad2(s.value)}
        data-pending={s.pending ? "" : undefined}
        value={composing?.which === which ? composing.text : segmentText(s)}
        onKeyDown={onKey(which)}
        onChange={onInput(which)}
        onCompositionStart={(e) =>
          setComposing({ which, text: e.currentTarget.value })
        }
        onCompositionEnd={onCompositionEnd(which)}
        onPaste={onPaste}
        onBlur={() => apply(which, settle(which, live.current[which]), false)}
        {...selectOnPress}
      />
    );
  };

  return (
    <div
      ref={groupRef}
      className="tfield"
      role="group"
      aria-label={props.label}
      onBlur={(e) => {
        if (
          e.relatedTarget instanceof Node &&
          groupRef.current?.contains(e.relatedTarget)
        )
          return;
        if (deferred.current) show(deferred.current);
      }}
    >
      <div
        className="tf-box field"
        onPointerDown={(e) => {
          // a press on the box's padding or colon lands in the hour
          if (e.target === e.currentTarget) {
            e.preventDefault();
            hourRef.current?.focus();
          }
        }}
      >
        {input("hour", props.hourLabel)}
        <span className="tf-colon" aria-hidden="true">
          :
        </span>
        {input("minute", props.minuteLabel)}
      </div>
      <div className="tf-mer">
        <Segmented
          label={props.meridiemLabel}
          value={live.current.meridiem}
          options={[
            { value: "AM", label: "AM" },
            { value: "PM", label: "PM" },
          ]}
          onChange={pickMeridiem}
        />
      </div>
    </div>
  );
}
