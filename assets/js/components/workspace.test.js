import assert from "node:assert/strict";
import test from "node:test";
import { connectWorkspace, waitForWorkspace } from "./workspace.js";

for (const initial of [767, 768]) {
  test(`opening at ${initial}px mounts once and guards hidden editor shortcuts after resizing`, (t) => {
    const socket = { connect: t.mock.fn() };
    const root = new EventTarget();
    const notice = {
      close() {
        this.open = false;
      },
      open: false,
      showModal() {
        this.open = true;
      },
    };
    root.document = { getElementById: () => notice };
    const query = new EventTarget();
    function resize(width) {
      query.matches = width < 768;
      query.dispatchEvent(new Event("change"));
      assert.equal(notice.open, query.matches);
      const event = new Event("keydown");
      event.stopPropagation = t.mock.fn();
      root.dispatchEvent(event);
      assert.equal(event.stopPropagation.mock.callCount(), Number(query.matches));
    }
    query.matches = initial < 768;
    root.matchMedia = (condition) => {
      assert.equal(condition, "(width < 768px)");
      return query;
    };
    connectWorkspace(root, socket);
    assert.equal(socket.connect.mock.callCount(), Number(initial >= 768));
    resize(initial === 767 ? 768 : 767);
    resize(768);
    resize(767);
    resize(1024);
    assert.equal(socket.connect.mock.callCount(), 1);
  });
}

test("a hidden map waits for space and a destroyed hook can abort the wait", async () => {
  const narrow = new EventTarget();
  narrow.matches = true;
  const editor = new AbortController();
  const preview = new AbortController();
  let mounted = false;
  const visible = waitForWorkspace(editor.signal, narrow).then(() => {
    mounted = true;
  });
  const removed = waitForWorkspace(preview.signal, narrow);
  preview.abort();
  await removed;
  assert.equal(mounted, false);
  narrow.matches = false;
  narrow.dispatchEvent(new Event("change"));
  await visible;
  assert.equal(mounted, true);
});
