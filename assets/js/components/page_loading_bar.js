/*
 * Driven by LiveView's phx:page-loading-start and phx:page-loading-stop events.
 *
 * Opens a manual popover after a short delay. The bar's motion is a
 * CSS animation, so there is no per-frame work here and nothing to cancel.
 *
 * State is module-level rather than per-closure: there is only ever one bar
 * element, so two callers of pageLoadingBar() must share its timer too.
 */
let element;
let showTimer = null;

/*
 * LiveView emits a start/stop pair per operation, and operations overlap —
 * a live navigation can be in flight while a form submit starts. Counting them
 * means a burst neither keeps re-arming the delay (so the bar never appears)
 * nor lets the first stop hide a bar that other work still needs.
 */
let pending = 0;

/*
 * Long enough that a fast navigation never flashes the bar, short enough that
 * a slow one still feels acknowledged.
 */
const DEFAULT_DELAY = 250;

const ensureElement = () => {
  if (element) return element;

  element = document.createElement("div");
  element.id = "page-loading-bar";
  element.setAttribute("popover", "manual");
  // A progressbar with no aria-valuenow is indeterminate, which is exactly
  // what this is. It is display: none until active, so it stays out of the
  // accessibility tree the rest of the time.
  element.setAttribute("role", "progressbar");
  element.setAttribute("aria-label", "Processing request");
  document.body.appendChild(element);

  return element;
};

const cancelShowTimer = () => {
  if (showTimer === null) return;

  clearTimeout(showTimer);
  showTimer = null;
};

export const pageLoadingBar = () => {
  ensureElement();

  return {
    hide: () => {
      pending = Math.max(0, pending - 1);
      if (pending > 0) return;

      cancelShowTimer();
      element.hidePopover();
    },
    /**
     * Shows the progress bar after `delay` ms, unless it is already running.
     * @param {number} [delay] - Delay before the bar becomes visible (ms)
     */
    show: (delay = DEFAULT_DELAY) => {
      pending += 1;
      // Already showing or already scheduled
      if (pending > 1) return;

      showTimer = setTimeout(() => {
        showTimer = null;
        element.showPopover();
      }, delay);
    },
  };
};

export function bindPageLoadingEvents(target, bar) {
  // Initial socket joins aren't navigation. Error events have no matching stop.
  const isRequest = (event) => ["patch", "redirect", "element"].includes(event.detail?.kind);
  target.addEventListener("phx:page-loading-start", (event) => {
    if (isRequest(event)) bar.show(200);
  });
  target.addEventListener("phx:page-loading-stop", (event) => {
    if (isRequest(event)) bar.hide();
  });
}
