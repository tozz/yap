import assert from "node:assert/strict";
import { test } from "node:test";
import { passiveTip } from "../planner/passive_tip.js";
import { Renderer } from "../planner/renderer.js";
import { annotations, preview, RouteMap } from "./route_map.js";

const projection = () => ({
  added: ["c"],
  excluded: ["d"],
  focus: null,
  plan: { allocated: { a: true, c: "dex" }, ascendancy: "Shadow1" },
  previous: ["start", "a", "b"],
  removed: ["b"],
  required: ["a"],
  route: "fresh",
  selected: null,
  set: "1",
});

function renderer() {
  const keys = ["start", "a", "b", "c", "d"];
  const frames = [];
  const focus = [];
  return {
    active: new Set(["start", "a", "c"]),
    camera: {
      frame(nodes) {
        frames.push(nodes.map((n) => n.key));
      },
      width: 420,
    },
    draw() {},
    focus,
    frames,
    goTo(key) {
      focus.push(key);
    },
    tree: { nodes: new Map(keys.map((key) => [key, { key }])) },
    update(plan, set) {
      this.plan = plan;
      this.set = set;
    },
  };
}

test("leaving a route cancels its pending map loads without showing an error on the next preview", async (t) => {
  const requests = [];
  t.mock.method(globalThis, "fetch", (url, { signal }) => {
    return new Promise((resolve) => requests.push({ fail: () => resolve({ ok: false }), signal, url }));
  });
  const status = { textContent: "Loading" };
  const revision = "a".repeat(40);
  const el = { dataset: { class: "Shadow", revision }, querySelector: (selector) => (selector === ".loading" ? status : null) };

  const hook = { el };
  const loading = RouteMap.mounted.call(hook);
  const prior = requests.splice(0);
  RouteMap.destroyed.call(hook);
  const replacement = RouteMap.mounted.call(hook);
  assert.ok(prior.some(({ url }) => url === `/trees/${revision}/passives.json`));
  assert.ok(prior.every(({ signal }) => signal.aborted));
  assert.ok(requests.some(({ url, signal }) => url === `/trees/${revision}/passives.json` && !signal.aborted));

  // The old failures arrive after the hook already has a new controller.
  for (const request of prior) request.fail();
  await loading;
  assert.equal(status.textContent, "Loading");

  for (const request of requests) request.fail();
  await replacement;
  assert.match(status.textContent, /Map unavailable/);
  RouteMap.destroyed.call(hook);
});

test("inspection targets the exact character and weapon set on screen", () => {
  const map = renderer();
  const events = [];
  const hook = { el: {}, map, pushEventTo: (_, event, payload) => events.push([event, payload]) };
  preview(map, { ...projection(), direction: "A", set: "2" });
  RouteMap.selectNode.call(hook, { key: "a" });
  preview(map, { ...projection(), direction: "B", selected: "a" });
  RouteMap.selectNode.call(hook, { key: "a" }, { pin: true });
  preview(map, projection());
  RouteMap.selectNode.call(hook, { key: "b" });
  assert.deepEqual(events, [
    ["inspect", { id: "A", key: "a", set: "2" }],
    ["uninspect", { id: "B", set: "1" }],
    ["inspect", { key: "b" }],
  ]);
});

test("live improvements leave the camera alone until the player changes directions", () => {
  const map = renderer();
  map.update = (plan) => {
    map.active = new Set(["start", ...Object.keys(plan.allocated)]);
  };
  const first = { ...projection(), direction: "wolf" };
  preview(map, first, {});
  const improved = { ...first, plan: { ...first.plan, allocated: { a: true, b: true } } };
  preview(map, improved, {});
  assert.equal(map.frames.length, 1);
  assert.ok(map.active.has("b"));
  preview(map, { ...improved, direction: "pounce" }, {});
  assert.equal(map.frames.length, 2);
});

