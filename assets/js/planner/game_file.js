import { nodeAt } from "./ascendancies.js";
import { setName, skillCount } from "./gems.js";
import { milestoneLabel, withSnapshot } from "./milestones.js";
import { points, validPlan } from "./tree.js";

function safePart(name, limit) {
  const clean = name
    .replace(/[\p{Cc}\p{Cf}<>:"/\\|?*]+/gu, " ")
    .replace(/\s+/g, " ")
    .trim();
  // Stay below the common 255-byte filename limit even for astral text.
  const encoder = new TextEncoder();
  let label = "";
  for (const char of clean) {
    if (encoder.encode(label + char).length > limit) break;
    label += char;
  }
  return label.replace(/^[. ]+|[. ]+$/g, "");
}

function filename(name, milestone) {
  // Keep the ordinal even when the build name fills the byte budget.
  let label = safePart(name, milestone ? 118 : 236);
  const stem = label.split(".", 1)[0].trimEnd();
  if (!label || /^(con|prn|aux|nul|conin\$|conout\$|(?:com|lpt)[\d¹²³])$/i.test(stem)) label = `YAP - ${label || "Build"}`;
  if (milestone) label += ` — ${safePart(milestone, 118)}`;
  return `${label}.build`;
}

function pointCount(value, type) {
  return `${value} ${type} ${value === 1 ? "point" : "points"}`;
}

// GGG's experimental v1 format uses PassiveSkills IDs, with optional
// weapon_set and additional_text. Selection IDs and numeric tree keys
// belong to YAP. See https://www.pathofexile.com/developer/docs/game
function exportPassives(tree, plan, report) {
  const passives = [];
  for (const [set, nodes] of [["", plan.allocated], ...Object.entries(plan.sets ?? {})]) {
    const prefix = set ? `Set ${set} · ` : "";
    if (set === "3" && Object.keys(nodes).length) {
      const names = Object.keys(nodes).map((key) => tree.nodes.get(key).name);
      report.errors.push(
        `The game format has no third weapon set. Refund or reassign these Set III passives before exporting — ${names.join(", ")}.`,
      );
      continue;
    }
    function add(node, tip) {
      const id = node.passiveId;
      if (!id) {
        report.errors.push(`${prefix}${node.name} has no game ID.`);
        return;
      }
      const entry = { id };
      if (set) entry.weapon_set = Number(set);
      if (tip) {
        entry.additional_text = tip;
        const label = `${prefix + node.name} · ${tip}`;
        report.tips.set(label, (report.tips.get(label) ?? 0) + 1);
      }
      passives.push(set || tip ? entry : id);
    }
    for (const [key, value] of Object.entries(nodes)) {
      const node = nodeAt(tree, key, plan.ascendancy);
      const option = node.options?.get(value);
      if (option?.child) {
        // Path Seeker and Traditions of Combat have distinct child sockets.
        add(node);
        add(tree.nodes.get(option.key));
      } else if (node.isGenericAttribute) {
        add(node, `Choose ${node.travel.get(value).text}`);
      } else if (option) {
        add(node, `Choose ${option.stats.join(" · ")}`);
      } else if (node.weaponMastery) {
        add(node, `Choose for weapon set ${set}`);
      } else {
        add(node);
      }
    }
  }
  return passives;
}

function exportSkills(tree, plan, report) {
  const { gems } = tree.catalogue;
  return plan.skills.map((row) => {
    const skill = gems.get(row.id);
    if (skill.meta) report.errors.push(`${skill.name} is a Meta gem. Remove it to export with the current game format.`);
    if (row.set.includes("3"))
      report.errors.push(`Move ${skill.name} off set III before exporting. The game format has no third weapon set.`);
    const result = { id: skill.id };
    const tips = [];
    if (row.set !== "all") tips.push(`Use with ${setName(row.set)}.`);
    if (row.supports.length) {
      result.support_skills = row.supports.map((key) => gems.get(key).id);
      for (const key of row.supports) {
        const support = gems.get(key);
        if (support.lineage) tips.push(`${support.name} is a drop-only Lineage support.`);
      }
    }
    if (tips.length) {
      result.additional_text = tips.join(" ");
      report.tips.set(`${skill.name} · ${result.additional_text}`, 1);
    }
    return result;
  });
}

export function gameFile(tree, build, index = -1, { includeNotes = false } = {}) {
  const report = { errors: [], tips: new Map() };
  const entry = build.milestones?.[index];
  if (!validPlan(tree, build) || !Number.isInteger(index) || (index !== -1 && !entry)) {
    report.errors.push("This snapshot does not match the loaded tree. Reopen the build and try again.");
    return report;
  }
  const plan = entry ? withSnapshot(build, entry) : build;
  const milestone = entry && milestoneLabel(entry, index);
  const name = milestone ? `${build.name} — ${milestone}` : build.name;
  const file = { name };
  if (includeNotes) {
    const description = [build.notes, entry?.notes].filter((text) => text?.trim()).join("\n\n");
    if (description) file.description = description;
  }
  if (plan.ascendancy) file.ascendancy = plan.ascendancy;
  file.passives = exportPassives(tree, plan, report);
  if (plan.skills) file.skills = exportSkills(tree, plan, report);
  const { passive, ascendancy } = points(tree, plan);
  const character = tree.ascendancies.get(plan.ascendancy)?.name ?? plan.class;
  report.summary = `${character} · ${pointCount(passive, "passive")} · ${pointCount(ascendancy, "ascendancy")}`;
  if (plan.skills) report.summary += ` · ${skillCount(plan)}`;
  if (!file.passives.length && !file.skills && !report.errors.length) {
    report.errors.push("This snapshot has no allocated passives or skills. Allocate a passive or add a skill before exporting.");
  }
  if (!report.errors.length) {
    report.file = file;
    report.filename = filename(build.name, milestone);
  }
  return report;
}
