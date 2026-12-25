// GGG markup is a small text format, never HTML. Keep the displayed wording
// separate from the reference used to find the same mechanic elsewhere.
const token = /<underline>\{([^{}]+)\}|\[([^\]|]+)(?:\|([^\]]+))?\]/g;

export function parseEffect(source) {
  const parts = [];
  let end = 0;
  let skill;
  for (const match of source.matchAll(token)) {
    if (match.index > end) parts.push(source.slice(end, match.index));
    const [raw, grant, id, label] = match;
    if (grant) skill = grant;
    parts.push({ id, label: grant || label || id });
    end = match.index + raw.length;
  }
  if (end < source.length) parts.push(source.slice(end));
  return { parts, skill, text: parts.map((part) => part.label ?? part).join("") };
}

export function readEffects(node, lines, references, grants, owner = node) {
  node.effects = lines.map(parseEffect);
  node.stats = node.effects.map((effect) => effect.text);
  node.search = [node.name, ...node.stats].join(" ").toLowerCase();
  if (node.isMastery) return;
  for (const effect of node.effects) {
    // Find a granted skill by its tags or description without treating
    // the skill's own effects as stats granted by the passive.
    const skill = effect.skill && grants?.[effect.skill];
    if (skill?.description) {
      if (skill.tags) effect.tags = parseEffect(skill.tags);
      effect.description = parseEffect(skill.description);
      effect.skillText = [effect.tags?.text, effect.description.text].join(" ").toLowerCase();
      node.search += ` ${effect.skillText}`;
    }
    for (const { id } of referenceParts(effect)) {
      if (!id) continue;
      if (!references.has(id)) references.set(id, new Set());
      references.get(id).add(owner);
    }
  }
}

export function referenceParts(effect) {
  if (!effect.description) return effect.parts;
  return [...effect.parts, ...(effect.tags?.parts ?? []), ...effect.description.parts];
}

function line(tag, effect, tree) {
  const root = document.createElement(tag);
  for (const part of effect.parts) {
    if (typeof part === "string") {
      root.append(part);
      continue;
    }
    const linked = tree?.references.has(part.id);
    const definition = part.id && tree?.definitions[part.id];
    const el = document.createElement(linked ? "button" : "span");
    el.textContent = part.label;
    if (linked) {
      el.type = "button";
      el.dataset.reference = part.id;
      el.setAttribute("aria-label", `Find passives referencing ${part.label}`);
    }
    if (Array.isArray(definition)) {
      const [term, description] = definition;
      el.className = "tooltip definition";
      el.dataset.tooltip = `${term}\n${description}`;
      el.setAttribute("aria-description", description);
      if (!linked) el.tabIndex = 0;
    } else if (linked) {
      el.title = `Find passives referencing ${part.label}`;
    }
    if (!part.id) el.className = "skill";
    root.append(el);
  }
  return root;
}

export function effectLine(effect, tree) {
  if (!tree || !effect.description) return line("p", effect, tree);
  const disclosure = document.createElement("details");
  disclosure.append(line("summary", effect));
  if (effect.tags) disclosure.append(line("small", effect.tags, tree));
  disclosure.append(line("p", effect.description, tree));
  return disclosure;
}
