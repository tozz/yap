export class History {
  past = [];
  future = [];
  constructor(plan) {
    this.current = plan;
  }
  commit(plan) {
    this.past.push(this.current);
    this.current = plan;
    this.future = [];
  }
  // Keep the redo branch until a group of edits actually changes the plan.
  beginEdit(plan) {
    const redo = this.future;
    this.commit(plan);
    return {
      amend: (draft) => {
        this.current = draft;
      },
      cancel: () => {
        this.current = this.past.pop();
        this.future = redo;
      },
    };
  }
  step(redo) {
    const source = redo ? this.future : this.past;
    if (!source.length) return false;
    const target = redo ? this.past : this.future;
    target.push(this.current);
    this.current = source.pop();
    return true;
  }
}
