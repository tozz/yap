import { nodeAt } from "./ascendancies.js";
import { clamp } from "./camera.js";
import { effectLine } from "./effects.js";
import { radius as nodeRadius } from "./renderer.js";
import { element } from "./search.js";
import { applyRoute, nodeType, preview } from "./tree.js";

function describe(route) {
  if (route.reason) return route.reason;
  const prefix = route.refund ? "Allocated · Refund " : "Allocate ";
  const cost = route.cost === 1 ? "1 point" : `${route.cost} points`;
  return `${prefix}${cost} · ${route.used}\u00a0/\u00a0${route.limit} → ${route.after}\u00a0/\u00a0${route.limit}`;
}

function showDialog(dialog) {
  dialog.dispatchEvent(new CustomEvent("dialog:open"));
}

// Prefer a connected passive in the forward 90° cone. At the end of a
// branch, continue across the gap to a nearby socket in the same point pool.
function nextPassive(node, visible, direction) {
  const [x, y] = { ArrowDown: [0, 1], ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowUp: [0, -1] }[direction];
  let best;
  let score = Infinity;
  function consider(other) {
    if (other.ascendancyId !== node.ascendancyId || other.referenceOnly || node.variants?.includes(other)) return;
    const dx = other.x - node.x;
    const dy = other.y - node.y;
    const ahead = dx * x + dy * y;
    const across = Math.abs(dx * y - dy * x);
    if (ahead <= 0 || across > ahead) return;
    const distance = ahead + 2 * across;
    if (distance < score) {
      score = distance;
      best = other;
    }
  }
  for (const link of node.links) consider(link);
  if (!best) {
    for (const hit of visible) consider(hit.node);
  }
  return best;
}

