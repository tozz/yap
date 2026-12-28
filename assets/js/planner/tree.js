import {
  access,
  allocations,
  attachChoices,
  chosen,
  missing,
  prune,
  replaceAllocations,
  restriction,
  travelEffects,
  validAllocation,
} from "./allocations.js";
import { alternateBranches, nodeAt, pointPool } from "./ascendancies.js";
import { readEffects } from "./effects.js";
import { reportLockedGear, upgradeGear, validGear, validGearRevision } from "./gear.js";
import { compareSkills, validGemRevision, validSkills } from "./gems.js";
import {
  milestoneLabel,
  milestoneWithSnapshot,
  overviewLimit,
  validBaseline,
  validMilestones,
  validName,
  validNotes,
  withSnapshot,
} from "./milestones.js";
import { applyRoute, preview } from "./routes.js";

export { points, roots } from "./allocations.js";
export { applyRoute, preview } from "./routes.js";

// Inset the whole branch uniformly. Its sockets, curved paths and hit
// targets must scale together to keep dense pairs clear of one another.
export const branchScale = 0.9;

export async function loadTree(revision, name, signal) {
  if (!/^[0-9a-f]{40}$/.test(revision)) throw new Error("Missing revision");
  const load = async (url) => {
    const response = await fetch(url, { credentials: "omit", signal });
    if (!response.ok) throw new Error(`Missing ${url}`);
    return response.json();
  };
  const [data, glossary] = await Promise.all([load(`/trees/${revision}/passives.json`), load("/glossary/en.json").catch(() => null)]);
  if (data.revision !== revision) throw new Error("Tree mismatch");
  if (!data.choices) {
    const extra = await load(`/trees/${revision}/choices.json?v=3`);
    if (extra.revision !== revision || !extra.choices) throw new Error("Missing passive choices");
    data.choices = extra.choices;
  }
  return makeTree(data, name, glossary);
}

// The export parks the individual ascendancies outside the main tree.
// In its native coordinates the starting diamonds sit 1,332 units from
// the centre, just inside the corresponding one of the six class starts.
function ascendancyPositions(classes, nodes) {
  const positions = new Map();
  const sector = Math.PI / 3;
  for (const character of classes) {
    const gate = nodes[character.start];
    const angle = Math.round(Math.atan2(gate.x, -gate.y) / sector) * sector;
    for (const asc of character.ascendancies) {
      const start = nodes[asc.start];
      positions.set(asc.id, {
        ...asc,
        dx: 1332 * Math.sin(angle) - start.x,
        dy: -1332 * Math.cos(angle) - start.y,
      });
    }
  }
  return positions;
}

// The six starts have slightly different distances and angles. Pass one
// circle through the actual three sockets so the mount and both paths
// meet at their centres. Other layouts keep their exported connections.
function startRing(start) {
  if (start.links.length !== 2) return;
  const [a, b] = start.links;
  const ax = a.x - start.x,
    ay = a.y - start.y;
  const bx = b.x - start.x,
    by = b.y - start.y;
  const determinant = 2 * (ax * by - ay * bx);
  if (!determinant) return;
  const aa = ax * ax + ay * ay;
  const bb = bx * bx + by * by;
  const x = (aa * by - bb * ay) / determinant;
  const y = (bb * ax - aa * bx) / determinant;
  return { center: [start.x + x, start.y + y], radius: Math.hypot(x, y) };
}

// Pan and zoom only translate and scale the tree. Resolve the sweep once
// in tree coordinates so every rendering pass follows the same short arc.
export function makeEdge(from, to) {
  const center = from.ring?.center ?? to.ring?.center ?? from.arcs[to.key];
  // A short arc bows out by at most half its chord. Cache a conservative
  // box for the entire connection, including that bulge, in world units.
  const pad = center ? Math.hypot(to.x - from.x, to.y - from.y) / 2 : 0;
  const edge = {
    bottom: Math.max(from.y, to.y) + pad,
    from,
    left: Math.min(from.x, to.x) - pad,
    right: Math.max(from.x, to.x) + pad,
    to,
    top: Math.min(from.y, to.y) - pad,
  };
  if (!center) return edge;
  const [x, y] = center;
  const radius = Math.hypot(from.x - x, from.y - y);
  const start = Math.atan2(from.y - y, from.x - x);
  const end = Math.atan2(to.y - y, to.x - x);
  return { ...edge, center, counterclockwise: Math.sin(end - start) < 0, end, radius, start };
}

