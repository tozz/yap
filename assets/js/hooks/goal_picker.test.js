import assert from "node:assert/strict";
import test from "node:test";

import { GoalPicker, matchesGoal } from "./goal_picker.js";

test("goal search uses word prefixes in any order and common abbreviations", () => {
  for (const [label, query] of [
    ["Elemental damage", " dmg  ele "],
    ["Energy shield", "ES"],
    ["Area of effect", "aoe"],
    ["Armour", "armor"],
    ["Maximum life", "hp"],
    ["Fire resistance", "ele res"],
    ["\n  Lightning resistance\n  ", "ele res"],
    ["Attack speed", "AS"],
    ["Skill speed", "skill sp"],
    ["Crit bonus vs. uniques", "uni crit"],
    ["Extra poison magnitude vs. unpoisoned", "extra poison magnitude vs. unpoisoned"],
    ["Fewer refunds", "respec"],
    ["Bleeding duration", "  "],
  ]) {
    assert.equal(matchesGoal(label, query), true, query);
  }

  assert.equal(matchesGoal("Lightning damage", "ele dmg"), false);
  assert.equal(matchesGoal("Chaos resistance", "ele res"), false);
  assert.equal(matchesGoal("Minion damage", "dmg cold"), false);
  assert.equal(matchesGoal("Elemental damage", "!!!"), false);
  assert.equal(matchesGoal("Elemental damage", "constructor"), false);
});

function control() {
  const handlers = {};
  return {
    addEventListener(event, callback) {
      handlers[event] = callback;
    },
    emit(type, params = {}) {
      const event = {
        preventDefault() {
          this.prevented = true;
        },
        stopPropagation() {},
        ...params,
      };
      handlers[type](event);
      return event;
    },
    removeAttribute(name) {
      delete this[name];
    },
    scrollIntoView() {},
    setAttribute(name, value) {
      this[name] = value;
    },
  };
}

function mount(first = ["Poison magnitude", "Poison duration"]) {
  const clicked = [];
  const input = { ...control(), matches: () => input.focused, value: "" };
  const empty = { hidden: true };
  const groups = [first, ["Elemental damage", "Fire damage"]].map((labels) => {
    const buttons = labels.map((textContent) => ({
      ...control(),
      click() {
        clicked.push(this.id);
        panel.emit("click", { target: this });
      },
      closest: () => true,
      id: textContent.split(" ").join("-"),
      textContent,
    }));
    return { buttons, querySelectorAll: () => buttons };
  });
  const panel = { ...control(), hidden: true, querySelector: () => empty, querySelectorAll: () => groups };
  const hook = { ...GoalPicker, el: { querySelector: (selector) => (selector === "input" ? input : panel) } };
  hook.mounted();
  input.focused = true;
  input.emit("focus");
  return { clicked, empty, groups, hook, input, panel };
}

test("Enter prefers an exact label or alias over an earlier partial match", () => {
  for (const [first, exact, query] of [
    ["Hit damage vs. rares and uniques", "Hit damage vs. uniques", "hit damage vs uniques"],
    ["Minion maximum life", "Maximum life", "Maximum life"],
    ["Companion maximum life", "Maximum life", "HP"],
  ]) {
    const { input, groups, clicked } = mount([first, exact]);
    const b = groups[0].buttons[1];
    b.textContent = `\n  ${exact}  \n`;
    input.value = query;
    input.emit("input");
    input.emit("keydown", { key: "Enter" });
    assert.deepEqual(clicked, [b.id], query);
  }
});

test("keyboard and pointer use one selection path and clear the previous query", () => {
  const { input, empty, panel, groups, clicked } = mount();
  assert.equal(input["aria-expanded"], "true");
  input.emit("keydown", { key: "Enter" });
  assert.deepEqual(clicked, []);
  input.value = "poi";
  input.emit("input");
  assert.equal(groups[1].hidden, true);
  assert.equal(empty.hidden, true);
  assert.equal(input["aria-activedescendant"], "Poison-magnitude");
  input.emit("keydown", { key: "ArrowUp" });
  assert.equal(input["aria-activedescendant"], "Poison-duration");
  input.emit("keydown", { isComposing: true, key: "Enter" });
  assert.deepEqual(clicked, []);
  input.emit("keydown", { key: "Enter" });
  assert.deepEqual(clicked, ["Poison-duration"]);
  assert.equal(input.value, "");
  assert.equal(input["aria-expanded"], "false");
  assert.equal(panel.hidden, true);
  assert.equal(input["aria-activedescendant"], undefined);
  input.emit("keydown", { key: "ArrowDown" });
  assert.equal(input["aria-activedescendant"], "Poison-magnitude");
  const button = groups[1].buttons[0];
  assert.ok(panel.emit("mousedown", { target: button }).prevented);
  button.click();
  assert.deepEqual(clicked, ["Poison-duration", "Elemental-damage"]);
});

test("a LiveView patch keeps the intended goal or clears it if that choice disappeared", () => {
  const { hook, input, panel, groups, clicked } = mount();
  input.value = "poi";
  input.emit("input");
  input.emit("keydown", { key: "ArrowDown" });
  assert.equal(input["aria-activedescendant"], "Poison-duration");
  panel.scrollTop = 42;
  hook.beforeUpdate();
  groups[1].buttons.pop();
  hook.updated();
  assert.equal(input["aria-activedescendant"], "Poison-duration");
  assert.equal(panel.scrollTop, 42);
  hook.beforeUpdate();
  groups[0].buttons.pop();
  hook.updated();
  assert.equal(input["aria-activedescendant"], undefined);
  input.emit("keydown", { key: "Enter" });
  assert.deepEqual(clicked, []);
});

test("a patch preserves manual scrolling without breaking keyboard navigation", () => {
  const { hook, input, panel, groups } = mount();
  for (const [index, button] of groups[0].buttons.entries()) {
    button.scrollIntoView = () => {
      panel.scrollTop = index * 36;
    };
  }
  input.value = "poi";
  input.emit("input");
  panel.scrollTop = 360;
  hook.beforeUpdate();
  panel.scrollTop = 0;
  hook.updated();
  assert.equal(panel.scrollTop, 360);
  assert.equal(input["aria-activedescendant"], "Poison-magnitude");
  input.emit("keydown", { key: "ArrowDown" });
  assert.equal(panel.scrollTop, 36);
});

test("empty searches, escape, blur and LiveView patches clear stale selections", () => {
  const { hook, input, empty, panel, groups, clicked } = mount();
  input.value = "ele";
  input.emit("input");
  assert.equal(groups[1].buttons[1].hidden, true);
  assert.equal(groups[1].buttons[0]["aria-selected"], "true");
  hook.beforeUpdate();
  panel.hidden = true;
  groups[1].buttons.shift();
  hook.updated();
  assert.equal(empty.hidden, false);
  input.emit("keydown", { key: "Enter" });
  assert.deepEqual(clicked, []);
  assert.ok(input.emit("keydown", { key: "Escape" }).prevented);
  assert.equal(input.value, "");
  assert.equal(panel.hidden, true);
  input.emit("click");
  assert.equal(empty.hidden, true);
  input.emit("blur");
  assert.equal(panel.hidden, true);
  hook.beforeUpdate();
  hook.updated();
  assert.equal(panel.hidden, true);
});
