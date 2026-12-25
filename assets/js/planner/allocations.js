import { nodeAt } from "./ascendancies.js";
import { readEffects } from "./effects.js";

export function attachChoices(nodes, rules, references) {
  for (const [key, options] of Object.entries(rules.options)) {
    const node = nodes.get(key);
    node.options = new Map();
    for (const raw of options) {
      let option;
      if (raw.child) {
        const child = nodes.get(raw.key);
        child.parent = node;
        option = { ...child, ...raw };
      } else {
        option = { key: raw.key, name: node.name };
        readEffects(option, raw.stats, references, raw.grants, node);
        node.search += ` ${option.search}`;
      }
      node.options.set(option.key, option);
    }
  }
  for (const key of rules.masteries) nodes.get(key).weaponMastery = true;
  for (const key of rules.placeholders) nodes.get(key).placeholder = true;
  for (const node of nodes.values()) {
    if (!node.unlockConstraint) continue;
    node.requires = node.unlockConstraint.nodes.map(String).map((id) => {
      const owner = rules.owners[id];
      return owner ? { choice: id, key: owner } : { key: id };
    });
  }
}

// The socket keeps its permanent effects. The selected alternative may
// repeat a grant (e.g. Into the Shadows), or add an entirely new skill.
export function chosen(node, value) {
  const option = node.options?.get(value);
  if (!option) return node;
  const effects = [...node.effects.filter((e) => !option.stats.includes(e.text)), ...option.effects];
  return { ...node, effects, stats: effects.map((effect) => effect.text) };
}

export function allocations(plan, set) {
  return set && plan.sets?.[set] ? { ...plan.allocated, ...plan.sets[set] } : plan.allocated;
}

export function replaceAllocations(plan, set, nodes) {
  if (!set) return { ...plan, allocated: nodes };
  const sets = { ...plan.sets };
  if (Object.keys(nodes).length) sets[set] = nodes;
  else delete sets[set];
  const next = { ...plan, sets };
  if (!Object.keys(sets).length) delete next.sets;
  return next;
}

export function setCount(tree, plan) {
  return tree.choices?.manifold && plan.allocated[tree.choices.manifold] ? 3 : 2;
}

export function budget(tree, plan) {
  let shared = 0;
  let ascendancy = 0;
  let available = tree.limits.level - 1 + tree.limits.quests;
  let capacity = tree.limits.quests;
  for (const [key, value] of Object.entries(plan.allocated)) {
    const node = tree.nodes.get(key);
    if (!node.isFree) {
      if (node.ascendancyId) ascendancy++;
      else shared++;
    }
    available += (node.grantedPassivePoints || 0) + (node.options?.get(value)?.grantedPassivePoints || 0);
    capacity += tree.choices?.conversions[key] || 0;
  }
  // The largest branch reserves that many ordinary points for every set.
  const spent = {};
  for (const [set, nodes] of Object.entries(plan.sets ?? {})) {
    spent[set] = Object.keys(nodes).filter((key) => !tree.nodes.get(key).isFree).length;
  }
  const reserved = Math.max(0, ...Object.values(spent));
  return {
    ascendancy,
    ascLimit: tree.limits.ascendancy,
    available,
    capacity: Math.min(capacity, available - shared),
    passive: shared + reserved,
    reserved,
    shared,
    spent,
  };
}

export function points(tree, plan) {
  const { ascendancy, ascLimit, available, passive } = budget(tree, plan);
  return { ascendancy, ascLimit, available, passive };
}

export function withinBudget(tree, plan) {
  const p = budget(tree, plan);
  return p.reserved <= p.capacity && p.ascendancy <= p.ascLimit;
}

export function roots(tree, plan) {
  const result = [tree.character.start];
  if (plan.ascendancy) result.push(tree.starts.get(plan.ascendancy));
  for (const [key, value] of Object.entries(plan.allocated)) {
    const start = tree.nodes.get(key).options?.get(value)?.start;
    if (start && !result.includes(start)) result.push(start);
  }
  return result;
}

export function missing(node, nodes, reached) {
  return (
    node.requires?.filter(({ key, choice }) => !nodes[key] || (choice && nodes[key] !== choice) || (reached && !reached.has(key))) ?? []
  );
}

// Overlapping Warband records describe one socket. Resolve that socket in
// the same way for pointer targets, neighbours and arrow-key navigation.
export function socketVariant(node, nodes, marks) {
  if (!node.variants) return node;
  const variants = node.variants;
  const available = variants.find((n) => n.requires && !missing(n, nodes).length) ?? variants[0];
  if (!marks || marks.has(available.key)) return available;
  return variants.find((n) => marks.has(n.key)) ?? available;
}

