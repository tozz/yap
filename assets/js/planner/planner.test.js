import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { gunzipSync } from "node:zlib";
import { Planner } from "../hooks/planner.js";
import { nodeAt } from "./ascendancies.js";
import { Camera } from "./camera.js";
import { details } from "./details.js";
import { effectLine, parseEffect, readEffects } from "./effects.js";
import { Renderer } from "./renderer.js";
import { LocalBuilds } from "./saves.js";
import { bindSearch } from "./search.js";
import { makeEdge } from "./tree.js";

test("missing and mismatched tree versions preserve the draft and retry the same revision", async (t) => {
  const draft = { class: "Ranger", id: "draft", name: "Untouched", revision: "a".repeat(40), version: "1.0.0c" };
  const message = {};
  const retry = {
    addEventListener(_, fn) {
      this.click = fn;
    },
  };
  const loading = { querySelector: () => message };
  const elements = { "#build-title": {}, "#portrait": {}, "#retry-tree": retry, "#tree-loading": loading };
  const dataset = { id: draft.id, plan: JSON.stringify(draft), userId: "owner" };
  const planner = { ...Planner, el: { dataset, querySelector: (id) => elements[id] }, pushEvent: t.mock.fn() };
  const urls = [];
  t.mock.method(console, "warn", () => {});
  t.mock.method(globalThis, "fetch", async (url) => {
    urls.push(url);
    return urls.length <= 2 ? { ok: false } : { json: async () => ({ revision: "b".repeat(40) }), ok: true };
  });
  await planner.mounted();
  assert.match(message.textContent, /Unable to open tree 1.0.0c/);
  assert.equal(retry.hidden, false);
  await retry.click();
  const files = [`/trees/${draft.revision}/passives.json`];
  files.push("/glossary/en.json");
  assert.deepEqual(urls, [...files, ...files]);
  assert.equal(retry.hidden, false);
  assert.equal(planner.editor, undefined);
  assert.equal(planner.pushEvent.mock.callCount(), 0);
  assert.deepEqual(JSON.parse(dataset.plan), draft);
  planner.destroyed();
  assert.equal(planner.controller.signal.aborted, true);
});

test("missing atlas images and absent frame data fall back without invoking drawImage", () => {
  const canvas = { images: { skills: {} } };
  assert.equal(Renderer.prototype.icon.call(canvas, { node: { sprite: null } }), false);
  assert.equal(Renderer.prototype.icon.call({ images: {} }, { node: { sprite: [0, 0, 10, 10] } }), false);
});

class ElementStub extends EventTarget {
  children = [];
  dataset = {};
  value = "";
  attrs = {};
  setAttribute(name, value) {
    this.attrs[name] = value;
  }
  removeAttribute(name) {
    delete this.attrs[name];
  }
  append(...items) {
    this.children.push(...items);
  }
  replaceChildren(...items) {
    this.children = items;
  }
  scrollIntoView() {}
  hasAttribute(name) {
    return Object.hasOwn(this.attrs, name);
  }
  toggleAttribute(name, state = !this.hasAttribute(name)) {
    if (state) this.setAttribute(name, "");
    else this.removeAttribute(name);
    return state;
  }
  focus() {}
  click() {
    this.dispatchEvent(new Event("click"));
  }
  change(value) {
    this.value = value;
    this.dispatchEvent(new Event("change"));
  }
  key(key) {
    this.dispatchEvent(Object.assign(new Event("keydown"), { key }));
  }
}

test("the glossary explains terms in granted skills while preserving their search IDs", (t) => {
  globalThis.document = { createElement: (tag) => Object.assign(new ElementStub(), { tag }) };
  t.after(() => {
    delete globalThis.document;
  });
  const tree = {
    definitions: { Stealth: ["Stealth", "Enemies lose track of you."] },
    grants: { Bloodstalker: { description: "Enter [Stealth|Stealth] and create a [Shade]." } },
    references: new Map(),
  };
  const passive = { name: "First Blood" };
  readEffects(passive, ["Grants Skill: <underline>{Bloodstalker}"], tree.references, tree.grants);
  assert.ok(tree.references.get("Stealth").has(passive));
  assert.ok(tree.references.get("Shade").has(passive));
  const disclosure = effectLine(passive.effects[0], tree);
  assert.equal(disclosure.tag, "details");
  const [, stealth, , shade] = disclosure.children[1].children;
  assert.equal(stealth.tag, "button");
  assert.equal(stealth.dataset.reference, "Stealth");
  assert.equal(stealth.dataset.tooltip, "Stealth\nEnemies lose track of you.");
  assert.equal(stealth.attrs["aria-description"], "Enemies lose track of you.");
  assert.equal(stealth.title, undefined);
  assert.equal(shade.dataset.reference, "Shade");
  assert.equal(shade.dataset.tooltip, undefined);
  assert.equal(shade.title, "Find passives referencing Shade");
  assert.equal(effectLine(parseEffect("[Stealth]")).children[0].tag, "span");
});

