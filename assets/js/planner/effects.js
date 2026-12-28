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

export function readEffects(node, lines, references, { grants, choices }, owner = node) {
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
      effect.tabs = (skill.tabs ?? choices?.grantTabs?.[effect.skill] ?? []).map(({ name, description }) => ({
        description: parseEffect(description),
        name,
      }));
      effect.skillText = [effect.tags?.text, effect.description.text, ...effect.tabs.flatMap((tab) => [tab.name, tab.description.text])]
        .join(" ")
        .toLowerCase();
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
  return [
    ...effect.parts,
    ...(effect.tags?.parts ?? []),
    ...effect.description.parts,
    ...effect.tabs.flatMap((tab) => tab.description.parts),
  ];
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

export function grantTip(effect, includeName = true) {
  const tabs = effect.tabs?.flatMap((tab) => [tab.name, tab.description.text]) ?? [];
  return [includeName && effect.skill, effect.tags?.text, effect.description?.text, ...tabs].filter(Boolean).join("\n");
}

function related(name, description, tree) {
  const section = document.createElement("div");
  section.className = "related";
  const label = document.createElement("b");
  label.textContent = name;
  if (tree && description) label.dataset.gameTip = `${name}\n${description.text}`;
  section.append(label);
  if (description) section.append(line("p", description, tree));
  return section;
}

function skillDetails(effect, tree) {
  const disclosure = document.createElement("details");
  const summary = line("summary", effect);
  summary.dataset.gameTip = grantTip(effect);
  disclosure.append(summary);
  if (effect.tags) disclosure.append(line("small", effect.tags, tree));
  disclosure.append(line("p", effect.description, tree));
  return disclosure;
}

export function effectLine(effect, tree) {
  if (!effect.description) return line("p", effect, tree);
  const primary = tree ? skillDetails(effect, tree) : line("p", effect);
  if (tree && !effect.tabs.length) return primary;

  // Keep the extra action visible even with the primary description
  // folded. The transient hint has no controls and can't scroll.
  const grant = document.createElement("div");
  grant.className = "grant";
  grant.append(primary);
  if (!tree && effect.tabs.length !== 1) {
    if (effect.tabs.length) grant.append(related(effect.tabs.map((tab) => tab.name).join(" · ")));
    grant.append(line("p", effect.description));
  } else {
    for (const tab of effect.tabs) grant.append(related(tab.name, tab.description, tree));
  }
  return grant;
}
