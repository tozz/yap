import assert from "node:assert/strict";
import { test } from "node:test";
import { readLocal, SaveQueue, saveCopy, writeLocal } from "./saves.js";

const plan = { id: "local-build", name: "Mine", revision: "original", sequence: 0 };
function memory() {
  const values = new Map();
  return { getItem: (key) => values.get(key) ?? null, setItem: (key, value) => values.set(key, value) };
}

test("a local edit cannot replace another tab's newer build or change its pinned export", () => {
  const storage = memory();
  assert.equal(readLocal(storage, plan.id), null);
  assert.equal(writeLocal(storage, plan).sequence, 1);
  assert.deepEqual(writeLocal(storage, { ...plan, name: "Lost update" }), { error: "conflict" });
  const saved = readLocal(storage, plan.id);
  assert.equal(saved.name, "Mine");
  assert.equal(saved.revision, "original");
  assert.deepEqual(writeLocal(storage, { ...saved, revision: "other" }), { error: "conflict" });
  assert.equal(writeLocal(storage, { ...saved, name: "Renamed" }).sequence, 2);
  assert.equal(readLocal(storage, plan.id).name, "Renamed");
});

test("save queue waits for acknowledgement, retries the same draft, then writes the next edit", async () => {
  const calls = [];
  const status = [];
  const queue = new SaveQueue(
    4,
    async (draft) => {
      calls.push(draft);
      if (calls.length === 1) throw new Error("offline");
      return { sequence: draft.sequence + 1 };
    },
    (s) => status.push(s),
  );
  const first = queue.enqueue(plan);
  queue.enqueue({ ...plan, name: "Second" });
  assert.deepEqual(status, ["saving"]);
  await first;
  assert.deepEqual(status, ["saving", "unavailable"]);
  assert.equal(queue.pending.length, 2);
  assert.equal(queue.sequence, 4);
  await queue.flush();
  assert.deepEqual(status, ["saving", "unavailable", "saving", "saved"]);
  assert.equal(queue.pending.length, 0);
  assert.deepEqual(calls[0], calls[1]);
  assert.deepEqual(calls[2], { ...plan, name: "Second", sequence: 5 });
});

test("conflicts and storage failures keep the draft available for a copy", async () => {
  const states = [];
  const queue = new SaveQueue(
    0,
    () => ({ error: "conflict" }),
    (state) => states.push(state),
  );
  await queue.enqueue(plan);
  assert.equal(queue.pending[0], plan);
  assert.deepEqual(states, ["saving", "conflict"]);
  queue.write = () => {
    throw new Error("quota");
  };
  await queue.flush();
  assert.equal(queue.failed, "unavailable");
  assert.equal(queue.pending[0], plan);
  const hook = {
    async pushEvent(event, draft) {
      assert.equal(event, "copy");
      assert.equal(draft.name, "Mine (copy)");
      assert.equal(draft.revision, plan.revision);
      return { id: "different", sequence: 1 };
    },
  };
  assert.equal(await saveCopy(hook, plan, true), "/builds/different");
  assert.equal(plan.name, "Mine");
  await assert.rejects(saveCopy({ pushEvent: () => ({ error: "invalid" }) }, plan, true));
});