test("Enter keeps search highlights and focuses the map unless a result was chosen", (t) => {
  const doc = new ElementStub();
  doc.createElement = () => new ElementStub();
  globalThis.document = doc;
  t.after(() => {
    delete globalThis.document;
  });
  const root = new ElementStub();
  const els = Object.fromEntries(["input", "ul", "#result-count", ".matches", "#clear-search"].map((k) => [k, new ElementStub()]));
  root.querySelector = (k) => els[k];
  const nodes = new Map([
    ["0", { key: "0", name: "Start", search: "start", stats: [], x: 0, y: 0 }],
    ["1", { key: "1", name: "Power", search: "power shock", stats: ["Shock"] }],
    ["2", { key: "2", name: "Shock", search: "shock", stats: [] }],
  ]);
  const map = { canvas: { focus: t.mock.fn() }, draw() {}, tree: { character: { start: "0" }, nodes } };
  const selected = [];
  const controller = new AbortController();
  const search = bindSearch(root, map, (n) => selected.push(n.key), controller.signal);
  const input = els.input;
  input.value = "shock";
  input.dispatchEvent(new Event("input"));
  assert.equal(search.open(), true);
  assert.equal(map.marks.size, 2);
  input.key("Enter");
  assert.equal(map.canvas.focus.mock.callCount(), 1);
  assert.equal(input.value, "shock");
  assert.equal(map.marks.size, 2);
  assert.equal(search.open(), false);
  assert.deepEqual(selected, []);
  input.key("ArrowDown");
  input.key("ArrowDown");
  assert.equal(input.attrs["aria-activedescendant"], "result-1");
  assert.deepEqual(selected, []);
  input.key("Enter");
  assert.deepEqual(selected, ["1"]);
  assert.equal(search.open(), false);
  assert.equal(input.attrs["aria-activedescendant"], undefined);
  assert.equal(map.canvas.focus.mock.callCount(), 1);
  input.value = "not found";
  input.dispatchEvent(new Event("input"));
  input.key("Enter");
  assert.equal(els["#result-count"].textContent, "No matches");
  assert.equal(map.canvas.focus.mock.callCount(), 2);
  assert.equal(map.marks.size, 0);
  assert.deepEqual(selected, ["1"]);
  els["#clear-search"].dispatchEvent(new Event("click"));
  assert.equal(input.value, "");
  assert.equal(map.marks, null);
  assert.equal(search.open(), false);
  const aliased = {
    effects: [{ parts: [{ id: "Chain", label: "Chains" }], text: "Chains twice" }],
    key: "3",
    name: "Barrage",
    stats: ["Chains twice"],
  };
  map.tree.references = new Map([["Chain", new Set([aliased])]]);
  search.reference("Chain", "Chaining");
  assert.deepEqual([...map.marks], ["3"]);
  assert.equal(input.value, "Chaining");
  assert.equal(els.ul.children[0].children[0].textContent, "Chains twice");
  input.key("Enter");
  assert.equal(map.canvas.focus.mock.callCount(), 3);
  assert.deepEqual(selected, ["1"]);
  assert.deepEqual([...map.marks], ["3"]);
  input.value = "power";
  input.dispatchEvent(new Event("input"));
  assert.deepEqual([...map.marks], ["1"]);
  const down = new Event("mousedown", { cancelable: true });
  els.ul.dispatchEvent(down);
  assert.ok(down.defaultPrevented);
  els.ul.closest = () => els.ul.children[0];
  els.ul.dispatchEvent(new Event("click"));
  assert.deepEqual(selected, ["1", "1"]);
  assert.equal(search.open(), false);
  controller.abort();
});

function detailControls() {
  const controls = new Map();
  return (id) => {
    if (!controls.has(id)) {
      controls.set(
        id,
        Object.assign(new ElementStub(), {
          closest() {
            return this;
          },
          id,
          offsetHeight: 285,
          offsetWidth: 320,
          querySelector() {
            return this;
          },
          style: {},
        }),
      );
    }
    return controls.get(id);
  };
}

test("copy to account reads the latest device build even if the library was already open", async (t) => {
  const $ = detailControls();
  const key = "yap:plan:1:sample";
  const draft = { class: "Monk", id: "sample", name: "First", revision: "a".repeat(40), sequence: 1, version: "1.0.0c" };
  const localStorage = {
    [key]: JSON.stringify(draft),
    getItem: (id) => localStorage[id] ?? null,
  };
  Object.assign(globalThis, {
    document: { createElement: () => new ElementStub() },
    Image: ElementStub,
    localStorage,
    location: { assign: t.mock.fn() },
  });
  t.after(() => {
    delete globalThis.document;
    delete globalThis.Image;
    delete globalThis.localStorage;
    delete globalThis.location;
  });
  const hook = {
    ...LocalBuilds,
    el: { dataset: { account: "true" }, isConnected: true, querySelector: $ },
    pushEvent: t.mock.fn(() => ({ id: "account", sequence: 1 })),
  };
  hook.mounted();
  assert.equal($("ul").children.length, 1);
  const button = $("ul").children[0].children[1];
  localStorage[key] = JSON.stringify({ ...draft, name: "Edited elsewhere", sequence: 2 });
  await button.onclick();
  assert.equal(hook.pushEvent.mock.calls[0].arguments[1].name, "Edited elsewhere (copy)");
  assert.equal(hook.pushEvent.mock.calls[0].arguments[1].sequence, 2);
  assert.equal(location.assign.mock.callCount(), 1);
  delete localStorage[key];
  await button.onclick();
  assert.equal(hook.pushEvent.mock.callCount(), 1);
  assert.match($("p").textContent, /no longer available/);
});

test("a search preview survives a phone-to-desktop resize and returns to the original build view", () => {
  const camera = new Camera([
    { x: -12000, y: -12000 },
    { x: 12000, y: 12000 },
  ]);
  camera.resize(390, 790);
  const origin = { x: 9000, y: -7000 };
  camera.focus(origin);
  const originalScale = camera.scale;
  const home = { key: "home" };
  const foreign = {
    ascendancyId: "Shadow1",
    effects: [],
    id: "AscendancyShadow1Notable6",
    key: "blood",
    links: [],
    name: "First Blood",
    x: 400,
    y: 40,
  };
  const tree = {
    ascendancies: new Map([["Shadow1", { id: "Shadow1", name: "Assassin" }]]),
    character: { start: home.key },
    nodes: new Map([
      [home.key, home],
      [foreign.key, foreign],
    ]),
  };
  const $ = detailControls();
  const plan = { ascendancy: "Ranger1" };
  const map = {
    ascendancy: plan.ascendancy,
    camera,
    canvas: $("canvas"),
    draw() {},
    showAscendancy(id) {
      this.ascendancy = id;
    },
  };
  const panel = details({ $, announce() {}, map, on() {}, plan, signal: new AbortController().signal, tree });
  panel.select(foreign, $("search"));
  assert.equal(map.ascendancy, "Shadow1");
  assert.equal($("node-type").textContent, "Assassin · Preview");
  assert.equal($("node-action").hidden, true);
  camera.resize(1300, 880);
  panel.reposition();
  const p = camera.position(foreign);
  assert.ok(p.x > 0 && p.x < camera.width && p.y > 0 && p.y < camera.height);
  panel.dismiss();
  assert.equal(map.ascendancy, plan.ascendancy);
  assert.equal(camera.scale, originalScale);
  assert.deepEqual(camera.position(origin), { x: 650, y: 440 });
});

