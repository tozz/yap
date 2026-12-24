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
  step(redo) {
    const source = redo ? this.future : this.past;
    if (!source.length) return false;
    const target = redo ? this.past : this.future;
    target.push(this.current);
    this.current = source.pop();
    return true;
  }
}
