const prefix = "yap:plan:1:";

export function readLocal(storage, id) {
  const plan = JSON.parse(storage.getItem(prefix + id));
  if (!plan || plan.id !== id || !Number.isSafeInteger(plan.sequence) || plan.sequence < 1) return null;
  return plan;
}

function listLocal(storage) {
  const builds = [];
  let damaged = false;
  for (const key of Object.keys(storage)) {
    if (!key.startsWith(prefix)) continue;
    try {
      const plan = readLocal(storage, key.slice(prefix.length));
      if (!plan || typeof plan.class !== "string" || typeof plan.revision !== "string") damaged = true;
      else builds.push(plan);
    } catch {
      damaged = true;
    }
  }
  return { builds, damaged };
}

export function writeLocal(storage, plan) {
  const current = readLocal(storage, plan.id);
  if ((current?.sequence ?? 0) !== plan.sequence || (current && (current.revision !== plan.revision || current.class !== plan.class)))
    return { error: "conflict" };
  const next = { ...plan, sequence: plan.sequence + 1, updatedAt: Date.now() };
  storage.setItem(prefix + plan.id, JSON.stringify(next));
  return { id: next.id, sequence: next.sequence };
}

// Make the read, revision check and write one critical section across tabs.
export function saveLocal(plan) {
  const write = () => writeLocal(localStorage, plan);
  return navigator.locks ? navigator.locks.request(prefix + plan.id, write) : write();
}

// LiveView can destroy a disconnected editor immediately before reloading
// the page. A draft belongs to this tab, viewer and build only.
function interruptedDraft(key, id) {
  try {
    const saved = JSON.parse(window.sessionStorage.getItem(key));
    if (saved?.plan?.id !== id || typeof saved.account !== "boolean") return null;
    if (!Number.isSafeInteger(saved.plan.sequence) || saved.plan.sequence < 0) return null;
    return saved;
  } catch {
    return null;
  }
}

export function readBuild(key, { id, userId, plan }) {
  const provided = JSON.parse(plan);
  const saved = interruptedDraft(key, id);
  // Signed-in players can open a device build. A reload before the first
  // save may have no durable copy at all, so retain the original destination.
  const account = Boolean(userId && (provided || saved?.account));
  const pending = saved?.account === account ? saved.plan : null;
  let initial = provided;
  if (!initial && !account) {
    try {
      initial = readLocal(window.localStorage, id);
    } catch (error) {
      if (!pending) throw error;
    }
  }
  return { account, initial: initial ?? pending, pending };
}

// Never send a later edit with an unacknowledged version. On failure keep
// the exact request for retry, including when a reply was lost.
export class SaveQueue {
  pending = [];
  writing = false;
  failed = null;

  constructor(sequence, write, notify) {
    this.sequence = sequence;
    this.write = write;
    this.notify = notify;
  }

  restore(plan) {
    this.pending.push(plan);
    this.failed = "interrupted";
    this.notify(this.failed);
  }

  enqueue(draft) {
    this.pending.push(draft);
    if (!this.failed) return this.flush();
  }

  async flush() {
    if (this.writing || !this.pending.length) return;
    this.writing = true;
    this.failed = null;
    this.notify("saving");
    try {
      while (this.pending.length) {
        const result = await this.write({ ...this.pending[0], sequence: this.sequence });
        if (result?.sequence !== this.sequence + 1) {
          this.failed = result?.error || "unavailable";
          break;
        }
        this.sequence = result.sequence;
        this.pending.shift();
      }
    } catch {
      this.failed = "unavailable";
    } finally {
      this.writing = false;
      this.notify(this.failed || "saved");
    }
  }
}

export function portraitUrl(name) {
  return `/images/yap/${encodeURIComponent(name.toLowerCase())}.webp`;
}

export async function saveCopy(hook, plan, account) {
  const draft = { ...plan, name: `${Array.from(plan.name).slice(0, 53).join("")} (copy)` };
  const result = account ? await hook.pushEvent("copy", draft) : await saveLocal({ ...draft, id: crypto.randomUUID(), sequence: 0 });
  if (!result?.sequence) throw new Error("Copy failed");
  return `/builds/${result.id}`;
}

export const LocalBuilds = {
  mounted() {
    const status = this.el.querySelector("p");
    const list = this.el.querySelector("ul");
    const account = this.el.dataset.account === "true";
    try {
      const { builds, damaged } = listLocal(localStorage);
      builds.sort((a, b) => b.updatedAt - a.updatedAt);
      for (const plan of builds) {
        const li = document.createElement("li");
        const link = document.createElement("a");
        const img = new Image(60, 60);
        img.alt = "";
        img.src = portraitUrl(plan.class);
        const text = document.createElement("span");
        const name = document.createElement("strong");
        name.textContent = plan.name;
        text.append(name, `Level ${plan.level} · ${plan.class} · ${plan.version}`);
        link.href = `/builds/${encodeURIComponent(plan.id)}`;
        link.append(img, text);
        li.append(link);
        if (account) {
          const button = document.createElement("button");
          button.className = "btn sm";
          button.textContent = "Copy to account";
          button.onclick = async () => {
            button.disabled = true;
            try {
              // Another tab may have saved a newer revision since the list opened.
              const latest = readLocal(localStorage, plan.id);
              if (!latest) {
                status.textContent = "This device build is no longer available. Reload My builds to refresh the list.";
                return;
              }
              const url = await saveCopy(this, latest, true);
              if (this.el.isConnected) location.assign(url);
            } catch {
              status.textContent = "Could not copy this build. Your local plan is unchanged.";
              button.disabled = false;
            }
          };
          li.append(button);
        }
        list.append(li);
      }
      status.textContent = damaged
        ? "Some local plans could not be read. The original data is still on this device."
        : builds.length
          ? ""
          : "No builds saved on this device yet.";
    } catch {
      status.textContent = "Allow browser storage to reopen local builds.";
    }
  },
};
