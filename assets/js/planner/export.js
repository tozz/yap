import { dialogInteractive } from "../hooks/dialog.js";
import { gameFile } from "./game_file.js";
import { latestGear } from "./gear.js";
import { latestGems } from "./gems.js";
import { milestoneLabel } from "./milestones.js";
import { element } from "./search.js";

export function bindExport(editor) {
  const { $, on, signal, tree } = editor;
  const dialog = $("export-dialog");
  const snapshots = $("export-snapshot");
  const notes = $("export-notes");
  const download = $("export-download");
  const buttons = ["export-build", "export-build-mobile"].map((id) => document.getElementById(id));
  let source;
  let url;

  function available() {
    return editor.shared || (editor.saveState === "saved" && !editor.unsaved);
  }

  function discard() {
    if (url) URL.revokeObjectURL(url);
    url = null;
    download.removeAttribute("href");
    download.hidden = true;
  }

  function render() {
    for (const button of buttons) {
      button.disabled = !available();
      button.title = button.disabled ? "Finish saving before exporting." : "";
    }
    if (source && (source !== editor.history.current || !available())) {
      source = null;
      discard();
      $("export-error").textContent = "The build changed. Reopen Export build to review the saved revision.";
    }
    if (source) updateVersions();
  }

  // Catalogue notifications may arrive during review. Update the warning
  // independently of the selected snapshot, open tips and download URL.
  function updateVersions() {
    const snapshot = snapshots.value === "-1" ? source : source.milestones?.[snapshots.value];
    const version = editor.shared ? source.sequence : editor.queue.sequence;
    const gems = snapshot?.skills ? ` · Gems ${tree.catalogue.version} (${source.gem_revision.slice(0, 8)})` : "";
    const gear = snapshot?.gear ? ` · Gear ${tree.equipment.version} (${source.gear_revision.slice(0, 8)})` : "";
    $("export-version").textContent = `Revision ${version} · Tree ${tree.version} (${tree.revision.slice(0, 8)})${gems}${gear}`;
    const { dataset } = editor.hook.el;
    const gemsPin = snapshot?.skills && latestGems(dataset, tree.version);
    const gearPin = snapshot?.gear && latestGear(dataset, tree.version);
    const warning = $("export-warning");
    const messages = [];
    if (tree.revision !== dataset.latest) {
      const affected = ["passives"];
      if (snapshot?.skills) affected.push("gems");
      if (snapshot?.gear) affected.push("gear");
      messages.push(
        `This snapshot uses an older tree. Changed or removed ${new Intl.ListFormat("en").format(affected)} may be missing in the current game.`,
      );
    } else {
      if (gemsPin && gemsPin !== source.gem_revision)
        messages.push("A newer gem catalogue is available. Changed or removed gems may be missing in the current game.");
      if (gearPin && gearPin !== source.gear_revision)
        messages.push("A newer Gear catalogue is available. Some item hints may be out of date.");
    }
    warning.textContent = messages.join(" ");
    warning.hidden = !warning.textContent;
  }

  function review() {
    discard();
    if (!source || source !== editor.history.current || !available()) return;
    const error = $("export-error");
    const tips = $("export-tips");
    const gear = $("export-gear");
    const variants = $("export-variants");
    gear.hidden = true;
    variants.hidden = true;
    tips.hidden = true;
    error.textContent = "";
    $("export-summary").textContent = "";
    try {
      updateVersions();
      const index = snapshots.value === "" ? NaN : Number(snapshots.value);
      const report = gameFile(tree, source, index, { includeNotes: notes.checked });
      $("export-summary").textContent = report.summary ?? "";
      const items = Array.from(report.tips, ([text, count]) => element("li", count === 1 ? text : `${text} × ${count}`));
      $("export-list").replaceChildren(...items);
      tips.hidden = items.length === 0;
      const hints = Array.from(report.gear, ([slot, entry]) => {
        const row = document.createElement("li");
        row.append(element("strong", slot), element("span", entry.additional_text));
        return row;
      });
      $("export-gear-list").replaceChildren(...hints);
      gear.hidden = !hints.length;
      if (report.textOnly.size) {
        const names = new Intl.ListFormat("en").format(report.textOnly);
        variants.textContent = `The game file uses text hints for ${names}. Share a YAP link to show the exact variants.`;
        variants.hidden = false;
      }
      if (!report.file) {
        const actions = [...report.errors];
        if (source.milestones?.length) actions.push("Choose another snapshot to export.");
        if (editor.shared) actions.push("Save a copy to edit this build.");
        error.textContent = actions.join(" ");
        return;
      }
      const blob = new Blob([JSON.stringify(report.file, null, 2)], { type: "application/json" });
      url = URL.createObjectURL(blob);
      download.download = report.filename;
      download.href = url;
      download.hidden = false;
    } catch {
      error.textContent = "Could not prepare this file. Reopen the build and try again.";
    }
  }

  function selectSnapshot() {
    if (!source) return;
    notes.checked = false;
    $("export-gear").open = false;
    $("export-tips").open = false;
    const index = Number(snapshots.value);
    const entry = source.milestones?.[index];
    const parts = [];
    if (source.notes?.trim()) parts.push("Build overview");
    if (entry?.notes?.trim()) parts.push(`${parts.length ? "instructions" : "Instructions"} for “${entry.title}” (milestone ${index + 1})`);
    $("export-notes-option").hidden = !parts.length;
    $("export-notes-description").textContent = parts.join(" and ");
    review();
  }

  function open() {
    if (!available()) return;
    const menu = document.getElementById("planner-more");
    if (menu.matches(":popover-open")) menu.hidePopover();
    source = editor.history.current;
    $("export-name").textContent = source.name;
    const entries = source.milestones ?? [];
    const options = entries.map((entry, index) => new Option(milestoneLabel(entry, index), String(index)));
    snapshots.replaceChildren(new Option("Current build", "-1"), ...options);
    snapshots.value = String(entries.indexOf(editor.timeline.preview));
    $("export-snapshots").hidden = !entries.length;
    selectSnapshot();
    dialog.dispatchEvent(new CustomEvent("dialog:open"));
  }

  for (const button of buttons) button.addEventListener("click", open, { signal });
  on("export-snapshot", "change", selectSnapshot);
  on("export-notes", "change", review);
  for (const event of ["click", "auxclick"]) {
    on("export-download", event, (e) => {
      if (!dialogInteractive(dialog)) e.preventDefault();
    });
  }
  on("export-dialog", "close", () => {
    if (dialog.open) return;
    source = null;
    discard();
  });
  signal.addEventListener(
    "abort",
    () => {
      discard();
      for (const button of buttons) button.disabled = true;
    },
    { once: true },
  );
  return { render };
}
