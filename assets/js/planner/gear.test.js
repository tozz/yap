import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { gunzipSync } from "node:zlib";
import { gameFile } from "./game_file.js";
import { changeLabel, gearSummary, loadEquipment, slots, validTarget } from "./gear.js";
import { gearIcon, retryGearIcons } from "./gear_picker.js";
import { snapshotKey } from "./milestones.js";
import { persistedPlan, readBuild, readLocal, writeLocal } from "./saves.js";
import { compare, makeTree, validPlan } from "./tree.js";

const revision = "1a72b08b75823aae3110523a81f164a99511e7e7";
const file = new URL(`../../../priv/trees/${revision}.json.gz`, import.meta.url);
const data = JSON.parse(gunzipSync(readFileSync(file)));
data.choices = JSON.parse(readFileSync(new URL(`${revision}-choices.json`, file))).choices;
const pin = "f".repeat(64);

test("a missing icon falls back to the slot symbol and becomes visible for a later lazy retry", (t) => {
  globalThis.document = {
    createElement: () => ({
      append(child) {
        this.children.push(child);
      },
      children: [],
      dataset: {},
      setAttribute() {},
    }),
  };
  t.after(() => delete globalThis.document);
  const icon = gearIcon("ring1", { icon: "/gear/versions/test.webp" });
  const [symbol, img] = icon.children;
  assert.match(symbol.className, /ring-diamond/);
  img.onerror();
  assert.equal(img.hidden, true);
  assert.equal(symbol.hidden, false);
  retryGearIcons({ querySelectorAll: () => [img] });
  assert.equal(img.hidden, false);
  img.onload();
  assert.equal(symbol.hidden, true);
});
const next = "e".repeat(64);
const ring = { item: "type:Ring", stats: ["life", "fire"] };
const unique = { importance: "essential", interim: ring, item: "unique:111" };
const initial = { allocated: {}, ascendancy: null, gear: { ring1: unique }, notes: "Private", title: "Act 2" };
const plan = {
  allocated: {},
  ascendancy: null,
  class: "Ranger",
  gear_revision: pin,
  id: "device",
  milestones: [initial],
  name: "Ranger",
  notes: "Private",
  revision,
  sequence: 0,
};

function equipment(revision, moved = "unique:111") {
  return {
    items: new Map([
      [
        "type:Ring",
        { id: "type:Ring", name: "Any Ring", slots: ["ring1", "ring2"], stats: { fire: "Fire Resistance", life: "Maximum Life" } },
      ],
      [moved, { id: moved, name: "My ring", slots: ["ring1", "ring2"], stats: {} }],
    ]),
    mapping: new Map([
      ["type:Ring", "type:Ring"],
      ["unique:111", moved],
    ]),
    revision,
    version: "1.0.1",
  };
}

const tree = { ...makeTree(data, "Ranger"), equipment: equipment(pin) };

test("native gear hints map every slot once, keeping the belt row and unlocked weapon sets distinct", () => {
  const locations = {
    amulet: "Amulet1",
    belt: "Belt1",
    body: "BodyArmour1",
    boots: "Boots1",
    charm1: "Flask1/2",
    charm2: "Flask1/3",
    charm3: "Flask1/4",
    gloves: "Gloves1",
    helmet: "Helm1",
    life: "Flask1/0",
    main1: "Weapon1",
    main2: "Weapon2",
    main3: "Weapon3",
    mana: "Flask1/1",
    off1: "Offhand1",
    off2: "Offhand2",
    off3: "Offhand3",
    ring1: "Ring1",
    ring2: "Ring2",
  };
  assert.deepEqual(Object.keys(locations).sort(), slots);
  const duelist = { ...makeTree(data, "Duelist"), equipment: equipment(pin) };
  const gear = {};
  for (const slot of slots) {
    const item = `type:${slot}`;
    duelist.equipment.items.set(item, { id: item, name: slot, slots: [slot], stats: {} });
    gear[slot] = { item, stats: [] };
  }
  const build = { ...plan, allocated: { 34463: true, 50042: true }, ascendancy: "Duelist1", class: "Duelist", gear };
  const report = gameFile(duelist, build);
  assert.deepEqual(report.errors, []);
  const actual = report.file.inventory_slots.map(({ inventory_id, slot_x, slot_y, additional_text }) => {
    assert.equal(slot_y ?? 0, 0);
    return [additional_text, slot_x === undefined ? inventory_id : `${inventory_id}/${slot_x}`];
  });
  assert.equal(new Set(actual.map(([, position]) => position)).size, slots.length);
  assert.deepEqual(Object.fromEntries(actual), locations);
  assert.equal(gameFile(duelist, { ...build, allocated: {} }).file, undefined);
});