export function details(editor) {
  const { map, tree, $, on } = editor;
  const panel = $("node-panel");
  const hover = $("hover");
  const action = $("node-action");
  const attr = $("attribute");
  const attrField = attr.closest(".form-element");
  const camera = map.camera;
  const home = tree.character.start;
  const shown = (key) => nodeAt(tree, key, map.ascendancy);
  let returnTo;
  let previousCamera;
  let selected;
  let pendingRefund;
  let sheetSize;
  let focusPanel;
  const viewStart = () => (map.ascendancy && camera.ascendancyCentered ? tree.starts.get(map.ascendancy) : home);
  let keyboardKey = viewStart();

  // The sidebar owns the default for new paths. An allocated socket can
  // have a different attribute without changing the next shortcut.
  const travelKey = `yap:travel:1:${editor.plan.id}`;
  const attributes = ["str", "dex", "int"];
  let travel = tree.defaultAttribute;
  try {
    const saved = window.localStorage.getItem(travelKey);
    if (attributes.includes(saved)) travel = saved;
  } catch {
    // Signed-in builds can still be edited with browser storage disabled.
  }

  function syncTravel() {
    for (const key of attributes) $(`travel-${key}`).setAttribute("aria-pressed", String(key === travel));
    if (!map.route?.refund) attr.value = travel;
  }

  function chooseTravel(value) {
    if (travel === value) return;
    travel = value;
    syncTravel();
    try {
      window.localStorage.setItem(travelKey, value);
    } catch {
      // The choice still applies while this editor is open.
    }
  }

  function rememberCamera() {
    previousCamera ??= { centered: camera.ascendancyCentered, scale: camera.scale, x: camera.x, y: camera.y };
  }

  function restoreCamera() {
    if (!previousCamera) return;
    const { centered, ...view } = previousCamera;
    if (centered) camera.centerAscendancy();
    else {
      Object.assign(camera, view);
      camera.constrain();
    }
    previousCamera = null;
  }

  function arrivesFromRight(node, route) {
    const key = route.refund
      ? node.links.find((n) => map.active.has(n.key) && !route.ids.includes(n.key))?.key
      : route.ids.at(-2) || route.from;
    return key && tree.nodes.get(key).x > node.x;
  }

  function reveal(node, fromSearch) {
    const p = camera.position(node);
    if (fromSearch || p.x < 42 || p.x > camera.width - 55 || p.y < 100 || p.y > camera.height - 68 || camera.scale < 0.09) {
      camera.scale = Math.max(camera.scale, 0.19);
      camera.focus(node, camera.width * 0.41);
    }
  }

  function place(element, node, transient = false) {
    const { width: w, height: h } = camera;
    const sheet = !transient && (w < 768 || h < 390);
    if (!transient && !sheet && sheetSize) {
      // Leaving the phone layout should keep a temporary branch visible
      // and reserve the build's original view for when the preview closes.
      if (map.ascendancy !== editor.plan.ascendancy) camera.centerAscendancy();
      else restoreCamera();
      reveal(node, returnTo !== map.canvas);
      sheetSize = null;
      focusPanel = true;
    }
    const radius = nodeRadius(node, camera.scale);
    element.toggleAttribute("data-sheet", sheet);
    const width = element.offsetWidth;
    const height = element.offsetHeight;
    let p = camera.position(node);
    if (sheet) {
      rememberCamera();
      element.style.left = "";
      element.style.top = "";
      element.removeAttribute("data-side");
      const size = [height, w, h].join("/");
      if (focusPanel || sheetSize !== size) {
        const y = Math.max(80, (h - height + 70) / 2);
        if (p.y > h - height - radius - 16 || p.y < 70 + radius || p.x < 35 || p.x > w - 55) camera.focus(node, w * 0.42, y);
      }
      focusPanel = false;
      sheetSize = size;
      return;
    }
    const margin = radius + 13;
    const preferredLeft = !transient && arrivesFromRight(node, map.route);
    const room = width + margin + 12;
    // A search result can open either side. Keep its final incoming link
    // clear of the panel, including when there is room on only one side.
    if (!transient && focusPanel) {
      const x = preferredLeft ? Math.max(room, p.x) : Math.min(w - room, p.x);
      if (x !== p.x) {
        camera.focus(node, x, p.y);
        p = camera.position(node);
      }
      focusPanel = false;
    }
    const left = p.x > w - room || (preferredLeft && p.x >= room - 1);
    const x = left ? p.x - width - margin : p.x + margin;
    const y = clamp(p.y - height * 0.36, transient ? 8 : 68, h - height - (transient ? 12 : 68));
    element.style.left = `${clamp(x, 10, w - width - 10)}px`;
    element.style.top = `${y}px`;
    if (!transient) {
      const tip = $("node-tip");
      const anchor = clamp(x, 10, w - width - 10);
      tip.hidden = anchor !== x || p.y < y + 10 || p.y > y + height - 10;
      tip.style.left = `${left ? anchor + width : anchor}px`;
      tip.style.top = `${p.y}px`;
      tip.toggleAttribute("data-left", left);
    }
  }

  function reposition() {
    if (selected) {
      const { x, y, scale } = camera;
      $("node-tip").hidden = true;
      place(panel, selected);
      if (camera.x !== x || camera.y !== y || camera.scale !== scale) map.draw();
    } else if (map.hover) {
      place(hover, tree.nodes.get(map.hover), true);
    }
  }

  function hint(node, reason) {
    if (selected) node = null;
    if (map.hover === node?.key) return;
    map.hover = node?.key;
    map.canvas.toggleAttribute("data-hover", !!node);
    hover.hidden = !node;
    if (node) {
      const lines = reason ? [element("p", reason)] : node.effects.map((effect) => effectLine(effect));
      hover.replaceChildren(element("strong", node.name), ...lines);
      place(hover, node, true);
    }
    map.draw();
  }

  function linkedNodes(id, nodes) {
    const section = $(id);
    section.hidden = !nodes.length;
    section.querySelector("ul").replaceChildren(
      ...nodes.map((node) => {
        const li = document.createElement("li");
        const button = element("button", node.name + (map.active.has(node.key) ? " · Allocated" : ""));
        button.dataset.key = node.key;
        li.append(button);
        return li;
      }),
    );
  }

  function refresh() {
    if (!selected) return hint(null);
    const { plan } = editor;
    const route = preview(tree, plan, selected.key, map.ascendancy);
    map.route = route;
    const asc = tree.ascendancies.get(selected.ascendancyId);
    $("node-type").textContent = asc && asc.id !== plan.ascendancy ? `${asc.name} · Preview` : nodeType(selected);
    $("node-name").textContent = selected.name;
    $("node-effects").replaceChildren(...selected.effects.map((effect) => effectLine(effect, tree)));
    $("node-state").textContent = describe(route);
    action.hidden = !!route.reason;
    action.textContent = route.refund ? (route.ids.length > 1 ? `Review refund (${route.ids.length})` : "Refund") : "Allocate path";
    attrField.hidden = route.refund ? !selected.isGenericAttribute : !route.attributes || !!route.reason;
    if (!attrField.hidden) {
      attrField.querySelector("label").textContent = route.refund ? "Attribute for this node" : "Travel attribute";
      attr.value = route.refund ? plan.allocated[selected.key] : travel;
    }
    linkedNodes("variants", selected.variants?.filter((n) => n !== selected) || []);
    linkedNodes("neighbours", selected.links);
    editor.announce(`${selected.name}. ${describe(route)}`);
    reposition();
    map.draw();
  }

  function dismiss(restore = true) {
    if (!selected) return;
    selected = null;
    map.selected = null;
    map.route = null;
    map.showAscendancy(editor.plan.ascendancy);
    const focused = shown(keyboardKey);
    if (focused.ascendancyId && focused.ascendancyId !== map.ascendancy) keyboardKey = home;
    panel.hidden = true;
    $("node-tip").hidden = true;
    restoreCamera();
    sheetSize = null;
    if (restore) {
      const target = returnTo;
      const restoreFocus = () => target.focus({ preventScroll: true });
      // Outside controls stay inert through the dialog's exit animation.
      if ($("refund").open) $("refund").addEventListener("close", restoreFocus, { once: true, signal: editor.signal });
      else restoreFocus();
    }
    map.draw();
  }

  function select(node, source = map.canvas) {
    if (!node) {
      dismiss(false);
      return;
    }
    hint(null);
    returnTo = source;
    // Search can inspect another ascendancy without equipping it. Remember
    // the build's view until the player closes the preview.
    const branch = node.ascendancyId || editor.plan.ascendancy;
    if (branch !== editor.plan.ascendancy || camera.width < 768 || camera.height < 390) rememberCamera();
    else previousCamera = null;
    map.showAscendancy(branch);
    selected = node;
    focusPanel = true;
    keyboardKey = node.key;
    map.selected = node.key;
    map.focus = null;
    reveal(node, source !== map.canvas);
    $("neighbours").open = false;
    $("variants").open = false;
    panel.hidden = false;
    panel.scrollTop = 0;
    refresh();
    $("node-name").focus({ preventScroll: true });
  }

  function goTo(key) {
    dismiss(false);
    hint(null);
    map.focus = null;
    if (key) map.goTo(key);
    else map.recenter();
    keyboardKey = key ?? viewStart();
  }

  function commit(route) {
    const plan = applyRoute(tree, editor.plan, route, travel);
    if (!editor.change(plan, { closeDetails: true })) return;
    const count = route.ids.length;
    const verb = route.refund ? "Refunded" : "Allocated";
    editor.announce(`${verb} ${count} ${count === 1 ? "node" : "nodes"}. ${route.after} of ${route.limit} points used.`);
  }

  function act(node, route) {
    if (route.reason) {
      if (!node.ascendancyId || node.ascendancyId === map.ascendancy) hint(node, route.reason);
      editor.announce(route.reason);
      return;
    }
    const { ids } = route;
    if (route.refund && ids.length > 1) {
      $("refund-summary").textContent =
        `This will remove ${node.name} and ${ids.length - 1} dependent ${ids.length === 2 ? "node." : "nodes."}`;
      $("refund-nodes").replaceChildren(...ids.map((key) => element("li", shown(key).name)));
      pendingRefund = { plan: editor.plan, route };
      showDialog($("refund"));
    } else commit(route);
  }

  function quickEdit(node) {
    dismiss(false);
    hint(null);
    map.focus = null;
    if (!node.ascendancyId || node.ascendancyId === map.ascendancy) keyboardKey = node.key;
    act(node, preview(tree, editor.plan, node.key, node.ascendancyId));
  }

  on("node-effects", "click", (event) => {
    const term = event.target.dataset.reference;
    if (term) editor.search.reference(term, event.target.textContent);
  });
  $("node-effects").addEventListener("toggle", reposition, { capture: true, signal: editor.signal });
  on("node-action", "click", () => {
    if (selected && map.route) act(selected, map.route);
  });
  on("confirm-refund", "click", () => {
    const pending = pendingRefund;
    pendingRefund = null;
    $("refund").dispatchEvent(new CustomEvent("dialog:close"));
    if (pending?.plan === editor.plan) commit(pending.route);
  });
  on("refund", "close", () => {
    pendingRefund = null;
  });
  syncTravel();
  for (const key of attributes) on(`travel-${key}`, "click", () => chooseTravel(key));
  on("attribute", "change", () => {
    if (selected?.isGenericAttribute && map.route.refund) {
      editor.change({ ...editor.plan, allocated: { ...editor.plan.allocated, [selected.key]: attr.value } });
    } else if (map.route?.attributes && !map.route.refund) chooseTravel(attr.value);
  });
  for (const id of ["neighbours", "variants"]) {
    on(id, "click", (event) => {
      const key = event.target.dataset.key;
      if (key) select(shown(key), returnTo);
    });
    on(id, "toggle", reposition);
  }
  on("close-node", "click", () => dismiss());

  on("passive-map", "focus", (event) => {
    if (map.canvas.matches(":focus-visible")) {
      const fromSearch = event.relatedTarget === editor.search.input;
      const { width, height } = camera;
      const inside = ({ x, y }) => x > 20 && x < width - 20 && y > 70 && y < height - 55;
      let target = shown(keyboardKey);
      if ((target.ascendancyId && target.ascendancyId !== map.ascendancy) || !inside(camera.position(target))) {
        // The restored branch and camera are current before the next paint
        // refreshes map.visible. Returning focus should never move the view.
        const nodes = map.layer.sockets.filter(
          (node) => (!node.referenceOnly || map.marks?.has(node.key)) && inside(camera.position(node)),
        );
        const distance = (node) => Math.hypot(node.x - camera.x, node.y - camera.y);
        nodes.sort((a, b) => distance(a) - distance(b));
        target = nodes.find((node) => map.active.has(node.key)) || nodes[0];
        if (target) keyboardKey = target.key;
      }
      if (fromSearch || !target) {
        hint(null);
        map.focus = null;
        map.draw();
        return;
      }
      map.focus = map.selected || keyboardKey;
      const node = shown(map.focus);
      editor.announce(node.name);
      map.draw();
    }
  });
  on("passive-map", "blur", () => {
    map.focus = null;
    hint(null);
    map.draw();
  });
  on("passive-map", "keydown", (e) => {
    if (e.altKey || e.ctrlKey || e.metaKey) return;
    const node = shown(map.focus || keyboardKey);
    if (e.key === "Enter") {
      e.preventDefault();
      select(node);
    } else if (["+", "=", "-"].includes(e.key)) {
      e.preventDefault();
      camera.zoom(e.key === "-" ? 0.8 : 1.25);
      map.draw();
    } else if (e.key.startsWith("Arrow")) {
      e.preventDefault();
      const next = nextPassive(node, map.visible, e.key);
      if (!next) return;
      map.focus = next.key;
      keyboardKey = next.key;
      camera.focus(next);
      hint(next);
      editor.announce(`${next.name}. ${next.stats.join(". ")}`);
      map.draw();
    }
  });
  return { dismiss, goTo, hint, quickEdit, refresh, reposition, select, visible: () => !!selected };
}