// Keys identify positions within one export. Only game IDs cross patch boundaries.
export function makeTree(data, name, glossary) {
  const { classes, grants } = data;
  const character = classes.find((c) => c.name === name);
  if (data.schema !== 2 || !character) throw new Error("Class unavailable in this tree");
  const references = new Map();
  const travel = travelEffects(data.choices);
  const ascendancies = ascendancyPositions(classes, data.nodes);
  const nodes = new Map();
  for (const [key, raw] of Object.entries(data.nodes)) {
    const override = character.overrides[key];
    // The game file addresses the original socket even when a class
    // replaces the effect ID used for cross-patch comparisons.
    const node = { ...raw, ...override, key, links: [], passiveId: raw.id };
    if (node.isGenericAttribute) node.travel = travel;
    const offset = ascendancies.get(node.ascendancyId);
    if (offset) {
      // Some starting sockets still carry internal names such as "Brute".
      if (node.isAscendancyStart) node.name = offset.name;
      node.x = (node.x + offset.dx) * branchScale;
      node.y = (node.y + offset.dy) * branchScale;
      node.arcs = Object.fromEntries(
        Object.entries(node.arcs).map(([id, [x, y]]) => [id, [(x + offset.dx) * branchScale, (y + offset.dy) * branchScale]]),
      );
    }
    if (node.classStartIndex) {
      const peers = classes.filter((c) => c.start === key).map((c) => c.name);
      // Shared starts show the current class in its own ring and the
      // export's first representative in each unselected area.
      node.startClass = key === character.start ? name : peers[0];
      node.name = key === character.start ? name : peers.join(" / ") || "Class start";
    }
    readEffects(node, node.stats, references, data);
    nodes.set(key, node);
  }
  if (data.choices) attachChoices(nodes, data.choices, references);
  const edges = [];
  for (const node of nodes.values()) {
    for (const key of node.out) {
      const other = nodes.get(key);
      // Artwork and connections between point pools never form routes.
      if (node === other || node.isMastery || other.isMastery || node.ascendancyId !== other.ascendancyId) continue;
      node.links.push(other);
      other.links.push(node);
      if (!node.hideConnection && !other.hideConnection) edges.push([node, other]);
    }
  }
  // Some choices (e.g. Warbands) export a placeholder and several locked
  // alternatives at the same socket, with small rounding differences.
  // Keep the full graph for search and rules, but paint only one socket.
  for (const parent of nodes.values()) {
    if (!parent.links.length && (parent.id.startsWith("QuestFlagRewardPassive") || parent.id.startsWith("voices_jewel_slot"))) {
      parent.referenceOnly = true;
    }
    if (!parent.isMultipleChoiceVariant) continue;
    for (const base of parent.links) {
      if (base.unlockConstraint) continue;
      const options = parent.links.filter((n) => n.unlockConstraint && Math.hypot(n.x - base.x, n.y - base.y) < 2);
      if (!options.length) continue;
      const variants = [base, ...options];
      for (const n of variants) n.variants = variants;
    }
  }
  const primary = (n) => !n.variants || n.variants[0] === n;
  // Keep the decorative mastery records addressable for validation, but
  // out of the paint list, hit targets and camera bounds.
  const sockets = Array.from(nodes.values()).filter((node) => !node.isMastery && primary(node));
  const gates = sockets.filter((node) => node.classStartIndex);
  for (const gate of gates) {
    // Both the clasp and the emblem face out from the centre of the tree.
    gate.startAngle = Math.atan2(gate.x, -gate.y);
    gate.ring = startRing(gate);
    if (gate.ring) {
      for (const node of gate.links) node.isStarter = true;
    }
  }
  const paths = [];
  for (const [from, to] of edges) {
    if (primary(from) && primary(to)) paths.push(makeEdge(from, to));
  }
  const starts = new Map(character.ascendancies.map((a) => [a.id, a.start]));
  starts.set(null, character.start);
  return {
    alternates: alternateBranches(ascendancies, nodes, references, data),
    ascendancies,
    character,
    choices: data.choices,
    // Break ties consistently with the server, regardless of JSON key order.
    defaultAttribute: Object.keys(character.base)
      .sort()
      .sort((a, b) => character.base[b] - character.base[a])[0],
    definitions: { ...glossary?.terms, ...glossary?.patches?.[data.version] },
    edges: paths,
    gates,
    grants,
    limits: data.limits,
    nodes,
    references,
    revision: data.revision,
    sockets,
    starts,
    travel,
    version: data.version,
  };
}

