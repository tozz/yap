import { pointPool } from "./ascendancies.js";
import { element } from "./search.js";
import { totals } from "./stats.js";
import { points, withinBudget } from "./tree.js";

function bonuses(list, entries, empty) {
  list.replaceChildren(
    ...entries.map((row) => {
      const item = element("li", row.name);
      if (row.amount) item.append(element("strong", row.amount));
      return item;
    }),
  );
  if (!entries.length) {
    const item = document.createElement("li");
    item.append(element("p", empty));
    list.append(item);
  }
}

export function bindInspector(editor) {
  const { tree, $, on, signal } = editor;
  const asc = $("ascendancy");
  const toggle = document.getElementById("open-build");
  const workspace = editor.hook.el;
  const breakpoint = matchMedia("(width < 75rem)");
  const rename = $("rename-form");

  function drawer(open) {
    toggle.setAttribute("aria-expanded", String(open));
    $("tree-map").inert = open;
    if (open) $("close-build").focus();
    else if (breakpoint.matches) toggle.focus();
  }
  toggle.addEventListener("click", () => drawer(!$("tree-map").inert), { signal });
  breakpoint.addEventListener("change", () => drawer(false), { signal });
  on("dismiss-build", "click", () => drawer(false));
  on("close-build", "click", () => drawer(false));
  on("rename-build", "click", () => {
    $("build-title").parentElement.hidden = true;
    rename.hidden = false;
    $("build-name").value = editor.plan.name;
    $("build-name").select();
  });
  function endRename() {
    rename.hidden = true;
    $("build-title").parentElement.hidden = false;
    $("rename-build").focus();
  }
  on("cancel-rename", "click", endRename);
  on("rename-form", "submit", (event) => {
    event.preventDefault();
    const name = $("build-name").value.trim();
    if (!name) return $("build-name").focus();
    if (name !== editor.plan.name) editor.change({ ...editor.plan, name });
    endRename();
  });
  const options = [new Option("Ascendancy", ""), ...tree.character.ascendancies.map((a) => new Option(a.name, a.id))];
  asc.replaceChildren(...options);
  on("ascendancy", "change", () => {
    const ascendancy = asc.value || null;
    editor.change({ ...editor.plan, ascendancy });
    drawer(false);
  });

  function travel(key) {
    drawer(false);
    editor.details.goTo(key);
  }
  on("to-passives", "click", () => travel(tree.character.start));
  on("to-ascendancy", "click", () => travel(tree.starts.get(editor.plan.ascendancy)));
  function editBudget() {
    $("level").value = editor.plan.level;
    $("level").max = tree.limits.level;
    $("quests").value = editor.plan.quests;
    $("quests").max = tree.limits.quests;
    $("budget-error").textContent = "";
    $("budget").dispatchEvent(new CustomEvent("dialog:open"));
  }
  on("edit-budget", "click", editBudget);
  on("map-level", "click", editBudget);
  on("budget-form", "submit", (event) => {
    event.preventDefault();
    const plan = { ...editor.plan, level: $("level").valueAsNumber, quests: $("quests").valueAsNumber };
    if (!withinBudget(tree, plan)) {
      $("budget-error").textContent = "Refund points before lowering the budget below your allocation.";
      return;
    }
    $("budget").dispatchEvent(new CustomEvent("dialog:close"));
    if (plan.level !== editor.plan.level || plan.quests !== editor.plan.quests) editor.change(plan);
  });
  on("category", "change", render);
  on("view-stats", "click", () => $("stats").dispatchEvent(new CustomEvent("dialog:open")));

  function render() {
    const plan = editor.plan;
    const p = points(tree, plan);
    const { attributes, entries } = totals(tree, plan);
    $("build-title").textContent = plan.name;
    document.title = `${plan.name} · YAP`;
    $("class-name").textContent = plan.class;
    $("used").textContent = p.passive;
    $("available").textContent = p.available;
    $("passive-meter").max = p.available || 1;
    $("passive-meter").value = p.passive;
    $("asc-used").textContent = p.ascendancy;
    $("asc-available").textContent = p.ascLimit;
    const pieces = Array.from({ length: p.ascLimit }, (_, index) => {
      const part = document.createElement("span");
      part.toggleAttribute("data-used", index < p.ascendancy);
      return part;
    });
    $("asc-meter").replaceChildren(...pieces);
    $("to-ascendancy").disabled = !plan.ascendancy;
    asc.value = plan.ascendancy || "";
    const invested = p.ascendancy > 0 || Object.keys(plan.allocated).some((key) => !!tree.nodes.get(key).ascendancyId);
    const pool = pointPool(tree, plan.ascendancy);
    for (const option of options) option.disabled = invested && pointPool(tree, option.value) !== pool;
    const forms = options.filter((option) => !option.disabled);
    asc.disabled = invested && forms.length < 2;
    $("asc-help").hidden = !invested;
    if (invested) {
      $("asc-help").textContent = asc.disabled
        ? "Refund ascendancy points to switch."
        : `${forms.map((option) => option.textContent).join(" and ")} share these points.`;
    }
    $("map-level").querySelector("span:last-child").textContent = `Level ${plan.level}  ·  ${p.passive} / ${p.available} pts`;
    $("budget-label").textContent = `Level ${plan.level} · ${plan.quests} campaign ${plan.quests === 1 ? "point" : "points"}`;
    for (const [key, value] of Object.entries(attributes)) $(`stat-${key}`).textContent = value;
    const category = $("category").value;
    const filtered = category === "All" ? entries : entries.filter((e) => e.category === category);
    const empty = entries.length ? "No bonuses in this category." : "Allocate a passive to see its bonuses.";
    bonuses($("bonuses"), filtered.slice(0, 5), empty);
    bonuses($("all-bonuses"), entries, empty);
    $("view-stats").hidden = !entries.length;
    $("snapshot-label").textContent = `Tree ${tree.version} · ${tree.revision.slice(0, 8)}`;
    $("compare-tree").hidden = tree.revision === workspace.dataset.latest;
  }
  return { drawer, endRename, render };
}
