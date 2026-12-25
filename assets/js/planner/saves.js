import { transientStore } from "../components/live_socket_storage.js";
import { gearReferences, orderedGear, usesGear } from "./gear.js";
import { snapshot } from "./milestones.js";

const prefix = "yap:plan:1:";

// Use the same projection when checking a lost reply and publishing a device
// build. The database omits local metadata, preferences and draft state.
export function persistedPlan(plan, sequence, { includeNotes = true } = {}) {
  if ((plan.gear_revision !== undefined || usesGear(plan)) && !gearReferences(plan)) throw new Error("Invalid Gear data");
  const { id, revision, name, class: character, milestones } = plan;
  function project(source) {
    const result = snapshot(source);
    if (source.gear) result.gear = orderedGear(source.gear);
    if (includeNotes && source.notes !== undefined) result.notes = source.notes;
    return result;
  }
  const result = { class: character, id, name, revision, sequence, ...project(plan) };
  if (plan.gem_revision) result.gem_revision = plan.gem_revision;
  if (plan.gear_revision) result.gear_revision = plan.gear_revision;
  if (plan.gear_baseline !== undefined) result.gear_baseline = plan.gear_baseline;
  if (milestones) result.milestones = milestones.map((entry) => ({ ...project(entry), title: entry.title }));
  return result;
}

function savedExactly(initial, candidate) {
  try {
    return JSON.stringify(persistedPlan(initial, initial.sequence)) === JSON.stringify(persistedPlan(candidate, initial.sequence));
  } catch {
    // A damaged recovery record cannot prove that a write succeeded.
    return false;
  }
}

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
  if (
    (current?.sequence ?? 0) !== plan.sequence ||
    (current && (current.revision !== plan.revision || current.class !== plan.class)) ||
    (current?.gem_revision && plan.gem_revision && current.gem_revision !== plan.gem_revision) ||
    (current?.gear_revision && plan.gear_revision && current.gear_revision !== plan.gear_revision)
  )
    return { error: "conflict" };
  const next = { ...plan, sequence: plan.sequence + 1, updatedAt: Date.now() };
  try {
    storage.setItem(prefix + plan.id, JSON.stringify(next));
  } catch (error) {
    if (error?.name === "QuotaExceededError") return { error: "quota" };
    throw error;
  }
  return { id: next.id, sequence: next.sequence };
}

// Make the read, revision check and write one critical section across tabs.
export function saveLocal(plan, cancelled) {
  // A queued lock can be granted after the user discarded this editor.
  const write = () => (cancelled?.() ? { error: "cancelled" } : writeLocal(localStorage, plan));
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

export function readBuild(key, { id, userId, plan, shared }) {
  const provided = JSON.parse(plan);
  if (shared === "true") return { account: Boolean(userId), initial: provided };
  const saved = interruptedDraft(key, id);
  // Signed-in players can open a device build. A reload before the first
  // save may have no durable copy at all, so retain the original destination.
  const account = Boolean(userId && (provided || saved?.account));
  const recovering = saved?.account === account;
  let pending = recovering ? saved.plan : null;
  let initial = provided;
  if (!initial && !account) {
    try {
      initial = readLocal(window.localStorage, id);
    } catch (error) {
      if (!pending) throw error;
    }
  }
  // Only the first outstanding write could have reached storage. Advance
  // past it iff the next durable revision contains that exact request.
  if (pending && initial?.sequence === pending.sequence + 1 && savedExactly(initial, saved.first ?? pending)) {
    pending = savedExactly(initial, pending) ? null : { ...pending, sequence: initial.sequence };
  }
  return { account, initial: initial ?? pending, pending, recovering };
}

// Never send a later edit with an unacknowledged version. A lost reply
// requires retrying the exact same request.
export class SaveQueue {
  pending = [];
  writing = false;
  failed = null;

  constructor(sequence, write, notify, cancelled = () => false) {
    this.cancelled = cancelled;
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
    if (this.cancelled() || this.writing || !this.pending.length) return;
    // A failed local setItem wrote nothing. After an undo or deletion,
    // retry the latest draft instead of blocking on the oversized one.
    if (this.failed === "quota") this.pending = [this.pending.at(-1)];
    this.writing = true;
    this.failed = null;
    this.notify("saving");
    try {
      while (this.pending.length) {
        const result = await this.write({ ...this.pending[0], sequence: this.sequence });
        if (this.cancelled()) return;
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
      if (!this.cancelled()) this.notify(this.failed || "saved");
    }
  }
}

export function portraitUrl(name) {
  return `/images/yap/${encodeURIComponent(name.toLowerCase())}.webp`;
}

const pendingCopies = new WeakMap();

// A push timeout can reload LiveView before there is a chance to retry.
// Only keep a request ID and a fingerprint in the tab, never the private
// source build. A shared snapshot already has an immutable identity.
async function copyFingerprint(draft) {
  const source = JSON.stringify({ ...draft, sequence: 0 });
  const hash = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(source));
  return btoa(String.fromCharCode(...new Uint8Array(hash)));
}

export async function saveCopy(hook, plan, account, { shared = false, action = hook } = {}) {
  const draft = { ...plan, name: `${Array.from(plan.name).slice(0, 53).join("")} (copy)` };
  let result;
  if (account) {
    if (!pendingCopies.has(action)) pendingCopies.set(action, transientStore(globalThis.window, "sessionStorage"));
    const storage = pendingCopies.get(action);
    const payload = shared ? {} : persistedPlan(draft, draft.sequence);
    const source = shared ? plan.id : await copyFingerprint(payload);
    const key = `yap:copy:${hook.el?.dataset?.userId}:${shared ? "shared" : action.id || "library"}:${source}`;
    const previous = storage.getItem(key);
    const id = /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(previous) ? previous : crypto.randomUUID();
    storage.setItem(key, id);
    result = await hook.pushEvent("copy", { ...payload, copy_id: id });
    // A changed destination cannot accept a retry. Keep it intact and let
    // the next explicit copy start afresh. A lost reply still reuses the ID.
    if ((result?.sequence || result?.error === "conflict") && storage.getItem(key) === id) storage.removeItem(key);
  } else {
    result = await saveLocal({ ...draft, id: crypto.randomUUID(), sequence: 0 });
  }
  if (!result?.sequence || !result.id) throw new Error("Copy failed");
  return `/builds/${result.id}`;
}

export const LocalBuilds = {
  mounted() {
    const status = this.el.querySelector("p");
    const list = this.el.querySelector("ul");
    const account = Boolean(this.el.dataset.userId);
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
        text.append(name, `${plan.class} · ${plan.version}`);
        const count = plan.milestones?.length;
        if (count) text.append(` · ${count} ${count === 1 ? "milestone" : "milestones"}`);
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
              const url = await saveCopy(this, latest, true, { action: button });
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
