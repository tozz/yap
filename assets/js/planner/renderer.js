import { access, allocations, socketVariant } from "./allocations.js";
import { Camera, Gesture } from "./camera.js";
import { illustrationPath, paintMedallion, paintStart, paintStarterRim, rosettePath } from "./medallion.js";
import { branchScale, roots, visibleTree } from "./tree.js";

const gems = {
  damage: "gem-damage",
  defences: "gem-defences",
  dex: "gem-dexterity",
  efficiency: "gem-efficiency",
  int: "gem-intelligence",
  str: "gem-strength",
};

const palette = [
  "path-idle",
  "path-allocated",
  "path-core",
  "path-preview",
  "path-glow",
  "map-ground",
  "clear",
  "scrim",
  "map-shade",
  "medallion-recess",
  "medallion-metal",
  "medallion-relief",
  "medallion-edge",
  "medallion-inlay",
  "node-rim",
  "node-idle-dot",
  "node-selected",
  "text-muted",
  "route-removed",
  "route-added",
  ...Object.values(gems),
  "entwined-area",
  "entwined-edge",
  "border",
];

export function radius(node, scale) {
  // Outer radii in tree coordinates, including the metal stroke. The
  // tightest distinct pairs are 101 (small), 117 (mixed) and 163 (notable).
  const unit = node.ascendancyId ? scale * branchScale : scale;
  if (node.classStartIndex) return 40 * unit;
  if (node.isAscendancyStart) return 36 * unit;
  if (node.isKeystone) return 105 * unit;
  return (node.isNotable ? 66 : 42) * unit;
}

function arc(ctx, x, y, r, color, width = 0) {
  ctx.beginPath();
  ctx.arc(x, y, r, 0, Math.PI * 2);
  if (width) {
    ctx.strokeStyle = color;
    ctx.lineWidth = width;
    ctx.stroke();
  } else {
    ctx.fillStyle = color;
    ctx.fill();
  }
}

function metal(ctx, hit, rim, highlight, shade) {
  const { x, y, r } = hit;
  const edge = ctx.createLinearGradient(x - r * 0.35, y - r, x + r * 0.35, y + r);
  edge.addColorStop(0, highlight);
  edge.addColorStop(0.33, rim);
  edge.addColorStop(0.76, shade);
  edge.addColorStop(1, rim);
  return edge;
}

function paintPath(ctx, camera, edges, path, weight, glow) {
  if (!edges.length) return;
  ctx.beginPath();
  for (const edge of edges) edgeLine(ctx, camera, edge);
  ctx.shadowColor = path.glow;
  ctx.shadowBlur = glow;
  ctx.lineWidth = Math.max(1.1, weight * 0.85 + Math.min(1.35, camera.scale * 18));
  ctx.strokeStyle = path.rim;
  ctx.stroke();
  ctx.shadowBlur = 0;
  ctx.lineWidth = weight * 0.6;
  ctx.strokeStyle = path.core;
  ctx.stroke();
}

function edgeLine(ctx, camera, edge) {
  const a = camera.position(edge.from);
  ctx.moveTo(a.x, a.y);
  if (edge.center) {
    const [x, y] = edge.center;
    const c = camera.position({ x, y });
    ctx.arc(c.x, c.y, edge.radius * camera.scale, edge.start, edge.end, edge.counterclockwise);
  } else {
    const b = camera.position(edge.to);
    ctx.lineTo(b.x, b.y);
  }
}

const detailedTapScale = 0.4;

export class Renderer {
  gesture = new Gesture();
  marks = null;
  images = {};
  visible = [];
  active = new Set();

  constructor(canvas, tree, plan, callbacks, signal, portrait) {
    this.canvas = canvas;
    this.ctx = canvas.getContext("2d");
    this.tree = tree;
    this.camera = new Camera(tree.sockets);
    this.events = callbacks;
    this.portrait = portrait;
    this.signal = signal;
    portrait.addEventListener("load", () => this.draw(), { signal });
    document.fonts.addEventListener("loadingdone", () => this.draw(), { signal });
    this.update(plan);
    const { camera } = this;
    const resize = () => {
      if (!canvas.clientWidth || !canvas.clientHeight) return;
      const dpr = window.devicePixelRatio || 1;
      const previousWidth = camera.width;
      camera.resize(canvas.clientWidth, canvas.clientHeight);
      canvas.width = Math.round(camera.width * dpr);
      canvas.height = Math.round(camera.height * dpr);
      this.ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
      if (previousWidth && previousWidth !== camera.width) this.events.resized?.();
      this.draw();
    };
    resize();
    const observer = new ResizeObserver(resize);
    observer.observe(canvas);
    this.bind(signal);
    this.recenter();
    const sources = [
      ["skills", `/trees/${tree.revision}/skills.webp`],
      ["clasp", "/images/yap/clasp.webp"],
    ];
    for (const { startClass, ring } of tree.gates) {
      if (ring && startClass) sources.push([startClass, rosettePath(startClass)]);
    }
    for (const [name, url] of sources) {
      const img = new Image();
      img.onload = () => {
        if (signal.aborted) return;
        this.images[name] = img;
        this.draw();
      };
      img.src = url;
    }
    signal.addEventListener("abort", () => {
      observer.disconnect();
      cancelAnimationFrame(this.frame);
    });
  }