// Only the displayed branch participates in drawing and hit testing.
// The complete graph remains available for search, validation and upgrades.
export function visibleTree(tree, ascendancy) {
  const pool = pointPool(tree, ascendancy);
  const visible = (node) => !node.ascendancyId || node.ascendancyId === pool;
  const edges = tree.edges.filter(({ from }) => visible(from));
  const sockets = tree.sockets.filter(visible);
  const branch = tree.alternates?.get(ascendancy);
  if (!branch) return { edges, sockets };
  return {
    edges: edges.map((e) => (e.from.ascendancyId ? { ...e, from: branch.get(e.from.key), to: branch.get(e.to.key) } : e)),
    sockets: sockets.map((n) => branch.get(n.key) ?? n),
  };
}

export function nodeType(node) {
  if (node.id.startsWith("QuestFlagRewardPassive")) return "Campaign reward";
  if (node.id.startsWith("DeliriumAnoint_")) return "Anointment";
  if (node.classStartIndex) return "Class start";
  if (node.isAscendancyStart) return "Ascendancy start";
  if (node.isMastery) return "Mastery";
  if (node.isJewelSocket) return "Jewel socket";
  if (node.isKeystone) return "Keystone";
  if (node.isNotable) return "Notable";
  if (node.isGenericAttribute) return "Travel passive";
  return node.ascendancyId ? "Ascendancy passive" : "Passive";
}

// An editor reuses the already validated, immutable list until a milestone
// changes. Loading, recovery and upgrades always check the whole plan.
export function validPlan(tree, plan, previous) {
  return (
    plan.class === tree.character.name &&
    plan.revision === tree.revision &&
    validName(plan.name) &&
    validNotes(plan.notes, overviewLimit) &&
    validAllocation(tree, plan) &&
    validGemRevision(tree, plan) &&
    validSkills(tree, plan) &&
    validGearRevision(tree, plan) &&
    validGear(tree, plan) &&
    validBaseline(plan) &&
    (plan.milestones === previous?.milestones || validMilestones(tree, plan))
  );
}

// A shared socket is listed once unless the alternate changes its text.
// Once either branch is equipped, only its own effects should match.
function* candidates(tree, ascendancy, reference) {
  const selected = tree.alternates?.get(ascendancy);
  const entries = reference ? (tree.references.get(reference) ?? []) : tree.nodes.values();
  for (const node of entries) {
    if (tree.alternates?.has(node.ascendancyId)) continue;
    const alternate = selected?.get(node.key);
    if (!alternate?.searchKey) yield alternate ?? node;
  }
  for (const [id, branch] of tree.alternates ?? []) {
    if (ascendancy === pointPool(tree, id)) continue;
    for (const node of branch.values()) {
      if (node.searchKey && (!reference || tree.references.get(reference)?.has(node))) yield node;
    }
  }
}