// Mount the real planner hook and exercise its listeners without depending on
// a browser's LiveView connection, animation clock or canvas hit positions.
async function mountPlanner(t, { id = "spark", storage, ascendancy = null, character = "Sorceress" } = {}) {
  const $ = detailControls();
  const revision = "1a72b08b75823aae3110523a81f164a99511e7e7";
  const snapshot = new URL(`../../../priv/trees/${revision}.json.gz`, import.meta.url);
  const data = JSON.parse(gunzipSync(readFileSync(snapshot)));
  const plan = {
    allocated: {},
    ascendancy,
    class: character,
    id,
    level: 90,
    name: "Spark",
    quests: 24,
    revision,
    sequence: 1,
  };
  const el = $("workspace");
  el.dataset = { id: plan.id, latest: revision, plan: JSON.stringify(plan), userId: "owner" };
  el.querySelector = (selector) => $(selector.slice(1));
  el.querySelectorAll = () => [];
  $("node-panel").hidden = $("hover").hidden = true;
  const canvas = Object.assign($("passive-map"), {
    clientHeight: 780,
    clientWidth: 1100,
    getBoundingClientRect: () => ({ left: 0, top: 0 }),
    getContext: () => ({ setTransform() {} }),
    matches: () => true,
    setPointerCapture() {},
  });
  const globals = {
    cancelAnimationFrame() {},
    document: Object.assign(new ElementStub(), { createElement: () => new ElementStub(), fonts: new ElementStub(), getElementById: $ }),
    Image: ElementStub,
    matchMedia: () => new ElementStub(),
    Option: class extends ElementStub {
      constructor(label, value) {
        super();
        this.textContent = label;
        this.value = value;
      }
    },
    ResizeObserver: class {
      disconnect() {}
      observe() {}
    },
    requestAnimationFrame: () => 1,
    window: Object.assign(new ElementStub(), { localStorage: storage }),
  };
  Object.assign(globalThis, globals);
  t.mock.method(globalThis, "fetch", async (url) => ({ json: async () => (url.endsWith("passives.json") ? data : {}), ok: true }));
  const hook = { ...Planner, el, pushEvent: (_, draft) => ({ sequence: draft.sequence + 1 }) };
  t.after(() => {
    hook.destroyed();
    for (const key of Object.keys(globals)) delete globalThis[key];
  });
  await hook.mounted();
  const { map, tree } = hook.editor;
  function pointer(type, options) {
    const event = new Event(type, { cancelable: true });
    canvas.dispatchEvent(Object.assign(event, { button: 0, clientX: 550, clientY: 390, pointerId: 1, pointerType: "mouse" }, options));
    return event;
  }
  function click(key, modifiers = {}) {
    map.visible = [{ node: nodeAt(tree, key, map.ascendancy), r: 10, x: 550, y: 390 }];
    pointer("pointerdown", modifiers);
    pointer("pointerup", modifiers);
  }
  return { $, canvas, click, editor: hook.editor, map, pointer, tree };
}

test("Lich can change forms with points spent, updating effects, search, neighbours and undo together", async (t) => {
  const { $, click, editor, map } = await mountPlanner(t, { ascendancy: "Witch3", character: "Witch" });
  const select = $("ascendancy");
  click("2516", { metaKey: true });
  const sockets = { 2516: true, 2995: true };
  assert.deepEqual(editor.plan.allocated, sockets);
  assert.equal(select.disabled, false);
  assert.equal($("asc-help").textContent, "Lich and Abyssal Lich share these points.");
  assert.deepEqual(
    select.children.filter((o) => !o.disabled).map((o) => o.textContent),
    ["Lich", "Abyssal Lich"],
  );
  const search = editor.search.input;
  search.value = "Price of Power";
  search.dispatchEvent(new Event("input"));
  search.key("Enter");
  assert.ok(map.marks.has("2516"));
  select.change("Witch3b");
  assert.equal(map.marks.size, 0);
  assert.equal(editor.search.open(), false);
  assert.equal(editor.plan.ascendancy, "Witch3b");
  assert.deepEqual(editor.plan.allocated, sockets);
  assert.equal($("asc-used").textContent, 2);
  assert.equal(map.illustration.src, "/images/yap/ascendancies/abyssal-lich.webp");
  click("2995");
  assert.ok(
    $("neighbours")
      .querySelector("ul")
      .children.some((li) => li.children[0].textContent === "Steward of Kulemak · Allocated"),
  );
  click("2516");
  assert.equal($("node-name").textContent, "Steward of Kulemak");
  assert.equal($("node-action").textContent, "Refund");
  editor.step(false);
  assert.equal(editor.plan.ascendancy, "Witch3");
  assert.ok(map.marks.has("2516"));
  assert.equal(editor.details.visible(), false);
  editor.step(true);
  assert.equal(editor.plan.ascendancy, "Witch3b");
  click("2995", { ctrlKey: true });
  assert.match($("refund-summary").textContent, /1 dependent/);
  assert.ok($("refund-nodes").children.some((li) => li.textContent === "Steward of Kulemak"));
  $("confirm-refund").click();
  assert.deepEqual(editor.plan.allocated, {});
  assert.ok(select.children.every((o) => !o.disabled));
});

test("the editor accepts the same Unicode build names as the server", async (t) => {
  const { editor } = await mountPlanner(t);
  for (const name of ["n\0ul", "\uFEFF \u0085", "e\u0301".repeat(31)]) {
    assert.equal(editor.change({ ...editor.plan, name }), false);
  }
  assert.ok(editor.change({ ...editor.plan, name: "e\u0301".repeat(30) }));
});

function pendingReply() {
  let resolve;
  const promise = new Promise((reply) => {
    resolve = reply;
  });
  return { promise, resolve };
}

test("closing and reopening the upgrade dialog ignores late results from an older catalog", async (t) => {
  const { $, editor } = await mountPlanner(t);
  const first = pendingReply();
  const data = editor.hook.el.dataset;
  const revision = editor.plan.revision;
  const graph = JSON.parse(gunzipSync(readFileSync(new URL(`../../../priv/trees/${revision}.json.gz`, import.meta.url))));
  t.mock.method(globalThis, "fetch", async (url) => {
    if (url.endsWith(`${revision}/passives.json`)) return first.promise;
    return { ok: false };
  });
  const loading = editor.upgrade();
  $("upgrade").dispatchEvent(new Event("close"));
  data.latest = "f".repeat(40);
  data.version = "new patch";
  await editor.upgrade();
  assert.match($("comparison").textContent, /Cannot load new patch/);
  first.resolve({ json: () => graph, ok: true });
  await loading;
  assert.equal($("apply-upgrade").disabled, true);
  assert.ok(!editor.candidate);
  assert.match($("comparison").textContent, /Cannot load new patch/);
});

test("the upgrade choice stays locked during a copy and closing the dialog cancels navigation", async (t) => {
  const { $, editor } = await mountPlanner(t);
  const copy = pendingReply();
  const dialog = $("upgrade");
  dialog.open = true;
  dialog.classList = { contains: () => false };
  const button = $("apply-upgrade");
  const location = { assign: t.mock.fn() };
  globalThis.location = location;
  t.after(() => {
    delete globalThis.location;
  });
  editor.hook.pushEvent = () => copy.promise;
  await editor.upgrade();
  assert.equal(button.disabled, false);
  const saving = editor.copy(editor.candidate, button);
  assert.equal(button.disabled, true);
  assert.equal($("repair").disabled, true);
  dialog.open = false;
  dialog.dispatchEvent(new Event("close"));
  copy.resolve({ id: "updated", sequence: 1 });
  await saving;
  assert.equal(location.assign.mock.callCount(), 0);

  dialog.open = true;
  await editor.upgrade();
  assert.equal($("repair").disabled, false);
  editor.hook.pushEvent = () => ({ error: "unavailable" });
  await editor.copy(editor.candidate, button);
  assert.equal(button.disabled, false);
  assert.equal($("repair").disabled, false);
});