  update(plan, set) {
    // A view change can replace a read-only milestone with the editable
    // tree while the pointer is still held over the very same socket.
    this.press = null;
    if (this.plan?.ascendancy !== plan.ascendancy) this.showAscendancy(plan.ascendancy);
    this.plan = plan;
    this.set = set;
    this.weapon = new Set(Object.keys(plan.sets?.[set] ?? {}));
    this.nodes = allocations(plan, set);
    const rule = this.tree.choices?.entwined;
    this.entwined = rule && plan.allocated[rule.key] ? access(this.tree, plan, set) : null;
    this.active = new Set([...roots(this.tree, plan), ...Object.keys(this.nodes)]);
    for (const [key, value] of Object.entries(this.nodes)) {
      const node = this.tree.nodes.get(key);
      if (node.options?.get(value)?.child) {
        this.active.add(value);
        if (this.weapon.has(key)) this.weapon.add(value);
      }
    }
    this.draw();
  }

  showAscendancy(id) {
    if (id === this.ascendancy) return;
    this.press = null;
    this.ascendancy = id;
    this.layer = visibleTree(this.tree, id);
    this.visible = [];
    this.illustration = null;
    const asc = this.tree.ascendancies.get(id);
    if (asc) {
      const image = new Image();
      this.illustration = image;
      image.onload = () => {
        if (!this.signal.aborted && image === this.illustration) this.draw();
      };
      image.src = illustrationPath(asc);
    }
    this.draw();
  }

  recenter() {
    const nodes = Array.from(this.active, (key) => this.tree.nodes.get(key));
    const { camera } = this;
    if (nodes.every((node) => node.classStartIndex || node.ascendancyId)) {
      this.goTo(this.tree.starts.get(this.plan.ascendancy));
    } else {
      camera.frame(nodes);
      this.draw();
    }
  }

  goTo(key) {
    const node = this.tree.nodes.get(key);
    const { camera } = this;
    if (node.isAscendancyStart) camera.centerAscendancy();
    else {
      camera.scale = 0.237;
      camera.focus(node);
      if (node.classStartIndex) camera.pan(-node.x * 0.06, -node.y * 0.06);
    }
    this.draw();
  }

  draw() {
    if (this.frame) return;
    this.frame = requestAnimationFrame(() => {
      this.frame = null;
      this.paint();
      this.events.reposition();
    });
  }

