// herdr starts a program by forking the whole app, and the script engine stalls while it does: a render that starts one
// loses several of its 50 ms to it. So a program a render asks for is started from a timer, once that render is over.
import { exec as start } from "herdr";

// The copy of the office whose render is running. herdr shares a mod's module state between its copies, so this is all
// that is held here: what waits to be started, and the timer that starts it, are each copy's own, as herdr cancels a
// closed copy's timers.
let rendering = null;

/** herdr's exec, held back while a render runs. */
export function exec(cmd, args, options) {
  return rendering ? rendering.later(cmd, args, options) : start(cmd, args, options);
}

/** For a call herdr makes that is no render: one it cut off never said it ended. */
export function noRender() { rendering = null; }

/** One copy's programs asked for during its renders. */
export class RenderPrograms {
  constructor(timer) {
    this.timer = timer;
    this.waiting = null; // what renders have asked for and the timer has not started yet
  }

  renderBegins() { rendering = this; }
  renderEnds() { rendering = null; }

  later(cmd, args, options) {
    return new Promise((resolve, reject) => {
      if (!this.waiting) {
        const startWaiting = () => this.startWaiting();
        this.timer.after(1, startWaiting);
        this.waiting = [];
      }
      this.waiting.push(() => {
        try { start(cmd, args, options).then(resolve, reject); } catch (e) { reject(e); }
      });
    });
  }

  // Start what waits: the timer's turn, or the copy's last, as it closes and takes the timer with it.
  startWaiting() {
    noRender();
    const due = this.waiting || [];
    this.waiting = null;
    for (const go of due) go();
  }
}
