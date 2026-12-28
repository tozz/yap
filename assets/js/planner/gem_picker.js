import { dialogInteractive } from "../hooks/dialog.js";
import { exclusive, newSkill, requiresAllSets, searchGems, socketIssue } from "./gems.js";
import { element } from "./search.js";

// A 404 can arrive just after the server announces a completed import.
// Only retry images that were already outstanding at that point.
const retryOnError = new WeakSet();

export function retryGemIcons(root, catalogue) {
  if (!catalogue) return;
  for (const image of root.querySelectorAll(".gem-icon img")) {
    if (!image.naturalWidth) retryOnError.add(image);
  }
  for (const icon of root.querySelectorAll(".gem-icon[data-missing]")) {
    const gem = catalogue.gems.get(icon.dataset.missing);
    if (gem) icon.replaceWith(gemIcon(gem));
  }
}

export function gemIcon(gem) {
  const icon = document.createElement("span");
  icon.className = "gem-icon";
  icon.setAttribute("aria-hidden", "true");
  if (gem.kind === "support") icon.dataset.color = gem.color;
  const picture = document.createElement("img");
  picture.alt = "";
  picture.loading = "lazy";
  picture.decoding = "async";
  picture.draggable = false;
  picture.onerror = () => {
    if (retryOnError.delete(picture)) {
      icon.replaceWith(gemIcon(gem));
      return;
    }
    icon.dataset.missing = gem.key;
    icon.textContent = gem.name
      .replace(/ (?:I{1,3}|IV|V)$/, "")
      .split(/\s+/)
      .slice(0, 2)
      .map((w) => w[0])
      .join("");
  };
  picture.src = gem.icon;
  icon.append(picture);
  return icon;
}

export function gemLabel(gem) {
  const category = gem.kind === "support" ? "Support" : gem.kind === "spirit" ? "Spirit" : "Skill";
  const tier = gem.kind === "support" ? "Tier" : "Level";
  const label = gem.lineage ? "Lineage support" : `${category} · ${tier} ${gem.level}`;
  if (gem.spirit === "variable") return `${label} · Spirit varies by level`;
  return gem.spirit ? `${label} · ${gem.spirit} Spirit` : label;
}

export function gemTip(gem) {
  return [gem.name, gemLabel(gem), gem.tags.join(" · "), gem.description].filter(Boolean).join("\n");
}

export function gemInfo(gem) {
  const info = element("span", "");
  info.className = "info";
  info.append(element("strong", gem.name), element("small", gem.tags.slice(0, 4).join(" · ") || gemLabel(gem)));
  return info;
}

const filters = ["all", "skill", "spirit", "recommended", "lineage"];
const scrollWithinList = { block: "nearest", container: "nearest" };

function resultCount(count, query, filter, skill) {
  if (query.trim()) return `${count} ${count === 1 ? "match" : "matches"}`;
  if (filter === "recommended") return `${count} suggested`;
  if (filter === "lineage") return `${count} Lineage`;
  return `${count} ${skill ? "compatible" : "available"}`;
}