  paint() {
    const { ctx, camera, layer, active, selected, route, marks, comparison } = this;
    const inspecting = selected ?? this.hover ?? this.focus;
    const style = getComputedStyle(this.canvas);
    const colors = Object.fromEntries(palette.map((name) => [name, style.getPropertyValue(`--color-${name}`).trim()]));
    const shared = {
      core: colors["path-core"],
      dot: colors["path-core"],
      glow: colors["path-glow"],
      rim: colors["path-allocated"],
      shade: colors["node-rim"],
    };
    const accent = this.set && style.getPropertyValue(`--color-weapon-${this.set}`).trim();
    const weapon = this.set && {
      core: style.getPropertyValue(`--color-weapon-${this.set}-core`).trim(),
      dot: accent,
      glow: style.getPropertyValue(`--color-weapon-${this.set}-glow`).trim(),
      rim: accent,
      shade: accent,
    };
    const { width: w, height: h, scale } = camera;
    ctx.clearRect(0, 0, w, h);
    if (this.entwined) {
      const size = this.tree.choices.entwined.radius * scale;
      for (const anchor of this.entwined.anchors) {
        const { x, y } = camera.position(anchor);
        arc(ctx, x, y, size, colors["entwined-area"]);
        arc(ctx, x, y, size, colors["entwined-edge"], 1.25);
      }
      const candidate = this.tree.nodes.get(inspecting);
      if (!this.set && candidate?.isKeystone && !active.has(candidate.key)) {
        const { x, y } = camera.position(candidate);
        ctx.setLineDash([5, 5]);
        arc(ctx, x, y, size, colors["entwined-edge"], 1.25);
        ctx.setLineDash([]);
      }
    }
    if (this.portrait) paintMedallion(this, colors);
    const visible = [];
    for (const socket of layer.sockets) {
      // Disconnected campaign rewards and item sockets are stored around
      // the portrait. Only reveal these references for a matching search.
      if (socket.referenceOnly && socket.key !== selected && !marks?.has(socket.key)) continue;
      const { x, y } = camera.position(socket);
      const margin = socket.classStartIndex ? 355 * scale : 180;
      if (x < -margin || y < -margin || x > w + margin || y > h + margin) continue;
      let node = socket.variants?.find((n) => n.key === inspecting) ?? socketVariant(socket, this.nodes, marks);
      // Several Warband passives occupy a single slot. Keep an actual
      // allocation visible, otherwise show the variant marked in Explore.
      if (comparison && socket.variants && !active.has(node.key) && node.key !== selected) {
        node =
          socket.variants.find((n) => comparison.required.has(n.key)) ??
          socket.variants.find((n) => comparison.removed.has(n.key) || comparison.excluded.has(n.key)) ??
          node;
      }
      const match = marks?.has(node.searchKey ?? node.key) || socket.variants?.some((n) => marks?.has(n.key));
      visible.push({ match, node, r: radius(node, scale), x, y });
    }
    this.visible = visible;
    const affected = new Set(route?.ids);
    // Refunds mark the affected sockets, including isolated purchases.
    // Only a new allocation can propose connections between them.
    const proposed = new Set(route?.refund || route?.change ? [] : affected);
    for (const key of route?.connections ?? []) proposed.add(key);
    if (route?.from) proposed.add(route.from);
    const allocated = [],
      specialized = [],
      added = [],
      removed = [],
      branches = [],
      preview = [];
    // Both endpoints can be offscreen in a narrow map. Keep any path crossing
    // the viewport, with a little room outside for stroke and glow.
    const halfWidth = (w / 2 + 16) / scale;
    const halfHeight = (h / 2 + 16) / scale;
    const left = camera.x - halfWidth;
    const right = camera.x + halfWidth;
    const top = camera.y - halfHeight;
    const bottom = camera.y + halfHeight;
    // An edge ends at the canonical socket. Only the real allocated
    // variant belongs in active, which also powers inspection and totals.
    const connected = (node, keys) => keys.has(node.key) || node.variants?.some((variant) => keys.has(variant.key));
    const wired = this.entwined?.connected ?? active;
    ctx.beginPath();
    for (const edge of layer.edges) {
      if (edge.right < left || edge.left > right || edge.bottom < top || edge.top > bottom) continue;
      const a = edge.from.key,
        b = edge.to.key;
      if (connected(edge.from, wired) && connected(edge.to, wired)) {
        // The link from Shared into a weapon branch also belongs to that set.
        if (weapon && (connected(edge.from, this.weapon) || connected(edge.to, this.weapon))) specialized.push(edge);
        else if (comparison && (connected(edge.from, comparison.added) || connected(edge.to, comparison.added))) added.push(edge);
        else allocated.push(edge);
      } else if (comparison && connected(edge.from, comparison.previous) && connected(edge.to, comparison.previous)) {
        removed.push(edge);
      } else if (proposed.has(a) && proposed.has(b)) preview.push(edge);
      else if (edge.from.ascendancyId) branches.push(edge);
      else if (!edge.from.ring && !edge.to.ring) edgeLine(ctx, camera, edge);
    }
    const weight = Math.max(0.55, scale * 9);
    ctx.lineWidth = weight;
    ctx.strokeStyle = colors["path-idle"];
    ctx.globalAlpha = marks ? 0.3 : 0.78;
    ctx.stroke();
    if (branches.length) {
      ctx.beginPath();
      for (const edge of branches) edgeLine(ctx, camera, edge);
      ctx.lineWidth = weight * 1.8;
      ctx.strokeStyle = colors["map-ground"];
      ctx.stroke();
      ctx.lineWidth = weight * 0.7;
      ctx.strokeStyle = colors["node-rim"];
      ctx.stroke();
    }
    ctx.globalAlpha = marks ? 0.34 : 1;
    // Let the rim and halo shrink with the sockets at overview zoom.
    const glow = Math.min(7, scale * 30);
    if (removed.length) {
      ctx.beginPath();
      for (const edge of removed) edgeLine(ctx, camera, edge);
      ctx.lineWidth = Math.max(1.5, weight);
      ctx.setLineDash([4, 3]);
      ctx.strokeStyle = colors["route-removed"];
      ctx.stroke();
      ctx.setLineDash([]);
    }
    if (added.length) {
      const accent = colors["route-added"];
      paintPath(ctx, camera, added, { core: accent, glow: accent, rim: accent }, weight, glow);
    }
    paintPath(ctx, camera, allocated, shared, weight, glow);
    paintPath(ctx, camera, specialized, weapon, weight, glow);
    ctx.beginPath();
    for (const edge of preview) edgeLine(ctx, camera, edge);
    ctx.strokeStyle = colors["path-preview"];
    ctx.lineWidth = weight + 1;
    ctx.setLineDash([6, 5]);
    ctx.stroke();
    ctx.setLineDash([]);

    // Draw the route last so it stays legible at whole-tree zoom.
    for (const pass of [false, true]) {
      for (const hit of visible) {
        const { node, x, y, r, match } = hit;
        if (active.has(node.key) !== pass) continue;
        ctx.globalAlpha = marks && !match ? 0.31 : 1;
        const allocated = pass;
        const onPath = affected.has(node.key);
        if (node.classStartIndex || node.isAscendancyStart) {
          paintStart(ctx, hit, colors, allocated, this.images.clasp);
          continue;
        }
        const path = weapon && this.weapon.has(node.key) ? weapon : shared;
        const rim = allocated ? path.rim : onPath ? colors["path-preview"] : colors["node-rim"];
        // Keep idle dots opaque so the links underneath cannot show through.
        if (r <= 5) {
          const highlighted = match || onPath || node.key === inspecting;
          const dot = allocated ? path.dot : highlighted ? rim : colors["node-idle-dot"];
          arc(ctx, x, y, Math.max(0.55, r), dot);
          continue;
        }
        if (node.isStarter) paintStarterRim(ctx, hit, colors);
        if (allocated) {
          ctx.shadowColor = path.glow;
          ctx.shadowBlur = glow;
        }
        arc(ctx, x, y, r, colors["map-ground"]);
        const edge =
          r > 9 && !onPath
            ? metal(ctx, hit, rim, allocated ? path.core : colors["text-muted"], allocated ? path.shade : colors.border)
            : rim;
        const stroke = Math.max(1, r * 0.115);
        arc(ctx, x, y, r - stroke / 2, edge, stroke);
        ctx.shadowBlur = 0;
        if (onPath && allocated && affected.size > 1) {
          ctx.setLineDash([3, 3]);
          arc(ctx, x, y, r + 3, colors["route-removed"], 1.5);
          ctx.setLineDash([]);
        }
        if (r > 9) arc(ctx, x, y, r * 0.82, allocated ? path.core : colors.border, Math.max(1, r * 0.06));
        if (!this.icon(hit, allocated || match)) {
          arc(ctx, x, y, r * 0.38, rim, Math.max(1, r * 0.1));
          arc(ctx, x, y, r * 0.14, rim);
        }
        if (node.isGenericAttribute && allocated) {
          arc(ctx, x, y, r * 0.53, colors[gems[this.nodes[node.key]]]);
        }
      }
    }

    ctx.globalAlpha = 1;
    for (const { node, x, y, r, match } of visible) {
      if (comparison) {
        const gap = Math.max(1, Math.min(3, r * 0.18));
        if (comparison.added.has(node.key)) {
          arc(ctx, x, y, Math.max(r, 2), colors["route-added"], 2);
        }
        if (comparison.removed.has(node.key)) {
          ctx.setLineDash([3, 2]);
          arc(ctx, x, y, Math.max(r + gap, 4), colors["route-removed"], 2);
          ctx.setLineDash([]);
        }
        if (comparison.excluded.has(node.key)) {
          const reach = Math.max(4, r * 0.8);
          ctx.beginPath();
          ctx.moveTo(x - reach, y - reach);
          ctx.lineTo(x + reach, y + reach);
          ctx.moveTo(x - reach, y + reach);
          ctx.lineTo(x + reach, y - reach);
          ctx.strokeStyle = colors["route-removed"];
          ctx.lineWidth = 2;
          ctx.stroke();
        }
        if (comparison.required.has(node.key)) {
          arc(ctx, x, y, Math.max(r + gap + 3, 6), colors["map-ground"], 4);
          arc(ctx, x, y, Math.max(r + gap + 3, 6), colors["path-preview"], 2.5);
        }
      }
      if (node.key === inspecting) {
        arc(ctx, x, y, r + 4, colors[marks ? "path-core" : "node-selected"], 2);
      } else if (match) {
        // Stay inside half the smallest gap between adjacent rims. Keep a
        // visible target even when the map has collapsed to subpixel dots.
        const stroke = Math.max(1.3, Math.min(2.4, r * 0.23));
        arc(ctx, x, y, Math.max(2, r + scale * 4 - stroke / 2), colors["path-preview"], stroke);
      }
    }
  }

