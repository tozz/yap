import { setCount } from "./allocations.js";
import { bindGemPicker, gemIcon, gemInfo, gemLabel, retryGemIcons } from "./gem_picker.js";
import { latestGems, loadGems, maxSkills, maxSupports, newSkill, requiresAllSets, setName } from "./gems.js";
import { element } from "./search.js";

const starterGroups = {
  Druid: "Primal",
  Duelist: "Sword",
  Huntress: "Spear",
  Mercenary: "Crossbow",
  Monk: "Quarterstaff",
  Ranger: "Bow",
  Shadow: "Dagger & Trap",
  Sorceress: "Elemental",
  Warrior: "Mace",
  Witch: "Occult",
};

function icon(name) {
  const mark = element("span", "");
  mark.className = `icon fa-light-${name}`;
  mark.setAttribute("aria-hidden", "true");
  return mark;
}

function action(label, handle) {
  const control = element("button", "");
  control.type = "button";
  control.title = label;
  control.setAttribute("aria-label", label);
  control.onclick = handle;
  return control;
}

function nextSet(set, value, count) {
  if (value === "all" || set === value) return "all";
  if (set === "all" || count === 2) return value;
  const toggled = set.includes(value) ? set.replace(value, "") : [...set, value].sort().join("");
  return toggled.length === count ? "all" : toggled;
}

