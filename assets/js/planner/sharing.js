import { skillCount } from "./gems.js";
import { pointLabel } from "./milestones.js";
import { persistedPlan, readLocal, saveCopy } from "./saves.js";

function request(editor, plan, sequence) {
  if (editor.account) return { sequence, source: "account" };
  const saved = readLocal(window.localStorage, plan.id);
  if (!saved || saved.sequence !== sequence) return null;
  const clean = persistedPlan(plan, sequence);
  if (JSON.stringify(clean) !== JSON.stringify(persistedPlan(saved, sequence))) return null;
  return { plan: clean, source: "device" };
}

export function bindSharing(editor) {
  const { $, on, hook, signal, shared, tree } = editor;
  const action = shared ? "copy-shared" : "share-build";
  const buttons = [action, `${action}-mobile`].map((id) => document.getElementById(id));
  const dialog = $("share-dialog");
  const message = $("share-message");
  const error = $("share-error");
  let link;
  let publishing = false;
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

  function result() {
    const ready = link?.sequence === viewing;
    $("share-result").hidden = !ready;
    $("publish-build").hidden = ready;
    $("publish-build").disabled = publishing;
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
    viewing = shared ? plan.sequence : editor.queue.sequence;
    const count = plan.milestones?.length ?? 0;
    $("share-name").textContent = plan.name;
    $("share-summary").textContent =
      `${pointLabel(tree, plan)}${plan.skills ? ` · ${skillCount(plan)}` : ""} · ${count} ${count === 1 ? "milestone" : "milestones"} · Revision ${viewing} · Tree ${tree.version} (${tree.revision.slice(0, 8)})`;
    message.textContent = "";
    error.textContent = "";
    if (!shared) result();
    else if ($("save-shared").disabled) message.textContent = "Saving your copy…";
    dialog.dispatchEvent(new CustomEvent("dialog:open"));
  }
  for (const button of buttons) button.addEventListener("click", open, { signal });

  const visible = () => dialog.open && !dialog.classList.contains("closing");

  if (shared) {
    on("save-shared", "click", async () => {
      const button = $("save-shared");
      if (button.disabled) return;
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

  on("publish-build", "click", async () => {
    if (publishing || unavailable() || viewing !== editor.queue.sequence || link?.sequence === viewing) return;
    const sequence = viewing;
    publishing = true;
    error.textContent = "";
    result();
    try {
      const params = request(editor, editor.history.current, sequence);
      const response = params ? await hook.pushEvent("share", params) : { error: "conflict" };
      if (signal.aborted || sequence !== viewing) return;
      if (response?.error === "conflict") {
        error.textContent = "This save has changed. Reopen the build before sharing.";
      } else if (typeof response?.path === "string" && /^\/s\/[A-Za-z0-9_-]{32}$/.test(response.path)) {
        link = { sequence, url: new URL(response.path, window.location.origin).href };
      } else {
        error.textContent = "Could not create a link. Try again.";
      }
    } catch {
      if (!signal.aborted && sequence === viewing) error.textContent = "Could not create a link. Try again.";
    } finally {
      publishing = false;
      if (!signal.aborted) {
        result();
        if (link?.sequence === viewing && visible()) $("copy-link").focus();
      }
    }
  });
  const url = $("share-url");
  on("share-url", "click", () => url.select());
  on("copy-link", "click", async () => {
    if (!link || link.sequence !== viewing) return;
    const copying = link;
    try {
      await window.navigator.clipboard.writeText(copying.url);
      if (!signal.aborted && copying.sequence === viewing) message.textContent = "Link copied.";
    } catch {
      if (signal.aborted || copying.sequence !== viewing) return;
      url.focus();
      url.select();
      message.textContent = "Copy the selected link using your device’s Copy command.";
    }
  });
  return { render };
}
