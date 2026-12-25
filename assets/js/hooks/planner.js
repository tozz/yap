import { setCount } from "../planner/allocations.js";
import { showComparison } from "../planner/comparison.js";
import { details } from "../planner/details.js";
import { bindExport } from "../planner/export.js";
import { latestGear, loadEquipment, usesGear } from "../planner/gear.js";
import { bindGear } from "../planner/gear_editor.js";
import { latestGems, loadGems, usesGems } from "../planner/gems.js";
import { History } from "../planner/history.js";
import { bindInspector } from "../planner/inspector.js";
import { withSnapshot } from "../planner/milestones.js";
import { bindNotes } from "../planner/notes.js";
import { Renderer } from "../planner/renderer.js";
import { portraitUrl, readBuild, SaveQueue, saveCopy, saveLocal } from "../planner/saves.js";
import { bindSearch } from "../planner/search.js";
import { bindSections } from "../planner/sections.js";
import { bindSharing } from "../planner/sharing.js";
import { bindSkills } from "../planner/skills.js";
import { bindTimeline } from "../planner/timeline.js";
import { exampleBuild, makeTree, validPlan } from "../planner/tree.js";
import { dialogInteractive } from "./dialog.js";

async function loadTree(revision, name, signal) {
  if (!/^[0-9a-f]{40}$/.test(revision)) throw new Error("Missing revision");
  const load = async (url) => {
    const response = await fetch(url, { credentials: "omit", signal });
    if (!response.ok) throw new Error(`Missing ${url}`);
    return response.json();
  };
  const [data, glossary] = await Promise.all([load(`/trees/${revision}/passives.json`), load("/glossary/en.json").catch(() => null)]);
  if (data.revision !== revision) throw new Error("Tree mismatch");
  if (!data.choices) {
    const extra = await load(`/trees/${revision}/choices.json?v=2`);
    if (extra.revision !== revision || !extra.choices) throw new Error("Missing passive choices");
    data.choices = extra.choices;
  }
  return makeTree(data, name, glossary);
}

function warnBeforeLeaving(event) {
  event.preventDefault();
  event.returnValue = true;
}

class Editor {
  constructor(hook, tree, initial, { account, signal, restored }) {
    this.hook = hook;
    this.tree = tree;
    this.account = account;
    this.shared = hook.el.dataset.shared === "true";
    this.set = null;
    this.signal = signal;
    const $ = (id) => hook.el.querySelector(`#${id}`);
    this.$ = $;
    this.on = (id, type, handler) => $(id).addEventListener(type, handler, { signal });
    this.announce = (text) => {
      $("announcement").textContent = text;
    };
    this.history = new History(initial.example ? exampleBuild(tree, initial) : initial);
    const cancelled = () => signal.aborted || this.discarding;
    this.queue = this.shared
      ? null
      : new SaveQueue(
          initial.sequence,
          (plan) => (account ? hook.pushEvent("save", plan) : saveLocal(plan, cancelled)),
          (status) => this.status(status),
          cancelled,
        );
    this.map = new Renderer(
      $("passive-map"),
      tree,
      this.plan,
      {
        hover: (n) => this.details.hint(n),
        quickEdit: (n) => this.details.quickEdit(n),
        reposition: () => this.details.reposition(),
        select: (n) => this.details.select(n),
      },
      signal,
      $("portrait"),
    );
    if (initial.example) {
      const area = Array.from(tree.nodes.values()).find((n) => n.name === "Lightning Storm");
      if (area) {
        const { camera } = this.map;
        camera.scale = Math.min(0.215, Math.max(0.16, camera.width / 6250));
        camera.focus(area, camera.width * (camera.width < 768 ? 0.48 : 0.39), camera.height * 0.56);
      }
    }
    this.timeline = bindTimeline(this);
    this.details = details(this);
    this.inspector = bindInspector(this);
    this.search = bindSearch($("tree-search"), this.map, this.details.select, signal);
    this.sharing = bindSharing(this);
    this.exporter = bindExport(this);
    this.skills = bindSkills(this);
    this.gear = bindGear(this);
    this.notes = bindNotes(this);
    this.sections = bindSections(this);
    this.bind();
    this.render();
    if (this.shared) document.getElementById("save-status").textContent = "Read-only";
    else if (restored) this.queue.restore(this.plan);
    else if (!initial.sequence) this.queue.enqueue(this.plan);
    else this.status("saved");
  }

