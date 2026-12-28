import { setCount } from "./allocations.js";

export const maxSkills = 9;
export const maxSupports = 5;

export function patch(version) {
  return /^(\d+\.\d+\.\d+)[a-z]?$/.exec(version)?.[1];
}

export function latestGems(dataset, version) {
  return JSON.parse(dataset.gems ?? "{}")[patch(version)];
}

export function makeCatalogue(data, revision, version) {
  if (data.revision !== revision || !data.patch || data.patch !== patch(version)) throw new Error("Gem catalogue mismatch");
  const gems = new Map();
  for (const [key, gem] of Object.entries(data.gems)) {
    if (!/^\w{1,255}$/.test(key) || !gem.id.endsWith(`/${key}`) || !gem.name || !["skill", "spirit", "support"].includes(gem.kind))
      throw new Error("Invalid gem");
    const search = normalize([gem.name, ...gem.tags, ...(gem.groups ?? []), ...(gem.families ?? []), gem.description].join(" "));
    gems.set(key, { ...gem, icon: `/gems/${revision}/icons/${key}.webp`, key, search });
  }
  if (!gems.size) throw new Error("Missing gems");
  return { gems, revision, version: data.version };
}

export async function loadGems(tree, revision, signal) {
  if (!revision || !/^[0-9a-f]{40}$/.test(revision)) throw new Error("Missing gem revision");
  const response = await fetch(`/gems/${revision}`, { credentials: "omit", signal });
  if (!response.ok) throw new Error("Missing gem catalogue");
  return makeCatalogue(await response.json(), revision, tree.version);
}

// RePoE's skill-type expressions use postfix logic. Remaining terms
// are alternatives. Minion types count only for positive requirements.
function evaluate(tokens, types, minions) {
  const stack = [];
  for (const token of tokens) {
    if (token === "NOT") stack.push(!stack.pop());
    else if (token === "AND" || token === "OR") {
      const a = stack.pop();
      const b = stack.pop();
      stack.push(token === "AND" ? a && b : a || b);
    } else stack.push(types.includes(token) || !!minions?.includes(token));
  }
  return stack.some(Boolean);
}

function matches(support, part, linked) {
  let { types, minions } = part;
  for (const link of linked) {
    if (link === support) continue;
    if (link.adds.length) types = types.concat(link.adds);
    if (link.minions.length) minions = minions.concat(link.minions);
  }
  if (evaluate(support.excluded, types)) return false;
  // A minion's attack cannot qualify a spell for a player-only support.
  if (minions.length && (support.ignore_minions || evaluate(support.excluded, types.concat("UsedByProxy")))) minions = null;
  return !support.allowed.length || evaluate(support.allowed, types, minions);
}

function incompatible(skill, supports) {
  const active = new Set();
  for (const part of skill.parts) {
    const linked = [];
    // Resolve prerequisites before grants. Recheck exclusions after all
    // additions, ignoring each support's own contribution.
    while (linked.length < supports.length) {
      const next = supports.filter((s) => !linked.includes(s) && matches(s, part, linked));
      if (!next.length) break;
      linked.push(...next);
    }
    for (const support of linked) {
      if (matches(support, part, linked)) active.add(support);
    }
    if (active.size === supports.length) return;
  }
  return supports.find((support) => !active.has(support));
}

export function socketIssue(skill, supports) {
  if (supports.length > maxSupports) return "All five sockets are full.";
  const families = new Set();
  const ids = new Set();
  for (const support of supports) {
    if (support?.kind !== "support") return "Select a support gem.";
    if (ids.has(support.key)) return `${support.name} is already linked.`;
    ids.add(support.key);
    for (const family of support.families) {
      if (families.has(family)) return `Only one ${family} support can be linked to ${skill.name}.`;
      families.add(family);
    }
  }
  const rejected = incompatible(skill, supports);
  if (rejected) return `${rejected.name} cannot support ${skill.name} with these links.`;
}

export function exclusive(gem) {
  return gem.lineage || gem.spirit != null;
}

export function requiresAllSets(skill) {
  return skill.parts.some((part) => part.types.includes("ReserveInAllSets"));
}

export function newSkill(skill, set) {
  return { id: skill.key, set: requiresAllSets(skill) ? "all" : set || "all", supports: [] };
}

