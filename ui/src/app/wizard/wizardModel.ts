/**
 * The first-run setup wizard: the pure half (no DOM, no bridge), so the
 * Android and Apple apps can mirror it line for line
 * (docs/windows-webview-architecture.md, "First-run setup wizard").
 *
 * Who sees it: a host settings snapshot with `wizard_seen === ""` opens it on
 * launch (a new user, or the first 2.0.0 launch on a 1.2.x config; the host
 * decides `wizard_upgrade` once, from the raw stored settings). Finishing,
 * skipping or closing it stores WIZARD_VERSION, so it never opens on its own
 * again; the setup screen re-opens it on request.
 *
 * Which steps: the flow (new user or upgrader) and what the host can do
 * (`WizardHost`) pick the list. Every step writes through the setup
 * screen's own setters; the wizard keeps no settings of its own.
 */

export const WIZARD_VERSION = "2.0.0";

export type WizardStep =
  | "welcome"
  | "whatsnew"
  | "battle"
  | "sync"
  | "surface"
  | "look"
  | "offsets"
  | "rhythm"
  | "done";

export type WizardFlow = "new" | "upgrade";

/** What the host offers; the copy and the controls follow it. */
export interface WizardHost {
  /** "desktop": a floating window (Windows / Linux / macOS shell);
   * "web": the browser app's in-page box with pop-out; "native": overlay or
   * fullscreen (Android) / PiP or fullscreen (iOS), the ports' choice step. */
  surface: "desktop" | "web" | "native";
  /** Battle practice ships on this host. */
  practice: boolean;
}

export const DESKTOP_HOST: WizardHost = { surface: "desktop", practice: true };
export const WEB_HOST: WizardHost = { surface: "web", practice: true };

/**
 * New users walk every step. Upgraders already have a battle time and a
 * synced clock: they get the "what's new" page, the two new things worth
 * trying (look, rhythm aids) and the end.
 */
export function wizardSteps(flow: WizardFlow): readonly WizardStep[] {
  return flow === "upgrade"
    ? ["whatsnew", "look", "rhythm", "done"]
    : [
        "welcome",
        "battle",
        "sync",
        "surface",
        "look",
        "offsets",
        "rhythm",
        "done",
      ];
}

/** The items on the "what's new" page, in order. */
export type WhatsNewItem = "fps" | "offsets" | "look" | "rhythm" | "practice";

export function whatsNewItems(host: WizardHost): readonly WhatsNewItem[] {
  const items: WhatsNewItem[] = ["fps", "offsets", "look", "rhythm"];
  if (host.practice) items.push("practice");
  return items;
}

/** Opens on launch: the host stored no finished version yet. An absent key
 * (a host without the wizard) never opens it. */
export function wizardDue(seen: string | undefined): boolean {
  return seen === "";
}

export interface WizardState {
  flow: WizardFlow;
  index: number;
}

export type WizardAction = "next" | "back";

/** One move; `null` = the wizard ends (Next on the last step). Back on the
 * first step stays put. Skip / close / finish are not moves: the host
 * stores WIZARD_VERSION and closes. */
export function wizardMove(
  s: WizardState,
  action: WizardAction,
): WizardState | null {
  const last = wizardSteps(s.flow).length - 1;
  const index = Math.min(Math.max(s.index, 0), last);
  if (action === "back") return { ...s, index: Math.max(0, index - 1) };
  return index >= last ? null : { ...s, index: index + 1 };
}

export const stepAt = (s: WizardState): WizardStep => {
  const steps = wizardSteps(s.flow);
  return steps[Math.min(Math.max(s.index, 0), steps.length - 1)];
};

/** The last page's line while the timer already runs: without its second
 * sentence, which offers to start it (the same place in every language). */
export const lineWithoutStart = (line: string): string =>
  line.replace(/^([^.!。！]+[.!。！]\s*)[^.!。！]+[.!。！]\s*(?=\S)/, "$1");

/** Each step's line, by i18n key: the guide shows its text, her staging reads its record. */
export function stepLineKey(
  step: WizardStep,
  host: WizardHost,
  flow: WizardFlow,
): string {
  switch (step) {
    case "whatsnew":
      return "wizard_new_line";
    case "surface":
      return host.surface === "desktop"
        ? "wizard_surface_line"
        : `wizard_surface_line_${host.surface}`;
    case "done":
      if (flow === "upgrade") return "wizard_done_line_upgrade";
      return host.surface === "native"
        ? "wizard_done_line_native"
        : "wizard_done_line";
    case "welcome":
    case "sync":
    case "battle":
    case "offsets":
    case "look":
    case "rhythm":
      return `wizard_${step}_line`;
  }
}
