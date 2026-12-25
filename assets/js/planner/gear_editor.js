import { setCount } from "./allocations.js";
import { changeLabel, gearChanges, gearCount, itemName, latestGear, slotNames, thirdSet, unique } from "./gear.js";
import { bindGearPicker, gearIcon, mark, retryGearIcons } from "./gear_picker.js";
import { element } from "./search.js";

const groups = [
  ["Weapons", ["main1", "off1", "main2", "off2", "main3", "off3"]],
  ["Armour", ["helmet", "body", "gloves", "boots"]],
  ["Jewellery & belt", ["amulet", "belt", "ring1", "ring2"]],
  ["Flasks & charms", ["life", "mana", "charm1", "charm2", "charm3"]],
];

function slotRow(slot, equipment, target, previous, change, open) {
  const button = document.createElement("button");
  button.type = "button";
  button.id = `slot-${slot}`;
  button.setAttribute("aria-haspopup", "dialog");
  button.onclick = () => open(slot);
  const title = element("span", slotNames[slot]);
  title.className = "slot";
  if (slot.startsWith("main") || slot.startsWith("off")) title.dataset.set = slot.at(-1);
  const text = document.createElement("span");
  text.className = "info";
  const item = target && equipment.items.get(target.item);
  text.append(title);
  if (change) {
    button.dataset.change = change;
    const label = element("span", change);
    label.className = "change";
    text.append(label);
  }
  if (item) {
    const name = element("strong", itemName(item));
    if (unique(item.id)) name.dataset.unique = "";
    text.append(name);
    if (target.importance) text.append(element("small", target.importance === "essential" ? "Essential unique" : "Unique upgrade"));
    if (target.stats?.length) {
      const priorities = target.stats.slice(0, 2).map((id) => item.stats[id]);
      if (target.stats.length > 2) priorities.push(`+${target.stats.length - 2} more`);
      text.append(element("small", priorities.join(" · ")));
    }
    if (target.interim) text.append(element("small", `Until then · ${itemName(equipment.items.get(target.interim.item))}`));
  } else if (previous) {
    text.append(element("small", `Was ${itemName(equipment.items.get(previous.item))}`));
  }
  button.append(gearIcon(slot, item), text, mark(target || previous ? "chevron-right" : "plus"));
  const row = document.createElement("li");
  row.append(button);
  return row;
}

export function bindGear(editor) {
  const { $, tree, hook, signal, on } = editor;
  const main = $("gear-view");
  const list = $("gear-slots");
  const filter = $("gear-filter");
  const picker = bindGearPicker(editor);
  let changesOnly = false;
  let previousRender;

  function revision() {
    return tree.equipment?.revision ?? latestGear(hook.el.dataset, tree.version);
  }

  function render() {
    if (main.hidden) return;
    const { plan, readOnly } = editor;
    const { entry: before, label } = editor.timeline.gearComparison;
    const count = setCount(tree, plan);
    const pin = revision();
    const version = tree.equipment?.version;
    const dependencies = [plan.gear, before, label, readOnly, count, pin, version, changesOnly, editor.timeline.preview];
    if (previousRender?.every((entry, index) => entry === dependencies[index])) return;
    previousRender = dependencies;
    const changes = before ? gearChanges(before, plan) : [];
    const showFilter = !!before && changes.length > 0;
    filter.hidden = !showFilter;
    if (!showFilter) changesOnly = false;
    filter.setAttribute("aria-pressed", String(changesOnly));
    $("gear-count").textContent = gearCount(plan);
    const status = $("gear-status");
    const source = version ? `Gear ${version}` : "Gear";
    $("gear-version").textContent = pin ? `${source} · ${pin.slice(0, 8)}` : "";
    if (!pin) {
      status.textContent = `Waiting for Gear data for tree ${tree.version}. You can still plan passives and skills.`;
      list.replaceChildren();
      return;
    }
    if (before) {
      const summary = changes.length ? `${changes.length} ${changes.length === 1 ? "change" : "changes"}` : "No changes";
      status.textContent = `${summary} since ${label}`;
    } else if (readOnly) {
      status.textContent = plan.gear ? "Choose an item to see its details." : "No gear targets in this snapshot.";
    } else {
      status.textContent = plan.gear ? "Choose a slot to edit its target." : "Choose a slot to plan an item and rank the stats you want.";
    }
    const sections = [];
    for (const [heading, keys] of groups) {
      const rows = [];
      for (const key of keys) {
        const previous = before?.gear?.[key];
        const target = plan.gear?.[key];
        const change = before ? changeLabel(previous, target) : "";
        const locked = count < 3 && thirdSet.includes(key);
        if ((changesOnly && !change) || ((readOnly || locked) && !previous && !target)) continue;
        rows.push(slotRow(key, tree.equipment, target, previous, change, (slot) => picker.open(slot, pin, locked)));
      }
      if (!rows.length) continue;
      const group = document.createElement("section");
      const ul = document.createElement("ul");
      ul.append(...rows);
      group.append(element("h3", heading), ul);
      sections.push(group);
    }
    const focus = document.activeElement;
    const focused = focus && list.contains(focus) && focus.id;
    list.replaceChildren(...sections);
    if (focused) ($(focused) ?? $("gear-heading")).focus();
  }

  // Uncommitted catalogue lookups can follow a refresh. An undo or
  // redo may still need the old revision even with no visible targets.
  function refresh() {
    if (main.hidden || $("gear-picker").open) return;
    const latest = latestGear(hook.el.dataset, tree.version);
    if (tree.equipment && latest && latest !== tree.equipment.revision) {
      const { current, past, future } = editor.history;
      if (!current.gear_revision && !past.some((step) => step.gear_revision) && !future.some((step) => step.gear_revision)) {
        delete tree.equipment;
      }
    }
    retryIcons();
    render();
  }

  function browse() {
    const first = list.querySelector("button");
    if (first) first.focus();
  }

  function retryIcons() {
    retryGearIcons(hook.el);
  }

  on("gear-filter", "click", () => {
    changesOnly = !changesOnly;
    render();
    $("gear-scroll").scrollTop = 0;
  });
  on("gear-picker", "close", refresh);
  window.addEventListener("online", retryIcons, { signal });
  window.addEventListener(
    "phx:gear-icons",
    ({ detail }) => {
      if (detail.revision === revision()) retryIcons();
    },
    { signal },
  );
  return { browse, refresh, render, retryIcons };
}