export function validSkills(tree, plan) {
  if (plan.skills === undefined) return true;
  if (!Array.isArray(plan.skills) || !plan.skills.length || plan.skills.length > maxSkills || !tree.catalogue) return false;
  const { gems } = tree.catalogue;
  const sets = setCount(tree, plan) === 3 ? ["all", "1", "2", "3", "12", "13", "23"] : ["all", "1", "2"];
  const used = new Set();
  for (const row of plan.skills) {
    const skill = gems.get(row?.id);
    if (
      !skill?.parts ||
      used.has(row.id) ||
      !sets.includes(row.set) ||
      (row.set !== "all" && requiresAllSets(skill)) ||
      Object.keys(row).length !== 3 ||
      !Array.isArray(row.supports) ||
      row.supports.length > maxSupports
    )
      return false;
    used.add(row.id);
    const supports = row.supports.map((key) => gems.get(key));
    if (socketIssue(skill, supports)) return false;
    for (const support of supports) {
      if (!exclusive(support)) continue;
      if (used.has(support.key)) return false;
      used.add(support.key);
    }
  }
  return true;
}

export function usesGems(plan) {
  return !!plan.skills || (Array.isArray(plan.milestones) && plan.milestones.some((step) => step?.skills));
}

export function validGemRevision(tree, plan) {
  if (!usesGems(plan)) return plan.gem_revision === undefined;
  return !!tree.catalogue && tree.catalogue.revision === plan.gem_revision;
}

export function skillCount(plan) {
  const count = plan.skills?.length ?? 0;
  return `${count} ${count === 1 ? "skill" : "skills"}`;
}

export function setName(set) {
  if (set === "all") return "All sets";
  return `${set.length > 1 ? "Sets" : "Set"} ${Array.from(set, (n) => "I".repeat(Number(n))).join(" and ")}`;
}

function normalize(text) {
  return text.toLowerCase().normalize("NFD").replace(/\p{M}/gu, "").replace(/['’]/g, "");
}

export function searchGems(pool, query, filter, recommended = []) {
  const words = normalize(query.trim()).split(/\s+/);
  const phrase = words.join(" ");
  const hits = [];
  for (const gem of pool) {
    if (filter === "recommended" && !recommended.includes(gem.key)) continue;
    if (filter === "lineage" && !gem.lineage) continue;
    if (["skill", "spirit"].includes(filter) && gem.kind !== filter) continue;
    const name = normalize(gem.name);
    if (!words.every((word) => gem.search.includes(word))) continue;
    // Enter accepts the first result. An exact gem name must always win,
    // even if another gem contains every word in a different order.
    let rank = name === phrase ? Number.POSITIVE_INFINITY : 0;
    for (const word of words) rank += name.startsWith(word) ? 3 : name.includes(word) ? 2 : 0;
    hits.push({ gem, rank });
  }
  return hits.sort((a, b) => b.rank - a.rank || a.gem.name.localeCompare(b.gem.name, "en")).map((hit) => hit.gem);
}

function gemRules(gem) {
  return JSON.stringify([
    gem.kind,
    gem.level,
    gem.tags,
    gem.parts,
    gem.meta,
    gem.lineage,
    gem.families,
    gem.allowed,
    gem.excluded,
    gem.adds,
    gem.minions,
    gem.ignore_minions,
  ]);
}

// Never silently drop a gem during an upgrade. Keep the candidate for
// review, but a missing or newly incompatible link prevents copying it.
export function compareSkills(before, after, plan, changes, link) {
  if (!plan.skills) return true;
  if (!after.catalogue) {
    changes.push("Gem data unavailable for this patch.");
    return false;
  }
  let available = true;
  const from = before.catalogue.gems;
  const to = after.catalogue.gems;
  for (const row of plan.skills) {
    for (const key of [row.id, ...row.supports]) {
      const old = from.get(key);
      const next = to.get(key);
      if (!next || next.id !== old.id) {
        changes.push(link(`Unavailable gem · ${old.name}`, { gem: old }));
        available = false;
        continue;
      }
      const change = (text) => changes.push(link(text, { gem: old }, { gem: next }));
      if (old.name !== next.name) change(`Renamed gem · ${old.name} → ${next.name}`);
      if (old.description !== next.description || old.spirit !== next.spirit) change(`Gem changed · ${old.name}`);
      else if (gemRules(old) !== gemRules(next)) change(`Gem rules changed · ${old.name}`);
    }
    const skill = to.get(row.id);
    const links = row.supports.map((key) => to.get(key));
    if (skill?.parts && links.every(Boolean)) {
      const issue = socketIssue(skill, links);
      if (issue) {
        const mentioned = [skill, ...links].filter((gem) => issue.includes(gem.name));
        changes.push(link(issue, ...mentioned.map((gem) => ({ gem }))));
      }
    }
    if (row.set !== "all" && skill?.parts && requiresAllSets(skill)) {
      changes.push(link(`${skill.name} now requires all weapon sets. Select All before upgrading.`, { gem: skill }));
    } else if (setCount(after, plan) === 2 && !["all", "1", "2"].includes(row.set)) {
      changes.push(link(`Unavailable weapon set · ${from.get(row.id).name}`, { gem: from.get(row.id) }));
    }
  }
  return available;
}
