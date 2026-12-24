import assert from "node:assert/strict";
import test from "node:test";
import { bindTooltips } from "./tooltips.js";

test("tooltips survive focus scrolling and bubble hover, but dismiss on Escape, patches and navigation", (t) => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  let changed;
  const previousObserver = globalThis.MutationObserver;
  globalThis.MutationObserver = class {
    constructor(callback) {
      changed = callback;
    }
    observe() {}
    disconnect() {}
  };
  t.after(() => {
    globalThis.MutationObserver = previousObserver;
  });
  let visible = false;
  let source;
  const bubble = {
    contains: (target) => target === bubble,
    hidePopover() {
      visible = false;
    },
    setAttribute() {},
    showPopover(options) {
      visible = true;
      source = options.source;
    },
  };
  const root = new EventTarget();
  root.body = { appendChild() {} };
  root.defaultView = new EventTarget();
  root.createElement = () => bubble;
  bindTooltips(root);
  const emit = (type, properties = {}, target = root) => {
    const event = new Event(type, { cancelable: true });
    for (const [key, value] of Object.entries(properties)) Object.defineProperty(event, key, { value });
    return target.dispatchEvent(event);
  };
  let focused = true;
  const control = {
    classList: { contains: () => false },
    closest() {
      return this;
    },
    contains: (target) => target === control,
    dataset: { tooltip: "Remove booking" },
    isConnected: true,
    matches: () => focused,
  };
  emit("focusin", { target: control });
  emit("scroll");
  t.mock.timers.tick(400);
  assert.equal(visible, true);
  assert.equal(source, control);
  assert.equal(emit("keydown", { key: "Escape" }), true);
  assert.equal(visible, false);
  t.mock.timers.tick(400);
  assert.equal(visible, false);

  focused = false;
  emit("pointerover", { target: control });
  t.mock.timers.tick(400);
  emit("pointerout", { relatedTarget: null });
  t.mock.timers.tick(50);
  emit("pointerover", { target: bubble });
  t.mock.timers.tick(100);
  assert.equal(visible, true);
  emit("pointerout", { relatedTarget: null });
  t.mock.timers.tick(100);
  assert.equal(visible, false);

  emit("pointerover", { target: control });
  control.isConnected = false;
  changed();
  t.mock.timers.tick(400);
  assert.equal(visible, false);
  control.isConnected = true;
  emit("pointerover", { target: control });
  t.mock.timers.tick(400);
  control.dataset.tooltip = "Updated label";
  changed();
  assert.equal(visible, false);
  emit("pointerover", { target: control });
  emit("phx:page-loading-start", {}, root.defaultView);
  t.mock.timers.tick(400);
  assert.equal(visible, false);

  // Escape should first dismiss a definition, then reach the node panel.
  control.classList.contains = (name) => name === "definition";
  control.dataset.tooltip = "Stealth\nEnemies lose track of you.";
  emit("pointerover", { target: control });
  t.mock.timers.tick(400);
  assert.equal(bubble.className, "tooltip-bubble definition");
  emit("scroll", { target: bubble });
  assert.equal(visible, true);
  assert.equal(emit("keydown", { key: "Escape" }), false);
  assert.equal(visible, false);
  assert.equal(emit("keydown", { key: "Escape" }), true);
});
