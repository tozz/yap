import { nodeAt } from "./ascendancies.js";
import { parseEffect, readEffects } from "./effects.js";

export const attributes = ["str", "dex", "int"];

export function hasWisdom(tree, plan) {
  const rule = tree.choices?.wisdom;
  return !!(rule && plan.allocated[rule.key]);
}

// All travel sockets in one export offer the same effects.
export function travelEffects(rules) {
  const effects = {
    dex: "+5 to [Dexterity]",
    int: "+5 to [Intelligence]",
    str: "+5 to [Strength]",
    ...rules?.wisdom?.effects,
  };
  const travel = new Map();
  for (const [key, text] of Object.entries(effects)) {
    const effect = parseEffect(text);
    if (key === "defences") effect.shortText = `${text.split(" ")[0]} increased Defences`;
    travel.set(key, effect);
  }
  return travel;
}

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
        readEffects(option, raw.stats, references, { choices: rules, grants: raw.grants }, node);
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
  const travel = node.travel?.get(value);
  if (travel) return { ...node, effects: [travel], stats: [travel.text] };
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

function allowed(node, value, plan, set, wisdom) {
  if (!node || restriction(node, plan, set)) return false;
  if (node.isGenericAttribute) return attributes.includes(value) || (wisdom && node.travel.has(value));
  return node.options ? node.options.has(value) : value === true;
}

function connectedNodes(tree, plan, nodes, open) {
  const connected = new Set([tree.character.start]);
  if (plan.ascendancy) connected.add(tree.starts.get(plan.ascendancy));
  // Set iteration visits newly added entries, so each socket is expanded once.
  for (const key of connected) {
    const current = tree.nodes.get(key);
    const start = current.options?.get(nodes[key])?.start;
    if (start) connected.add(start);
    for (const next of current.links) {
      if (open.has(next.key)) connected.add(next.key);
    }
  }
  return connected;
}

// Open gates in waves. Radius purchases count for prerequisites, but only
// physical paths from the roots can sustain keystones or extend the tree.
export function access(tree, plan, set) {
  const nodes = allocations(plan, set);
  const rule = tree.choices?.entwined;
  const open = new Set();
  const locked = new Set();
  for (const key of Object.keys(nodes)) {
    const node = tree.nodes.get(key);
    if (node.requires) locked.add(node);
    else open.add(key);
  }

  let connected, supported, anchors;
  function anchorFor(node) {
    if (!anchors.length || node.ascendancyId || node.isKeystone || node.isJewelSocket || restriction(node, plan, set)) return;
    return anchors.find((k) => (node.x - k.x) ** 2 + (node.y - k.y) ** 2 <= rule.radius ** 2);
  }

  while (true) {
    connected = connectedNodes(tree, plan, nodes, open);
    anchors = [];
    supported = new Set(connected);
    if (rule && connected.has(rule.key)) {
      for (const key of connected) {
        const node = tree.nodes.get(key);
        if (node.isKeystone) anchors.push(node);
      }
      for (const key of open) {
        if (!connected.has(key) && anchorFor(tree.nodes.get(key))) supported.add(key);
      }
    }
    const before = locked.size;
    for (const node of locked) {
      if (missing(node, nodes, supported).length) continue;
      locked.delete(node);
      open.add(node.key);
    }
    if (locked.size === before) break;
  }

  function via(node) {
    if (connected.has(node.key) || node.links.some((n) => connected.has(n.key)) || missing(node, nodes, supported).length) return;
    if (!set && plan.sets && Object.values(plan.sets).some((branch) => branch[node.key])) return;
    return anchorFor(node);
  }
  return { anchors, connected, supported, via };
}

function record(value) {
  return !!value && typeof value === "object" && !Array.isArray(value);
}

export function validAllocation(tree, plan) {
  if (!tree.starts.has(plan.ascendancy) || !record(plan.allocated) || (plan.sets !== undefined && !record(plan.sets))) return false;
  const wisdom = hasWisdom(tree, plan);
  for (const [key, value] of Object.entries(plan.allocated)) {
    if (!allowed(nodeAt(tree, key, plan.ascendancy), value, plan, null, wisdom)) return false;
  }
  const shared = access(tree, plan);
  if (Object.keys(plan.allocated).some((key) => !shared.supported.has(key))) return false;
  const count = setCount(tree, plan);
  for (const [set, nodes] of Object.entries(plan.sets ?? {})) {
    if (!record(nodes) || !["1", "2", "3"].slice(0, count).includes(set)) return false;
    let masteries = 0;
    for (const [key, value] of Object.entries(nodes)) {
      const node = nodeAt(tree, key, plan.ascendancy);
      if (plan.allocated[key] || !allowed(node, value, plan, set, wisdom)) return false;
      if (node.weaponMastery && (count < 3 || ++masteries > 1)) return false;
    }
    const branch = access(tree, plan, set);
    if (Object.keys(nodes).some((key) => !branch.supported.has(key))) return false;
  }
  return withinBudget(tree, plan);
}

// A shared edit can disconnect special unlocks and whole weapon branches.
// Keep their identities for the review list, even for overlapping sets.
export function prune(tree, draft) {
  const removed = [];
  const reassigned = [];
  let plan = draft;
  for (const set of [null, ...Object.keys(draft.sets ?? {})]) {
    const nodes = { ...(set ? plan.sets[set] : plan.allocated) };
    const { connected, supported } = access(tree, plan, set);
    const wisdom = tree.choices?.wisdom;
    const count = setCount(tree, plan);
    for (const key of Object.keys(nodes)) {
      const node = tree.nodes.get(key);
      if (!supported.has(key) || (set && (Number(set) > count || (node.weaponMastery && count < 3)))) {
        removed.push({ key, set });
        delete nodes[key];
      } else if (
        node.isGenericAttribute &&
        !attributes.includes(nodes[key]) &&
        !(wisdom && connected.has(wisdom.key) && node.travel.has(nodes[key]))
      ) {
        // Keep the paid paths intact. Review the change before applying it.
        reassigned.push({ key, set, value: nodes[key] });
        nodes[key] = tree.defaultAttribute;
      }
    }
    plan = replaceAllocations(plan, set, nodes);
  }
  return { plan, reassigned, removed };
}
