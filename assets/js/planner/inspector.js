import { budget, setCount } from "./allocations.js";
import { pointPool } from "./ascendancies.js";
import { latestGear } from "./gear.js";
import { latestGems } from "./gems.js";
import { element } from "./search.js";
import { totals } from "./stats.js";

function bonuses(list, entries, empty) {
  list.replaceChildren(
    ...entries.map((row) => {
      const item = element("li", row.name);
      if (row.tip) item.dataset.gameTip = row.tip;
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
  breakpoint.addEventListener(
    "change",
    () => {
      if ($("tree-map").inert) drawer(false);
    },
    { signal },
  );
  on("dismiss-build", "click", () => drawer(false));
  on("close-build", "click", () => drawer(false));
  on("rename-build", "click", () => {
    if (editor.readOnly) return;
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
    if (editor.readOnly) return;
    const name = $("build-name").value.trim();
    if (!name) return $("build-name").focus();
    if (name !== editor.plan.name && !editor.change({ ...editor.plan, name })) return $("build-name").select();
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
    editor.sections.show("tree");
    editor.details.goTo(key);
  }
  on("to-passives", "click", () => travel(tree.character.start));
  on("to-ascendancy", "click", () => travel(tree.starts.get(editor.plan.ascendancy)));
  const sets = ["shared", "1", "2", "3"];
  for (const id of sets) {
    on(`set-${id}`, "click", () => {
      if (Number(id) > setCount(tree, editor.plan)) return;
      editor.set = id === "shared" ? null : id;
      editor.details.dismiss(false);
      editor.render();
      drawer(false);
      editor.announce(editor.set ? `Weapon set ${editor.set} selected.` : "Showing shared passives.");
    });
  }
  on("category", "change", render);
  on("view-stats", "click", () => $("stats").dispatchEvent(new CustomEvent("dialog:open")));

  function render() {
    const plan = editor.plan;
    const p = budget(tree, plan);
    const { set } = editor;
    const { attributes, entries } = totals(tree, plan, set);
    $("set-3").hidden = setCount(tree, plan) < 3;
    for (const id of sets) $(`set-${id}`).setAttribute("aria-pressed", String(id === (set || "shared")));
    $("set-budget").textContent = set ? `${p.spent[set] || 0} / ${p.capacity} pts` : `${p.reserved} / ${p.capacity} pts`;
    $("set-help").textContent = set
      ? `Showing shared passives and set ${set}.${editor.readOnly ? "" : " New passives apply to this set only."}`
      : p.reserved
        ? `${p.shared} shared · ${p.reserved} reserved by your largest set.`
        : "Shared passives apply to every set.";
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
    asc.disabled = editor.readOnly || (invested && forms.length < 2);
    $("asc-help").hidden = !invested || editor.readOnly;
    if (invested) {
      $("asc-help").textContent = asc.disabled
        ? "Refund ascendancy points to switch."
        : `${forms.map((option) => option.textContent).join(" and ")} share these points.`;
    }
    $("rename-build").hidden = editor.readOnly;
    if (editor.readOnly && !rename.hidden) {
      rename.hidden = true;
      $("build-title").parentElement.hidden = false;
    }
    for (const [key, value] of Object.entries(attributes)) $(`stat-${key}`).textContent = value;
    const category = $("category").value;
    const filtered = category === "All" ? entries : entries.filter((e) => e.category === category);
    const empty = entries.length
      ? "No bonuses in this category."
      : editor.readOnly
        ? "No passive bonuses on this tree."
        : "Allocate a passive to see its bonuses.";
    bonuses($("bonuses"), filtered.slice(0, 5), empty);
    bonuses($("all-bonuses"), entries, empty);
    $("view-stats").hidden = !entries.length;
    $("snapshot-label").textContent =
      `${editor.shared ? `Revision ${plan.sequence} · ` : ""}Tree ${tree.version} · ${tree.revision.slice(0, 8)}`;
    const latest = latestGems(workspace.dataset, tree.version);
    const changed = plan.gem_revision && latest && latest !== plan.gem_revision;
    const gear = latestGear(workspace.dataset, tree.version);
    const gearChanged = plan.gear_revision && gear && gear !== plan.gear_revision;
    $("compare-tree").hidden = editor.readOnly || (tree.revision === workspace.dataset.latest && !changed && !gearChanged);
  }
  return { drawer, endRename, render };
}