test("a server projection distinguishes the previous path from new allocations and leaves the plan untouched", () => {
  const data = projection();
  const marks = annotations(data);
  assert.deepEqual(marks.previous, new Set(["start", "a", "b"]));
  assert.deepEqual(marks.added, new Set(["c"]));
  assert.deepEqual(marks.removed, new Set(["b"]));
  assert.deepEqual(marks.excluded, new Set(["d"]));
  assert.deepEqual(marks.required, new Set(["a"]));
  assert.deepEqual(data, projection());
});

test("the old physical path includes a changed parent and its old start, never isolated or newly unlocked nodes", () => {
  const data = {
    ...projection(),
    added: ["parent", "new"],
    previous: ["class", "parent", "old", "old-start"],
    removed: ["old"],
  };
  assert.deepEqual(annotations(data).previous, new Set(data.previous));
  assert.equal(annotations({ ...data, added: [], previous: [], removed: [], route: null }).previous.size, 0);
});

test("an annotated Warband variant is visible and selectable at a placeholder until a different variant is allocated", (t) => {
  const old = globalThis.getComputedStyle;
  globalThis.getComputedStyle = () => ({ getPropertyValue: (key) => key });
  t.after(() => {
    globalThis.getComputedStyle = old;
  });
  const base = { key: "36093", placeholder: true };
  const required = { key: "2349", requires: [{ choice: "a", key: "choice" }] };
  const allocated = { key: "40578", requires: [{ choice: "b", key: "choice" }] };
  base.variants = [base, required, allocated];
  const strokes = [];
  const model = {
    active: new Set(),
    camera: { height: 500, position: () => ({ x: 250, y: 250 }), scale: 0.03, width: 500, x: 0, y: 0 },
    canvas: {},
    ctx: {
      arc() {},
      beginPath() {},
      clearRect() {},
      fill() {},
      lineTo() {},
      moveTo() {},
      setLineDash() {},
      stroke() {
        strokes.push(this.strokeStyle);
      },
    },
    layer: { edges: [], sockets: [base] },
    nodes: {},
  };
  for (const [kind, color] of [
    ["required", "--color-path-preview"],
    ["removed", "--color-route-removed"],
    ["excluded", "--color-route-removed"],
  ]) {
    model.comparison = annotations({ ...projection(), [kind]: [required.key] });
    strokes.length = 0;
    Renderer.prototype.paint.call(model);
    assert.equal(model.visible[0].node.key, required.key);
    assert.ok(strokes.includes(color));
  }
  model.nodes = { choice: "b", [allocated.key]: true };
  model.active.add(allocated.key);
  Renderer.prototype.paint.call(model);
  assert.equal(model.visible[0].node.key, allocated.key);
});

test("fit includes refunds and constraints, inspection can zoom to a pin and ordinary patches preserve the camera", () => {
  const map = renderer();
  const data = projection();
  preview(map, data);
  assert.deepEqual(map.frames, [["start", "a", "c", "d", "b"]]);
  preview(map, { ...data, focus: "b", selected: "b" });
  assert.deepEqual(map.focus, ["b"]);
  preview(map, data);
  assert.equal(map.frames.length, 1);
  preview(map, { ...data, set: "2" });
  assert.equal(map.frames.length, 2);
  assert.equal(map.set, "2");
  assert.deepEqual(map.plan, data.plan);
});

