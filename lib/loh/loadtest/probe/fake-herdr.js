// herdr, as the probe's copy of the office sees it: the real engine's window, theme and layout, and a crew that is
// always the same, so two runs time the same render. Nothing is run, and nothing is kept.
export { panes, run, appHome, notify, theme, settings, layout, shared, openOverlay, closeOverlay, focused, window, home } from "herdr";
import { TERMINALS } from "./data.js";

export function terminals() { return TERMINALS; }
export function props() { return { crew: "probe" }; }
export function setShared() {}
export function exec() { return new Promise(() => {}); }
export function pickFiles() { return new Promise(() => {}); }