export function findNodes(tree, query, ascendancy, reference, allocated = {}) {
  const term = query.trim().toLowerCase().replaceAll("’", "'");
  if (!term) return [];
  // The export indexes every travel socket as "+5 to any Attribute".
  // Substitute the active set's choices without mutating that shared index.
  if (reference) {
    const matches = Array.from(candidates(tree, ascendancy, reference)).filter((node) => !node.travel?.has(allocated[node.key]));
    for (const [key, value] of Object.entries(allocated)) {
      const node = tree.nodes.get(key);
      const effect = node.travel?.get(value);
      if (effect?.parts.some((part) => part.id === reference)) matches.push(node);
    }
    return matches;
  }
  const exact = [],
    names = [],
    effects = [];
  for (const node of candidates(tree, ascendancy)) {
    if (node.isMastery) continue;
    const effect = node.travel?.get(allocated[node.key]);
    const search = effect ? `${node.name} ${effect.text} ${effect.shortText ?? ""}`.toLowerCase() : node.search;
    if (!search.includes(term)) continue;
    const name = node.name.toLowerCase();
    if (name === term) exact.push(node);
    else if (name.includes(term)) names.push(node);
    else effects.push(node);
  }
  const start = tree.nodes.get(tree.character.start);
  const distance = (n) => Math.hypot(n.x - start.x, n.y - start.y);
  exact.sort((a, b) => distance(a) - distance(b));
  return exact.concat(names, effects);
}

export function exampleBuild(tree, initial) {
  let plan = { ...initial, example: false };
  for (const name of [
    "Pure Power",
    "Lightning Quick",
    "Lightning Storm",
    "Strike Twice",
    "Shaper of Storms",
    "Constant Gale",
    "Force of Will",
  ]) {
    const node = Array.from(tree.nodes.values()).find((n) => n.name === name && n.isNotable);
    if (node && !plan.allocated[node.key]) plan = applyRoute(tree, plan, preview(tree, plan, node.key), "int");
  }
  return plan;
}

function skillTags(effect) {
  return effect.tags?.text.split(", ").sort().join(", ") || "No tags";
}

function changedEffects(before, after) {
  const previous = [...before.stats];
  const next = [...after.stats];
  // A grant can keep its name while the skill itself changes.
  for (const grant of before.effects) {
    if (!grant.description) continue;
    const updated = after.effects.find((effect) => effect.skill === grant.skill);
    if (!updated?.description) continue;
    const oldTags = skillTags(grant);
    const newTags = skillTags(updated);
    if (oldTags !== newTags) {
      previous.push(oldTags);
      next.push(newTags);
    }
    if (grant.description.text !== updated.description.text) {
      previous.push(grant.description.text);
      next.push(updated.description.text);
    }
    const tabs = (effect) => effect.tabs.map((tab) => `${tab.name} · ${tab.description.text}`);
    const beforeTabs = tabs(grant);
    const afterTabs = tabs(updated);
    previous.push(...beforeTabs.filter((tab) => !afterTabs.includes(tab)));
    next.push(...afterTabs.filter((tab) => !beforeTabs.includes(tab)));
  }
  if (JSON.stringify(previous) !== JSON.stringify(next)) return { after: next, before: previous, name: after.name };
}

// Migration creates a candidate only. Never reuse a numeric key across exports.
// Report disconnected dependants separately so pruning one branch is explicit.
export function compare(tree, plan, latest) {
  const indexes = new Map();
  const references = new Map();
  // Keep the exact gem or socket and choice behind a review line. Removed
  // entries no longer exist in the candidate and a name can span versions.
  function review(snapshot, prefix = "") {
    return compareAllocation(tree, snapshot, latest, indexes, (text, ...entries) => {
      const label = prefix + text;
      if (!references.has(label)) references.set(label, []);
      references.get(label).push(...entries);
      return text;
    });
  }
  const current = { ...plan };
  delete current.milestones;
  delete current.gear_baseline;
  const result = { ...review(current), references };
  if (!plan.milestones?.length) return result;
  let gemsAvailable = result.gemsAvailable;
  const entries = [];
  const repaired = [];
  const additions = [...(result.repair?.additions ?? [])];
  const remaining = result.repair ? [] : [...result.detached];
  const fixedReport = { changes: [], effects: [] };
  appendReport(fixedReport, result.repair ?? result, "");
  for (const [index, entry] of plan.milestones.entries()) {
    const prefix = `${milestoneLabel(entry, index)} · `;
    const step = review(withSnapshot(current, entry), prefix);
    gemsAvailable &&= step.gemsAvailable;
    entries.push(milestoneWithSnapshot(entry, step.candidate));
    repaired.push(milestoneWithSnapshot(entry, step.repair?.plan ?? step.candidate));
    appendReport(result, step, prefix);
    appendReport(fixedReport, step.repair ?? step, prefix);
    result.detached.push(...step.detached.map((line) => prefix + line));
    if (step.repair) additions.push(...step.repair.additions.map((line) => prefix + line));
    else remaining.push(...step.detached.map((line) => prefix + line));
  }
  const candidate = { ...result.candidate, milestones: entries };
  const fixed = { ...(result.repair?.plan ?? result.candidate), milestones: repaired };
  if (plan.gem_revision) candidate.gem_revision = fixed.gem_revision = latest.catalogue?.revision;
  if (plan.gear_revision) candidate.gear_revision = fixed.gear_revision = latest.equipment?.revision;
  if (plan.gear_baseline !== undefined) candidate.gear_baseline = fixed.gear_baseline = plan.gear_baseline;
  const repair =
    gemsAvailable && additions.length && validPlan(latest, fixed) ? { ...fixedReport, additions, plan: fixed, remaining } : null;
  return { ...result, candidate, gemsAvailable, repair, valid: gemsAvailable && validPlan(latest, candidate) };
}