test("the selected unique uses its game key, while ordered interim stats and the display name stay in one hint", () => {
  const eq = equipment(pin);
  eq.items.get(unique.item).unique_name = "Original name";
  const report = gameFile({ ...tree, equipment: eq }, plan, 0);
  assert.deepEqual(report.errors, []);
  assert.deepEqual(report.file.inventory_slots, [
    {
      additional_text: "My ring · Essential\n\nUntil then · Any Ring\n1. Maximum Life\n2. Fire Resistance",
      inventory_id: "Ring1",
      unique_name: "Original name",
    },
  ]);
  assert.equal(report.textOnly.size, 0);
  assert.match(report.summary, /1 gear target$/);
  assert.doesNotMatch(JSON.stringify(report.file), /Private|type:|unique:|item_class|importance|gear_revision/);
  assert.equal(gameFile(tree, plan).file, undefined);
  assert.equal(gameFile(tree, { ...plan, gear_revision: next }, 0).file, undefined);
});

test("a variant and an interim unique are text hints and never choose a different named unique", () => {
  const eq = equipment(pin);
  eq.items.get(unique.item).variant = "Variant 2";
  eq.items.set("unique:200", { id: "unique:200", name: "Other", slots: ["ring1", "ring2"], stats: {}, unique_name: "Other" });
  const interim = { item: "unique:200" };
  const gear = { ring1: { ...unique, interim }, ring2: { ...ring, interim } };
  const report = gameFile({ ...tree, equipment: eq }, { ...plan, gear });
  assert.deepEqual(report.file.inventory_slots, [
    { additional_text: "My ring (Variant 2) · Essential\n\nUntil then · Other", inventory_id: "Ring1" },
    { additional_text: "Any Ring\n1. Maximum Life\n2. Fire Resistance\n\nUntil then · Other", inventory_id: "Ring2" },
  ]);
  assert.deepEqual([...report.textOnly], ["Ring 1 · My ring (Variant 2)"]);
  const invalid = { ...plan, gear: { ring1: { ...ring, stats: ["missing"] }, ring2: unique } };
  assert.equal(gameFile(tree, invalid).file, undefined);
});

test("the same base with different interim priorities needs one warning, and a distinct Words key needs none", () => {
  const eq = equipment(pin);
  const rare = { ...ring, item: "base:GoldRing" };
  eq.items.set(rare.item, { ...eq.items.get(ring.item), id: rare.item, name: "Gold Ring", variant: "Variant 2" });
  Object.assign(eq.items.get(unique.item), { unique_name: "Distinct", variant: "Variant 1" });
  const gear = {
    ring1: { ...rare, interim: { ...rare, stats: ["fire"] } },
    ring2: { importance: "upgrade", item: unique.item },
  };
  const report = gameFile({ ...tree, equipment: eq }, { ...plan, gear });
  assert.deepEqual([...report.textOnly], ["Ring 1 · Gold Ring (Variant 2)"]);
  assert.match(report.file.inventory_slots[0].additional_text, /Maximum Life.*Until then.*1. Fire Resistance/s);
  assert.equal(report.file.inventory_slots[1].unique_name, "Distinct");
});

test("the browser rejects forged slots, unknown priority ids, invalid nested targets and unpinned milestones", () => {
  assert.equal(validPlan(tree, plan), true);
  assert.equal(validPlan(tree, { ...plan, gear_revision: undefined }), false);
  assert.equal(validPlan(tree, { ...plan, gear_revision: next }), false);
  assert.equal(validPlan(tree, { ...plan, milestones: [] }), false);
  for (const gear of [
    null,
    {},
    [],
    "invalid",
    { boots: ring },
    { ring1: [] },
    { ring1: { ...ring, stats: ["life", "life"] } },
    { ring1: { ...ring, stats: ["constructor"] } },
    { ring1: { ...ring, item: "unique:111" } },
    { ring1: { ...ring, interim: ring } },
    { ring1: { ...unique, interim: unique } },
    { ring1: { ...unique, importance: "unsupported" } },
    { ring1: { ...unique, interim: { item: "unique:111" } } },
    { ring1: { ...unique, notes: "hidden text" } },
  ]) {
    assert.equal(validPlan(tree, { ...plan, gear }), false);
    assert.equal(validPlan(tree, { ...plan, milestones: [{ ...initial, gear }] }), false);
  }
  assert.equal(validTarget(tree.equipment.items, "ring2", { ...ring, interim: { item: "unique:111" } }), true);
});

