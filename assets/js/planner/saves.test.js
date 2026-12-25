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

test("after a device quota error Retry can save a shorter milestone list without bypassing conflicts", async () => {
  const storage = memory();
  const write = storage.setItem;
  storage.setItem = (key, value) => {
    if (JSON.parse(value).milestones?.length > 1) throw new DOMException("Full", "QuotaExceededError");
    write(key, value);
  };
  const entry = { allocated: {}, ascendancy: null, title: "Act 2" };
  const smaller = { ...plan, milestones: [entry] };
  const larger = { ...plan, milestones: [entry, entry] };
  const queue = new SaveQueue(
    0,
    (draft) => writeLocal(storage, draft),
    () => {},
  );
  await queue.enqueue(smaller);
  await queue.enqueue(larger);
  assert.equal(queue.failed, "quota");
  assert.equal(queue.sequence, 1);
  queue.enqueue({ ...smaller, name: "Latest" });
  await queue.flush();
  assert.equal(queue.failed, null);
  assert.equal(queue.sequence, 2);
  assert.equal(readLocal(storage, plan.id).name, "Latest");
  await queue.enqueue(larger);
  assert.equal(queue.failed, "quota");
  assert.equal(writeLocal(storage, { ...smaller, name: "Other tab", sequence: 2 }).sequence, 3);
  queue.enqueue(smaller);
  await queue.flush();
  assert.equal(queue.failed, "conflict");
  assert.equal(readLocal(storage, plan.id).name, "Other tab");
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
      assert.equal(draft.updatedAt, undefined);
      assert.equal(draft.privateDraft, undefined);
      return { id: "different", sequence: 1 };
    },
  };
  assert.equal(await saveCopy(hook, { ...plan, privateDraft: "Local only", updatedAt: 123 }, true), "/builds/different");
  assert.equal(plan.name, "Mine");
  await assert.rejects(saveCopy({ pushEvent: () => ({ error: "invalid" }) }, plan, true));
});

test("account copies reuse the destination only for an unacknowledged, identical request", async () => {
  const calls = [];
  let offline = true;
  const hook = {
    async pushEvent(_, request) {
      calls.push(request.copy_id);
      if (offline) throw new Error("Lost connection");
      return { id: request.copy_id, sequence: 1 };
    },
  };
  await assert.rejects(saveCopy(hook, plan, true));
  await assert.rejects(saveCopy(hook, { ...plan }, true));
  assert.equal(calls[0], calls[1]);
  const changed = { ...plan, name: "Changed after the error" };
  await assert.rejects(saveCopy(hook, changed, true));
  assert.notEqual(calls[1], calls[2]);
  const annotated = { ...changed, notes: "Wait for the next milestone" };
  await assert.rejects(saveCopy(hook, annotated, true));
  assert.notEqual(calls[2], calls[3]);
  offline = false;
  assert.equal(await saveCopy(hook, annotated, true), `/builds/${calls[3]}`);
  await saveCopy(hook, annotated, true);
  assert.notEqual(calls[4], calls[5]);
});

test("copy retries across reloads use the same contents, viewer and action without storing the private draft", async (t) => {
  const values = new Map();
  globalThis.window = {
    sessionStorage: {
      getItem: (key) => values.get(key) ?? null,
      removeItem: (key) => values.delete(key),
      setItem: (key, value) => values.set(key, value),
    },
  };
  t.after(() => delete globalThis.window);
  const calls = [];
  let offline = true;
  const draft = {
    ...plan,
    allocated: {},
    milestones: [{ allocated: {}, ascendancy: null, notes: "Use Spark", title: "Act 2" }],
    name: "A private snapshot",
    notes: "Start here",
  };
  const submit = async (build = draft, userId = "owner", id = "save-copy") => {
    const hook = {
      el: { dataset: { userId } },
      pushEvent(_, request) {
        calls.push(request.copy_id);
        if (offline) throw new Error("timeout");
        return { id: request.copy_id, sequence: 1 };
      },
    };
    return saveCopy(hook, build, true, { action: { id } });
  };
  await assert.rejects(submit());
  assert.equal(values.size, 1);
  assert.doesNotMatch(JSON.stringify([...values]), /A private snapshot|milestones|Start here|Use Spark/);
  offline = false;
  await submit({ ...draft, milestones: [{ allocated: {}, ascendancy: null, title: "Act 3" }] });
  await submit(draft, "other");
  await submit(draft, "owner", "apply-upgrade");
  assert.equal(new Set(calls).size, 4);
  await submit({ ...draft, sequence: 4, version: "1.0.1" });
  assert.equal(calls[4], calls[0]);
  assert.equal(values.size, 0);
  await submit();
  assert.notEqual(calls[5], calls[0]);
});

test("a definitive copy conflict releases the destination for an explicit new attempt", async () => {
  const calls = [];
  const hook = {
    pushEvent(_, request) {
      calls.push(request.copy_id);
      if (calls.length === 1) return { error: "conflict" };
      return { id: request.copy_id, sequence: 1 };
    },
  };
  await assert.rejects(saveCopy(hook, plan, true));
  assert.equal(calls.length, 1);
  await saveCopy(hook, plan, true);
  assert.notEqual(calls[0], calls[1]);
});