  get plan() {
    const preview = this.timeline?.preview;
    const build = this.history.current;
    return preview ? withSnapshot(build, preview) : build;
  }

  get readOnly() {
    return !!this.shared || !!this.timeline?.preview;
  }

  get unsaved() {
    return !this.shared && (this.notes.pending || this.queue.pending.length > 0) && this.copied !== this.history.current;
  }

  // LiveView can wait for a channel leave before calling destroyed(). A
  // later listener may also veto the navigation after this editor agreed.
  get discarding() {
    return this.discarded?.plan === this.history.current && !this.discarded.event.defaultPrevented;
  }

  get copyBlocked() {
    return !!this.copying || this.copied === this.history.current;
  }

  render() {
    const switched = this.map.plan.ascendancy !== this.plan.ascendancy;
    if (Number(this.set) > setCount(this.tree, this.plan)) this.set = null;
    this.map.update(this.plan, this.set);
    if (switched) this.details.goTo(this.tree.starts.get(this.plan.ascendancy));
    this.search.refresh();
    this.inspector.render();
    this.details.refresh();
    this.timeline.render();
    this.sharing.render();
    this.exporter.render();
    this.skills.render();
    this.gear.render();
    this.notes.render();
    this.renderHistory();
  }

  renderHistory() {
    if (this.queue?.failed) this.showSaveFailure();
    this.$("save-copy").disabled = this.copyBlocked;
    this.$("undo").disabled = this.readOnly || !this.history.past.length;
    this.$("redo").disabled = this.readOnly || !this.history.future.length;
  }

  change(plan, options) {
    if (this.readOnly) return false;
    return this.#commit(plan, options);
  }

  // List actions may be used during a preview. Always attach them to the
  // editable build so renaming or deleting can never save a preview as current.
  changeMilestones(entries, removedIndex) {
    if (this.shared) return false;
    const plan = { ...this.history.current };
    // The baseline counts the captures up to the restored stage. Deleting
    // that stage falls back to its predecessor, including zero at the start.
    if (plan.gear_baseline !== undefined) {
      if (removedIndex !== undefined && removedIndex < plan.gear_baseline) plan.gear_baseline--;
      if (entries.length > plan.milestones.length || plan.gear_baseline >= entries.length) delete plan.gear_baseline;
    }
    if (entries.length) plan.milestones = entries;
    else delete plan.milestones;
    return this.#commit(plan);
  }