test("gear order survives a database round trip while priorities, requirement and interim are meaningful edits", () => {
  const reversed = { item: ring.item, stats: ["life", "fire"] };
  const reordered = { importance: "essential", interim: reversed, item: unique.item };
  assert.equal(changeLabel(unique, reordered), "");
  assert.equal(
    snapshotKey({ ...initial, gear: { ring1: unique, ring2: ring } }),
    snapshotKey({ ...initial, gear: { ring1: reordered, ring2: ring } }),
  );
  assert.equal(changeLabel(unique, { ...unique, importance: "upgrade" }), "Changed");
  assert.equal(changeLabel(unique, { ...unique, interim: { ...ring, stats: ["fire", "life"] } }), "Changed");
  assert.equal(changeLabel(ring, null), "Cleared");
  assert.equal(changeLabel(undefined, ring), "New");
});

test("a device write, notes-free share and interrupted account recovery keep the full gear snapshot", (t) => {
  const memory = new Map();
  const storage = { getItem: (key) => memory.get(key) ?? null, setItem: (key, value) => memory.set(key, value) };
  assert.equal(writeLocal(storage, plan).sequence, 1);
  const local = readLocal(storage, plan.id);
  assert.equal(local.gear_revision, pin);
  assert.deepEqual(writeLocal(storage, { ...local, gear_revision: next }), { error: "conflict" });
  const projection = persistedPlan(local, 1, { includeNotes: false });
  assert.equal(projection.notes, undefined);
  assert.equal(projection.milestones[0].notes, undefined);
  assert.equal(projection.gear_revision, pin);
  assert.deepEqual(projection.milestones[0].gear, initial.gear);
  const saved = {
    ...local,
    milestones: [
      { ...initial, gear: { ring1: { importance: "essential", interim: { item: ring.item, stats: ring.stats }, item: "unique:111" } } },
    ],
  };
  globalThis.window = { sessionStorage: storage };
  t.after(() => delete globalThis.window);
  storage.setItem("recovery", JSON.stringify({ account: true, first: plan, plan: { ...plan, name: "Edited" } }));
  const result = readBuild("recovery", { id: plan.id, plan: JSON.stringify(saved), userId: "owner" });
  assert.equal(result.pending.sequence, 1);
  assert.deepEqual(result.pending.milestones, [initial]);
});

test("copying from a device rejects damaged Gear instead of dropping slots or extra properties", () => {
  for (const gear of [
    { ring1: ring, ring2: null },
    { other: ring, ring1: ring },
    { ring1: { ...ring, custom: "Not part of a target" } },
    { ring1: { ...unique, interim: { ...ring, notes: "private" } } },
    null,
  ]) {
    assert.throws(() => persistedPlan({ ...plan, gear }, 1), /Gear/);
    assert.throws(() => persistedPlan({ ...plan, milestones: [{ ...initial, gear }] }, 1), /Gear/);
  }
});

test("the selected Gear comparison persists across sharing, recovery and upgrade copies", () => {
  const selected = { ...plan, gear_baseline: 1, milestones: [initial, { ...initial, gear: { ring2: ring }, title: "Maps" }] };
  assert.equal(validPlan(tree, selected), true);
  const projected = persistedPlan(selected, 1, { includeNotes: false });
  assert.equal(projected.gear_baseline, 1);
  assert.equal(projected.milestones[0].gear_baseline, undefined);
  const upgraded = compare(tree, projected, { ...tree, equipment: equipment(next) });
  assert.equal(upgraded.valid, true);
  assert.equal(upgraded.candidate.gear_baseline, 1);
  const moved = { ...selected, gear_baseline: 2, milestones: selected.milestones.toReversed() };
  assert.equal(validPlan(tree, moved), true);
  assert.equal(persistedPlan(moved, 2).gear_baseline, 2);
  for (const gear_baseline of [-1, 3, "1", null, 0.5]) assert.equal(validPlan(tree, { ...selected, gear_baseline }), false);
  for (const milestones of [undefined, []]) {
    const empty = { ...selected, gear: initial.gear, gear_baseline: undefined, milestones };
    assert.equal(validPlan(tree, empty), true);
    for (const gear_baseline of [0, 1]) assert.equal(validPlan(tree, { ...empty, gear_baseline }), false);
  }
});

