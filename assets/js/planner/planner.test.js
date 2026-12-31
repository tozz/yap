import assert from "node:assert/strict";
import { resolveObjectURL } from "node:buffer";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { gunzipSync } from "node:zlib";
import { DialogHook } from "../hooks/dialog.js";
import { Planner } from "../hooks/planner.js";
import { nodeAt } from "./ascendancies.js";
import { Camera } from "./camera.js";
import { showComparison } from "./comparison.js";
import { details } from "./details.js";
import { effectLine, parseEffect, readEffects } from "./effects.js";
import { Renderer, radius } from "./renderer.js";
import { LocalBuilds } from "./saves.js";
import { bindSearch } from "./search.js";
import { makeEdge, validPlan } from "./tree.js";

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

function changeText($) {
  return $("replace-changes")
    .children.map((part) => part.textContent ?? part)
    .join("");
}

class ElementStub extends EventTarget {
  children = [];
  textContent = "";
  style = {
    setProperty(name, value) {
      this[name] = value;
    },
  };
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
  prepend(...items) {
    this.children.unshift(...items);
  }
  contains(child) {
    return this === child || this.children.some((item) => item.contains?.(child));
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
  readEffects(passive, ["Grants Skill: <underline>{Bloodstalker}"], tree.references, tree);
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
          offsetTop: id === "node-panel" ? 497 : 12,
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
  localStorage[key] = JSON.stringify({ ...draft, ...guide, name: "Edited elsewhere", sequence: 2 });
  await button.onclick();
  const copied = hook.pushEvent.mock.calls[0].arguments[1];
  assert.equal(copied.name, "Edited elsewhere (copy)");
  assert.equal(copied.sequence, 2);
  assert.equal(copied.notes, guide.notes);
  assert.deepEqual(copied.milestones, guide.milestones);
  assert.equal(location.assign.mock.callCount(), 1);
  delete localStorage[key];
  await button.onclick();
  assert.equal(hook.pushEvent.mock.callCount(), 1);
  assert.match($("p").textContent, /no longer available/);
});

