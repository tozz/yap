import { dialogInteractive } from "../hooks/dialog.js";
import { changeLabel, itemName, maxPriorities, setTarget, slotNames, unique, validTarget } from "./gear.js";
import { bindGearSearch } from "./gear_search.js";
import { element } from "./search.js";

const symbols = {
  amulet: "gem",
  belt: "chain-horizontal",
  body: "vest",
  boots: "boot",
  charm: "clover",
  gloves: "hand-fist",
  helmet: "helmet-battle",
  life: "flask-round-potion",
  main: "sword",
  mana: "flask-round-potion",
  off: "shield",
  ring: "ring-diamond",
};

export function mark(name) {
  const icon = document.createElement("span");
  icon.className = `icon fa-light-${name}`;
  icon.setAttribute("aria-hidden", "true");
  return icon;
}

const retryPending = new WeakSet();

export function retryGearIcons(root) {
  for (const image of root.querySelectorAll(".gear-art img")) {
    if (image.hidden) {
      image.hidden = false;
      image.src = image.dataset.missing;
      delete image.dataset.missing;
    } else if (!image.complete) retryPending.add(image);
  }
}

export function gearIcon(slot, item) {
  const art = document.createElement("span");
  art.className = "gear-art";
  art.setAttribute("aria-hidden", "true");
  const symbol = mark(symbols[slot.replace(/\d$/, "")]);
  art.append(symbol);
  if (!item?.icon) return art;
  const image = document.createElement("img");
  image.alt = "";
  image.loading = "lazy";
  image.decoding = "async";
  image.draggable = false;
  image.onload = () => {
    retryPending.delete(image);
    symbol.hidden = true;
    image.hidden = false;
  };
  image.onerror = () => {
    if (retryPending.delete(image)) {
      image.src = item.icon;
      return;
    }
    image.dataset.missing = item.icon;
    image.hidden = true;
    symbol.hidden = false;
  };
  image.src = item.icon;
  art.append(image);
  return art;
}

function identity(slot, item, importance) {
  const row = document.createElement("span");
  row.className = "description";
  const name = element("strong", item.name);
  if (unique(item.id)) name.dataset.unique = "";
  const text = document.createElement("span");
  text.append(name, element("small", item.detail));
  if (importance) text.append(element("small", importance === "essential" ? "Essential unique" : "Unique upgrade"));
  row.append(gearIcon(slot, item), text);
  return row;
}

function control(verb, icon, handle, disabled) {
  const button = document.createElement("button");
  button.className = "btn sm ghost icon-only";
  button.type = "button";
  button.setAttribute("aria-label", verb);
  button.title = verb;
  button.append(mark(icon));
  button.onclick = handle;
  button.disabled = disabled;
  return button;
}

function asInterim({ item, stats }) {
  return stats ? { item, stats } : { item };
}