test("pending changes are protected on LiveView links, history traversal and page unload", async (t) => {
  const { editor } = await mountPlanner(t);
  editor.hook.el.isConnected = true;
  window.sessionStorage = { setItem: t.mock.fn() };
  const navigate = (pop) => window.dispatchEvent(new CustomEvent("phx:before-navigate", { cancelable: true, detail: { pop } }));
  const unload = () => window.dispatchEvent(new Event("beforeunload", { cancelable: true }));
  window.confirm = t.mock.fn(() => false);
  assert.ok(navigate(true));
  assert.ok(unload());
  assert.equal(window.confirm.mock.callCount(), 0);

  editor.hook.pushEvent = () => ({ error: "conflict" });
  await editor.queue.enqueue(editor.plan);
  assert.equal(navigate(false), false);
  assert.equal(navigate(true), false);
  assert.equal(unload(), false);
  assert.equal(window.confirm.mock.callCount(), 2);
  window.confirm = () => true;
  assert.ok(navigate(true));
  assert.equal(unload(), false);
  editor.hook.destroyed();
  assert.equal(window.sessionStorage.setItem.mock.callCount(), 0);
  assert.ok(unload());
});

function tabStorage() {
  const data = new Map();
  return {
    getItem: (key) => data.get(key) ?? null,
    removeItem: (key) => data.delete(key),
    setItem: (key, value) => data.set(key, value),
  };
}

test("a forced reload restores the latest edit only to its owner and retries against the last acknowledgement", async (t) => {
  const { $, editor } = await mountPlanner(t);
  const { el } = editor.hook;
  el.isConnected = true;
  window.sessionStorage = tabStorage();
  await editor.queue.enqueue(editor.plan);
  editor.hook.pushEvent = () => ({ error: "unavailable" });
  await editor.queue.enqueue(editor.plan);
  editor.change({ ...editor.plan, name: "Latest edit" });
  editor.hook.destroyed();
  const key = editor.hook.recoveryKey;
  assert.equal(JSON.parse(window.sessionStorage.getItem(key)).plan.sequence, 2);

  el.dataset.userId = "other";
  const other = { ...Planner, el, pushEvent: t.mock.fn() };
  await other.mounted();
  assert.equal(other.editor.plan.name, "Spark");
  other.destroyed();

  el.dataset.userId = "owner";
  el.dataset.plan = JSON.stringify({ ...editor.plan, name: "Saved elsewhere", sequence: 3 });
  const reloaded = { ...Planner, el, pushEvent: t.mock.fn(() => ({ error: "conflict" })) };
  await reloaded.mounted();
  assert.equal(window.sessionStorage.getItem(key), null);
  assert.equal($("build-title").textContent, "Latest edit");
  assert.match($("save-error").textContent, /restored/);
  assert.equal(reloaded.editor.unsaved, true);
  reloaded.reconnected();
  assert.equal(reloaded.pushEvent.mock.callCount(), 0);
  $("retry-save").click();
  await Promise.resolve();
  const [event, draft] = reloaded.pushEvent.mock.calls[0].arguments;
  assert.equal(event, "save");
  assert.equal(draft.name, "Latest edit");
  assert.equal(draft.sequence, 2);
  assert.equal($("retry-save").hidden, true);
  assert.match($("save-error").textContent, /another tab/);
  reloaded.destroyed();
});

test("a first save interrupted before acknowledgement keeps its account or device destination", async (t) => {
  const { editor } = await mountPlanner(t);
  const { el } = editor.hook;
  el.isConnected = true;
  window.sessionStorage = tabStorage();
  editor.hook.destroyed();
  for (const account of [true, false]) {
    el.dataset.plan = "null";
    const plan = { ...editor.plan, sequence: 0 };
    window.sessionStorage.setItem(editor.hook.recoveryKey, JSON.stringify({ account, plan }));
    const reloaded = { ...Planner, el, pushEvent: t.mock.fn() };
    await reloaded.mounted();
    assert.equal(reloaded.editor.account, account);
    assert.equal(reloaded.editor.unsaved, true);
    assert.equal(reloaded.pushEvent.mock.callCount(), 0);
    reloaded.destroyed();
  }
});

test("damaged or mismatched recovery data never replaces a saved device build", async (t) => {
  const { editor } = await mountPlanner(t);
  const { el, recoveryKey } = editor.hook;
  editor.hook.destroyed();
  el.dataset.plan = "null";
  window.localStorage = tabStorage();
  window.localStorage.setItem("yap:plan:1:spark", JSON.stringify(editor.plan));
  window.sessionStorage = tabStorage();
  const draft = { ...editor.plan, name: "Damaged draft", sequence: 0 };
  for (const raw of [
    "broken",
    JSON.stringify({ account: false, plan: { ...draft, sequence: -1 } }),
    JSON.stringify({ account: false, plan: { ...draft, class: "Other" } }),
    JSON.stringify({ account: false, plan: { ...draft, allocated: { missing: true } } }),
  ]) {
    window.sessionStorage.setItem(recoveryKey, raw);
    const reloaded = { ...Planner, el, pushEvent: t.mock.fn() };
    await reloaded.mounted();
    assert.equal(reloaded.editor.account, false);
    assert.deepEqual(reloaded.editor.plan, editor.plan);
    assert.equal(reloaded.editor.unsaved, false);
    assert.equal(reloaded.pushEvent.mock.callCount(), 0);
    reloaded.destroyed();
  }
});

test("a failed tree request keeps an interrupted draft available for retry", async (t) => {
  const { $, editor } = await mountPlanner(t);
  const { el, recoveryKey } = editor.hook;
  editor.hook.destroyed();
  const plan = { ...editor.plan, name: "Keep on retry" };
  window.sessionStorage = tabStorage();
  window.sessionStorage.setItem(recoveryKey, JSON.stringify({ account: true, plan }));
  const reloaded = { ...Planner, el, pushEvent: t.mock.fn() };
  globalThis.fetch.mock.mockImplementationOnce(async () => ({ ok: false }));
  t.mock.method(console, "warn", () => {});
  await reloaded.mounted();
  assert.ok(window.sessionStorage.getItem(recoveryKey));
  assert.equal(reloaded.editor, undefined);
  $("retry-tree").click();
  await new Promise(setImmediate);
  assert.equal(window.sessionStorage.getItem(recoveryKey), null);
  assert.equal(reloaded.editor.plan.name, "Keep on retry");
  assert.equal(reloaded.pushEvent.mock.callCount(), 0);
  reloaded.destroyed();
});

