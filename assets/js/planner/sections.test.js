import assert from "node:assert/strict";
import test from "node:test";
import { bindSections } from "./sections.js";

test("Explore opens the acknowledged milestone and set, and blocks navigation during a save", (t) => {
  const elements = new Map();
  const controller = new AbortController();
  const navigations = [];
  const step = { title: "Act 2" };
  const editor = {
    account: true,
    history: { current: { milestones: [step] } },
    notes: { flush() {} },
    queue: { sequence: 17 },
    saveState: "saving",
    set: "2",
    signal: controller.signal,
    timeline: { preview: step },
  };
  globalThis.window = { location: { assign: (url) => navigations.push(url.href), origin: "https://yap.test" } };
  globalThis.document = {
    getElementById(id) {
      if (!elements.has(id))
        elements.set(id, {
          addEventListener(_, fn) {
            this.click = fn;
          },
          dataset: { path: "/builds/123/explore" },
          removeAttribute() {},
          setAttribute() {},
          textContent: id,
        });
      return elements.get(id);
    },
  };
  globalThis.ResizeObserver = class {
    observe() {}
    disconnect() {}
  };
  t.after(() => {
    delete globalThis.window;
    delete globalThis.document;
    delete globalThis.ResizeObserver;
  });
  const sections = bindSections(editor);
  const desktop = elements.get("view-explore");
  const compact = elements.get("view-explore-mobile");
  assert.ok(desktop.disabled && compact.disabled);
  editor.saveState = "saved";
  sections.saved();
  assert.ok(!desktop.disabled && !compact.disabled);
  desktop.click();
  editor.timeline.preview = undefined;
  editor.set = null;
  compact.click();
  editor.notes.flush = () => {
    editor.saveState = "saving";
  };
  compact.click();
  assert.ok(desktop.disabled && compact.disabled);
  assert.deepEqual(navigations, [
    "https://yap.test/builds/123/explore?sequence=17&set=2&milestone=0",
    "https://yap.test/builds/123/explore?sequence=17",
  ]);
  editor.account = false;
  sections.saved();
  assert.ok(desktop.hidden && compact.hidden);
  controller.abort();
  assert.ok(desktop.disabled && compact.disabled);
});
