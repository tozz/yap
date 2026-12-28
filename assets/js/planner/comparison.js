import { gemTip } from "./gem_picker.js";
import { passiveTip } from "./passive_tip.js";
import { element } from "./search.js";
import { compare, points } from "./tree.js";

function allocations(plan) {
  return [plan, ...(plan.milestones ?? [])]
    .flatMap((entry) => [entry.allocated, ...Object.values(entry.sets ?? {})])
    .reduce((count, nodes) => count + Object.keys(nodes).length, 0);
}

function counted(names, row) {
  const counts = new Map();
  for (const name of names) counts.set(name, (counts.get(name) || 0) + 1);
  return Array.from(counts, ([name, count]) => row(name, count === 1 ? name : `${name} × ${count}`));
}

function effectChange({ name, before, after }) {
  const li = document.createElement("li");
  const details = document.createElement("details");
  const summary = element("summary", `${name} · Effects changed`);
  summary.dataset.gameTip = [name, "Before", ...before, "After", ...after].join("\n");
  details.append(
    summary,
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
  const result = compare(tree, plan, next);
  const { candidate, valid, detached, repair, references } = result;
  function labelled(tag, key, text = key) {
    const row = element(tag, text);
    const entries = references.get(key);
    if (entries?.length) {
      const tips = entries.map(({ node, value, gem }) => (gem ? gemTip(gem) : passiveTip(node, value)));
      row.dataset.gameTip = [...new Set(tips)].join("\n\n");
    }
    return row;
  }
  const checkbox = $("repair");
  checkbox.closest(".form-element").hidden = !repair;
  checkbox.checked = false;
  const rescued = detached.length - (repair?.remaining?.length ?? 0);
  if (repair) {
    const hint = $("repair-hint");
    hint.textContent = `Keep ${rescued} more ${rescued === 1 ? "allocation" : "allocations"} by adding `;
    const labels = counted(repair.additions, (name, text) => labelled("span", name, text));
    for (const [index, label] of labels.entries()) hint.append(label, index === labels.length - 1 ? "." : ", ");
  }

  let version =
    tree.version === next.version ? `${tree.revision.slice(0, 8)} → ${next.revision.slice(0, 8)}` : `${tree.version} → ${next.version}`;
  if (plan.gem_revision) {
    const gems = `Gems ${tree.catalogue.version} → ${next.catalogue.version}`;
    version = tree.revision === next.revision ? gems : `${version} · ${gems}`;
  }
  if (plan.gear_revision) {
    const label = (source) => `${source.version} (${source.revision.slice(0, 8)})`;
    const gear = `Gear ${label(tree.equipment)} → ${label(next.equipment)}`;
    version = tree.revision === next.revision && !plan.gem_revision ? gear : `${version} · ${gear}`;
  }
  checkbox.onchange = () => {
    const repairing = repair && checkbox.checked;
    const { changes, effects } = repairing ? repair : result;
    const rows = [...changes.map((text) => labelled("li", text)), ...effects.map(effectChange)];
    editor.candidate = repairing ? repair.plan : candidate;
    const kept = allocations(candidate) + (repairing ? rescued : 0);
    const lost = counted(repairing ? (repair.remaining ?? []) : detached, (name, text) => labelled("li", name, `Disconnected · ${text}`));
    const p = points(next, editor.candidate);
    button.disabled = !repairing && !valid;
    comparison.replaceChildren(
      element(
        "strong",
        `${version} · ${kept} of ${allocations(plan)} allocations retained${plan.milestones?.length ? " across the build and milestones" : ""}`,
      ),
      element("p", `${p.passive} / ${p.available} passive points · ${p.ascendancy} / ${p.ascLimit} ascendancy points`),
      element(
        "p",
        button.disabled ? "Resolve any point, class, gear or gem conflicts before upgrading." : "Your original stays on its current tree.",
      ),
    );
    $("changes").replaceChildren(...rows, ...lost);
  };
  checkbox.onchange();
}