test("unavailable session storage leaves a final reload warning for an interrupted editor", async (t) => {
  const { editor } = await mountPlanner(t);
  editor.hook.el.isConnected = true;
  Object.defineProperty(window, "sessionStorage", {
    get() {
      throw new Error("blocked");
    },
  });
  editor.hook.pushEvent = () => ({ error: "unavailable" });
  await editor.queue.enqueue(editor.plan);
  editor.hook.destroyed();
  assert.equal(window.dispatchEvent(new Event("beforeunload", { cancelable: true })), false);
});

test("an edit made while saving a recovery copy is never discarded by the late reply", async (t) => {
  const { $, editor } = await mountPlanner(t);
  const copy = pendingReply();
  const location = { assign: t.mock.fn() };
  globalThis.location = location;
  t.after(() => {
    delete globalThis.location;
  });
  editor.hook.pushEvent = (event) => (event === "copy" ? copy.promise : { error: "conflict" });
  await editor.queue.enqueue(editor.plan);
  const saving = editor.copy(editor.plan, $("save-copy"));
  editor.change({ ...editor.plan, name: "Keep my latest edit" });
  copy.resolve({ id: "older-copy", sequence: 1 });
  await saving;
  assert.equal(location.assign.mock.callCount(), 0);
  assert.equal($("save-copy").disabled, false);
  assert.match($("save-error").textContent, /My builds/);
  assert.equal(window.dispatchEvent(new Event("beforeunload", { cancelable: true })), false);

  editor.hook.pushEvent = () => ({ id: "latest-copy", sequence: 1 });
  await editor.copy(editor.plan, $("save-copy"));
  assert.deepEqual(location.assign.mock.calls[0].arguments, ["/builds/latest-copy"]);
  assert.equal(window.dispatchEvent(new Event("beforeunload", { cancelable: true })), true);
});

test("the drawer remains operable when LiveView refreshes workspace data", async (t) => {
  const { $, editor } = await mountPlanner(t);
  const toggle = $("open-build");
  toggle.click();
  assert.equal(toggle.attrs["aria-expanded"], "true");
  assert.equal($("tree-map").inert, true);
  // An ignored LiveView hook still has its data-* attributes reconciled.
  editor.hook.el.removeAttribute("data-drawer");
  editor.hook.updated();
  toggle.click();
  assert.equal(toggle.attrs["aria-expanded"], "false");
  assert.equal($("tree-map").inert, false);
});

test("choosing an ascendancy frames its medallion and clearing it returns to the class start", async (t) => {
  const { $, map, tree } = await mountPlanner(t);
  const { camera } = map;
  const start = camera.position(tree.nodes.get(tree.character.start));
  $("ascendancy").change("Sorceress3");
  assert.equal(map.ascendancy, "Sorceress3");
  assert.ok(camera.ascendancyCentered);
  camera.pan(300, -200);
  $("ascendancy").change("");
  assert.equal(map.ascendancy, null);
  assert.deepEqual(camera.position(tree.nodes.get(tree.character.start)), start);
});

test("jumping to a start moves the keyboard to the displayed point pool without opening details", async (t) => {
  const { $, canvas, editor, map, tree } = await mountPlanner(t, { ascendancy: "Sorceress1" });
  const enterMap = () => {
    map.visible = map.layer.sockets.map((node) => ({ node, ...map.camera.position(node) }));
    canvas.dispatchEvent(Object.assign(new Event("focus"), { relatedTarget: editor.search.input }));
    assert.equal(editor.details.visible(), false);
  };
  enterMap();
  canvas.key("ArrowDown");
  assert.equal(tree.nodes.get(map.focus).ascendancyId, "Sorceress1");
  $("to-ascendancy").click();
  enterMap();
  canvas.key("ArrowUp");
  assert.equal(map.focus, null);
  canvas.key("ArrowDown");
  assert.equal(tree.nodes.get(map.focus).ascendancyId, "Sorceress1");
  assert.equal($("hover").hidden, false);

  $("to-passives").click();
  assert.equal($("hover").hidden, true);
  enterMap();
  canvas.key("ArrowUp");
  assert.equal(map.focus, "44871");
  assert.deepEqual(editor.plan.allocated, {});
});

test("keyboard focus returns to the restored view after exploring another ascendancy", async (t) => {
  const { $, canvas, click, editor, map, tree } = await mountPlanner(t, { ascendancy: "Witch3b", character: "Witch" });
  const { camera } = map;
  const origin = tree.nodes.get("35653");
  camera.scale = 0.5;
  camera.focus(origin);
  editor.details.select(tree.nodes.get("35535"), editor.search.input);
  assert.equal(map.ascendancy, "Druid2");
  click("1855");

  // Closing returns focus synchronously, before the next canvas paint.
  canvas.focus = () => canvas.dispatchEvent(Object.assign(new Event("focus"), { relatedTarget: $("close-node") }));
  $("close-node").click();
  assert.equal(map.ascendancy, "Witch3b");
  assert.deepEqual(camera.position(origin), { x: camera.width / 2, y: camera.height / 2 });
  assert.equal(camera.scale, 0.5);
  assert.equal(map.focus, origin.key);
  canvas.key("Enter");
  assert.equal(map.selected, origin.key);
});

test("a fresh map pick replaces the previous search focus destination", async (t) => {
  const { $, canvas, click, editor, tree } = await mountPlanner(t);
  canvas.focus = t.mock.fn();
  editor.search.input.focus = t.mock.fn();
  editor.details.select(tree.nodes.get("1755"), editor.search.input);
  click("4739");
  $("node-action").click();
  assert.equal(canvas.focus.mock.callCount(), 1);
  assert.equal(editor.search.input.focus.mock.callCount(), 0);
});

test("click previews a path and both Allocate and Refund close the panel and clear its route", async (t) => {
  const { $, click, editor, map } = await mountPlanner(t);
  for (const action of ["Allocate path", "Refund"]) {
    click("4739");
    assert.equal($("node-panel").hidden, false);
    assert.equal($("node-action").textContent, action);
    $("node-action").dispatchEvent(new Event("click"));
    assert.equal($("node-panel").hidden, true);
    assert.equal($("node-tip").hidden, true);
    assert.equal(map.route, null);
    assert.equal(map.selected, null);
    assert.equal(map.active.has("4739"), action === "Allocate path");
  }
  assert.equal(editor.history.past.length, 2);
});