  icon({ x, y, r, node }, bright) {
    const { ctx, images } = this;
    if (!node.sprite || !images.skills) return false;
    const side = r * 1.6;
    ctx.save();
    if (!bright) ctx.globalAlpha *= 0.79;
    ctx.beginPath();
    ctx.arc(x, y, side / 2, 0, Math.PI * 2);
    ctx.clip();
    ctx.drawImage(images.skills, ...node.sprite, x - side / 2, y - side / 2, side, side);
    ctx.restore();
    return true;
  }

  hits(point, touch) {
    const hits = this.visible
      .map((h) => ({ ...h, d: Math.hypot(h.x - point.x, h.y - point.y) }))
      .filter((h) => h.d <= Math.max(h.r + 3, touch ? 22 : 7))
      .sort((a, b) => a.d - b.d);
    if (touch && hits.length > 1 && this.camera.scale >= detailedTapScale) {
      // Enlarged touch targets fill gaps between sockets, never a neighbour's face.
      const direct = hits.filter((h) => h.d <= h.r);
      if (direct.length) return direct;
    }
    return hits;
  }

  bind(signal) {
    const { gesture, camera, canvas, events } = this;
    const on = (type, fn) => canvas.addEventListener(type, fn, { passive: false, signal });
    function position(event) {
      const rect = canvas.getBoundingClientRect();
      return { x: event.clientX - rect.left, y: event.clientY - rect.top };
    }
    const target = (point, touch) => {
      const hits = this.hits(point, touch);
      if (hits.length > 1 && hits[1].d - hits[0].d < 8 && camera.scale < detailedTapScale) return "zoom";
      return hits[0]?.node;
    };
    on("wheel", (e) => {
      if (e.metaKey) return;
      this.press = null;
      e.preventDefault();
      const p = position(e);
      const delta = e.deltaMode === 1 ? e.deltaY * 16 : e.deltaY;
      camera.zoom(Math.exp(-delta * (e.ctrlKey ? 0.009 : 0.0016)), p.x, p.y);
      events.hover(null);
      this.draw();
    });
    // macOS can report Control-click as a secondary button press.
    on("contextmenu", (e) => {
      if (e.ctrlKey) e.preventDefault();
    });
    on("pointerdown", (e) => {
      if (e.button !== 0 && !(e.button === 2 && e.ctrlKey)) return;
      const p = position(e);
      const touch = e.pointerType === "touch";
      this.press = { pin: e.altKey, quick: e.ctrlKey || e.metaKey, target: target(p, touch), touch };
      canvas.setPointerCapture(e.pointerId);
      gesture.start(e.pointerId, p);
      events.hover(null);
    });
    on("pointermove", (e) => {
      const p = position(e);
      if (gesture.active.size) {
        if (gesture.move(e.pointerId, p, camera)) this.draw();
      } else if (e.pointerType === "mouse" || e.pointerType === "pen") {
        events.hover(this.hits(p, false)[0]?.node || null);
      }
    });
    on("pointerleave", () => events.hover(null));
    on("lostpointercapture", (e) => gesture.end(e.pointerId));
    on("pointercancel", (e) => gesture.end(e.pointerId));
    on("pointerup", (e) => {
      const p = position(e);
      const press = this.press;
      this.press = null;
      if (!gesture.end(e.pointerId, p) || !press) return;
      const node = target(p, press.touch);
      if (node !== press.target) return;
      if (!node) events.select(null);
      else if (node === "zoom") {
        camera.zoom(2.5, p.x, p.y);
        this.draw();
      } else {
        // Keep the modifier from pointer-down if released before the button.
        events.select(node, {
          pin: press.pin || e.altKey,
          quick: press.quick || e.ctrlKey || e.metaKey,
          touch: press.touch,
        });
      }
    });
  }
}
