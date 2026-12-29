/** The tracker window's session, over the bridge to its host. */

import {
  OrdersController,
  type OrderPrefs,
  type OrderStamp,
  type OrdersHost,
} from "@nanaho/shared/orders";
import { api } from "../lib/bridge";

/** What a host adds to the bridge for the tracker. */
export interface OrdersBridge {
  orders_context(): Promise<{
    catalog: unknown;
    prefs: unknown;
    match?: unknown;
  }>;
  order_stamp(): Promise<OrderStamp>;
  /** `seq`, from the desktop only, orders saves that overlap. */
  save_order_prefs(
    prefs: OrderPrefs & { seq?: number },
  ): Promise<{ ok: boolean; code?: string }>;
  /** Keep the running match, as text only the session reads, until the app
   * (in the browser, the tab) is closed. */
  keep_order_match(match: string | null, seq: number): Promise<{ ok: boolean }>;
}

async function ordersBridge(): Promise<OrdersBridge> {
  const bridge = (await api()) as Awaited<ReturnType<typeof api>> &
    Partial<OrdersBridge>;
  // A host that loads the catalogue on demand adds its methods then.
  if (!bridge.orders_context) await bridge.orders_bootstrap();
  return bridge as OrdersBridge;
}

const host: OrdersHost = {
  context: async () => (await ordersBridge()).orders_context(),
  stamp: async () => (await ordersBridge()).order_stamp(),
  savePrefs: async (prefs, seq) => {
    const { ok, code } = await (
      await ordersBridge()
    ).save_order_prefs(seq === undefined ? prefs : { ...prefs, seq });
    // Unsaved, the host still has them and writes them when it can.
    if (!ok && code !== "settings_unsaved")
      throw new Error(`the host refused the prefs: ${code ?? "no reason"}`);
  },
  keepMatch: async (match, seq) => {
    const { ok } = await (await ordersBridge()).keep_order_match(match, seq);
    if (!ok) throw new Error("the host refused the match");
  },
};

/** The desktop destroys the window without a word to the page, and its host
 * orders overlapping saves. Every other host gets one at a time. Its bridge,
 * in place before the first render, is the only one with a clock model. */
const onDesktop = () =>
  typeof window.pywebview?.api.get_clock_model === "function";

let controller: OrdersController | null = null;
const flush = () => controller?.flush();

/** The page's tracker. It outlives the window component, so leaving the
 * tracker view and coming back keeps the match. */
export function ordersController(): OrdersController {
  if (!controller) {
    controller = new OrdersController(host, {
      immediateSave: onDesktop(),
    });
    // Whichever of the two this engine still sends to a closing window.
    window.addEventListener("beforeunload", flush);
    window.addEventListener("pagehide", flush);
  }
  return controller;
}

/** Forget the current match. */
export function resetOrdersController(): void {
  controller = null;
}