export function bindSkills(editor) {
  const { $, on, tree, signal, hook } = editor;
  const main = $("skills-view");
  const add = $("add-skill");
  const treeTab = document.getElementById("view-tree");
  const skillsTab = document.getElementById("view-skills");
  const status = $("skill-status");
  const picker = bindGemPicker(editor, commit);
  let loading = false;
  let previous;
  const expanded = new Set();
  main.hidden = true;

  function commit(rows, message) {
    const draft = { ...editor.plan, gem_revision: tree.catalogue.revision };
    if (rows.length) draft.skills = rows;
    else delete draft.skills;
    if (!editor.change(draft)) return false;
    editor.announce(message);
    return true;
  }

  function weapons(row, index, gem, rows) {
    const group = element("div", "");
    group.className = "weapons";
    if (requiresAllSets(gem)) {
      group.textContent = "All sets required";
      return group;
    }
    const count = setCount(tree, editor.plan);
    if (editor.readOnly) {
      group.textContent = setName(row.set);
      return group;
    }
    group.setAttribute("role", "group");
    group.setAttribute("aria-label", `Weapon sets for ${gem.name}`);
    group.append(element("span", "Weapon sets"));
    for (const value of ["all", "1", "2", "3"].slice(0, count + 1)) {
      const field = `weapon-${index}-${value}`;
      const button = action(`${gem.name} · ${setName(value)}`, () => {
        const set = nextSet(row.set, value, count);
        if (row.set === set) return;
        if (commit(rows.with(index, { ...row, set }), `${gem.name} · ${setName(set)}.`)) $(field).focus({ preventScroll: true });
      });
      button.id = field;
      button.dataset.set = value;
      button.textContent = value === "all" ? "All" : "I".repeat(Number(value));
      button.setAttribute("aria-pressed", String(row.set.includes(value)));
      group.append(button);
    }
    return group;
  }

  function tools(rows, index, gem) {
    const tools = element("div", "");
    tools.className = "tools";
    if (rows.length > 1) {
      for (const [direction, offset] of [
        ["up", -1],
        ["down", 1],
      ]) {
        const target = index + offset;
        const move = action(`Move ${gem.name} ${direction}`, () => {
          const next = rows.with(target, rows[index]).with(index, rows[target]);
          if (commit(next, `Moved ${gem.name} ${direction}.`)) {
            const focus = $(`move-${target}-${direction}`);
            (focus.disabled ? $(`skill-${target}`) : focus).focus();
          }
        });
        move.id = `move-${index}-${direction}`;
        move.disabled = !rows[target];
        move.append(icon(`chevron-${direction}`));
        tools.append(move);
      }
    }
    const remove = action(`Remove ${gem.name} and its supports`, () => {
      const next = rows.toSpliced(index, 1);
      if (commit(next, `Removed ${gem.name}. Undo to restore this skill and its supports.`)) {
        const focus = next.length ? $(`skill-${Math.min(index, next.length - 1)}`) : $("browse-gems");
        focus.focus();
      }
    });
    remove.id = `remove-skill-${index}`;
    remove.className = "remove";
    remove.append(icon("trash-can"));
    tools.append(remove);
    return tools;
  }

  function sockets(row, index, gem) {
    const links = element("div", "");
    links.className = "links";
    links.setAttribute("role", "group");
    links.setAttribute("aria-label", `Supports for ${gem.name}`);
    for (let i = 0; i < maxSupports; i++) {
      const support = tree.catalogue.gems.get(row.supports[i]);
      const name = support?.name ?? `Link support ${i + 1}`;
      const button = action(`${gem.name} · ${name}`, () => picker.open(index, i));
      button.id = `support-${index}-${i}`;
      button.disabled = !support && editor.readOnly;
      // The unfilled sockets all append the same next link. Keep a single
      // tab stop for that action while accepting any free socket by pointer.
      if (i > row.supports.length) button.tabIndex = -1;
      button.setAttribute("aria-haspopup", "dialog");
      if (support) {
        button.append(gemIcon(support), element("span", support.name));
      } else {
        const empty = element("span", "");
        empty.className = "socket";
        if (!editor.readOnly) empty.append(icon("plus"));
        button.append(empty);
        if (i === row.supports.length && !editor.readOnly) button.append(element("span", "Link support"));
      }
      links.append(button);
    }
    if (row.supports.length) {
      const names = element("p", row.supports.map((key) => tree.catalogue.gems.get(key).name).join(" · "));
      names.className = "names";
      names.setAttribute("aria-hidden", "true");
      links.append(names);
    }
    return links;
  }

  function skillRow(row, index, rows) {
    const gem = tree.catalogue.gems.get(row.id);
    const item = element("li", "");
    const banner = element("div", "");
    banner.className = "heading";
    const details = element("details", "");
    const title = element("summary", "");
    title.id = `skill-${index}`;
    title.append(gemIcon(gem), gemInfo(gem), icon("chevron-down"));
    details.open = expanded.has(row.id);
    details.ontoggle = () => {
      if (details.open) expanded.add(row.id);
      else expanded.delete(row.id);
    };
    details.append(title, element("strong", gemLabel(gem)), element("p", gem.description));
    if (gem.meta) details.append(element("p", "Only supports can be linked here. The game file format doesn’t support Meta gems."));
    banner.append(details, weapons(row, index, gem, rows));
    if (!editor.readOnly) banner.append(tools(rows, index, gem));
    item.append(banner, sockets(row, index, gem));
    return item;
  }

  function starters() {
    const group = starterGroups[editor.plan.class];
    const options = [...tree.catalogue.gems.values()].filter(
      (gem) => gem.kind === "skill" && gem.level === 1 && gem.groups.includes(group),
    );
    $("skill-start-hint").textContent = options.length
      ? `Start with a level 1 ${group} gem or browse all skills and Spirit gems.`
      : "Browse skills and Spirit gems for this patch.";
    $("starter-gems").replaceChildren(
      ...options.map((gem) => {
        const item = element("li", "");
        const button = action(`Add ${gem.name}`, () => {
          if (commit([newSkill(gem, editor.set)], `Added ${gem.name}.`)) $("support-0-0").focus();
        });
        button.append(gemIcon(gem), gemInfo(gem), icon("plus"));
        item.append(button);
        return item;
      }),
    );
  }

  function render() {
    if (main.hidden || !tree.catalogue) return;
    const plan = editor.plan;
    const rows = plan.skills ?? [];
    const count = setCount(tree, plan);
    if (previous?.rows === plan.skills && previous?.count === count && previous?.readOnly === editor.readOnly) return;
    previous = { count, readOnly: editor.readOnly, rows: plan.skills };
    // Hiding the starter or disabling Add can drop focus before the rows
    // are rebuilt, including when undo crosses the empty state.
    const list = $("skill-rows");
    const start = $("skill-start");
    const focused = document.activeElement;
    const fromRow = focused && list.contains(focused);
    const fromStart = focused && start.contains(focused);
    $("skill-count").textContent = `${rows.length} / ${maxSkills}`;
    add.hidden = editor.readOnly || !rows.length;
    add.disabled = rows.length >= maxSkills;
    add.title = add.disabled ? "Remove a skill to free a slot." : "Choose a skill or Spirit gem";
    status.textContent = !rows.length && editor.readOnly ? "This snapshot has no skills." : "";
    start.hidden = editor.readOnly || !!rows.length;
    if (!start.hidden) starters();
    list.replaceChildren(...rows.map(skillRow));
    if (!editor.readOnly && (fromRow || fromStart || (focused === add && (add.disabled || add.hidden)))) {
      const target = fromRow && focused.id && $(focused.id);
      const fallback = rows.length ? `skill-${rows.length - 1}` : "browse-gems";
      (target && list.contains(target) && !target.disabled ? target : $(fallback)).focus({ preventScroll: true });
    }
    $("gem-version").textContent = `Gems ${tree.catalogue.version} · ${tree.catalogue.revision.slice(0, 8)}`;
  }

  async function load() {
    if (loading || tree.catalogue) return;
    const revision = latestGems(hook.el.dataset, tree.version);
    loading = true;
    status.textContent = "Loading gems…";
    $("retry-gems").hidden = true;
    try {
      const catalogue = await loadGems(tree, revision, signal);
      if (signal.aborted) return;
      tree.catalogue = catalogue;
      render();
    } catch {
      if (signal.aborted) return;
      status.textContent = revision
        ? "Couldn’t load the gem catalogue. Your build is unchanged."
        : `Waiting for gem data for tree ${tree.version}. You can still plan passives.`;
      $("retry-gems").hidden = false;
    } finally {
      loading = false;
      if (!signal.aborted && revision !== latestGems(hook.el.dataset, tree.version)) refresh();
    }
  }

  function refresh() {
    if (main.hidden || loading || $("gem-picker").open) return;
    const revision = latestGems(hook.el.dataset, tree.version);
    if (tree.catalogue && revision && revision !== tree.catalogue.revision) {
      // A preview can be empty even while the current build has skills.
      // Never replace a catalogue needed by that build or its undo history.
      const { current, past, future } = editor.history;
      if (!current.gem_revision && !past.some((entry) => entry.gem_revision) && !future.some((entry) => entry.gem_revision)) {
        delete tree.catalogue;
        previous = null;
        $("skill-start").hidden = true;
        $("gem-version").textContent = "";
      }
    }
    if (tree.catalogue) render();
    else load();
  }

  function switchTo(skills) {
    if (skills === !main.hidden) return;
    if ($("tree-map").inert) editor.inspector.drawer(false);
    editor.details.dismiss(false);
    editor.search.close();
    if ($("tree-map").hasAttribute("data-expanded")) $("expand").click();
    main.hidden = !skills;
    $("tree-search").hidden = skills;
    $("passive-map").inert = skills;
    const active = skills ? skillsTab : treeTab;
    const other = skills ? treeTab : skillsTab;
    active.setAttribute("aria-current", "page");
    other.removeAttribute("aria-current");
    active.focus({ preventScroll: true });
    if (skills) {
      retryIcons();
      refresh();
    } else editor.map.draw();
  }

  function browse() {
    if (main.hidden || editor.readOnly || !tree.catalogue || (editor.plan.skills?.length ?? 0) >= maxSkills) return;
    picker.open();
  }

  // Keep the search, selection and keyboard focus intact if artwork arrives
  // after the catalogue. Only replace icons that actually failed to load.
  function retryIcons() {
    retryGemIcons(hook.el, tree.catalogue);
  }
  window.addEventListener(
    "phx:gem-icons",
    ({ detail }) => {
      if (tree.catalogue?.revision === detail.revision) retryIcons();
    },
    { signal },
  );
  window.addEventListener("online", retryIcons, { signal });

  on("add-skill", "click", browse);
  on("browse-gems", "click", browse);
  on("retry-gems", "click", load);
  on("gem-picker", "close", refresh);
  skillsTab.disabled = treeTab.disabled = false;
  skillsTab.addEventListener("click", () => switchTo(true), { signal });
  treeTab.addEventListener("click", () => switchTo(false), { signal });
  signal.addEventListener(
    "abort",
    () => {
      skillsTab.disabled = treeTab.disabled = true;
      treeTab.setAttribute("aria-current", "page");
      skillsTab.removeAttribute("aria-current");
    },
    { once: true },
  );
  return { active: () => !main.hidden, browse, refresh, render, retryIcons, showTree: () => switchTo(false) };
}
