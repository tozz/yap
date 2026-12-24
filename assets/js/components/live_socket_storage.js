// Only LiveView's own navigation and connection metadata may fall back to
// memory. Guest saves still need real storage and must report write failures.
function socketStore(browser, name) {
  let memory;
  function call(method, ...args) {
    if (!memory) {
      try {
        return browser[name][method](...args);
      } catch {
        memory = new Map();
      }
    }

    const [key, value] = args;
    if (method === "getItem") return memory.get(key) ?? null;
    if (method === "setItem") memory.set(key, String(value));
    else memory.delete(key);
  }

  return {
    getItem: (key) => call("getItem", key),
    removeItem: (key) => call("removeItem", key),
    setItem: (key, value) => call("setItem", key, value),
  };
}

export function liveSocketStorage(browser = window) {
  return { localStorage: socketStore(browser, "localStorage"), sessionStorage: socketStore(browser, "sessionStorage") };
}
