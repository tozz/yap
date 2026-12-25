import { setCount } from "./allocations.js";
import { patch } from "./gems.js";

export const maxPriorities = 6;
export const slotNames = {
  amulet: "Amulet",
  belt: "Belt",
  body: "Body armour",
  boots: "Boots",
  charm1: "Charm 1",
  charm2: "Charm 2",
  charm3: "Charm 3",
  gloves: "Gloves",
  helmet: "Helmet",
  life: "Life flask",
  main1: "Main hand I",
  main2: "Main hand II",
  main3: "Main hand III",
  mana: "Mana flask",
  off1: "Off hand I",
  off2: "Off hand II",
  off3: "Off hand III",
  ring1: "Ring 1",
  ring2: "Ring 2",
};
export const slots = Object.keys(slotNames);
export const thirdSet = ["main3", "off3"];

export function latestGear(dataset, version) {
  return JSON.parse(dataset.gear ?? "{}")[patch(version)];
}

export function usesGear(plan) {
  return plan.gear !== undefined || (Array.isArray(plan.milestones) && plan.milestones.some((step) => step?.gear !== undefined));
}

export function gearCount(plan) {
  const count = Object.keys(plan.gear ?? {}).length;
  return `${count} ${count === 1 ? "target" : "targets"}`;
}

export function unique(id) {
  return id.startsWith("unique:");
}

export function itemName(item) {
  return item.variant ? `${item.name} (${item.variant})` : item.name;
}

// Canonical order matters for device recovery after a database round trip.
// The ordering of priorities is part of the author's recommendation.
function ordered(target) {
  const result = { item: target.item };
  if (target.stats) result.stats = target.stats;
  if (target.importance) result.importance = target.importance;
  if (target.interim) result.interim = ordered(target.interim);
  return result;
}

export function orderedGear(gear) {
  return Object.fromEntries(slots.filter((key) => gear[key]).map((key) => [key, ordered(gear[key])]));
}

export function changeLabel(before, after) {
  if (!before) return after ? "New" : "";
  if (!after) return "Cleared";
  return JSON.stringify(ordered(before)) === JSON.stringify(ordered(after)) ? "" : "Changed";
}

export function gearChanges(before, after) {
  return slots.filter((key) => changeLabel(before?.gear?.[key], after.gear?.[key]));
}

export function gearSummary(tree, before, after) {
  return gearChanges(before, after).map((key) => {
    const from = before.gear?.[key];
    const to = after.gear?.[key];
    const name = (target) => itemName(tree.equipment.items.get(target.item));
    const label = slotNames[key];
    if (!from) return `${label} · Adds ${name(to)}`;
    if (!to) return `${label} · Clears ${name(from)}`;
    if (from.item !== to.item) return `${label} · ${name(from)} → ${name(to)}`;
    const changes = [];
    if (from.importance !== to.importance) changes.push(to.importance);
    if (JSON.stringify(from.stats) !== JSON.stringify(to.stats)) changes.push("priorities");
    if (changeLabel(from.interim, to.interim)) changes.push("interim item");
    return `${label} · ${name(to)} · Changes ${changes.join(" and ")}`;
  });
}

function validSelection(value, interim) {
  if (!value || typeof value !== "object" || Array.isArray(value)) return false;
  if (typeof value.item !== "string" || value.item.length > 512 || !/^(?:base|type|unique):.+$/.test(value.item)) return false;
  const count = Object.keys(value).length;
  if (unique(value.item)) {
    return interim ? count === 1 : count === 2 && ["essential", "upgrade"].includes(value.importance);
  }
  const { stats } = value;
  return (
    count === 2 &&
    Array.isArray(stats) &&
    stats.length <= maxPriorities &&
    new Set(stats).size === stats.length &&
    stats.every((stat) => typeof stat === "string")
  );
}

function validShape(target) {
  if (!target || typeof target !== "object" || Array.isArray(target)) return false;
  const { interim, ...primary } = target;
  if (!validSelection(primary, false)) return false;
  if (interim === undefined) return true;
  return (
    validSelection(interim, true) && (primary.item !== interim.item || JSON.stringify(primary.stats) !== JSON.stringify(interim.stats))
  );
}

export function validTarget(items, slot, target) {
  function allowed(value) {
    const item = items.get(value.item);
    return !!item?.slots.includes(slot) && (!value.stats || value.stats.every((stat) => Object.hasOwn(item.stats, stat)));
  }
  return validShape(target) && allowed(target) && (!target.interim || allowed(target.interim));
}

export function validGear(tree, plan) {
  const { gear } = plan;
  if (gear === undefined) return true;
  if (!tree.equipment || !gear || typeof gear !== "object" || Array.isArray(gear)) return false;
  const third = setCount(tree, plan) === 3;
  const entries = Object.entries(gear);
  return (
    entries.length > 0 &&
    entries.every(([slot, value]) => (third || !thirdSet.includes(slot)) && validTarget(tree.equipment.items, slot, value))
  );
}

