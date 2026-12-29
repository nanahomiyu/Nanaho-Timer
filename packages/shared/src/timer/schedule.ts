/**
 * The daily battle on this device: the browser's time-zone database resolves
 * the three candidate starts and the shared core picks the live one
 * (docs/core-contracts.md section 3). No rule lives here.
 */
import type { Boundaries } from "../contracts/dto";
import {
  BATTLE_DURATION_MS,
  PREP_DURATION_MS,
  chooseBattleStartMs,
  classifyPhase,
  defaultBattleTime,
  formatTimerCentiseconds,
  normalizeBattleTime,
  parseBattleTime,
  scheduleNeedsRefresh,
  snapUtcMsToCentisecond,
  type Phase,
} from "./timer";
import { formatTzLabel } from "./tzLabel";
import { scheduleIsStale } from "./visibility";

/** Names the pool family a zone's cold start picks (the core's rule; the
 * sync module supplies it, so this module never loads that code). */
export type RegionForZone = (tzIana: string) => string;

/**
 * Battle start around `nowMs`: the selected wall time on the local dates
 * yesterday / today / tomorrow (a spring-forward gap time moves forward by
 * the gap, an overlap time takes the earlier instant, per ECMAScript
 * local-time rules). Invalid text falls back to the default battle time.
 */
export function resolveBattleStartMs(
  battleTime: string,
  nowMs: number,
): number {
  const selected =
    parseBattleTime(battleTime) ??
    parseBattleTime(defaultBattleTime(new Date().getHours()));
  const hour = selected?.hour ?? 0;
  const minute = selected?.minute ?? 0;
  const now = new Date(nowMs);
  const at = (dayDelta: number) =>
    new Date(
      now.getFullYear(),
      now.getMonth(),
      now.getDate() + dayDelta,
      hour,
      minute,
    ).getTime();
  return chooseBattleStartMs([at(-1), at(0), at(1)], nowMs);
}

/** The device zone and the offset in force at `nowMs` (the battle instant's
 * own offset differs for up to a day around a DST change). */
export function zoneAt(nowMs: number): {
  tzIana: string;
  offsetMinutes: number;
} {
  return {
    tzIana: Intl.DateTimeFormat().resolvedOptions().timeZone ?? "UTC",
    offsetMinutes: -new Date(nowMs).getTimezoneOffset(),
  };
}

function boundariesFor(
  battleTime: string,
  battleStartUtcMs: number,
  computedAtUtcMs: number,
  zone: ReturnType<typeof zoneAt>,
  regionForZone: RegionForZone,
): Boundaries {
  return {
    battleTime,
    prepStartUtcMs: battleStartUtcMs - PREP_DURATION_MS,
    battleStartUtcMs,
    battleEndUtcMs: battleStartUtcMs + BATTLE_DURATION_MS,
    computedAtUtcMs,
    tzLabel: formatTzLabel(zone.offsetMinutes, zone.tzIana),
    tzIana: zone.tzIana,
    tzOffsetMinutes: zone.offsetMinutes,
    detectedRegion: regionForZone(zone.tzIana),
  };
}

export interface BattleChooser {
  /** The battle `battleTime` names when the raw clock reads `rawNowMs`: chosen
   * by the calibrated clock, the one the user sees, while the zone's offset
   * is the raw clock's. */
  boundariesAt(
    battleTime: string,
    rawNowMs: number,
    calibrationMs?: number,
  ): Boundaries;
}

/**
 * A host's schedule. The chosen battle and the instant it was chosen are
 * kept while the core's cache rule holds: every pull inside that window
 * returns the same `computedAtUtcMs`, so a renderer keeps one schedule object
 * (a fresh stamp per pull would read as a changed schedule).
 */
