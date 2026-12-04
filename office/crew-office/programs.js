// herdr starts a program by forking the whole app, and the script engine stalls while it does: a render that starts one
// loses several of its 50 ms to it. So a program a render asks for is started from a timer, once that render is over.
import { exec as start } from "herdr";

let rendering = false, clock = null;
let waiting = null; // what renders have asked for and their timer has not started yet

// A render the host cuts off never says it ended: the timer says so for it.
export function renderBegins(timer) { rendering = true; clock = timer; }
export function renderEnds() { rendering = false; }

/** herdr's exec, held back while a render runs. */
export function exec(cmd, args, options) {
  if (!rendering) return start(cmd, args, options);
  return new Promise((resolve, reject) => {
    if (!waiting) {
      clock.after(1, startWaiting);
      waiting = [];
    }
    waiting.push(() => {
      try { start(cmd, args, options).then(resolve, reject); } catch (e) { reject(e); }
    });
  });
}

function startWaiting() {
  rendering = false;
  const due = waiting || [];
  waiting = null;
  for (const go of due) go();
}