export function validGearRevision(tree, plan) {
  if (!usesGear(plan)) return plan.gear_revision === undefined;
  return !!tree.equipment && plan.gear_revision === tree.equipment.revision;
}

export function setTarget(plan, revision, slot, target) {
  const gear = { ...plan.gear };
  if (target) gear[slot] = target;
  else delete gear[slot];
  const next = { ...plan };
  if (Object.keys(gear).length) {
    next.gear = gear;
    next.gear_revision = revision;
  } else delete next.gear;
  if (!usesGear(next)) delete next.gear_revision;
  return next;
}

export function gearRequest(hook, tree, revision, event, data) {
  return hook.pushEvent(event, { ...data, revision, tree: tree.revision }).then((reply) => {
    if (!reply || reply.error) throw new Error("Gear unavailable");
    return reply;
  });
}

// Only fetch presentation data for items in this build. Upgrades ask
// the server to resolve the old IDs against the candidate catalogue.
export async function fetchItems(hook, tree, revision, ids, from) {
  const reply = await gearRequest(hook, tree, revision, "gear_items", { from, items: ids });
  if (reply.revision !== revision) throw new Error("Gear revision mismatch");
  return reply;
}

// Inspect the whole stored setup before looking up items or projecting a
// device copy. A damaged draft mustn't hide a healthy save or copy partly.
export function gearReferences(plan) {
  if (typeof plan.gear_revision !== "string" || !/^[0-9a-f]{64}$/.test(plan.gear_revision)) return null;
  if (plan.milestones !== undefined && !Array.isArray(plan.milestones)) return null;
  const refs = new Set();
  for (const step of [plan, ...(plan.milestones ?? [])]) {
    if (!step || typeof step !== "object" || Array.isArray(step)) return null;
    const { gear } = step;
    if (gear === undefined) continue;
    if (!gear || typeof gear !== "object" || Array.isArray(gear) || !Object.keys(gear).length) return null;
    for (const [slot, target] of Object.entries(gear)) {
      if (!Object.hasOwn(slotNames, slot) || !validShape(target)) return null;
      refs.add(target.item);
      if (target.interim) refs.add(target.interim.item);
    }
  }
  return refs.size ? [...refs] : null;
}

export async function loadEquipment(hook, tree, plan, signal, revision = plan.gear_revision) {
  const keys = gearReferences(plan);
  if (!keys) return null;
  if (typeof revision !== "string" || !/^[0-9a-f]{64}$/.test(revision)) throw new Error("Missing Gear catalogue");
  const items = new Map();
  const mapping = new Map();
  let version;
  for (let i = 0; i < keys.length; i += 64) {
    signal.throwIfAborted();
    const batch = keys.slice(i, i + 64);
    const reply = await fetchItems(hook, tree, revision, batch, plan.gear_revision);
    version = reply.version;
    for (const id of batch) {
      const item = reply.items[id];
      if (!item) continue;
      items.set(item.id, item);
      mapping.set(id, item.id);
    }
  }
  return { items, mapping, revision, version };
}

// Pruning and reconnecting a route can lead to different set counts.
// Explain unavailable targets for each version of the upgrade separately.
export function reportLockedGear(tree, plan, changes) {
  if (!plan.gear || setCount(tree, plan) === 3) return;
  for (const slot of thirdSet) {
    const item = tree.equipment.items.get(plan.gear[slot]?.item);
    if (item) changes.push(`${slotNames[slot]} · ${itemName(item)} requires set III. Move or clear this target before upgrading.`);
  }
}

export function upgradeGear(tree, next, draft, changes) {
  delete draft.gear_revision;
  if (!draft.gear) return;
  const gear = {};
  draft.gear_revision = next.equipment.revision;
  for (const [slot, target] of Object.entries(draft.gear)) {
    const update = (original, label) => {
      const before = tree.equipment.items.get(original.item);
      const after = next.equipment.items.get(next.equipment.mapping.get(original.item));
      if (!after?.slots.includes(slot)) {
        changes.push(`${label} · ${itemName(before)} unavailable. Change this target before upgrading.`);
        // Keep the candidate invalid even if the old numeric ID was reused.
        return { ...original, item: null };
      }
      if (itemName(before) !== itemName(after)) changes.push(`${label} · ${itemName(before)} → ${itemName(after)}`);
      if (before.detail !== after.detail || JSON.stringify(before.effects) !== JSON.stringify(after.effects)) {
        changes.push(`${label} · ${itemName(after)} details changed`);
      }
      for (const stat of original.stats ?? []) {
        if (!Object.hasOwn(after.stats, stat))
          changes.push(`${label} · ${before.stats[stat]} is no longer available on ${itemName(after)}`);
        else if (before.stats[stat] !== after.stats[stat]) changes.push(`${label} · ${before.stats[stat]} → ${after.stats[stat]}`);
      }
      return { ...original, item: after.id };
    };
    gear[slot] = update(target, slotNames[slot]);
    if (target.interim) gear[slot].interim = update(target.interim, `${slotNames[slot]} interim`);
  }
  draft.gear = gear;
}