export function bindGearPicker(editor) {
  const { $, tree, on } = editor;
  const dialog = $("gear-picker");
  const save = $("save-gear");
  const message = $("gear-message");
  const search = bindGearSearch(editor, identity, select);
  let state;

  function open(slot, revision, locked) {
    const original = editor.plan.gear?.[slot];
    const { entry: previous, label } = editor.timeline.gearComparison;
    state = {
      build: editor.history.current,
      draft: original,
      original,
      previous,
      previousLabel: label,
      readOnly: editor.readOnly || locked,
      revision,
      slot,
    };
    $("cancel-gear").textContent = state.readOnly ? "Close" : "Cancel";
    $("gear-announcement").textContent = "";
    dialog.dispatchEvent(new CustomEvent("dialog:open"));
    if (!original && !state.readOnly && !previous?.gear?.[slot]) browse("target");
    else details();
  }

  function browse(part) {
    if (!state || state.readOnly || !dialogInteractive(dialog)) return;
    message.textContent = "";
    $("gear-picker-title").textContent = `${slotNames[state.slot]} · ${part === "target" ? "Choose a target" : "Choose an interim item"}`;
    $("gear-details").hidden = save.hidden = $("clear-gear").hidden = true;
    $("gear-back").hidden = !state.draft && !state.previous?.gear?.[state.slot];
    search.show(state, part);
  }

  function select(part, item) {
    const { draft } = state;
    const existing = part === "target" ? draft : draft?.interim;
    if (existing?.item !== item) {
      const replacement = unique(item) ? { item } : { item, stats: [] };
      if (part === "target") {
        if (unique(item)) replacement.importance = "upgrade";
        if (draft?.interim) replacement.interim = draft.interim;
        state.draft = replacement;
      } else {
        state.draft = { ...draft, interim: replacement };
      }
    }
    details(part);
  }

  function setValue(part, value) {
    state.draft = part === "target" ? value : { ...state.draft, interim: value };
  }

  function setImportance(value) {
    if (state.readOnly) return;
    state.draft = { ...state.draft, importance: value };
    importance();
    validate();
  }

  function importance() {
    const essential = state.draft.importance === "essential";
    $("gear-essential").setAttribute("aria-pressed", String(essential));
    $("gear-upgrade").setAttribute("aria-pressed", String(!essential));
    $("importance-help").textContent = essential ? "Required for this build, even with an interim item." : "A recommended improvement.";
  }

  function rank(part, index, offset) {
    if (!dialogInteractive(dialog) || state.readOnly) return;
    const value = part === "target" ? state.draft : state.draft.interim;
    const stats = [...value.stats];
    const [key] = stats.splice(index, 1);
    if (offset) stats.splice(index + offset, 0, key);
    setValue(part, { ...value, stats });
    const item = tree.equipment.items.get(value.item);
    const rows = priorities(part, stats, item);
    const row = rows[Math.min(index + offset, rows.length - 1)];
    const button = row?.children[offset < 0 ? 1 : offset > 0 ? 2 : 3];
    if (button && !button.disabled) button.focus();
    else if (row) row.children[offset < 0 ? 2 : 1].focus();
    else $(`${part}-stat`).focus();
    $("gear-announcement").textContent = offset ? `${item.stats[key]} is priority ${index + offset + 1}.` : `Removed ${item.stats[key]}.`;
    validate();
  }

  function priorities(part, stats, item) {
    const rows = stats.map((key, index) => {
      const row = document.createElement("li");
      const name = item.stats[key];
      row.append(element("span", name));
      if (!state.readOnly) {
        row.append(
          control(`Move ${name} up`, "chevron-up", () => rank(part, index, -1), index === 0),
          control(`Move ${name} down`, "chevron-down", () => rank(part, index, 1), index === stats.length - 1),
          control(`Remove ${name}`, "xmark", () => rank(part, index, 0), false),
        );
      }
      return row;
    });
    $(`${part}-stats`).replaceChildren(...rows);
    const choices = Object.entries(item.stats)
      .filter(([id]) => !stats.includes(id))
      .sort((a, b) => a[1].localeCompare(b[1]));
    const add = $(`${part}-stat`);
    $(`${part}-add`).hidden = state.readOnly || !choices.length || stats.length >= maxPriorities;
    add.replaceChildren(new Option("Add a priority…", ""), ...choices.map(([id, name]) => new Option(name, id)));
    add.value = "";
    $(`${part}-priorities`).hidden = !rows.length && (state.readOnly || !choices.length);
    return rows;
  }

  function describe(part, value) {
    $(`gear-${part}`).hidden = !value;
    if (!value) return;
    const item = tree.equipment.items.get(value.item);
    $(`${part}-actions`).hidden = state.readOnly;
    $(`${part}-item`).replaceChildren(identity(state.slot, item, state.readOnly ? value.importance : null));
    const effects = $(`${part}-effects`);
    effects.replaceChildren();
    if (item.effects.length) {
      const info = document.createElement("details");
      info.open = state.readOnly && part === "target";
      info.append(element("summary", unique(item.id) ? "Unique effects" : "Base effects"));
      for (const text of item.effects) {
        const line = element("p", text);
        if (item.effect_tips?.[text]) line.dataset.gameTip = item.effect_tips[text];
        info.append(line);
      }
      effects.append(info);
    }
    if (value.stats) priorities(part, value.stats, item);
    else $(`${part}-priorities`).hidden = true;
  }

  function compare() {
    const { previous, slot, draft } = state;
    const before = previous?.gear?.[slot];
    const show = before && changeLabel(before, draft);
    $("previous-gear").hidden = !show;
    if (!show) return;
    $("previous-gear-title").textContent = `Previously · ${state.previousLabel}`;
    const list = $("previous-items");
    list.replaceChildren();
    for (const value of [before, before.interim]) {
      if (!value) continue;
      const item = tree.equipment.items.get(value.item);
      if (value === before.interim) list.append(element("p", "Until then"));
      list.append(identity(slot, item, value.importance));
      if (value.stats?.length) {
        const order = document.createElement("ol");
        order.append(...value.stats.map((key) => element("li", item.stats[key])));
        list.append(order);
      }
    }
  }

  function validate() {
    const { draft, original, slot } = state;
    const valid = draft && validTarget(tree.equipment.items, slot, draft);
    message.textContent = draft && !valid ? "Choose a different interim item or remove it." : "";
    save.disabled = !valid || !changeLabel(original, draft);
    compare();
  }

  function details(part = "target") {
    search.hide();
    const { slot, draft, readOnly, original, previous } = state;
    $("gear-picker-title").textContent = slotNames[slot];
    $("gear-details").hidden = false;
    $("gear-back").hidden = true;
    $("clear-gear").hidden = readOnly || !original;
    $("gear-cleared").hidden = !!draft;
    save.hidden = readOnly;
    save.textContent = draft ? "Save target" : "Choose target";
    describe("target", draft);
    describe("interim", draft?.interim);
    $("gear-importance").hidden = readOnly || !draft?.importance;
    if (draft?.importance && !readOnly) importance();
    $("interim-options").hidden = readOnly || !draft || !!draft.interim;
    const keep = [original, previous?.gear?.[slot]].find((source) => source && source.item !== draft?.item);
    state.keep = keep && asInterim(keep);
    $("keep-interim").hidden = !keep;
    if (keep) $("keep-interim").textContent = `Use ${itemName(tree.equipment.items.get(keep.item))} until then`;
    validate();
    if (!draft) save.disabled = false;
    if (draft) $(`${part}-item`).focus();
    else $(readOnly ? "cancel-gear" : "save-gear").focus();
  }

  function commit(target) {
    if (!state || !dialogInteractive(dialog) || editor.readOnly || state.readOnly || state.saved) return;
    const { slot, revision, build } = state;
    if (build !== editor.history.current || !editor.change(setTarget(build, revision, slot, target))) {
      message.textContent = "The build changed. Close this window and try again.";
      return;
    }
    state.saved = `${slotNames[slot]} target ${target ? "saved" : "cleared"}. Undo to restore the previous plan.`;
    dialog.dispatchEvent(new CustomEvent("dialog:close"));
  }

  for (const part of ["target", "interim"]) {
    on(`change-${part}`, "click", () => browse(part));
    on(`${part}-stat`, "change", (event) => {
      if (state.readOnly || !dialogInteractive(dialog)) return;
      const value = part === "target" ? state.draft : state.draft.interim;
      const item = tree.equipment.items.get(value.item);
      const key = event.target.value;
      if (!Object.hasOwn(item.stats, key) || value.stats.includes(key) || value.stats.length >= maxPriorities) return;
      const stats = [...value.stats, key];
      setValue(part, { ...value, stats });
      const rows = priorities(part, stats, item);
      if ($(`${part}-add`).hidden) rows.at(-1).children[3].focus();
      $("gear-announcement").textContent = `Priority ${stats.length} · ${item.stats[key]}`;
      validate();
    });
  }
  on("add-interim", "click", () => browse("interim"));
  on("keep-interim", "click", () => {
    setValue("interim", state.keep);
    details("interim");
  });
  on("remove-interim", "click", () => {
    const { interim, ...draft } = state.draft;
    state.draft = draft;
    details();
    $("add-interim").focus();
  });
  on("gear-back", "click", () => details());
  on("gear-essential", "click", () => setImportance("essential"));
  on("gear-upgrade", "click", () => setImportance("upgrade"));
  on("clear-gear", "click", () => commit(null));
  on("save-gear", "click", () => {
    if (save.disabled) return;
    if (state.draft) commit(state.draft);
    else browse("target");
  });
  on("gear-picker", "close", () => {
    if (dialog.open) return;
    search.hide();
    if (state?.saved) editor.announce(state.saved);
    if (state) ($(`slot-${state.slot}`) ?? $("gear-heading")).focus();
    state = null;
  });
  return { open };
}
