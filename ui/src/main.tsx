import React from "react";
import ReactDOM from "react-dom/client";
import "./styles/global.css";
import { SetupWindow } from "./app/SetupWindow";
import { OverlayWindow } from "./app/OverlayWindow";
import { OrdersWindow } from "./app/OrdersWindow";
import { MenuWindow } from "./app/MenuWindow";

const role = document.body.dataset.window ?? "setup";

// The overlay is a solid instrument box — suppress the browser context
// menu app-wide (each window builds its own menus where needed).
window.addEventListener("contextmenu", (e) => e.preventDefault());

// Suppress WebView2's activation auto-focus. Whenever the setup window is
// revealed/activated, WebView2 puts keyboard focus on the first control
// (the theme button), leaving an unwanted focus ring + tooltip at every
// launch and every re-open. Drop any focus that arrives WITHOUT a recent
// user gesture — real click/Tab/typing focus is untouched (those set the
// gesture flag first), so this only ever clears activation auto-focus.
if (role === "setup") {
  let lastGestureAt = 0;
  const markGesture = () => {
    lastGestureAt = Date.now();
  };
  for (const ev of ["pointerdown", "keydown", "wheel", "touchstart"]) {
    document.addEventListener(ev, markGesture, { capture: true });
  }
  document.addEventListener(
    "focusin",
    (e) => {
      if (Date.now() - lastGestureAt > 300) {
        const target = e.target;
        if (target instanceof HTMLElement && target !== document.body) {
          target.blur();
        }
      }
    },
    { capture: true },
  );
}

const view =
  role === "overlay" ? (
    <OverlayWindow />
  ) : role === "orders" ? (
    <OrdersWindow />
  ) : role === "menu" ? (
    <MenuWindow />
  ) : (
    <SetupWindow />
  );

ReactDOM.createRoot(document.getElementById("root")!).render(
  <React.StrictMode>{view}</React.StrictMode>,
);
