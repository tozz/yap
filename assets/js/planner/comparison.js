import { element } from "./search.js";
import { compare, points } from "./tree.js";

function counted(names) {
  const counts = new Map();
  for (const name of names) counts.set(name, (counts.get(name) || 0) + 1);
  return Array.from(counts, ([name, count]) => (count === 1 ? name : `${name} × ${count}`));
}

function effectChange({ name, before, after }) {
  const li = document.createElement("li");
  const details = document.createElement("details");
  details.append(
    element("summary", `${name} · Effects changed`),
    element("p", `Before · ${before.join(" · ") || "No listed effects"}`),
    element("p", `After · ${after.join(" · ") || "No listed effects"}`),
  );
  li.append(details);
  return li;
}

export function showComparison(editor, next) {
  const { $, tree, plan } = editor;
  const comparison = $("comparison");
  const button = $("apply-upgrade");
  const { changes, effects, candidate, valid, detached, repair } = compare(tree, plan, next);
  const checkbox = $("repair");
  checkbox.closest(".form-element").hidden = !repair;
  checkbox.checked = false;
  if (repair) {
    $("repair-hint").textContent =
      `Keep ${detached.length} more ${detached.length === 1 ? "allocation" : "allocations"} by adding ${counted(repair.additions).join(", ")}.`;
  }
  const detachedNames = counted(detached);
  const rows = [...changes.map((text) => element("li", text)), ...effects.map(effectChange)];
  const version =
    tree.version === next.version ? `${tree.revision.slice(0, 8)} → ${next.revision.slice(0, 8)}` : `${tree.version} → ${next.version}`;
  checkbox.onchange = () => {
    const repairing = repair && checkbox.checked;
    editor.candidate = repairing ? repair.plan : candidate;
    const kept = Object.keys(candidate.allocated).length + (repairing ? detached.length : 0);
    const p = points(next, editor.candidate);
    button.disabled = !repairing && !valid;
    comparison.replaceChildren(
      element("strong", `${version} · ${kept} of ${Object.keys(plan.allocated).length} allocations retained`),
      element("p", `${p.passive} / ${p.available} passive points · ${p.ascendancy} / ${p.ascLimit} ascendancy points`),
      element("p", button.disabled ? "Resolve the point or class conflict before upgrading." : "Your original stays on its current tree."),
    );
    $("changes").replaceChildren(
      ...rows,
      ...detachedNames.map((name) => element("li", `${repairing ? "Reconnected" : "Disconnected"} · ${name}`)),
    );
  };
  checkbox.onchange();
}
