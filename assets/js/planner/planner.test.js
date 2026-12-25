import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { gunzipSync } from "node:zlib";
import { Planner } from "../hooks/planner.js";
import { nodeAt } from "./ascendancies.js";
import { Camera } from "./camera.js";
import { showComparison } from "./comparison.js";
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
  style = {};
  parentElement = {};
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
    el: { dataset: { userId: "owner" }, isConnected: true, querySelector: $ },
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
async function mountPlanner(
  t,
  { id = "spark", storage, ascendancy = null, character = "Sorceress", account = true, shared = false, build = {}, session } = {},
) {
  const $ = detailControls();
  const revision = "1a72b08b75823aae3110523a81f164a99511e7e7";
  const snapshot = new URL(`../../../priv/trees/${revision}.json.gz`, import.meta.url);
  const data = JSON.parse(gunzipSync(readFileSync(snapshot)));
  const plan = {
    allocated: {},
    ascendancy,
    class: character,
    id,
    name: "Spark",
    revision,
    sequence: 1,
    ...build,
  };
  const el = $("workspace");
  el.dataset = { id: plan.id, latest: revision, plan: JSON.stringify(plan), shared: String(shared), userId: account ? "owner" : undefined };
  $("planner-more").matches = () => false;
  const picker = $("milestone-picker");
  picker.showPopover = () => {
    picker.open = true;
  };
  picker.hidePopover = () => {
    picker.dispatchEvent(Object.assign(new Event("beforetoggle"), { newState: "closed" }));
    picker.open = false;
  };
  $("milestone-title").select = t.mock.fn();
  $("milestone-form").hidden = true;
  const dialog = $("share-dialog");
  dialog.classList = { contains: () => false };
  dialog.addEventListener("dialog:open", () => {
    dialog.open = true;
  });
  dialog.addEventListener("close", () => {
    dialog.open = false;
  });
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
    window: Object.assign(new ElementStub(), { localStorage: storage, location: { origin: "https://yap.test" }, sessionStorage: session }),
  };
  Object.assign(globalThis, globals);
  $("attribute").replaceChildren(new Option("Strength", "str"), new Option("Dexterity", "dex"), new Option("Intelligence", "int"));
  const extra = JSON.parse(readFileSync(new URL(`${revision}-choices.json`, snapshot)));
  t.mock.method(globalThis, "fetch", async (url) => ({
    json: async () => (url.endsWith("passives.json") ? data : url.endsWith("choices.json?v=2") ? extra : {}),
    ok: true,
  }));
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
  for (const name of ["n\0ul", "\uFEFF \u0085", "\u180E", "e\u0301".repeat(31)]) {
    assert.equal(editor.change({ ...editor.plan, name }), false);
  }
  assert.ok(editor.change({ ...editor.plan, name: "e\u0301".repeat(30) }));
});