test("map hints use the refunded choice until the view moves or a replacement takes precedence", () => {
  const map = renderer();
  const output = { getBoundingClientRect: () => ({ height: 75, width: 180 }), style: {} };
  const el = { dataset: {}, querySelector: () => output };
  const data = { ...projection(), removed_choices: { b: "int" } };
  const update = (patch = {}) => {
    el.dataset.preview = JSON.stringify({ ...data, ...patch });
    RouteMap.updated.call({ el, map });
  };
  Object.assign(map.camera, { height: 450, position: () => ({ x: 120, y: 120 }) });
  map.tree.nodes.set("b", {
    key: "b",
    name: "Attribute",
    stats: ["+5 to any Attribute"],
    travel: new Map([
      ["int", { text: "+5 to Intelligence" }],
      ["str", { text: "+5 to Strength" }],
    ]),
  });
  map.nodes = {};
  map.events = {
    hover: (node) => {
      map.hover = node?.key;
      output.hidden = !node;
    },
  };
  preview(map, data);
  map.hover = "b";
  update();
  assert.match(output.textContent, /Intelligence/);
  map.nodes.b = "str";
  update();
  assert.match(output.textContent, /Strength/);
  update({ plan: { ...data.plan, ascendancy: "Shadow2" } });
  assert.equal(output.hidden, true);
  assert.equal(map.hover, undefined);
  map.hover = "b";
  update({ focus: "a" });
  assert.equal(map.hover, undefined);
});

test("a tall hover hint stays inside a narrow map even when neither side has room", () => {
  const map = renderer();
  const output = { getBoundingClientRect: () => ({ height: 320, width: 336 }), style: {} };
  const data = projection();
  const el = { dataset: { preview: JSON.stringify(data) }, querySelector: () => output };
  Object.assign(map.camera, { height: 416, position: () => ({ x: 300, y: 192 }), width: 600 });
  map.nodes = {};
  preview(map, data);
  map.hover = "b";
  RouteMap.updated.call({ el, map });
  const top = Number.parseFloat(output.style.top);
  assert.ok(top >= 10 && top + 320 <= map.camera.height - 10);
});

test("the ignored toolbar follows the current branch and can focus it without changing the route", () => {
  const map = renderer();
  const actions = [];
  map.camera.centerAscendancy = () => actions.push("center");
  map.events = { select: (node) => actions.push(node) };
  const hook = { ascendancyButton: { hidden: true }, el: { dataset: {} }, map };
  const data = { ...projection(), route: null };
  const update = (ascendancy) => {
    hook.el.dataset.preview = JSON.stringify({ ...data, plan: { ...data.plan, ascendancy } });
    RouteMap.updated.call(hook);
  };
  preview(map, data, hook.ascendancyButton);
  assert.equal(hook.ascendancyButton.hidden, false);
  map.selected = "c";
  RouteMap.moveCamera.call(hook, "ascendancy");
  assert.deepEqual(actions, [null, "center"]);
  assert.deepEqual(map.plan, data.plan);
  update(null);
  assert.equal(hook.ascendancyButton.hidden, true);
  RouteMap.moveCamera.call(hook, "ascendancy");
  assert.deepEqual(actions, [null, "center"]);
  update("Shadow2");
  assert.equal(hook.ascendancyButton.hidden, false);
  RouteMap.moveCamera.call(hook, "ascendancy");
  assert.deepEqual(actions, [null, "center", "center"]);
  const frames = map.frames.length;
  RouteMap.moveCamera.call(hook, "fit");
  assert.equal(map.frames.length, frames + 1);
});

test("switching snapshots refits a reused map even with the same goals and Ascendancy", () => {
  const map = renderer();
  map.update = (plan) => {
    map.active = new Set(["start", ...Object.keys(plan.allocated)]);
  };
  const data = { ...projection(), added: [], excluded: [], removed: [], required: [], route: null };
  preview(map, data);
  const next = { ...data, plan: { ...data.plan, allocated: { a: true, b: true } } };
  preview(map, next);
  preview(map, { ...next, selected: "b" });
  assert.deepEqual(map.frames, [
    ["start", "a", "c"],
    ["start", "a", "b"],
  ]);
});

test("offscreen map scrolls back for a newly selected route or passive only", () => {
  const previous = globalThis.getComputedStyle;
  globalThis.getComputedStyle = () => ({ scrollMarginTop: "72px" });
  try {
    let calls = 0;
    let top = -240;
    const map = renderer();
    const parentElement = {
      getBoundingClientRect: () => ({ top }),
      querySelector: () => null,
      scrollIntoView: () => calls++,
    };
    const update = (data) => RouteMap.updated.call({ el: { dataset: { preview: JSON.stringify(data) }, parentElement }, map });
    const data = projection();
    update(data);
    assert.equal(calls, 1);
    update(data);
    assert.equal(calls, 1);
    update({ ...data, selected: "c" });
    assert.equal(calls, 2);
    top = 72;
    update({ ...data, selected: "b" });
    assert.equal(calls, 2);
  } finally {
    globalThis.getComputedStyle = previous;
  }
});

