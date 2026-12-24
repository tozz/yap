import { alternateBranches, nodeAt, pointPool } from "./ascendancies.js";
import { readEffects } from "./effects.js";

// Inset the whole branch uniformly. Its sockets, curved paths and hit
// targets must scale together to keep dense pairs clear of one another.
export const branchScale = 0.9;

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
  const ascendancies = ascendancyPositions(classes, data.nodes);
  const nodes = new Map();
  for (const [key, raw] of Object.entries(data.nodes)) {
    const override = character.overrides[key];
    const node = { ...raw, ...override, key, links: [] };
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
    readEffects(node, node.stats, references, grants);
    nodes.set(key, node);
  }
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
    alternates: alternateBranches(ascendancies, nodes, references, grants),
    ascendancies,
    character,
    defaultAttribute: Object.keys(character.base).sort((a, b) => character.base[b] - character.base[a])[0],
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
  if (node.isGenericAttribute) return "Attribute";
  return node.ascendancyId ? "Ascendancy passive" : "Passive";
}

function restriction(node, plan) {
  if (node.id.startsWith("QuestFlagRewardPassive")) return "Earned in the campaign. This reward cannot be allocated on the tree.";
  if (node.id.startsWith("DeliriumAnoint_")) return "This effect requires an anointment.";
  if (node.classStartIndex || node.isAscendancyStart) return "Starting sockets do not cost a point.";
  if (node.isMastery) return "This artwork marks a group of passives.";
  if (node.ascendancyId && node.ascendancyId !== plan.ascendancy) return "Requires a different ascendancy.";
  if (node.unlockConstraint) return "Special unlock requirements are not supported yet.";
  if (node.isBlighted) return "Requires a special jewel.";
  if (node.isMultipleChoice || node.isMultipleChoiceOption || node.isMultipleChoiceVariant)
    return "This passive requires a choice that is not supported yet.";
  if (node.passivePointsGranted) return "Weapon set point conversions are not supported yet.";
  return null;
}

export function points(tree, plan) {
  const result = { ascendancy: 0, ascLimit: tree.limits.ascendancy, available: plan.level - 1 + plan.quests, passive: 0 };
  for (const key of Object.keys(plan.allocated)) {
    const node = tree.nodes.get(key);
    if (!node.isFree) result[node.ascendancyId ? "ascendancy" : "passive"]++;
    result.available += node.grantedPassivePoints || 0;
  }
  return result;
}

export function withinBudget(tree, plan) {
  const p = points(tree, plan);
  return p.passive <= p.available && p.ascendancy <= p.ascLimit;
}

export function roots(tree, plan) {
  const start = tree.character.start;
  return plan.ascendancy ? [start, tree.starts.get(plan.ascendancy)] : [start];
}

function reachable(tree, plan, skip) {
  const visited = new Set(roots(tree, plan));
  for (const key of visited) {
    for (const next of tree.nodes.get(key).links) {
      if (next.key !== skip && plan.allocated[next.key]) visited.add(next.key);
    }
  }
  return visited;
}

export function validPlan(tree, plan) {
  if (
    plan.class !== tree.character.name ||
    plan.revision !== tree.revision ||
    !tree.starts.has(plan.ascendancy) ||
    typeof plan.name !== "string" ||
    plan.name.includes("\0") ||
    !/[^\p{White_Space}\uFEFF]/u.test(plan.name) ||
    Array.from(plan.name).length > 60 ||
    !Number.isInteger(plan.quests) ||
    plan.quests < 0 ||
    plan.quests > tree.limits.quests ||
    !Number.isInteger(plan.level) ||
    plan.level < 1 ||
    plan.level > tree.limits.level ||
    !plan.allocated ||
    typeof plan.allocated !== "object" ||
    Array.isArray(plan.allocated)
  )
    return false;
  for (const [key, choice] of Object.entries(plan.allocated)) {
    const node = nodeAt(tree, key, plan.ascendancy);
    if (!node || restriction(node, plan)) return false;
    if (node.isGenericAttribute ? !["str", "dex", "int"].includes(choice) : choice !== true) return false;
  }
  return withinBudget(tree, plan) && reachable(tree, plan).size === Object.keys(plan.allocated).length + roots(tree, plan).length;
}

// Multi-source shortest path. Free ascendancy nodes stay in the current
// frontier. All other nodes advance by one point.
function pathTo(tree, plan, target) {
  const pool = target.ascendancyId || null;
  let frontier = [
    tree.starts.get(pool),
    ...Object.keys(plan.allocated).filter((k) => (nodeAt(tree, k, plan.ascendancy).ascendancyId || null) === pool),
  ];
  const parents = new Map(frontier.map((k) => [k, null]));
  while (frontier.length) {
    const later = [];
    for (const key of frontier) {
      if (key === target.key) {
        const ids = [];
        let from = key;
        while (parents.get(from) !== null) {
          ids.unshift(from);
          from = parents.get(from);
        }
        return { from, ids };
      }
      for (const node of nodeAt(tree, key, plan.ascendancy).links) {
        if (parents.has(node.key) || restriction(node, plan)) continue;
        parents.set(node.key, key);
        if (node.isFree) frontier.push(node.key);
        else later.push(node.key);
      }
    }
    frontier = later;
  }
  return null;
}