export function bindGemPicker(editor, commit) {
  const { $, tree, on } = editor;
  const dialog = $("gem-picker");
  const input = $("gem-query");
  const list = $("gem-results");
  const submit = $("choose-gem");
  const remove = $("remove-support");
  let session;
  let filter;
  let items = [];
  let selected = -1;
  let restore;

  function interactive() {
    return session && dialogInteractive(dialog) && !editor.readOnly;
  }

  function preview(gem) {
    const details = $("gem-preview");
    details.replaceChildren();
    details.hidden = !gem;
    if (!gem) return;
    const type = element("p", gemLabel(gem));
    type.className = "type";
    const title = element("h3", gem.name);
    const icon = gemIcon(gem);
    icon.dataset.gameTip = title.dataset.gameTip = gemTip(gem);
    details.append(icon, title, type);
    const tags = [...(gem.groups ?? []), ...gem.tags];
    if (tags.length) details.append(element("p", [...new Set(tags)].join(" · ")));
    // Two published supports describe a player-only condition that their
    // type rules omit. Warn only if a minion is what qualified the link.
    if (
      session.skill &&
      gem.description.includes("you use yourself") &&
      socketIssue(session.skill, [...session.linked, { ...gem, ignore_minions: true }])
    ) {
      details.append(element("strong", "Only the minion matches. This support says you must use the skill yourself. Check it in game."));
    }
    details.append(element("p", gem.description));
    if (gem.parts && requiresAllSets(gem)) details.append(element("strong", "Must be active in all weapon sets."));
    if (gem.meta) details.append(element("p", "Meta gems can’t be exported to the game. Only their support gems can be planned here."));
    if (gem.lineage) details.append(element("p", "Lineage support · One copy per build."));
    if (session.skill?.recommended.includes(gem.key)) {
      const suggestion = element("strong", `Suggested for ${session.skill.name}`);
      suggestion.dataset.gameTip = gemTip(session.skill);
      details.append(suggestion);
    }
    details.scrollTop = 0;
  }

  function select(index, scroll = false) {
    const previous = list.children[selected];
    if (previous) previous.setAttribute("aria-selected", "false");
    selected = index;
    const option = list.children[index];
    const gem = items[index];
    submit.disabled = !gem || gem === session.current;
    preview(gem);
    if (!option) {
      input.removeAttribute("aria-activedescendant");
      return;
    }
    option.setAttribute("aria-selected", "true");
    input.setAttribute("aria-activedescendant", option.id);
    if (scroll) option.scrollIntoView(scrollWithinList);
  }

  function search(nextFilter = filter, initial = false) {
    if (!session) return;
    filter = nextFilter;
    for (const id of filters) $(`filter-${id}`).setAttribute("aria-pressed", String(filter === id));
    items = searchGems(session.pool, input.value, filter, session.skill?.recommended);
    if (!input.value.trim() && filter === "all" && session.skill) {
      const suggested = (v) => Number(session.skill.recommended.includes(v.key));
      items.sort((a, b) => suggested(b) - suggested(a));
    }
    const current = initial && session.current ? items.indexOf(session.current) : -1;
    const options = items.map((gem, index) => {
      const li = element("li", "");
      li.id = `gem-option-${index}`;
      li.dataset.gameTip = gemTip(gem);
      li.setAttribute("role", "option");
      li.setAttribute("aria-selected", "false");
      li.append(gemIcon(gem), gemInfo(gem));
      // Without tags, gemInfo already includes the tier, level or Lineage label.
      if (gem === session.current) li.append(element("small", "Linked"));
      else if (gem.tags.length) li.append(element("small", gem.lineage ? "Lineage" : `${session.skill ? "Tier" : "Lv."} ${gem.level}`));
      li.onclick = () => {
        if (interactive()) select(index);
      };
      li.ondblclick = () => {
        if (interactive() && selected === index && !submit.disabled) submit.click();
      };
      return li;
    });
    list.replaceChildren(...options);
    list.scrollTop = 0;
    $("gem-count").textContent = resultCount(items.length, input.value, filter, session.skill);
    $("gem-empty").hidden = !!items.length;
    select(current >= 0 ? current : items.length ? 0 : -1, current >= 0);
  }

  function open(rowIndex = -1, socket = -1) {
    const plan = editor.plan;
    const rows = plan.skills ?? [];
    const row = rows[rowIndex];
    if (row) socket = Math.min(socket, row.supports.length);
    const { gems } = tree.catalogue;
    const skill = row && gems.get(row.id);
    const current = row && gems.get(row.supports[socket]);
    if (editor.readOnly && !current) return;
    const linked = row?.supports.filter((_, i) => i !== socket).map((id) => gems.get(id));
    const pool = [];
    if (!editor.readOnly) {
      const used = new Set(rows.map((r) => r.id));
      for (const r of rows) {
        if (r === row) continue;
        for (const key of r.supports) if (exclusive(gems.get(key))) used.add(key);
      }
      for (const gem of gems.values()) {
        if (used.has(gem.key)) continue;
        if (skill ? gem.kind === "support" && !socketIssue(skill, [...linked, gem]) : gem.kind !== "support") pool.push(gem);
      }
    }
    restore = null;
    session = { current, linked, plan, pool, row, rowIndex, skill, socket };
    $("gem-picker-title").textContent = skill ? `${skill.name} · ${editor.readOnly ? "Support" : "Choose support"}` : "Choose a skill";
    if (skill) $("gem-picker-title").dataset.gameTip = gemTip(skill);
    else delete $("gem-picker-title").dataset.gameTip;
    input.value = "";
    $("gem-search").hidden = $("gem-options").hidden = submit.hidden = editor.readOnly;
    $("filter-skill").hidden = $("filter-spirit").hidden = !!skill;
    $("filter-recommended").hidden = !skill || !pool.some((gem) => skill.recommended.includes(gem.key));
    $("filter-lineage").hidden = !skill || !pool.some((gem) => gem.lineage);
    $("filter-all").textContent = skill ? "Compatible" : "All";
    remove.hidden = !current || editor.readOnly;
    $("cancel-gem").textContent = editor.readOnly ? "Close" : "Cancel";
    submit.textContent = current ? "Replace support" : skill ? "Link support" : "Add skill";
    // A closed dialog has no layout boxes. Reset the result and preview
    // scroll positions only after showModal() has made them scrollable.
    dialog.dispatchEvent(new CustomEvent("dialog:open"));
    if (editor.readOnly) preview(current);
    else {
      search("all", true);
      input.focus({ preventScroll: true });
    }
  }

  function choose(gem) {
    if (!interactive() || session.plan !== editor.plan) return;
    const { rowIndex, socket, row, skill, current } = session;
    const rows = editor.plan.skills ?? [];
    let next;
    if (row) {
      const links = gem ? [gem.key] : [];
      const supports = row.supports.toSpliced(socket, current ? 1 : 0, ...links);
      const issue = socketIssue(
        skill,
        supports.map((key) => tree.catalogue.gems.get(key)),
      );
      if (issue) {
        const warning = element("p", `${issue} Remove dependent supports first.`);
        warning.setAttribute("role", "alert");
        preview(items[selected]);
        const details = $("gem-preview");
        details.hidden = false;
        details.prepend(warning);
        details.scrollTop = 0;
        return;
      }
      next = rows.with(rowIndex, { ...row, supports });
    } else {
      next = [...rows, newSkill(gem, editor.set)];
    }
    if (!commit(next, gem ? `Added ${gem.name}.` : `Removed ${current.name}.`)) return;
    restore = row ? `support-${rowIndex}-${socket}` : `support-${rows.length}-0`;
    session = null;
    dialog.dispatchEvent(new CustomEvent("dialog:close"));
  }

  window.addEventListener(
    "resize",
    () => {
      if (interactive()) list.children[selected]?.scrollIntoView(scrollWithinList);
    },
    { signal: editor.signal },
  );
  // The combobox owns keyboard focus, even when choosing an option with the mouse.
  on("gem-results", "mousedown", (event) => event.preventDefault());
  on("gem-query", "input", () => {
    if (interactive()) search();
  });
  on("gem-query", "keydown", (event) => {
    if (event.isComposing || !interactive()) return;
    if (event.key === "Enter") {
      event.preventDefault();
      if (!submit.disabled) submit.click();
    } else if (items.length && ["ArrowUp", "ArrowDown"].includes(event.key)) {
      event.preventDefault();
      const direction = event.key === "ArrowUp" ? -1 : 1;
      select((selected + direction + items.length) % items.length, true);
    }
  });
  for (const id of filters)
    on(`filter-${id}`, "click", () => {
      if (!interactive()) return;
      search(id);
      input.focus({ preventScroll: true });
    });
  on("choose-gem", "click", () => {
    if (!submit.disabled && items[selected]) choose(items[selected]);
  });
  on("remove-support", "click", () => {
    if (session?.current) choose(null);
  });
  on("gem-picker", "close", () => {
    if (dialog.open) return;
    session = null;
    items = [];
    input.removeAttribute("aria-activedescendant");
    list.replaceChildren();
    if (restore) $(restore)?.focus();
    restore = null;
  });
  return { open };
}
