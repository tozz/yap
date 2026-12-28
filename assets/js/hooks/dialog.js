/**
 * Drives a native <dialog> from LiveView.
 *
 * The `data-open` attribute is owned by the server and is three-valued:
 *
 *   "true"     the server wants the dialog open
 *   "false"    the server wants it closed
 *   (absent)   the server is not managing this dialog at all — it is opened
 *              and closed purely client-side via the dialog:open / dialog:close
 *              events, and patches must leave it alone
 *
 * That third case is why the value matters rather than the attribute merely
 * being present: without it, a patch that re-rendered a client-opened dialog
 * would look indistinguishable from the server asking for it to be closed.
 */
export const DialogHook = {
  /** Abandons an exit animation in progress and returns true if there was one. */
  cancelPendingClose() {
    if (!this.pendingClose) return false;

    this.pendingClose.abort();
    this.pendingClose = null;
    this.el.inert = this.wasInert;
    this.el.classList.remove("closing");
    return true;
  },

  /**
   * Closes the dialog, waiting for any exit animation to finish first.
   * `notify` is false when the server already knows — closing because a patch
   * set data-open="false" should not echo on_close straight back at it.
   */
  close({ notify = true } = {}) {
    if (!this.el.open || this.pendingClose) return;

    // Mirror the close locally so an unrelated patch arriving before the
    // server catches up cannot reopen the dialog. Only ever written when the
    // server is already tracking this dialog.
    if (this.serverState() !== null) this.el.dataset.open = "false";
    this.el.classList.add("closing");
    // The native dialog remains open during its exit. Stop keyboard and
    // pointer activation as soon as the user dismisses it.
    this.wasInert = this.el.inert;
    this.el.inert = true;

    this.pendingClose = this.whenAnimationsFinish(() => {
      this.pendingClose = null;
      this.el.classList.remove("closing");
      // close() queues its event; consume it when it actually arrives.
      this.pendingNativeCloses++;
      this.el.close();
      this.el.inert = this.wasInert;

      const onClose = this.el.dataset.onClose;
      if (notify && onClose) this.liveSocket.execJS(this.el, onClose);
    });
  },

  destroyed() {
    // The listeners die with the element, but a pending close holds a timer
    // that would otherwise fire against a detached node up to two seconds later.
    this.cancelPendingClose();
  },

  mounted() {
    this.pendingClose = null;
    this.pendingNativeCloses = 0;

    this.handleOpen = () => this.open();
    this.handleClose = () => this.close();
    this.handleAction = (event) => {
      // An already queued click or requestSubmit() can bypass inert. Catch
      // it before a form, planner hook or LiveView receives the event.
      if (this.pendingClose) {
        event.preventDefault();
        event.stopImmediatePropagation();
        return;
      }

      if (event.type === "click" && this.el.getAttribute("closedby") === "any" && shouldLightDismissDialog(this.el, event)) {
        this.close();
      }
    };
    this.handleCancel = (e) => {
      e.preventDefault();
      this.close();
    };
    // A <form method="dialog"> submit, or anything calling close() directly,
    // bypasses this hook entirely. Reconcile so the server does not keep
    // believing the dialog is open.
    this.handleNativeClose = () => {
      if (this.pendingNativeCloses > 0) {
        this.pendingNativeCloses--;
        return;
      }

      this.cancelPendingClose();
      if (this.serverState() !== null) this.el.dataset.open = "false";

      const onClose = this.el.dataset.onClose;
      if (onClose) this.liveSocket.execJS(this.el, onClose);
    };

    this.el.addEventListener("dialog:open", this.handleOpen);
    this.el.addEventListener("dialog:close", this.handleClose);
    this.el.addEventListener("click", this.handleAction, true);
    this.el.addEventListener("submit", this.handleAction, true);
    this.el.addEventListener("cancel", this.handleCancel);
    this.el.addEventListener("close", this.handleNativeClose);

    if (this.serverState() === true) this.open();
  },

  open() {
    // el.open stays true for the whole exit animation, so without this an
    // open requested mid-close would be dropped and the close would win.
    this.cancelPendingClose();
    if (this.serverState() !== null) this.el.dataset.open = "true";
    if (this.el.open) return;
    this.el.showModal();
  },

  /** true / false as the server sees it, or null when it is not managing this dialog. */
  serverState() {
    const value = this.el.dataset.open;
    return value === undefined ? null : value === "true";
  },

  updated() {
    const wanted = this.serverState();
    if (wanted === null) return;

    if (wanted && !this.el.open) {
      this.open();
    } else if (wanted && this.pendingClose) {
      // The server re-asserted "open" while we were animating out.
      this.cancelPendingClose();
    } else if (!wanted && this.el.open) {
      this.close({ notify: false });
    }
  },

  /**
   * Calls `done` once every animation on the dialog has settled, and returns a
   * handle with `abort()` so an interrupted close can drop it.
   *
   * Animations are read off the document and filtered by effect target rather
   * than via el.getAnimations(): that call omits ::backdrop, while passing
   * {subtree: true} would sweep in descendants — including the infinite
   * spinner animation, whose `finished` promise never resolves.
   */
  whenAnimationsFinish(done) {
    const animations = document.getAnimations().filter((animation) => animation.effect?.target === this.el);

    if (animations.length === 0) {
      done();
      return null;
    }

    let settled = false;
    const finish = () => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      done();
    };

    Promise.allSettled(animations.map((animation) => animation.finished)).then(finish);

    // Safety net. An animation only advances while frames are being produced,
    // so a dialog dismissed in a backgrounded tab would otherwise sit half
    // closed until the tab is looked at again. Wait for the longest declared
    // duration plus a little slack, then close regardless.
    const longest = animations.reduce((max, animation) => {
      const endTime = animation.effect?.getComputedTiming?.().endTime ?? 0;
      return Math.max(max, Number.isFinite(endTime) ? endTime : 0);
    }, 0);

    const timer = setTimeout(finish, Math.min(longest + 100, 2000));

    return {
      abort() {
        settled = true;
        clearTimeout(timer);
      },
    };
  },
};

// A modal keeps its native open flag during the exit animation. A queued
// activation after dismissal must not commit an action in that window.
export function dialogInteractive(dialog) {
  return dialog.open && !dialog.classList.contains("closing");
}

export function shouldLightDismissDialog(dialog, event) {
  if (event.target !== dialog) return false;

  const rect = dialog.getBoundingClientRect();

  return event.clientX < rect.left || event.clientX > rect.right || event.clientY < rect.top || event.clientY > rect.bottom;
}
