import { budget, validAllocation } from "./allocations.js";

export const maxMilestones = 100;
const fields = ["title", "ascendancy", "allocated", "sets"];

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

export function milestoneLabels(entries) {
  const counts = new Map();
  for (const { title } of entries) counts.set(title, (counts.get(title) ?? 0) + 1);
  return entries.map(({ title }, index) => (counts.get(title) > 1 ? `${index + 1}. ${title}` : title));
}

export function snapshot({ allocated, ascendancy, sets }) {
  const entry = { allocated, ascendancy };
  if (sets) entry.sets = sets;
  return entry;
}

// Allocations are immutable. Replacing the whole allocation also clears
// weapon sets that didn't exist when the milestone was recorded.
export function withSnapshot(build, entry) {
  const plan = { ...build };
  delete plan.sets;
  return { ...plan, ...snapshot(entry) };
}

export function validMilestones(tree, plan) {
  const { milestones } = plan;
  if (milestones === undefined) return true;
  return (
    Array.isArray(milestones) &&
    milestones.length <= maxMilestones &&
    milestones.every(
      (entry) => validName(entry?.title) && Object.keys(entry).every((key) => fields.includes(key)) && validAllocation(tree, entry),
    )
  );
}
