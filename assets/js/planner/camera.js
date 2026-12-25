import { medallionBounds } from "./medallion.js";

export function clamp(value, min, max) {
  return Math.min(max, Math.max(min, value));
}

export class Camera {
  x = 0;
  y = 0;
  scale = 0.24;
  width = 0;
  height = 0;
  minScale = 0;

  constructor(nodes) {
    if (!nodes) return;
    let left = Infinity,
      top = Infinity,
      right = -Infinity,
      bottom = -Infinity;
    for (const n of nodes) {
      if (n.isMastery || n.ascendancyId) continue;
      left = Math.min(left, n.x);
      right = Math.max(right, n.x);
      top = Math.min(top, n.y);
      bottom = Math.max(bottom, n.y);
    }
    this.bounds = { height: bottom - top, width: right - left, x: (left + right) / 2, y: (top + bottom) / 2 };
  }

  resize(width, height) {
    const view = this.view();
    this.width = width;
    this.height = height;
    if (!this.bounds || !width || !height) return;
    // Leave room for the search field and milestone controls above and below
    // the outside edge of the tree. Phone layouts are limited by width.
    const availableWidth = width - Math.min(48, width * 0.08);
    const availableHeight = height - Math.min(144, height * 0.22);
    this.minScale = Math.min(availableWidth / this.bounds.width, availableHeight / this.bounds.height, 0.75);
    this.restore(view);
  }

  // An overview or centered medallion should still fit if the map was
  // resized while the player was looking at a different tree.
  view() {
    return { centered: this.ascendancyCentered, overview: this.scale === this.minScale, scale: this.scale, x: this.x, y: this.y };
  }

  restore({ centered, overview, scale, x, y }) {
    this.x = x;
    this.y = y;
    this.scale = overview ? this.minScale : centered ? this.ascendancyScale : scale;
    this.constrain();
  }

  constrain() {
    if (!this.minScale) return;
    this.scale = Math.max(this.minScale, this.scale);
    // Ease the camera back inside the map as the last zoom steps reveal
    // the whole tree, even when zooming out over a distant cluster.
    const drift = this.scale / this.minScale - 1;
    if (drift >= 1) return;
    const { x, y, width, height } = this.bounds;
    this.x = x + clamp(this.x - x, -width * drift, width * drift);
    this.y = y + clamp(this.y - y, -height * drift, height * drift);
  }

  position(node) {
    return { x: (node.x - this.x) * this.scale + this.width / 2, y: (node.y - this.y) * this.scale + this.height / 2 };
  }

  pan(x, y) {
    this.x -= x / this.scale;
    this.y -= y / this.scale;
    this.constrain();
  }

  zoom(factor, x = this.width / 2, y = this.height / 2) {
    const next = clamp(this.scale * factor, this.minScale, 0.75);
    this.x += (x - this.width / 2) * (1 / this.scale - 1 / next);
    this.y += (y - this.height / 2) * (1 / this.scale - 1 / next);
    this.scale = next;
    this.constrain();
  }

  frame(nodes) {
    const xs = nodes.map((n) => n.x);
    const ys = nodes.map((n) => n.y);
    this.x = (Math.min(...xs) + Math.max(...xs)) / 2;
    this.y = (Math.min(...ys) + Math.max(...ys)) / 2;
    this.scale = clamp(
      Math.min((this.width - 130) / (Math.max(...xs) - Math.min(...xs)), (this.height - 170) / (Math.max(...ys) - Math.min(...ys))),
      this.minScale,
      0.25,
    );
    this.constrain();
  }

  focus(node, x = this.width / 2, y = this.height / 2) {
    this.x = node.x - (x - this.width / 2) / this.scale;
    this.y = node.y - (y - this.height / 2) / this.scale;
    this.constrain();
  }

  get ascendancyScale() {
    // Fit the engraved ring and its six starting points between the controls.
    const horizontal = (this.width / 2 - 8) / medallionBounds.x;
    const vertical = (this.height / 2 - 66) / medallionBounds.y;
    return clamp(Math.min(horizontal, vertical), this.minScale, 0.4);
  }

  get ascendancyCentered() {
    return this.x === 0 && this.y === 0 && this.scale === this.ascendancyScale;
  }

  centerAscendancy() {
    this.scale = this.ascendancyScale;
    this.focus({ x: 0, y: 0 });
  }
}

// A second pointer permanently cancels tap recognition for the gesture,
// including after one finger lifts.
export class Gesture {
  active = new Map();
  start(id, point) {
    this.active.set(id, point);
    this.origin = this.active.size === 1 ? point : null;
  }
  move(id, point, camera) {
    const prev = this.active.get(id);
    if (!prev) return false;
    this.active.set(id, point);
    if (this.active.size === 1) {
      if (this.origin && Math.hypot(point.x - this.origin.x, point.y - this.origin.y) < 5) return false;
      const start = this.origin || prev;
      this.origin = null;
      camera.pan(point.x - start.x, point.y - start.y);
    } else if (this.active.size === 2) {
      const other = Array.from(this.active.values()).find((p) => p !== point);
      const before = Math.hypot(prev.x - other.x, prev.y - other.y);
      const after = Math.hypot(point.x - other.x, point.y - other.y);
      if (before > 0 && after > 0) camera.zoom(after / before, (other.x + prev.x) / 2, (other.y + prev.y) / 2);
      camera.pan((point.x - prev.x) / 2, (point.y - prev.y) / 2);
    }
    return true;
  }
  end(id, point) {
    const tap = Boolean(this.active.delete(id) && this.origin && point && Math.hypot(point.x - this.origin.x, point.y - this.origin.y) < 5);
    this.origin = null;
    return tap;
  }
}
