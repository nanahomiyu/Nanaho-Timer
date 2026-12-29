/** What the tracker asks before it lets something go. */
import type { OrderTrackerState, Side } from "./types";

export type OrderQuestion = {
  /** The match it was asked about. */
  epoch: number;
} & (
  | { kind: "remove"; side: Side; orderId: number }
  | { kind: "clear" | "new" }
);

/** Whether the question still asks about something that is there: its match,
 * running, with the order, any order, or another battle to go on to. */
export function questionApplies(
  question: OrderQuestion,
  { match, active }: Pick<OrderTrackerState, "match" | "active">,
): boolean {
  if (match.phase === "ended" || match.epoch !== question.epoch) return false;
  switch (question.kind) {
    case "remove":
      return active.some(
        ([side, id]) => side === question.side && id === question.orderId,
      );
    case "clear":
      return active.length > 0;
    case "new":
      return match.next !== null;
  }
}