function assertTravel($, selected) {
  for (const key of ["str", "dex", "int"]) {
    assert.equal($(`travel-${key}`).attrs["aria-pressed"], String(key === selected));
  }
}

test("Ctrl and Cmd shortcuts apply paths directly, respect the travel attribute and leave blocked edits untouched", async (t) => {
  const { $, click, editor, map } = await mountPlanner(t);
  click("22419", { metaKey: true });
  assert.deepEqual(editor.plan.allocated, { 4739: true, 22419: "int" });
  assert.equal(editor.details.visible(), false);
  assert.equal($("hover").hidden, true);
  click("22419", { ctrlKey: true });
  assert.deepEqual(editor.plan.allocated, { 4739: true });
  assert.equal(editor.details.visible(), false);
  click("22419");
  $("attribute").change("dex");
  assertTravel($, "dex");
  click("22419", { button: 2, ctrlKey: true });
  assert.deepEqual(editor.plan.allocated, { 4739: true, 22419: "dex" });
  assert.equal(map.route, null);
  assert.equal($("node-panel").hidden, true);
  editor.step(false);
  assert.deepEqual(editor.plan.allocated, { 4739: true });
  editor.change({ ...editor.plan, level: 2, quests: 0 });
  click("1755", { metaKey: true });
  assert.match($("announcement").textContent, /Only 0 available/);
  assert.deepEqual(editor.plan.allocated, { 4739: true });
  assert.equal(editor.details.visible(), false);
});

test("blocked shortcuts show the reason in the hover tip without opening details", async (t) => {
  const { $, click, editor, pointer } = await mountPlanner(t);
  editor.change({ ...editor.plan, level: 1, quests: 0 });
  click("4739", { ctrlKey: true });
  assert.equal(editor.details.visible(), false);
  assert.equal($("hover").hidden, false);
  assert.equal($("hover").children[1].textContent, "Needs 1 point. Only 0 available.");
  assert.equal($("announcement").textContent, $("hover").children[1].textContent);
  pointer("pointerleave");
  assert.equal($("hover").hidden, true);
  click("1755", { metaKey: true });
  assert.equal($("hover").children[1].textContent, "Needs 3 points. Only 0 available.");
  editor.change({ ...editor.plan, quests: 1 });
  assert.equal($("hover").hidden, true);
  assert.equal($("budget-label").textContent, "Level 1 · 1 campaign point");
  click("4739", { metaKey: true });
  assert.equal($("hover").hidden, true);
  assert.deepEqual(editor.plan.allocated, { 4739: true });
});

test("the sidebar controls every new travel node in a shortcut without spending points or adding an undo step", async (t) => {
  const { $, click, editor, tree } = await mountPlanner(t);
  assertTravel($, "int");
  $("travel-str").click();
  $("travel-str").click();
  assertTravel($, "str");
  assert.equal(editor.history.past.length, 0);
  assert.deepEqual(editor.plan.allocated, {});
  click("19104", { metaKey: true });
  const attributes = Object.entries(editor.plan.allocated).filter(([id]) => tree.nodes.get(id).isGenericAttribute);
  assert.equal(attributes.length, 12);
  assert.ok(attributes.every(([, value]) => value === "str"));
  assert.equal($("stat-str").textContent, tree.character.base.str + 12 * 5);
  assert.equal(editor.details.visible(), false);
  editor.step(false);
  assertTravel($, "str");
  assert.deepEqual(editor.plan.allocated, {});
  assert.equal(editor.history.past.length, 0);
});

test("new path previews sync both ways, while inspecting or editing an allocated node leaves the default alone", async (t) => {
  const { $, click, editor } = await mountPlanner(t);
  const node = $("attribute");
  const label = node.closest(".form-element").querySelector("label");
  $("travel-str").click();
  click("22419");
  assert.equal(label.textContent, "Travel attribute");
  assert.equal(node.value, "str");
  $("travel-dex").click();
  assert.equal(node.value, "dex");
  node.change("int");
  assertTravel($, "int");
  $("node-action").dispatchEvent(new Event("click"));
  assert.equal(editor.plan.allocated["22419"], "int");
  $("travel-dex").click();
  click("22419");
  assert.equal(label.textContent, "Attribute for this node");
  assert.equal(node.value, "int");
  assertTravel($, "dex");
  $("travel-str").click();
  assert.equal(node.value, "int");
  assert.equal(editor.plan.allocated["22419"], "int");
  node.change("dex");
  assert.equal(editor.plan.allocated["22419"], "dex");
  assertTravel($, "str");
  click("56216", { ctrlKey: true });
  assert.equal(editor.plan.allocated["22419"], "dex");
  assert.equal(editor.plan.allocated["56216"], "str");
});

test("the travel preference is local to the build and invalid stored values fall back to the class default", async (t) => {
  const values = new Map();
  const storage = { getItem: (key) => values.get(key), setItem: (key, value) => values.set(key, value) };
  await t.test("choose a default", async (t) => {
    const { $ } = await mountPlanner(t, { storage });
    $("travel-dex").click();
  });
  await t.test("reopen the same build", async (t) => {
    const { $, click, editor } = await mountPlanner(t, { storage });
    assertTravel($, "dex");
    click("22419", { ctrlKey: true });
    assert.equal(editor.plan.allocated["22419"], "dex");
  });
  await t.test("open another build", async (t) => {
    const { $ } = await mountPlanner(t, { id: "arc", storage });
    assertTravel($, "int");
  });
  await t.test("ignore invalid preferences", async (t) => {
    const { $ } = await mountPlanner(t, { storage: { getItem: () => "invalid" } });
    assertTravel($, "int");
  });
});

