// In a select, the closed field describes the current choice. In the open
// picker, stop at each option so an unlabelled row cannot borrow that tip.
const selector = ".tooltip[data-tooltip], [data-game-tip], option, select:has(option[data-game-tip])";
const gameTip = (target) => target?.dataset.gameTip || target?.selectedOptions?.[0]?.dataset.gameTip;
const label = (target) => gameTip(target) || target?.dataset.tooltip;
const inspectable = (target) => gameTip(target) || target?.classList.contains("definition");
const gap = 10;

// Position by the label, not by the cursor. A pinned description stays put
// even when its list scrolls. Leave the label clear for a second Alt-click.
export function tipPosition(anchor, tip, width, height, menu) {
  const clamp = (x, max) => Math.max(gap, Math.min(x, max - gap));
  const right = anchor.right + gap;
  const left = anchor.left - gap - tip.width;
  if (right + tip.width <= width - gap || left >= gap) {
    return {
      x: right + tip.width <= width - gap ? right : left,
      y: clamp(anchor.top + (anchor.height - tip.height) / 2, height - tip.height),
    };
  }
  // When neither side fits, leave all the choices visible if possible.
  const { top, bottom } = menu && Math.max(menu.top, height - menu.bottom) >= tip.height + 2 * gap ? menu : anchor;
  const maxHeight = Math.max(0, Math.max(top, height - bottom) - 2 * gap);
  const visible = Math.min(tip.height, maxHeight);
  return {
    x: clamp(anchor.left + (anchor.width - tip.width) / 2, width - tip.width),
    y: clamp(height - bottom > top ? bottom + gap : top - visible - gap, height - visible),
    ...(visible < tip.height && { maxHeight }),
  };
}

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
  let pinned = false;
  let dialog;
  let altPress;
  let pinClick;
  const observer = new MutationObserver(() => {
    if (!trigger) return;
    if (!trigger.isConnected || label(trigger) !== bubble.textContent || (dialog && !dialog.open)) return hide();
    if (gameTip(trigger) && (!bubble.isConnected || !trigger.getClientRects().length)) hide();
  });

  function hide() {
    clearTimeout(showTimer);
    clearTimeout(hideTimer);
    observer.disconnect();
    bubble.hidePopover();
    if (dialog) root.body.appendChild(bubble);
    dialog = null;
    if (pinned) bubble.removeAttribute("data-pinned");
    pinned = false;
    open = false;
    trigger = null;
  }

  function show(target, pin = false) {
    if (pinned && !pin) return;
    clearTimeout(hideTimer);
    if (target === trigger && !pin) return;
    hide();
    if (!label(target)) return;
    trigger = target;
    pinned = pin;
    if (pin) bubble.setAttribute("data-pinned", "");
    bubble.textContent = label(target);
    const variants = ["bottom", "left", "right", "definition"].filter((name) => target.classList.contains(name));
    const game = gameTip(target);
    if (game) variants.push("game");
    bubble.className = ["tooltip-bubble", ...variants].join(" ");
    if (game) {
      // Body children are inert while a native dialog is open.
      dialog = target.closest("dialog");
      dialog?.appendChild(bubble);
    }
    observer.observe(root.body, {
      attributeFilter: ["data-tooltip", "data-game-tip", "open", "hidden", "inert", "selected"],
      attributes: true,
      childList: true,
      subtree: true,
    });
    const reveal = () => {
      if (!target.isConnected || label(target) !== bubble.textContent) return hide();
      const { innerWidth, innerHeight } = root.defaultView;
      const anchor = game && target.getBoundingClientRect();
      if (anchor) {
        // Keep the rest of a picker usable in a narrow window. Fall
        // back to placing the tip above or below a full-width control.
        const room = Math.max(anchor.left, innerWidth - anchor.right) - 2 * gap;
        bubble.style.setProperty("--tip-space", `${room >= 264 ? room : innerWidth}px`);
        bubble.style.setProperty("--tip-height", `${innerHeight}px`);
      }
      bubble.showPopover({ source: target });
      open = true;
      if (anchor) {
        const options = target.tagName === "OPTION" && target.closest("select")?.options;
        const menu = options?.length && {
          bottom: options[options.length - 1].getBoundingClientRect().bottom,
          top: options[0].getBoundingClientRect().top,
        };
        const { x, y, maxHeight } = tipPosition(anchor, bubble.getBoundingClientRect(), innerWidth, innerHeight, menu);
        if (maxHeight != null) bubble.style.setProperty("--tip-height", `${maxHeight}px`);
        bubble.style.setProperty("--tip-x", `${x}px`);
        bubble.style.setProperty("--tip-y", `${y}px`);
      }
    };
    if (pin) reveal();
    else showTimer = setTimeout(reveal, game ? 140 : target.classList.contains("instant") ? 0 : 400);
  }

  function leave(event) {
    if (!trigger || pinned) return;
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
  root.addEventListener("change", (event) => {
    if (event.target.contains?.(trigger)) hide();
  });
  root.addEventListener(
    "keydown",
    (event) => {
      if (event.key !== "Escape") return;
      // Hovering a skill should not intercept Escape from a dialog or
      // search list. Pins and inline definitions dismiss independently.
      if (open && (pinned || trigger.classList.contains("definition"))) {
        event.preventDefault();
        event.stopPropagation();
      }
      hide();
    },
    true,
  );
  // Keep search results open on press. Native base-select pickers commit
  // the hovered option on release, before the click reaches our handler.
  // Keep the modifier through release, scoped to this press and its trigger.
  function cancelPress() {
    altPress = null;
    pinClick = null;
  }
  root.addEventListener("pointercancel", cancelPress, true);
  root.defaultView.addEventListener("blur", cancelPress);
  root.addEventListener(
    "mousedown",
    (event) => {
      altPress = null;
      if (event.detail !== 2) pinClick = null;
      if (!event.altKey || event.button > 0) return;
      const target = event.target.closest?.(selector);
      if (inspectable(target)) {
        altPress = target;
        event.preventDefault();
      }
    },
    true,
  );
  root.addEventListener(
    "mouseup",
    (event) => {
      const target = event.target.closest?.(selector);
      if (target !== altPress) altPress = null;
      if (altPress || (event.altKey && inspectable(target))) event.preventDefault();
    },
    true,
  );
  root.addEventListener(
    "click",
    (event) => {
      const target = event.target.closest?.(selector);
      const pin = event.altKey || (altPress && altPress === target && event.detail !== 0);
      altPress = null;
      if (bubble.contains(event.target) && !event.altKey) return;
      if (pin && inspectable(target)) {
        pinClick = target;
        event.preventDefault();
        event.stopImmediatePropagation();
        if (pinned && trigger === target) hide();
        else show(target, true);
      } else hide();
    },
    true,
  );
  root.addEventListener(
    "dblclick",
    (event) => {
      // Suppressing a click does not suppress the native double-click.
      // Neither half of a gem-picker shortcut may be a pin gesture.
      const target = event.target.closest?.(selector);
      if ((event.altKey || pinClick === target) && inspectable(target)) {
        event.preventDefault();
        event.stopImmediatePropagation();
      }
      cancelPress();
    },
    true,
  );
  root.addEventListener(
    "scroll",
    (event) => {
      if (pinned || event.target === bubble) return;
      // Focusing an offscreen control scrolls it into view before the delay ends.
      if (!open && trigger?.matches(":focus-visible")) return;
      hide();
    },
    true,
  );
  root.defaultView.addEventListener("blur", hide);
  root.defaultView.addEventListener("resize", hide);
  root.defaultView.addEventListener("phx:page-loading-start", hide);
  root.defaultView.addEventListener("phx:page-loading-start", cancelPress);
}