function appendReport(report, step, prefix) {
  report.changes.push(...step.changes.map((line) => prefix + line));
  report.effects.push(...step.effects.map((change) => ({ ...change, name: prefix + change.name })));
}

function compareAllocation(tree, plan, latest, indexes, link) {
  const draft = { ...plan, allocated: {}, revision: latest.revision, version: latest.version };
  if (plan.skills) draft.gem_revision = latest.catalogue?.revision;
  else delete draft.gem_revision;
  delete draft.sets;
  const changes = [];
  upgradeGear(tree, latest, draft, changes);
  const mapped = [];
  if (!latest.starts.has(plan.ascendancy)) {
    changes.push("Ascendancy unavailable on this version");
    draft.ascendancy = null;
  }
  if (!indexes.has(draft.ascendancy)) {
    const index = new Map();
    for (const key of latest.nodes.keys()) {
      const node = nodeAt(latest, key, draft.ascendancy);
      index.set(node.id, node);
    }
    indexes.set(draft.ascendancy, index);
  }
  const index = indexes.get(draft.ascendancy);
  for (const [set, nodes] of [["", plan.allocated], ...Object.entries(plan.sets ?? {})]) {
    const target = {};
    const prefix = set ? `Set ${set} · ` : "";
    for (const [key, choice] of Object.entries(nodes)) {
      const before = nodeAt(tree, key, plan.ascendancy);
      const after = index.get(before.id);
      if (!after || restriction(after, draft, set) || !!before.isGenericAttribute !== !!after.isGenericAttribute) {
        changes.push(link(`${prefix}Removed · ${before.name} (${before.id})`, { node: before, value: choice }));
        continue;
      }
      // Child sockets cross patches by game ID. Inline effects have their
      // own exported effect IDs. Never default an unavailable option.
      const option = before.options?.get(choice);
      const value = option?.child ? index.get(option.id)?.key : choice;
      if ((before.options || after.options) && (!option || !after.options?.has(value))) {
        changes.push(link(`${prefix}Choice unavailable · ${before.name}`, { node: before, value: choice }));
        continue;
      }
      if (before.name !== after.name) {
        changes.push(link(`${prefix}Renamed · ${before.name} → ${after.name}`, { node: before, value: choice }, { node: after, value }));
      }
      mapped.push({ after, before, choice, prefix, set });
      target[after.key] = value;
    }
    if (!set) draft.allocated = target;
    else if (Object.keys(target).length) {
      draft.sets ??= {};
      draft.sets[set] = target;
    }
  }
  const { plan: candidate, removed } = prune(latest, draft);
  const report = upgradeReport(latest, candidate, mapped, changes);
  const gemsAvailable = compareSkills(tree, latest, candidate, report.changes, link);
  const detached = removed.map(({ key, set }) => {
    const node = nodeAt(latest, key, draft.ascendancy);
    const value = set ? draft.sets[set][key] : draft.allocated[key];
    return link((set ? `Set ${set} · ` : "") + node.name, { node, value });
  });
  const repair = gemsAvailable && removed.length ? reconnect(latest, draft, link) : null;
  if (repair) {
    Object.assign(repair, upgradeReport(latest, repair.plan, mapped, changes));
    compareSkills(tree, latest, repair.plan, repair.changes, link);
  }
  return { ...report, candidate, detached, gemsAvailable, repair, valid: gemsAvailable && validPlan(latest, candidate) };
}

