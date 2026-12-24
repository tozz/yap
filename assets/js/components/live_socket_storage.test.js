import assert from "node:assert/strict";
import test from "node:test";
import { Socket } from "phoenix";
import { LiveSocket } from "phoenix_live_view";
import { liveSocketStorage } from "./live_socket_storage.js";

function denied() {
  throw new DOMException("Storage unavailable", "SecurityError");
}

test("LiveView starts when browser storage getters throw, without replacing guest storage", (t) => {
  globalThis.window = Object.assign(new EventTarget(), { location: { href: "http://localhost/" } });
  t.after(() => {
    delete globalThis.window;
  });
  Object.defineProperties(window, { localStorage: { get: denied }, sessionStorage: { get: denied } });
  const options = liveSocketStorage();
  const socket = new LiveSocket("/live", Socket, options);
  socket.enableDebug();
  assert.equal(socket.isDebugEnabled(), true);
  assert.throws(() => window.localStorage, { name: "SecurityError" });
});

test("each LiveView store falls back independently when a storage method fails", () => {
  for (const method of ["getItem", "setItem", "removeItem"]) {
    const data = new Map();
    const working = {
      getItem: (key) => data.get(key) ?? null,
      removeItem: (key) => data.delete(key),
      setItem: (key, value) => data.set(key, value),
    };
    const broken = { ...working, [method]: denied };
    const { localStorage, sessionStorage } = liveSocketStorage({ localStorage: broken, sessionStorage: working });
    localStorage[method]("position", "0");
    sessionStorage.setItem("position", "1");
    localStorage.setItem("position", "2");
    assert.equal(localStorage.getItem("position"), "2");
    localStorage.removeItem("position");
    assert.equal(localStorage.getItem("position"), null);
    assert.equal(sessionStorage.getItem("position"), "1");
    assert.equal(data.get("position"), "1");
    sessionStorage.removeItem("position");
    assert.equal(data.has("position"), false);
  }
});
