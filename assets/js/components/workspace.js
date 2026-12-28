// Keep in sync with .app-width-notice in app.css.
const cutoff = "(width < 768px)";

// A tree request can finish after the window shrinks. Its initial camera
// needs nonzero dimensions, even if a hook is remounted during reconnect.
export function waitForWorkspace(signal, narrow = matchMedia(cutoff)) {
  if (!narrow.matches || signal.aborted) return;
  return new Promise((resolve) => {
    const done = () => {
      signal.removeEventListener("abort", done);
      resolve();
    };
    narrow.addEventListener("change", done, { once: true, signal });
    signal.addEventListener("abort", done, { once: true });
  });
}

export function connectWorkspace(root, socket) {
  const narrow = root.matchMedia(cutoff);
  // Keep the notice above any open picker without closing it or losing edits.
  const sync = () => {
    const notice = root.document.getElementById("app-width-notice");
    if (!notice) return;
    if (narrow.matches) notice.showModal();
    else if (notice.open) notice.close();
  };
  sync();
  narrow.addEventListener("change", sync);

  // Once connected, keep drafts and pending saves across resizes.
  if (narrow.matches) narrow.addEventListener("change", () => socket.connect(), { once: true });
  else socket.connect();

  // The editor has document-level shortcuts even when its DOM is hidden.
  root.addEventListener(
    "keydown",
    (event) => {
      if (narrow.matches) event.stopPropagation();
    },
    true,
  );
}