  #commit(plan, { closeDetails = false } = {}) {
    this.notes.flush();
    if (plan.gem_revision && !usesGems(plan)) {
      plan = { ...plan };
      delete plan.gem_revision;
    }
    if (plan.gear_revision && !usesGear(plan)) {
      plan = { ...plan };
      delete plan.gear_revision;
    }
    if (!validPlan(this.tree, plan, this.history.current)) {
      this.announce("This edit is unavailable on the current tree.");
      return false;
    }
    this.history.commit(plan);
    if (closeDetails) this.details.dismiss();
    this.render();
    this.queue.enqueue(plan);
    return true;
  }

  step(redo) {
    this.notes.flush();
    if (this.readOnly || !this.history.step(redo)) return;
    this.render();
    this.announce(redo ? "Edit restored." : "Edit undone.");
    this.queue.enqueue(this.plan);
  }

  status(state) {
    if (this.signal.aborted) return;
    if (state === "saved" && this.notes.pending) state = "saving";
    this.saveState = state;
    this.sharing.render();
    this.exporter.render();
    const label = document.getElementById("save-status");
    const error = this.$("save-error");
    error.hidden = state === "saving" || state === "saved";
    if (!error.hidden) this.showSaveFailure();
    else if (state === "saving") label.textContent = "Saving…";
    else this.timeline.render();
  }

  showSaveFailure(copyFailed = false) {
    const conflict = this.saveState === "conflict";
    const interrupted = this.saveState === "interrupted";
    document.getElementById("save-status").textContent = interrupted ? "Unsaved" : "Save failed";
    this.$("retry-save").hidden = conflict;
    const message = this.$("save-error").querySelector("span");
    let text = "Save failed. Your edits are still in this tab.";
    if (conflict) text = "Changed in another tab. Save a copy to keep both versions.";
    else if (interrupted) text = "Unsaved changes restored in this tab. Retry or save a copy.";
    else if (this.saveState === "quota") text = "Device storage is full. Free up space or remove a milestone, then retry.";
    if (copyFailed) text += " Could not save a copy.";
    if (message.textContent !== text) message.textContent = text;
  }

  async upgrade() {
    if (this.readOnly) return;
    const { $, hook } = this;
    this.comparisonRequest?.abort();
    this.comparisonRequest = new AbortController();
    const signal = AbortSignal.any([this.signal, this.comparisonRequest.signal]);
    const { latest, version } = hook.el.dataset;
    this.candidate = null;
    const button = $("apply-upgrade");
    $("comparison").textContent = "Comparing trees…";
    $("changes").replaceChildren();
    $("repair").disabled = false;
    $("repair").closest(".form-element").hidden = true;
    $("repair-hint").textContent = "";
    button.disabled = true;
    $("upgrade").dispatchEvent(new CustomEvent("dialog:open"));
    try {
      const next = await loadTree(latest, this.plan.class, signal);
      if (this.plan.gem_revision) {
        const revision = latestGems(hook.el.dataset, next.version);
        if (!revision) {
          if (!signal.aborted) $("comparison").textContent = `Waiting for gem data for ${version}. Your original build is unchanged.`;
          return;
        }
        next.catalogue = await loadGems(next, revision, signal);
      }
      if (this.plan.gear_revision) {
        const revision = latestGear(hook.el.dataset, next.version);
        if (!revision) {
          if (!signal.aborted) $("comparison").textContent = `Waiting for Gear data for ${version}. Your original build is unchanged.`;
          return;
        }
        next.equipment = await loadEquipment(hook, next, this.plan, signal, revision);
      }
      if (!signal.aborted) showComparison(this, next);
    } catch {
      if (signal.aborted) return;
      $("comparison").textContent = `Cannot load ${version} for this class. Your build is unchanged. Close and retry.`;
    }
  }

  async copy(plan, button) {
    if (this.shared || !plan || button.disabled) return;
    const source = this.history.current;
    const upgrade = button.id === "apply-upgrade" ? this.comparisonRequest : null;
    const closed = () => upgrade && (upgrade.signal.aborted || !dialogInteractive(this.$("upgrade")));
    if (closed()) return;
    if (upgrade) this.$("repair").disabled = true;
    else {
      if (this.copyBlocked) return;
      this.copying = true;
    }
    button.disabled = true;
    try {
      const url = await saveCopy(this.hook, plan, this.account, { action: button });
      if (this.signal.aborted || closed()) return;
      if (source !== this.history.current) {
        const message = "An earlier copy is in My builds. Your latest changes are still in this tab.";
        if (this.$("save-error").hidden) this.announce(message);
        else this.$("save-error").querySelector("span").textContent = message;
        button.disabled = false;
        return;
      }
      // Only a recovery copy preserves the exact pending draft. An upgrade
      // may drop nodes, so it must never waive the original's leave prompt.
      this.copied = plan;
      location.assign(url);
    } catch {
      if (this.signal.aborted || closed()) return;
      if (upgrade) {
        this.$("repair").disabled = false;
        this.$("comparison").textContent = "Could not save your copy. Try again.";
      } else {
        this.copied = null;
        // A retry or reconnect may already have saved the original.
        // Only the queue reports its status and controls Share and Export.
        if (this.queue.failed) this.showSaveFailure(true);
        else this.announce("Could not save a copy.");
      }
      button.disabled = false;
    } finally {
      if (!upgrade) {
        this.copying = false;
        if (!this.signal.aborted) button.disabled = this.copyBlocked;
      }
    }
  }

  bind() {
    const { $, map, signal, on } = this;
    on("undo", "click", () => this.step(false));
    on("redo", "click", () => this.step(true));
    on("zoom-in", "click", () => {
      map.camera.zoom(1.3);
      map.draw();
    });
    on("zoom-out", "click", () => {
      map.camera.zoom(1 / 1.3);
      map.draw();
    });
    on("recenter", "click", () => this.details.goTo());
    on("expand", "click", () => {
      const expanded = $("tree-map").toggleAttribute("data-expanded");
      $("expand").setAttribute("aria-pressed", String(expanded));
      $("expand").setAttribute("aria-label", expanded ? "Exit fullscreen" : "Expand map");
      $("build-inspector").inert = expanded;
    });
    on("retry-save", "click", () => {
      this.notes.flush();
      this.queue?.flush();
    });
    on("save-copy", "click", (e) => this.copy(this.history.current, e.currentTarget));
    on("compare-tree", "click", () => this.upgrade());
    on("upgrade", "close", () => {
      if ($("upgrade").open) return;
      this.comparisonRequest?.abort();
      this.candidate = null;
      $("repair").onchange = null;
    });
    on("apply-upgrade", "click", (e) => this.copy(this.candidate, e.currentTarget));
    document.addEventListener(
      "keydown",
      (event) => {
        if (event.defaultPrevented || event.isComposing) return;
        const editing = event.target.matches("input,textarea,select,[contenteditable=true]");
        const historyKey = !editing && (event.ctrlKey || event.metaKey) && event.key.toLowerCase() === "z";
        const overlay = document.querySelector("dialog[open], :popover-open:not(.tooltip-bubble), select:open");
        if (overlay && !(historyKey && overlay === $("milestone-picker") && !this.readOnly)) return;
        if (event.key === "Escape") {
          if (this.search.open()) this.search.close();
          else if (!$("rename-form").hidden && $("rename-form").contains(event.target)) this.inspector.endRename();
          else if ($("tree-map").inert) this.inspector.drawer(false);
          else if (this.details.visible()) this.details.dismiss();
          else if (event.target === this.search.input && this.search.input.value) this.search.clear();
          else if (map.hover) this.details.hint(null);
          else if (this.timeline.preview) this.timeline.back();
          else if ($("tree-map").hasAttribute("data-expanded")) $("expand").click();
          else return;
          event.preventDefault();
        } else if (!editing && $("notes-view").hidden && event.key === "/" && !event.ctrlKey && !event.metaKey) {
          event.preventDefault();
          this.inspector.drawer(false);
          if (!$("skills-view").hidden) this.skills.browse();
          else if (!$("gear-view").hidden) this.gear.browse();
          else this.search.input.select();
        } else if (historyKey) {
          event.preventDefault();
          overlay?.hidePopover();
          this.step(event.shiftKey);
          if (overlay) $(this.plan.milestones?.length ? "browse-milestones" : "add-milestone").focus();
        }
      },
      { signal },
    );
    window.addEventListener(
      "beforeunload",
      (event) => {
        if (this.unsaved) warnBeforeLeaving(event);
      },
      { signal },
    );
    // Same-document links and history traversal do not fire beforeunload.
    window.addEventListener(
      "phx:before-navigate",
      (event) => {
        if (event.defaultPrevented || !this.unsaved) return;
        if (window.confirm("Leave this build and discard your unsaved changes?")) this.discarded = { event, plan: this.history.current };
        else event.preventDefault();
      },
      { signal },
    );
  }
}