test("the rename forms accept sixty Unicode code points and keep invalid input open", async (t) => {
  const { $, editor } = await mountPlanner(t);
  const name = "🌟".repeat(60);
  $("build-name").select = t.mock.fn();
  $("rename-build").click();
  const submit = (value) => {
    $("build-name").value = value;
    $("rename-form").dispatchEvent(new Event("submit", { cancelable: true }));
  };
  submit(`${name}x`);
  assert.equal($("rename-form").hidden, false);
  submit(name);
  assert.equal(editor.plan.name, name);
  $("add-milestone").click();
  renameMilestone($, 0, `${name}x`);
  assert.equal($("milestone-form").hidden, false);
  renameMilestone($, 0, name);
  assert.equal(editor.plan.milestones[0].title, name);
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

test("the upgrade preview only warns about Wisdom effects lost by the selected repair", async (t) => {
  const ascendancy = "Ranger3";
  const allocated = { 4739: true, 12183: true, 16433: "12795", 36676: true, 46454: true };
  const sets = { 1: { 22419: "efficiency" } };
  const { $, editor, tree } = await mountPlanner(t, {
    ascendancy,
    build: { allocated, milestones: [{ allocated, ascendancy, sets, title: "Act 3" }], sets },
    character: "Ranger",
  });
  const next = { ...tree, nodes: new Map(tree.nodes), revision: "a".repeat(40) };
  next.nodes.set("36676", { ...tree.nodes.get("36676"), id: "ReplacementPassivePoints" });
  showComparison(editor, next);
  const warnings = () =>
    $("changes")
      .children.map((li) => li.textContent)
      .filter((line) => line?.includes("→ DEX"));
  const fallback = warnings();
  assert.equal(fallback.length, 2);
  assert.match(fallback[1], /Act 3 · Set 1 · Travel effect unavailable/);
  assert.equal(editor.candidate.sets[1]["22419"], "dex");
  $("repair").checked = true;
  $("repair").onchange();
  assert.equal(editor.candidate.sets[1]["22419"], "efficiency");
  assert.equal(editor.candidate.milestones[0].sets[1]["22419"], "efficiency");
  assert.deepEqual(warnings(), []);
  $("repair").checked = false;
  $("repair").onchange();
  assert.deepEqual(warnings(), fallback);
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
  // Canceling the first reload must not remove the only remaining guard.
  for (let attempt = 0; attempt < 2; attempt++) assert.equal(window.dispatchEvent(new Event("beforeunload", { cancelable: true })), false);
});

test("an edit made while saving a recovery copy is never discarded by the late reply", async (t) => {
  const { $, editor } = await mountPlanner(t);
  const copy = pendingReply();
  const requested = pendingReply();
  const location = { assign: t.mock.fn() };
  globalThis.location = location;
  t.after(() => {
    delete globalThis.location;
  });
  editor.hook.pushEvent = (event) => {
    if (event !== "copy") return { error: "conflict" };
    requested.resolve();
    return copy.promise;
  };
  await editor.queue.enqueue(editor.plan);
  const calls = t.mock.method(editor.hook, "pushEvent");
  const saving = editor.copy(editor.plan, $("save-copy"));
  assert.equal($("save-copy").disabled, true);
  await requested.promise;
  $("set-1").click();
  assert.equal($("save-copy").disabled, true);
  $("save-copy").click();
  assert.equal(calls.mock.callCount(), 1);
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
  $("set-shared").click();
  assert.equal($("save-copy").disabled, true);
  await editor.copy(editor.plan, $("save-copy"));
  assert.equal(location.assign.mock.callCount(), 1);
  assert.equal(window.dispatchEvent(new Event("beforeunload", { cancelable: true })), true);
  editor.change({ ...editor.plan, name: "Another edit" });
  assert.equal($("save-copy").disabled, false);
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
  editor.tree.limits = { ...editor.tree.limits, level: 2, quests: 0 };
  click("1755", { metaKey: true });
  assert.match($("announcement").textContent, /Only 0 available/);
  assert.deepEqual(editor.plan.allocated, { 4739: true });
  assert.equal(editor.details.visible(), false);
});

test("blocked shortcuts show the reason in the hover tip without opening details", async (t) => {
  const { $, click, editor, pointer } = await mountPlanner(t);
  editor.tree.limits = { ...editor.tree.limits, level: 1, quests: 0 };
  click("4739", { ctrlKey: true });
  assert.equal(editor.details.visible(), false);
  assert.equal($("hover").hidden, false);
  assert.equal($("hover").children[1].textContent, "Needs 1 point. Only 0 available.");
  assert.equal($("announcement").textContent, $("hover").children[1].textContent);
  pointer("pointerleave");
  assert.equal($("hover").hidden, true);
  click("1755", { metaKey: true });
  assert.equal($("hover").children[1].textContent, "Needs 3 points. Only 0 available.");
  editor.tree.limits.quests = 1;
  editor.render();
  assert.equal($("hover").hidden, true);
  assert.equal($("map-points").textContent, "0 / 1 pts");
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

test("Wisdom shortcuts, per-node changes and the reviewed fallback all follow undo", async (t) => {
  const { $, click, editor, tree } = await mountPlanner(t, {
    ascendancy: "Ranger3",
    build: { allocated: { 12183: true, 16433: "12795" } },
    character: "Ranger",
  });
  const field = $("attribute");
  assert.ok($("wisdom-options").hidden);
  assertTravel($, "dex");
  click("46454", { ctrlKey: true });
  assert.equal($("wisdom-options").hidden, false);
  assert.equal($("bonus-defences").textContent, "+5%");
  assert.match($("travel-defences").title, /Armour, Evasion and Energy Shield/);
  assert.equal($("travel-defences").hasAttribute("aria-label"), false);
  assert.deepEqual(
    field.children.map((o) => o.value),
    ["str", "dex", "int", "damage", "defences", "efficiency"],
  );
  $("travel-damage").click();
  assert.equal($("travel-damage").attrs["aria-pressed"], "true");
  assertTravel($, null);
  click("18407", { metaKey: true });
  assert.equal(editor.plan.allocated["22419"], "damage");
  assert.equal(editor.plan.allocated["18407"], "damage");
  click("22419");
  field.change("efficiency");
  assert.equal(editor.plan.allocated["22419"], "efficiency");
  assert.equal($("travel-damage").attrs["aria-pressed"], "true");
  assert.equal($("node-effects").children[0].children[1].textContent, "Efficiency");
  $("close-node").click();
  editor.details.hint(tree.nodes.get("18407"));
  assert.deepEqual($("hover").children[1].children, ["5% increased Damage"]);
  const before = editor.plan;
  click("46454", { ctrlKey: true });
  assert.equal(editor.plan, before);
  assert.equal($("refund-title").textContent, "Refund Traveller's Wisdom?");
  assert.deepEqual(
    $("refund-nodes").children.map((li) => li.textContent),
    ["5% increased Damage × 1", "5% increased Cost Efficiency × 1"],
  );
  assert.match($("refund-summary").textContent, /2 travel nodes .*switch to DEX/);
  $("confirm-refund").click();
  assert.ok($("wisdom-options").hidden);
  assert.equal(field.children.length, 3);
  assertTravel($, "dex");
  assert.equal(editor.plan.allocated["18407"], "dex");
  assert.equal(editor.plan.allocated["22419"], "dex");
  editor.step(false);
  assert.equal(editor.plan, before);
  assert.equal($("travel-damage").attrs["aria-pressed"], "true");
  editor.step(true);
  click("56216", { ctrlKey: true });
  assert.equal(editor.plan.allocated["56216"], "dex");
});

test("a saved Wisdom preference only applies with the unlock and shared builds inspect the active set", async (t) => {
  const build = { allocated: { 4739: true, 12183: true, 16433: "12795", 36676: true, 46454: true } };
  const settings = { ascendancy: "Ranger3", character: "Ranger", storage: { getItem: () => "defences" } };
  await t.test("new path", async (t) => {
    const { $, click, editor } = await mountPlanner(t, { ...settings, build });
    click("22419");
    assert.equal($("attribute").value, "defences");
    assert.equal($("node-effects").children[0].children[1].textContent, "Armour");
    $("attribute").change("efficiency");
    assert.equal($("node-effects").children[0].children[1].textContent, "Efficiency");
    assert.match($("announcement").textContent, /5% increased Cost Efficiency/);
    assert.equal($("travel-efficiency").attrs["aria-pressed"], "true");
    $("node-action").click();
    assert.equal(editor.plan.allocated["22419"], "efficiency");
    editor.search.input.value = "Attribute";
    editor.search.input.dispatchEvent(new Event("input"));
    const description = (key) => $("tree-search").children.find((item) => item.id === `result-${key}`).children[0].textContent;
    assert.equal(description("22419"), "Allocated · 5% increased Cost Efficiency");
    assert.equal(description("18407"), "Attribute or Traveller’s Wisdom effect");
  });
  await t.test("locked", async (t) => {
    const { $ } = await mountPlanner(t, settings);
    assertTravel($, "dex");
    assert.ok($("wisdom-options").hidden);
  });
  await t.test("explicitly choosing the fallback replaces a saved preference", async (t) => {
    const { $, click, editor } = await mountPlanner(t, {
      ...settings,
      build: { allocated: { 12183: true, 16433: "12795" } },
    });
    $("travel-dex").click();
    click("46454", { ctrlKey: true });
    assertTravel($, "dex");
    click("22419", { ctrlKey: true });
    assert.equal(editor.plan.allocated["22419"], "dex");
  });
  await t.test("read only", async (t) => {
    const sets = { 1: { 22419: "damage" }, 2: { 22419: "efficiency" } };
    const { $, click } = await mountPlanner(t, { ...settings, build: { ...build, sets }, shared: true });
    assert.ok($("wisdom-options").hidden);
    $("set-1").click();
    click("22419");
    assert.deepEqual($("node-effects").children[0].children, ["5% increased Damage"]);
    assert.equal($("attribute").hidden, true);
    $("set-2").click();
    click("22419");
    assert.equal($("node-effects").children[0].children[1].textContent, "Efficiency");
    assert.match($("node-state").textContent, /Allocated · Read-only/);
  });
});

test("Wisdom effects and linked terms follow the selected set, edits and undo in an active search", async (t) => {
  const { $, click, editor, map } = await mountPlanner(t, {
    ascendancy: "Ranger3",
    build: {
      allocated: { 4739: true, 12183: true, 16433: "12795", 36676: true, 46454: true },
      sets: { 1: { 22419: "efficiency" }, 2: { 22419: "damage" } },
    },
    character: "Ranger",
  });
  const { search } = editor;
  $("set-1").click();
  search.input.value = "5% increased Cost Efficiency";
  search.input.dispatchEvent(new Event("input"));
  assert.ok(map.marks.has("22419"));
  assert.ok(!map.marks.has("18407"));
  search.reference("Efficiency", "Efficiency");
  assert.ok(map.marks.has("22419"));
  search.close();
  $("set-2").click();
  assert.ok(!map.marks.has("22419"));
  $("set-1").click();
  assert.ok(map.marks.has("22419"));
  click("22419");
  $("attribute").change("defences");
  assert.ok(!map.marks.has("22419"));
  editor.step(false);
  assert.ok(map.marks.has("22419"));
  assert.ok(!search.open());
  editor.step(true);
  search.input.value = "5% increased Defences";
  search.input.dispatchEvent(new Event("input"));
  assert.ok(map.marks.has("22419"));
  assert.ok(!map.marks.has("18407"));
  const result = () => $("tree-search").children.find((item) => item.id === "result-22419");
  assert.equal(result().children[0].textContent, "Allocated · 5% increased Defences");
  search.reference("EnergyShield", "Energy Shield");
  assert.equal(result().children[0].textContent, "Allocated · 5% increased Armour, Evasion and Energy Shield");
});

test("Oracle previews name the keystone and confirm dependent refunds across both weapon sets", async (t) => {
  const { $, click, editor, map, tree } = await mountPlanner(t, { ascendancy: "Druid1", character: "Druid" });
  click("32905", { ctrlKey: true });
  click("49547", { metaKey: true });
  assert.deepEqual(
    map.entwined.anchors.map((n) => n.name),
    ["Scarred Faith"],
  );
  editor.details.hint(tree.nodes.get("13468"));
  assert.match($("hover").children.at(-1).textContent, /Entwined Realities · Scarred Faith/);
  click("13468");
  assert.match($("node-state").textContent, /Allocate 1 point.*Entwined Realities · Scarred Faith/);
  assert.equal($("node-action").textContent, "Allocate");
  $("node-action").click();
  for (const set of ["1", "2"]) {
    $(`set-${set}`).click();
    editor.details.hint(tree.nodes.get("41620"));
    assert.match($("hover").children.at(-1).textContent, /Entwined Realities · Scarred Faith/);
    click("41620", { ctrlKey: true });
    assert.deepEqual(editor.plan.sets[set], { 41620: true });
  }
  $("set-shared").click();
  editor.details.hint(tree.nodes.get("41620"));
  assert.ok(!$("hover").children.some((line) => line.textContent?.includes("Entwined Realities")));
  const before = editor.plan;
  click("49547", { ctrlKey: true });
  assert.equal(editor.plan, before);
  assert.equal($("refund-nodes").children.length, 4);
  $("confirm-refund").click();
  assert.equal(map.entwined.anchors.length, 0);
  assert.equal(editor.plan.sets, undefined);
  assert.equal(editor.plan.allocated["13468"], undefined);
  editor.step(false);
  assert.equal(editor.plan, before);
  assert.equal(map.entwined.anchors.length, 1);
});

test("the details panel leaves the incoming path visible across a paid Oracle socket", async (t) => {
  const { $, click, map, tree } = await mountPlanner(t, { ascendancy: "Druid1", character: "Druid" });
  for (const key of ["32905", "11230", "16499"]) click(key, { ctrlKey: true });
  map.camera.focus(tree.nodes.get("36814"));
  click("36814");
  assert.ok(map.route.connections.includes("16499"));
  assert.ok(!map.route.ids.includes("16499"));
  assert.ok(!$("node-tip").hasAttribute("data-left"));
});

test("Oracle circles scale with the camera, with no highlighted link between isolated purchases", async (t) => {
  const { click, map, tree } = await mountPlanner(t, { ascendancy: "Druid1", character: "Druid" });
  globalThis.getComputedStyle = () => ({ getPropertyValue: (key) => key });
  t.after(() => delete globalThis.getComputedStyle);
  const circles = [];
  const paths = [];
  map.portrait = null;
  map.ctx = {
    arc(_x, _y, r) {
      this.radius = r;
    },
    beginPath() {
      this.radius = null;
      this.path = false;
    },
    clearRect() {},
    fill() {},
    lineTo() {
      this.path = true;
    },
    moveTo() {},
    setLineDash(dash) {
      this.dashed = dash.length > 0;
    },
    stroke() {
      if (this.strokeStyle === "--color-entwined-edge") circles.push([this.radius, this.dashed]);
      if (this.path) paths.push(this.strokeStyle);
    },
  };
  click("32905", { ctrlKey: true });
  map.layer = { edges: [], sockets: [] };
  map.camera.scale = 0.1;
  map.hover = "49547";
  map.paint();
  assert.deepEqual(circles, [[126, true]]);
  for (const key of ["49547", "13468", "57596"]) click(key, { ctrlKey: true });
  map.camera.focus(tree.nodes.get("49547"));
  map.camera.scale = 0.2;
  map.layer = { edges: [{ from: tree.nodes.get("13468"), to: tree.nodes.get("57596") }], sockets: [] };
  map.paint();
  assert.deepEqual(circles.at(-1), [252, false]);
  assert.deepEqual(paths, ["--color-path-idle"]);
  click("49547");
  assert.ok(map.route.refund);
  assert.ok(map.route.ids.includes("13468") && map.route.ids.includes("57596"));
  map.paint();
  assert.deepEqual(paths.at(-1), "--color-path-idle");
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

test("weapon paths and sockets carry their set color while shared edges stay gold at every scale", (t) => {
  globalThis.getComputedStyle = () => ({ getPropertyValue: (key) => key });
  t.after(() => delete globalThis.getComputedStyle);
  const a = { key: "a", x: 10, y: 30 };
  const b = { key: "b", x: 50, y: 30 };
  const c = { key: "c", x: 90, y: 30 };
  const sockets = [a, b, c];
  const plan = { allocated: { b: true }, ascendancy: null, sets: { 1: { c: true }, 2: { c: true } } };
  const paths = [],
    dots = [],
    rings = [];
  const ctx = {
    arc(x) {
      this.x = x;
    },
    beginPath() {
      this.x = null;
      this.line = false;
    },
    clearRect() {},
    fill() {
      dots.push([this.x, this.fillStyle]);
    },
    lineTo() {
      this.line = true;
    },
    moveTo() {},
    setLineDash() {},
    stroke() {
      if (this.line) paths.push(this.strokeStyle);
      if (this.x) rings.push([this.x, this.strokeStyle]);
    },
  };
  const map = {
    camera: { height: 100, position: (node) => node, width: 100 },
    ctx,
    draw() {},
    icon: () => true,
    layer: {
      edges: [
        { from: a, to: b },
        { from: b, to: c },
      ],
      sockets,
    },
    plan,
    tree: { character: { start: "a" }, nodes: new Map(sockets.map((node) => [node.key, node])) },
  };
  for (const set of ["1", "2"]) {
    Renderer.prototype.update.call(map, plan, set);
    map.camera.scale = 0.05;
    paths.length = dots.length = rings.length = 0;
    Renderer.prototype.paint.call(map);
    assert.deepEqual(paths, ["--color-path-allocated", "--color-path-core", `--color-weapon-${set}`, `--color-weapon-${set}-core`]);
    assert.deepEqual(dots.slice(-2), [
      [50, "--color-path-core"],
      [90, `--color-weapon-${set}`],
    ]);
    map.camera.scale = 0.2;
    Renderer.prototype.paint.call(map);
    assert.deepEqual(rings, [
      [10, "--color-path-allocated"],
      [50, "--color-path-allocated"],
      [90, `--color-weapon-${set}`],
    ]);
  }
  Renderer.prototype.update.call(map, plan, null);
  assert.ok(!map.active.has("c"));
});

test("the allocated path reaches an active Warband variant without activating its placeholder", (t) => {
  globalThis.getComputedStyle = () => ({ getPropertyValue: (key) => key });
  t.after(() => delete globalThis.getComputedStyle);
  const parent = { key: "choice", x: 10, y: 30 };
  const socket = { key: "placeholder", x: 90, y: 30 };
  const node = { ...socket, key: "variant", requires: [{ choice: "skill", key: parent.key }] };
  socket.variants = [socket, node];
  const paths = [];
  const ctx = {
    arc() {},
    beginPath() {
      this.line = false;
    },
    clearRect() {},
    fill() {},
    lineTo() {
      this.line = true;
    },
    moveTo() {},
    setLineDash() {},
    stroke() {
      if (this.line) paths.push(this.strokeStyle);
    },
  };
  const map = {
    active: new Set([parent.key, node.key]),
    camera: { height: 100, position: (node) => node, scale: 0.05, width: 100 },
    ctx,
    layer: { edges: [{ from: parent, to: socket }], sockets: [parent, socket] },
    nodes: { choice: "skill", variant: true },
  };
  Renderer.prototype.paint.call(map);
  assert.equal(map.visible[1].node, node);
  assert.ok(paths.includes("--color-path-allocated"));
  assert.equal(map.active.has(socket.key), false);
  paths.length = 0;
  map.active.delete(node.key);
  delete map.nodes.variant;
  Renderer.prototype.paint.call(map);
  assert.deepEqual(paths, ["--color-path-idle"]);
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

function descendants(node) {
  return [node, ...(node.children ?? []).flatMap(descendants)];
}

function optionButton($, parent, key) {
  const button = descendants($("node-choices")).find((button) => button.id === `option-${parent}-${key}`);
  assert.ok(button, `missing option ${key}`);
  return button;
}

test("shortcut pauses at the Deadeye choice, undo restores the entire route and refund reviews dependants", async (t) => {
  const { $, click, editor, map } = await mountPlanner(t, { ascendancy: "Ranger1", character: "Ranger" });
  click("12033", { metaKey: true });
  assert.equal(editor.details.visible(), true);
  assert.equal($("node-action").disabled, true);
  optionButton($, "42416", "59542").click();
  assert.equal($("node-action").disabled, false);
  assert.deepEqual(editor.plan.allocated, {});
  $("node-action").click();
  assert.equal(editor.details.visible(), false);
  assert.equal(editor.plan.allocated["42416"], "59542");
  assert.equal(editor.history.past.length, 1);
  assert.ok(map.active.has("12033"));
  click("42416");
  optionButton($, "42416", "41875").click();
  assert.equal($("node-action").textContent, "Change choice");
  $("node-action").click();
  assert.equal(editor.plan.allocated["42416"], "41875");
  click("42416", { ctrlKey: true });
  assert.equal($("refund-nodes").children.length, 3);
  assert.ok(map.active.has("12033"));
  $("confirm-refund").click();
  assert.deepEqual(editor.plan.allocated, { 61461: true });
  editor.step(false);
  assert.equal(editor.plan.allocated["42416"], "41875");
  editor.step(false);
  assert.equal(editor.plan.allocated["42416"], "59542");
  editor.step(false);
  assert.deepEqual(editor.plan.allocated, {});
  editor.step(true);
  assert.ok(map.active.has("12033"));
});

test("a route with two choices waits for both and previews a change with dependent losses", async (t) => {
  const { $, click, editor, map } = await mountPlanner(t, { ascendancy: "Duelist1", character: "Duelist" });
  click("34566");
  optionButton($, "34566", "37").click();
  assert.equal($("node-action").disabled, true);
  optionButton($, "30726", "49529").click();
  assert.equal($("node-action").disabled, false);
  $("node-action").click();
  assert.ok(map.active.has("37"));
  assert.equal(editor.plan.allocated["34566"], "37");
  assert.equal(editor.plan.allocated["30726"], "49529");
  click("635");
  optionButton($, "635", "20051").click();
  $("node-action").click();
  click("5252", { metaKey: true });
  assert.ok(map.active.has("5252"));
  click("635");
  optionButton($, "635", "19007").click();
  $("node-action").click();
  assert.ok(map.active.has("5252"));
  $("confirm-refund").click();
  assert.ok(!map.active.has("5252"));
  assert.equal(editor.plan.allocated["635"], "19007");
});

test("switching sets changes visible bonuses without an edit, shared refunds include set dependencies", async (t) => {
  const { $, click, editor, map } = await mountPlanner(t);
  click("4739", { metaKey: true });
  const base = $("stat-int").textContent;
  $("set-1").click();
  click("22419", { ctrlKey: true });
  assert.equal($("stat-int").textContent, base + 5);
  assert.equal($("set-budget").textContent, "1 / 24 pts");
  assert.equal(editor.history.past.length, 2);
  $("set-2").click();
  assert.ok(!map.active.has("22419"));
  assert.equal($("stat-int").textContent, base);
  click("22419", { ctrlKey: true });
  click("22419");
  $("attribute").change("dex");
  assert.equal(editor.plan.sets["2"]["22419"], "dex");
  assert.equal(editor.plan.sets["1"]["22419"], "int");
  $("set-shared").click();
  click("4739");
  assert.match($("node-state").textContent, /Refund 2 points · 2\s*\/\s*123 → 0\s*\/\s*123/);
  $("node-action").click();
  assert.equal($("refund-nodes").children.length, 3);
  assert.ok($("refund-nodes").children.some((item) => item.textContent.startsWith("Set 2 · ")));
  $("confirm-refund").click();
  assert.equal(editor.plan.sets, undefined);
  assert.match($("announcement").textContent, /0 of 123 points used/);
  editor.step(false);
  assert.equal(editor.plan.sets["1"]["22419"], "int");
});

function milestone($, index = 0) {
  const [open, rename, remove] = $("milestone-list").children[index].children;
  return { open, remove, rename };
}

function renameMilestone($, index, title) {
  milestone($, index).rename.onclick();
  $("milestone-title").value = title;
  $("milestone-form").dispatchEvent(new Event("submit", { cancelable: true }));
}

test("a single click captures the allocation and later edits never get stuck in a milestone", async (t) => {
  const { $, editor, map, click } = await mountPlanner(t);
  const sends = t.mock.fn((_, draft) => ({ sequence: draft.sequence + 1 }));
  editor.hook.pushEvent = sends;
  assert.ok($("milestone-nav").hidden);
  assert.equal($("add-milestone").hidden, false);
  assert.equal($("available").textContent, 123);
  click("4739", { ctrlKey: true });
  const first = editor.plan;
  $("add-milestone").click();
  assert.ok($("milestone-picker").open);
  assert.equal(editor.readOnly, false);
  assert.deepEqual(editor.plan.milestones, [{ allocated: first.allocated, ascendancy: null, title: "1 point" }]);
  assert.equal(editor.history.past.length, 2);
  assert.equal($("milestone-nav").hidden, false);
  click("1755", { ctrlKey: true });
  $("add-milestone").click();
  click("22419", { metaKey: true });
  await new Promise(setImmediate);
  const build = editor.plan;
  assert.equal($("used").textContent, 4);
  assert.deepEqual(
    build.milestones.map((entry) => entry.title),
    ["1 point", "3 points"],
  );
  assert.equal(editor.unsaved, false);
  assert.equal(sends.mock.callCount(), 5);
  milestone($).open.onclick();
  assert.ok(editor.readOnly);
  assert.equal($("milestone-label").textContent, "1 point");
  assert.equal($("save-status").textContent, "Preview");
  assert.equal($("travel-int").attrs["aria-pressed"], undefined);
  assert.ok(!map.active.has("1755"));
  assert.equal($("used").textContent, 1);
  assert.equal($("available").textContent, 123);
  assert.equal($("undo").disabled, true);
  assert.equal($("rename-build").hidden, true);
  click("4739", { metaKey: true });
  assert.equal($("node-action").hidden, true);
  editor.step(false);
  assert.equal(editor.change({ ...editor.plan, name: "Mutated" }), false);
  assert.equal(editor.history.current, build);
  $("next-milestone").click();
  assert.equal($("used").textContent, 3);
  assert.equal($("next-milestone").disabled, true);
  $("previous-milestone").click();
  assert.equal($("previous-milestone").disabled, true);
  $("return-current").click();
  assert.equal(editor.plan, build);
  assert.equal($("travel-int").attrs["aria-pressed"], "true");
  assert.equal(editor.history.past.length, 5);
  assert.equal(sends.mock.callCount(), 5);
  assert.equal($("used").textContent, 4);
  assert.equal($("save-status").textContent, "Saved");
  editor.step(false);
  editor.step(false);
  assert.equal(editor.plan.milestones.length, 1);
  editor.step(true);
  assert.equal(editor.plan.milestones.length, 2);
});

test("Use this tree restores only captured choices, ascendancy and sets, and a single undo restores the build", async (t) => {
  const { $, editor, click } = await mountPlanner(t);
  click("4739", { metaKey: true });
  $("add-milestone").click();
  $("ascendancy").change("Sorceress1");
  click("49759", { metaKey: true });
  $("set-1").click();
  click("1755", { metaKey: true });
  $("set-2").click();
  click("22419", { metaKey: true });
  $("add-milestone").click();
  const build = editor.plan;
  assert.equal(build.milestones[1].title, "3 points");
  assert.deepEqual(build.milestones[1].sets, { 1: { 1755: true, 18845: true }, 2: { 22419: "int" } });
  milestone($).open.onclick();
  assert.equal(editor.plan.sets, undefined);
  assert.equal(editor.plan.ascendancy, null);
  $("set-1").click();
  $("return-current").click();
  assert.equal(editor.set, "2");
  assert.equal(editor.plan, build);
  milestone($).open.onclick();
  $("use-milestone").click();
  assert.equal(editor.readOnly, false);
  assert.equal(editor.plan.milestones, build.milestones);
  assert.equal(editor.plan.sets, undefined);
  assert.equal(editor.plan.ascendancy, null);
  assert.deepEqual(editor.plan.allocated, { 4739: true });
  editor.step(false);
  assert.equal(editor.plan, build);
  editor.step(true);
  editor.change({ ...editor.plan, name: "Renamed build" });
  milestone($, 1).open.onclick();
  $("set-1").click();
  $("use-milestone").click();
  assert.equal(editor.set, "1");
  assert.deepEqual(editor.plan, { ...build, name: "Renamed build" });
});

test("using a matching milestone keeps the selected weapon set, redo history and saved revision", async (t) => {
  const { $, editor, click } = await mountPlanner(t);
  click("4739", { ctrlKey: true });
  $("add-milestone").click();
  click("1755", { ctrlKey: true });
  const edited = editor.plan;
  editor.step(false);
  await new Promise(setImmediate);
  const saved = editor.plan;
  const sequence = editor.queue.sequence;
  milestone($).open.onclick();
  $("set-2").click();
  $("use-milestone").click();
  await new Promise(setImmediate);
  assert.equal(editor.readOnly, false);
  assert.equal(editor.set, "2");
  assert.equal(editor.queue.sequence, sequence);
  assert.equal(editor.plan, saved);
  assert.equal($("redo").disabled, false);
  editor.step(true);
  assert.equal(editor.plan, edited);
});

test("leaving or deleting a preview restores the original editing view across ascendancy changes", async (t) => {
  const { $, editor, map, click, tree } = await mountPlanner(t);
  $("add-milestone").click();
  $("ascendancy").change("Sorceress1");
  click("1755", { ctrlKey: true });
  $("add-milestone").click();
  const socket = tree.nodes.get("1755");
  map.camera.scale = 0.45;
  map.camera.focus(socket);
  const original = map.camera.position(socket);
  milestone($).open.onclick();
  assert.equal(editor.plan.ascendancy, null);
  assert.ok($("map-edit-hint").hidden);
  $("next-milestone").click();
  $("previous-milestone").click();
  $("return-current").click();
  assert.equal(editor.plan.ascendancy, "Sorceress1");
  assert.deepEqual(map.camera.position(socket), original);
  assert.equal(map.camera.scale, 0.45);
  assert.equal($("map-edit-hint").hidden, false);
  milestone($).open.onclick();
  milestone($).remove.onclick();
  assert.deepEqual(map.camera.position(socket), original);
  assert.equal(map.camera.scale, 0.45);
  map.camera.centerAscendancy();
  milestone($).open.onclick();
  map.camera.zoom(1.3);
  map.camera.resize(390, 790);
  $("return-current").click();
  assert.equal(map.camera.ascendancyCentered, true);
});

test("the milestone list supports immediate undo after adding or removing, without overriding text input", async (t) => {
  const { $, editor } = await mountPlanner(t);
  const picker = $("milestone-picker");
  document.querySelector = () => (picker.open ? picker : null);
  const pressUndo = (field) => {
    field.matches = (selector) => field.id === "milestone-title" && selector.includes("input");
    const event = Object.assign(new Event("keydown", { cancelable: true }), { ctrlKey: true, key: "z" });
    Object.defineProperty(event, "target", { value: field });
    document.dispatchEvent(event);
    return event.defaultPrevented;
  };
  $("add-milestone").click();
  assert.equal(pressUndo(milestone($).open), true);
  assert.equal(picker.open, false);
  assert.equal(editor.plan.milestones, undefined);
  $("add-milestone").click();
  $("add-milestone").click();
  milestone($).rename.onclick();
  assert.equal(pressUndo($("milestone-title")), false);
  assert.equal(editor.plan.milestones.length, 2);
  $("cancel-title").click();
  milestone($).remove.onclick();
  assert.equal(editor.plan.milestones.length, 1);
  assert.equal(pressUndo(milestone($).open), true);
  assert.equal(editor.plan.milestones.length, 2);
  assert.equal(picker.open, false);
});

test("milestones can be renamed inline and deleted directly, even with repeated titles or a respec", async (t) => {
  const { $, editor, click } = await mountPlanner(t);
  click("1755", { ctrlKey: true });
  $("add-milestone").click();
  click("1755", { ctrlKey: true });
  $("add-milestone").click();
  assert.deepEqual(
    editor.plan.milestones.map((step) => step.title),
    ["3 points", "2 points"],
  );
  const initial = editor.plan;
  renameMilestone($, 0, "   ");
  assert.equal(editor.plan, initial);
  $("cancel-title").click();
  assert.equal($("milestone-form").hidden, true);
  renameMilestone($, 0, "  Act 2 ");
  renameMilestone($, 1, "Act 2");
  assert.equal($("milestone-form").hidden, true);
  const named = editor.plan;
  assert.deepEqual(
    named.milestones.map((step) => step.title),
    ["Act 2", "Act 2"],
  );
  assert.equal(named.allocated, initial.allocated);
  assert.notEqual(milestone($, 0).open.children[0].textContent, milestone($, 1).open.children[0].textContent);
  assert.notEqual(milestone($, 0).remove.attrs["aria-label"], milestone($, 1).remove.attrs["aria-label"]);
  assert.notEqual(milestone($, 0).rename.attrs["aria-label"], milestone($, 1).rename.attrs["aria-label"]);
  milestone($, 0).open.onclick();
  assert.equal($("milestone-label").textContent, milestone($, 0).open.children[0].textContent);
  renameMilestone($, 0, "Act 2 boss");
  assert.equal($("milestone-label").textContent, "Act 2 boss");
  assert.equal(editor.history.current.allocated, initial.allocated);
  const before = editor.history.current;
  milestone($, 0).remove.onclick();
  assert.equal(editor.readOnly, false);
  assert.equal(editor.plan.allocated, initial.allocated);
  assert.deepEqual(editor.plan.milestones, [named.milestones[1]]);
  editor.step(false);
  assert.equal(editor.plan, before);
  editor.step(true);
  milestone($).remove.onclick();
  assert.equal(editor.plan.milestones, undefined);
  assert.equal($("milestone-nav").hidden, true);
  assert.equal($("milestone-picker").open, false);
  editor.step(false);
  assert.deepEqual(editor.plan.milestones, [named.milestones[1]]);
});

test("renaming and removing other rows keeps the selected tree and the latest milestone list together", async (t) => {
  const { $, editor, click } = await mountPlanner(t);
  $("add-milestone").click();
  click("4739", { ctrlKey: true });
  $("add-milestone").click();
  click("1755", { ctrlKey: true });
  $("add-milestone").click();
  const current = editor.plan;
  milestone($, 1).open.onclick();
  renameMilestone($, 2, "Act 3");
  milestone($, 0).remove.onclick();
  assert.ok(editor.readOnly);
  assert.equal($("milestone-label").textContent, "1 point");
  assert.equal($("previous-milestone").disabled, true);
  assert.equal($("next-milestone").disabled, false);
  assert.equal(editor.history.current.allocated, current.allocated);
  assert.deepEqual(editor.plan.allocated, { 4739: true });
  assert.deepEqual(
    editor.plan.milestones.map((entry) => entry.title),
    ["1 point", "Act 3"],
  );
  $("next-milestone").click();
  assert.equal($("milestone-label").textContent, "Act 3");
  $("previous-milestone").click();
  $("use-milestone").click();
  assert.deepEqual(editor.plan.allocated, { 4739: true });
  assert.deepEqual(
    editor.plan.milestones.map((entry) => entry.title),
    ["1 point", "Act 3"],
  );
  editor.step(false);
  assert.equal(editor.plan.allocated, current.allocated);
  assert.equal(editor.plan.milestones.length, 2);
});

test("a forced reconnect and a recovery copy keep all edits without promoting a preview", async (t) => {
  const session = tabStorage();
  const { $, editor, click } = await mountPlanner(t, { session });
  const { el, recoveryKey } = editor.hook;
  el.isConnected = true;
  editor.hook.pushEvent = () => ({ error: "unavailable" });
  $("add-milestone").click();
  click("1755", { ctrlKey: true });
  await Promise.resolve();
  const build = editor.plan;
  milestone($).open.onclick();
  assert.equal(editor.unsaved, true);
  const copy = t.mock.method(editor, "copy", () => {});
  $("save-copy").click();
  assert.equal(copy.mock.calls[0].arguments[0], build);
  assert.equal(editor.queue.pending.at(-1), build);
  editor.hook.destroyed();
  const saved = JSON.parse(session.getItem(recoveryKey));
  assert.deepEqual(saved.plan, build);
  const reloaded = { ...Planner, el, pushEvent: t.mock.fn() };
  await reloaded.mounted();
  assert.equal(reloaded.editor.queue.pending.length, 1);
  assert.deepEqual(reloaded.editor.plan, build);
  assert.equal(reloaded.editor.readOnly, false);
  reloaded.reconnected();
  assert.equal(reloaded.pushEvent.mock.callCount(), 0);
  reloaded.destroyed();
});

const sharePath = `/s/${"a".repeat(32)}`;
const earlier = { allocated: { 4739: true }, ascendancy: null, title: "Act 2" };

test("publishing waits for an acknowledgement and sends only the account revision", async (t) => {
  const { $, editor } = await mountPlanner(t);
  const save = pendingReply();
  const link = pendingReply();
  editor.hook.pushEvent = t.mock.fn((event) => (event === "save" ? save.promise : link.promise));
  editor.change({ ...editor.plan, milestones: [earlier], name: "Latest" });
  assert.equal($("share-build").disabled, true);
  assert.equal($("share-build-mobile").disabled, true);
  save.resolve({ sequence: 2 });
  await new Promise(setImmediate);
  assert.equal($("share-build").disabled, false);
  milestone($).open.onclick();
  assert.equal($("share-build").disabled, true);
  $("return-current").click();
  $("share-build").click();
  assert.match($("share-summary").textContent, /1 milestone · Revision 2/);
  assert.equal($("share-name").textContent, "Latest");
  assert.equal(editor.hook.pushEvent.mock.callCount(), 1);
  $("publish-build").click();
  $("publish-build").click();
  assert.equal(editor.hook.pushEvent.mock.callCount(), 2);
  assert.deepEqual(editor.hook.pushEvent.mock.calls[1].arguments, ["share", { sequence: 2, source: "account" }]);
  assert.equal($("share-result").hidden, true);
  assert.match($("share-message").textContent, /Creating/);
  link.resolve({ path: sharePath });
  await new Promise(setImmediate);
  assert.equal($("share-result").hidden, false);
  assert.equal($("share-url").value, `https://yap.test${sharePath}`);
  $("share-url").select = t.mock.fn();
  $("copy-link").click();
  await new Promise(setImmediate);
  assert.equal($("share-url").select.mock.callCount(), 1);
  assert.match($("share-message").textContent, /selected link/);
  const writeText = t.mock.fn();
  window.navigator = { clipboard: { writeText } };
  $("copy-link").click();
  await new Promise(setImmediate);
  assert.equal(writeText.mock.calls[0].arguments[0], $("share-url").value);
  assert.equal($("share-message").textContent, "Link copied.");
  editor.hook.pushEvent = () => ({ error: "conflict" });
  editor.change({ ...editor.plan, name: "Unsaved" });
  await new Promise(setImmediate);
  assert.equal($("share-build").disabled, true);
  assert.equal($("share-build-mobile").disabled, true);
});

test("sharing from a device excludes private data, rechecks storage, and handles a failed reply", async (t) => {
  const storage = tabStorage();
  const { $, editor } = await mountPlanner(t, {
    account: false,
    build: { draft: "private", milestones: [earlier], updatedAt: 123 },
    storage,
  });
  const key = "yap:plan:1:spark";
  storage.setItem(key, JSON.stringify({ ...editor.plan, sequence: 2 }));
  const events = t.mock.fn(() => ({ error: "unavailable" }));
  editor.hook.pushEvent = events;
  $("planner-more").matches = () => true;
  $("planner-more").hidePopover = t.mock.fn();
  $("share-build-mobile").click();
  assert.equal($("planner-more").hidePopover.mock.callCount(), 1);
  assert.match($("share-privacy").textContent, /upload/);
  $("publish-build").click();
  assert.match($("share-error").textContent, /changed/);
  assert.equal(events.mock.callCount(), 0);
  storage.setItem(key, JSON.stringify({ ...editor.plan, name: "Changed in another tab" }));
  $("publish-build").click();
  assert.equal(events.mock.callCount(), 0);
  storage.setItem(key, JSON.stringify(editor.plan));
  $("publish-build").click();
  await new Promise(setImmediate);
  const [event, data] = events.mock.calls[0].arguments;
  assert.equal(event, "share");
  assert.equal(data.source, "device");
  assert.deepEqual(data.plan.milestones, [earlier]);
  assert.equal(data.plan.updatedAt, undefined);
  assert.equal(data.plan.draft, undefined);
  assert.match($("share-error").textContent, /Try again/);
  assert.equal($("share-result").hidden, true);
  events.mock.mockImplementationOnce(() => ({ path: "https://external.test/" }));
  $("publish-build").click();
  await new Promise(setImmediate);
  assert.equal($("share-result").hidden, true);
  events.mock.mockImplementationOnce(() => ({ path: sharePath }));
  $("publish-build").click();
  await new Promise(setImmediate);
  assert.equal($("share-result").hidden, false);
  assert.equal($("share-error").textContent, "");
});

test("an older reply cannot label a newer save with a previous link", async (t) => {
  const { $, editor } = await mountPlanner(t);
  const inFlight = pendingReply();
  editor.hook.pushEvent = (event) => (event === "save" ? { sequence: 2 } : inFlight.promise);
  $("share-build").click();
  $("publish-build").click();
  $("share-dialog").dispatchEvent(new Event("close"));
  editor.change({ ...editor.plan, name: "Newer" });
  await new Promise(setImmediate);
  $("share-build").click();
  inFlight.resolve({ path: sharePath });
  await new Promise(setImmediate);
  assert.equal($("share-result").hidden, true);
  assert.equal($("share-url").value, "");
  assert.equal($("publish-build").disabled, false);
});

test("read-only links ignore recovery and cannot save, even through shortcuts or a reconnect", async (t) => {
  const session = tabStorage();
  const key = "yap:interrupted:owner:spark";
  const interrupted = JSON.stringify({ account: true, plan: { id: "spark", name: "Private", sequence: 6 } });
  session.setItem(key, interrupted);
  const { $, editor, click } = await mountPlanner(t, { build: { milestones: [earlier], sequence: 4 }, session, shared: true });
  assert.equal(session.getItem(key), interrupted);
  assert.equal(editor.plan.name, "Spark");
  assert.equal(editor.readOnly, true);
  assert.equal($("save-status").textContent, "Read-only");
  assert.match($("snapshot-label").textContent, /Revision 4/);
  assert.equal($("travel-options").attrs["aria-label"], "Attributes");
  assert.equal($("travel-int").disabled, true);
  assert.equal($("travel-int").attrs["aria-pressed"], undefined);
  const events = t.mock.fn(() => ({ error: "unavailable" }));
  editor.hook.pushEvent = events;
  click("1755", { metaKey: true });
  assert.equal($("node-action").hidden, true);
  assert.match($("node-state").textContent, /Read-only/);
  $("node-action").click();
  assert.equal(editor.change({ ...editor.plan, name: "Renamed" }), false);
  assert.deepEqual(editor.plan.allocated, {});
  assert.equal(editor.changeMilestones([]), false);
  assert.equal(milestone($).remove, undefined);
  assert.equal(milestone($).rename, undefined);
  assert.equal($("compare-tree").hidden, true);
  $("set-1").click();
  assert.equal(editor.set, "1");
  milestone($).open.onclick();
  assert.deepEqual(editor.plan.allocated, earlier.allocated);
  $("use-milestone").click();
  assert.ok(editor.timeline.preview);
  assert.deepEqual(editor.history.current.allocated, {});
  $("return-current").click();
  assert.equal(editor.readOnly, true);
  editor.hook.reconnected();
  assert.equal(editor.unsaved, false);
  assert.equal(events.mock.callCount(), 0);
  $("copy-shared").click();
  $("save-shared").click();
  await new Promise(setImmediate);
  assert.match($("share-error").textContent, /Could not save your copy/);
  assert.equal($("save-status").textContent, "Read-only");
  assert.equal($("save-shared").disabled, false);
  globalThis.location = { assign: t.mock.fn() };
  t.after(() => delete globalThis.location);
  events.mock.mockImplementationOnce(() => ({ id: "copied", sequence: 1 }));
  $("save-shared").click();
  await new Promise(setImmediate);
  const first = events.mock.calls[0].arguments;
  assert.equal(first[0], "copy");
  assert.deepEqual(Object.keys(first[1]), ["copy_id"]);
  assert.match(first[1].copy_id, /^[0-9a-f-]{36}$/);
  assert.deepEqual(events.mock.calls[1].arguments, first);
  assert.deepEqual(location.assign.mock.calls[0].arguments, ["/builds/copied"]);
});

test("a guest copying from a preview gets an independent full build on their device", async (t) => {
  const storage = tabStorage();
  globalThis.localStorage = storage;
  globalThis.location = { assign: t.mock.fn() };
  t.after(() => {
    delete globalThis.localStorage;
    delete globalThis.location;
  });
  const { $, editor } = await mountPlanner(t, { account: false, build: { milestones: [earlier], sequence: 5 }, shared: true, storage });
  editor.hook.pushEvent = t.mock.fn();
  milestone($).open.onclick();
  $("copy-shared-mobile").click();
  assert.match($("share-summary").textContent, /0 points · 1 milestone/);
  $("save-shared").click();
  await new Promise(setImmediate);
  assert.equal(editor.hook.pushEvent.mock.callCount(), 0);
  const id = location.assign.mock.calls[0].arguments[0].split("/").at(-1);
  assert.notEqual(id, editor.plan.id);
  const copy = JSON.parse(storage.getItem(`yap:plan:1:${id}`));
  assert.equal(copy.name, "Spark (copy)");
  assert.deepEqual(copy.allocated, {});
  assert.equal(copy.sequence, 1);
  assert.deepEqual(copy.milestones, [earlier]);
  assert.equal(storage.getItem("yap:plan:1:spark"), null);
});

test("closing the recipient dialog while a save is in flight keeps the user on the shared tree", async (t) => {
  const { $, editor } = await mountPlanner(t, { shared: true });
  const reply = pendingReply();
  globalThis.location = { assign: t.mock.fn() };
  t.after(() => delete globalThis.location);
  editor.hook.pushEvent = () => reply.promise;
  $("copy-shared").click();
  $("save-shared").click();
  $("share-dialog").dispatchEvent(new Event("close"));
  reply.resolve({ id: "finished", sequence: 1 });
  await new Promise(setImmediate);
  assert.equal(location.assign.mock.callCount(), 0);
  assert.match($("announcement").textContent, /My builds/);
  assert.equal($("save-shared").disabled, false);
});

test("milestone actions restore keyboard focus and the title field keeps native editing shortcuts", async (t) => {
  const { $, editor } = await mountPlanner(t);
  const browse = $("browse-milestones");
  browse.focus = t.mock.fn();
  document.querySelector = () => null;
  const press = (field, key, mods = {}) => {
    field.matches = (selector) => field !== browse && selector.includes("input");
    const event = Object.assign(new Event("keydown", { cancelable: true }), { key, ...mods });
    Object.defineProperty(event, "target", { value: field });
    document.dispatchEvent(event);
    return event.defaultPrevented;
  };
  $("add-milestone").click();
  milestone($).rename.onclick();
  assert.equal(press($("milestone-title"), "z", { ctrlKey: true }), false);
  $("milestone-form").key("Escape");
  assert.ok($("milestone-form").hidden);
  $("milestone-picker").hidePopover();
  assert.equal(press($("build-name"), "z", { ctrlKey: true }), false);
  assert.equal(press(browse, "z", { ctrlKey: true }), true);
  assert.equal(editor.plan.milestones, undefined);
  assert.equal(press(browse, "z", { metaKey: true, shiftKey: true }), true);
  assert.equal(editor.plan.milestones[0].title, "0 points");
  editor.search.input.select = t.mock.fn();
  assert.equal(press(browse, "/"), true);
  assert.equal(editor.search.input.select.mock.callCount(), 1);
  editor.search.close();
  milestone($).open.onclick();
  assert.equal(browse.focus.mock.callCount(), 1);
  assert.equal(press(browse, "Escape"), true);
  assert.ok(!editor.readOnly);
  assert.equal(browse.focus.mock.callCount(), 2);
});

test("recovery recognizes the saved head before retrying newer edits including a milestone", async (t) => {
  const session = tabStorage();
  const { $, editor, click } = await mountPlanner(t, { session });
  const { el, recoveryKey } = editor.hook;
  el.isConnected = true;
  const lost = pendingReply();
  let server;
  editor.hook.pushEvent = (_, plan) => {
    server = { ...plan, sequence: plan.sequence + 1 };
    return lost.promise;
  };
  editor.change({ ...editor.plan, name: "First edit" });
  editor.change({ ...editor.plan, name: "Second edit" });
  $("add-milestone").click();
  click("1755", { ctrlKey: true });
  editor.hook.destroyed();
  const recovery = session.getItem(recoveryKey);
  el.dataset.plan = JSON.stringify(server);
  const retry = t.mock.fn((_, plan) => {
    if (server.sequence !== plan.sequence) return { error: "conflict" };
    server = { ...plan, sequence: plan.sequence + 1 };
    return { sequence: server.sequence };
  });
  const next = { ...Planner, el, pushEvent: retry };
  await next.mounted();
  assert.equal(next.editor.plan.milestones[0].title, "0 points");
  assert.equal(next.editor.history.current.name, "Second edit");
  $("retry-save").click();
  await new Promise(setImmediate);
  assert.equal(next.editor.saveState, "saved");
  assert.equal(server.name, "Second edit");
  assert.equal(server.sequence, 3);
  assert.deepEqual(server.milestones[0].allocated, {});
  assert.equal(next.editor.plan.allocated["1755"], true);
  assert.equal(server.allocated["1755"], true);
  next.destroyed();
  // Same sequence, different saved data. Do not silently overwrite it.
  session.setItem(recoveryKey, recovery);
  el.dataset.plan = JSON.stringify({ ...editor.history.current, name: "First edit", sequence: 2 });
  const other = { ...Planner, el, pushEvent: t.mock.fn(() => ({ error: "conflict" })) };
  await other.mounted();
  assert.equal(other.editor.queue.sequence, 1);
  $("retry-save").click();
  await new Promise(setImmediate);
  assert.equal(other.editor.saveState, "conflict");
  assert.equal(other.editor.plan.milestones[0].title, "0 points");
  assert.equal($("save-copy").disabled, false);
  assert.match($("save-error").textContent, /Save a copy/);
  assert.doesNotMatch($("save-error").textContent, /milestone/);
  other.destroyed();
});

test("discard stops queued writes during navigation, but a prevented navigation keeps saving", async (t) => {
  const storage = tabStorage();
  const previous = Object.getOwnPropertyDescriptor(globalThis, "navigator");
  let unlock;
  const request = t.mock.fn(
    (_key, handler) =>
      new Promise((resolve) => {
        unlock = () => resolve(handler());
      }),
  );
  globalThis.localStorage = storage;
  Object.defineProperty(globalThis, "navigator", { configurable: true, value: { locks: { request } } });
  t.after(() => {
    delete globalThis.localStorage;
    if (previous) Object.defineProperty(globalThis, "navigator", previous);
    else delete globalThis.navigator;
  });
  const { $, editor } = await mountPlanner(t, { account: false, storage });
  const key = "yap:plan:1:spark";
  storage.setItem(key, JSON.stringify(editor.plan));
  window.confirm = () => true;
  const navigate = () => window.dispatchEvent(new CustomEvent("phx:before-navigate", { cancelable: true }));
  window.addEventListener("phx:before-navigate", (event) => event.preventDefault(), { once: true });
  editor.change({ ...editor.plan, name: "Keep this" });
  assert.equal(navigate(), false);
  unlock();
  await new Promise(setImmediate);
  const initial = storage.getItem(key);
  assert.equal(JSON.parse(initial).name, "Keep this");
  editor.change({ ...editor.plan, name: "Discard this" });
  $("add-milestone").click();
  assert.equal(editor.queue.pending.length, 2);
  assert.equal(navigate(), true);
  // The pending lock may be granted before the LiveView leave completes.
  unlock();
  await new Promise(setImmediate);
  editor.hook.destroyed();
  assert.equal(storage.getItem(key), initial);
  assert.equal(request.mock.callCount(), 2);
});

test("foreign choices show granted skills and descriptions even when their routes are blocked", async (t) => {
  const { $, editor, tree } = await mountPlanner(t);
  const covenant = tree.nodes.get("18158");
  editor.details.select(covenant);
  assert.match($("node-state").textContent, /different ascendancy/);
  assert.equal($("node-action").hidden, true);
  assert.equal($("node-choices").hidden, false);
  const items = descendants($("node-choices"));
  assert.ok(items.some((part) => part.textContent === "Covenant of Ghorr"));
  assert.ok(items.some((part) => part.dataset?.reference));
  assert.ok(!items.some((part) => part.id?.startsWith("option-")));
});

test("shared choices remain inspectable from a weapon set or milestone, with only the saved effect marked", async (t) => {
  const build = { allocated: { 42416: "59542", 61461: true }, ascendancy: "Ranger1" };
  const entry = { ...build, title: "Act 2" };
  const { $, click, editor } = await mountPlanner(t, { build: { ...build, milestones: [entry] }, character: "Ranger" });
  $("set-1").click();
  for (const preview of [false, true]) {
    if (preview) milestone($).open.onclick();
    click("42416");
    assert.equal($("node-choices").hidden, false);
    assert.equal($("node-action").hidden, true);
    const marked = descendants($("node-choices")).filter((part) => part.attrs?.["aria-current"] === "true");
    assert.equal(marked.length, 1);
    assert.ok(descendants(marked[0]).some((part) => String(part).includes("scaling up with distance")));
    assert.equal(editor.plan.allocated["42416"], "59542");
    $("close-node").click();
  }
});

test("read-only Path Seeker inspection distinguishes the unselected child from the chosen parent effect", async (t) => {
  const build = { allocated: { 12183: true, 16433: "12795" }, ascendancy: "Ranger3" };
  const { $, click } = await mountPlanner(t, { build, character: "Ranger", shared: true });
  click("57253");
  assert.equal($("node-name").textContent, "Path of the Warrior");
  assert.match($("node-state").textContent, /^Unallocated/);
  assert.equal($("node-choices").hidden, true);
  click("16433");
  assert.match($("node-state").textContent, /^Allocated/);
  const marked = descendants($("node-choices")).filter((part) => part.attrs?.["aria-current"] === "true");
  assert.equal(marked.length, 1);
  assert.ok(descendants(marked[0]).some((part) => part.textContent === "Path of the Sorceress"));
  assert.ok(!descendants($("node-choices")).some((part) => part.attrs?.["aria-pressed"]));
});

test("first-line terms in choices are interactive and a repeated skill grant only appears once", async (t) => {
  const { $, editor, tree } = await mountPlanner(t, { ascendancy: "Monk3", character: "Monk" });
  editor.details.select(tree.nodes.get("52395"));
  assert.ok(descendants($("node-choices")).some((part) => part.dataset?.reference === "BlueFlamesOfChayula"));
  optionButton($, "52395", "26283").click();
  assert.ok(descendants($("node-choices")).some((part) => part.dataset?.reference === "BlueFlamesOfChayula"));
  assert.deepEqual(editor.plan.allocated, {});
  editor.details.select(tree.nodes.get("11312"));
  const lines = [...descendants($("node-choices")), ...descendants($("node-effects"))];
  assert.equal(lines.filter((part) => part.textContent === "Into The Shadows").length, 1);
  assert.ok(lines.some((part) => part.dataset?.reference === "Stealth"));
});

test("Warband sockets use one unlocked option for navigation without allocating the placeholder", async (t) => {
  const build = { allocated: { 635: "20051", 5252: true, 42459: true }, ascendancy: "Duelist1" };
  const { $, canvas, click, editor, map, tree } = await mountPlanner(t, { build, character: "Duelist", shared: true });
  assert.equal(map.active.has("5252"), true);
  assert.equal(map.active.has("2714"), false);
  map.camera.resize(780, 390);
  map.camera.zoom(9);
  map.camera.focus(tree.nodes.get("5252"));
  canvas.dispatchEvent(new Event("focus"));
  canvas.key("Enter");
  assert.equal($("node-name").textContent, "Lightning Strikes");
  click("2714");
  assert.match($("node-state").textContent, /^Unallocated/);
  $("close-node").click();
  editor.search.clear();
  canvas.dispatchEvent(new Event("focus"));
  assert.equal(map.focus, "5252");
  click("635");
  const names = $("neighbours").children.map((li) => li.children[0].textContent);
  assert.ok(names.includes("Lightning Strikes · Allocated"));
  assert.equal(names.length, 5);
  $("close-node").click();
  canvas.key("ArrowUp");
  assert.ok(tree.nodes.get(map.focus).requires.some(({ choice }) => choice === "20051"));
});

test("a fully acknowledged recovery record cannot resurface after saving another milestone and reloading again", async (t) => {
  const session = tabStorage();
  const { $, editor } = await mountPlanner(t, { session });
  const { el, recoveryKey } = editor.hook;
  el.isConnected = true;
  let server;
  const save = (_, plan) => {
    server = { ...plan, sequence: plan.sequence + 1 };
    return { sequence: server.sequence };
  };
  editor.hook.pushEvent = (...args) => {
    save(...args);
    return pendingReply().promise;
  };
  editor.change({ ...editor.plan, name: "Saved before disconnect" });
  editor.hook.destroyed();
  assert.ok(session.getItem(recoveryKey));
  el.dataset.plan = JSON.stringify(server);
  const first = { ...Planner, el, pushEvent: save };
  await first.mounted();
  assert.equal(first.editor.saveState, "saved");
  assert.equal(session.getItem(recoveryKey), null);
  $("add-milestone").click();
  await new Promise(setImmediate);
  first.destroyed();
  el.dataset.plan = JSON.stringify(server);
  const second = { ...Planner, el, pushEvent: save };
  await second.mounted();
  assert.equal(second.editor.plan.milestones[0].title, "0 points");
  assert.equal(second.editor.queue.sequence, 3);
  assert.equal(second.editor.unsaved, false);
  second.destroyed();
});

test("a lost shared copy reply can be retried after a LiveView reload only by the same viewer", async (t) => {
  const { $, editor } = await mountPlanner(t, { session: tabStorage(), shared: true });
  const { el } = editor.hook;
  const copies = [];
  let offline = true;
  const pushEvent = (_, { copy_id }) => {
    copies.push(copy_id);
    if (offline) throw new Error("timeout");
    return { id: copy_id, sequence: 1 };
  };
  const submit = async () => {
    $("copy-shared").click();
    $("save-shared").click();
    await new Promise(setImmediate);
  };
  editor.hook.pushEvent = pushEvent;
  await submit();
  editor.hook.destroyed();
  const retry = async (viewer) => {
    el.dataset.userId = viewer;
    const hook = { ...Planner, el, pushEvent };
    await hook.mounted();
    await submit();
    hook.destroyed();
  };
  await retry("other");
  globalThis.location = { assign: t.mock.fn() };
  t.after(() => delete globalThis.location);
  offline = false;
  await retry("owner");
  assert.notEqual(copies[1], copies[0]);
  assert.equal(copies[2], copies[0]);
  // Use fresh controls for the intentional next copy.
  $("save-shared").disabled = false;
  await retry("owner");
  assert.notEqual(copies[3], copies[2]);
  assert.equal(location.assign.mock.callCount(), 2);
});
