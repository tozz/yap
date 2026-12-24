import assert from "node:assert/strict";
import { test } from "node:test";
import { Camera, Gesture } from "./camera.js";
import { medallionBounds } from "./medallion.js";

test("zooming out fits the main tree without reserving space for off-map ascendancy layouts", () => {
  const sockets = [
    { x: 12000, y: -9000 },
    { x: -18000, y: 12000 },
    { x: 7500, y: -16000 },
  ];
  const camera = new Camera([...sockets, { isMastery: true, x: 90000, y: 60000 }, { ascendancyId: "Ranger1", x: 40000, y: -26000 }]);
  camera.resize(1300, 880);
  camera.focus(sockets[0]);
  camera.zoom(0.001, 50, 650);
  assert.equal(camera.scale, (880 - 144) / 28000);
  for (const [width, height] of [
    [390, 788],
    [1300, 880],
    [960, 660],
  ]) {
    camera.resize(width, height);
    const min = camera.scale;
    camera.zoom(0.1, 0, 0);
    camera.pan(100, 300);
    assert.equal(camera.scale, min);
    assert.deepEqual(camera.position({ x: -3000, y: -2000 }), { x: width / 2, y: height / 2 });
    for (const s of sockets) {
      const { x, y } = camera.position(s);
      assert.ok(x > 10 && x < width - 10 && y > 65 && y < height - 65);
    }
    if (width === 390) assert.equal(min, (390 - 390 * 0.08) / 30000);
  }
  camera.zoom(1.3);
  assert.ok(camera.scale > camera.minScale);
});

test("jumping to an ascendancy fits the whole medallion between map controls", () => {
  const camera = new Camera([
    { x: -12000, y: -12000 },
    { x: 12000, y: 12000 },
  ]);
  camera.resize(1240, 770);
  camera.pan(80, 200);
  camera.centerAscendancy();
  for (const [width, height] of [
    [390, 790],
    [960, 660],
    [1370, 880],
    [900, 480],
  ]) {
    camera.resize(width, height);
    assert.deepEqual(camera.position({ x: 0, y: 0 }), { x: width / 2, y: height / 2 });
    const corner = camera.position(medallionBounds);
    assert.ok(corner.x <= width - 8 && corner.y <= height - 66);
    assert.ok(corner.x > width - 9 || corner.y > height - 67);
  }
});
test("wheel zoom keeps the world under the pointer and frame fits the allocation", () => {
  const camera = new Camera();
  camera.width = 1280;
  camera.height = 720;
  const p = { x: 170, y: 240 };
  const node = { x: 3500, y: -800 };
  camera.focus(node, p.x, p.y);
  camera.zoom(1.7, p.x, p.y);
  assert.ok(Math.abs(camera.position(node).x - p.x) < 1e-8);
  assert.ok(Math.abs(camera.position(node).y - p.y) < 1e-8);
  const nodes = [node, { x: -5000, y: 3700 }];
  camera.frame(nodes);
  for (const n of nodes) {
    const { x, y } = camera.position(n);
    assert.ok(x > 60 && x < 1220);
    assert.ok(y > 80 && y < 640);
  }
});

test("pinches and drags never produce a tap, even if the pointer returns to its origin", () => {
  const camera = new Camera();
  const gesture = new Gesture();
  const a = { x: 150, y: 120 };
  const b = { x: 350, y: 120 };
  gesture.start(1, a);
  gesture.move(1, b, camera);
  gesture.move(1, a, camera);
  assert.equal(gesture.end(1, a), false);
  const scale = camera.scale;
  gesture.start(1, a);
  gesture.start(2, b);
  gesture.move(2, { x: 550, y: 120 }, camera);
  assert.equal(camera.scale, scale * 2);
  assert.equal(gesture.end(2, b), false);
  assert.equal(gesture.end(1, a), false);
  gesture.start(1, a);
  assert.equal(gesture.end(1, { x: 151, y: 120 }), true);
  gesture.start(3, a);
  assert.equal(gesture.end(3), false);
});