test("both direct and previewed branch refunds require confirmation and undo as a single edit", async (t) => {
  const { $, click, editor } = await mountPlanner(t);
  const dialog = $("refund");
  dialog.addEventListener("dialog:open", () => {
    dialog.open = true;
  });
  click("1755", { ctrlKey: true });
  const allocated = editor.plan;
  for (const quick of [true, false]) {
    click("4739", { ctrlKey: quick });
    if (!quick) $("node-action").dispatchEvent(new Event("click"));
    assert.equal(dialog.open, true);
    assert.equal(editor.details.visible(), !quick);
    assert.equal(editor.plan, allocated);
    assert.match($("refund-summary").textContent, /Spell Damage and 2 dependent nodes/);
    assert.equal($("refund-nodes").children.length, 3);
    $("confirm-refund").dispatchEvent(new Event("click"));
    dialog.open = false;
    dialog.dispatchEvent(new Event("close"));
    assert.deepEqual(editor.plan.allocated, {});
    assert.equal(editor.details.visible(), false);
    editor.step(false);
    assert.equal(editor.plan, allocated);
  }
  click("4739", { metaKey: true });
  dialog.dispatchEvent(new Event("close"));
  $("confirm-refund").dispatchEvent(new Event("click"));
  assert.equal(editor.plan, allocated);
  click("4739", { metaKey: true });
  editor.step(false);
  $("confirm-refund").dispatchEvent(new Event("click"));
  assert.deepEqual(editor.plan.allocated, {});
  assert.equal(editor.history.past.length, 0);
});

test("modified drags, secondary clicks and ambiguous zoom taps do not change a build", async (t) => {
  const { editor, map, pointer, tree } = await mountPlanner(t);
  map.visible = [{ node: tree.nodes.get("4739"), r: 10, x: 550, y: 390 }];
  pointer("pointerdown", { ctrlKey: true });
  pointer("pointermove", { clientX: 590, ctrlKey: true });
  pointer("pointerup", { ctrlKey: true });
  pointer("pointerdown", { button: 2 });
  pointer("pointerup", { button: 2 });
  assert.equal(pointer("contextmenu", {}).defaultPrevented, false);
  assert.equal(pointer("contextmenu", { ctrlKey: true }).defaultPrevented, true);
  const before = map.camera.scale;
  map.visible.push({ node: tree.nodes.get("18845"), r: 10, x: 553, y: 390 });
  pointer("pointerdown", { metaKey: true });
  pointer("pointerup", { metaKey: true });
  assert.ok(map.camera.scale > before);
  assert.equal(editor.details.visible(), false);
  assert.equal(editor.history.past.length, 0);
});

test("Right from Eagle Eye continues forwards across the gap, then follows the next link", async (t) => {
  const { canvas, editor, map, tree } = await mountPlanner(t);
  const eagle = tree.nodes.get("19104");
  assert.equal(eagle.name, "Eagle Eye");
  editor.details.select(eagle);
  editor.details.dismiss();
  map.visible = map.layer.sockets.map((node) => ({ node, ...map.camera.position(node) }));
  canvas.key("ArrowRight");
  assert.equal(tree.nodes.get(map.focus).name, "Vile Wounds");
  canvas.key("ArrowRight");
  assert.equal(map.focus, "19808");
  assert.equal(tree.nodes.get(map.focus).name, "Ailment Chance");
  canvas.key("ArrowLeft");
  assert.equal(tree.nodes.get(map.focus).name, "Vile Wounds");
  canvas.key("Enter");
  assert.equal(map.selected, "30695");
  assert.equal(editor.history.past.length, 0);
});

test("arrow keys never reverse at a dead end or jump between passive and ascendancy points", async (t) => {
  const { $, canvas, editor, map, tree } = await mountPlanner(t);
  $("ascendancy").change("Sorceress1");
  const origin = tree.nodes.get("19104");
  const branch = tree.nodes.get("49759");
  map.visible = [{ node: { ...branch, x: origin.x + 1, y: origin.y } }];
  map.focus = origin.key;
  canvas.key("ArrowRight");
  assert.equal(map.focus, origin.key);
  map.visible = map.layer.sockets.map((node) => ({ node }));
  for (const [direction, axis, sign] of [
    ["Up", "y", -1],
    ["Down", "y", 1],
    ["Left", "x", -1],
    ["Right", "x", 1],
  ]) {
    map.focus = origin.key;
    for (let i = 0; i < 6; i++) {
      const current = tree.nodes.get(map.focus);
      canvas.key(`Arrow${direction}`);
      const next = tree.nodes.get(map.focus);
      assert.ok((next[axis] - current[axis]) * sign > 0);
      assert.equal(next.ascendancyId, current.ascendancyId);
    }
  }
  assert.deepEqual(editor.plan.allocated, {});
});

test("switching branches loads only the chosen painting and ignores stale image completions", (t) => {
  const requests = [];
  globalThis.Image = class {
    constructor() {
      requests.push(this);
    }
  };
  t.after(() => {
    delete globalThis.Image;
  });
  const tree = {
    ascendancies: new Map([
      ["Ranger1", { name: "Deadeye" }],
      ["Shadow1", { name: "Assassin" }],
    ]),
    edges: [],
    sockets: [{ key: "base" }, { ascendancyId: "Ranger1", key: "r" }, { ascendancyId: "Shadow1", key: "s" }],
  };
  const map = Object.assign(Object.create(Renderer.prototype), { draw: t.mock.fn(), signal: new AbortController().signal, tree });
  map.showAscendancy(null);
  assert.equal(requests.length, 0);
  map.showAscendancy("Ranger1");
  map.showAscendancy("Ranger1");
  map.showAscendancy("Shadow1");
  assert.deepEqual(
    requests.map((image) => image.src),
    ["/images/yap/ascendancies/deadeye.webp", "/images/yap/ascendancies/assassin.webp"],
  );
  assert.deepEqual(
    map.layer.sockets.map((n) => n.key),
    ["base", "s"],
  );
  const calls = map.draw.mock.callCount();
  requests[0].onload();
  assert.equal(map.draw.mock.callCount(), calls);
  requests[1].onload();
  assert.equal(map.draw.mock.callCount(), calls + 1);
  map.showAscendancy(null);
  assert.equal(map.illustration, null);
  assert.deepEqual(
    map.layer.sockets.map((n) => n.key),
    ["base"],
  );
});

