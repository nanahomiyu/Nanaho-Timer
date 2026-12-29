/**
 * What lives for the window's whole session, across every mount of her stage
 * (the overlay, a narrow window or the header button unmount it): her tap
 * memory (each special row once a session, the general walk), her arrival
 * greeting (once), and the wizard step she last staged. Android keeps the same in the remembered stage state, Apple in
 * MascotSession.
 */
import { FRESH_MEMORY, type TapMemory } from "./mascotModel";

export const mascotSession = {
  memory: FRESH_MEMORY as TapMemory,
  greeted: false,
  /** The wizard run and step she last staged (a remount on the same step does not restage it). */
  lastStep: null as string | null,
  /** The wizard run whose voiced line has sounded (Back does not repeat it). */
  voicedRun: null as number | null,
};

/** A fresh session. */
export function resetMascotSession(): void {
  mascotSession.memory = FRESH_MEMORY;
  mascotSession.greeted = false;
  mascotSession.lastStep = null;
  mascotSession.voicedRun = null;
}