export function preview(tree, plan, key, branch = plan.ascendancy) {
  const node = nodeAt(tree, key, branch);
  const reason = restriction(node, plan);
  if (reason) return { ids: [], reason };
  const refund = Boolean(plan.allocated[key]);
  let path;
  if (refund) {
    const connected = reachable(tree, plan, key);
    path = { ids: Object.keys(plan.allocated).filter((k) => !connected.has(k)) };
  } else {
    path = pathTo(tree, plan, node);
    if (!path) return { ids: [], reason: "No legal route from this starting point." };
  }
  const p = points(tree, plan);
  const used = node.ascendancyId ? p.ascendancy : p.passive;
  const limit = node.ascendancyId ? p.ascLimit : p.available;
  let cost = 0;
  let grants = 0;
  let attributes = 0;
  for (const k of path.ids) {
    const n = tree.nodes.get(k);
    if (!n.isFree) cost++;
    grants += n.grantedPassivePoints || 0;
    if (n.isGenericAttribute) attributes++;
  }
  const after = used + (refund ? -cost : cost);
  const route = { ...path, after, attributes, cost, limit, refund, used };
  if (after > limit) route.reason = `Needs ${cost} ${cost === 1 ? "point" : "points"}. Only ${limit - used} available.`;
  if (refund && p.available - grants < p.passive && node.ascendancyId)
    route.reason = "Refund the extra passive points granted by this branch first.";
  return route;
}

export function applyRoute(tree, plan, route, attribute) {
  if (!route || route.reason) return plan;
  const allocated = { ...plan.allocated };
  for (const key of route.ids) {
    if (route.refund) delete allocated[key];
    else allocated[key] = tree.nodes.get(key).isGenericAttribute ? attribute : true;
  }
  return { ...plan, allocated };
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

export function findNodes(tree, query, ascendancy, reference) {
  const term = query.trim().toLowerCase();
  if (!term) return [];
  if (reference) return Array.from(candidates(tree, ascendancy, reference));
  const exact = [],
    names = [],
    effects = [];
  for (const node of candidates(tree, ascendancy)) {
    if (node.isMastery || !node.search.includes(term)) continue;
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
  }
  if (JSON.stringify(previous) !== JSON.stringify(next)) return { after: next, before: previous, name: after.name };
}

// Migration creates a candidate only. Never reuse a numeric key across exports.
// Report disconnected dependants separately so pruning one branch is explicit.
export function compare(tree, plan, latest) {
  const candidate = { ...plan, allocated: {}, revision: latest.revision, version: latest.version };
  const changes = [];
  const effects = [];
  if (!latest.starts.has(plan.ascendancy)) {
    changes.push("Ascendancy unavailable on this version");
    candidate.ascendancy = null;
  }
  const index = new Map();
  for (const key of latest.nodes.keys()) {
    const node = nodeAt(latest, key, candidate.ascendancy);
    index.set(node.id, node);
  }
  for (const [key, choice] of Object.entries(plan.allocated)) {
    const before = nodeAt(tree, key, plan.ascendancy);
    const after = index.get(before.id);
    if (!after || restriction(after, candidate) || !!before.isGenericAttribute !== !!after.isGenericAttribute) {
      changes.push(`Removed · ${before.name} (${before.id})`);
      continue;
    }
    if (before.name !== after.name) changes.push(`Renamed · ${before.name} → ${after.name}`);
    const change = changedEffects(before, after);
    if (change) effects.push(change);
    candidate.allocated[after.key] = choice;
  }
  const connected = reachable(latest, candidate);
  const detached = [];
  const repair = reconnect(latest, candidate, connected);
  for (const key of Object.keys(candidate.allocated)) {
    if (!connected.has(key)) {
      detached.push(nodeAt(latest, key, candidate.ascendancy).name);
      delete candidate.allocated[key];
    }
  }
  return { candidate, changes, detached, effects, repair, valid: validPlan(latest, candidate) };
}

// Keep every surviving allocation if we can bridge its connected component
// within budget. A proposed repair is a different draft and requires opt-in.
function reconnect(tree, draft, connected) {
  const plan = { ...draft, allocated: { ...draft.allocated } };
  const additions = [];
  const attribute = tree.defaultAttribute;
  while (connected.size < Object.keys(plan.allocated).length + roots(tree, plan).length) {
    const parents = new Map(Array.from(connected, (k) => [k, null]));
    let frontier = [...connected];
    let end;
    while (frontier.length && !end) {
      const later = [];
      for (const key of frontier) {
        if (!connected.has(key) && plan.allocated[key]) {
          end = key;
          break;
        }
        for (const node of nodeAt(tree, key, plan.ascendancy).links) {
          if (parents.has(node.key) || restriction(node, plan)) continue;
          parents.set(node.key, key);
          if (node.isFree || plan.allocated[node.key]) frontier.push(node.key);
          else later.push(node.key);
        }
      }
      frontier = later;
    }
    if (!end) return null;
    for (let k = parents.get(end); !connected.has(k); k = parents.get(k)) {
      const node = nodeAt(tree, k, plan.ascendancy);
      plan.allocated[k] = node.isGenericAttribute ? attribute : true;
      additions.push(node.name + (node.isGenericAttribute ? ` (${attribute.toUpperCase()})` : ""));
    }
    connected = reachable(tree, plan);
  }
  if (!additions.length || !validPlan(tree, plan)) return null;
  return { additions, plan };
}
