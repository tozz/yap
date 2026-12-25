import { dialogInteractive } from "../hooks/dialog.js";
import { fetchItems, gearRequest, unique } from "./gear.js";
import { element } from "./search.js";

const kinds = ["all", "rare", "unique"];

// A new query, choice, Back or dismissal invalidates all earlier replies.
// Only the selected row fetches priority choices and item descriptions.
export function bindGearSearch(editor, identity, select) {
  const { $, hook, tree, signal, on } = editor;
  const dialog = $("gear-picker");
  const input = $("gear-query");
  const list = $("gear-results");
  const more = $("gear-more");
  const count = $("gear-found");
  const retry = $("gear-retry");
  const error = $("gear-search-message");
  const panel = $("gear-search");
  let current;
  let kind;
  let request = 0;
  let timer;
  let pendingKey;
  let buttons = [];
  let total = 0;

  function stop() {
    clearTimeout(timer);
    timer = pendingKey = undefined;
    request++;
  }

  function active(id) {
    return request === id && !signal.aborted && dialogInteractive(dialog);
  }

  function failed(message, action) {
    pendingKey = undefined;
    count.textContent = "";
    error.textContent = message;
    retry.hidden = false;
    retry.onclick = () => {
      input.focus();
      action();
    };
    if (document.activeElement !== input) retry.focus();
  }

  async function pick(id) {
    if (!current || !dialogInteractive(dialog)) return;
    const { slot, revision, part } = current;
    stop();
    const token = request;
    retry.hidden = more.hidden = true;
    count.textContent = "Loading…";
    error.textContent = "";
    try {
      if (!tree.equipment?.items.has(id)) {
        const { version, items } = await fetchItems(hook, tree, revision, [id]);
        if (!active(token)) return;
        const item = items[id];
        if (!item || item.id !== id || !item.slots.includes(slot)) throw new Error("Missing item");
        tree.equipment ??= { items: new Map(), revision, version };
        if (tree.equipment.revision !== revision) throw new Error("Mismatched gear");
        tree.equipment.items.set(id, item);
      }
      select(part, id);
    } catch {
      if (!active(token)) return;
      // Selecting a result supersedes an in-flight Show more request.
      // Let the reader continue from the last successful page on failure.
      more.hidden = buttons.length >= total;
      failed("Couldn’t load that item. Retry or choose another.", () => pick(id));
    }
  }

  function focus(index) {
    if (index < 0) return input.focus();
    if (index >= buttons.length) {
      if (!more.hidden) more.focus();
      return;
    }
    for (const [i, button] of buttons.entries()) button.tabIndex = i === index ? 0 : -1;
    buttons[index].focus();
  }

  function firstResult(key) {
    if (key === "ArrowDown") focus(0);
    else buttons[0].click();
  }

  function result(item, index) {
    const row = document.createElement("li");
    const button = document.createElement("button");
    button.type = "button";
    button.tabIndex = index ? -1 : 0;
    button.id = `gear-result-${index}`;
    button.append(identity(current.slot, item));
    if (unique(item.id)) button.append(element("small", "Unique"));
    button.onclick = () => pick(item.id);
    button.onkeydown = (event) => {
      if (event.key === "ArrowDown" || event.key === "ArrowUp") {
        event.preventDefault();
        focus(index + (event.key === "ArrowDown" ? 1 : -1));
      }
    };
    buttons.push(button);
    row.append(button);
    return row;
  }

  async function page(offset, token) {
    clearTimeout(timer);
    timer = undefined;
    const { slot, revision } = current;
    retry.hidden = true;
    more.hidden = true;
    error.textContent = "";
    count.textContent = "Searching…";
    try {
      const data = await gearRequest(hook, tree, revision, "gear_search", { kind, offset, query: input.value, slot });
      if (!active(token)) return;
      const { items } = data;
      total = data.total;
      list.append(...items.map((item, index) => result(item, offset + index)));
      more.hidden = buttons.length >= total;
      count.textContent = total === 1 ? "1 result" : `${total} results`;
      $("gear-empty").hidden = total > 0;
      const key = pendingKey;
      pendingKey = undefined;
      if (key && !offset && items.length && document.activeElement === input) firstResult(key);
      // Hiding Show more can return focus to the document. Respect any
      // other control the player moved to while waiting for this page.
      if (offset > 0 && items.length && [more, retry, dialog, document.body].includes(document.activeElement)) focus(offset);
    } catch {
      if (active(token)) failed("Couldn’t search items. Check your connection and retry.", () => page(offset, ++request));
    }
  }

  function search(debounce = false) {
    stop();
    buttons = [];
    total = 0;
    list.replaceChildren();
    $("gear-options").scrollTop = 0;
    $("gear-empty").hidden = retry.hidden = more.hidden = true;
    error.textContent = "";
    count.textContent = "Searching…";
    for (const key of kinds) $(`gear-${key}`).setAttribute("aria-pressed", String(key === kind));
    if (debounce) timer = setTimeout(() => page(0, request), 140);
    else page(0, request);
  }

  function show(state, part) {
    current = { part, revision: state.revision, slot: state.slot };
    kind = "all";
    panel.hidden = false;
    input.value = "";
    search();
    input.focus();
  }

  function hide() {
    stop();
    current = null;
    panel.hidden = true;
  }

  on("gear-query", "input", () => search(true));
  on("gear-query", "blur", () => {
    pendingKey = undefined;
  });
  on("gear-query", "keydown", (e) => {
    if (e.isComposing || !["ArrowDown", "Enter"].includes(e.key)) return;
    e.preventDefault();
    if (buttons.length) return firstResult(e.key);
    if (!retry.hidden || !$("gear-empty").hidden) return;
    // Flush a pending debounce, or wait for the in-flight first page.
    // A different query, filter, dismissal or blur cancels this intent.
    pendingKey = e.key;
    if (timer !== undefined) page(0, request);
  });
  for (const key of kinds) {
    on(`gear-${key}`, "click", () => {
      kind = key;
      search();
    });
  }
  on("gear-more", "click", () => page(buttons.length, ++request));
  signal.addEventListener("abort", stop, { once: true });
  return { hide, show };
}
