import { allocations, chosen } from "./allocations.js";
import { nodeAt } from "./ascendancies.js";
import { grantTip } from "./effects.js";

// Combine only simple additive lines with identical qualifiers. Preserve
// compound effects and "more"/"less" modifiers verbatim as separate lines.
const additive = /^([+-]?\d+(?:\.\d+)?)(%?) (increased |reduced |to )(.+)$/;
const offence =
  /damage|speed|critical|attack|spell|penetrat|shock|ignite|accuracy|minion|ailment|(?:more|increased) (?:\w+ )?stun buildup/i;
const defence = /armour|resistance|shield|evasion|block|life|stun|defen|deflection/i;
// Check who receives the effect before matching broad words such as
// "damage". An enemy's reduced resistance is an offensive bonus.
const enemyEffect = /^enemies (?:you\b|\w+ by you\b|in your presence\b)|\bhits ignore\b|\benemy .*resistances?\b/i;
const armourBreak = /\bbreak (?:.* )?armour\b|fully broken armour|armour break duration/i;
const mitigation = [
  /^(?:(?:\d+% )?(?:of|amount of|less|more|increased|reduced) )?(?:\w+ )?damage (?:from hits )?(?:is )?(?:taken|prevented)\b/i,
  /^(?:(?:you )?take |defend |prevent |gain guard )|\b(?:against|hitting) you\b|armour also applies|damage reduction|\brecoup\b/i,
  /(?:stun|ailment|freeze) threshold|^(?:(?:you )?cannot be |(?:you are )?(?:immune to|unaffected by)|gain immunity to)/i,
  /^(?:remove|(?:\d+% )?reduced|debuffs|damaging ailments|deflected hits).*\b(?:on|from) you\b/i,
];

function category(name) {
  // "While Ignited" can qualify either Armour or Fire Damage.
  const modifier = name.replace(/^body armour grants /i, "");
  const subject = /^(?:[+-]?\d+%? |regenerate |recover )/i.test(modifier) ? modifier.split(/ (?:if|while|when) /i, 1)[0] : modifier;
  if (enemyEffect.test(subject) || armourBreak.test(subject)) return "Offence";
  if (mitigation.some((pattern) => pattern.test(subject))) return "Defence";
  if (offence.test(subject)) return "Offence";
  return defence.test(subject) ? "Defence" : "Other";
}

export function totals(tree, plan, set) {
  const attributes = { ...tree.character.base };
  const keys = Object.keys(attributes);
  const entries = [];
  const grouped = new Map();
  for (const [id, choice] of Object.entries(allocations(plan, set))) {
    const node = chosen(nodeAt(tree, id, plan.ascendancy), choice);
    for (const key of keys) attributes[key] += node[key] || 0;
    if (node.isGenericAttribute && keys.includes(choice)) {
      attributes[choice] += 5;
      continue;
    }
    // The notable unlocks choices. Only the selected travel effects grant bonuses.
    if (id === tree.choices?.wisdom?.key) continue;
    for (const line of node.stats) {
      // Choice prompts and introductions belong in the picker. Keep
      // permanent benefits on the parent and the chosen option’s effects.
      if (node.options && (/^(Select|Choose) /.test(line) || (line.endsWith(":") && node.stats.some((s) => s.startsWith("• "))))) continue;
      // Some exports list the Martial Artist's flat grant only in its text.
      const all = /^\+(\d+) to all Attributes$/.exec(line);
      if (all) {
        for (const key of keys) {
          if (!node[key]) attributes[key] += Number(all[1]);
        }
      }
      const parts = additive.exec(line);
      if (!parts || /\d| per | for every | if | while | when |against | with | for each /i.test(parts[4])) {
        const grant = node.effects?.find((effect) => effect.text === line && effect.description);
        entries.push(grant ? { name: line, tip: grantTip(grant) } : { name: line });
        continue;
      }
      const [, amount, unit, operation, subject] = parts;
      const label = operation === "to " ? subject : `${operation.trim()} ${subject}`;
      const key = unit + operation + subject;
      let row = grouped.get(key);
      if (!row) {
        row = { name: label[0].toUpperCase() + label.slice(1), unit, value: 0 };
        entries.push(row);
        grouped.set(key, row);
      }
      row.value += Number(amount);
    }
  }
  for (const row of entries) {
    row.category = category(row.name);
    if (row.value !== undefined) row.amount = (row.value > 0 ? "+" : "") + Number(row.value.toFixed(3)) + row.unit;
  }
  entries.sort((a, b) => Math.abs(b.value || 0) - Math.abs(a.value || 0));
  return { attributes, entries };
}
