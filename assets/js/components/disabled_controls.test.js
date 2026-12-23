import assert from "node:assert/strict";
import test from "node:test";

import { guardDisabledControls, preventBlockedControlActivation } from "./disabled_controls.js";

test("prevents activation inside a blocked control", () => {
  const blockedControl = {};
  let prevented = false;
  let stopped = false;

  preventBlockedControlActivation({
    preventDefault: () => (prevented = true),
    stopImmediatePropagation: () => (stopped = true),
    target: { closest: () => blockedControl },
  });

  assert.equal(prevented, true);
  assert.equal(stopped, true);
});

test("leaves enabled controls alone", () => {
  let prevented = false;

  preventBlockedControlActivation({
    preventDefault: () => (prevented = true),
    stopImmediatePropagation: () => assert.fail("enabled activation was stopped"),
    target: { closest: () => null },
  });

  assert.equal(prevented, false);
});

test("installs one capture-phase click listener", () => {
  const calls = [];
  const root = {
    addEventListener: (...args) => calls.push(args),
  };

  guardDisabledControls(root);

  assert.deepEqual(calls, [["click", preventBlockedControlActivation, true]]);
});