test("curves take the short arc across the angle seam for idle, previewed and allocated links", (t) => {
  globalThis.getComputedStyle = () => ({ getPropertyValue: (key) => key });
  t.after(() => {
    delete globalThis.getComputedStyle;
  });
  const a = { arcs: { b: [30, 50] }, key: "a", x: 10, y: 55 };
  const b = { arcs: {}, key: "b", x: 10, y: 45 };
  const c = { key: "c", x: 30, y: 20 };
  const ctx = {
    arc: t.mock.fn(),
    beginPath() {},
    clearRect() {},
    fill() {},
    lineTo: t.mock.fn(),
    moveTo() {},
    setLineDash() {},
    stroke() {},
  };
  const camera = new Camera();
  camera.resize(100, 100);
  camera.focus({ x: 30, y: 50 });
  const map = {
    camera,
    ctx,
    layer: {
      edges: [makeEdge(a, b), makeEdge(b, c)],
      sockets: [a, b, c],
    },
  };
  for (const [scale, active, route] of [
    [0.1, [], null],
    [0.05, ["a"], { from: "a", ids: ["b", "c"] }],
    [0.025, ["a", "b", "c"], null],
  ]) {
    camera.scale = scale;
    ctx.arc.mock.resetCalls();
    ctx.lineTo.mock.resetCalls();
    Renderer.prototype.paint.call({ ...map, active: new Set(active), route });
    const curves = ctx.arc.mock.calls.filter(({ arguments: args }) => args.length === 6);
    assert.equal(curves.length, 1);
    const [x, y, r, start, end, anticlockwise] = curves[0].arguments;
    assert.deepEqual([x, y, r], [50, 50, Math.hypot(20, 5) * scale]);
    assert.ok(start > 0 && end < 0);
    assert.equal(anticlockwise, false);
    assert.deepEqual(
      ctx.lineTo.mock.calls.map((call) => call.arguments),
      [[50, 50 - 30 * scale]],
    );
  }
});

test("long connections stay visible across a narrow viewport even when both sockets are offscreen", (t) => {
  globalThis.getComputedStyle = () => ({ getPropertyValue: (key) => key });
  t.after(() => {
    delete globalThis.getComputedStyle;
  });
  const camera = new Camera();
  camera.resize(390, 780);
  camera.scale = 0.75;
  const a = { arcs: {}, key: "a", x: -610, y: 1 };
  const b = { key: "b", x: 610, y: -1 };
  const c = { arcs: { d: [0, -850] }, key: "c", x: -850, y: -850 };
  const d = { key: "d", x: 850, y: -850 };
  const ctx = {
    arc: t.mock.fn(),
    beginPath() {},
    clearRect() {},
    lineTo: t.mock.fn(),
    moveTo() {},
    setLineDash() {},
    stroke() {},
  };
  const layer = { edges: [makeEdge(a, b), makeEdge(c, d)], sockets: [a, b, c, d] };
  const map = { active: new Set(["a", "b"]), camera, ctx, layer, route: { from: "c", ids: ["d"] } };
  Renderer.prototype.paint.call(map);
  assert.deepEqual(map.visible, []);
  assert.equal(ctx.lineTo.mock.callCount(), 1);
  assert.equal(ctx.arc.mock.callCount(), 1);
  camera.pan(3000, 0);
  Renderer.prototype.paint.call(map);
  assert.equal(ctx.lineTo.mock.callCount(), 1);
  assert.equal(ctx.arc.mock.callCount(), 1);
});

test("allocated links narrow and their glow softens at overview zoom while retaining a visible gold stroke", (t) => {
  globalThis.getComputedStyle = () => ({ getPropertyValue: (key) => key });
  t.after(() => {
    delete globalThis.getComputedStyle;
  });
  const a = { key: "a", x: 10, y: 30 };
  const b = { key: "b", x: 90, y: 30 };
  const strokes = [];
  const ctx = {
    arc() {},
    beginPath() {},
    clearRect() {},
    fill() {},
    lineTo() {},
    moveTo() {},
    setLineDash() {},
    stroke() {
      if (this.strokeStyle === "--color-path-allocated") strokes.push({ blur: this.shadowBlur, width: this.lineWidth });
    },
  };
  const map = {
    active: new Set(["a", "b"]),
    camera: { height: 100, position: (node) => node, width: 100 },
    ctx,
    layer: { edges: [{ from: a, to: b }], sockets: [a, b] },
  };
  for (const scale of [0.1, 0.075, 0.025]) {
    map.camera.scale = scale;
    Renderer.prototype.paint.call(map);
  }
  const [detail, middle, overview] = strokes;
  assert.ok(detail.width > middle.width && middle.width > overview.width);
  assert.ok(detail.blur > middle.blur && middle.blur > overview.blur);
  assert.ok(overview.width >= 1 && overview.width < 1.5);
  assert.ok(overview.blur < 1);
});

test("idle dots stay muted through minimum zoom while allocations and previews stay distinct", (t) => {
  const calls = [];
  globalThis.getComputedStyle = () => ({ getPropertyValue: (key) => key });
  t.after(() => {
    delete globalThis.getComputedStyle;
  });
  const ctx = {
    arc(x, y, r, start, end) {
      this.circle = { end, r, start, x, y };
    },
    beginPath() {
      this.circle = null;
    },
    clearRect() {},
    fill() {
      calls.push({ ...this.circle, alpha: this.globalAlpha, color: this.fillStyle });
    },
    setLineDash() {},
    stroke() {
      if (this.circle) calls.push({ ...this.circle, alpha: this.globalAlpha, color: this.strokeStyle });
    },
  };
  const map = {
    active: new Set(["b"]),
    camera: { height: 100, position: (node) => node, width: 100 },
    ctx,
    icon: t.mock.fn(() => true),
    layer: {
      edges: [],
      sockets: [
        { key: "a", x: 1, y: 0 },
        { key: "b", x: 40, y: 0 },
      ],
    },
  };
  function render(r, marks = null) {
    calls.length = 0;
    map.camera.scale = r / 42;
    map.marks = marks;
    Renderer.prototype.paint.call(map);
  }
  for (const size of [0.35, 1, 1.49, 1.5, 1.51, 3.9, 4, 4.5, 5]) {
    render(size);
    assert.equal(calls.length, 2);
    assert.equal(calls[0].color, "--color-node-idle-dot");
    assert.equal(calls[1].color, "--color-path-core");
    assert.equal(map.icon.mock.callCount(), 0);
  }
  map.route = { ids: ["a"] };
  render(1);
  assert.equal(calls[0].color, "--color-path-preview");
  map.route = null;
  for (const key of ["focus", "hover", "selected"]) {
    map[key] = "a";
    render(2);
    assert.equal(calls[0].color, "--color-node-rim");
    map[key] = null;
  }
  render(5.1);
  assert.equal(map.icon.mock.callCount(), 2);
  assert.equal(calls[1].color, "--color-node-rim");
  render(4.5, new Set(["a"]));
  assert.equal(calls[0].color, "--color-node-rim");
  assert.equal(calls[0].alpha, 1);
  assert.ok(calls[1].alpha < 0.5);
  const rings = calls.filter((c) => c.color === "--color-path-preview");
  assert.equal(rings.length, 1);
  assert.equal(rings[0].x, 1);
  assert.equal(rings[0].end - rings[0].start, Math.PI * 2);
  render(4.5, new Set());
  assert.ok(calls.every((c) => c.alpha < 0.5));
  render(4.5);
  assert.ok(calls.every((c) => c.alpha === 1));
});
