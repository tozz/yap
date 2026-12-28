import { chosen } from "./allocations.js";
import { grantTip } from "./effects.js";

// Use the displayed socket and choice, never the first record with that
// name. Travel effects, class overrides and follow-up skills can all differ.
export function passiveTip(node, value) {
  const current = chosen(node, value);
  const lines = [node.name];
  for (const effect of current.effects ?? []) {
    if (effect.text) lines.push(effect.text);
    if (effect.description) lines.push(grantTip(effect, false));
  }
  if (!current.effects) lines.push(...(current.stats ?? []));
  if (node.options && current === node) {
    lines.push(`Choose 1 of ${node.options.size} effects`);
    for (const option of node.options.values()) {
      if (option.child) lines.push(option.name);
      lines.push(...option.stats);
    }
  }
  return [...new Set(lines)].join("\n");
}
