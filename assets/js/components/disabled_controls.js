const blockedControlSelector = ':where([aria-disabled="true"], .btn:is(.loading, .phx-click-loading, .phx-submit-loading))';

export const preventBlockedControlActivation = (event) => {
  if (!event.target?.closest?.(blockedControlSelector)) return;

  event.preventDefault();
  event.stopImmediatePropagation();
};

/**
 * ARIA communicates that a control is disabled but does not implement the
 * behavior. Likewise, LiveView's loading classes are visual state only unless
 * the element also uses phx-disable-with. Capture clicks so keyboard-generated
 * activation cannot slip through either contract.
 */
export const guardDisabledControls = (root = window) => {
  root.addEventListener("click", preventBlockedControlActivation, true);
};
