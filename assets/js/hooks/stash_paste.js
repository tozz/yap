// Only an explicit paste of an item header can leave the browser. Never read
// the clipboard on page load or intercept pastes into drafts or season names.
export function copiedItem(event) {
  if (event.defaultPrevented || event.target.isContentEditable) return;
  if (event.target.closest?.("input,textarea") && !["stash-search", "find-item"].includes(event.target.id)) return;
  const text = event.clipboardData?.getData("text/plain")?.trim();
  if (!text || text.length > 8192 || text.includes("\0") || new TextEncoder().encode(text).length > 8192) return;
  const lines = text.split(/\r?\n/).map((line) => line.trim());
  if (/^Item Class: .+/.test(lines[0])) lines.shift();
  const rarity = lines.shift();
  if (!/^Rarity: (Normal|Magic|Rare|Unique)$/.test(rarity)) return;
  if (lines.some((line) => /^(Item Class|Rarity):/.test(line))) return;
  const names = lines.indexOf("--------");
  if (!lines[0] || (names === 2 && !lines[1])) return;
  if (names === 1 || (names === 2 && /^Rarity: (Rare|Unique)$/.test(rarity))) return text;
}

export const StashPaste = {
  destroyed() {
    this.controller.abort();
  },
  mounted() {
    if (/Mac/.test(navigator.platform)) this.el.querySelector("#paste-shortcut").textContent = "⌘V";
    this.controller = new AbortController();
    document.addEventListener(
      "paste",
      (event) => {
        if (!this.el.isConnected || !this.el.dataset.gear || !this.liveSocket.isConnected()) return;
        const dialog = document.querySelector("dialog[open]");
        const picker = dialog?.querySelector("#add-gear");
        if (dialog && (!picker || dialog.inert || dialog.dataset.open === "false")) return;
        const text = copiedItem(event);
        if (!text) return;
        event.preventDefault();
        this.pushEvent("paste-item", { equipment: { text }, gear: picker?.value ?? this.el.dataset.gear, stash: this.el.dataset.stash });
      },
      { signal: this.controller.signal },
    );
  },
};
