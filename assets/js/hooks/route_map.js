import { tipPosition } from "../components/tooltips.js";
import { waitForWorkspace } from "../components/workspace.js";
import { nodeAt } from "../planner/ascendancies.js";
import { passiveTip } from "../planner/passive_tip.js";
import { Renderer } from "../planner/renderer.js";
import { portraitUrl } from "../planner/saves.js";
import { loadTree } from "../planner/tree.js";

// These are display annotations from the server. Panning, inspecting and
// switching between alternatives never mutate the planner or an account save.
export function annotations(data) {
  return {
    added: new Set(data.added),
    excluded: new Set(data.excluded),
    previous: new Set(data.previous),
    removed: new Set(data.removed),
    required: new Set(data.required),
  };
}

function fit(map) {
  const { active, comparison, tree, camera } = map;
  map.events?.hover?.(null);
  const keys = new Set([...active, ...comparison.required, ...comparison.excluded, ...comparison.removed]);
  const nodes = Array.from(keys, (key) => tree.nodes.get(key)).filter(Boolean);
  if (nodes.length <= 1) map.recenter();
  else if (nodes.every((node) => node.classStartIndex || node.ascendancyId)) camera.centerAscendancy();
  else camera.frame(nodes);
  map.draw();
}

function showHint(map, output, node) {
  output.hidden = !node;
  if (!node) return;
  output.textContent = passiveTip(node, map.nodes[node.key] ?? map.snapshot.removed_choices?.[node.key]);
  const { x, y } = map.camera.position(node);
  const margin = 12;
  const point = { bottom: y + margin, height: 2 * margin, left: x - margin, right: x + margin, top: y - margin, width: 2 * margin };
  const bounds = output.getBoundingClientRect();
  const pos = tipPosition(point, bounds, map.camera.width, map.camera.height);
  // Unlike a pinned popover, the map's pointer-transparent hint cannot
  // scroll. Let it overlap the hovered socket if the full text needs room.
  output.style.left = `${pos.x}px`;
  output.style.top = `${Math.min(pos.y, map.camera.height - bounds.height - 10)}px`;
}

export function preview(map, data, ascendancyButton) {
  const prior = map.snapshot;
  const active = map.active;
  map.snapshot = data;
  map.update(data.plan, data.set);
  // The toolbar lives inside phx-update="ignore". Only the map's
  // data-preview changes when the player switches branches or snapshots.
  if (ascendancyButton) ascendancyButton.hidden = !data.plan.ascendancy;
  map.comparison = annotations(data);
  map.selected = data.selected;
  if (data.focus && map.tree.nodes.has(data.focus)) {
    map.events?.hover?.(null);
    map.goTo(data.focus);
  } else if (
    !prior ||
    prior.direction !== data.direction ||
    prior.set !== data.set ||
    prior.plan.ascendancy !== data.plan.ascendancy ||
    // A character search can improve the selected tree while a player
    // inspects it. Only a different direction should reset their camera.
    (!data.direction &&
      (prior.route !== data.route || active.size !== map.active.size || [...active].some((key) => !map.active.has(key)))) ||
    ["required", "excluded", "added", "removed"].some((key) => data[key].join() !== prior[key].join())
  ) {
    fit(map);
  }
  map.draw();
}

// A click on the canvas preserves zoom. Move the tree only when the
// inspector would cover the selected socket or its immediate neighbours.
function reveal(map, el, entering = false) {
  const atlas = el.parentElement;
  const style = getComputedStyle(atlas);
  const top = Number.parseFloat(style.scrollMarginTop);
  const bounds = atlas.getBoundingClientRect();
  const details = map?.selected && atlas.querySelector(".inspect");

  // The desktop map sticks in place while the controls scroll with the
  // page. Bring the first result into view once, without jumping when
  // the player compares alternatives or inspects a passive.
  if (entering && style.position === "sticky") {
    const controls = document.getElementById("route-controls");
    if (controls && controls.getBoundingClientRect().top + 1 < top) {
      controls.scrollIntoView({ block: "start" });
      return;
    }
  }

  if (details && getComputedStyle(details).position === "absolute") {
    const node = map.tree.nodes.get(map.selected);
    if (!node) return;
    const { camera } = map;
    const { x, y } = camera.position(node);
    const panel = details.getBoundingClientRect();
    const canvas = el.getBoundingClientRect();
    const right = panel.right - canvas.left;
    const above = panel.top - canvas.top;
    if (x < right + 48 && y > above - 48) {
      map.events?.hover?.(null);
      camera.focus(node, (right + camera.width) / 2, camera.height * 0.4);
      map.draw();
    }
  } else if (details && bounds.bottom > document.documentElement.clientHeight) {
    // In a short map, prioritise the selected passive over the whole map.
    if (bounds.height + top > document.documentElement.clientHeight) {
      details.scrollIntoView({ block: "nearest" });
      return;
    }
    atlas.scrollIntoView({ block: "start" });
    return;
  }
  if (bounds.top + 1 < top) atlas.scrollIntoView({ block: "start" });
}