// A repair can restore the path to Wisdom. Compare only the effects kept
// by this particular draft, including each weapon set's final travel choices.
function upgradeReport(tree, plan, mapped, common) {
  const changes = [...common];
  reportLockedGear(tree, plan, changes);
  const effects = [];
  for (const { after, before, choice, prefix, set } of mapped) {
    const value = set ? plan.sets?.[set]?.[after.key] : plan.allocated[after.key];
    if (!value) continue;
    if (before.isGenericAttribute && value !== choice) {
      const effect = before.travel.get(choice).text;
      changes.push(`${prefix}Travel effect unavailable · ${effect} → ${value.toUpperCase()}`);
      continue;
    }
    const change = changedEffects(chosen(before, choice), chosen(after, value));
    if (change) effects.push({ ...change, name: prefix + change.name });
  }
  return { changes, effects };
}

// Keep every surviving allocation if we can bridge its connected component
// within budget. A proposed repair is a different draft and requires opt-in.
function reconnect(tree, draft, link) {
  let plan = draft;
  const additions = [];
  // Repair Shared first, without taking a socket from a weapon set. Each
  // set can then build on Shared, but never on the other sets' bridges.
  const specialized = new Set(Object.values(draft.sets ?? {}).flatMap(Object.keys));
  for (const set of [null, ...Object.keys(draft.sets ?? {})]) {
    const nodes = { ...(set ? plan.sets[set] : plan.allocated) };
    plan = replaceAllocations(plan, set, nodes);
    if (!bridge(tree, plan, set, nodes, specialized, additions, link)) return null;
  }
  // Only after reconnecting do we know whether Wisdom still needs a
  // fallback. A repair must retain every surviving socket in the draft.
  const fixed = prune(tree, plan);
  if (!additions.length || fixed.removed.length || !validPlan(tree, fixed.plan)) return null;
  return { additions, plan: fixed.plan };
}

function bridge(tree, plan, set, nodes, specialized, additions, link) {
  let graph = access(tree, plan, set);
  const attribute = tree.defaultAttribute;
  while (Object.keys(nodes).some((key) => !graph.supported.has(key))) {
    const { connected, supported } = graph;
    const active = allocations(plan, set);
    const parents = new Map(Array.from(connected, (k) => [k, null]));
    let frontier = [...connected];
    let end;
    while (frontier.length && !end) {
      const later = [];
      for (const key of frontier) {
        if (nodes[key] && !supported.has(key)) {
          end = key;
          break;
        }
        for (const node of nodeAt(tree, key, plan.ascendancy).links) {
          if (parents.has(node.key) || (!set && specialized.has(node.key)) || restriction(node, plan, set)) continue;
          if ((node.options && !active[node.key]) || missing(node, active, supported).length) continue;
          parents.set(node.key, key);
          if (node.isFree || active[node.key]) frontier.push(node.key);
          else later.push(node.key);
        }
      }
      frontier = later;
    }
    if (!end) return false;
    for (let k = parents.get(end); !connected.has(k); k = parents.get(k)) {
      if (active[k]) continue;
      const node = nodeAt(tree, k, plan.ascendancy);
      nodes[k] = node.isGenericAttribute ? attribute : true;
      const label = node.name + (node.isGenericAttribute ? ` (${attribute.toUpperCase()})` : "");
      additions.push(link(set ? `Set ${set} · ${label}` : label, { node, value: nodes[k] }));
    }
    graph = access(tree, plan, set);
    if (graph.connected.size <= connected.size) return false;
  }
  return true;
}
