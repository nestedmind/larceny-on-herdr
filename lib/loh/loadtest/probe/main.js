// A probe, not the office: it times one render of the office in herdr's own engine. `loh loadtest` copies the office
// beside it (its main.js as office.js, with herdr replaced by fake-herdr.js) and runs `herdr-app check` on the copy,
// which loads the mod in a hidden window and renders it once.
//
// The office here has a crew of 11, a chat of 40 turns open in the panel and a floor that is already built, as an
// office that has been open for a moment has. One render is timed, the first of its process: herdr's limit is on the
// whole render call, so a second render in the same call would be stopped by the time of both. The times leave as an
// error, which `herdr-app check` prints:
//   PROBE render=<ms> panel=<ms of it that the panel took>
// When herdr stops the render at its limit, check prints "interrupted" and no PROBE line: a cut-off render.
import Office from "./office.js";
import { REPOS, transcript } from "./data.js";
import { parseTranscript } from "./chat.js";
import { crewOf, pickWorkspace } from "./crew.js";
import { terminals, props } from "./fake-herdr.js";
import { div } from "gpui-kit";

const TURNS = 40;

export default class Probe extends Office {
  init(p, cx) {
    super.init(p, cx);
    const list = terminals();
    const crew = crewOf(list, pickWorkspace(list, props().crew));
    this.panel.select(crew.find((a) => a.name === "scofield"), cx);
  }

  render(cx) {
    const out = [];
    const timed = (label, f) => { const t = Date.now(); const r = f(); out.push(`${label}=${Date.now() - t}`); return r; };
    this.repos = REPOS;
    this.measured = true;
    this.size = { width: 1650, height: 1000 };
    // The floor is taken as built and as a picture: the office builds it over several renders, once, and then shows the
    // picture it wrote of it. No file is written here; a picture that is not there costs nothing to describe.
    const built = { done: true, k: 1, build() { return true; }, fillEl: () => div() };
    const floor = { key: "probe", layer: { at: () => built }, waited: true };
    this.floors = { get: () => floor, delete() {}, set() {}, keys: () => [], size: 1 };
    this.floorPicture = () => "probe-floor.svg";
    const panel = this.panel;
    const turns = parseTranscript(transcript(TURNS));
    panel.sync = () => { panel.turns = turns; panel.loaded = true; panel.tab = "chat"; };
    const render = panel.render.bind(panel);
    let panelMs = 0;
    panel.render = (...a) => { const t = Date.now(); const r = render(...a); panelMs = Date.now() - t; return r; };
    try {
      timed("render", () => super.render(cx));
      out.push(`panel=${panelMs}`);
    } catch (e) {
      out.push(`failed: ${e && e.message}`);
    }
    throw new Error(`PROBE ${out.join(" ")}`);
  }
}
