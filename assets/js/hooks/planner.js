import { showComparison } from "../planner/comparison.js";
import { details } from "../planner/details.js";
import { History } from "../planner/history.js";
import { bindInspector } from "../planner/inspector.js";
import { Renderer } from "../planner/renderer.js";
import { portraitUrl, readBuild, SaveQueue, saveCopy, saveLocal } from "../planner/saves.js";
import { bindSearch } from "../planner/search.js";
import { exampleBuild, makeTree, validPlan } from "../planner/tree.js";

async function loadTree(revision, name, signal) {
  if (!/^[0-9a-f]{40}$/.test(revision)) throw new Error("Missing revision");
  const load = async (url) => {
    const response = await fetch(url, { credentials: "omit", signal });
    if (!response.ok) throw new Error(`Missing ${url}`);
    return response.json();
  };
  const [data, glossary] = await Promise.all([load(`/trees/${revision}/passives.json`), load("/glossary/en.json").catch(() => null)]);
  if (data.revision !== revision) throw new Error("Tree mismatch");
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
    this.signal = signal;
    const $ = (id) => hook.el.querySelector(`#${id}`);
    this.$ = $;
    this.on = (id, type, handler) => $(id).addEventListener(type, handler, { signal });
    this.announce = (text) => {
      $("announcement").textContent = text;
    };
    this.history = new History(initial.example ? exampleBuild(tree, initial) : initial);
    this.queue = new SaveQueue(
      initial.sequence,
      (plan) => (account ? hook.pushEvent("save", plan) : saveLocal(plan)),
      (status) => this.status(status),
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
    this.details = details(this);
    this.inspector = bindInspector(this);
    this.search = bindSearch($("tree-search"), this.map, this.details.select, signal);
    this.bind();
    this.render();
    if (restored) this.queue.restore(this.plan);
    else if (!initial.sequence) this.queue.enqueue(this.plan);
    else this.status("saved");
  }

  get plan() {
    return this.history.current;
  }

  get unsaved() {
    return this.queue.pending.length > 0 && this.copied !== this.plan;
  }

  render() {
    const switched = this.map.plan.ascendancy !== this.plan.ascendancy;
    this.map.update(this.plan);
    if (switched) {
      this.details.goTo(this.tree.starts.get(this.plan.ascendancy));
      this.search.refresh();
    }
    this.inspector.render();
    this.details.refresh();
    this.$("undo").disabled = !this.history.past.length;
    this.$("redo").disabled = !this.history.future.length;
  }

  change(plan, { closeDetails = false } = {}) {
    if (!validPlan(this.tree, plan)) {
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
    if (!this.history.step(redo)) return;
    this.render();
    this.announce(redo ? "Edit restored." : "Edit undone.");
    this.queue.enqueue(this.plan);
  }

  status(state) {
    if (this.signal.aborted) return;
    const label = document.getElementById("save-status");
    const error = this.$("save-error");
    error.hidden = state === "saving" || state === "saved";
    if (!error.hidden) {
      const conflict = state === "conflict";
      label.textContent = state === "interrupted" ? "Unsaved" : "Save failed";
      const message = error.querySelector("span");
      if (conflict) message.textContent = "Changed in another tab. Save a copy to keep both versions.";
      else if (state === "interrupted") message.textContent = "Unsaved changes restored in this tab. Retry or save a copy.";
      else message.textContent = "Save failed. Your edits are still in this tab.";
      this.$("retry-save").hidden = conflict;
    } else label.textContent = state === "saving" ? "Saving…" : this.account ? "Saved" : "Saved locally";
  }

  async upgrade() {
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
      if (!signal.aborted) showComparison(this, next);
    } catch {
      if (signal.aborted) return;
      $("comparison").textContent = `Cannot load ${version} for this class. Your build is unchanged. Close and retry.`;
    }
  }

  async copy(plan, button) {
    const source = this.plan;
    const upgrade = button.id === "apply-upgrade" ? this.comparisonRequest : null;
    const closed = () => upgrade && (upgrade.signal.aborted || !this.$("upgrade").open || this.$("upgrade").classList.contains("closing"));
    if (upgrade) this.$("repair").disabled = true;
    button.disabled = true;
    try {
      const url = await saveCopy(this.hook, plan, this.account);
      if (this.signal.aborted || closed()) return;
      if (source !== this.plan) {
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
      } else this.status("unavailable");
      button.disabled = false;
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
    on("retry-save", "click", () => this.queue.flush());
    on("save-copy", "click", (e) => this.copy(this.plan, e.currentTarget));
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
        if (document.querySelector("dialog[open], :popover-open:not(.tooltip-bubble), select:open")) return;
        const editing = event.target.matches("input,textarea,select,[contenteditable=true]");
        if (event.key === "Escape") {
          if (!$("rename-form").hidden) this.inspector.endRename();
          else if (this.search.open()) this.search.close();
          else if ($("tree-map").inert) this.inspector.drawer(false);
          else if (this.details.visible()) this.details.dismiss();
          else if (event.target === this.search.input && this.search.input.value) this.search.clear();
          else if ($("tree-map").hasAttribute("data-expanded")) $("expand").click();
          else return;
          event.preventDefault();
        } else if (!editing && event.key === "/" && !event.ctrlKey && !event.metaKey) {
          event.preventDefault();
          this.inspector.drawer(false);
          this.search.input.select();
        } else if (!editing && (event.ctrlKey || event.metaKey) && event.key.toLowerCase() === "z") {
          event.preventDefault();
          this.step(event.shiftKey);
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
        if (window.confirm("Leave this build and discard your unsaved changes?")) this.discarded = this.plan;
        else event.preventDefault();
      },
      { signal },
    );
  }
}

export const Planner = {
  destroyed() {
    const { editor } = this;
    if (!this.controller.signal.aborted && this.el.isConnected && editor?.unsaved && editor.discarded !== editor.plan) {
      try {
        const plan = { ...editor.plan, sequence: editor.queue.sequence };
        window.sessionStorage.setItem(this.recoveryKey, JSON.stringify({ account: editor.account, plan }));
      } catch {
        window.addEventListener("beforeunload", warnBeforeLeaving, { once: true });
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
      try {
        const { account, initial, pending } = readBuild(this.recoveryKey, this.el.dataset);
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
        if (signal.aborted) return;
        const restored = pending && validPlan(tree, pending);
        if (restored) draft = pending;
        else if (!validPlan(tree, draft)) throw new Error("Invalid build");
        this.editor = new Editor(this, tree, draft, { account, restored, signal });
        if (pending) {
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
          ? `Unable to open tree ${draft.version}. Your build is unchanged.`
          : "This build isn’t available on this device or account.";
        retry.hidden = false;
        console.warn("Planner load failed", error);
      }
    };
    retry.addEventListener("click", load, { signal });
    return load();
  },
  reconnected() {
    if (this.editor && this.editor.queue.failed !== "interrupted") this.editor.queue.flush();
  },
  updated() {
    this.editor?.inspector.render();
  },
};
