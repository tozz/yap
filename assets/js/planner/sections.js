// Header controls live outside the ignored workspace and survive LiveView
// patches. Keep the desktop tabs and compact picker on the same section.
export function bindSections(editor) {
  const { $, signal } = editor;
  const trigger = document.getElementById("current-section");
  const label = document.getElementById("section-label");
  const menu = document.getElementById("planner-sections");
  const tabs = ["tree", "skills", "gear", "notes"].map((key) => ({
    key,
    option: document.getElementById(`view-${key}-mobile`),
    tab: document.getElementById(`view-${key}`),
  }));
  let active = "tree";
  const explore = ["view-explore", "view-explore-mobile"].map((id) => document.getElementById(id)).filter(Boolean);

  function saved() {
    for (const control of explore) {
      control.hidden = !editor.account || !!editor.shared;
      control.disabled = signal.aborted || !editor.account || editor.shared || editor.saveState !== "saved";
    }
  }

  for (const control of explore) {
    control.addEventListener(
      "click",
      () => {
        editor.notes.flush();
        saved();
        if (control.disabled || editor.unsaved) return;
        const url = new URL(control.dataset.path, window.location.origin);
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
    trigger.disabled = signal.aborted;
    for (const { key, tab, option } of tabs) {
      for (const control of [tab, option]) {
        control.disabled = signal.aborted;
        if (key === active) control.setAttribute("aria-current", "page");
        else control.removeAttribute("aria-current");
      }
      if (key === active) label.textContent = tab.textContent.trim();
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
    const focus = trigger.offsetWidth ? trigger : document.getElementById(`view-${key}`);
    focus.focus({ preventScroll: true });
    if (key === "skills") {
      editor.skills.retryIcons();
      editor.skills.refresh();
    } else if (key === "gear") editor.gear.refresh();
    else if (key === "notes") editor.notes.render();
    else editor.map.draw();
  }

  for (const { key, tab, option } of tabs) {
    tab.addEventListener("click", () => show(key), { signal });
    option.addEventListener(
      "click",
      () => {
        menu.hidePopover();
        show(key);
      },
      { signal },
    );
  }
  // Follow the rendered trigger, including text-only resizing.
  const observer = new ResizeObserver(([entry]) => {
    if (entry.contentRect.width || !menu.matches(":popover-open")) return;
    menu.hidePopover();
    tabs.find(({ key }) => key === active).tab.focus({ preventScroll: true });
  });
  observer.observe(trigger);
  signal.addEventListener(
    "abort",
    () => {
      observer.disconnect();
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