test("a sticky map reveals the first comparison above the viewport only once", () => {
  const previous = globalThis.getComputedStyle;
  const original = globalThis.document;
  let calls = 0;
  globalThis.getComputedStyle = () => ({ position: "sticky", scrollMarginTop: "72px" });
  globalThis.document = {
    getElementById: (id) =>
      id === "route-controls" && {
        getBoundingClientRect: () => ({ top: -450 }),
        scrollIntoView: () => calls++,
      },
  };
  try {
    const parentElement = { getBoundingClientRect: () => ({ top: 72 }), querySelector: () => null };
    for (const map of [renderer(), undefined]) {
      calls = 0;
      const hook = { el: { dataset: {}, parentElement }, map };
      for (const route of [null, "complete", "different", "different"]) {
        hook.el.dataset.preview = JSON.stringify({ ...projection(), route, selected: null });
        RouteMap.updated.call(hook);
        assert.equal(calls, route ? 1 : 0);
      }
    }
  } finally {
    globalThis.getComputedStyle = previous;
    globalThis.document = original;
  }
});

test("the inspector only moves covered nodes and scrolls the controls into view when stacked", () => {
  const previous = globalThis.getComputedStyle;
  const original = globalThis.document;
  const panel = { getBoundingClientRect: () => ({ right: 430, top: 460 }) };
  let position = "absolute";
  globalThis.document = { documentElement: { clientHeight: 844 } };
  globalThis.getComputedStyle = (el) => (el === panel ? { position } : { scrollMarginTop: "72px" });
  try {
    const actions = [];
    const map = renderer();
    map.camera.width = 750;
    map.camera.height = 500;
    map.camera.position = (node) => ({ x: node.key === "a" ? 600 : 250, y: 380 });
    map.camera.focus = (node, x, y) => actions.push([node.key, x, y]);
    const el = {
      dataset: {},
      getBoundingClientRect: () => ({ left: 40, top: 190 }),
      parentElement: {
        getBoundingClientRect: () => ({ bottom: 906, height: 596, top: 310 }),
        querySelector: () => panel,
        scrollIntoView: () => actions.push("scroll"),
      },
    };
    const inspect = (selected) => {
      el.dataset.preview = JSON.stringify({ ...projection(), selected });
      RouteMap.updated.call({ el, map });
    };
    inspect("a");
    assert.deepEqual(actions, []);
    inspect("b");
    assert.deepEqual(actions, [["b", 570, 200]]);
    position = "static";
    inspect("c");
    assert.deepEqual(actions, [["b", 570, 200], "scroll"]);
  } finally {
    globalThis.getComputedStyle = previous;
    globalThis.document = original;
  }
});

test("hover reports only actions from the selected variant", () => {
  const node = {
    effects: [],
    name: "Cadigan's Forge",
    options: new Map([
      [
        "53928",
        {
          effects: [
            {
              description: { text: "Create a blade" },
              tabs: [{ description: { text: "Shatter it" }, name: "Ice Fragments" }],
              text: "Grants Skill: Forge",
            },
          ],
          stats: [],
        },
      ],
      ["53147", { effects: [], stats: [] }],
    ]),
  };
  assert.equal(passiveTip(node, "53928"), "Cadigan's Forge\nGrants Skill: Forge\nCreate a blade\nIce Fragments\nShatter it");
  assert.equal(passiveTip(node, "53147"), "Cadigan's Forge");
  assert.equal(passiveTip(node), "Cadigan's Forge\nChoose 1 of 2 effects");
});
