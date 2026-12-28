import assert from "node:assert/strict";
import test from "node:test";
import { bindTooltips, tipPosition } from "./tooltips.js";

test("Alt-click pins one description without activating the underlying control, including in dialogs", (t) => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  let mutation;
  const previous = globalThis.MutationObserver;
  globalThis.MutationObserver = class {
    constructor(callback) {
      mutation = callback;
    }
    observe() {}
    disconnect() {}
  };
  t.after(() => {
    globalThis.MutationObserver = previous;
  });

  const root = new EventTarget();
  const bubble = {
    contains: (element) => element === bubble,
    getBoundingClientRect: () => ({ height: 130, width: 250 }),
    hidePopover() {
      this.open = false;
    },
    isConnected: true,
    removeAttribute: (key) => delete bubble[key],
    setAttribute: (key, value) => (bubble[key] = value),
    showPopover() {
      this.open = true;
    },
    style: { setProperty: (key, value) => (bubble.style[key] = value) },
  };
  root.defaultView = Object.assign(new EventTarget(), { innerHeight: 620, innerWidth: 768 });
  root.createElement = () => bubble;
  root.body = {
    appendChild(element) {
      element.parent = this;
    },
  };
  const dialog = { ...root.body, open: true };
  const skill = {
    classList: { contains: () => false },
    closest(selector) {
      return selector === "dialog" ? dialog : this;
    },
    contains(element) {
      return element === this;
    },
    dataset: { gameTip: "Twister\nDescription" },
    getBoundingClientRect: () => ({ bottom: 65, height: 30, left: 600, right: 750, top: 35, width: 150 }),
    getClientRects() {
      return [this.getBoundingClientRect()];
    },
    isConnected: true,
    matches: () => false,
  };
  const support = { ...skill, dataset: { gameTip: "Support gem" } };
  function fire(type, target, props = {}) {
    const event = new Event(type, { cancelable: true });
    Object.defineProperty(event, "target", { value: target });
    return root.dispatchEvent(Object.assign(event, props));
  }
  bindTooltips(root);
  const pick = t.mock.fn();
  root.addEventListener("click", pick);
  const alt = { altKey: true };
  fire("pointerover", skill);
  t.mock.timers.tick(150);
  assert.equal(bubble.open, true);
  assert.equal(bubble.parent, dialog);
  assert.equal(bubble.style["--tip-x"], "340px");
  assert.equal(bubble.style["--tip-y"], "10px");
  assert.equal(bubble.style["--tip-space"], "580px");
  // A refund dialog can open with a row under the pointer. A transient
  // hover must let the first Escape cancel the dialog. A pin owns Escape.
  assert.equal(fire("keydown", root, { key: "Escape" }), true);
  assert.equal(bubble.open, false);
  assert.equal(fire("mousedown", skill, alt), false);
  assert.equal(fire("click", skill, alt), false);
  assert.equal(fire("dblclick", skill, alt), false);
  assert.equal(bubble["data-pinned"], "");
  fire("pointerout", skill, { relatedTarget: null });
  fire("scroll", root);
  fire("focusin", support);
  fire("pointerover", support);
  t.mock.timers.tick(500);
  assert.equal(bubble.open, true);
  assert.equal(bubble.textContent, skill.dataset.gameTip);
  fire("click", support, alt);
  assert.equal(bubble.textContent, support.dataset.gameTip);
  fire("click", support, alt);
  assert.equal(bubble.open, false);
  assert.equal(bubble["data-pinned"], undefined);
  assert.equal(bubble.parent, root.body);
  assert.equal(pick.mock.callCount(), 0);
  fire("click", skill, alt);
  assert.equal(fire("keydown", root, { key: "Escape" }), false);
  assert.equal(bubble.open, false);
  fire("click", skill, alt);
  skill.dataset.gameTip = "Different skill";
  mutation();
  assert.equal(bubble.open, false);
  fire("click", skill, alt);
  dialog.open = false;
  mutation();
  assert.equal(bubble.open, false);
  assert.equal(bubble.parent, root.body);
  dialog.open = true;
  const field = { ...skill, dataset: {}, selectedOptions: [support] };
  assert.equal(fire("mouseup", support, alt), false);
  assert.equal(fire("mouseup", support), true);
  assert.equal(fire("click", field, alt), false);
  assert.equal(bubble.textContent, support.dataset.gameTip);
  field.selectedOptions = [skill];
  fire("change", field);
  assert.equal(bubble.open, false);
  fire("pointerover", field);
  t.mock.timers.tick(150);
  assert.equal(bubble.textContent, skill.dataset.gameTip);
  fire("pointerover", { ...skill, dataset: {} });
  assert.equal(bubble.open, false);
  fire("click", skill, alt);
  assert.equal(fire("click", support), true);
  assert.equal(pick.mock.callCount(), 1);
  assert.equal(bubble.open, false);

  // The key may be released a fraction before the mouse button.
  assert.equal(fire("mousedown", skill, alt), false);
  assert.equal(fire("mouseup", skill), false);
  assert.equal(fire("click", skill), false);
  assert.equal(bubble.textContent, skill.dataset.gameTip);
  assert.equal(bubble["data-pinned"], "");
  assert.equal(pick.mock.callCount(), 1);
  assert.equal(fire("mousedown", skill, { altKey: true, detail: 2 }), false);
  assert.equal(fire("mouseup", skill, { detail: 2 }), false);
  assert.equal(fire("click", skill, { detail: 2 }), false);
  assert.equal(fire("dblclick", skill, { detail: 2 }), false);
  assert.equal(bubble.open, false);
  assert.equal(fire("dblclick", skill, { detail: 2 }), true);
  assert.equal(fire("click", skill, { altKey: true, detail: 1 }), false);
  assert.equal(fire("mousedown", skill, { detail: 2 }), true);
  assert.equal(fire("click", skill, { detail: 2 }), true);
  assert.equal(fire("dblclick", skill, { detail: 2 }), false);
  assert.equal(pick.mock.callCount(), 2);
  assert.equal(fire("mousedown", support, alt), false);
  fire("pointercancel", support);
  assert.equal(fire("click", support), true);
  assert.equal(pick.mock.callCount(), 3);
  assert.equal(fire("mousedown", skill, alt), false);
  assert.equal(fire("mousedown", skill), true);
  assert.equal(fire("click", skill), true);
  assert.equal(pick.mock.callCount(), 4);
});

test("descriptions clear narrow rows, using space above or below wide controls", () => {
  const tip = { height: 220, width: 352 };
  const row = { bottom: 520, height: 40, left: 19, right: 749, top: 480, width: 730 };
  assert.deepEqual(tipPosition(row, tip, 768, 600), { x: 208, y: 250 });
  assert.deepEqual(tipPosition(row, tip, 768, 600, { bottom: 560, top: 320 }), { x: 208, y: 90 });
  assert.deepEqual(tipPosition(row, tip, 768, 600, { bottom: 560, top: 40 }), { x: 208, y: 250 });
  assert.deepEqual(tipPosition({ ...row, bottom: 40, top: 0 }, tip, 768, 600), { x: 208, y: 50 });
  assert.deepEqual(tipPosition({ ...row, right: 110, width: 91 }, tip, 768, 600), { x: 120, y: 370 });
  const middle = { ...row, bottom: 230, top: 190 };
  assert.deepEqual(tipPosition(middle, tip, 768, 420), { maxHeight: 170, x: 208, y: 10 });
  assert.deepEqual(tipPosition(middle, tip, 768, 430), { maxHeight: 180, x: 208, y: 240 });
});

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
