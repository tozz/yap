// Only the labels of available goals are searched here. The LiveComponent
// validates additions and owns the selected weights and the saved build.
const synonyms = {
  aoe: "area of effect",
  armor: "armour",
  as: "attack speed",
  cdr: "cooldown",
  dmg: "damage",
  es: "energy shield",
  hp: "maximum life",
  ms: "movement speed",
  phys: "physical",
  respec: "refunds",
};

function wordsOf(text) {
  return text
    .toLowerCase()
    .split(/[^a-z0-9]+/)
    .filter(Boolean);
}

export function matchesGoal(label, query) {
  const name = label.trim().toLowerCase();
  const terms = wordsOf(name);
  const words = wordsOf(query);
  if (!words.length) return !query.trim();
  if (words.some((word) => word.startsWith("res")) && /^(fire|cold|lightning) resistance$/.test(name)) {
    terms.push("elemental");
  }
  return words.every(
    (part) => terms.some((term) => term.startsWith(part)) || (Object.hasOwn(synonyms, part) && name.includes(synonyms[part])),
  );
}

// A broader suggestion can appear first under “On this build”. Typing
// the full name should still choose the requested goal on Enter.
function preferred(visible, query) {
  if (!query.trim()) return null;
  const exact = wordsOf(query)
    .map((word) => (Object.hasOwn(synonyms, word) ? synonyms[word] : word))
    .join(" ");
  return visible.find((item) => wordsOf(item.textContent).join(" ") === exact) ?? visible[0];
}

export const GoalPicker = {
  beforeUpdate() {
    this.previous = this.selection();
  },
  mounted() {
    const input = this.el.querySelector("input");
    const panel = this.el.querySelector(".choices");
    const empty = panel.querySelector('[role="status"]');
    let active;
    let visible = [];

    function highlight(option, { scroll = true } = {}) {
      active?.setAttribute("aria-selected", "false");
      active = option;
      if (active) {
        input.setAttribute("aria-activedescendant", active.id);
        active.setAttribute("aria-selected", "true");
        if (scroll) active.scrollIntoView({ block: "nearest" });
      } else {
        input.removeAttribute("aria-activedescendant");
      }
    }

    function close() {
      highlight(null);
      panel.hidden = true;
      input.setAttribute("aria-expanded", "false");
    }

    function show(previous) {
      if (input.disabled) return close();
      const opening = panel.hidden;
      visible = [];
      for (const group of panel.querySelectorAll('[role="group"]')) {
        const previous = visible.length;
        for (const item of group.querySelectorAll("button")) {
          item.hidden = !matchesGoal(item.textContent, input.value);
          if (!item.hidden) visible.push(item);
        }
        group.hidden = previous === visible.length;
      }
      empty.hidden = visible.length > 0;
      panel.hidden = false;
      const restore = previous?.query === input.value;
      panel.scrollTop = restore ? previous.scroll : 0;
      input.setAttribute("aria-expanded", "true");
      if (restore) {
        // A patch may have moved or removed the highlighted option.
        // Never let Enter silently add a different goal.
        highlight(
          visible.find((item) => item.id === previous.id),
          { scroll: false },
        );
      } else {
        if (opening) panel.scrollIntoView({ block: "nearest" });
        highlight(preferred(visible, input.value));
      }
    }

    input.addEventListener("focus", show);
    input.addEventListener("click", show);
    input.addEventListener("input", show);
    input.addEventListener("blur", close);
    // Keep focus on the combobox so blur doesn't hide an option before
    // click. Keyboard selection uses exactly the same phx-click as touch.
    panel.addEventListener("mousedown", (event) => {
      if (event.target.closest("button")) event.preventDefault();
    });
    panel.addEventListener("click", (event) => {
      if (!event.target.closest("button")) return;
      input.value = "";
      close();
    });
    input.addEventListener("keydown", (event) => {
      if (event.isComposing || event.altKey || event.ctrlKey || event.metaKey) return;
      if (event.key === "Escape" && !panel.hidden) {
        event.preventDefault();
        event.stopPropagation();
        input.value = "";
        close();
      } else if (event.key === "Enter" && !panel.hidden) {
        event.preventDefault();
        active?.click();
      } else if (event.key === "ArrowDown" || event.key === "ArrowUp") {
        event.preventDefault();
        if (panel.hidden) show();
        if (!visible.length) return;
        const step = event.key === "ArrowDown" ? 1 : -1;
        const start = active ? visible.indexOf(active) : step === 1 ? -1 : 0;
        highlight(visible[(start + step + visible.length) % visible.length]);
      }
    });
    this.selection = () => (panel.hidden ? null : { id: active?.id, query: input.value, scroll: panel.scrollTop });
    this.refresh = () => {
      if (input.matches(":focus") && this.previous) show(this.previous);
      else close();
    };
  },
  updated() {
    this.refresh();
  },
};
