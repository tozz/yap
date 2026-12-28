// Include phoenix_html to handle method=PUT/DELETE in forms and buttons.
import "phoenix_html";
// Establish Phoenix Socket and LiveView configuration.
import { Socket } from "phoenix";
import { LiveSocket } from "phoenix_live_view";
import { hooks as colocatedHooks } from "phoenix-colocated/yap";
import { guardDisabledControls } from "./components/disabled_controls";
import { liveSocketStorage } from "./components/live_socket_storage";
import { bindPageLoadingEvents, pageLoadingBar } from "./components/page_loading_bar";
import { bindTooltips } from "./components/tooltips";
import { connectWorkspace } from "./components/workspace";
// Hooks
import { DialogHook } from "./hooks/dialog";
import { GoalPicker } from "./hooks/goal_picker";
import { Planner } from "./hooks/planner";
import { RouteDetails, RouteMap } from "./hooks/route_map";
import { StashPaste } from "./hooks/stash_paste";
import { LocalBuilds } from "./planner/saves";

const csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content");
const liveSocket = new LiveSocket("/live", Socket, {
  ...liveSocketStorage(),
  hooks: { ...colocatedHooks, Dialog: DialogHook, GoalPicker, LocalBuilds, Planner, RouteDetails, RouteMap, StashPaste },
  params: { _csrf_token: csrfToken },
});

guardDisabledControls();
bindTooltips();

// Show progress bar on live navigation and form submits
const loadingBar = pageLoadingBar();
bindPageLoadingEvents(window, loadingBar);

connectWorkspace(window, liveSocket);

// expose liveSocket on window for web console debug logs and latency simulation:
// >> liveSocket.enableDebug()
// >> liveSocket.enableLatencySim(1000)  // enabled for duration of browser session
// >> liveSocket.disableLatencySim()
window.liveSocket = liveSocket;

// The lines below enable quality of life phoenix_live_reload
// development features:
//
//     1. stream server logs to the browser console
//     2. click on elements to jump to their definitions in your code editor
//
if (process.env.NODE_ENV === "development") {
  window.addEventListener("phx:live_reload:attached", ({ detail: reloader }) => {
    // Enable server log streaming to client.
    // Disable with reloader.disableServerLogs()
    reloader.enableServerLogs();

    // Open configured PLUG_EDITOR at file:line of the clicked element's HEEx component
    //
    //   * click with "c" key pressed to open at caller location
    //   * click with "d" key pressed to open at function component definition location
    let keyDown;
    window.addEventListener("keydown", (e) => (keyDown = e.key));
    window.addEventListener("keyup", (_e) => (keyDown = null));
    window.addEventListener(
      "click",
      (e) => {
        if (keyDown === "c") {
          e.preventDefault();
          e.stopImmediatePropagation();
          reloader.openEditorAtCaller(e.target);
        } else if (keyDown === "d") {
          e.preventDefault();
          e.stopImmediatePropagation();
          reloader.openEditorAtDef(e.target);
        }
      },
      true,
    );

    window.liveReloader = reloader;
  });
}
