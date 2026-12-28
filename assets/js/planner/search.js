import { hasWisdom } from "./allocations.js";
import { referenceParts } from "./effects.js";
import { passiveTip } from "./passive_tip.js";
import { findNodes } from "./tree.js";

export function element(tag, text) {
  const el = document.createElement(tag);
  el.textContent = text;
  return el;
}

export function bindSearch(root, map, select, signal) {
  const input = root.querySelector("input");
  const popup = root.querySelector(".matches");
  const list = root.querySelector("ul");
  let results = [];
  let index = -1;
  let term;

  function close() {
    activate(-1);
    popup.hidden = true;
    input.setAttribute("aria-expanded", "false");
  }

  function activate(i) {
    list.children[index]?.setAttribute("aria-selected", "false");
    index = i;
    const option = list.children[i];
    if (option) {
      option.setAttribute("aria-selected", "true");
      input.setAttribute("aria-activedescendant", option.id);
      option.scrollIntoView({ block: "nearest" });
    } else input.removeAttribute("aria-activedescendant");
  }

  function match() {
    results = findNodes(map.tree, input.value, map.plan?.ascendancy, term, map.nodes);
    // An empty match set dims every node. No query restores the full map.
    map.marks = input.value.trim() ? new Set(results.map((node) => node.searchKey ?? node.key)) : null;
    map.draw();
  }

  function update() {
    match();
    if (!map.marks) {
      list.replaceChildren();
      index = -1;
      close();
      return;
    }
    const query = input.value.trim().toLowerCase().replaceAll("’", "'");
    const wisdom = hasWisdom(map.tree, map.plan);
    const items = results.map((node, i) => {
      const item = element("li", node.name);
      item.id = `result-${node.searchKey ?? node.key}`;
      item.dataset.index = i;
      item.dataset.gameTip = passiveTip(node, map.nodes?.[node.key]);
      item.setAttribute("role", "option");
      item.setAttribute("aria-selected", "false");
      const asc = map.tree.ascendancies?.get(node.ascendancyId);
      if (asc && !node.isAscendancyStart && asc.id !== map.plan.ascendancy) item.append(` · ${asc.name}`);
      const travel = node.travel?.get(map.nodes?.[node.key]);
      if (travel) {
        const text = travel.shortText?.toLowerCase().includes(query) ? travel.shortText : travel.text;
        item.append(element("small", `Allocated · ${text}`));
        return item;
      }
      if (wisdom && node.isGenericAttribute) {
        item.append(element("small", "Attribute or Traveller’s Wisdom effect"));
        return item;
      }
      const effects = node.options
        ? [...node.effects, ...Array.from(node.options.values()).flatMap((option) => option.effects)]
        : node.effects;
      const line = term
        ? effects?.find((effect) => referenceParts(effect).some((part) => part.id === term))?.text
        : (node.stats.find((s) => s.toLowerCase().includes(query)) ??
          effects?.find((effect) => effect.text.toLowerCase().includes(query))?.text ??
          skillMatch(effects, query));
      if (line || node.stats.length) item.append(element("small", line || node.stats[0]));
      return item;
    });
    list.replaceChildren(...items);
    root.querySelector("#result-count").textContent =
      results.length === 1 ? "1 matching passive" : results.length ? `${results.length} matching passives` : "No matches";
    popup.hidden = false;
    input.setAttribute("aria-expanded", "true");
    list.scrollTop = 0;
    activate(-1);
  }

  function inspect(i) {
    if (!results[i]) return;
    close();
    select(results[i], input);
  }

  function reference(id, label) {
    term = id;
    input.value = label;
    update();
    input.focus({ preventScroll: true });
  }

  function clear() {
    reference(null, "");
  }

  // Keep the combobox focused through pointer-up. Otherwise the focusable
  // page shell can take focus and close the list before click is delivered.
  list.addEventListener("mousedown", (event) => event.preventDefault(), { signal });
  list.addEventListener(
    "click",
    (event) => {
      const item = event.target.closest("[data-index]");
      if (item) inspect(Number(item.dataset.index));
    },
    { signal },
  );
  input.addEventListener(
    "input",
    () => {
      term = null;
      update();
    },
    { signal },
  );
  input.addEventListener(
    "click",
    () => {
      if (popup.hidden) update();
    },
    { signal },
  );
  input.addEventListener(
    "keydown",
    (event) => {
      if (event.isComposing) return;
      if (event.key === "Enter") {
        event.preventDefault();
        if (index >= 0) inspect(index);
        else {
          close();
          map.canvas.focus({ preventScroll: true });
        }
      } else if (["ArrowUp", "ArrowDown"].includes(event.key)) {
        event.preventDefault();
        if (popup.hidden) update();
        if (!results.length) return;
        const next = event.key === "ArrowDown" ? index + 1 : index <= 0 ? results.length - 1 : index - 1;
        activate(next % results.length);
      }
    },
    { signal },
  );
  root.querySelector("#clear-search").addEventListener("click", clear, { signal });
  document.addEventListener(
    "pointerdown",
    (e) => {
      if (!root.contains(e.target)) close();
    },
    { signal },
  );
  root.addEventListener(
    "focusout",
    (e) => {
      if (e.relatedTarget && !root.contains(e.relatedTarget)) close();
    },
    { signal },
  );
  function refresh() {
    if (!input.value.trim()) return;
    if (popup.hidden) match();
    else update();
  }
  return { clear, close, input, open: () => !popup.hidden, reference, refresh };
}

function skillMatch(effects, query) {
  const skill = effects?.find((effect) => effect.skillText?.includes(query));
  if (!skill) return;
  const tab = skill.tabs.find((entry) => entry.name.toLowerCase().includes(query) || entry.description.text.toLowerCase().includes(query));
  return tab?.name ?? skill.text;
}
