import { readEffects } from "./effects.js";

// Alternate branches have the same topology, costs and saved socket keys
// as their parent. Give each its own effects and neighbour references so
// inspecting an alternate cannot change the allocated build.
export function alternateBranches(ascendancies, nodes, references, grants) {
  const branches = new Map();
  for (const asc of ascendancies.values()) {
    if (!asc.base) continue;
    const branch = new Map();
    for (const original of nodes.values()) {
      if (original.ascendancyId !== asc.base) continue;
      const { key } = original;
      const override = asc.overrides[key];
      const node = { ...original, ...override, ascendancyId: asc.id };
      if (node.isAscendancyStart) node.name = asc.name;
      if (override || node.isAscendancyStart) readEffects(node, node.stats, references, grants);
      if (node.search !== original.search) node.searchKey = `${asc.id}-${key}`;
      branch.set(key, node);
    }
    for (const node of branch.values()) node.links = node.links.map((n) => branch.get(n.key));
    branches.set(asc.id, branch);
  }
  return branches;
}

export function nodeAt(tree, key, ascendancy) {
  return tree.alternates?.get(ascendancy)?.get(key) ?? tree.nodes.get(key);
}

export function pointPool(tree, id) {
  return tree.ascendancies.get(id)?.base ?? id;
}
