import {
  access,
  allocations,
  budget,
  missing,
  prune,
  replaceAllocations,
  restriction,
  roots,
  setCount,
  withinBudget,
} from "./allocations.js";
import { nodeAt } from "./ascendancies.js";
import { setTarget, thirdSet } from "./gear.js";

// Multi-source shortest path. Free nodes and already-paid sockets along
// the route stay in the current frontier. Other nodes cost one point.
function pathTo(tree, plan, target, set, nodes, specialized) {
  const pool = target.ascendancyId || null;
  const { connected, via } = access(tree, plan, set);
  const anchor = via(target);
  if (anchor) return { ids: [target.key], via: anchor.name };
  let frontier = [...roots(tree, plan), ...Object.keys(nodes)].filter(
    (k) => connected.has(k) && (nodeAt(tree, k, plan.ascendancy).ascendancyId || null) === pool,
  );
  const parents = new Map(frontier.map((k) => [k, null]));
  while (frontier.length) {
    const later = [];
    for (const key of frontier) {
      if (key === target.key) {
        const ids = [];
        const connections = [];
        let from = key;
        while (parents.get(from) !== null) {
          if (nodes[from]) connections.push(from);
          else ids.unshift(from);
          from = parents.get(from);
        }
        return { connections, from, ids, previous: parents.get(key) };
      }
      for (const node of nodeAt(tree, key, plan.ascendancy).links) {
        if (parents.has(node.key) || specialized.has(node.key) || restriction(node, plan, set) || missing(node, nodes).length) continue;
        parents.set(node.key, key);
        if (node.isFree || nodes[node.key]) frontier.push(node.key);
        else later.push(node.key);
      }
    }
    frontier = later;
  }
  return null;
}

function blocked(reason, requirements = []) {
  return { ids: [], reason, requirements };
}

function edit(tree, plan, node, set, option) {
  const nodes = { ...(set ? plan.sets[set] : plan.allocated) };
  if (option) nodes[node.key] = option;
  else delete nodes[node.key];
  const result = prune(tree, replaceAllocations(plan, set, nodes));
  if (!option) result.removed.unshift({ key: node.key, set });
  const ids = result.removed.map((entry) => entry.key);
  return { ...result, change: !!option, ids, refund: !option };
}

function meter(tree, plan, node, set) {
  const p = budget(tree, plan);
  if (set) return { limit: p.capacity, used: p.spent[set] || 0 };
  if (node.ascendancyId) return { limit: p.ascLimit, used: p.ascendancy };
  // A shared refund can release the points reserved by dependent sets too.
  return { limit: p.available, used: p.passive };
}

export function preview(tree, plan, key, branch = plan.ascendancy, { set = null, choices = {} } = {}) {
  const selected = nodeAt(tree, key, branch);
  const node = selected.parent ?? selected;
  const reason = restriction(node, plan, set);
  if (reason) return blocked(reason, node.placeholder ? node.links : []);
  if (set && plan.allocated[node.key]) return blocked("This passive is shared. Switch to Shared to edit it.");
  const specialized = new Set(set ? [] : Object.values(plan.sets ?? {}).flatMap(Object.keys));
  if (specialized.has(node.key)) return blocked("Refund this passive in its weapon set before allocating it in Shared.");
  const nodes = allocations(plan, set);
  const needs = missing(node, nodes);
  if (needs.length) {
    const requirements = needs.map(({ key }) => tree.nodes.get(key));
    const list = needs.map(({ choice }, index) => {
      const owner = requirements[index];
      return choice ? `${owner.options.get(choice).stats[0]} at ${owner.name}` : owner.name;
    });
    return blocked(`Requires ${list.join(" and ")}.`, requirements);
  }
  if (node.weaponMastery) {
    if (setCount(tree, plan) < 3) return blocked("Allocate Manifold Master in Shared first.", node.links);
    if (!nodes[key] && tree.choices.masteries.some((k) => nodes[k])) return blocked("Refund this set’s current mastery first.");
  }
  const { used, limit } = meter(tree, plan, node, set);
  const current = nodes[node.key];
  const picks = { ...choices };
  if (selected.parent) picks[node.key] ??= selected.key;
  if (current) {
    const option = node.options?.has(picks[node.key]) && current !== picks[node.key] ? picks[node.key] : null;
    const result = edit(tree, plan, node, set, option);
    const after = meter(tree, result.plan, node, set).used;
    const route = { ...result, after, choices: node.options ? [node] : [], cost: used - after, limit, picks, set, used };
    if (!withinBudget(tree, result.plan)) route.reason = "Refund the extra passive or weapon set points granted by this branch first.";
    if (setCount(tree, result.plan) < setCount(tree, plan)) {
      const affected = plan.skills?.filter((row) => !["all", "1", "2"].includes(row.set));
      if (affected?.length) {
        const names = affected.map((row) => tree.catalogue.gems.get(row.id).name);
        route.reason = `In Skills, switch ${names.join(", ")} to All sets, I or II before refunding Manifold Master.`;
      }
      route.cleared = thirdSet.filter((slot) => plan.gear?.[slot]);
      for (const slot of route.cleared) route.plan = setTarget(route.plan, plan.gear_revision, slot, null);
    }
    return route;
  }
  const path = pathTo(tree, plan, node, set, nodes, specialized);
  if (!path) return blocked("No legal route from this starting point.");
  const routeNodes = path.ids.map((k) => nodeAt(tree, k, plan.ascendancy));
  const pending = routeNodes.filter((n) => n.options);
  const cost = routeNodes.filter((n) => !n.isFree).length;
  const route = {
    ...path,
    after: used + cost,
    attributes: routeNodes.filter((n) => n.isGenericAttribute).length,
    choices: pending,
    connections: (path.connections ?? []).concat(
      routeNodes.flatMap((n) => {
        if (n.variants) return [n.variants[0].key];
        const option = n.options?.get(picks[n.key]);
        return option?.child ? [option.key] : [];
      }),
    ),
    cost,
    limit,
    picks,
    refund: false,
    set,
    unresolved: pending.some((n) => !n.options.has(picks[n.key])),
    used,
  };
  if (route.after > limit) route.reason = `Needs ${cost} ${cost === 1 ? "point" : "points"}. Only ${limit - used} available.`;
  return route;
}

export function applyRoute(tree, plan, route, attribute) {
  if (!route || route.reason || route.unresolved) return plan;
  if (route.plan) return route.plan;
  const nodes = { ...(route.set ? plan.sets?.[route.set] : plan.allocated) };
  for (const key of route.ids) {
    const node = tree.nodes.get(key);
    nodes[key] = node.options ? route.picks[key] : node.isGenericAttribute ? attribute : true;
  }
  return replaceAllocations(plan, route.set, nodes);
}
