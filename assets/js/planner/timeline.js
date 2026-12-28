import { dialogInteractive } from "../hooks/dialog.js";
import { budget } from "./allocations.js";
import { gearCount } from "./gear.js";
import { gemTip } from "./gem_picker.js";
import { skillCount } from "./gems.js";
import {
  maxMilestones,
  milestoneLabel,
  milestoneWithSnapshot,
  pointLabel,
  replacementChanges,
  snapshot,
  snapshotKey,
  validName,
  withSnapshot,
} from "./milestones.js";
import { passiveTip } from "./passive_tip.js";
import { element } from "./search.js";

function changePart(part) {
  if (typeof part === "string") return part;
  const label = element("span", part.gem?.name ?? part.label);
  label.dataset.gameTip = part.gem ? gemTip(part.gem) : passiveTip(part.node, part.value);
  return label;
}

function action(label, icon, handle) {
  const button = document.createElement("button");
  button.type = "button";
  button.title = label;
  button.setAttribute("aria-label", label);
  const mark = document.createElement("span");
  mark.className = `icon fa-light-${icon}`;
  mark.setAttribute("aria-hidden", "true");
  button.append(mark);
  button.onclick = handle;
  return button;
}

export function bindTimeline(editor) {
  const { $, on, tree, shared } = editor;
  const { camera } = editor.map;
  const current = () => editor.history.current;
  const entries = () => current().milestones ?? [];
  const picker = $("milestone-picker");
  const browse = $("browse-milestones");
  const list = $("milestone-list");
  const form = $("milestone-form");
  const title = $("milestone-title");
  const add = $("add-milestone");
  let selected = -1;
  let original;
  let editing;
  let replacing;
  let listed;
  let rows = [];

  function beginRename(index, value) {
    const { item, rename } = rows[index];
    editing = { index, rename };
    item.append(form);
    form.hidden = false;
    title.value = value;
  }

  function endRename() {
    if (!editing) return;
    form.hidden = true;
    picker.append(form);
    editing = null;
  }

  function summary(plan) {
    const name = tree.ascendancies.get(plan.ascendancy)?.name ?? current().class;
    const asc = budget(tree, plan).ascendancy;
    const supports = plan.skills?.reduce((count, row) => count + row.supports.length, 0) ?? 0;
    const parts = [name, pointLabel(tree, plan)];
    if (asc) parts.push(`${asc} ascendancy ${asc === 1 ? "point" : "points"}`);
    parts.push(skillCount(plan));
    if (supports) parts.push(`${supports} ${supports === 1 ? "support" : "supports"}`);
    if (plan.gear) parts.push(gearCount(plan));
    return parts.join(" · ");
  }

  function review(index, label, using = false) {
    const entry = entries()[index];
    if (!entry || snapshotKey(current()) === snapshotKey(entry)) return;
    replacing = { build: current(), index, label, using };
    const [before, after] = using ? [current(), entry] : [entry, current()];
    $("replace-milestone-title").textContent = using ? "Use milestone?" : "Replace milestone?";
    $("confirm-replace").textContent = using ? "Use milestone" : "Replace milestone";
    $("replace-title").textContent = using ? "Current build" : label;
    $("replace-source").textContent = using ? label : "Current build";
    $("replace-before").textContent = summary(before);
    $("replace-after").textContent = summary(after);
    $("replace-changes").replaceChildren(...replacementChanges(tree, before, after).map(changePart));
    picker.hidePopover();
    browse.focus({ preventScroll: true });
    $("replace-milestone").dispatchEvent(new CustomEvent("dialog:open"));
  }

  function move(index, target, direction) {
    // Read the latest entries. A note can change without rebuilding the picker.
    const steps = entries();
    if (!steps[target]) return;
    const updated = steps.with(index, steps[target]).with(target, steps[index]);
    const draft = editing && { entry: steps[editing.index], value: title.value };
    const previous = selected;
    if (selected >= 0) selected = updated.indexOf(steps[selected]);
    if (!editor.changeMilestones(updated)) {
      selected = previous;
      return;
    }
    if (draft) beginRename(updated.indexOf(draft.entry), draft.value);
    if (selected !== previous) editor.notes.reveal(selected);
    const moved = rows[target];
    const button = moved.moves[direction];
    (button.disabled ? moved.open : button).focus();
    editor.announce(`Moved ${steps[index].title} to position ${target + 1} of ${steps.length}.`);
  }

  function row(entry, index, steps) {
    const label = milestoneLabel(entry, index);
    const item = document.createElement("li");
    const open = document.createElement("button");
    open.type = "button";
    open.className = "view";
    open.append(element("span", label));
    const points = pointLabel(tree, entry);
    const summary = [points !== entry.title && points, entry.skills && skillCount(entry), entry.gear && gearCount(entry)].filter(Boolean);
    if (summary.length) open.append(element("small", summary.join(" · ")));
    open.onclick = () => show(index);
    item.append(open);
    if (shared) return { item, label, open };

    const moves = {};
    if (steps.length > 1) {
      for (const [direction, target] of [
        ["up", index - 1],
        ["down", index + 1],
      ]) {
        const button = action(`Move ${label} ${direction}`, `chevron-${direction}`, () => move(index, target, direction));
        button.disabled = !steps[target];
        button.className = "move";
        moves[direction] = button;
        item.append(button);
      }
    }
    const replace = element("button", "Replace");
    replace.type = "button";
    replace.setAttribute("aria-label", `Replace ${label} with current build`);
    replace.setAttribute("aria-haspopup", "dialog");
    replace.onclick = () => review(index, label);
    const rename = action(`Rename ${label}`, "pencil", () => {
      beginRename(index, entry.title);
      title.select();
    });
    const remove = action(`Delete ${label}`, "trash-can", () => {
      const updated = entries().toSpliced(index, 1);
      if (index === selected) returnToBuild(updated);
      else {
        if (index < selected) selected--;
        editor.changeMilestones(updated);
      }
      if (rows.length) rows[Math.min(index, rows.length - 1)].open.focus();
      else {
        picker.hidePopover();
        add.focus();
      }
      editor.announce(`Deleted ${label}. ${selected >= 0 ? "Go back to the build to undo." : "Undo to restore it."}`);
    });
    remove.className = "remove";
    item.append(replace, rename, remove);
    return { item, key: snapshotKey(entry), label, moves, open, rename, replace };
  }

  function render() {
    const steps = entries();
    const preview = steps[selected];
    const p = budget(tree, editor.plan);
    if (editor.saveState === "saved" && !shared) {
      document.getElementById("save-status").textContent = preview ? "Preview" : editor.account ? "Saved" : "Saved locally";
    }
    $("map-points").textContent = `${editor.set ? `Set ${editor.set} · ` : ""}${p.passive} / ${p.available} pts`;
    $("milestone-nav").hidden = !steps.length;
    $("preview-actions").hidden = !preview;
    if (!shared) {
      $("map-edit-hint").hidden = !!preview;
      add.hidden = !!preview;
      add.disabled = steps.length >= maxMilestones;
      add.title = add.disabled
        ? `Delete a milestone to add another (limit ${maxMilestones}).`
        : "Save the current tree, skills and gear as a milestone";
    }
    $("previous-milestone").hidden = $("next-milestone").hidden = !preview || steps.length < 2;
    $("previous-milestone").disabled = selected <= 0;
    $("next-milestone").disabled = selected >= steps.length - 1;

    // A note save can finish mid-rename. Keep the picker and its focus
    // intact when only the instructions changed.
    if (listed !== current().milestones) {
      const changed =
        steps.length !== rows.length ||
        steps.some(
          (step, index) => step !== listed[index] && (step.title !== listed[index].title || snapshotKey(step) !== rows[index].key),
        );
      listed = current().milestones;
      if (changed) {
        endRename();
        rows = steps.map(row);
        list.replaceChildren(...rows.map(({ item }) => item));
      }
    }
    const label = preview ? rows[selected].label : `Milestones (${steps.length})`;
    $("milestone-label").textContent = label;
    browse.title = preview ? `Preview · ${label}` : label;
    const key = snapshotKey(current());
    for (const [index, row] of rows.entries()) {
      row.open.setAttribute("aria-current", String(index === selected));
      if (!shared) {
        row.replace.disabled = key === row.key;
        row.replace.title = row.replace.disabled ? "Already matches the current build" : "Replace with current build";
      }
    }
  }

  function show(index) {
    const entry = entries()[index];
    if (!entry) return;
    picker.hidePopover();
    editor.details.dismiss(false);
    if (selected < 0) original = { set: editor.set, view: camera.view() };
    selected = index;
    editor.render();
    browse.focus({ preventScroll: true });
    const points = pointLabel(tree, entry);
    const info = [
      rows[index].label,
      points !== entry.title && points,
      entry.skills && skillCount(entry),
      entry.gear && gearCount(entry),
    ].filter(Boolean);
    editor.announce(`Previewing ${info.join(" · ")}. Your build is unchanged.`);
  }

  function exit() {
    editor.details.dismiss(false);
    selected = -1;
  }

  function returnToBuild(remaining) {
    exit();
    editor.set = original.set;
    if (remaining) editor.changeMilestones(remaining);
    else editor.render();
    // Changing ascendancy reframes the map during render.
    camera.restore(original.view);
  }

  function back() {
    if (selected < 0) return;
    returnToBuild();
    browse.focus({ preventScroll: true });
    editor.announce("Back to the current build.");
  }

  on("previous-milestone", "click", () => show(selected - 1));
  on("next-milestone", "click", () => show(selected + 1));
  on("return-current", "click", back);

  if (!shared) {
    on("add-milestone", "click", () => {
      if (editor.readOnly || entries().length >= maxMilestones) return;
      const entry = { ...snapshot(current()), title: pointLabel(tree, current()) };
      if (!editor.changeMilestones([...entries(), entry])) return;
      editor.notes.reveal(rows.length - 1);
      picker.showPopover({ source: browse });
      rows.at(-1).open.focus();
      editor.announce(`Added ${entry.title}. Keep building or rename the milestone.`);
    });
    function useMilestone() {
      const entry = entries()[selected];
      if (!entry) return;
      const restored = withSnapshot(current(), entry);
      // Remember even the last stage, since it can move earlier in the guide.
      restored.gear_baseline = selected + 1;
      const baseline = current().gear_baseline ?? entries().length;
      exit();
      if (snapshotKey(current()) === snapshotKey(entry) && restored.gear_baseline === baseline) {
        editor.render();
        editor.announce("Back to the build. It already matches this milestone.");
      } else if (editor.change(restored)) {
        const message = `Using ${entry.title}. Undo to return to your previous build.`;
        if (replacing?.using) replacing.message = message;
        else editor.announce(message);
      }
      browse.focus({ preventScroll: true });
    }
    on("use-milestone", "click", () => {
      const step = entries()[selected];
      if (!step) return;
      const populated = (plan, n) => plan.gear?.[`main${n}`] || plan.gear?.[`off${n}`];
      if ([1, 2, 3].some((n) => populated(current(), n) && !populated(step, n))) {
        review(selected, rows[selected].label, true);
      } else useMilestone();
    });
    on("replace-milestone", "close", () => {
      if ($("replace-milestone").open) return;
      // The planner's live region is inert while the modal animates out.
      if (replacing?.message) editor.announce(replacing.message);
      replacing = null;
    });
    on("confirm-replace", "click", () => {
      const dialog = $("replace-milestone");
      if (!dialogInteractive(dialog)) return;
      if (replacing?.using) {
        if (replacing.build === current() && selected === replacing.index) useMilestone();
      } else if (replacing?.build === current()) {
        const { index } = replacing;
        const updated = entries().with(index, milestoneWithSnapshot(entries()[index], current()));
        if (selected >= 0) returnToBuild(updated);
        else editor.changeMilestones(updated);
        if (entries() === updated) {
          replacing.message = `Replaced ${replacing.label} with the current build. Undo to restore the previous milestone.`;
        }
      }
      dialog.dispatchEvent(new CustomEvent("dialog:close"));
    });
    const cancel = () => {
      const button = editing?.rename;
      endRename();
      button?.focus();
    };
    on("cancel-title", "click", cancel);
    on("milestone-picker", "beforetoggle", (event) => {
      if (event.newState === "closed") endRename();
    });
    on("milestone-form", "keydown", (event) => {
      if (event.key !== "Escape" || event.isComposing) return;
      event.preventDefault();
      cancel();
    });
    on("milestone-form", "submit", (event) => {
      event.preventDefault();
      if (!editing) return;
      const { index } = editing;
      const value = title.value.trim();
      if (!validName(value)) return title.select();
      const entry = entries()[index];
      if (value === entry.title) return cancel();
      editor.changeMilestones(entries().with(index, { ...entry, title: value }));
      rows[index].rename.focus();
      editor.announce(`Renamed milestone to ${value}.`);
    });
  }

  return {
    back,
    get gearComparison() {
      const steps = entries();
      const index = (selected < 0 ? (current().gear_baseline ?? steps.length) : selected) - 1;
      const entry = steps[index];
      if (!entry) return {};
      const repeated = new Set(steps.map((step) => step.title)).size < steps.length;
      return { entry, label: repeated ? milestoneLabel(entry, index) : entry.title };
    },
    get preview() {
      return current().milestones?.[selected];
    },
    render,
  };
}
