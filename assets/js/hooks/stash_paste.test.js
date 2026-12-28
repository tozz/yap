import assert from "node:assert/strict";
import test from "node:test";
import { copiedItem, StashPaste } from "./stash_paste.js";

const item = "Item Class: Daggers\r\nRarity: Rare\r\nKnife Edge\r\nGlass Shank\r\n--------\r\nPhysical Damage: 3-17";
const paste = (text, target = {}) => ({ clipboardData: { getData: (type) => type === "text/plain" && text }, target });

test("only deliberate item pastes can leave the stash page, never field edits or unrelated clipboard text", () => {
  const search = { closest: () => true, id: "find-item" };
  assert.equal(copiedItem(paste(item, search)), item);
  const plain = "Rarity: Normal\nGlass Shank\n--------";
  assert.equal(copiedItem(paste(plain)), plain);
  for (const text of [
    "private text",
    "Item Class: Daggers",
    "Rarity: Rare\nGlass Shank",
    item.repeat(400),
    "Rarity: meeting minutes\nProject notes\n--------\nfree text",
    "Rarity: Normal\nNickname\nGlass Shank\n--------",
    "Rarity: Magic\nNickname\nGlass Shank\n--------",
    "Rarity: Rare\nRarity: Unique\nGlass Shank\n--------",
    `${plain}\n\0`,
    `${plain}\n${"å".repeat(4096)}`,
    `${plain}\n${item}`,
  ]) {
    assert.equal(copiedItem(paste(text, search)), undefined);
  }
  assert.equal(copiedItem(paste(item, { isContentEditable: true })), undefined);
  assert.equal(copiedItem(paste(item, { closest: () => true, id: "item-text" })), undefined);
  assert.equal(copiedItem({ ...paste(item), defaultPrevented: true }), undefined);
});

test("paste uses the selected catalogue and leaves review, management and disconnected pages alone", (t) => {
  let dialog;
  const doc = Object.assign(new EventTarget(), { querySelector: () => dialog });
  globalThis.document = doc;
  const previous = Object.getOwnPropertyDescriptor(globalThis, "navigator");
  Object.defineProperty(globalThis, "navigator", { configurable: true, value: { platform: "MacIntel" } });
  t.after(() => {
    if (previous) Object.defineProperty(globalThis, "navigator", previous);
    else delete globalThis.navigator;
    delete globalThis.document;
  });
  const shortcut = {};
  const hook = {
    ...StashPaste,
    el: { dataset: { gear: "new", stash: "current" }, isConnected: true, querySelector: () => shortcut },
    liveSocket: { isConnected: () => true },
    pushEvent: t.mock.fn(),
  };
  const emit = () =>
    doc.dispatchEvent(Object.assign(new Event("paste", { cancelable: true }), { clipboardData: paste(item).clipboardData }));
  hook.mounted();
  assert.equal(shortcut.textContent, "⌘V");
  assert.equal(emit(), false);
  dialog = { dataset: {}, querySelector: () => ({ value: "old" }) };
  assert.equal(emit(), false);
  dialog.inert = true;
  assert.equal(emit(), true);
  dialog = { querySelector: () => null };
  assert.equal(emit(), true);
  dialog = null;
  hook.liveSocket.isConnected = () => false;
  assert.equal(emit(), true);
  hook.liveSocket.isConnected = () => true;
  hook.destroyed();
  assert.equal(emit(), true);
  assert.deepEqual(
    hook.pushEvent.mock.calls.map((call) => call.arguments),
    ["new", "old"].map((gear) => ["paste-item", { equipment: { text: item }, gear, stash: "current" }]),
  );
});
