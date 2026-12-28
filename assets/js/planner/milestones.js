import { budget, validAllocation } from "./allocations.js";
import { nodeAt } from "./ascendancies.js";
import { gearSummary, orderedGear, usesGear, validGear } from "./gear.js";
import { setName, usesGems, validSkills } from "./gems.js";

export const maxMilestones = 100;
export const overviewLimit = 8000;
export const milestoneNoteLimit = 2000;
const fields = ["title", "notes", "ascendancy", "allocated", "sets", "skills", "gear"];

export function validNotes(text, limit) {
  return text === undefined || (typeof text === "string" && text.length <= limit && text.isWellFormed() && !text.includes("\0"));
}

export function validName(name) {
  return (
    typeof name === "string" &&
    name.isWellFormed() &&
    !name.includes("\0") &&
    /[^\p{White_Space}\uFEFF\u180E]/u.test(name) &&
    Array.from(name).length <= 60
  );
}

export function pointLabel(tree, plan) {
  const count = budget(tree, plan).passive;
  return `${count} ${count === 1 ? "point" : "points"}`;
}

export function milestoneLabel(entry, index) {
  return `${index + 1}. ${entry.title}`;
}

export function snapshot({ allocated, ascendancy, sets, skills, gear }) {
  const entry = { allocated, ascendancy };
  if (sets) entry.sets = sets;
  if (skills) entry.skills = skills;
  if (gear) entry.gear = gear;
  return entry;
}

// Titles and instructions belong to a position in the guide, never to the
// allocation being captured, upgraded or restored as the current build.
export function milestoneWithSnapshot(entry, source) {
  const result = { ...snapshot(source), title: entry.title };
  if (entry.notes !== undefined) result.notes = entry.notes;
  return result;
}

// Database and device saves may order the properties of a skill differently.
function skillKey({ id, set, supports }) {
  return JSON.stringify([id, set, supports]);
}

const branches = ["1", "2", "3"];

export function snapshotKey({ ascendancy, allocated, sets, skills, gear }) {
  return JSON.stringify([
    ascendancy,
    allocated,
    ...branches.map((set) => sets?.[set] ?? {}),
    skills?.map(skillKey),
    gear && orderedGear(gear),
  ]);
}

function passiveChoice(node, value) {
  const option = node.options?.get(value);
  const label = option ? (option.child ? option.name : option.stats.join(" · ")) : (node.travel?.get(value)?.text ?? node.name);
  return { label, node, value };
}

function passiveChanges(tree, before, after) {
  const changes = [];
  for (const set of ["", ...branches]) {
    const from = set ? before.sets?.[set] : before.allocated;
    const to = set ? after.sets?.[set] : after.allocated;
    for (const id of new Set([...Object.keys(from ?? {}), ...Object.keys(to ?? {})])) {
      if (from?.[id] !== to?.[id]) changes.push({ from: from?.[id], id, set, to: to?.[id] });
    }
  }
  if (changes.length > 2) return [`Changes ${changes.length} passive allocations`];
  const removed = changes.find((change) => change.to === undefined);
  const added = changes.find((change) => change.from === undefined);
  if (removed && added && removed.id === added.id && removed.from === added.to) {
    const node = nodeAt(tree, removed.id, before.ascendancy);
    const pool = (set) => (set ? setName(set) : "Shared");
    return [[passiveChoice(node, removed.from), ` · ${pool(removed.set)} → ${pool(added.set)}`]];
  }
  return changes.map(({ id, set, from, to }) => {
    const prefix = set ? `${setName(set)} · ` : "";
    const previous = nodeAt(tree, id, before.ascendancy);
    const next = nodeAt(tree, id, after.ascendancy);
    if (from === undefined) return [`${prefix}Adds `, passiveChoice(next, to)];
    if (to === undefined) return [`${prefix}Refunds `, passiveChoice(previous, from)];
    return [prefix, passiveChoice(previous, from), " → ", passiveChoice(next, to)];
  });
}

// An insertion or removal alone doesn't change the order of the surviving gems.
function reordered(before, after) {
  const previous = before.filter((id) => after.includes(id));
  const next = after.filter((id) => before.includes(id));
  return previous.some((id, i) => id !== next[i]);
}

function supportChange(name, before, after) {
  const removed = before.filter((id) => !after.includes(id));
  const added = after.filter((id) => !before.includes(id));
  if (removed.length > 1 || added.length > 1) return "Changes supports";
  if (removed.length && added.length) return [name(removed[0]), " → ", name(added[0])];
  if (removed.length) return ["Removes ", name(removed[0])];
  if (added.length) return ["Adds ", name(added[0])];
}

function skillChange(name, previous, next) {
  if (!next) return ["Removes ", name(previous.id)];
  if (!previous) return ["Adds ", name(next.id)];
  const details = [name(next.id)];
  if (previous.set !== next.set) details.push(` · ${setName(previous.set)} → ${setName(next.set)}`);
  const supports = supportChange(name, previous.supports, next.supports);
  if (supports) details.push(" · ", supports);
  if (reordered(previous.supports, next.supports)) details.push(" · Reorders supports");
  return details.flat();
}

// Keep the original references beside their labels. Identical names may
// refer to different sockets or effects on the two sides of the comparison.
export function replacementChanges(tree, before, after) {
  const changes = passiveChanges(tree, before, after);
  if (before.ascendancy !== after.ascendancy) changes.unshift("Changes ascendancy");
  const name = (id) => ({ gem: tree.catalogue.gems.get(id) });
  const from = new Map(before.skills?.map((row) => [row.id, row]));
  const to = new Map(after.skills?.map((row) => [row.id, row]));
  const ids = new Set([...from.keys(), ...to.keys()]);
  const changed = [...ids].filter((id) => !from.has(id) || !to.has(id) || skillKey(from.get(id)) !== skillKey(to.get(id)));
  if (changed.length > 2) changes.push(`Changes ${changed.length} skill setups`);
  else changes.push(...changed.map((id) => skillChange(name, from.get(id), to.get(id))));
  if (reordered([...from.keys()], [...to.keys()])) changes.push("Reorders skills");
  return changes.concat(gearSummary(tree, before, after)).flatMap((line, i) => (i ? ["\n"].concat(line) : line));
}

// Clear weapon sets, skills and gear absent from the chosen snapshot.
export function withSnapshot(build, entry) {
  const plan = { ...build };
  delete plan.sets;
  delete plan.skills;
  delete plan.gear;
  const result = { ...plan, ...snapshot(entry) };
  if (!usesGems(result)) delete result.gem_revision;
  if (!usesGear(result)) delete result.gear_revision;
  return result;
}

export function validBaseline({ gear_baseline: position, milestones }) {
  const count = milestones?.length ?? 0;
  return position === undefined || (count > 0 && Number.isInteger(position) && position >= 0 && position <= count);
}

export function validMilestones(tree, plan) {
  const { milestones } = plan;
  if (milestones === undefined) return true;
  return (
    Array.isArray(milestones) &&
    milestones.length <= maxMilestones &&
    milestones.every(
      (entry) =>
        validName(entry?.title) &&
        validNotes(entry.notes, milestoneNoteLimit) &&
        Object.keys(entry).every((key) => fields.includes(key)) &&
        validAllocation(tree, entry) &&
        validSkills(tree, entry) &&
        validGear(tree, entry),
    )
  );
}