export function restriction(node, plan, set) {
  if (node.id.startsWith("QuestFlagRewardPassive")) return "Earned in the campaign. This reward cannot be allocated on the tree.";
  if (node.id.startsWith("DeliriumAnoint_")) return "This effect requires an anointment.";
  if (node.classStartIndex || node.isAscendancyStart) return "Starting sockets do not cost a point.";
  if (node.isMastery) return "This artwork marks a group of passives.";
  if (node.ascendancyId && node.ascendancyId !== plan.ascendancy) return "Requires a different ascendancy.";
  if (node.isBlighted) return "Requires a special jewel.";
  if (node.placeholder) return "Choose a Warband at Lessons in War to reveal this passive.";
  if (node.isMultipleChoiceOption) return "Choose this option at its parent passive.";
  if ((node.isMultipleChoiceVariant || node.isMultipleChoice) && !node.options) return "Choice data unavailable on this tree.";
  if (node.weaponMastery) {
    if (!set) return "Select a weapon set to choose its free mastery.";
  } else if (set && (node.isKeystone || node.isJewelSocket || node.ascendancyId)) {
    return "Allocate keystones, jewel sockets and ascendancy points in Shared.";
  }
  if (node.unlockConstraint?.ascendancy && node.unlockConstraint.ascendancy !== plan.ascendancy) return "Requires a different ascendancy.";
  return null;
}

function allowed(node, value, plan, set) {
  if (!node || restriction(node, plan, set)) return false;
  if (node.isGenericAttribute) return ["str", "dex", "int"].includes(value);
  return node.options ? node.options.has(value) : value === true;
}

// Revisit gates after each wave. A passive cannot open its own route to
// a prerequisite, and a set cannot supply a prerequisite to Shared.
export function reachable(tree, plan, set) {
  const nodes = allocations(plan, set);
  const reached = new Set([tree.character.start]);
  if (plan.ascendancy) reached.add(tree.starts.get(plan.ascendancy));
  let frontier = [...reached];
  const gated = new Set();
  while (frontier.length) {
    for (const key of frontier) {
      const current = tree.nodes.get(key);
      const start = current.options?.get(nodes[key])?.start;
      if (start && !reached.has(start)) {
        reached.add(start);
        frontier.push(start);
      }
      for (const next of current.links) {
        if (!nodes[next.key] || reached.has(next.key)) continue;
        if (next.requires && missing(next, nodes, reached).length) gated.add(next);
        else {
          reached.add(next.key);
          frontier.push(next.key);
        }
      }
    }
    frontier = [];
    for (const next of gated) {
      if (missing(next, nodes, reached).length) continue;
      gated.delete(next);
      if (!reached.has(next.key)) {
        reached.add(next.key);
        frontier.push(next.key);
      }
    }
  }
  return reached;
}

function record(value) {
  return !!value && typeof value === "object" && !Array.isArray(value);
}

export function validAllocation(tree, plan) {
  if (!tree.starts.has(plan.ascendancy) || !record(plan.allocated) || (plan.sets !== undefined && !record(plan.sets))) return false;
  for (const [key, value] of Object.entries(plan.allocated)) {
    if (!allowed(nodeAt(tree, key, plan.ascendancy), value, plan, null)) return false;
  }
  const shared = reachable(tree, plan);
  if (Object.keys(plan.allocated).some((key) => !shared.has(key))) return false;
  const count = setCount(tree, plan);
  for (const [set, nodes] of Object.entries(plan.sets ?? {})) {
    if (!record(nodes) || !["1", "2", "3"].slice(0, count).includes(set)) return false;
    let masteries = 0;
    for (const [key, value] of Object.entries(nodes)) {
      const node = nodeAt(tree, key, plan.ascendancy);
      if (plan.allocated[key] || !allowed(node, value, plan, set)) return false;
      if (node.weaponMastery && (count < 3 || ++masteries > 1)) return false;
    }
    const connected = reachable(tree, plan, set);
    if (Object.keys(nodes).some((key) => !connected.has(key))) return false;
  }
  return withinBudget(tree, plan);
}

// A shared edit can disconnect special unlocks and whole weapon branches.
// Keep their identities for the review list, even for overlapping sets.
export function prune(tree, draft) {
  const removed = [];
  let plan = draft;
  for (const set of [null, ...Object.keys(draft.sets ?? {})]) {
    const nodes = { ...(set ? plan.sets[set] : plan.allocated) };
    const connected = reachable(tree, plan, set);
    const count = setCount(tree, plan);
    for (const key of Object.keys(nodes)) {
      if (connected.has(key) && !(set && (Number(set) > count || (tree.nodes.get(key).weaponMastery && count < 3)))) continue;
      removed.push({ key, set });
      delete nodes[key];
    }
    plan = replaceAllocations(plan, set, nodes);
  }
  return { plan, removed };
}
