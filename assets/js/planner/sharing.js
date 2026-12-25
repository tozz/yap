import { dialogInteractive } from "../hooks/dialog.js";
import { gearCount } from "./gear.js";
import { skillCount } from "./gems.js";
import { pointLabel } from "./milestones.js";
import { persistedPlan, readLocal, saveCopy } from "./saves.js";

function request(editor, plan, sequence, includeNotes) {
  const consent = includeNotes ? { include_notes: true } : {};
  if (editor.account) return { sequence, source: "account", ...consent };
  const saved = readLocal(window.localStorage, plan.id);
  if (!saved || saved.sequence !== sequence) return null;
  const clean = persistedPlan(plan, sequence);
  if (JSON.stringify(clean) !== JSON.stringify(persistedPlan(saved, sequence))) return null;
  return { plan: includeNotes ? clean : persistedPlan(plan, sequence, { includeNotes }), source: "device", ...consent };
}

export function bindSharing(editor) {
  const { $, on, hook, signal, shared, tree } = editor;
  const action = shared ? "copy-shared" : "share-build";
  const buttons = [action, `${action}-mobile`].map((id) => document.getElementById(id));
  const dialog = $("share-dialog");
  const message = $("share-message");
  const error = $("share-error");
  const notes = shared ? null : $("share-notes");
  const links = new Map();
  let publishing = false;
  let copying = false;
  let viewing;

  function unavailable() {
    if (shared) return "";
    if (editor.timeline.preview) return "Go back to the build to share it.";
    if (editor.saveState !== "saved" || editor.unsaved) return "Finish saving before sharing.";
    return "";
  }

  function render() {
    const reason = unavailable();
    for (const button of buttons) {
      button.disabled = !!reason;
      button.title = reason;
    }
  }

  function syncActions() {
    const busy = publishing || copying;
    notes.disabled = busy;
    $("publish-build").disabled = busy;
    $("copy-link").disabled = busy;
  }

  function result() {
    const link = links.get(notes.checked);
    const ready = !!link;
    syncActions();
    $("share-result").hidden = !ready;
    $("publish-build").hidden = ready;
    $("copy-link").hidden = !ready;
    $("share-url").value = ready ? link.url : "";
    $("close-share").textContent = ready ? "Done" : publishing ? "Close" : "Cancel";
    const upload = editor.account || ready ? "" : "YAP will upload this saved build and its milestones. ";
    $("share-privacy").textContent =
      `${upload}Anyone with the link can view and copy this revision. The link won’t expire. Later edits stay private.`;
    message.textContent = ready ? "Your link is ready." : publishing ? "Creating link…" : "";
  }

  function open() {
    if (unavailable()) return;
    const menu = document.getElementById("planner-more");
    if (menu.matches(":popover-open")) menu.hidePopover();
    const plan = editor.history.current;
    if (!shared) {
      if (viewing !== editor.queue.sequence) links.clear();
      notes.checked = false;
      const count = plan.milestones?.filter((step) => step.notes?.trim()).length ?? 0;
      const parts = [plan.notes?.trim() && "Build overview", count && `${count} milestone ${count === 1 ? "note" : "notes"}`].filter(
        Boolean,
      );
      $("share-notes-option").hidden = !parts.length;
      $("share-notes-description").textContent = parts.join(" and ");
    }
    viewing = shared ? plan.sequence : editor.queue.sequence;
    const count = plan.milestones?.length ?? 0;
    $("share-name").textContent = plan.name;
    $("share-summary").textContent =
      `${pointLabel(tree, plan)}${plan.skills ? ` · ${skillCount(plan)}` : ""}${plan.gear ? ` · ${gearCount(plan)}` : ""} · ${count} ${count === 1 ? "milestone" : "milestones"} · Revision ${viewing} · Tree ${tree.version} (${tree.revision.slice(0, 8)})`;
    message.textContent = "";
    error.textContent = "";
    if (!shared) result();
    else if ($("save-shared").disabled) message.textContent = "Saving your copy…";
    dialog.dispatchEvent(new CustomEvent("dialog:open"));
  }
  for (const button of buttons) button.addEventListener("click", open, { signal });

  const visible = () => dialogInteractive(dialog);

  if (shared) {
    on("save-shared", "click", async () => {
      const button = $("save-shared");
      if (!visible() || button.disabled) return;
      button.disabled = true;
      $("close-share").textContent = "Close";
      error.textContent = "";
      message.textContent = "Saving your copy…";
      try {
        const url = await saveCopy(hook, editor.history.current, editor.account, { shared });
        if (signal.aborted) return;
        if (visible()) {
          location.assign(url);
          return;
        }
        editor.announce("Your copy is saved in My builds.");
      } catch {
        if (signal.aborted) return;
        error.textContent = "Could not save your copy. Try again.";
        if (!visible()) editor.announce(error.textContent);
      }
      message.textContent = "";
      $("close-share").textContent = "Cancel";
      button.disabled = false;
    });
    return { render };
  }

  on("share-notes", "change", () => {
    error.textContent = "";
    result();
  });
  on("publish-build", "click", async () => {
    if (!visible() || publishing || copying || unavailable() || viewing !== editor.queue.sequence || links.has(notes.checked)) return;
    const sequence = viewing;
    const includeNotes = notes.checked === true;
    publishing = true;
    error.textContent = "";
    result();
    try {
      const params = request(editor, editor.history.current, sequence, includeNotes);
      const response = params ? await hook.pushEvent("share", params) : { error: "conflict" };
      if (signal.aborted || sequence !== viewing || includeNotes !== notes.checked) return;
      if (response?.error === "conflict") {
        error.textContent = "This save has changed. Reopen the build before sharing.";
      } else if (typeof response?.path === "string" && /^\/s\/[A-Za-z0-9_-]{32}$/.test(response.path)) {
        links.set(includeNotes, { url: new URL(response.path, window.location.origin).href });
      } else {
        error.textContent = "Could not create a link. Try again.";
      }
    } catch {
      if (!signal.aborted && sequence === viewing && includeNotes === notes.checked)
        error.textContent = "Could not create a link. Try again.";
    } finally {
      publishing = false;
      if (!signal.aborted) {
        result();
        if (links.has(notes.checked) && visible()) $("copy-link").focus();
      }
    }
  });
  const url = $("share-url");
  on("share-url", "click", () => url.select());
  on("copy-link", "click", async () => {
    const link = links.get(notes.checked);
    if (!visible() || !link || copying || publishing || viewing !== editor.queue.sequence || unavailable()) return;
    copying = true;
    syncActions();
    const current = () => !signal.aborted && visible() && links.get(notes.checked) === link;
    try {
      await window.navigator.clipboard.writeText(link.url);
      if (current()) message.textContent = "Link copied.";
    } catch {
      if (!current()) return;
      url.focus();
      url.select();
      message.textContent = "Copy the selected link using your device’s Copy command.";
    } finally {
      copying = false;
      if (!signal.aborted) syncActions();
    }
  });
  return { render };
}