export const Planner = {
  destroyed() {
    const { editor } = this;
    if (!this.controller.signal.aborted && this.el.isConnected && editor?.unsaved && !editor.discarding) {
      try {
        const plan = { ...editor.history.current, sequence: editor.queue.sequence };
        const first = editor.queue.pending[0] !== editor.history.current ? editor.queue.pending[0] : undefined;
        window.sessionStorage.setItem(this.recoveryKey, JSON.stringify({ account: editor.account, first, plan }));
      } catch {
        window.addEventListener("beforeunload", warnBeforeLeaving);
      }
    }
    this.controller.abort();
  },
  mounted() {
    this.controller = new AbortController();
    const { signal } = this.controller;
    const { id, userId } = this.el.dataset;
    this.recoveryKey = `yap:interrupted:${userId ?? "guest"}:${id}`;
    const loading = this.el.querySelector("#tree-loading");
    const retry = this.el.querySelector("#retry-tree");
    const load = async () => {
      retry.hidden = true;
      let draft;
      let loadingGems = false;
      let loadingGear = false;
      try {
        const { account, initial, pending, recovering } = readBuild(this.recoveryKey, this.el.dataset);
        draft = initial;
        if (!draft || draft.id !== id) throw new Error("Missing build");
        loading.querySelector("span").textContent = `Loading tree ${draft.version}…`;
        this.el.querySelector("#build-title").textContent = draft.name;
        const portrait = this.el.querySelector("#portrait");
        portrait.onerror = () => {
          portrait.onerror = null;
          portrait.src = "/images/yap/mural.webp";
        };
        portrait.src = portraitUrl(draft.class);
        const tree = await loadTree(draft.revision, draft.class, signal);
        // Two tabs may have added their first skill on opposite sides of
        // a refresh. Recover a pending setup against its own catalogue.
        const validate = async (plan) => {
          if (plan.class !== tree.character.name || plan.revision !== tree.revision) return false;
          if (plan.gem_revision && plan.gem_revision !== tree.catalogue?.revision) {
            if (typeof plan.gem_revision !== "string" || !/^[0-9a-f]{40}$/.test(plan.gem_revision)) return false;
            loadingGems = true;
            loading.querySelector("span").textContent = "Loading saved gems…";
            tree.catalogue = await loadGems(tree, plan.gem_revision, signal);
          }
          if (plan.gear_revision) {
            loadingGear = true;
            loading.querySelector("span").textContent = "Loading saved gear…";
            tree.equipment = await loadEquipment(this, tree, plan, signal);
            if (!tree.equipment) return false;
          }
          return validPlan(tree, plan);
        };
        const restored = pending && (await validate(pending));
        if (restored) draft = pending;
        else if (!(await validate(draft))) throw new Error("Invalid build");
        if (signal.aborted) return;
        if (!draft.gem_revision) delete tree.catalogue;
        if (!draft.gear_revision) delete tree.equipment;
        this.editor = new Editor(this, tree, draft, { account, restored, signal });
        if (recovering) {
          try {
            window.sessionStorage.removeItem(this.recoveryKey);
          } catch {
            // The editor is already usable if storage became unavailable.
          }
        }
        for (const control of this.el.querySelectorAll(":scope > [inert], #tree-map > [inert]")) control.inert = false;
        document.getElementById("open-build").disabled = false;
        loading.hidden = true;
      } catch (error) {
        if (signal.aborted) return;
        loading.querySelector("span").textContent = draft
          ? `Unable to open ${loadingGear ? "the saved gear and " : loadingGems ? "the saved gems and " : ""}tree ${draft.version}. Your build is unchanged.`
          : "This build isn’t available on this device or account.";
        retry.hidden = false;
        console.warn("Planner load failed", error);
      }
    };
    retry.addEventListener("click", load, { signal });
    return load();
  },
  reconnected() {
    this.editor?.skills.retryIcons();
    this.editor?.gear.retryIcons();
    const queue = this.editor?.queue;
    if (queue && queue.failed !== "interrupted") queue.flush();
  },
  updated() {
    this.editor?.inspector.render();
    this.editor?.exporter.render();
    this.editor?.skills.refresh();
    this.editor?.gear.refresh();
  },
};