test("a search preview survives a map resize and returns to the original build view", () => {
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
const treeRevision = "1a72b08b75823aae3110523a81f164a99511e7e7";
const gemRevision = "a81cb43314612d1f577f0ad08f413cc8a6f92f64";
const treeData = fixture(`trees/${treeRevision}.json.gz`);
const choicesData = fixture(`trees/${treeRevision}-choices.json`);
const gemData = fixture(`gems/${gemRevision}.json.gz`);

// Freeze the export as it is parsed. Each mount still loads the choices
// separately and builds its own character, nodes, links and editor state.
function fixture(path) {
  const file = readFileSync(new URL(`../../../priv/${path}`, import.meta.url));
  return JSON.parse(path.endsWith(".gz") ? gunzipSync(file) : file, (_, value) => Object.freeze(value));
}

function rowControl(container, id) {
  for (const child of container.children ?? []) {
    if (child.id === id) return child;
    const found = rowControl(child, id);
    if (found) return found;
  }
}

// Node retains after hooks until the file finishes. Drop the callback
// so the full tree and mock DOM can be collected after each test.
function onTeardown(t, cleanup) {
  t.after(() => {
    const run = cleanup;
    cleanup = undefined;
    return run();
  });
}

async function mountPlanner(
  t,
  {
    id = "spark",
    storage,
    ascendancy = null,
    character = "Sorceress",
    account = true,
    shared = false,
    build = {},
    session,
    extraGems = {},
    gearEvents,
  } = {},
) {
  const $ = detailControls();
  const revision = treeRevision;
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
  el.dataset.gems = JSON.stringify({ "1.0.1": gemRevision });
  if (gearEvents) el.dataset.gear = JSON.stringify({ "1.0.1": gearRevision });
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
  for (const [section, label] of [
    ["tree", "Passive tree"],
    ["skills", "Skills"],
    ["gear", "Gear"],
    ["notes", "Notes"],
  ]) {
    $(`view-${section}`).textContent = label;
  }
  $("milestone-note-template").content = {
    firstElementChild: {
      cloneNode() {
        return Object.assign(new ElementStub(), { querySelector: detailControls() });
      },
    },
  };
  $("gear-view").hidden = true;
  for (const id of ["share-dialog", "export-dialog", "replace-milestone", "gear-picker", "refund"]) driveDialog(t, $(id));
  el.querySelector = (selector) =>
    rowControl($("skill-rows"), selector.slice(1)) ?? rowControl($("gear-slots"), selector.slice(1)) ?? $(selector.slice(1));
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
  const media = new Map();
  const globals = {
    cancelAnimationFrame() {},
    document: Object.assign(new ElementStub(), {
      createElement: () => new ElementStub(),
      fonts: new ElementStub(),
      getAnimations: () => [],
      getElementById: $,
    }),
    Image: ElementStub,
    matchMedia(query) {
      if (!media.has(query)) media.set(query, new ElementStub());
      return media.get(query);
    },
    Option: class extends ElementStub {
      constructor(label, value) {
        super();
        this.textContent = label;
        this.value = value;
      }
    },
    ResizeObserver: class {
      constructor(notify) {
        this.notify = notify;
      }
      disconnect() {}
      observe(element) {
        element.resize = (width) => this.notify([{ contentRect: { width } }]);
      }
    },
    requestAnimationFrame: () => 1,
    window: Object.assign(new ElementStub(), { localStorage: storage, location: { origin: "https://yap.test" }, sessionStorage: session }),
  };
  Object.assign(globalThis, globals);
  $("attribute").replaceChildren(new Option("Strength", "str"), new Option("Dexterity", "dex"), new Option("Intelligence", "int"));
  t.mock.method(globalThis, "fetch", async (url) => ({
    json: async () =>
      url.endsWith("passives.json")
        ? { ...treeData }
        : url.endsWith("choices.json?v=3")
          ? choicesData
          : url === `/gems/${gemRevision}`
            ? gemData
            : (extraGems[url] ?? {}),
    ok: true,
  }));
  const hook = {
    ...Planner,
    el,
    pushEvent: (name, draft) => (name.startsWith("gear_") ? gearEvents(name, draft) : { sequence: draft.sequence + 1 }),
  };
  onTeardown(t, () => {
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

const settle = () => new Promise((resolve) => setImmediate(resolve));
const sparkRow = { id: "SkillGemSpark", set: "all", supports: ["SupportGemAcceleration"] };

function driveDialog(t, dialog) {
  const classes = new Set();
  dialog.classList = { add: (name) => classes.add(name), contains: (name) => classes.has(name), remove: (name) => classes.delete(name) };
  dialog.getAttribute = (key) => dialog.attrs[key];
  dialog.showModal = () => {
    dialog.open = true;
  };
  dialog.close = () => {
    dialog.open = false;
    dialog.dispatchEvent(new Event("close"));
  };
  const driver = { ...DialogHook, el: dialog };
  driver.mounted();
  onTeardown(t, () => driver.destroyed());
}

const gearRevision = "a".repeat(64);
const bow = { item: "type:Bow", stats: ["speed"] };
const uniqueBow = { importance: "essential", interim: bow, item: "unique:214" };
const quiver = { item: "type:Quiver", stats: ["dex", "damage"] };
const optionsByKey = new Map([
  ["type:Bow", { name: "Any Bow", slots: ["main1", "main2", "main3"], stats: { speed: "Attack Speed" } }],
  [
    "unique:214",
    {
      effects: ["Quiver bonus"],
      icon: "/gear/test/icons/item.webp",
      name: "Widowhail",
      slots: ["main1", "main2", "main3"],
      stats: {},
      unique_name: "Widowhail",
    },
  ],
  ["type:Quiver", { name: "Any Quiver", slots: ["off1", "off2", "off3"], stats: { damage: "Lightning damage", dex: "Dexterity" } }],
  ["type:Boots", { name: "Any Boots", slots: ["boots"], stats: { speed: "Movement Speed" } }],
  ["unique:51", { name: "Alpha's Howl", slots: ["helmet"], stats: {}, unique_name: "Alpha's Howl" }],
  ["base:Coat", { name: "Adorned Coat", slots: ["body"], stats: {} }],
  ["base:Cuffs", { name: "Aged Cuffs", slots: ["gloves"], stats: {} }],
  ["type:Ring", { name: "Any Ring", slots: ["ring1", "ring2"], stats: { life: "Maximum Life" } }],
]);

async function gearResponse(name, { items, revision, slot, kind }) {
  const format = (id) => ({ detail: "Item type", effects: [], id, ...optionsByKey.get(id) });
  if (name === "gear_items") return { items: Object.fromEntries(items.map((id) => [id, format(id)])), revision, version: "1.0.1" };
  const page = [...optionsByKey.keys()]
    .map(format)
    .filter((row) => row.slots.includes(slot) && (kind === "all" || (kind === "unique") === row.id.startsWith("unique:")));
  return { items: page, total: page.length };
}

async function openGear(t, options) {
  const instance = await mountPlanner(t, { gearEvents: gearResponse, ...options });
  const { $ } = instance;
  const slot = (key) => rowControl($("gear-slots"), `slot-${key}`);
  const dialog = $("gear-picker");
  document.createElement = (tag) => {
    const control = new ElementStub();
    control.tag = tag;
    control.click = () => control.onclick?.();
    control.focus = () => {
      document.activeElement = control;
    };
    return control;
  };
  $("view-gear").click();
  async function pick(index = 0) {
    await settle();
    const button = $("gear-results").children[index].children[0];
    button.onclick();
    await settle();
    assert.equal($("gear-details").hidden, false);
  }
  return { ...instance, dialog, pick, slot };
}

test("Gear captures targets, ranked priorities and an interim item, compares adjacent milestones, and restores the entire plan", async (t) => {
  const { $, editor, slot, pick, dialog } = await openGear(t, { character: "Ranger" });
  assert.equal($("view-gear").attrs["aria-current"], "page");
  assert.equal($("gear-version").textContent, "Gear · aaaaaaaa");
  assert.equal($("gear-view").hidden, false);
  assert.equal($("passive-map").inert, true);
  assert.equal(slot("main3"), undefined);
  assert.equal(editor.plan.gear_revision, undefined);
  slot("main1").onclick();
  await pick();
  $("target-stat").change("speed");
  assert.equal(editor.plan.gear, undefined);
  $("save-gear").click();
  assert.equal(dialog.open, false);
  assert.deepEqual(editor.plan.gear, { main1: bow });
  assert.equal($("gear-version").textContent, "Gear 1.0.1 · aaaaaaaa");
  assert.equal(editor.plan.gear_revision, gearRevision);
  slot("off1").onclick();
  await pick();
  $("target-stat").change("dex");
  $("target-stat").change("damage");
  $("save-gear").click();
  assert.equal(editor.history.past.length, 2);
  assert.deepEqual(editor.plan.gear.off1, quiver);
  $("add-milestone").click();
  renameMilestone($, 0, "Act 2");
  const act = editor.plan.milestones[0];
  slot("main1").onclick();
  $("change-target").click();
  $("gear-unique").click();
  await pick();
  $("gear-essential").click();
  assert.equal($("keep-interim").hidden, false);
  $("keep-interim").click();
  assert.equal($("interim-stats").children.length, 1);
  $("save-gear").click();
  assert.deepEqual(editor.plan.gear.main1, uniqueBow);
  assert.deepEqual(act.gear.main1, bow);
  assert.equal(slot("main1").dataset.change, "Changed");
  slot("off1").onclick();
  $("target-stats").children[1].children[1].onclick();
  $("save-gear").click();
  assert.deepEqual(editor.plan.gear.off1.stats, ["damage", "dex"]);
  assert.deepEqual(act.gear.off1.stats, ["dex", "damage"]);
  assert.equal(slot("off1").dataset.change, "Changed");
  assert.equal($("gear-status").textContent, "2 changes since Act 2");
  $("add-milestone").click();
  renameMilestone($, 1, "First maps");
  const build = editor.plan;
  assert.equal($("gear-filter").hidden, true);
  milestone($, 0).open.onclick();
  assert.equal(editor.readOnly, true);
  assert.equal(slot("main1").dataset.change, undefined);
  assert.equal(slot("boots"), undefined);
  $("next-milestone").click();
  assert.equal(slot("main1").dataset.change, "Changed");
  slot("main1").onclick();
  assert.equal($("gear-interim").hidden, false);
  assert.equal($("previous-gear").hidden, false);
  assert.match($("previous-gear-title").textContent, /Act 2/);
  assert.equal($("save-gear").hidden, true);
  assert.equal($("target-actions").hidden, true);
  dialog.close();
  $("previous-milestone").click();
  $("use-milestone").click();
  assert.deepEqual(editor.plan.gear, act.gear);
  assert.equal(editor.plan.milestones, build.milestones);
  editor.step(false);
  assert.equal(editor.plan, build);
  milestone($).replace.onclick();
  assert.match(changeText($), /Main hand I · Any Bow → Widowhail/);
  assert.match(changeText($), /Off hand I · Any Quiver · Changes priorities/);
  $("confirm-replace").click();
  assert.deepEqual(editor.plan.milestones[0].gear, build.gear);
  assert.equal(editor.plan.milestones[0].title, "Act 2");
  assert.equal(editor.plan.milestones[1], build.milestones[1]);
  editor.step(false);
  assert.equal(editor.plan, build);
});

test("cleared slots retain the previous target, independent rings and milestone-only pins survive Undo", async (t) => {
  const { $, editor, slot, pick } = await openGear(t);
  for (const key of ["ring1", "ring2", "boots"]) {
    slot(key).onclick();
    await pick();
    if (key === "ring1") $("target-stat").change("life");
    $("save-gear").click();
  }
  assert.deepEqual(editor.plan.gear.ring1.stats, ["life"]);
  assert.deepEqual(editor.plan.gear.ring2.stats, []);
  $("add-milestone").click();
  slot("ring1").onclick();
  $("clear-gear").click();
  assert.equal(slot("ring1").dataset.change, "Cleared");
  assert.ok(slot("ring2"));
  $("gear-filter").click();
  assert.equal(slot("ring2"), undefined);
  slot("ring1").onclick();
  assert.equal($("previous-gear").hidden, false);
  assert.equal($("gear-cleared").hidden, false);
  $("save-gear").click();
  await pick();
  $("save-gear").click();
  assert.deepEqual(editor.plan.gear.ring1.stats, []);
  $("gear-filter").click();
  for (const key of ["ring1", "ring2", "boots"]) {
    slot(key).onclick();
    $("clear-gear").click();
  }
  assert.equal(editor.plan.gear, undefined);
  assert.equal(editor.plan.gear_revision, gearRevision);
  milestone($).remove.onclick();
  assert.equal(editor.plan.gear_revision, undefined);
  editor.step(false);
  assert.equal(editor.plan.gear_revision, gearRevision);
  assert.equal(slot("boots").dataset.change, "Cleared");
});

test("the public Gear review attaches a description only to the exact grant line", async (t) => {
  const grant = "Grants Skill: Level (1-20) Mana Drain";
  const tip = "Mana Drain\nLeech Mana from an enemy";
  const gearEvents = async (name, data) => {
    const reply = await gearResponse(name, data);
    if (name === "gear_items")
      reply.items["unique:208"] = {
        detail: "Wand",
        effect_tips: { [grant]: tip },
        effects: [grant, "Increased spell damage"],
        id: "unique:208",
        name: "Lifesprig",
        slots: ["main1"],
        stats: {},
      };
    return reply;
  };
  const { $, slot } = await openGear(t, {
    build: { gear: { main1: { importance: "essential", item: "unique:208" } }, gear_revision: gearRevision },
    gearEvents,
    shared: true,
  });
  slot("main1").onclick();
  const [, skill, normal] = $("target-effects").children[0].children;
  assert.equal(skill.dataset.gameTip, tip);
  assert.equal(normal.dataset.gameTip, undefined);
});

test("a read-only shared guide loads only pinned item details and recomputes changes after an empty milestone", async (t) => {
  const steps = [
    { allocated: {}, ascendancy: null, gear: { main1: uniqueBow }, title: "First" },
    { allocated: {}, ascendancy: null, title: "Second" },
  ];
  const events = t.mock.fn(gearResponse);
  const { $, editor, slot } = await openGear(t, {
    build: { gear_revision: gearRevision, milestones: steps },
    gearEvents: events,
    shared: true,
  });
  assert.equal(events.mock.callCount(), 1);
  assert.equal(events.mock.calls[0].arguments[0], "gear_items");
  assert.deepEqual(events.mock.calls[0].arguments[1].items, ["unique:214", "type:Bow"]);
  assert.equal(slot("main1"), undefined);
  milestone($, 1).open.onclick();
  assert.equal(slot("main1").dataset.change, "Cleared");
  slot("main1").onclick();
  assert.equal($("previous-gear").hidden, false);
  assert.equal($("save-gear").hidden, true);
  $("gear-picker").close();
  $("previous-milestone").click();
  assert.equal(slot("main1").dataset.change, undefined);
  slot("main1").onclick();
  assert.equal($("gear-interim").hidden, false);
  assert.equal($("clear-gear").hidden, true);
  assert.equal(editor.queue, null);
  $("export-build-mobile").click();
  const file = JSON.parse(await resolveObjectURL($("export-download").href).text());
  assert.deepEqual(file.inventory_slots, [
    {
      additional_text: "Widowhail · Essential\n\nUntil then · Any Bow\n1. Attack Speed",
      inventory_id: "Weapon1",
      unique_name: "Widowhail",
    },
  ]);
  assert.equal(events.mock.callCount(), 1);
});

test("native downloads include only the selected snapshot's full gear even with Changes only active", async (t) => {
  const helmet = { importance: "upgrade", item: "unique:51" };
  const act3 = { allocated: { 4739: true }, ascendancy: null, title: "Act 3" };
  const act4 = { ...act3, gear: { helmet }, notes: "Private instructions", title: "Act 4" };
  const gear = { body: { item: "base:Coat", stats: [] }, gloves: { item: "base:Cuffs", stats: [] }, helmet };
  const last = { ...act3, gear, title: "48 points" };
  const build = { gear, gear_revision: gearRevision, milestones: [act3, act4, last] };
  const { $, editor, slot } = await openGear(t, { build });
  const original = editor.plan;
  const link = $("export-download");
  const read = async () => JSON.parse(await resolveObjectURL(link.href).text());
  milestone($, 2).open.onclick();
  const preview = editor.timeline.preview;
  $("gear-filter").click();
  assert.equal(slot("helmet"), undefined);
  $("export-build").click();
  assert.match($("export-summary").textContent, /3 gear targets/);
  assert.equal($("export-gear").hidden, false);
  assert.equal($("export-gear-list").children.length, 3);
  assert.deepEqual(
    (await read()).inventory_slots.map((e) => e.inventory_id),
    ["Helm1", "BodyArmour1", "Gloves1"],
  );
  const url = link.href;
  $("export-snapshot").change("1");
  assert.equal(resolveObjectURL(url), undefined);
  assert.match($("export-version").textContent, /Gear 1.0.1 \(aaaaaaaa\)/);
  assert.equal($("export-gear-list").children.length, 1);
  assert.deepEqual(
    $("export-gear-list").children[0].children.map((el) => el.textContent),
    ["Helmet", "Alpha's Howl · Upgrade"],
  );
  const act4File = await read();
  assert.equal(act4File.description, undefined);
  $("export-gear").open = true;
  includeNotes($, "export", true);
  assert.equal($("export-gear").open, true);
  assert.equal((await read()).description, act4.notes);
  assert.deepEqual((await read()).inventory_slots, act4File.inventory_slots);
  assert.deepEqual(act4File.inventory_slots, [
    { additional_text: "Alpha's Howl · Upgrade", inventory_id: "Helm1", unique_name: "Alpha's Howl" },
  ]);
  $("export-snapshot").change("0");
  assert.equal($("export-gear").hidden, true);
  assert.equal($("export-gear-list").children.length, 0);
  assert.doesNotMatch($("export-version").textContent, /Gear/);
  assert.equal((await read()).inventory_slots, undefined);
  assert.equal(editor.history.current, original);
  assert.equal(editor.timeline.preview, preview);
});

test("live Gear updates preserve the download, variant warning and open review, without affecting earlier snapshots", async (t) => {
  const build = {
    gear: { main1: uniqueBow },
    gear_revision: gearRevision,
    milestones: [{ allocated: { 4739: true }, ascendancy: null, title: "Early" }],
  };
  const { $, editor, tree } = await openGear(t, { build });
  tree.equipment.items.set("unique:214", { name: "Guiding Palm", slots: ["main1"], stats: {}, variant: "Variant 2" });
  $("export-build").click();
  const url = $("export-download").href;
  assert.ok(url);
  assert.equal($("export-warning").hidden, true);
  assert.equal($("export-variants").hidden, false);
  assert.match($("export-variants").textContent, /Main hand I · Guiding Palm \(Variant 2\)/);
  $("export-gear").open = true;
  editor.hook.el.dataset.gear = JSON.stringify({ "1.0.1": "b".repeat(64) });
  editor.hook.updated();
  assert.match($("export-warning").textContent, /newer Gear/);
  assert.equal($("export-gear").open, true);
  assert.equal($("export-download").href, url);
  assert.equal($("export-variants").hidden, false);
  $("export-snapshot").change("0");
  assert.equal($("export-warning").hidden, true);
  assert.equal($("export-variants").hidden, true);
  assert.equal($("export-gear").open, false);
});

test("using Act 4 never compares its helmet to the gloves and coat added at 48 points", async (t) => {
  const helmet = { importance: "upgrade", item: "unique:51" };
  const body = { item: "base:Coat", stats: [] };
  const gloves = { item: "base:Cuffs", stats: [] };
  const act3 = { allocated: {}, ascendancy: null, title: "Act 3" };
  const act4 = { ...act3, gear: { helmet }, title: "Act 4" };
  const last = { ...act3, gear: { body, gloves, helmet }, title: "48 points" };
  const build = { gear: last.gear, gear_revision: gearRevision, milestones: [act3, act4, last] };
  const { $, editor, slot, tree } = await openGear(t, { build });
  milestone($, 1).open.onclick();
  assert.equal(slot("helmet").dataset.change, "New");
  assert.equal(slot("gloves"), undefined);
  $("next-milestone").click();
  assert.equal(slot("gloves").dataset.change, "New");
  assert.equal(slot("body").dataset.change, "New");
  $("previous-milestone").click();
  $("use-milestone").click();
  assert.equal(editor.readOnly, false);
  assert.deepEqual(editor.plan.gear, act4.gear);
  assert.equal(slot("gloves").dataset.change, undefined);
  assert.equal(slot("body").dataset.change, undefined);
  assert.equal($("gear-status").textContent, "No changes since Act 4");
  editor.step(false);
  assert.equal($("gear-status").textContent, "No changes since 48 points");
  editor.step(true);
  slot("helmet").onclick();
  $("clear-gear").click();
  assert.equal(slot("helmet").dataset.change, "Cleared");
  assert.equal(slot("gloves").dataset.change, undefined);
  assert.equal($("gear-status").textContent, "1 change since Act 4");
  const earlier = editor.plan;
  assert.equal(validPlan(tree, earlier), true);
  assert.equal(earlier.gear_baseline, 2);
  assert.deepEqual(earlier.milestones[2].gear.gloves, gloves);
  $("add-milestone").click();
  assert.equal(editor.plan.gear_baseline, undefined);
  assert.equal($("gear-status").textContent, "No changes since 0 points");
  editor.step(false);
  milestone($, 0).remove.onclick();
  assert.equal(editor.plan.gear_baseline, 1);
  assert.equal($("gear-status").textContent, "1 change since Act 4");
  milestone($, 0).remove.onclick();
  assert.equal(slot("gloves").dataset.change, undefined);
  assert.equal(editor.plan.gear_baseline, 0);
  editor.step(false);
  renameMilestone($, 0, "Later");
  assert.equal($("gear-status").textContent, "1 change since Later");
  milestone($, 1).open.onclick();
  assert.equal(slot("gloves").dataset.change, "New");
  $("use-milestone").click();
  assert.equal(editor.plan.gear_baseline, 2);
  assert.equal($("gear-status").textContent, "No changes since 48 points");
  milestone($, 1).up.onclick();
  assert.equal(editor.plan.gear_baseline, 1);
  assert.equal($("gear-status").textContent, "No changes since 48 points");
});

test("the earlier comparison survives applying and editing a milestone before the first gear target", async (t) => {
  const steps = ["Act 4", "48 points"].map((title) => ({ allocated: {}, ascendancy: null, title }));
  const { $, editor, slot, pick } = await openGear(t, { build: { milestones: steps } });
  milestone($, 0).open.onclick();
  $("use-milestone").click();
  assert.equal(editor.plan.gear_revision, undefined);
  assert.equal($("gear-status").textContent, "No changes since Act 4");
  slot("boots").onclick();
  await pick();
  $("save-gear").click();
  assert.equal($("gear-status").textContent, "1 change since Act 4");
  slot("boots").onclick();
  $("clear-gear").click();
  assert.equal(editor.plan.gear_revision, undefined);
  assert.equal($("gear-status").textContent, "No changes since Act 4");
  editor.step(false);
  milestone($, 0).replace.onclick();
  $("confirm-replace").click();
  assert.equal($("gear-status").textContent, "No changes since Act 4");
  assert.equal(slot("boots").dataset.change, undefined);
});

test("duplicate milestone titles identify the previous Gear snapshot by its position", async (t) => {
  const steps = [bow, uniqueBow].map((main1) => ({ allocated: {}, ascendancy: null, gear: { main1 }, title: "0 points" }));
  const build = { gear: { main1: bow }, gear_revision: gearRevision, milestones: steps };
  const { $, dialog, slot } = await openGear(t, { build });
  assert.equal($("gear-status").textContent, "1 change since 2. 0 points");
  slot("main1").onclick();
  assert.equal($("previous-gear-title").textContent, "Previously · 2. 0 points");
  dialog.close();
  milestone($, 1).open.onclick();
  assert.equal($("gear-status").textContent, "1 change since 1. 0 points");
  slot("main1").onclick();
  assert.equal($("previous-gear-title").textContent, "Previously · 1. 0 points");
});

test("comparison labels remain distinct when a title itself looks like a numbered milestone", async (t) => {
  const steps = ["Act 1", "Act 1", "1. Act 1"].map((title) => ({ allocated: {}, ascendancy: null, gear: { main1: bow }, title }));
  const { $ } = await openGear(t, { build: { gear_revision: gearRevision, milestones: steps } });
  assert.equal($("gear-status").textContent, "1 change since 3. 1. Act 1");
  milestone($, 1).open.onclick();
  assert.equal($("gear-status").textContent, "No changes since 1. Act 1");
});

test("immediate Enter in Gear waits for the current search and cancels when the user types again or moves on", async (t) => {
  const waiting = new Map(),
    picks = [];
  const gearEvents = async (name, data) => {
    if (name === "gear_items") {
      picks.push(...data.items);
      return gearResponse(name, data);
    }
    const reply = Promise.withResolvers();
    waiting.set(data.query, reply);
    return reply.promise;
  };
  const { $, slot } = await openGear(t, { gearEvents });
  const input = $("gear-query");
  input.focus = () => {
    document.activeElement = input;
  };
  slot("main1").onclick();
  const search = (text, key) => {
    input.value = text;
    input.dispatchEvent(new Event("input"));
    input.key(key);
    assert.ok(waiting.has(text));
  };
  const results = { items: [{ detail: "Any base", id: "type:Bow", name: "Any Bow" }], total: 1 };
  search("bow", "Enter");
  search("any", "ArrowDown");
  waiting.get("bow").resolve(results);
  waiting.get("any").resolve(results);
  await settle();
  assert.equal(document.activeElement, $("gear-results").children[0].children[0]);
  input.focus();
  search("any b", "Enter");
  input.dispatchEvent(new Event("blur"));
  input.focus();
  waiting.get("any b").resolve(results);
  await settle();
  assert.deepEqual(picks, []);
  search("any bow", "Enter");
  input.key("Enter");
  waiting.get("any bow").resolve(results);
  await settle();
  assert.deepEqual(picks, ["type:Bow"]);
  assert.equal($("gear-details").hidden, false);
});

test("Show more respects focus moving back to the Gear search before the next page arrives", async (t) => {
  const slow = pendingReply();
  const item = { detail: "Any base", id: "type:Bow", name: "Any Bow" };
  const gearEvents = async (_, { offset }) => (offset ? slow.promise : { items: [item], total: 2 });
  const { $, slot } = await openGear(t, { gearEvents });
  slot("main1").onclick();
  await settle();
  $("gear-more").click();
  document.activeElement = $("gear-query");
  slow.resolve({ items: [{ ...item, id: "unique:214", name: "Widowhail" }], total: 2 });
  await settle();
  assert.equal($("gear-results").children.length, 2);
  assert.equal(document.activeElement.id, "gear-query");
});

test("a failed selection during Show more keeps the next page reachable and ignores stale pages", async (t) => {
  const slow = Promise.withResolvers();
  let page = 0;
  const gearEvents = async (name, data) => {
    if (name === "gear_items") return { error: "unavailable" };
    const item = { detail: "Any base", id: "type:Bow", name: "Any Bow" };
    if (!data.offset) return { items: [item], total: 2 };
    if (++page === 1) return slow.promise;
    return { items: [{ ...item, id: "unique:214", name: "Widowhail" }], total: 2 };
  };
  const { $, slot } = await openGear(t, { gearEvents });
  slot("main1").onclick();
  await settle();
  $("gear-more").click();
  $("gear-results").children[0].children[0].onclick();
  await settle();
  slow.resolve({ items: [], total: 1 });
  await settle();
  assert.equal($("gear-retry").hidden, false);
  assert.match($("gear-search-message").textContent, /load that item/);
  assert.equal($("gear-more").hidden, false);
  $("gear-more").click();
  await settle();
  assert.equal($("gear-results").children.length, 2);
  assert.equal($("gear-search-message").textContent, "");
  assert.equal($("gear-retry").hidden, true);
  assert.equal($("gear-more").hidden, true);
  assert.equal(document.activeElement.id, "gear-result-1");
});

test("stale searches, late selections and closing animations cannot commit a gear draft", async (t) => {
  const deferred = Promise.withResolvers();
  let selected = false;
  const gearEvents = async (name, data) => {
    if (name === "gear_search" && data.kind === "all") return deferred.promise;
    if (name === "gear_items" && !selected) return { error: "unavailable" };
    return gearResponse(name, data);
  };
  const { $, dialog, editor, slot } = await openGear(t, { gearEvents });
  slot("main1").onclick();
  $("gear-unique").click();
  await settle();
  deferred.resolve({ items: [], total: 0 });
  await settle();
  assert.equal($("gear-results").children.length, 1);
  $("gear-results").children[0].children[0].onclick();
  await settle();
  assert.equal($("gear-retry").hidden, false);
  assert.equal(editor.plan.gear_revision, undefined);
  selected = true;
  $("gear-retry").onclick();
  await settle();
  assert.equal($("gear-details").hidden, false);
  dialog.classList.add("closing");
  $("save-gear").click();
  assert.equal(editor.plan.gear, undefined);
  dialog.classList.remove("closing");
  dialog.close();
  assert.equal(editor.history.past.length, 0);
});

test("clearing a whole set on Use and refunding Manifold Master both require review and undo as a single edit", async (t) => {
  const build = {
    allocated: { 34463: true, 50042: true },
    ascendancy: "Duelist1",
    gear: { main3: uniqueBow, off3: quiver },
    gear_revision: gearRevision,
    milestones: [{ allocated: {}, ascendancy: null, title: "Early" }],
  };
  const { $, editor, slot, click } = await openGear(t, { build, character: "Duelist" });
  assert.ok(slot("main3"));
  assert.equal(slot("off3").dataset.change, "New");
  milestone($).open.onclick();
  $("use-milestone").click();
  assert.equal($("replace-milestone").open, true);
  assert.match(changeText($), /Main hand III · Clears Widowhail/);
  assert.match(changeText($), /Off hand III · Clears Any Quiver/);
  const exit = pendingReply();
  const review = $("replace-milestone");
  document.getAnimations = () => [{ effect: { target: review }, finished: exit.promise }];
  $("confirm-replace").click();
  assert.equal(review.open, true);
  assert.doesNotMatch($("announcement").textContent, /Using Early/);
  exit.resolve();
  await settle();
  assert.equal(review.open, false);
  assert.match($("announcement").textContent, /Using Early.*Undo/);
  document.getAnimations = () => [];
  assert.equal(editor.plan.gear, undefined);
  assert.equal(editor.plan.gear_revision, undefined);
  editor.step(false);
  assert.ok(slot("off3"));
  $("add-milestone").click();
  $("view-tree").click();
  click("50042", { metaKey: true });
  assert.equal($("refund").open, true);
  assert.deepEqual(editor.plan.gear, build.gear);
  assert.match($("refund-summary").textContent, /clear these gear targets/);
  assert.deepEqual(
    $("refund-nodes").children.map((x) => x.textContent),
    ["Main hand III · Widowhail", "Off hand III · Any Quiver"],
  );
  $("confirm-refund").click();
  assert.equal(editor.plan.gear, undefined);
  assert.equal(editor.plan.gear_revision, gearRevision);
  $("view-gear").click();
  assert.equal(slot("main3").dataset.change, "Cleared");
  slot("main3").onclick();
  assert.equal($("save-gear").hidden, true);
  $("gear-picker").close();
  editor.step(false);
  assert.deepEqual(editor.plan.gear, build.gear);
  assert.equal(editor.plan.allocated["50042"], true);
});

test("clearing the final filtered target reveals its row when focus returns to the full list", async (t) => {
  const build = {
    gear: { ring2: { item: "type:Ring", stats: [] } },
    gear_revision: gearRevision,
    milestones: [{ allocated: {}, ascendancy: null, title: "Act 2" }],
  };
  const { $, slot } = await openGear(t, { build });
  $("gear-filter").click();
  assert.equal(slot("main1"), undefined);
  slot("ring2").onclick();
  const make = document.createElement;
  document.createElement = (tag) => {
    const node = make(tag);
    const focus = node.focus;
    node.focus = (options) => {
      focus();
      node.prevented = !!options?.preventScroll;
    };
    return node;
  };
  $("clear-gear").click();
  assert.ok(slot("main1"));
  assert.equal(document.activeElement, slot("ring2"));
  assert.equal(slot("ring2").prevented, false);
});

test("refreshing a catalogue keeps the pinned revision for Undo, refusal to switch pins, and a new-copy upgrade", async (t) => {
  const build = { gear: { main1: uniqueBow }, gear_revision: gearRevision };
  const { $, slot, editor, tree } = await openGear(t, { build });
  const next = "b".repeat(64);
  editor.hook.el.dataset.gear = JSON.stringify({ "1.0.1": next });
  editor.hook.updated();
  assert.equal(tree.equipment.revision, gearRevision);
  assert.equal($("compare-tree").hidden, false);
  slot("main1").onclick();
  $("clear-gear").click();
  assert.equal(editor.plan.gear_revision, undefined);
  editor.hook.updated();
  assert.equal(tree.equipment.revision, gearRevision);
  editor.step(false);
  assert.deepEqual(editor.plan.gear, build.gear);
  driveDialog(t, $("upgrade"));
  await editor.upgrade();
  assert.equal(editor.candidate.gear_revision, next);
  assert.equal($("apply-upgrade").disabled, false);
  assert.deepEqual(editor.candidate.gear, build.gear);
  assert.equal(editor.plan.gear_revision, gearRevision);
});

test("a gear-only change to interim priorities can be undone and the closed dialog never writes queued edits", async (t) => {
  const build = {
    gear: { main1: uniqueBow },
    gear_revision: gearRevision,
    milestones: [{ allocated: {}, ascendancy: null, gear: { main1: uniqueBow }, title: "Intro" }],
  };
  const { $, slot, editor } = await openGear(t, { build });
  slot("main1").onclick();
  $("interim-stats").children[0].children[3].onclick();
  $("save-gear").click();
  assert.deepEqual(editor.plan.gear.main1.interim.stats, []);
  assert.deepEqual(editor.plan.milestones[0].gear.main1, uniqueBow);
  assert.equal(slot("main1").dataset.change, "Changed");
  assert.equal(milestone($).replace.disabled, false);
  milestone($).replace.onclick();
  assert.match(changeText($), /Changes interim item/);
  $("replace-milestone").close();
  editor.step(false);
  assert.equal(slot("main1").dataset.change, undefined);
  assert.equal(milestone($).replace.disabled, true);
});

async function openSkills(t, options) {
  const instance = await mountPlanner(t, options);
  const { $ } = instance;
  const dialog = $("gem-picker");
  driveDialog(t, dialog);
  document.createElement = (tag) => {
    const control = new ElementStub();
    control.tag = tag;
    control.focus = () => {
      document.activeElement = control;
    };
    return control;
  };
  const find = (id) => rowControl($("skill-rows"), id);
  $("skill-start").append($("starter-gems"), $("browse-gems"));
  for (const id of ["gem-query", "browse-gems", "add-skill"]) {
    $(id).focus = () => {
      document.activeElement = $(id);
    };
  }
  const search = (value) => {
    const input = $("gem-query");
    input.value = value;
    input.dispatchEvent(new Event("input"));
    return input;
  };
  $("view-skills").click();
  await settle();
  return { ...instance, dialog, find, search };
}

test("the gem picker shows one tier for untagged supports and still marks the linked gem", async (t) => {
  const { $, find, search } = await openSkills(t, { build: { gem_revision: gemRevision, skills: [sparkRow] } });
  find("support-0-0").onclick();
  const list = $("gem-results");
  assert.ok(descendants(list).some((entry) => entry.textContent === "Linked"));
  search("Efficiency II");
  const option = list.children.find((row) => descendants(row).some((entry) => entry.textContent === "Efficiency II"));
  assert.ok(option);
  const text = descendants(option)
    .map((entry) => entry.textContent)
    .join(" ");
  assert.equal(text.match(/Tier 4/g)?.length, 1);
});

test("sockets, result rows and previews use local art and a failed image keeps the link usable", async (t) => {
  const { $, find, editor } = await openSkills(t, { build: { gem_revision: gemRevision, skills: [sparkRow] } });
  const picture = (element, key) => {
    const icon = element.children[0];
    const img = icon.children[0];
    assert.equal(icon.attrs["aria-hidden"], "true");
    assert.equal(img.tag, "img");
    assert.equal(img.alt, "");
    assert.equal(img.loading, "lazy");
    assert.equal(img.src, `/gems/${gemRevision}/icons/${key}.webp`);
    return img;
  };
  picture(find("skill-0"), sparkRow.id);
  const socket = find("support-0-0");
  picture(socket, sparkRow.supports[0]).onerror();
  assert.equal(socket.children[0].textContent, "PA");
  assert.match(socket.attrs["aria-label"], /Projectile Acceleration/);
  socket.onclick();
  picture($("gem-preview"), sparkRow.supports[0]);
  const selected = $("gem-results").children.find((option) => option.attrs["aria-selected"] === "true");
  picture(selected, sparkRow.supports[0]);
  const failed = socket.children[0];
  assert.equal(failed.dataset.missing, sparkRow.supports[0]);
  failed.replaceWith = (icon) => {
    socket.children[0] = icon;
  };
  $("workspace").querySelectorAll = (selector) => (selector === ".gem-icon[data-missing]" ? [failed] : []);
  window.dispatchEvent(new CustomEvent("phx:gem-icons", { detail: { revision: "a".repeat(40) } }));
  assert.equal(socket.children[0], failed);
  window.dispatchEvent(new CustomEvent("phx:gem-icons", { detail: { revision: gemRevision } }));
  assert.notEqual(socket.children[0], failed);
  picture(socket, sparkRow.supports[0]);
  assert.equal(selected.attrs["aria-selected"], "true");
  assert.equal($("gem-picker").open, true);
  assert.deepEqual(editor.plan.skills, [sparkRow]);
});

test("artwork published during an outstanding request retries a late error just once", async (t) => {
  const { $, find } = await openSkills(t, { build: { gem_revision: gemRevision, skills: [sparkRow] } });
  const socket = find("support-0-0");
  const original = socket.children[0];
  const image = original.children[0];
  image.naturalWidth = 0;
  original.replaceWith = (replacement) => {
    socket.children[0] = replacement;
  };
  $("workspace").querySelectorAll = (selector) => (selector === ".gem-icon img" ? [image] : []);
  window.dispatchEvent(new CustomEvent("phx:gem-icons", { detail: { revision: gemRevision } }));
  assert.equal(socket.children[0], original);
  image.onerror();
  const retry = socket.children[0];
  assert.notEqual(retry, original);
  assert.equal(retry.children[0].src, image.src);
  retry.children[0].onerror();
  assert.equal(retry.textContent, "PA");
});

test("reconnecting the planner or returning to Skills retries artwork after a missed notification", async (t) => {
  const { $, find, editor } = await openSkills(t, { build: { gem_revision: gemRevision, skills: [sparkRow] } });
  const socket = find("support-0-0");
  const failed = socket.children[0];
  failed.children[0].onerror();
  failed.replaceWith = (icon) => {
    socket.children[0] = icon;
  };
  $("workspace").querySelectorAll = (selector) => (selector === ".gem-icon[data-missing]" ? [failed] : []);
  $("view-tree").click();
  $("view-skills").click();
  assert.notEqual(socket.children[0], failed);
  assert.equal(socket.children[0].children[0].src, `/gems/${gemRevision}/icons/${sparkRow.supports[0]}.webp`);
  socket.children[0] = failed;
  editor.hook.reconnected();
  assert.notEqual(socket.children[0], failed);
});

test("Enter links the exact support name ahead of other token matches", async (t) => {
  const { $, editor, find, search } = await openSkills(t);
  $("browse-gems").click();
  search("Flicker Strike").key("Enter");
  find("support-0-0").onclick();
  search("  rage   I  ").key("Enter");
  assert.deepEqual(editor.plan.skills[0].supports, ["SupportGemRage"]);
});

test("Blink stays active across all weapon sets when added from a single set", async (t) => {
  const { $, editor, find, search } = await openSkills(t);
  editor.set = "2";
  $("browse-gems").click();
  const input = search("Blink");
  assert.ok($("gem-preview").children.some((el) => el.textContent === "Must be active in all weapon sets."));
  input.key("Enter");
  assert.deepEqual(editor.plan.skills, [{ id: "SkillGemBlink", set: "all", supports: [] }]);
  assert.equal(find("weapon-0-2"), undefined);
  $("add-skill").click();
  search("Spark").key("Enter");
  assert.equal(editor.plan.skills[1].set, "2");
});

test("the Skills picker links and replaces compatible supports and preserves the camera", async (t) => {
  const { $, editor, dialog, find, search, map } = await openSkills(t);
  const camera = map.camera.view();
  assert.equal($("skills-view").hidden, false);
  assert.equal($("passive-map").inert, true);
  assert.equal($("view-skills").attrs["aria-current"], "page");
  assert.ok($("starter-gems").children.some((li) => li.children[0].title === "Add Spark"));
  assert.equal(editor.plan.gem_revision, undefined);
  $("browse-gems").click();
  assert.ok(dialog.open);
  $("filter-spirit").click();
  assert.equal($("gem-results").children.length, 60);
  $("filter-skill").click();
  search("zzzzzzzz").key("Enter");
  assert.ok(dialog.open);
  assert.ok($("choose-gem").disabled);
  search("Spark").key("Enter");
  assert.equal(dialog.open, false);
  assert.equal(editor.plan.gem_revision, gemRevision);
  assert.equal(editor.plan.skills[0].id, sparkRow.id);
  find("support-0-4").onclick();
  $("filter-recommended").click();
  search("Aftershock");
  assert.equal($("gem-results").children.length, 0);
  search("Projectile Acceleration").key("Enter");
  assert.deepEqual(editor.plan.skills, [sparkRow]);
  assert.equal(document.activeElement.id, "support-0-0");
  find("support-0-0").onclick();
  assert.ok($("choose-gem").disabled);
  search("Rapid Casting I").key("Enter");
  assert.deepEqual(editor.plan.skills[0].supports, ["SupportGemArcaneTempo"]);
  find("support-0-1").onclick();
  search("Rapid Casting II");
  assert.equal($("gem-results").children.length, 0);
  dialog.dispatchEvent(new Event("cancel"));
  find("support-0-0").onclick();
  $("remove-support").click();
  assert.deepEqual(editor.plan.skills[0].supports, []);
  editor.step(false);
  assert.deepEqual(editor.plan.skills[0].supports, ["SupportGemArcaneTempo"]);
  assert.equal(document.activeElement, find("support-0-0"));
  $("view-tree").click();
  assert.equal($("skills-view").hidden, true);
  assert.equal($("passive-map").inert, false);
  assert.deepEqual(map.camera.view(), camera);
});

test("undo and redo of the first row keep focus on a visible Skills control", async (t) => {
  const { $, editor, find, search } = await openSkills(t);
  $("browse-gems").click();
  search("Spark").key("Enter");
  assert.equal(document.activeElement, find("support-0-0"));
  editor.step(false);
  assert.equal(document.activeElement, $("browse-gems"));
  editor.step(true);
  assert.equal(document.activeElement, find("skill-0"));
  $("add-skill").focus();
  editor.step(false);
  assert.equal(document.activeElement, $("browse-gems"));
});

test("a mouse selection preserves arrow key navigation in the gem combobox", async (t) => {
  const { $, find } = await openSkills(t, { build: { gem_revision: gemRevision, skills: [sparkRow] } });
  find("support-0-0").onclick();
  const list = $("gem-results");
  const input = $("gem-query");
  assert.equal(document.activeElement, input);
  const mouse = new Event("mousedown", { cancelable: true });
  list.dispatchEvent(mouse);
  assert.ok(mouse.defaultPrevented);
  list.children[1].onclick();
  input.key("ArrowDown");
  assert.equal(input.attrs["aria-activedescendant"], list.children[2].id);
});

test("support filters only offer groups with compatible gems", async (t) => {
  const { $, dialog, find, search } = await openSkills(t);
  $("browse-gems").click();
  search("Bind Spectre").key("Enter");
  find("support-0-0").onclick();
  assert.ok($("gem-results").children.length > 0);
  assert.equal($("filter-recommended").hidden, true);
  dialog.dispatchEvent(new Event("cancel"));
  $("add-skill").click();
  search("Spark").key("Enter");
  find("support-1-0").onclick();
  assert.equal($("filter-recommended").hidden, false);
  $("filter-recommended").click();
  assert.match($("gem-count").textContent, /^[1-9]\d* suggested$/);
  search("Aftershock");
  assert.equal($("gem-count").textContent, "0 matches");
});

test("reopening and resizing the picker keeps the selected gem visible", async (t) => {
  const { $, dialog, find } = await openSkills(t, { build: { gem_revision: gemRevision, skills: [sparkRow] } });
  find("support-0-0").onclick();
  const list = $("gem-results");
  const preview = $("gem-preview");
  // Browsers ignore scrollTop assignments on descendants of closed dialogs.
  for (const control of [list, preview]) {
    let offset = 1000;
    Object.defineProperty(control, "scrollTop", {
      get: () => offset,
      set(value) {
        if (dialog.open) offset = value;
      },
    });
  }
  dialog.dispatchEvent(new Event("cancel"));
  await settle();
  $("add-skill").click();
  assert.equal(list.scrollTop, 0);
  assert.equal(preview.scrollTop, 0);
  const first = list.children[0];
  assert.equal(first.attrs["aria-selected"], "true");
  first.scrollIntoView = t.mock.fn();
  window.dispatchEvent(new Event("resize"));
  assert.equal(first.scrollIntoView.mock.callCount(), 1);
  assert.equal(first.scrollIntoView.mock.calls[0].arguments[0].container, "nearest");
});

test("the picker flags player-only wording when a minion alone meets the support requirements", async (t) => {
  const build = {
    gem_revision: gemRevision,
    skills: ["SkillGemSkeletalBrute", "SkillGemBoneshatter", "SkillGemSkeletalCleric"].map((id) => ({ id, set: "all", supports: [] })),
  };
  const { $, dialog, find, search } = await openSkills(t, { build });
  for (const [index, name, warn] of [
    [0, "Stunforged", true],
    [1, "Stunforged", false],
    [2, "Uhtred's Constellation", true],
  ]) {
    find(`support-${index}-0`).onclick();
    search(name);
    const preview = $("gem-preview");
    assert.equal(preview.children[1].textContent, name);
    assert.equal(
      preview.children.some((el) => el.textContent.includes("Only the minion matches")),
      warn,
    );
    dialog.dispatchEvent(new Event("cancel"));
    await settle();
  }
});

test("the closing picker ignores activation and exposes dependency errors without switching the replacement", async (t) => {
  const build = {
    gem_revision: gemRevision,
    skills: [{ id: "SkillGemEarthquake", set: "all", supports: ["SupportGemHourglass", "SupportGemUhtredsRite"] }],
  };
  const { $, editor, dialog, find, search } = await openSkills(t, { build });
  find("support-0-0").onclick();
  const query = search("Expanse");
  $("remove-support").click();
  const preview = $("gem-preview");
  assert.equal(preview.children[0].attrs.role, "alert");
  assert.equal(preview.children.find((el) => el.tag === "h3").textContent, "Expanse");
  assert.deepEqual(editor.plan.skills, build.skills);
  const exit = pendingReply();
  document.getAnimations = () => [{ effect: { target: dialog }, finished: exit.promise }];
  dialog.dispatchEvent(new Event("cancel"));
  assert.ok(dialog.classList.contains("closing"));
  query.key("Enter");
  $("gem-results").children[0].onclick();
  $("choose-gem").click();
  assert.deepEqual(editor.plan.skills, build.skills);
  exit.resolve();
  await settle();
  assert.equal(dialog.open, false);
  document.getAnimations = () => [];
  find("support-0-0").onclick();
  search("Expanse").key("Enter");
  assert.equal(editor.tree.catalogue.gems.get(editor.plan.skills[0].supports[0]).name, "Expanse");
});

test("skills, ordered links and weapon assignments follow each milestone, the last skill releases its pin", async (t) => {
  const { $, editor, find, search } = await openSkills(t);
  $("add-milestone").click();
  $("starter-gems")
    .children.find((li) => li.children[0].title === "Add Spark")
    .children[0].onclick();
  find("support-0-0").onclick();
  search("Projectile Acceleration").key("Enter");
  find("weapon-0-2").onclick();
  $("add-milestone").click();
  const prior = [{ ...sparkRow, set: "2" }];
  assert.deepEqual(editor.plan.milestones[1].skills, prior);
  $("add-skill").click();
  $("filter-spirit").click();
  search("Herald of Ice").key("Enter");
  find("move-1-up").onclick();
  assert.equal(editor.plan.skills[0].id, "SkillGemHeraldOfIce");
  $("milestone-list").children[0].children[0].onclick();
  assert.equal($("skill-rows").children.length, 0);
  assert.ok($("skill-start").hidden);
  assert.match($("skill-status").textContent, /no skills/);
  $("next-milestone").click();
  assert.deepEqual(editor.plan.skills, prior);
  assert.equal(find("remove-skill-0"), undefined);
  $("use-milestone").click();
  assert.deepEqual(editor.plan.skills, prior);
  editor.step(false);
  assert.equal(editor.plan.skills.length, 2);
  editor.step(true);
  find("remove-skill-0").onclick();
  assert.equal(editor.plan.skills, undefined);
  assert.equal(editor.plan.gem_revision, gemRevision);
  milestone($, 1).remove.onclick();
  assert.equal(editor.plan.gem_revision, undefined);
  editor.step(false);
  assert.equal(editor.plan.gem_revision, gemRevision);
  assert.deepEqual(editor.plan.milestones[1].skills, prior);
});

test("shared skill rows can be inspected and exported but never changed", async (t) => {
  const { $, editor, find, dialog } = await openSkills(t, { build: { gem_revision: gemRevision, skills: [sparkRow] }, shared: true });
  assert.equal(find("remove-skill-0"), undefined);
  assert.equal(find("weapon-0-all"), undefined);
  assert.ok(find("support-0-1").disabled);
  find("support-0-0").onclick();
  assert.ok(dialog.open);
  assert.ok($("gem-search").hidden);
  assert.ok($("choose-gem").hidden);
  assert.ok($("remove-support").hidden);
  assert.equal($("gem-preview").children[1].textContent, "Projectile Acceleration");
  $("remove-support").click();
  dialog.dispatchEvent(new Event("cancel"));
  $("export-build").click();
  const file = JSON.parse(await resolveObjectURL($("export-download").href).text());
  assert.equal(file.skills[0].id, "Metadata/Items/Gems/SkillGemSpark");
  assert.deepEqual(file.skills[0].support_skills, ["Metadata/Items/Gems/SupportGemAcceleration"]);
  assert.deepEqual(editor.plan.skills, [sparkRow]);
  assert.equal(editor.history.past.length, 0);
});

test("viewing a passive-only milestone never replaces a shared build's pinned gems on a live update", async (t) => {
  const build = {
    gem_revision: gemRevision,
    milestones: [{ allocated: { 4739: true }, ascendancy: null, title: "Early" }],
    skills: [sparkRow],
  };
  const { $, editor, tree } = await mountPlanner(t, { build, shared: true });
  const original = tree.catalogue;
  assert.equal(original.revision, gemRevision);
  $("milestone-list").children[0].children[0].onclick();
  editor.hook.el.dataset.gems = JSON.stringify({ "1.0.1": "a".repeat(40) });
  $("view-skills").click();
  editor.hook.updated();
  await settle();
  assert.equal(tree.catalogue?.revision, original.revision);
  assert.equal($("skill-rows").children.length, 0);
  $("return-current").click();
  assert.equal($("skill-rows").children.length, 1);
  assert.equal(editor.plan.gem_revision, gemRevision);
});

test("export reports updated catalogues for the selected snapshot without changing the saved file", async (t) => {
  const build = {
    gem_revision: gemRevision,
    milestones: [{ allocated: { 4739: true }, ascendancy: null, title: "Early" }],
    skills: [sparkRow],
  };
  const { $, editor } = await mountPlanner(t, { build });
  const warning = $("export-warning");
  $("export-build").click();
  const url = $("export-download").href;
  assert.ok(warning.hidden);
  editor.hook.el.dataset.gems = JSON.stringify({ "1.0.1": "b".repeat(40) });
  editor.hook.updated();
  assert.equal(warning.hidden, false);
  assert.match(warning.textContent, /newer gem/i);
  assert.equal($("export-download").href, url);
  assert.match($("export-version").textContent, new RegExp(gemRevision.slice(0, 8)));
  $("export-snapshot").change("0");
  assert.ok(warning.hidden);
  assert.doesNotMatch($("export-version").textContent, /Gems/);
  editor.hook.el.dataset.latest = "c".repeat(40);
  editor.hook.updated();
  assert.equal(warning.hidden, false);
  assert.match(warning.textContent, /passives/i);
  assert.doesNotMatch(warning.textContent, /gems/i);
  $("export-snapshot").change("-1");
  assert.match(warning.textContent, /gems/i);
  assert.equal(editor.plan.gem_revision, gemRevision);
});

test("exporting a preview uses the milestone's own skills, ordered supports and weapon tips", async (t) => {
  const build = {
    gem_revision: gemRevision,
    milestones: [
      {
        allocated: { 4739: true },
        ascendancy: null,
        skills: [{ ...sparkRow, set: "2", supports: ["SupportGemAcceleration", "SupportGemArcaneTempo"] }],
        title: "Act 2",
      },
    ],
    skills: [sparkRow, { id: "SkillGemHeraldOfIce", set: "all", supports: [] }],
  };
  const { $, editor } = await mountPlanner(t, { build });
  $("milestone-list").children[0].children[0].onclick();
  $("export-build-mobile").click();
  assert.equal($("export-snapshot").value, "0");
  assert.match($("export-summary").textContent, /1 skill$/);
  const readFile = async () => JSON.parse(await resolveObjectURL($("export-download").href).text());
  const file = await readFile();
  assert.equal(file.name, "Spark — 1. Act 2");
  assert.equal(file.passives.length, 1);
  assert.deepEqual(file.skills, [
    {
      additional_text: "Use with Set II.",
      id: "Metadata/Items/Gems/SkillGemSpark",
      support_skills: ["Metadata/Items/Gems/SupportGemAcceleration", "Metadata/Items/Gems/SupportGemArcaneTempo"],
    },
  ]);
  $("export-snapshot").change("-1");
  assert.equal((await readFile()).skills.length, 2);
  assert.ok(editor.readOnly);
  assert.equal(editor.history.current.skills.length, 2);
});

test("a delayed gem catalogue leaves the passive tree available and live publication enables the picker", async (t) => {
  const { $, editor, tree } = await mountPlanner(t);
  assert.equal(tree.catalogue, undefined);
  const workspace = editor.hook.el.dataset;
  workspace.gems = "{}";
  $("view-skills").click();
  await settle();
  assert.match($("skill-status").textContent, /Waiting for gem data/);
  assert.equal($("retry-gems").hidden, false);
  $("view-tree").click();
  assert.ok(editor.change({ ...editor.plan, allocated: { 4739: true } }));
  $("view-skills").click();
  workspace.gems = JSON.stringify({ "1.0.1": gemRevision });
  editor.hook.updated();
  await settle();
  assert.equal(tree.catalogue.revision, gemRevision);
  assert.equal($("skill-start").hidden, false);
  assert.equal($("retry-gems").hidden, true);
  assert.equal(editor.plan.gem_revision, undefined);
  assert.deepEqual(editor.plan.allocated, { 4739: true });
});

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
  click("2995", { altKey: true });
  assert.ok(
    $("neighbours")
      .querySelector("ul")
      .children.some((li) => li.children[0].textContent === "Steward of Kulemak · Allocated"),
  );
  click("2516", { altKey: true });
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

test("the native download contains exactly the chosen snapshot and revokes older links", async (t) => {
  const entry = { allocated: { 4739: true }, ascendancy: null, title: "Act 2" };
  const build = { allocated: { ...entry.allocated, 18845: true }, milestones: [entry, entry] };
  const { $, editor } = await mountPlanner(t, { build });
  const source = editor.plan;
  const link = $("export-download");
  assert.equal($("export-build").disabled, false);
  $("export-build").click();
  assert.equal(link.hidden, false);
  assert.equal(link.download, "Spark.build");
  const current = link.href;
  const read = async () => JSON.parse(await resolveObjectURL(link.href).text());
  assert.equal((await read()).passives.length, 2);
  $("export-snapshot").change("1");
  assert.equal(resolveObjectURL(current), undefined);
  assert.equal(link.download, "Spark — 2. Act 2.build");
  assert.deepEqual(await read(), { name: "Spark — 2. Act 2", passives: [editor.tree.nodes.get("4739").passiveId] });
  assert.equal(editor.plan, source);
  assert.equal(editor.history.past.length, 0);
  const url = link.href;
  $("export-dialog").close();
  assert.equal(resolveObjectURL(url), undefined);
  assert.equal(link.hidden, true);
  $("export-build-mobile").click();
  const active = link.href;
  editor.status("saving");
  assert.equal(resolveObjectURL(active), undefined);
  assert.equal(link.hidden, true);
  assert.ok($("export-build").disabled);
  assert.ok($("export-build-mobile").disabled);
});

test("export keeps snapshots distinct and an old close cannot revoke a reopened download", async (t) => {
  const milestones = ["Act 1", "Act 1", "1. Act 1", "Current build"].map((title) => ({
    allocated: { 4739: true },
    ascendancy: null,
    title,
  }));
  const { $, editor } = await mountPlanner(t, { build: { allocated: { 4739: true }, milestones } });
  const dialog = $("export-dialog");
  const link = $("export-download");
  $("export-build").click();
  const first = link.href;
  $("export-build-mobile").click();
  dialog.open = true;
  dialog.dispatchEvent(new Event("close"));
  assert.equal(resolveObjectURL(first), undefined);
  assert.ok(resolveObjectURL(link.href));
  assert.deepEqual(
    $("export-snapshot").children.map((o) => o.textContent),
    ["Current build", "1. Act 1", "2. Act 1", "3. 1. Act 1", "4. Current build"],
  );
  assert.match($("export-summary").textContent, /1 passive point · 0 ascendancy points/);
  assert.equal($("export-warning").hidden, true);
  editor.status("saving");
  editor.status("saved");
  $("export-snapshot").change("0");
  assert.ok(link.hidden);
  assert.match($("export-error").textContent, /Reopen/);
  editor.hook.el.dataset.latest = "b".repeat(40);
  $("export-build").click();
  assert.equal($("export-warning").hidden, false);
  assert.ok(resolveObjectURL(link.href));
  editor.hook.destroyed();
  assert.ok($("export-build").disabled);
  assert.equal(resolveObjectURL(link.href), undefined);
});

test("an empty editable build explains how to make an export", async (t) => {
  const { $ } = await mountPlanner(t);
  $("export-build").click();
  assert.match($("export-error").textContent, /Allocate a passive/);
  assert.doesNotMatch($("export-error").textContent, /another snapshot|Save a copy/);
  assert.equal($("export-download").hidden, true);
});

test("a shared build exports locally and empty milestones have an actionable explanation", async (t) => {
  const entry = { allocated: {}, ascendancy: null, title: "Start" };
  const build = { allocated: { 4739: true }, milestones: [entry] };
  const { $, editor } = await mountPlanner(t, { build, shared: true });
  const send = t.mock.fn();
  editor.hook.pushEvent = send;
  $("export-build-mobile").click();
  assert.match($("export-version").textContent, /Revision 1 · Tree 1.0.1/);
  assert.equal($("export-download").hidden, false);
  $("export-snapshot").change("0");
  assert.match($("export-error").textContent, /no allocated passives.*another snapshot.*Save a copy/);
  assert.equal($("export-download").hidden, true);
  $("export-snapshot").change("-1");
  assert.equal($("export-error").textContent, "");
  assert.equal($("export-download").hidden, false);
  assert.equal(send.mock.callCount(), 0);
});

test("closing and reopening the upgrade dialog ignores late results from an older catalog", async (t) => {
  const { $, editor } = await mountPlanner(t);
  const first = pendingReply();
  const data = editor.hook.el.dataset;
  const revision = editor.plan.revision;
  const graph = { ...treeData };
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
  const losses = $("changes").children.filter((row) => row.textContent?.includes("Removed ·"));
  assert.equal(losses.length, 2);
  assert.ok(losses.every((row) => row.dataset.gameTip.startsWith(tree.nodes.get("36676").name)));
  assert.ok($("repair-hint").children.some((row) => row.dataset?.gameTip));
  assert.ok($("changes").children.some((row) => row.textContent?.startsWith("Disconnected ·") && row.dataset.gameTip));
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

test("dismissing an upgrade prevents a queued activation from saving a copy", async (t) => {
  const { $, editor } = await mountPlanner(t);
  const dialog = $("upgrade");
  driveDialog(t, dialog);
  await editor.upgrade();
  const exit = pendingReply();
  document.getAnimations = () => [{ effect: { target: dialog }, finished: exit.promise }];
  editor.hook.pushEvent = t.mock.fn(() => ({ error: "unavailable" }));
  dialog.dispatchEvent(new Event("cancel"));
  assert.ok(dialog.classList.contains("closing"));
  await editor.copy(editor.candidate, $("apply-upgrade"));
  assert.equal(editor.hook.pushEvent.mock.callCount(), 0);
  exit.resolve();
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

test("recovery validates the interrupted build's own catalogue when another tab pinned a different release", async (t) => {
  const other = "a".repeat(40);
  const extraGems = { [`/gems/${other}`]: { ...gemData, revision: other } };
  const { $, editor } = await mountPlanner(t, { build: { gem_revision: gemRevision, skills: [sparkRow] }, extraGems });
  const { el, recoveryKey } = editor.hook;
  editor.hook.destroyed();
  window.sessionStorage = tabStorage();
  for (const id of ["SkillGemArc", "MissingSkill"]) {
    const pending = { ...editor.plan, gem_revision: other, sequence: 0, skills: [{ ...sparkRow, id }] };
    window.sessionStorage.setItem(recoveryKey, JSON.stringify({ account: true, plan: pending }));
    const reloaded = { ...Planner, el, pushEvent: t.mock.fn(() => ({ error: "conflict" })) };
    await reloaded.mounted();
    const draft = reloaded.editor;
    if (id === "SkillGemArc") {
      assert.equal(draft.plan.gem_revision, other);
      assert.equal(draft.tree.catalogue.revision, other);
      assert.equal(draft.queue.pending[0].skills[0].id, id);
      assert.ok(draft.unsaved);
      $("retry-save").click();
      await settle();
      assert.match($("save-error").textContent, /another tab/);
    } else {
      assert.equal(draft.plan.gem_revision, gemRevision);
      assert.equal(draft.tree.catalogue.revision, gemRevision);
      assert.deepEqual(draft.plan.skills, [sparkRow]);
      assert.ok(!draft.unsaved);
    }
    reloaded.destroyed();
  }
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
  const gearDraft = { ...draft, gear: { main1: bow }, gear_revision: gearRevision };
  for (const raw of [
    "broken",
    JSON.stringify({ account: false, plan: { ...draft, sequence: -1 } }),
    JSON.stringify({ account: false, plan: { ...draft, class: "Other" } }),
    JSON.stringify({ account: false, plan: { ...draft, allocated: { missing: true } } }),
    ...[
      { gear_revision: "xyz" },
      { gear: {} },
      { gear: { main1: null } },
      { milestones: [null] },
      { milestones: {} },
      { gear: { main1: { item: null } } },
    ].map((fields) => JSON.stringify({ account: false, plan: { ...gearDraft, ...fields } })),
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

test("a failed equipment lookup leaves the interrupted edit intact and retry restores it", async (t) => {
  const { $, editor } = await mountPlanner(t);
  const { el, recoveryKey } = editor.hook;
  editor.hook.destroyed();
  const plan = { ...editor.plan, gear: { main1: uniqueBow }, gear_revision: gearRevision };
  window.sessionStorage = tabStorage();
  window.sessionStorage.setItem(recoveryKey, JSON.stringify({ account: true, plan }));
  const pushEvent = t.mock.fn(gearResponse);
  pushEvent.mock.mockImplementationOnce(async () => ({ error: "unavailable" }));
  const reloaded = { ...Planner, el, pushEvent };
  t.mock.method(console, "warn", () => {});
  await reloaded.mounted();
  assert.ok(window.sessionStorage.getItem(recoveryKey));
  assert.equal(reloaded.editor, undefined);
  $("retry-tree").click();
  await settle();
  assert.equal(window.sessionStorage.getItem(recoveryKey), null);
  assert.deepEqual(reloaded.editor.plan.gear, plan.gear);
  assert.equal(reloaded.editor.queue.failed, "interrupted");
  reloaded.destroyed();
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

test("a failed copy preserves the original save error and cannot undo a successful retry", async (t) => {
  const { $, editor } = await mountPlanner(t);
  const button = $("save-copy");
  editor.hook.pushEvent = () => ({ error: "conflict" });
  await editor.queue.enqueue(editor.plan);
  await editor.copy(editor.plan, button);
  assert.equal(editor.saveState, "conflict");
  assert.ok($("retry-save").hidden);
  assert.match($("save-error").textContent, /another tab/);
  assert.match($("save-error").textContent, /Could not save a copy/);

  const requested = pendingReply();
  const delayed = pendingReply();
  editor.hook.pushEvent = (event) => {
    if (event === "copy") {
      requested.resolve();
      return delayed.promise;
    }
    return { error: "unavailable" };
  };
  await editor.queue.flush();
  const copying = editor.copy(editor.plan, button);
  await requested.promise;
  editor.hook.pushEvent = () => ({ sequence: 2 });
  await editor.queue.flush();
  delayed.resolve({ error: "unavailable" });
  await copying;
  assert.equal(editor.saveState, "saved");
  assert.equal(editor.unsaved, false);
  assert.ok($("save-error").hidden);
  assert.equal($("export-build").disabled, false);
  assert.equal($("share-build").disabled, false);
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
  $("view-notes").click();
  writeNote($("overview-text"), "New recovery note");
  assert.equal($("save-copy").disabled, false);
  assert.equal($("retry-save").hidden, true);
  writeNote($("overview-text"), "");
  assert.equal($("save-copy").disabled, true);
  editor.change({ ...editor.plan, name: "Another edit" });
  assert.equal($("save-copy").disabled, false);
});

test("resizing a closed drawer leaves keyboard focus in the current task", async (t) => {
  const { $ } = await mountPlanner(t);
  const toggle = $("open-build");
  toggle.focus = t.mock.fn();
  const breakpoint = matchMedia("(width < 75rem)");
  breakpoint.matches = true;
  breakpoint.dispatchEvent(new Event("change"));
  assert.equal(toggle.focus.mock.callCount(), 0);
  toggle.click();
  $("close-build").click();
  assert.equal(toggle.focus.mock.callCount(), 1);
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
  assert.equal(map.focus, tree.starts.get("Sorceress1"));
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

test("repeating Enter after a search cannot open an unmarked passive", async (t) => {
  const { canvas, editor, map } = await mountPlanner(t);
  const { input } = editor.search;
  input.value = "Spell Damage";
  input.dispatchEvent(new Event("input"));
  input.key("Enter");
  canvas.dispatchEvent(Object.assign(new Event("focus"), { relatedTarget: input }));
  assert.ok(map.marks.size);
  assert.equal(map.focus, null);
  canvas.key("Enter");
  assert.equal(editor.details.visible(), false);
  canvas.key("ArrowUp");
  assert.ok(map.focus);
  const focused = map.focus;
  canvas.key("Enter");
  assert.equal(map.selected, focused);
});

test("returning from search to arrow navigation unpins the old passive before showing the next", async (t) => {
  const { canvas, click, editor, map } = await mountPlanner(t);
  click("4739", { altKey: true });
  canvas.dispatchEvent(Object.assign(new Event("focus"), { relatedTarget: editor.search.input }));
  canvas.key("ArrowUp");
  assert.equal(map.selected, null);
  assert.equal(map.hover, "18845");
  canvas.key("Enter");
  assert.equal(map.selected, "18845");
});

test("the Herald shows Dreamer's Wrath on hover and links Decay outside the collapsed skill details", async (t) => {
  const { $, click, editor, map, pointer, tree } = await mountPlanner(t, { ascendancy: "Monk3", character: "Monk" });
  const node = tree.nodes.get("34817");
  map.visible = [{ node, r: 10, x: 550, y: 390 }];
  pointer("pointermove");
  const hover = descendants($("hover"));
  assert.ok(hover.some((part) => part.textContent === "Herald of Chayula"));
  assert.ok(hover.some((part) => part.textContent === "Dreamer's Wrath"));
  assert.ok(hover.some((part) => typeof part === "string" && part.includes("on a living target")));
  assert.ok(!hover.some((part) => part.dataset?.reference));
  click(node.key, { altKey: true });
  const grant = $("node-effects").children[0];
  const [disclosure, related] = grant.children;
  assert.ok(!disclosure.open);
  assert.equal(related.children[0].textContent, "Dreamer's Wrath");
  const decay = descendants(related).find((part) => part.textContent === "Decayed");
  assert.equal(decay.dataset.reference, "Decay");
  editor.search.reference(decay.dataset.reference, decay.textContent);
  assert.ok(map.marks.has(node.key));
  const search = (value) => {
    editor.search.input.value = value;
    editor.search.input.dispatchEvent(new Event("input"));
    return rowControl($("tree-search"), "result-34817").children[0].textContent;
  };
  assert.equal(search("Dreamer’s Wrath"), "Dreamer's Wrath");
  assert.equal(search("Herald of Chayula"), "Grants Skill: Herald of Chayula");
  assert.equal(editor.history.past.length, 0);
  assert.deepEqual(editor.plan.allocated, {});
});

test("the keyboard opens the socket indicated by the current pointer hint", async (t) => {
  const { canvas, editor, map, pointer, tree } = await mountPlanner(t);
  canvas.dispatchEvent(Object.assign(new Event("focus"), { relatedTarget: editor.search.input }));
  canvas.key("ArrowUp");
  assert.equal(map.focus, "44871");
  map.visible = [{ node: tree.nodes.get("4739"), r: 10, x: 550, y: 390 }];
  pointer("pointermove");
  assert.equal(map.hover, "4739");
  canvas.key("Enter");
  assert.equal(map.selected, "4739");
  assert.equal(editor.history.past.length, 0);
});

test("Escape dismisses a search without cancelling a rename in the drawer", async (t) => {
  const { $, editor } = await mountPlanner(t);
  document.querySelector = () => null;
  $("open-build").click();
  $("build-name").select = t.mock.fn();
  $("rename-build").click();
  $("build-name").value = "New name";
  $("close-build").click();
  const { input } = editor.search;
  input.value = "Spell Damage";
  input.matches = () => true;
  input.dispatchEvent(new Event("input"));
  const keydown = new Event("keydown", { cancelable: true });
  Object.defineProperties(keydown, { key: { value: "Escape" }, target: { value: input } });
  document.dispatchEvent(keydown);
  assert.equal(editor.search.open(), false);
  assert.equal($("rename-form").hidden, false);
  assert.equal($("build-name").value, "New name");
});

test("Escape clears the passive tooltip without losing keyboard navigation", async (t) => {
  const { $, canvas, editor, map } = await mountPlanner(t);
  document.querySelector = () => null;
  editor.search.close();
  canvas.matches = (selector) => selector === ":focus-visible";
  canvas.key("ArrowUp");
  const key = map.focus;
  assert.ok(key);
  assert.equal($("hover").hidden, false);
  const keydown = new Event("keydown", { cancelable: true });
  Object.defineProperties(keydown, { key: { value: "Escape" }, target: { value: canvas } });
  document.dispatchEvent(keydown);
  assert.equal($("hover").hidden, true);
  canvas.key("Enter");
  assert.equal(map.selected, key);
});

test("arrow navigation unpinning another ascendancy stays on the restored branch", async (t) => {
  const { canvas, editor, map, tree } = await mountPlanner(t, { ascendancy: "Witch3b", character: "Witch" });
  editor.details.select(tree.nodes.get("35535"), editor.search.input);
  assert.equal(map.ascendancy, "Druid2");
  canvas.dispatchEvent(Object.assign(new Event("focus"), { relatedTarget: editor.search.input }));
  canvas.key("ArrowDown");
  assert.equal(map.ascendancy, "Witch3b");
  assert.notEqual(tree.nodes.get(map.focus)?.ascendancyId, "Druid2");
  canvas.key("Enter");
  assert.equal(map.ascendancy, "Witch3b");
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
  click("4739", { altKey: true });
  $("node-action").click();
  assert.equal(canvas.focus.mock.callCount(), 1);
  assert.equal(editor.search.input.focus.mock.callCount(), 0);
});

test("click spends and refunds ordinary paths, while Alt-click toggles a static preview without editing", async (t) => {
  const { $, click, editor, map, pointer } = await mountPlanner(t);
  click("1755", { altKey: true });
  assert.equal(map.selected, "1755");
  pointer("pointerleave");
  assert.equal($("node-panel").hidden, false);
  click("4739", { altKey: true, ctrlKey: true });
  assert.equal(map.selected, "4739");
  pointer("pointerdown", { altKey: true });
  pointer("pointerup", {});
  assert.equal(map.selected, null);
  assert.equal(editor.history.past.length, 0);
  click("1755");
  assert.equal(editor.details.visible(), false);
  assert.equal(Object.keys(editor.plan.allocated).length, 3);
  click("4739");
  assert.ok($("refund").open);
  assert.equal(editor.history.past.length, 1);
  $("refund").close();
  click("1755");
  assert.equal(editor.history.past.length, 2);
  assert.equal(map.active.has("1755"), false);
  assert.equal(Object.keys(editor.plan.allocated).length, 2);
});

test("a second click on a travel passive offers STR, DEX, INT and an explicit refund", async (t) => {
  const { $, click, editor, map } = await mountPlanner(t);
  $("travel-dex").click();
  click("22419");
  assert.equal(editor.plan.allocated["22419"], "dex");
  assert.equal(editor.details.visible(), false);
  click("22419");
  assert.equal(map.selected, "22419");
  assert.equal($("node-travel").hidden, false);
  assert.equal($("node-action").textContent, "Refund");
  assert.equal($("node-type").textContent, "Travel passive");
  assert.equal($("node-state").textContent, "Choose an attribute for this node");
  assert.equal($("node-wisdom").hidden, true);
  $("node-travel-dex").click();
  assert.equal(editor.history.past.length, 1);
  for (const key of ["str", "int"]) {
    $(`node-travel-${key}`).click();
    assert.deepEqual(editor.plan.allocated, { 4739: true, 22419: key });
    assert.equal($(`node-travel-${key}`).attrs["aria-pressed"], "true");
    assert.equal($("node-travel-dex").attrs["aria-pressed"], "false");
    assertTravel($, "dex");
  }
  assert.equal(editor.history.past.length, 3);
  $("node-action").click();
  assert.equal(editor.details.visible(), false);
  assert.deepEqual(editor.plan.allocated, { 4739: true });
  editor.step(false);
  assert.equal(editor.plan.allocated["22419"], "int");
});

test("Alt-click previews a path and both Allocate and Refund close the panel and clear its route", async (t) => {
  const { $, click, editor, map } = await mountPlanner(t);
  for (const action of ["Allocate path", "Refund"]) {
    click("4739", { altKey: true });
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
  click("22419", { altKey: true });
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
  click("22419", { altKey: true });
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
  assert.equal(node.hidden, true);
  assert.equal($("node-travel").hidden, false);
  assert.equal($("node-travel-int").attrs["aria-pressed"], "true");
  assertTravel($, "dex");
  $("travel-str").click();
  assert.equal($("node-travel-int").attrs["aria-pressed"], "true");
  assert.equal(editor.plan.allocated["22419"], "int");
  $("node-travel-dex").click();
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
  $("node-travel-efficiency").click();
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
    click("22419", { altKey: true });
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
  $("node-travel-defences").click();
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
  assert.match($("hover").children.at(-2).textContent, /Entwined Realities · Scarred Faith/);
  click("13468", { altKey: true });
  assert.match($("node-state").textContent, /Allocate 1 point.*Entwined Realities · Scarred Faith/);
  assert.equal($("node-action").textContent, "Allocate");
  $("node-action").click();
  for (const set of ["1", "2"]) {
    $(`set-${set}`).click();
    editor.details.hint(tree.nodes.get("41620"));
    assert.match($("hover").children.at(-2).textContent, /Entwined Realities · Scarred Faith/);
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
  click("36814", { altKey: true });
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
  click("49547", { altKey: true });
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
  click("1755", { ctrlKey: true });
  const allocated = editor.plan;
  for (const quick of [true, false]) {
    click("4739", { altKey: !quick, ctrlKey: quick });
    if (!quick) $("node-action").dispatchEvent(new Event("click"));
    assert.equal(dialog.open, true);
    assert.equal(editor.details.visible(), !quick);
    assert.equal(editor.plan, allocated);
    assert.match($("refund-summary").textContent, /Spell Damage and 2 dependent nodes/);
    assert.equal($("refund-nodes").children.length, 3);
    $("confirm-refund").dispatchEvent(new Event("click"));
    assert.equal(dialog.open, false);
    assert.deepEqual(editor.plan.allocated, {});
    assert.equal(editor.details.visible(), false);
    editor.step(false);
    assert.equal(editor.plan, allocated);
  }
  click("4739", { metaKey: true });
  dialog.close();
  $("confirm-refund").dispatchEvent(new Event("click"));
  assert.equal(editor.plan, allocated);
  click("4739", { metaKey: true });
  editor.step(false);
  $("confirm-refund").dispatchEvent(new Event("click"));
  assert.deepEqual(editor.plan.allocated, {});
  assert.equal(editor.history.past.length, 0);
});

test("a cancelled branch refund ignores activations during exit and a stale close after reopening", async (t) => {
  const { $, click, editor } = await mountPlanner(t);
  click("1755", { ctrlKey: true });
  const before = editor.plan;
  const dialog = $("refund");
  const exit = pendingReply();
  document.getAnimations = () => [{ effect: { target: dialog }, finished: exit.promise }];
  click("4739", { ctrlKey: true });
  dialog.dispatchEvent(new Event("cancel"));
  assert.ok(dialog.classList.contains("closing"));
  $("confirm-refund").click();
  assert.equal(editor.plan, before);
  assert.equal(editor.history.past.length, 1);
  exit.resolve();
  await settle();
  document.getAnimations = () => [];
  click("4739", { ctrlKey: true });
  dialog.dispatchEvent(new Event("close"));
  $("confirm-refund").click();
  assert.deepEqual(editor.plan.allocated, {});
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

test("releasing a milestone press on the editable tree cannot change the build", async (t) => {
  const { $, editor, click, pointer } = await mountPlanner(t);
  click("1755");
  $("add-milestone").click();
  click("1755");
  const current = editor.plan;
  assert.equal(current.allocated["1755"], undefined);
  milestone($).open.onclick();
  assert.equal(editor.readOnly, true);
  pointer("pointerdown");
  $("return-current").click();
  assert.equal(editor.readOnly, false);
  pointer("pointerup");
  assert.equal(editor.plan, current);
});

test("a click requires one steady target from press through release, even across a wheel zoom", async (t) => {
  const { editor, map, pointer, tree } = await mountPlanner(t);
  const hit = { node: tree.nodes.get("1755"), r: 10, x: 550, y: 390 };
  map.visible = [hit];
  pointer("pointerdown", { clientX: 564 });
  pointer("pointerup", { clientX: 562 });
  assert.equal(editor.history.past.length, 0);
  pointer("pointerdown");
  pointer("wheel", { deltaY: 210 });
  pointer("pointerup");
  assert.equal(editor.history.past.length, 0);
  pointer("pointerdown");
  map.visible = [{ ...hit, node: tree.nodes.get("4739") }];
  pointer("pointerup");
  assert.equal(editor.history.past.length, 0);
  pointer("pointerdown");
  pointer("pointerup", { clientX: 553 });
  assert.equal(editor.history.past.length, 1);
});

test("a pen only activates the precise target visible under its tip", async (t) => {
  const { editor, map, pointer, tree } = await mountPlanner(t);
  map.visible = [{ node: tree.nodes.get("1755"), r: 10, x: 550, y: 390 }];
  for (const type of ["pointerdown", "pointerup"]) pointer(type, { clientX: 570, pointerType: "pen" });
  assert.equal(editor.history.past.length, 0);
  for (const type of ["pointerdown", "pointerup"]) pointer(type, { pointerType: "pen" });
  assert.equal(editor.history.past.length, 1);
  assert.equal(editor.plan.allocated["1755"], true);
});

test("a same-tree compact map search retains the original camera through a desktop resize", async (t) => {
  const { $, editor, map, tree } = await mountPlanner(t);
  const { camera } = map;
  camera.resize(390, 778);
  const home = tree.nodes.get("4739");
  camera.focus(home);
  editor.details.select(tree.nodes.get("19104"), editor.search.input);
  camera.resize(1024, 708);
  editor.details.reposition();
  $("close-node").click();
  assert.deepEqual(camera.position(home), { x: 512, y: 354 });
});

test("shrinking the desktop map reveals a pinned node again without undoing an ordinary pan", async (t) => {
  const { editor, map, tree } = await mountPlanner(t);
  const node = tree.nodes.get("19104");
  const { camera } = map;
  camera.resize(1300, 881);
  camera.focus(node, 80, 105);
  editor.details.select(node);
  camera.resize(960, 660);
  editor.details.reposition();
  const { x, y } = camera.position(node);
  assert.ok(x > 40 && x < 920 && y > 70 && y < 592);
  camera.pan(-700, -400);
  const panned = camera.view();
  editor.details.reposition();
  assert.deepEqual(camera.view(), panned);
});

test("a touch inside a painted choice beats the padded hit zone of a nearby child", async (t) => {
  const { editor, map, pointer, tree } = await mountPlanner(t, { ascendancy: "Duelist1", character: "Duelist" });
  map.camera.resize(390, 778);
  map.camera.scale = 0.4;
  map.camera.focus(tree.nodes.get("34566"));
  map.visible = ["34566", "37"].map((key) => {
    const node = tree.nodes.get(key);
    return { node, r: radius(node, map.camera.scale), ...map.camera.position(node) };
  });
  const touch = { clientX: 214, clientY: 400, pointerType: "touch" };
  pointer("pointerdown", touch);
  pointer("pointerup", touch);
  assert.equal(map.selected, "34566");
  assert.equal(map.route.picks["34566"], undefined);
  assert.equal(editor.history.past.length, 0);
  editor.details.dismiss();
  map.camera.zoom(0.1);
  const before = map.camera.scale;
  map.visible = map.visible.map(({ node }, i) => ({ node, r: 1, x: 214 + 4 * i, y: 400 }));
  pointer("pointerdown", touch);
  pointer("pointerup", touch);
  assert.ok(map.camera.scale > before);
  assert.equal(editor.details.visible(), false);
});

test("a landscape sheet keeps the selected keystone clear of both controls and restores the zoom", async (t) => {
  const { $, editor, map, tree } = await mountPlanner(t);
  const { camera } = map;
  const node = tree.sockets.find((socket) => socket.name === "Hollow Palm Technique");
  camera.resize(568, 254);
  camera.zoom(5);
  const view = camera.view();
  Object.assign($("tree-search"), { offsetHeight: 44, offsetTop: 12 });
  Object.assign($("node-panel"), { offsetHeight: 126, offsetTop: 120 });
  editor.details.select(node, editor.search.input);
  const r = radius(node, camera.scale);
  const { y } = camera.position(node);
  assert.ok(y - r > 56 && y + r < 120);
  $("close-node").click();
  assert.deepEqual(camera.view(), view);
});

test("touch gestures only move the camera and a tap still requires an explicit path action", async (t) => {
  const { $, editor, map, pointer, tree } = await mountPlanner(t);
  const camera = map.camera;
  camera.resize(390, 778);
  const touch = (type, pointerId, clientX) => pointer(type, { clientX, clientY: 390, pointerId, pointerType: "touch" });
  map.visible = [{ node: tree.nodes.get("1755"), r: 10, x: 205, y: 390 }];
  const scale = camera.scale;
  touch("pointerdown", 1, 150);
  touch("pointerdown", 2, 205);
  touch("pointermove", 1, 105);
  touch("pointerup", 1, 105);
  touch("pointerup", 2, 205);
  assert.ok(camera.scale > scale);
  touch("pointerdown", 1, 150);
  touch("pointermove", 1, 205);
  touch("pointerup", 1, 205);
  assert.equal(editor.details.visible(), false);
  assert.equal(editor.history.past.length, 0);

  const view = camera.view();
  const tap = () => {
    touch("pointerdown", 1, 205);
    touch("pointerup", 1, 205);
  };
  const limits = tree.limits;
  tree.limits = { ...limits, level: 3, quests: 0 };
  tap();
  assert.ok($("node-panel").hasAttribute("data-sheet"));
  assert.ok($("node-action").hidden);
  assert.match($("node-state").textContent, /Only 2 available/);
  $("close-node").click();
  assert.deepEqual(camera.view(), view);
  tree.limits = limits;
  tap();
  assert.equal($("node-action").hidden, false);
  assert.equal(editor.history.past.length, 0);
  $("node-action").click();
  assert.deepEqual(camera.view(), view);
  const path = editor.plan;
  assert.deepEqual(path.allocated, { 1755: true, 4739: true, 18845: true });
  assert.equal($("passive-meter").value, 3);
  $("undo").click();
  assert.equal($("passive-meter").value, 0);
  $("redo").click();
  assert.equal(editor.plan, path);
  assert.equal($("passive-meter").value, 3);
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
    editor.details.hint(null);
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
    assert.equal(calls.filter((c) => c.color === "--color-node-selected").length, 1);
    render(2, new Set(["a"]));
    assert.deepEqual(
      calls.filter((c) => c.x === 1).map((c) => c.color),
      ["--color-node-rim", "--color-path-core"],
    );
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
  $("node-travel-dex").click();
  assert.equal(editor.plan.sets["2"]["22419"], "dex");
  assert.equal(editor.plan.sets["1"]["22419"], "int");
  $("set-shared").click();
  click("4739", { altKey: true });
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
  const [open, ...buttons] = $("milestone-list").children[index].children;
  const [up, down] = buttons.filter((button) => button.className === "move");
  const [replace, rename, remove] = buttons.filter((button) => button.className !== "move");
  return { down, open, remove, rename, replace, up };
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
  assert.equal($("milestone-label").textContent, "1. 1 point");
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

test("Use milestone restores only captured choices, ascendancy and sets, and a single undo restores the build", async (t) => {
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
  assert.deepEqual(editor.plan, { ...build, gear_baseline: 2, name: "Renamed build" });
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
  assert.equal(editor.plan.gear_baseline, undefined);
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
  assert.equal($("milestone-label").textContent, "1. Act 2 boss");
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

test("moving milestones keeps a finished build, the active preview and the restored Gear source distinct", async (t) => {
  const final = { ...earlier, gear: { main1: uniqueBow }, notes: "Endgame", skills: [sparkRow], title: "Final" };
  const middle = { ...earlier, gear: { main1: bow }, notes: "Use a bow." };
  const first = { allocated: {}, ascendancy: null, title: "Act 1" };
  const build = {
    allocated: final.allocated,
    gear: final.gear,
    gear_baseline: 2,
    gear_revision: gearRevision,
    gem_revision: gemRevision,
    milestones: [final, middle, first],
    notes: "Overview",
    skills: final.skills,
  };
  const { $, editor } = await openGear(t, { build });
  const original = editor.plan;
  const [end, source, start] = original.milestones;
  assert.ok(milestone($).up.disabled);
  assert.ok(milestone($, 2).down.disabled);
  assert.equal(milestone($, 2).up.attrs["aria-label"], "Move 3. Act 1 up");
  milestone($, 1).open.onclick();
  $("milestone-picker").showPopover();
  milestone($, 1).up.onclick();
  assert.equal(document.activeElement, milestone($).open);
  assert.ok($("milestone-picker").open);
  assert.equal(editor.timeline.preview, source);
  assert.equal($("milestone-label").textContent, "1. Act 2");
  assert.equal(editor.history.current.gear_baseline, 1);
  assert.equal(editor.timeline.gearComparison.entry, undefined);
  assert.equal($("previous-milestone").disabled, true);
  milestone($, 2).up.onclick();
  assert.equal(document.activeElement, milestone($, 1).up);
  milestone($, 1).up.onclick();
  assert.equal(editor.timeline.preview, source);
  assert.equal(editor.timeline.gearComparison.entry, start);
  assert.equal($("gear-status").textContent, "1 change since Act 1");
  assert.equal($("milestone-label").textContent, "2. Act 2");
  assert.equal($("previous-milestone").disabled, false);
  $("next-milestone").click();
  assert.equal(editor.timeline.preview, end);
  $("return-current").click();
  assert.equal(editor.timeline.gearComparison.entry, source);
  assert.deepEqual(editor.plan, { ...original, milestones: [start, source, end] });
  assert.equal(editor.history.past.length, 3);
  milestone($, 1).down.onclick();
  assert.equal(editor.plan.gear_baseline, 3);
  assert.equal(editor.timeline.gearComparison.entry, source);
  $("undo").click();
  assert.equal(editor.plan.gear_baseline, 2);
  assert.deepEqual(editor.plan.milestones, [start, source, end]);
  $("redo").click();
  assert.deepEqual(editor.plan.milestones, [start, end, source]);
  milestone($, 2).up.onclick();
  assert.equal(editor.plan.gear_baseline, 2);
  assert.equal(editor.timeline.gearComparison.entry, source);
  milestone($, 2).remove.onclick();
  assert.equal(editor.plan.gear_baseline, 2);
  assert.equal(editor.timeline.gearComparison.entry, source);
  milestone($, 1).remove.onclick();
  assert.equal(editor.plan.gear_baseline, 1);
  assert.equal(editor.timeline.gearComparison.entry, start);
  milestone($).remove.onclick();
  assert.equal(editor.plan.gear_baseline, undefined);
  assert.equal(editor.timeline.gearComparison.entry, undefined);
});

test("moving identical milestones flushes pending notes and keeps each instruction with its snapshot", async (t) => {
  const { $, editor } = await mountPlanner(t, { build: { ...guide, gear_baseline: 0 } });
  const reply = pendingReply();
  const save = t.mock.fn((_, draft) => (draft.sequence === 1 ? reply.promise : { sequence: draft.sequence + 1 }));
  editor.hook.pushEvent = save;
  $("view-notes").click();
  writeNote(milestoneNote($), "First instructions");
  milestoneNote($).onblur();
  writeNote(milestoneNote($, 1), "Later instructions");
  const before = editor.plan;
  milestone($).down.onclick();
  assert.equal(editor.notes.pending, false);
  assert.equal(editor.plan.gear_baseline, 0);
  assert.equal(milestoneNote($).value, "Later instructions");
  assert.equal(milestoneNote($, 1).value, "First instructions");
  assert.equal(save.mock.callCount(), 1);
  reply.resolve({ sequence: 2 });
  await settle();
  assert.equal(editor.unsaved, false);
  assert.equal(save.mock.callCount(), 3);
  assert.deepEqual(save.mock.calls.at(-1).arguments[1].milestones, before.milestones.toReversed());
  $("undo").click();
  assert.equal(editor.plan, before);
  assert.equal(milestoneNote($).value, "First instructions");
  milestone($).remove.onclick();
  assert.equal(milestone($).up, undefined);
  assert.equal(milestone($).down, undefined);
});

test("moving another milestone past an unfinished rename keeps the title draft on its original entry", async (t) => {
  const { $, editor } = await mountPlanner(t, { build: guide });
  milestone($, 1).rename.onclick();
  $("milestone-title").value = "Act 3";
  milestone($).down.onclick();
  assert.equal($("milestone-form").hidden, false);
  assert.equal($("milestone-title").value, "Act 3");
  $("milestone-form").dispatchEvent(new Event("submit", { cancelable: true }));
  assert.deepEqual(editor.plan.milestones, [{ ...guide.milestones[1], title: "Act 3" }, guide.milestones[0]]);
  $("undo").click();
  assert.deepEqual(editor.plan.milestones, guide.milestones.toReversed());
  $("undo").click();
  assert.deepEqual(editor.plan.milestones, guide.milestones);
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
  assert.equal($("milestone-label").textContent, "1. 1 point");
  assert.equal($("previous-milestone").disabled, true);
  assert.equal($("next-milestone").disabled, false);
  assert.equal(editor.history.current.allocated, current.allocated);
  assert.deepEqual(editor.plan.allocated, { 4739: true });
  assert.deepEqual(
    editor.plan.milestones.map((entry) => entry.title),
    ["1 point", "Act 3"],
  );
  $("next-milestone").click();
  assert.equal($("milestone-label").textContent, "2. Act 3");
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

function writeNote(field, text) {
  field.value = text;
  field.oninput();
}

function milestoneNote($, index = 0) {
  return $("milestone-notes").children[index].querySelector("textarea");
}

test("typing groups a guide edit, blocks premature links and downloads, and preserves the camera across all sections", async (t) => {
  const { $, editor, map } = await mountPlanner(t);
  const camera = map.camera.view();
  const send = t.mock.fn((_, plan) => ({ sequence: plan.sequence + 1 }));
  editor.hook.pushEvent = send;
  t.mock.timers.enable({ apis: ["setTimeout"] });
  $("view-notes").click();
  assert.equal($("notes-view").hidden, false);
  assert.equal($("notes-empty").hidden, false);
  assert.equal($("view-notes").attrs["aria-current"], "page");
  assert.ok($("passive-map").inert);
  assert.ok($("tree-search").hidden);
  const overview = $("overview-text");
  writeNote(overview, "First");
  t.mock.timers.tick(500);
  writeNote(overview, "First line\nSecond line 🌟");
  assert.ok(editor.unsaved);
  assert.ok($("share-build").disabled);
  assert.ok($("export-build").disabled);
  assert.equal(editor.saveState, "saving");
  assert.equal(editor.history.past.length, 1);
  assert.equal(editor.plan.notes, overview.value);
  assert.equal($("undo").disabled, false);
  t.mock.timers.tick(749);
  assert.equal(send.mock.callCount(), 0);
  t.mock.timers.tick(1);
  await settle();
  assert.equal(send.mock.callCount(), 1);
  assert.equal(send.mock.calls[0].arguments[1].notes, overview.value);
  assert.equal(editor.unsaved, false);
  assert.equal($("share-build").disabled, false);
  assert.equal($("export-build").disabled, false);
  writeNote(overview, "Another edit");
  overview.onblur();
  t.mock.timers.tick(1000);
  await settle();
  assert.equal(send.mock.callCount(), 2);
  $("undo").click();
  assert.equal(overview.value, "First line\nSecond line 🌟");
  $("undo").click();
  assert.equal(overview.value, "");
  assert.equal(editor.plan.notes, undefined);
  $("redo").click();
  $("view-skills").click();
  assert.ok($("notes-view").hidden);
  $("view-tree").click();
  assert.equal($("passive-map").inert, false);
  assert.equal($("tree-search").hidden, false);
  assert.deepEqual(map.camera.view(), camera);
  $("view-notes").click();
  assert.equal(overview.value, "First line\nSecond line 🌟");
});

test("reverting text before the pause preserves undo, redo and the saved revision", async (t) => {
  const { $, editor } = await mountPlanner(t, { build: { milestones: [earlier], notes: "Keep this." } });
  const send = t.mock.fn((_, plan) => ({ sequence: plan.sequence + 1 }));
  editor.hook.pushEvent = send;
  $("view-notes").click();
  $("add-milestone").click();
  $("undo").click();
  await settle();
  const original = editor.plan;
  assert.equal(editor.history.future.length, 1);
  for (const field of [$("overview-text"), milestoneNote($)]) {
    const text = field.value;
    writeNote(field, `${text}x`);
    writeNote(field, text);
    field.onblur();
    await settle();
    assert.equal(editor.history.past.length, 0);
    assert.equal(editor.history.future.length, 1);
    assert.equal(editor.plan, original);
    assert.equal(editor.unsaved, false);
    assert.equal(editor.saveState, "saved");
    assert.equal($("redo").disabled, false);
    assert.equal($("undo").disabled, true);
    assert.equal(send.mock.callCount(), 2);
  }
  $("redo").click();
  assert.equal(editor.plan.milestones.length, 2);
});

test("duplicate milestone titles keep independent notes through rename, preview, use, delete and undo", async (t) => {
  const build = { milestones: [earlier, { ...earlier, allocated: {} }], notes: "Overview" };
  const { $, editor } = await mountPlanner(t, { build });
  $("view-notes").click();
  const initial = editor.plan;
  const first = milestoneNote($);
  const second = milestoneNote($, 1);
  assert.notEqual(first.id, second.id);
  assert.notEqual(first.attrs["aria-labelledby"], second.attrs["aria-labelledby"]);
  writeNote(first, "Start here");
  first.onblur();
  writeNote(second, "Go back");
  second.onblur();
  await settle();
  assert.equal(editor.plan.allocated, initial.allocated);
  assert.equal(editor.history.past.length, 2);
  assert.equal(initial.milestones[0].notes, undefined);
  assert.deepEqual(
    editor.plan.milestones.map((entry) => entry.notes),
    ["Start here", "Go back"],
  );
  renameMilestone($, 0, "Opening");
  const step = $("milestone-notes").children[0];
  step.scrollIntoView = t.mock.fn();
  milestone($).open.onclick();
  assert.ok(first.readOnly);
  assert.equal(step.attrs["aria-current"], "step");
  assert.deepEqual(step.scrollIntoView.mock.calls[0].arguments, [{ block: "start", container: "nearest" }]);
  assert.equal($("overview-text").value, "Overview");
  $("view-tree").click();
  assert.ok(editor.readOnly);
  $("view-notes").click();
  $("use-milestone").click();
  assert.equal(first.readOnly, false);
  assert.equal(editor.plan.notes, "Overview");
  assert.deepEqual(editor.plan.allocated, earlier.allocated);
  assert.equal(editor.plan.milestones[0].notes, "Start here");
  milestone($).remove.onclick();
  assert.equal(milestoneNote($).value, "Go back");
  $("undo").click();
  assert.equal(milestoneNote($).value, "Start here");
  assert.equal(editor.plan.milestones[0].title, "Opening");
  $("add-milestone").click();
  assert.equal(milestoneNote($, 2).value, "");
  assert.equal(editor.plan.milestones[2].notes, undefined);
  writeNote(milestoneNote($), "");
  $("view-tree").click();
  assert.equal(editor.plan.milestones[0].notes, undefined);
  assert.equal(editor.notes.pending, false);
});

test("only included notes appear in a shared read-only guide, as literal text", async (t) => {
  const text = "<b>Use Spark</b>\nWait for supports";
  const { $, editor } = await mountPlanner(t, { build: { milestones: [{ ...earlier, notes: text }, earlier] }, shared: true });
  $("view-notes").click();
  const [first, second] = $("milestone-notes").children;
  assert.equal(first.querySelector(".prose").textContent, text);
  assert.ok(second.hidden);
  assert.ok($("notes-overview").hidden);
  assert.ok($("notes-empty").hidden);
  assert.equal($("overview-text").oninput, undefined);
  assert.equal(milestone($).replace, undefined);
  assert.equal(milestone($).up, undefined);
  assert.equal(milestone($).down, undefined);
  assert.ok(editor.readOnly);
  assert.equal(editor.unsaved, false);
});

test("the replacement target stays unambiguous when titles look like other milestone labels", async (t) => {
  const milestones = ["Act 1", "Act 1", "1. Act 1", "Current build"].map((title) => ({ ...earlier, title }));
  const { $ } = await mountPlanner(t, { build: { milestones } });
  const labels = ["1. Act 1", "2. Act 1", "3. 1. Act 1", "4. Current build"];
  for (const [index, label] of labels.entries()) {
    const { open, replace } = milestone($, index);
    assert.equal(open.children[0].textContent, label);
    assert.equal(replace.attrs["aria-label"], `Replace ${label} with current build`);
    replace.onclick();
    assert.equal($("replace-title").textContent, label);
    $("replace-milestone").close();
  }
});

test("replacement distinguishes a set change and skill reordering even when totals match", async (t) => {
  const herald = { id: "SkillGemHeraldOfIce", set: "all", supports: [] };
  const first = { ...earlier, skills: [sparkRow, herald] };
  const build = {
    allocated: earlier.allocated,
    gem_revision: gemRevision,
    milestones: [first],
    skills: [herald, { ...sparkRow, set: "2" }],
  };
  const { $ } = await mountPlanner(t, { build });
  milestone($).replace.onclick();
  assert.equal($("replace-before").textContent, $("replace-after").textContent);
  assert.match(changeText($), /Spark.*All sets → Set II/);
  assert.match(changeText($), /Reorders skills/);
});

test("the replacement comparison distinguishes adding a support from reordering the existing links too", async (t) => {
  const [acceleration, casting, hourglass] = ["SupportGemAcceleration", "SupportGemArcaneTempo", "SupportGemHourglass"];
  const linked = (...supports) => [{ ...sparkRow, supports }];
  const build = {
    allocated: earlier.allocated,
    gem_revision: gemRevision,
    milestones: [
      { ...earlier, skills: linked(acceleration, casting) },
      { ...earlier, skills: linked(casting, acceleration) },
    ],
    skills: linked(casting, acceleration, hourglass),
  };
  const { $ } = await mountPlanner(t, { build });
  milestone($, 1).replace.onclick();
  assert.equal(changeText($), "Spark · Adds Hourglass");
  const references = $("replace-changes").children.filter((part) => part.dataset?.gameTip);
  assert.deepEqual(
    references.map((part) => part.textContent),
    ["Spark", "Hourglass"],
  );
  assert.match(references[0].dataset.gameTip, /^Spark\nSkill/);
  assert.match(references[1].dataset.gameTip, /^Hourglass\nSupport/);
  $("replace-milestone").close();
  milestone($, 0).replace.onclick();
  assert.equal(changeText($), "Spark · Adds Hourglass · Reorders supports");
});

test("replacement names a changed Traveller's Wisdom effect and announces Undo after the modal closes", async (t) => {
  const { $, click, editor } = await mountPlanner(t, {
    ascendancy: "Ranger3",
    build: { allocated: { 12183: true, 16433: "12795" } },
    character: "Ranger",
  });
  click("46454", { ctrlKey: true });
  $("travel-damage").click();
  click("18407", { metaKey: true });
  $("add-milestone").click();
  click("22419");
  $("node-travel-efficiency").click();
  $("close-node").click();
  milestone($).replace.onclick();
  assert.equal($("replace-before").textContent, $("replace-after").textContent);
  assert.match(changeText($), /5% increased Damage → 5% increased Cost Efficiency/);
  const dialog = $("replace-milestone");
  const exit = pendingReply();
  document.getAnimations = () => [{ effect: { target: dialog }, finished: exit.promise }];
  $("confirm-replace").click();
  assert.equal(editor.plan.milestones[0].allocated[22419], "efficiency");
  assert.ok(dialog.open);
  assert.doesNotMatch($("announcement").textContent, /Replaced/);
  exit.resolve();
  await settle();
  assert.equal(dialog.open, false);
  assert.match($("announcement").textContent, /Replaced.*Undo/);
  $("undo").click();
  assert.equal(editor.plan.milestones[0].allocated[22419], "damage");
});

test("replacing a milestone reviews the current build, preserves its instructions and later steps, and undoes in one edit", async (t) => {
  const first = { ...earlier, notes: "Keep this.", skills: [sparkRow] };
  const second = { ...earlier, notes: "Different note." };
  const build = {
    gem_revision: gemRevision,
    milestones: [first, second],
    notes: "Unchanged",
    sets: { 1: { 4739: true } },
    skills: [{ ...sparkRow, set: "2", supports: ["SupportGemArcaneTempo"] }],
  };
  const { $, editor } = await mountPlanner(t, { build });
  const original = editor.plan;
  const review = t.mock.fn();
  $("replace-milestone").addEventListener("dialog:open", review);
  milestone($).replace.onclick();
  assert.equal(review.mock.callCount(), 1);
  assert.equal($("replace-title").textContent, "1. Act 2");
  assert.match($("replace-before").textContent, /1 point · 1 skill · 1 support/);
  assert.equal($("replace-before").textContent, $("replace-after").textContent);
  assert.match(changeText($), /Shared → Set I/);
  assert.match(changeText($), /Spark.*All sets → Set II.*Projectile Acceleration → Rapid Casting I/);
  $("replace-milestone").close();
  $("confirm-replace").click();
  assert.equal(editor.history.current, original);
  assert.equal(editor.history.past.length, 0);

  milestone($, 1).open.onclick();
  assert.ok(editor.readOnly);
  milestone($).replace.onclick();
  $("confirm-replace").click();
  $("confirm-replace").click();
  const replaced = editor.plan;
  assert.equal(editor.readOnly, false);
  assert.equal(editor.history.past.length, 1);
  assert.equal(replaced.notes, build.notes);
  assert.deepEqual(replaced.milestones[0], { ...first, allocated: {}, sets: build.sets, skills: build.skills });
  assert.equal(replaced.milestones[1], original.milestones[1]);
  assert.equal(replaced.skills, original.skills);
  assert.equal(replaced.allocated, original.allocated);
  assert.equal(milestone($).replace.disabled, true);
  milestone($).replace.onclick();
  assert.equal(review.mock.callCount(), 2);
  $("undo").click();
  assert.equal(editor.plan, original);
  assert.equal(milestone($).replace.disabled, false);
  $("redo").click();
  assert.equal(editor.plan, replaced);
});

test("replacement drops obsolete sets and the last unused catalogue pin, and a stale confirmation cannot overwrite newer work", async (t) => {
  const first = { ...earlier, allocated: {}, notes: "Keep me", sets: { 1: { 4739: true } }, skills: [sparkRow] };
  const { $, editor } = await mountPlanner(t, { build: { gem_revision: gemRevision, milestones: [first] } });
  milestone($).replace.onclick();
  assert.match(changeText($), /Removes Spark/);
  renameMilestone($, 0, "Later title");
  $("confirm-replace").click();
  assert.deepEqual(editor.plan.milestones[0].skills, [sparkRow]);
  milestone($).replace.onclick();
  $("confirm-replace").click();
  assert.deepEqual(editor.plan.milestones, [{ allocated: {}, ascendancy: null, notes: "Keep me", title: "Later title" }]);
  assert.equal(editor.plan.gem_revision, undefined);
  $("undo").click();
  assert.equal(editor.plan.gem_revision, gemRevision);
  assert.deepEqual(editor.plan.milestones[0], { ...first, title: "Later title" });
});

const guide = {
  allocated: earlier.allocated,
  milestones: [
    { ...earlier, notes: "Take Spark." },
    { ...earlier, notes: "Later private advice" },
  ],
  notes: "Guide\nOverview",
};

function includeNotes($, action, checked) {
  const field = $(`${action}-notes`);
  field.checked = checked;
  field.dispatchEvent(new Event("change"));
}

test("a reload before blur preserves pending typing and distinguishes it from an earlier save with a lost reply", async (t) => {
  const session = tabStorage();
  const { $, editor } = await mountPlanner(t, { build: guide, session });
  const { el, recoveryKey } = editor.hook;
  el.isConnected = true;
  const first = pendingReply();
  editor.hook.pushEvent = () => first.promise;
  $("view-notes").click();
  const field = milestoneNote($);
  writeNote(field, "First edit");
  field.onblur();
  const sent = editor.history.current;
  writeNote(field, "A more recent draft");
  assert.equal(editor.queue.pending.length, 1);
  assert.ok(editor.notes.pending);
  assert.equal(window.dispatchEvent(new Event("beforeunload", { cancelable: true })), false);
  editor.hook.destroyed();
  const saved = JSON.parse(session.getItem(recoveryKey));
  assert.equal(saved.first.milestones[0].notes, "First edit");
  assert.equal(saved.plan.milestones[0].notes, "A more recent draft");
  el.dataset.plan = JSON.stringify({ ...sent, sequence: 2 });
  first.resolve({ sequence: 2 });
  const reloaded = { ...Planner, el, pushEvent: t.mock.fn((_, payload) => ({ sequence: payload.sequence + 1 })) };
  await reloaded.mounted();
  try {
    assert.equal(reloaded.editor.saveState, "interrupted");
    assert.equal(reloaded.editor.queue.sequence, 2);
    assert.equal(reloaded.editor.plan.milestones[0].notes, "A more recent draft");
    $("retry-save").click();
    await settle();
    assert.equal(reloaded.editor.queue.sequence, 3);
    assert.equal(reloaded.editor.unsaved, false);
    assert.equal(reloaded.pushEvent.mock.calls[0].arguments[1].milestones[0].notes, "A more recent draft");
  } finally {
    reloaded.destroyed();
  }
});

test("a delayed milestone note save leaves an in-progress rename and its focus target intact", async (t) => {
  const { $, editor } = await mountPlanner(t, { build: guide });
  const save = pendingReply();
  editor.hook.pushEvent = () => save.promise;
  $("view-notes").click();
  const field = milestoneNote($);
  writeNote(field, "Edited instructions");
  field.onblur();
  const button = milestone($, 1).rename;
  button.onclick();
  $("milestone-title").value = "In progress";
  save.resolve({ sequence: 2 });
  await settle();
  assert.equal($("milestone-form").hidden, false);
  assert.equal(milestone($, 1).rename, button);
  assert.equal($("milestone-title").value, "In progress");
});

test("a previous save cannot mark a pending note saved or clear a failure before a retry", async (t) => {
  const { $, editor } = await mountPlanner(t, { build: guide });
  const reply = pendingReply();
  editor.hook.pushEvent = t.mock.fn((_, draft) => ({ sequence: draft.sequence + 1 }));
  editor.hook.pushEvent.mock.mockImplementationOnce(() => reply.promise);
  $("view-notes").click();
  const overview = $("overview-text");
  writeNote(overview, "Overview A");
  overview.onblur();
  writeNote(overview, "Overview B");
  reply.resolve({ sequence: 2 });
  await settle();
  assert.equal(editor.saveState, "saving");
  assert.ok(editor.unsaved);
  editor.hook.pushEvent.mock.mockImplementationOnce(() => ({ error: "unavailable" }));
  overview.onblur();
  await settle();
  assert.equal(editor.saveState, "unavailable");
  writeNote(overview, "Overview C");
  assert.equal(editor.saveState, "unavailable");
  $("retry-save").click();
  await settle();
  assert.equal(editor.queue.sequence, 4);
  assert.deepEqual(
    editor.hook.pushEvent.mock.calls.map(({ arguments: [, payload] }) => payload.notes),
    ["Overview A", "Overview B", "Overview B", "Overview C"],
  );
  assert.equal(editor.unsaved, false);
});

test("native downloads opt into the overview and just the chosen milestone, resetting on snapshot changes and reopen", async (t) => {
  const { $, editor } = await mountPlanner(t, { build: guide });
  const link = $("export-download");
  const read = async () => JSON.parse(await resolveObjectURL(link.href).text());
  $("export-build").click();
  assert.equal($("export-notes").checked, false);
  assert.equal($("export-notes-description").textContent, "Build overview");
  assert.equal((await read()).description, undefined);
  includeNotes($, "export", true);
  const url = link.href;
  assert.equal((await read()).description, guide.notes);
  $("export-snapshot").change("0");
  assert.equal(resolveObjectURL(url), undefined);
  assert.equal($("export-notes").checked, false);
  assert.match($("export-notes-description").textContent, /“Act 2” \(milestone 1\)/);
  assert.equal((await read()).description, undefined);
  includeNotes($, "export", true);
  editor.hook.updated();
  assert.equal((await read()).description, "Guide\nOverview\n\nTake Spark.");
  assert.doesNotMatch(JSON.stringify(await read()), /Later private/);
  $("export-snapshot").change("1");
  assert.equal((await read()).description, undefined);
  includeNotes($, "export", true);
  assert.equal((await read()).description, "Guide\nOverview\n\nLater private advice");
  $("export-dialog").close();
  milestone($).open.onclick();
  $("export-build-mobile").click();
  assert.equal($("export-snapshot").value, "0");
  assert.equal((await read()).description, undefined);
  assert.equal(editor.history.past.length, 0);
});

test("sharing caches both variants of the same account revision without exposing text or reusing an opted-in link", async (t) => {
  const { $, editor } = await mountPlanner(t, { build: guide });
  const withNotes = `/s/${"b".repeat(32)}`;
  const send = t.mock.fn((_, payload) => ({ path: payload.include_notes ? withNotes : sharePath }));
  editor.hook.pushEvent = send;
  $("share-build").click();
  assert.match($("share-notes-description").textContent, /Build overview and 2 milestone notes/);
  assert.equal($("share-notes").checked, false);
  $("publish-build").click();
  await settle();
  assert.equal($("share-url").value, `https://yap.test${sharePath}`);
  includeNotes($, "share", true);
  assert.equal($("share-url").value, "");
  assert.ok($("copy-link").hidden);
  $("publish-build").click();
  await settle();
  assert.deepEqual(send.mock.calls[1].arguments, ["share", { include_notes: true, sequence: 1, source: "account" }]);
  assert.equal($("share-url").value, `https://yap.test${withNotes}`);
  $("share-dialog").close();
  $("share-build-mobile").click();
  assert.equal($("share-notes").checked, false);
  assert.equal($("share-url").value, `https://yap.test${sharePath}`);
  includeNotes($, "share", true);
  assert.equal($("share-url").value, `https://yap.test${withNotes}`);
  assert.equal(send.mock.callCount(), 2);
});

test("copying links cannot race an earlier clipboard write, even across a dialog close", async (t) => {
  const { $, editor } = await mountPlanner(t, { build: guide });
  const guided = `/s/${"g".repeat(32)}`;
  editor.hook.pushEvent = (_, payload) => ({ path: payload.include_notes ? guided : sharePath });
  $("share-build").click();
  for (const include of [false, true]) {
    includeNotes($, "share", include);
    $("publish-build").click();
    await settle();
  }
  const pending = pendingReply();
  const clipboard = [];
  window.navigator = {
    clipboard: {
      writeText: async (url) => {
        if (url.endsWith(guided)) await pending.promise;
        clipboard.push(url);
      },
    },
  };
  $("copy-link").click();
  const guarded = $("share-notes").disabled;
  $("share-dialog").close();
  $("share-build").click();
  assert.equal($("share-notes").checked, false);
  $("copy-link").click();
  await settle();
  pending.resolve();
  await settle();
  assert.deepEqual(clipboard, [`https://yap.test${guided}`]);
  assert.ok(guarded);
  assert.equal($("share-notes").disabled, false);
  assert.equal($("copy-link").disabled, false);
  assert.notEqual($("share-message").textContent, "Link copied.");
  $("copy-link").click();
  await settle();
  assert.equal(clipboard.at(-1), `https://yap.test${sharePath}`);
  assert.equal($("share-message").textContent, "Link copied.");
});

test("an opted-in response arriving after closing and reopening cannot leak through the default link", async (t) => {
  const { $, editor } = await mountPlanner(t, { build: guide });
  const reply = pendingReply();
  editor.hook.pushEvent = () => reply.promise;
  $("share-build").click();
  includeNotes($, "share", true);
  $("publish-build").click();
  assert.ok($("share-notes").disabled);
  $("share-dialog").close();
  $("share-build").click();
  reply.resolve({ path: sharePath });
  await settle();
  assert.equal($("share-notes").checked, false);
  assert.equal($("share-notes").disabled, false);
  assert.equal($("share-url").value, "");
  assert.ok($("share-result").hidden);
});

test("device sharing verifies the full saved guide but removes all notes before upload by default", async (t) => {
  const storage = tabStorage();
  const { $, editor } = await mountPlanner(t, { account: false, build: guide, storage });
  const key = "yap:plan:1:spark";
  const send = t.mock.fn(() => ({ path: sharePath }));
  editor.hook.pushEvent = send;
  storage.setItem(key, JSON.stringify({ ...editor.plan, notes: "Stale" }));
  $("share-build").click();
  $("publish-build").click();
  assert.equal(send.mock.callCount(), 0);
  storage.setItem(key, JSON.stringify(editor.plan));
  $("publish-build").click();
  await settle();
  const bare = send.mock.calls[0].arguments[1];
  assert.doesNotMatch(JSON.stringify(bare), /notes|Overview|Spark\.|Later private/);
  assert.deepEqual(bare.plan.milestones, [earlier, earlier]);
  includeNotes($, "share", true);
  $("publish-build").click();
  const guided = send.mock.calls[1].arguments[1];
  assert.equal(guided.include_notes, true);
  assert.equal(guided.plan.notes, guide.notes);
  assert.deepEqual(guided.plan.milestones, guide.milestones);
  assert.deepEqual(editor.plan.milestones, guide.milestones);
});

test("Escape immediately prevents replacement, publication and download while dialogs animate out", async (t) => {
  const { $, editor } = await mountPlanner(t, { build: { ...guide, allocated: {} } });
  const send = t.mock.fn();
  editor.hook.pushEvent = send;
  const cancel = async (id, activate) => {
    const dialog = $(id);
    const exit = pendingReply();
    document.getAnimations = () => [{ effect: { target: dialog }, finished: exit.promise }];
    dialog.dispatchEvent(new Event("cancel"));
    assert.ok(dialog.open);
    assert.ok(dialog.classList.contains("closing"));
    activate();
    exit.resolve();
    await settle();
    assert.equal(dialog.open, false);
  };
  milestone($).replace.onclick();
  await cancel("replace-milestone", () => $("confirm-replace").click());
  assert.equal(editor.history.past.length, 0);
  $("share-build").click();
  includeNotes($, "share", true);
  await cancel("share-dialog", () => $("publish-build").click());
  assert.equal(send.mock.callCount(), 0);
  milestone($).open.onclick();
  $("export-build").click();
  includeNotes($, "export", true);
  const download = new Event("click", { cancelable: true });
  await cancel("export-dialog", () => $("export-download").dispatchEvent(download));
  assert.equal(download.defaultPrevented, true);
});

test("a queued close event cannot cancel a later replacement review", async (t) => {
  const { $, editor } = await mountPlanner(t, { build: { milestones: [earlier] } });
  milestone($).replace.onclick();
  const dialog = $("replace-milestone");
  dialog.dispatchEvent(new Event("close"));
  assert.ok(dialog.open);
  $("confirm-replace").click();
  assert.deepEqual(editor.plan.milestones[0].allocated, {});
});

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
  $("share-dialog").close();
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
  const build = { milestones: [guide.milestones[0]], notes: guide.notes, sequence: 5 };
  const { $, editor } = await mountPlanner(t, { account: false, build, shared: true, storage });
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
  assert.equal(copy.notes, build.notes);
  assert.deepEqual(copy.milestones, build.milestones);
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
  $("share-dialog").close();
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

test("when a grant changes with the choice each card shows its own action", async (t) => {
  const { $, editor, tree } = await mountPlanner(t, { ascendancy: "Shadow1", character: "Shadow" });
  const node = tree.nodes.get("11312");
  const source = ["Grants Skill: <underline>{Into The Shadows}"];
  const variant = (entry, name) => {
    const tabs = [{ description: "Only for this choice.", name }];
    readEffects(entry, source, new Map(), { grants: { "Into The Shadows": { description: "Enter Stealth.", tabs } } });
  };
  variant(node, "Default action");
  for (const opt of node.options.values()) variant(opt, `Action ${opt.key}`);
  editor.details.select(node);
  const names = (part) =>
    descendants(part)
      .filter((child) => child.className === "related")
      .map((child) => child.children[0].textContent);
  assert.deepEqual(names($("node-effects")), []);
  const cards = descendants($("node-choices")).filter((part) => part.className === "option");
  assert.deepEqual(cards.map(names), [["Action 176"], ["Action 7897"]]);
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
