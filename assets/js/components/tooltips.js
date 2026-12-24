const selector = ".tooltip[data-tooltip]";

// One top-layer bubble serves existing and LiveView-patched controls. Labels
// remain on the controls: this is the decorative copy of their accessible text.
export function bindTooltips(root = document) {
  const bubble = root.createElement("div");
  bubble.className = "tooltip-bubble";
  bubble.setAttribute("popover", "manual");
  bubble.setAttribute("aria-hidden", "true");
  root.body.appendChild(bubble);

  let trigger;
  let showTimer;
  let hideTimer;
  let open = false;
  const observer = new MutationObserver(() => {
    if (trigger && (!trigger.isConnected || trigger.dataset.tooltip !== bubble.textContent)) hide();
  });

  function hide() {
    clearTimeout(showTimer);
    clearTimeout(hideTimer);
    observer.disconnect();
    bubble.hidePopover();
    open = false;
    trigger = null;
  }

  function show(target) {
    clearTimeout(hideTimer);
    if (target === trigger) return;
    hide();
    if (!target?.dataset.tooltip) return;
    trigger = target;
    bubble.textContent = target.dataset.tooltip;
    const variants = ["bottom", "left", "right", "definition"].filter((name) => target.classList.contains(name));
    bubble.className = ["tooltip-bubble", ...variants].join(" ");
    observer.observe(root.body, { attributeFilter: ["data-tooltip"], attributes: true, childList: true, subtree: true });
    showTimer = setTimeout(
      () => {
        if (target.isConnected) {
          bubble.showPopover({ source: target });
          open = true;
        } else hide();
      },
      target.classList.contains("instant") ? 0 : 400,
    );
  }

  function leave(event) {
    if (!trigger) return;
    if (trigger.contains(event.relatedTarget) || bubble.contains(event.relatedTarget)) return;
    if (trigger.matches(":focus-visible")) return;
    // Allow crossing the small gap to read the bubble under magnification.
    clearTimeout(hideTimer);
    hideTimer = setTimeout(hide, 100);
  }

  root.addEventListener("pointerover", (event) => {
    if (event.pointerType === "touch") return;
    if (bubble.contains(event.target)) clearTimeout(hideTimer);
    else {
      const target = event.target.closest?.(selector);
      if (target) show(target);
    }
  });
  root.addEventListener("pointerout", leave);
  root.addEventListener("focusin", (event) => show(event.target.closest?.(selector)));
  root.addEventListener("focusout", leave);
  root.addEventListener("keydown", (event) => {
    if (event.key !== "Escape") return;
    if (open && trigger.classList.contains("definition")) event.preventDefault();
    hide();
  });
  root.addEventListener("click", hide);
  root.addEventListener(
    "scroll",
    (event) => {
      if (event.target === bubble) return;
      // Focusing an offscreen control scrolls it into view before the delay ends.
      if (!open && trigger?.matches(":focus-visible")) return;
      hide();
    },
    true,
  );
  root.defaultView.addEventListener("blur", hide);
  root.defaultView.addEventListener("phx:page-loading-start", hide);
}
