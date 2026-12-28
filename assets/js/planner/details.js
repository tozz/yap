import { dialogInteractive } from "../hooks/dialog.js";
import { attributes, chosen, socketVariant } from "./allocations.js";
import { nodeAt } from "./ascendancies.js";
import { clamp } from "./camera.js";
import { effectLine } from "./effects.js";
import { itemName, slotNames } from "./gear.js";
import { passiveTip } from "./passive_tip.js";
import { radius as nodeRadius } from "./renderer.js";
import { element } from "./search.js";
import { bindTravel } from "./travel.js";
import { applyRoute, nodeType, preview } from "./tree.js";

function describe(route) {
  if (route.reason) return route.reason;
  if (route.change) return route.removed.length ? "Changing this choice disconnects other passives." : "Change choice · No additional cost";
  const prefix = route.refund ? "Allocated · Refund " : "Allocate ";
  const cost = route.cost === 1 ? "1 point" : `${route.cost} points`;
  return `${route.set ? `Set ${route.set} · ` : ""}${prefix}${cost} · ${route.used}\u00a0/\u00a0${route.limit} → ${route.after}\u00a0/\u00a0${route.limit}`;
}

function actionLabel(route) {
  if (route.change) return route.removed.length ? "Review change" : "Change choice";
  if (!route.refund) return route.via ? "Allocate" : "Allocate path";
  if (route.reassigned.length || route.cleared?.length) return "Review refund";
  return route.ids.length > 1 ? `Review refund (${route.ids.length})` : "Refund";
}

function showDialog(dialog) {
  dialog.dispatchEvent(new CustomEvent("dialog:open"));
}

function neighbours(node, map) {
  return [...new Set(node.links.map((link) => socketVariant(link, map.nodes, map.marks)))];
}

// Prefer a connected passive in the forward 90° cone. At the end of a
// branch, continue across the gap to a nearby socket in the same point pool.
function nextPassive(node, map, direction) {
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
  for (const link of neighbours(node, map)) consider(link);
  if (!best) {
    for (const hit of map.visible) consider(hit.node);
  }
  return best;
}

