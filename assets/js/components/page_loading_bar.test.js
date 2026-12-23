import assert from "node:assert/strict";
import test from "node:test";
import { bindPageLoadingEvents, pageLoadingBar } from "./page_loading_bar.js";

test("initial joins and connection errors do not start or stop request progress", () => {
  const target = new EventTarget();
  const calls = [];
  bindPageLoadingEvents(target, { hide: () => calls.push("hide"), show: () => calls.push("show") });
  const emit = (phase, kind) => target.dispatchEvent(new CustomEvent(`phx:page-loading-${phase}`, { detail: { kind } }));
  emit("start", "initial");
  emit("start", "error");
  emit("start", "element");
  emit("stop", "initial");
  assert.deepEqual(calls, ["show"]);
  emit("stop", "element");
  for (const kind of ["patch", "redirect"]) {
    emit("start", kind);
    emit("stop", kind);
  }
  assert.deepEqual(calls, ["show", "hide", "show", "hide", "show", "hide"]);
});

test("overlapping requests share the delay and only the last stop hides the bar", (t) => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  let visible = false;
  const element = {
    hidePopover: () => {
      visible = false;
    },
    setAttribute() {},
    showPopover: () => {
      visible = true;
    },
  };
  const original = globalThis.document;
  globalThis.document = { body: { appendChild() {} }, createElement: () => element };
  t.after(() => {
    globalThis.document = original;
  });
  const bar = pageLoadingBar();
  bar.show(200);
  bar.hide();
  t.mock.timers.tick(200);
  assert.equal(visible, false);
  bar.show(200);
  t.mock.timers.tick(100);
  bar.show(200);
  t.mock.timers.tick(100);
  assert.equal(visible, true);
  bar.hide();
  assert.equal(visible, true);
  bar.hide();
  assert.equal(visible, false);
});