export function createBattleChooser(
  regionForZone: RegionForZone,
): BattleChooser {
  let cache: {
    key: string;
    offsetMinutes: number;
    computedAtUtcMs: number;
    battleStartUtcMs: number;
  } | null = null;
  return {
    boundariesAt(battleTime, rawNowMs, calibrationMs = 0) {
      const zone = zoneAt(rawNowMs);
      const nowMs = rawNowMs + calibrationMs;
      const key = `${battleTime}\u0000${zone.tzIana}`;
      if (
        !cache ||
        cache.key !== key ||
        // Same zone rules for the cached instant (a zone switch that keeps
        // the IANA name, or a tz-data update, must recompute).
        new Date(cache.battleStartUtcMs).getTimezoneOffset() !==
          cache.offsetMinutes ||
        scheduleNeedsRefresh(
          nowMs,
          cache.computedAtUtcMs,
          cache.battleStartUtcMs,
        )
      ) {
        const battleStartUtcMs = resolveBattleStartMs(battleTime, nowMs);
        cache = {
          key,
          offsetMinutes: new Date(battleStartUtcMs).getTimezoneOffset(),
          computedAtUtcMs: nowMs,
          battleStartUtcMs,
        };
      }
      return boundariesFor(
        battleTime,
        cache.battleStartUtcMs,
        cache.computedAtUtcMs,
        zone,
        regionForZone,
      );
    },
  };
}

export interface PhaseReading {
  phase: Phase;
  remainingMs: number;
  boundaries: Boundaries;
}

/**
 * One battle time as a surface shows it: the battle is held until the
 * renderer's own pull rule (`scheduleIsStale`) asks for the next one, so the
 * end reads 00:00:00 for the rollover guard like every live timer.
 */
export class BattleSchedule {
  /** Battle time in the stored format ("08:00 PM"). */
  readonly battleTime: string;
  private readonly regionForZone: RegionForZone;
  private held: Boundaries | null = null;

  /** Accepts anything in the battle-time grammar; throws outside it. */
  constructor(battleTime: string, regionForZone: RegionForZone) {
    const canonical = normalizeBattleTime(battleTime);
    if (!canonical) throw new RangeError(`invalid battle time: ${battleTime}`);
    this.battleTime = canonical;
    this.regionForZone = regionForZone;
  }

  boundariesAt(nowMs: number): Boundaries {
    if (
      !this.held ||
      scheduleIsStale(nowMs, this.held) ||
      this.held.tzOffsetMinutes !== -new Date(nowMs).getTimezoneOffset()
    ) {
      this.held = boundariesFor(
        this.battleTime,
        resolveBattleStartMs(this.battleTime, nowMs),
        nowMs,
        zoneAt(nowMs),
        this.regionForZone,
      );
    }
    return this.held;
  }

  reading(nowMs: number): PhaseReading {
    const boundaries = this.boundariesAt(nowMs);
    return {
      ...classifyPhase(snapUtcMsToCentisecond(nowMs), boundaries),
      boundaries,
    };
  }
}

export interface Reading extends PhaseReading {
  /** `formatTimerCentiseconds(remainingMs)`. */
  text: string;
}

/** One reading as the live timer draws it: the manual calibration is added to
 * "now" before the centisecond snap; the phase boundaries never move. */
export function readingAt(
  utcMs: number,
  options: { schedule: BattleSchedule; calibrationMs?: number },
): Reading {
  const reading = options.schedule.reading(
    utcMs + (options.calibrationMs ?? 0),
  );
  return { ...reading, text: formatTimerCentiseconds(reading.remainingMs) };
}

/** The boundary a phase counts toward. */
export function nextBoundaryUtc(
  phase: Phase,
  b: Pick<Boundaries, "prepStartUtcMs" | "battleStartUtcMs" | "battleEndUtcMs">,
): number {
  switch (phase) {
    case "WAITING":
      return b.prepStartUtcMs;
    case "PREP":
      return b.battleStartUtcMs;
    case "BATTLE":
    case "DONE":
      return b.battleEndUtcMs;
  }
}
