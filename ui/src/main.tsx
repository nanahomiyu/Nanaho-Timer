import React from "react";
import ReactDOM from "react-dom/client";
import "./styles/global.css";
import { trackKeyNav } from "./components/keyNav";
import { trackPresses } from "./components/press";
import { installDesktopHost } from "./desktop";

const role = document.body.dataset.window ?? "setup";

// Each window supplies its own menus, so suppress the browser menu.
window.addEventListener("contextmenu", (e) => e.preventDefault());

// One chunk per window role: the overlay never parses the setup screen or
// the order tracker (shared code, the core included, lands in common chunks).
async function loadView(): Promise<React.ReactElement> {
  switch (role) {
    case "overlay": {
      const { OverlayWindow } = await import("./app/OverlayWindow");
      return <OverlayWindow />;
    }
    case "orders": {
      const { OrdersWindow } = await import("./app/OrdersWindow");
      return <OrdersWindow />;
    }
    case "practice": {
      const { PracticeWindow } = await import("./app/PracticeWindow");
      return <PracticeWindow />;
    }
    default: {
      const { SetupWindow } = await import("./app/SetupWindow");
      return <SetupWindow />;
    }
  }
}

trackKeyNav();
trackPresses();

// Install the Tauri desktop bridge before rendering the view.
const removeHost = await installDesktopHost(role);
if (removeHost) {
  window.addEventListener("pagehide", removeHost);
  import.meta.hot?.dispose(removeHost);
}

const view = await loadView();
ReactDOM.createRoot(document.getElementById("root")!).render(
  <React.StrictMode>{view}</React.StrictMode>,
);
