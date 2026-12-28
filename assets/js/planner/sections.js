// Header controls live outside the ignored workspace and survive LiveView
// patches. Update them when the active workspace or save status changes.
export function bindSections(editor) {
  const { $, signal } = editor;
  const tabs = ["tree", "skills", "gear", "notes"].map((key) => ({
    key,
    tab: document.getElementById(`view-${key}`),
  }));
  let active = "tree";
  const explore = document.getElementById("view-explore");

  function saved() {
    if (explore) {
      explore.hidden = !editor.account || !!editor.shared;
      explore.disabled = signal.aborted || !editor.account || editor.shared || editor.saveState !== "saved";
    }
  }

  if (explore) {
    explore.addEventListener(
      "click",
      () => {
        editor.notes.flush();
        saved();
        if (explore.disabled || editor.unsaved) return;
        const url = new URL(explore.dataset.path, window.location.origin);
        url.searchParams.set("sequence", editor.queue.sequence);
        if (editor.set) url.searchParams.set("set", editor.set);
        const at = editor.history.current.milestones?.indexOf(editor.timeline.preview);
        if (at >= 0) url.searchParams.set("milestone", at);
        window.location.assign(url);
      },
      { signal },
    );
  }

  function update() {
    for (const { key, tab } of tabs) {
      tab.disabled = signal.aborted;
      if (key === active) tab.setAttribute("aria-current", "page");
      else tab.removeAttribute("aria-current");
    }
  }

  function show(key) {
    if (active === key) return;
    editor.notes.flush();
    if ($("tree-map").inert) editor.inspector.drawer(false);
    editor.details.dismiss(false);
    editor.search.close();
    if ($("tree-map").hasAttribute("data-expanded")) $("expand").click();
    active = key;
    $("skills-view").hidden = key !== "skills";
    $("gear-view").hidden = key !== "gear";
    $("notes-view").hidden = key !== "notes";
    $("tree-search").hidden = key !== "tree";
    $("map-hint").hidden = key !== "tree";
    $("passive-map").inert = key !== "tree";
    update();
    document.getElementById(`view-${key}`).focus({ preventScroll: true });
    if (key === "skills") {
      editor.skills.retryIcons();
      editor.skills.refresh();
    } else if (key === "gear") editor.gear.refresh();
    else if (key === "notes") editor.notes.render();
    else editor.map.draw();
  }

  for (const { key, tab } of tabs) {
    tab.addEventListener("click", () => show(key), { signal });
  }
  signal.addEventListener(
    "abort",
    () => {
      active = "tree";
      saved();
      update();
    },
    { once: true },
  );
  update();
  saved();
  return { saved, show };
}
