import { gearCount } from "./gear.js";
import { skillCount } from "./gems.js";
import { milestoneLabel, milestoneNoteLimit, overviewLimit, pointLabel, validNotes } from "./milestones.js";

export function bindNotes(editor) {
  const { $, history, shared, signal, tree } = editor;
  const panel = $("notes-view");
  const overview = $("overview-text");
  const list = $("milestone-notes");
  let batch;
  let rows = [];
  let selected;
  panel.hidden = true;

  // Keep the latest text in the recoverable draft on every input. Only send
  // a revision and finish the undo group on pause, blur or another action.
  function flush() {
    if (!batch) return;
    clearTimeout(batch.timer);
    batch = null;
    editor.queue.enqueue(history.current);
  }
  signal.addEventListener("abort", () => clearTimeout(batch?.timer), { once: true });

  function bind(field, counter, index) {
    const limit = index < 0 ? overviewLimit : milestoneNoteLimit;
    field.maxLength = limit;
    function remaining() {
      const left = limit - field.value.length;
      counter.textContent = left <= 100 ? `${left} ${left === 1 ? "character" : "characters"} remaining` : "";
    }
    field.onblur = flush;
    field.oninput = () => {
      if (editor.readOnly || signal.aborted) return;
      if (batch && batch.field !== field) flush();
      const build = history.current;
      const source = index < 0 ? build : build.milestones[index];
      const text = field.value.replaceAll("\0", "");
      if (!validNotes(text, limit)) {
        field.value = source.notes ?? "";
        editor.announce(`Notes are limited to ${limit} characters.`);
        return;
      }
      if (text !== field.value) field.value = text;
      remaining();
      if (text === (source.notes ?? "")) return;
      if (text === batch?.initial) {
        clearTimeout(batch.timer);
        batch.edit.cancel();
        batch = null;
        editor.renderHistory();
        if (!editor.queue.failed) editor.status(editor.queue.pending.length ? "saving" : "saved");
        return;
      }
      const edited = { ...source };
      if (text) edited.notes = text;
      else delete edited.notes;
      const draft = index < 0 ? edited : { ...build, milestones: build.milestones.with(index, edited) };
      if (batch) {
        batch.edit.amend(draft);
      } else {
        batch = { edit: history.beginEdit(draft), field, initial: source.notes ?? "" };
        editor.renderHistory();
        if (!editor.queue.failed) editor.status("saving");
      }
      clearTimeout(batch.timer);
      batch.timer = setTimeout(flush, 750);
    };
    return (text = "") => {
      field.readOnly = editor.readOnly;
      if (field.value !== text) field.value = text;
      remaining();
    };
  }

  const updateOverview = shared ? null : bind(overview, $("overview-text-description"), -1);

  function row(index) {
    const item = $("milestone-note-template").content.firstElementChild.cloneNode(true);
    const title = item.querySelector("h3");
    const summary = item.querySelector(".summary");
    title.id = `note-heading-${index}`;
    let update;
    if (shared) {
      const prose = item.querySelector(".prose");
      update = (text) => {
        prose.textContent = text;
      };
    } else {
      const field = item.querySelector("textarea");
      const counter = item.querySelector(".description");
      field.id = field.name = `milestone-note-${index}`;
      counter.id = `${field.id}-description`;
      field.setAttribute("aria-labelledby", title.id);
      field.setAttribute("aria-describedby", counter.id);
      update = bind(field, counter, index);
    }
    return { item, summary, title, update };
  }

  function reveal(index) {
    const item = rows[index]?.item;
    if (!panel.hidden && item && !item.hidden) item.scrollIntoView({ block: "start", container: "nearest" });
  }

  function render() {
    if (panel.hidden) return;
    const build = history.current;
    const steps = build.milestones ?? [];
    const preview = editor.timeline.preview;
    if (shared) {
      $("notes-overview").hidden = !build.notes?.trim();
      overview.textContent = build.notes ?? "";
      $("notes-empty").hidden = !!build.notes?.trim() || steps.some((entry) => entry.notes?.trim());
    } else {
      updateOverview(build.notes);
      $("notes-empty").hidden = !!steps.length;
      $("notes-hint").textContent = preview
        ? "Preview only. Go back to the build to edit notes."
        : "Private unless you include them when sharing or exporting.";
    }

    if (rows.length !== steps.length) {
      rows = steps.map((_, index) => row(index));
      list.replaceChildren(...rows.map(({ item }) => item));
    }
    for (const [index, entry] of steps.entries()) {
      const { item, title, summary, update } = rows[index];
      item.hidden = shared && !entry.notes?.trim();
      title.textContent = milestoneLabel(entry, index);
      const points = pointLabel(tree, entry);
      summary.textContent = [points !== entry.title && points, skillCount(entry), entry.gear && gearCount(entry)]
        .filter(Boolean)
        .join(" · ");
      update(entry.notes);
      if (entry === preview) item.setAttribute("aria-current", "step");
      else item.removeAttribute("aria-current");
    }
    if (preview && selected !== preview) reveal(steps.indexOf(preview));
    selected = preview;
  }

  return {
    flush,
    get pending() {
      return !!batch;
    },
    render,
    reveal,
  };
}