export function details(editor) {
  const { map, tree, $, on } = editor;
  const panel = $("node-panel");
  const hover = $("hover");
  const action = $("node-action");
  const travel = bindTravel(editor, refresh);
  const camera = map.camera;
  const home = tree.character.start;
  const shown = (key) => nodeAt(tree, key, map.ascendancy);
  let returnTo;
  let previousCamera;
  let selected;
  let pendingRefund;
  let choicePlan;
  let picks = {};
  let sheetSize;
  let panelSize;
  let focusPanel;
  const viewStart = () => (map.ascendancy && camera.ascendancyCentered ? tree.starts.get(map.ascendancy) : home);
  let keyboardKey = viewStart();

  function rememberCamera() {
    previousCamera ??= camera.view();
  }

  function restoreCamera() {
    if (!previousCamera) return;
    camera.restore(previousCamera);
    previousCamera = null;
  }

  function arrivesFromRight(node, route) {
    const key = route.refund ? node.links.find((n) => map.active.has(n.key) && !route.ids.includes(n.key))?.key : route.previous;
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
    if (!transient && !sheet) {
      if (panelSize && (panelSize.width !== w || panelSize.height !== h)) {
        reveal(node, false);
        focusPanel = true;
      }
      panelSize = { height: h, width: w };
    }
    if (!transient && !sheet && sheetSize) {
      // Leaving the details sheet should keep a temporary branch visible
      // and reserve the build's original view for when the preview closes.
      if (map.ascendancy !== editor.plan.ascendancy) camera.centerAscendancy();
      else if (previousCamera) camera.restore(previousCamera);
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
      panelSize = null;
      rememberCamera();
      element.style.left = "";
      element.style.top = "";
      element.removeAttribute("data-side");
      const search = $("tree-search");
      const top = search.offsetTop + search.offsetHeight;
      const bottom = element.offsetTop;
      const size = [top, bottom, w, h].join("/");
      if (focusPanel || sheetSize !== size) {
        // A short landscape viewport can leave less than a keystone's
        // diameter between the search field and the sheet.
        const margin = radius + 6;
        if (p.y + margin > bottom || p.y - margin < top || p.x < margin || p.x > w - margin) {
          const room = (bottom - top) / 2 - 6;
          if (room > 0 && room < radius) camera.scale = Math.max(camera.minScale, room / nodeRadius(node, 1));
          camera.focus(node, w * 0.42, (top + bottom) / 2);
        }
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
      place(hover, shown(map.hover), true);
    }
  }

  function hint(node, reason) {
    if (selected) node = null;
    if (map.hover === node?.key) return;
    map.hover = node?.key;
    map.canvas.toggleAttribute("data-hover", !!node);
    hover.hidden = !node;
    if (node) {
      const current = chosen(node, travel.choice(node));
      const lines = reason ? [element("p", reason)] : current.effects.map((effect) => effectLine(effect));
      if (!reason && current.options && current === node) lines.push(element("p", `Choose 1 of ${node.options.size} effects`));
      const anchor = map.entwined?.via(node);
      if (!reason && anchor) lines.push(element("p", `Entwined Realities · ${anchor.name}`));
      hover.replaceChildren(element("strong", node.name), ...lines);
      if (!reason) hover.append(element("small", "Alt-click to pin details"));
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
        button.dataset.gameTip = passiveTip(node, travel.choice(node));
        li.append(button);
        return li;
      }),
    );
  }

  // A repeated grant can have a different follow-up on each choice.
  // Show the common effects once, and keep each variant on its own card.
  function sharedEffects(node) {
    if (!node.options) return node.effects;
    const choices = [...node.options.values()];
    return node.effects.filter(
      (effect) =>
        !effect.skill ||
        !choices.some((opt) => opt.effects.some((other) => other.text === effect.text && other.skillText !== effect.skillText)),
    );
  }

  function showChoices(route, subject, shared) {
    const section = $("node-choices");
    // A route may be blocked or show a hypothetical switch to the other
    // child. Inspection always uses the socket and the actual saved choice.
    const editing = !editor.readOnly && !!route.choices?.length;
    const groups = editing ? route.choices : selected.options ? [selected] : [];
    section.hidden = !groups.length;
    section.replaceChildren();
    for (const node of groups) {
      const current = editor.plan.allocated[node.key];
      const pick = editing ? (route.picks[node.key] ?? current) : current;
      const group = document.createElement("div");
      group.setAttribute("role", "group");
      group.setAttribute("aria-label", node.name);
      const heading = editing ? "Choose one effect" : "Available effects";
      const title = element("strong", node === (selected.parent ?? selected) ? heading : node.name);
      if (title.textContent === node.name) title.dataset.gameTip = passiveTip(node, pick);
      group.append(title);
      for (const opt of node.options.values()) {
        const card = document.createElement("div");
        card.className = "option";
        if (editing) {
          const button = document.createElement("button");
          const first = opt.effects[0];
          button.type = "button";
          button.className = "pick";
          button.setAttribute("aria-label", opt.child ? opt.name : first.skill || first.text);
          button.setAttribute("aria-pressed", String(pick === opt.key));
          button.id = `option-${node.key}-${opt.key}`;
          button.dataset.gameTip = passiveTip(node, opt.key);
          button.addEventListener("click", () => {
            picks[node.key] = opt.key;
            refresh();
            $(button.id).focus({ preventScroll: true });
          });
          card.append(button);
        }
        // Keep links and skill disclosures separate from the selection
        // button. Show every trade-off before the player makes a choice.
        const content = document.createElement("div");
        if (opt.key === current) {
          card.setAttribute("aria-current", "true");
          content.append(element("small", "Allocated"));
        }
        if (opt.child) {
          const label = element("strong", opt.name);
          label.dataset.gameTip = passiveTip(opt);
          content.append(label);
        }
        const effects = node === subject ? chosen(node, opt.key).effects : opt.effects;
        for (const effect of effects) {
          if (node !== subject || !shared.some((line) => line.text === effect.text)) content.append(effectLine(effect, tree));
        }
        card.append(content);
        group.append(card);
      }
      section.append(group);
    }
  }

  function refresh() {
    if (!selected) {
      travel.render();
      return hint(null);
    }
    const { plan } = editor;
    if (choicePlan !== plan) {
      choicePlan = plan;
      picks = {};
    }
    const route = preview(tree, plan, selected.key, map.ascendancy, { choices: picks, set: editor.set });
    map.route = editor.readOnly ? { ids: [], refund: false } : route;
    const travelPrompt = travel.render(selected, route);
    const asc = tree.ascendancies.get(selected.ascendancyId);
    const subject = !editor.readOnly && selected.parent && route.choices?.length ? selected.parent : selected;
    $("node-type").textContent = asc && asc.id !== plan.ascendancy ? `${asc.name} · Preview` : nodeType(subject);
    $("node-name").textContent = subject.name;
    const value = map.nodes?.[selected.key];
    const display = subject.isGenericAttribute ? chosen(subject, travel.choice(subject)) : subject;
    const shared = sharedEffects(display);
    $("node-effects").replaceChildren(...shared.map((effect) => effectLine(effect, tree)));
    showChoices(route, subject, shared);
    $("node-state").textContent = travelPrompt
      ? (route.set ? `Set ${route.set} · ` : "") + travelPrompt
      : describe(route) + (route.unresolved && !route.reason ? " · Choose an effect first." : "");
    action.disabled = !!route.unresolved;
    if (editor.readOnly) {
      const attribute = selected.isGenericAttribute && attributes.includes(value) ? ` · ${value.toUpperCase()}` : "";
      const state = map.active.has(selected.key) ? `Allocated${attribute}` : "Unallocated";
      $("node-state").textContent = `${state} · ${editor.shared ? "Read-only build" : "Preview only"}`;
    }
    const anchor = route.via ?? (value && map.entwined?.via(selected)?.name);
    if (anchor) $("node-state").textContent += ` · Entwined Realities · ${anchor}`;
    action.hidden = !!route.reason || !!editor.readOnly;
    action.className = travelPrompt ? "btn block" : "btn primary block";
    action.textContent = actionLabel(route);
    linkedNodes("requirements", route.requirements || []);
    $("requirements").open = !!route.requirements?.length;
    linkedNodes("variants", selected.variants?.filter((n) => n !== selected) || []);
    linkedNodes("neighbours", neighbours(selected, map));
    const travelEffect = subject.isGenericAttribute ? ` ${display.stats[0]}.` : "";
    editor.announce(`${selected.name}.${travelEffect} ${$("node-state").textContent}`);
    reposition();
    map.draw();
  }

  function dismiss(restore = true) {
    if (!selected) return;
    selected = null;
    map.selected = null;
    map.focus = null;
    map.route = null;
    map.showAscendancy(editor.plan.ascendancy);
    const focused = shown(keyboardKey);
    if (focused.ascendancyId && focused.ascendancyId !== map.ascendancy) keyboardKey = home;
    panel.hidden = true;
    $("node-tip").hidden = true;
    restoreCamera();
    sheetSize = null;
    panelSize = null;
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
    picks = {};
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
    const plan = applyRoute(tree, editor.plan, route, travel.value());
    if (!editor.change(plan, { closeDetails: true })) return;
    if (route.change) return editor.announce("Choice updated.");
    const count = route.ids.length;
    const verb = route.refund ? "Refunded" : "Allocated";
    editor.announce(`${verb} ${count} ${count === 1 ? "node" : "nodes"}. ${route.after} of ${route.limit} points used.`);
  }

  function act(node, route) {
    if (editor.readOnly) return;
    if (route.reason) {
      if (!node.ascendancyId || node.ascendancyId === map.ascendancy) hint(node, route.reason);
      editor.announce(route.reason);
      return;
    }
    const { ids } = route;
    if (route.unresolved) return select(node);
    const count = route.reassigned?.length;
    if (count || route.cleared?.length || (route.refund && ids.length > 1) || (route.change && ids.length)) {
      $("confirm-refund").textContent = count ? "Refund and switch" : route.change ? "Change and refund" : "Refund branch";
      const single = route.refund && ids.length === 1;
      $("refund-title").textContent = single ? `Refund ${node.name}?` : "Refund branch?";
      const summary = [];
      if (route.change) summary.push("Changing this choice will also refund these passives.");
      else if (!single)
        summary.push(`This will refund ${node.name} and ${ids.length - 1} dependent ${ids.length === 2 ? "node." : "nodes."}`);
      if (count) {
        const subject = count === 1 ? "1 travel node" : `${count} travel nodes`;
        summary.push(`${subject} will stay allocated and switch to ${tree.defaultAttribute.toUpperCase()}.`);
      }
      const rows = single
        ? []
        : route.removed.map(({ key, set }) => {
            const passive = shown(key);
            const value = set ? editor.plan.sets[set][key] : editor.plan.allocated[key];
            const item = element("li", (set ? `Set ${set} · ` : "") + passive.name);
            item.dataset.gameTip = passiveTip(passive, value);
            return item;
          });
      if (route.cleared?.length) {
        summary.push("Losing weapon set III will clear these gear targets. You can undo this change.");
        for (const slot of route.cleared) {
          rows.push(element("li", `${slotNames[slot]} · ${itemName(tree.equipment.items.get(editor.plan.gear[slot].item))}`));
        }
      }
      $("refund-summary").textContent = summary.join(" ");
      const switches = new Map();
      for (const { set, value } of route.reassigned) {
        const effect = (set ? `Set ${set} · ` : "") + tree.travel.get(value).text;
        switches.set(effect, (switches.get(effect) ?? 0) + 1);
      }
      for (const [effect, n] of switches) rows.push(element("li", `${effect} × ${n}`));
      $("refund-nodes").replaceChildren(...rows);
      pendingRefund = { plan: editor.plan, route };
      showDialog($("refund"));
    } else commit(route);
  }

  // Only a deliberate canvas click can spend points. Search, keyboard
  // inspection, touch and preview maps keep their inspect-first behaviour.
  function pick(node, { pin, quick, touch } = {}) {
    if (!node) return dismiss(false);
    if (pin) return selected?.key === node.key ? dismiss() : select(node);
    if (editor.readOnly || (touch && !quick)) return select(node);
    if (!quick && ((node.isGenericAttribute && map.nodes[node.key]) || node.options || node.parent)) return select(node);
    const route = preview(tree, editor.plan, node.key, node.ascendancyId, { set: editor.set });
    if (route.unresolved || route.change || (!route.refund && route.choices?.length) || (!quick && route.reason)) return select(node);
    dismiss(false);
    hint(null);
    map.focus = null;
    if (!node.ascendancyId || node.ascendancyId === map.ascendancy) keyboardKey = node.key;
    act(node, route);
  }

  on("node-panel", "click", (event) => {
    const term = event.target.dataset.reference;
    if (term) editor.search.reference(term, event.target.textContent);
  });
  $("node-panel").addEventListener("toggle", reposition, { capture: true, signal: editor.signal });
  on("node-action", "click", () => {
    if (selected && map.route) act(selected, map.route);
  });
  on("confirm-refund", "click", () => {
    if (!dialogInteractive($("refund"))) return;
    const pending = pendingRefund;
    pendingRefund = null;
    $("refund").dispatchEvent(new CustomEvent("dialog:close"));
    if (pending?.plan === editor.plan) commit(pending.route);
  });
  on("refund", "close", () => {
    if (!$("refund").open) pendingRefund = null;
  });
  for (const id of ["neighbours", "variants", "requirements"]) {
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
      const visibleSocket = (node) => socketVariant(node, map.nodes, map.marks);
      let target = map.selected ? shown(map.selected) : visibleSocket(shown(keyboardKey));
      if ((target.ascendancyId && target.ascendancyId !== map.ascendancy) || !inside(camera.position(target))) {
        // The restored branch and camera are current before the next paint
        // refreshes map.visible. Returning focus should never move the view.
        const nodes = map.layer.sockets
          .map(visibleSocket)
          .filter((node) => (!node.referenceOnly || map.marks?.has(node.key)) && inside(camera.position(node)));
        const distance = (node) => Math.hypot(node.x - camera.x, node.y - camera.y);
        nodes.sort((a, b) => distance(a) - distance(b));
        target = nodes.find((node) => map.active.has(node.key)) || nodes[0];
      }
      if (target) keyboardKey = target.key;
      if ((fromSearch && map.marks) || !target) {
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
    if (selected && e.key.startsWith("Arrow")) dismiss(false);
    const target = map.selected ?? map.hover ?? map.focus;
    if (e.key === "Enter") {
      e.preventDefault();
      if (target) select(shown(target));
      else editor.announce("Use the arrow keys to focus a passive.");
    } else if (["+", "=", "-"].includes(e.key)) {
      e.preventDefault();
      camera.zoom(e.key === "-" ? 0.8 : 1.25);
      map.draw();
    } else if (e.key.startsWith("Arrow")) {
      e.preventDefault();
      const next = nextPassive(shown(target ?? keyboardKey), map, e.key);
      if (!next) return;
      map.focus = next.key;
      keyboardKey = next.key;
      camera.focus(next);
      hint(next);
      const current = chosen(next, travel.choice(next));
      editor.announce(`${current.name}. ${current.stats.join(". ")}`);
      map.draw();
    }
  });
  return { dismiss, goTo, hint, pick, refresh, reposition, select, visible: () => !!selected };
}
