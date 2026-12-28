import assert from "node:assert/strict";
import test from "node:test";

import { DialogHook, shouldLightDismissDialog } from "./dialog.js";

const dialog = {
  getBoundingClientRect: () => ({ bottom: 500, left: 100, right: 500, top: 200 }),
};

test("light-dismisss a backdrop click outside the dialog bounds", () => {
  assert.equal(
    shouldLightDismissDialog(dialog, {
      clientX: 300,
      clientY: 100,
      target: dialog,
    }),
    true,
  );
});

test("keeps clicks on the dialog surface open", () => {
  assert.equal(
    shouldLightDismissDialog(dialog, {
      clientX: 300,
      clientY: 300,
      target: dialog,
    }),
    false,
  );
});

test("ignores clicks from dialog descendants", () => {
  assert.equal(
    shouldLightDismissDialog(dialog, {
      clientX: 300,
      clientY: 100,
      target: {},
    }),
    false,
  );
});

test("light-dismisss through the hook when browser-native behavior does not fire", () => {
  const listeners = new Map();
  const element = {
    addEventListener: (name, listener) => listeners.set(name, listener),
    dataset: {},
    getAttribute: (name) => (name === "closedby" ? "any" : null),
    getBoundingClientRect: dialog.getBoundingClientRect,
  };
  let closes = 0;
  const hook = { ...DialogHook, close: () => closes++, el: element };

  hook.mounted();
  listeners.get("click")({ clientX: 300, clientY: 100, target: element, type: "click" });

  assert.equal(closes, 1);
});

function fixture(state) {
  const listeners = new Map();
  const classes = new Set();
  let notifications = 0;
  const el = {
    addEventListener: (name, listener) => listeners.set(name, listener),
    classList: { add: (name) => classes.add(name), remove: (name) => classes.delete(name) },
    close() {
      this.open = false;
      // Native close events are queued, not dispatched synchronously by close().
      queueMicrotask(() => listeners.get("close")());
    },
    dataset: { onClose: "close-command", ...(state === undefined ? {} : { open: state }) },
    getAttribute: () => null,
    inert: false,
    open: false,
    showModal() {
      this.open = true;
    },
  };
  const hook = {
    ...DialogHook,
    el,
    liveSocket: { execJS: () => notifications++ },
    whenAnimationsFinish(done) {
      done();
      return null;
    },
  };
  hook.mounted();
  return { classes, el, hook, listeners, notifications: () => notifications };
}

test("client-owned dialogs remain open across unrelated patches", () => {
  const { hook, el } = fixture();
  hook.open();
  hook.updated();
  assert.equal(el.open, true);
  assert.equal(el.dataset.open, undefined);
});

test("a server close does not echo a queued native close event", async () => {
  const { hook, el, notifications } = fixture("true");
  el.dataset.open = "false";
  hook.updated();
  await Promise.resolve();
  assert.equal(el.open, false);
  assert.equal(notifications(), 0);
});

test("user dismissal notifies once and a server dialog can reopen", async () => {
  const { hook, el, notifications, listeners } = fixture("true");
  let prevented = false;
  listeners.get("cancel")({
    preventDefault: () => {
      prevented = true;
    },
  });
  await Promise.resolve();
  assert.equal(prevented, true);
  assert.equal(el.dataset.open, "false");
  assert.equal(notifications(), 1);
  el.dataset.open = "true";
  hook.updated();
  assert.equal(el.open, true);
});

test("native form dismissal reconciles server state once", async () => {
  const { el, notifications } = fixture("true");
  el.close();
  await Promise.resolve();
  assert.equal(el.dataset.open, "false");
  assert.equal(notifications(), 1);
});

test("reopening cancels an in-progress exit animation", () => {
  const { hook, el, classes } = fixture("true");
  let aborted = false;
  hook.whenAnimationsFinish = () => ({
    abort: () => {
      aborted = true;
    },
  });
  hook.close();
  assert.equal(classes.has("closing"), true);
  assert.equal(el.inert, true);
  hook.open();
  assert.equal(aborted, true);
  assert.equal(el.dataset.open, "true");
  assert.equal(el.open, true);
  assert.equal(classes.has("closing"), false);
  assert.equal(el.inert, false);
});

test("Escape blocks queued form submissions and clicks throughout the exit animation", () => {
  const { el, hook, listeners, notifications } = fixture("true");
  let finish;
  hook.whenAnimationsFinish = (done) => {
    finish = done;
    return { abort() {} };
  };
  listeners.get("cancel")({ preventDefault() {} });
  assert.equal(el.inert, true);
  for (const type of ["click", "submit"]) {
    let stopped = false;
    const event = new Event(type, { cancelable: true });
    event.stopImmediatePropagation = () => {
      stopped = true;
    };
    listeners.get(type)(event);
    assert.ok(stopped && event.defaultPrevented);
  }
  finish();
  assert.equal(notifications(), 1);
  assert.equal(el.inert, false);
  hook.open();
  const valid = new Event("submit", { cancelable: true });
  listeners.get("submit")(valid);
  assert.equal(valid.defaultPrevented, false);
});

test("destroying a dialog cancels its pending animation callback", () => {
  const { hook } = fixture("true");
  let aborted = false;
  hook.whenAnimationsFinish = () => ({
    abort: () => {
      aborted = true;
    },
  });
  hook.close();
  hook.destroyed();
  assert.equal(aborted, true);
});