export const RouteMap = {
  destroyed() {
    this.controller.abort();
  },
  async mounted() {
    this.controller = new AbortController();
    const { signal } = this.controller;
    const { revision, class: character } = this.el.dataset;
    const status = this.el.querySelector(".loading");
    const output = this.el.querySelector("output");
    const canvas = this.el.querySelector("canvas");
    try {
      const tree = await loadTree(revision, character, signal);
      await waitForWorkspace(signal);
      if (signal.aborted) return;
      const portrait = new Image();
      portrait.src = portraitUrl(character);
      const events = {
        hover: (node) => {
          if (this.map.hover === node?.key) return;
          this.map.hover = node?.key;
          this.map.draw();
          showHint(this.map, output, node);
        },
        reposition() {},
        resized: () => {
          fit(this.map);
          if (this.map.selected) reveal(this.map, this.el);
        },
        select: (node, options) => this.selectNode(node, options),
      };

      const data = JSON.parse(this.el.dataset.preview);
      this.map = new Renderer(canvas, tree, data.plan, events, signal, portrait);
      const tools = this.el.querySelector(".tools");
      this.ascendancyButton = tools.querySelector('[data-action="ascendancy"]');
      preview(this.map, data, this.ascendancyButton);
      if (data.selected) reveal(this.map, this.el);
      status.hidden = true;

      tools.addEventListener("click", (event) => this.moveCamera(event.target.closest("button")?.dataset.action), { signal });
    } catch {
      if (!signal.aborted) status.textContent = "Map unavailable. You can still review the route details.";
    }
  },
  moveCamera(action) {
    const map = this.map;
    map.events.hover?.(null);
    if (action === "fit") return fit(map);
    if (action === "ascendancy" && map.plan.ascendancy) {
      if (map.selected) map.events.select(null);
      map.camera.centerAscendancy();
    } else if (action === "in" || action === "out") {
      map.camera.zoom(action === "in" ? 1.5 : 1 / 1.5);
    } else {
      return;
    }
    map.draw();
  },
  selectNode(node, { pin } = {}) {
    // The displayed tree can trail a new search leader by a patch.
    const { direction, set } = this.map.snapshot;
    const target = direction ? { id: direction, set } : {};
    if (node && !(pin && this.map.selected === node.key)) this.pushEventTo(this.el, "inspect", { ...target, key: node.key });
    else if (this.map.selected) this.pushEventTo(this.el, "uninspect", target);
  },

  updated() {
    const data = JSON.parse(this.el.dataset.preview);
    const prior = this.map?.snapshot ?? this.lastPreview;
    this.lastPreview = data;
    if (this.map) {
      preview(this.map, data, this.ascendancyButton);
      if (this.map.hover) {
        const node = nodeAt(this.map.tree, this.map.hover, data.plan.ascendancy);
        const output = this.el.querySelector("output");
        showHint(this.map, output, node);
      }
    }
    // On a stacked layout a result or inspected passive can otherwise
    // open above the player's viewport, leaving the button looking inert.
    const switched = data.direction ? prior && data.direction !== prior.direction : data.route && data.route !== prior?.route;
    if ((data.selected && data.selected !== prior?.selected) || switched) {
      reveal(this.map, this.el, Boolean(!data.direction && data.route && !prior?.route && !data.selected));
    }
  },
};

export const RouteDetails = {
  destroyed() {
    if (this.opener?.isConnected && document.activeElement === document.body) this.opener.focus();
  },
  mounted() {
    this.opener = document.activeElement?.closest("button[phx-value-focus]");
    this.el.focus({ preventScroll: true });
  },
};