test("the replacement summary distinguishes same-name variants", () => {
  const gearTree = { equipment: equipment(pin) };
  const step = (num) => {
    const item = `unique:${363 + num}`;
    gearTree.equipment.items.set(item, { name: "Guiding Palm", variant: `Variant ${num}` });
    return { gear: { main1: { importance: "essential", item } } };
  };
  assert.deepEqual(gearSummary(gearTree, step(1), step(2)), ["Main hand I · Guiding Palm (Variant 1) → Guiding Palm (Variant 2)"]);
});

test("an upgrade explains third-set targets blocked by lost access in the build and each milestone", () => {
  const before = { ...makeTree(data, "Duelist"), equipment: equipment(pin) };
  const bow = { item: "type:Bow", stats: [] };
  before.equipment.items.set(bow.item, { id: bow.item, name: "Any Bow", slots: ["main3"], stats: {} });
  before.equipment.mapping.set(bow.item, bow.item);
  const step = { allocated: { 34463: true, 50042: true }, ascendancy: "Duelist1", gear: { main3: bow } };
  const build = { ...plan, class: "Duelist", ...step, milestones: [{ ...step, title: "Maps" }] };
  assert.equal(validPlan(before, build), true);
  const latest = { ...before, choices: { ...before.choices, manifold: null } };
  const result = compare(before, build, latest);
  assert.equal(result.valid, false);
  assert.match(result.changes[0], /^Main hand III.*Any Bow.*before upgrading/);
  assert.match(result.changes[1], /Maps.*Main hand III.*Any Bow/);
  assert.equal(result.repair, null);
});

test("an upgrade maps moved unique IDs, reports a lost interim priority and blocks a reused ID", () => {
  const latest = { ...tree, equipment: equipment(next, "unique:250") };
  const result = compare(tree, plan, latest);
  assert.equal(result.valid, true);
  assert.equal(result.candidate.gear_revision, next);
  assert.equal(result.candidate.milestones[0].gear.ring1.item, "unique:250");
  assert.equal(result.candidate.milestones[0].notes, "Private");
  assert.equal(plan.milestones[0].gear.ring1.item, "unique:111");
  latest.equipment.items.get("type:Ring").stats = { life: "Maximum Life" };
  const lost = compare(tree, plan, latest);
  assert.equal(lost.valid, false);
  assert.match(lost.changes.join(" "), /Act 2.*Ring 1 interim.*Fire Resistance/);
  latest.equipment = equipment(next);
  latest.equipment.mapping.delete("unique:111");
  const unavailable = compare(tree, plan, latest);
  assert.equal(unavailable.valid, false);
  assert.match(unavailable.changes.join(" "), /Act 2.*My ring unavailable/);
});

test("loading only selected references deduplicates targets and respects the server batch limit", async () => {
  const ids = Array.from({ length: 100 }, (_, i) => `unique:${i}`);
  const draft = { ...plan, milestones: ids.map((item) => ({ ...initial, gear: { ring1: { ...unique, item }, ring2: ring } })) };
  const requests = [];
  const hook = {
    pushEvent: async (name, payload) => {
      assert.equal(name, "gear_items");
      requests.push(payload);
      return { items: Object.fromEntries(payload.items.map((id) => [id, { id }])), revision: pin, version: "1.0.1" };
    },
  };
  const catalogue = await loadEquipment(hook, tree, draft, new AbortController().signal);
  assert.equal(catalogue.items.size, 101);
  assert.deepEqual(
    requests.map((r) => r.items.length),
    [64, 37],
  );
  assert.deepEqual(Object.keys(requests[0]).sort(), ["from", "items", "revision", "tree"]);
  await assert.rejects(loadEquipment(hook, tree, draft, AbortSignal.abort()));
  assert.equal(requests.length, 2);
});
