#!/usr/bin/env bats
# main.js under node, with gpui-kit, gpui-base and herdr replaced by recorders: what the office draws
# for a crew, what a click does, how a walk is described, and how the floor sits beside the panel.

bats_require_minimum_version 1.5.0
load test_helper

mod_dir() { printf '%s\n' "$REPO_ROOT/office/crew-office"; }

# Runs $1 as module code with `office` (a started CrewOffice), `find`, `all`, `render`, `terms` and `timers` in scope.
office_js() {
  command -v node >/dev/null || skip "node not installed"
  local d="$BATS_TEST_TMPDIR/crew-office"
  mkdir -p "$d/node_modules/gpui-kit" "$d/node_modules/gpui-base" "$d/node_modules/herdr"
  cat > "$d/node_modules/gpui-kit/index.js" <<'EOF'
function el() {
  const node = { kids: [], props: {} };
  const p = new Proxy(node, { get(t, k) {
    if (k === "node") return t;
    return (...a) => {
      if (k === "child") t.kids.push(a[0]);
      else if (k === "children") t.kids.push(...a[0]);
      else if (k === "when") return a[0] ? a[1](p) : p;
      else if (k === "transition") (t.props.transitions ||= []).push(a);
      else t.props[k] = a;
      return p;
    };
  } });
  return p;
}
export const div = el;
export const image = (p) => { (globalThis.IMAGES ||= []).push(p); return div(); };
export const svg = () => div();
export const View = class { constructor(p) { this.props = p; } };
globalThis.window = { paint_path: (path, fill) => { const e = el(); e.node.fill = fill; return e; }, toggle_fullscreen() {} };
const mk = () => { const b = new Proxy({}, { get: (t, k) => k === "build" ? () => ({}) : () => b }); return b; };
export const PathBuilder = { fill: mk, stroke: mk };
EOF
  cat > "$d/node_modules/gpui-base/index.js" <<'EOF'
import { div } from "gpui-kit";
export const v_flex = div, h_flex = div, h_resizable = (id) => div().id(id), resizable_panel = div;
export const TextareaState = { new: () => ({ set_value() {}, value: () => "", on() {}, focus() {}, set_soft_wrap() {}, set_auto_grow() {} }) };
export const Textarea = { new: () => div() };
export const TextView = { markdown: () => div() };
export const ScrollHandle = { new: () => ({}) };
EOF
  cat > "$d/node_modules/herdr/index.js" <<'EOF'
const mk = (n, status) => ({ address: "t" + n, name: n, state: "live", agent: "claude", status, labels: { crew: "sandbox", role: n === "scofield" ? "coordinator" : "coder", task: n === "scofield" ? "" : "api#" + n.length, step: "reading" } });
globalThis.TERMS = [mk("scofield", "working"), mk("sheba", "working"), mk("sucre", "idle")];
globalThis.SELECTED = [];
export const home = () => "/nohome";
export const pickFiles = () => new Promise(() => {});
export const terminals = () => globalThis.TERMS;
export const panes = () => (globalThis.PANES ||= [{ pane: "p1", tab: "t", mod: "crew-office", focused: true }]);
export const run = (c, a) => { (globalThis.RUNS ||= []).push([c, a]); if (c === "pane.split") globalThis.PANES.push({ pane: "s" + globalThis.PANES.length + a.pane, tab: (globalThis.PANES.find((p) => p.pane === a.pane) || {}).tab }); };
export const appHome = () => globalThis.APP_HOME || "/h/herdr-app";
export const exec = (c, a, o) => globalThis.EXEC_HOOK ? globalThis.EXEC_HOOK(c, a, o) : (a[0] === "-c" ? Promise.resolve({ code: 1, stdout: "", stderr: "" }) : a[0] === "lock" || a[0] === "unlock" ? ((globalThis.EXECS ||= []).push(a[0]), Promise.resolve({ code: 0 })) : new Promise(() => {}));
export const notify = (n) => { (globalThis.NOTES ||= []).push(n); };
export const props = () => globalThis.PROPS || { crew: "sandbox" };
export const theme = () => new Proxy({}, { get: () => "#808080" });
export const settings = () => ({ dark: !!globalThis.DARK });
const SH = globalThis.SHARED = {};
export const layout = () => ({}); export const shared = (k) => (k in SH ? SH[k] : null); export const setShared = (k, v) => { SH[k] = v; };
export const openOverlay = (s) => { (globalThis.OVERLAYS ||= []).push(s); return "o1"; }; export const closeOverlay = () => null;
export const window = () => ({ fullscreen: false });
export const focused = () => globalThis.FOCUS || null;
EOF
  echo '{"type":"module"}' > "$d/package.json"
  for f in crew draw panel chat photos reactions voice voicespop programs main; do sed -E 's#from "\./([a-z]+)\.js"#from "./\1.mjs"#' "$(mod_dir)/$f.js" > "$d/$f.mjs"; done
  cat > "$d/run.mjs" <<EOF
const { default: Office } = await import("./main.mjs");
const timers = [];
// A retained nested view: its node is what its render gives, so a walk of the office's tree goes into it as into any element.
const cx = { spawn: (fn) => { fn(cx); }, focus_handle: () => ({ focus() {}, is_focused: () => true }), new: (C, p) => { const inst = new C(p); if (inst.init) inst.init(p, cx); return { inst, get node() { return inst.render(cx).node; }, set_props() {}, release: () => true }; }, timer: { after: (ms, fn) => { const t = { ms, fn, at: typeof clock === 'number' ? clock : 0, cancelled: false, cancel() { t.cancelled = true; } }; timers.push(t); return t; } }, notify() {} };
let office;
// A started office whose stage has been measured. Most tests start from one that has finished its first floor.
// herdr hands a cx to one host call, and using it after the call returns throws. A strict cx does the same for the
// calls a test makes: its functions, and those of its timer, throw once alive is false, so a view that keeps a cx and
// uses it later fails here. Each render below gets one and ends it when it returns. The cx of init is an AsyncContext in herdr (it may be held), so init gets the plain one.
const strictCx = () => {
  const s = { alive: true };
  const guard = (o, name) => new Proxy(o, { get: (t, k) => {
    const v = t[k], n = name + "." + String(k);
    if (typeof v === "function") return (...a) => { if (!s.alive) throw new Error("cx is no longer valid: " + n); return v.apply(t, a); };
    return k === "timer" ? guard(v, n) : v;
  } });
  s.cx = guard(cx, "cx");
  return s;
};
const fresh = () => { office = new Office({}, cx); office.init({}, cx); office.size = { width: 1990, height: 1000 }; office.measured = true; timers.length = 0; return office; };
// The programs a render asked for start from a task of their own (programs.js), which herdr runs as soon as the
// render is over: render() runs it too, and renderOnly() leaves it waiting.
const renderOnly = () => { const s = strictCx(); try { return office.render(s.cx); } finally { s.alive = false; } };
const render = () => { try { return renderOnly(); } finally { for (const t of timers.filter((x) => x.fn.name === "startWaiting")) { timers.splice(timers.indexOf(t), 1); t.fn(cx); } } };
// A clock a test moves by hand: the hold before a walk and the time a walk has run are read from Date.now.
let clock = 1e12;
Date.now = () => clock;
const later = (ms) => { clock += ms; };
fresh();
for (let i = 0; i < 40 && !office.shown; i++) render();
timers.length = 0;
const all = (node, out = []) => { out.push(node); for (const k of node.kids) if (k && k.node) all(k.node, out); return out; };
const id = (n) => (n.props.id ? n.props.id[0] : undefined);
const find = (root, name) => all(root.node).find((n) => id(n) === name);
const terms = () => globalThis.TERMS;
$1
EOF
  (cd "$d" && node run.mjs)
}

@test "clicking a running agent's figure selects it in the panel, as its tag does" {
  run office_js '
const calls = [];
office.panel.select = (a) => calls.push(a.name);
const root = render();
find(root, "hit-sheba").props.on_click[0]({}, cx);
find(root, "tag-tsheba").props.on_click[0]({}, cx);
console.log(calls.join(","));'
  [ "$status" -eq 0 ]
  [ "$output" = "sheba,sheba" ]
}

@test "clicking a running agent's figure moves an open chat to that agent, as its tag does" {
  run office_js '
const opened = [];
office.chat = { pane: "p1", office: "p1", address: "tscofield", name: "scofield", agent: {} };
office.open = (a) => opened.push(a.name);
office.panel.select = () => {};
const root = render();
find(root, "hit-sheba").props.on_click[0]({}, cx);
find(root, "tag-tsheba").props.on_click[0]({}, cx);
console.log(opened.join(","));'
  [ "$status" -eq 0 ]
  [ "$output" = "sheba,sheba" ]
}

@test "clicking the figure of someone not running opens the start offer, as their tag does" {
  run office_js '
const root = render();
const before = office.offer;
find(root, "hit-whip").props.on_click[0]({}, cx);
const fromFigure = office.offer && office.offer.person.id;
office.offer = null;
find(root, "tag-whip").props.on_click[0]({}, cx);
console.log(before, fromFigure, office.offer && office.offer.person.id, office.offer.plan.kind);'
  [ "$status" -eq 0 ]
  [ "$output" = "null whip whip spawn" ]
}

@test "clicking Yoda with no session offers loh start with Start and Cancel, and Cancel starts nothing" {
  run office_js '
const root = render();
find(root, "hit-yoda").props.on_click[0]({}, cx);
const o = office.offer;
const bar = render();
console.log(o.plan.kind, o.plan.hint, find(bar, "offer-yes") !== undefined, find(bar, "offer-no") !== undefined);
find(bar, "offer-no").props.on_click[0]({}, cx);
console.log(office.offer);'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "start loh start yoda true true" ]
  [ "${lines[1]}" = "null" ]
}

@test "Matt and Waffles have no figure to click, and no tag action" {
  run office_js '
const root = render();
console.log(find(root, "hit-matt") === undefined, find(root, "hit-dog") === undefined, find(root, "tag-matt").props.on_click === undefined);'
  [ "$status" -eq 0 ]
  [ "$output" = "true true true" ]
}

@test "the figure's click target is small and centred on the person, not across the whole drawing box" {
  run office_js '
const root = render();
const hit = find(root, "hit-sheba").props, box = find(root, "person-sheba").props;
console.log(hit.w[0] < box.w[0] / 3, hit.h[0] < box.h[0] / 3, hit.left[0] < 0, hit.top[0] < 0, hit.left[0] + hit.w[0] > 0, hit.top[0] + hit.h[0] > 0);'
  [ "$status" -eq 0 ]
  [ "$output" = "true true true true true true" ]
}

@test "the name tag sits inside a chain of movers that matches its person's, link for link" {
  run office_js '
const root = render();
const chain = (prefix) => { const out = []; let n = find(root, prefix); while (n) { out.push(n.props.id[0]); n = n.kids.map((k) => k.node).find((k) => k.props.id && k.props.id[0].startsWith(prefix + "-")); } return out.length; };
const insideTag = find(root, "tm-sheba") && all(find(root, "tm-sheba")).some((n) => id(n) === "tag-tsheba");
const insideFigure = all(find(root, "m-sheba")).some((n) => id(n) === "person-sheba");
console.log(chain("m-sheba"), chain("tm-sheba"), insideTag, insideFigure);'
  [ "$status" -eq 0 ]
  [ "$output" = "10 10 true true" ]
}

@test "a walk is handed over in one render: every link has its own start time, and the next render repeats it exactly" {
  run office_js '
const sig = (root, who) => JSON.stringify(all(find(root, who)).filter((n) => n.props.transitions).map((n) => [id(n), n.props.transitions.map((t) => [t[0], t[1].duration, t[1].delay, t[1].easing]), n.props.left[0], n.props.top[0]]));
render();
terms()[1].labels.pr = "9"; terms()[1].status = "done";
render(); later(3000); render(); later(100);
const a = render();
const b = render();
const mine = sig(a, "m-sheba");
const links = JSON.parse(mine);
const real = links.filter((l) => l[1][0][1] > 1);
const delays = real.map((l) => l[1][0][2]);
console.log(real.length > 1, delays[0] === 0, delays.slice(1).every((d, i) => d > delays[i]), mine === sig(b, "m-sheba"));'
  [ "$status" -eq 0 ]
  [ "$output" = "true true true true" ]
}

@test "the tag's chain carries the same transitions as the figure's during a walk" {
  run office_js '
const sig = (root, who) => JSON.stringify(all(find(root, who)).filter((n) => n.props.transitions && /^t?m-/.test(id(n))).map((n) => [id(n).replace(/^tm-/, "m-"), n.props.transitions, n.props.left[0], n.props.top[0]]));
render();
terms()[1].labels.pr = "9"; terms()[1].status = "done";
render(); later(3000); render(); later(100);
const a = render();
console.log(sig(a, "m-sheba") === sig(a, "tm-sheba"), sig(a, "m-sheba").length > 10);'
  [ "$status" -eq 0 ]
  [ "$output" = "true true" ]
}

@test "someone who is not walking has a one millisecond transition on every mover, so a change is a jump and the next walk still animates" {
  run office_js '
const root = render();
const t = all(find(root, "m-sheba")).filter((x) => x.props.transitions && /^m-/.test(id(x)));
console.log(t.length, t.every((x) => x.props.transitions.every((a) => a[1].duration === 1 && !a[1].delay)));'
  [ "$status" -eq 0 ]
  [ "$output" = "10 true" ]
}

@test "a walk's timers only turn the walker or end the gait, and a walk ends after its last leg" {
  run office_js '
render();
terms()[1].labels.pr = "9"; terms()[1].status = "done";
render(); later(3000); render(); later(100); timers.length = 0;
render();
const walk = office.walks.get("sheba");
const total = walk.legs.reduce((s, l) => s + l.ms, 0);
const ms = timers.filter((t) => !t.cancelled && t.ms > 1).map((t) => t.ms);
console.log(walk.legs.length > 1, Math.max(...ms) > total, Math.max(...ms) <= total + 100, ms.length === walk.legs.length);'
  [ "$status" -eq 0 ]
  [ "$output" = "true true true true" ]
}

@test "when the walk is over, the person is drawn at the goal on one millisecond transitions" {
  run office_js '
render();
terms()[1].labels.pr = "9"; terms()[1].status = "done";
render(); later(3000); render(); later(100); timers.length = 0;
render();
const goal = { x: office.walks.get("sheba").goal.x, y: office.walks.get("sheba").goal.y };
timers.filter((t) => !t.cancelled).sort((a, b) => a.ms - b.ms).forEach((t) => t.fn({ notify() {} }));
const root = render();
const w = office.walks.get("sheba");
const m = find(root, "m-sheba");
const t = all(m).filter((x) => x.props.transitions && /^m-/.test(id(x)));
console.log(w.legs.length, w.at.x === goal.x && w.at.y === goal.y, t.length, t.every((x) => x.props.transitions.every((a) => a[1].duration === 1)));'
  [ "$status" -eq 0 ]
  [ "$output" = "0 true 10 true" ]
}

@test "with the panel open and the stage not yet re-measured, the floor is fitted to the room beside it" {
  run office_js '
office.panel.select(terms().length && { address: "tsheba", name: "sheba", status: "working" }, cx);
const root = render();
const floor = find(root, "stage").kids[0].node;
const stageW = office.size.width - 360;
console.log(office.panel.open, floor.props.w[0] <= stageW - 16 + 0.5, floor.props.w[0] > stageW / 2);'
  [ "$status" -eq 0 ]
  [ "$output" = "true true true" ]
}

@test "with the panel closed, the floor fills the stage again" {
  run office_js '
const root = render();
const floor = find(root, "stage").kids[0].node;
console.log(floor.props.w[0] <= office.size.width - 16 + 0.5, floor.props.w[0] > (office.size.width - 360) * 0.9);'
  [ "$status" -eq 0 ]
  [ "$output" = "true true" ]
}

@test "the stage cuts off anything that spills over it, so it is never drawn under the panel" {
  run office_js '
const root = render();
console.log(find(root, "stage").props.overflow_hidden !== undefined);'
  [ "$status" -eq 0 ]
  [ "$output" = "true" ]
}

@test "a new scale at the same shape builds no new floor paths, and a new plan builds them again" {
  run office_js '
for (let i = 0; i < 12; i++) render();
const layer = office.floor.layer;
const n = layer.paths.length, done = layer.done;
office.size = { width: 1003, height: 508 };
for (let i = 0; i < 3; i++) render();
const same = office.floor.layer === layer && layer.paths.length === n;
office.repos = ["api", "web", "docs"];
render();
console.log(done, same, office.floor.layer !== layer);'
  [ "$status" -eq 0 ]
  [ "$output" = "true true true" ]
}

@test "going back to an earlier plan (the panel closing again) reuses its finished floor" {
  run office_js '
for (let i = 0; i < 12; i++) render();
const first = office.floor.layer;
office.repos = ["api", "web", "docs"];
for (let i = 0; i < 3; i++) render();
office.repos = [];
render();
console.log(first.done, office.floor.layer === first, office.floor.layer.done);'
  [ "$status" -eq 0 ]
  [ "$output" = "true true true" ]
}

@test "the first render of a new plan draws no floor, so a start after a reload stays short; the second makes the drawing list" {
  run office_js '
fresh();
render();
const a = office.floor.layer;
render();
const b = office.floor.layer;
console.log(a === null, b !== null && !b.done);'
  [ "$status" -eq 0 ]
  [ "$output" = "true true" ]
}

@test "a floor still being built asks for another render, and stops asking once it is done" {
  run office_js '
fresh();
render();
const first = timers.filter((t) => !t.cancelled).length;
let renders = 1;
// The wake for Yoda, Sara and Waffles (minutes away) is always pending; only the short timers that build the floor are the point here.
const building = () => timers.filter((t) => !t.cancelled && t.ms < 60000);
while (renders < 60) { const t = building().pop(); if (!t) break; timers.splice(timers.indexOf(t), 1); t.fn({ notify() {} }); render(); renders++; }
console.log(first >= 1, office.floor.layer.done, renders < 60, building().length);'
  [ "$status" -eq 0 ]
  [ "$output" = "true true true 0" ]
}

# the lights, and the order of what is drawn on the floor
DARK='globalThis.SHARED["crew-office.lights"] = "off"; fresh();'

@test "with the lights off the night shading is still there on the first render after a screen changes state" {
  run office_js "$DARK"'
for (let i = 0; i < 14; i++) render();
const dim = (root) => all(find(root, "stage")).filter((n) => n.fill === "#060a24a8").length;
const before = dim(render());
terms()[1].status = "blocked";
const after = dim(render());
terms()[1].status = "idle";
const after2 = dim(render());
console.log(before, after, after2);'
  [ "$status" -eq 0 ]
  [ "$output" = "1 1 1" ]
}

@test "a figure's click target is drawn above the night layers and below the tags and room labels" {
  run office_js "$DARK"'
for (let i = 0; i < 14; i++) render();
const root = render();
const floor = find(root, "stage").kids[0].node;
const idx = (pred) => floor.kids.findIndex((k) => pred(k.node));
const has = (k, pred) => all(k).some(pred);
const night = idx((k) => has(k, (n) => n.fill === "#060a24a8"));
const hit = idx((k) => has(k, (n) => id(n) === "hit-sheba"));
const tag = idx((k) => has(k, (n) => id(n) === "tag-tsheba"));
const label = idx((k) => has(k, (n) => n.kids.some((c) => c === "API" || c === "api")));
console.log(night >= 0, hit > night, tag > hit, label > hit, label < tag);'
  [ "$status" -eq 0 ]
  [ "$output" = "true true true true true" ]
}

@test "a walker's tag has a transition on its own body, so settling into its stacked place slides" {
  run office_js '
const tr = (root) => (find(root, "tag-tsheba").props.transitions || []).map((a) => a[1].duration);
const rest = tr(render());
terms()[1].labels.pr = "9"; terms()[1].status = "done";
const walking = tr(render());
console.log(rest.length, walking.length, walking.includes(220));'
  [ "$status" -eq 0 ]
  [ "$output" = "2 2 true" ]
}

@test "a state that flips back within the hold moves nobody, and its render is asked for again only to find out" {
  run office_js '
const walk = () => office.walks.get("sheba");
render();
terms()[1].labels.pr = "9"; terms()[1].status = "done";
render();
const wake = timers.filter((t) => !t.cancelled && !(office.wake && t === office.wake.task)).map((t) => t.ms);
later(500);
terms()[1].status = "working";
render();
later(5000);
render();
console.log(wake.length, wake[0] > 900 && wake[0] < 1100, walk().legs.length, walk().goal === walk().at || (walk().goal.x === walk().at.x && walk().goal.y === walk().at.y));'
  [ "$status" -eq 0 ]
  [ "$output" = "1 true 0 true" ]
}

@test "a walk on its way is not redirected by a flip back: its movers stay as handed over, and the way back starts after it ends" {
  run office_js '
const sig = (root) => JSON.stringify(all(find(root, "m-sheba")).filter((n) => n.props.transitions).map((n) => [id(n), n.props.transitions, n.props.left[0], n.props.top[0]]));
const walk = () => office.walks.get("sheba");
render();
const home = { x: walk().goal.x, y: walk().goal.y };
terms()[1].labels.pr = "9"; terms()[1].status = "done";
render(); later(3000); render(); later(100);
const first = sig(render());
const legs = walk().legs;
terms()[1].status = "working";
later(500); render();
later(4000); const mid = sig(render());
const same = mid === first && walk().legs === legs;
// the walk ends: the timers run, one render at rest follows, and the next sees the old place wanted again, held long enough
later(60000);
timers.filter((t) => !t.cancelled).sort((a, b) => a.ms - b.ms).forEach((t) => t.fn({ notify() {} }));
render(); later(60); timers.filter((t) => !t.cancelled).forEach((t) => t.fn({ notify() {} })); render(); later(60); render();
const back = walk();
console.log(same, back.legs.length > 0, back.goal.x === home.x && back.goal.y === home.y, back.from.x !== home.x || back.from.y !== home.y);'
  [ "$status" -eq 0 ]
  [ "$output" = "true true true true" ]
}

@test "a whole walk, from the hold to the last timer, runs with every render and timer callback on a cx of its own" {
  run office_js '
render();
terms()[1].labels.pr = "9"; terms()[1].status = "done";
render(); later(3000); render(); later(100);
render();
timers.filter((t) => !t.cancelled).sort((a, b) => a.ms - b.ms).forEach((t) => t.fn({ notify() {} }));
render();
console.log(office.walks.get("sheba").legs.length, office.walks.get("sheba").goal === office.walks.get("sheba").at || office.walks.get("sheba").goal.x === office.walks.get("sheba").at.x);'
  [ "$status" -eq 0 ]
  [ "$output" = "0 true" ]
}

@test "officeLog in the props logs each render's figure order and places, and is silent without it" {
  run office_js '
const lines = []; console.error = (x) => lines.push(String(x));
render();
const quiet = lines.length;
globalThis.PROPS = { crew: "sandbox", officeLog: true };
render();
console.log(quiet, lines.length > 0 && lines[0].startsWith("office render "));'
  [ "$status" -eq 0 ]
  [ "$output" = "0 true" ]
}

@test "one render that reads someone's labels or status wrongly draws nobody away from where they stand, and the next render is as before" {
  run office_js '
const fire = () => { const ts = timers.filter((t) => !t.cancelled).sort((a, b) => a.ms - b.ms); timers.length = 0; ts.forEach((t) => t.fn({ notify() {} })); };
const drawn = (root) => { const o = find(root, "m-scofield"); return JSON.stringify([o.props.left, o.props.top, office.walks.get("scofield").at, office.walks.get("scofield").legs.length]); };
const sc = () => terms().find((t) => t.name === "scofield");
sc().status = "idle"; render(); later(3000); render();
sc().labels.place = "kitchen"; render(); later(3000); render(); later(60000); fire(); render(); later(100); fire(); render(); later(5000); render();
const base = drawn(render());
const was = terms();
const strip = (f) => was.map((t) => (t.name === "scofield" ? f({ ...t, labels: { ...t.labels } }) : t));
const variants = {
  noPlace: () => strip((t) => { delete t.labels.place; return t; }),
  noLabels: () => strip((t) => ({ ...t, labels: {} })),
  onlyCrew: () => strip((t) => ({ ...t, labels: { crew: t.labels.crew } })),
  working: () => strip((t) => ({ ...t, status: "working" })),
  gone: () => was.filter((t) => t.name !== "scofield"),
  empty: () => [],
};
const out = [];
for (const [n, f] of Object.entries(variants)) {
  globalThis.TERMS = f();
  const during = drawn(render());
  globalThis.TERMS = was;
  const after = drawn(render());
  out.push(n + ":" + (during === base) + ":" + (after === base));
}
console.log(out.join(" "));'
  [ "$status" -eq 0 ]
  [ "$output" = "noPlace:true:true noLabels:true:true onlyCrew:true:true working:true:true gone:true:true empty:true:true" ]
}

@test "every mover is back at zero in the render before any walk is handed over, also for the walk back after a flip and a walk right after another" {
  run office_js '
const links = (root) => all(find(root, "m-sheba")).filter((n) => /^m-sheba-(g[0-9]+-)?[0-9]/.test(id(n))).map((n) => [n.props.left[0], n.props.top[0], n.props.transitions[0][1].duration]);
const going = (l) => l.some((x) => x[0] !== 0 || x[1] !== 0);
const rest = (l) => l.every((x) => x[0] === 0 && x[1] === 0);
let prev = null, walks = 0, bad = 0;
const R = () => { const l = links(render()); if (going(l) && !(prev && going(prev) && JSON.stringify(l) === JSON.stringify(prev))) { walks++; if (!(prev && rest(prev))) bad++; } prev = l; };
const fire = () => { const ts = timers.filter((t) => !t.cancelled).sort((a, b) => a.ms - b.ms); timers.length = 0; ts.forEach((t) => t.fn({ notify() {} })); };
R();
// out to the desk, and back to the kitchen while still on the way
terms()[1].labels.pr = "9"; terms()[1].status = "done"; R(); later(3000); R(); later(100); R();
later(1000); terms()[1].status = "working"; R();
later(60000); fire(); R(); later(60); fire(); R(); later(100); R();
// the walk back, and out again as soon as it has begun
terms()[1].labels.pr = "9"; terms()[1].status = "done"; R();
later(60000); fire(); R(); later(60); fire(); R(); later(100); R();
later(60000); fire(); R(); later(60); fire(); R(); later(100); R();
console.log(walks, bad);'
  [ "$status" -eq 0 ]
  [ "$output" = "3 0" ]
}

@test "while a new plan builds, the last finished floor stays on screen" {
  run office_js '
const shapes = (root) => all(find(root, "stage")).filter((n) => n.fill && n.fill.length === 7).length;
for (let i = 0; i < 14; i++) render();
const full = shapes(render());
office.size = { width: 1630, height: 1000 };
const during = [];
for (let i = 0; i < 4; i++) during.push(shapes(render()));
console.log(full > 100, during.every((n) => n > 100));'
  [ "$status" -eq 0 ]
  [ "$output" = "true true" ]
}

@test "dragging the window through many shapes does not push the panel-open and panel-closed plans out of the cache" {
  run office_js '
const rounds = (n) => { for (let i = 0; i < n; i++) render(); };
rounds(14);
const closed = office.floor.layer;
office.size = { width: 1630, height: 1000 };
rounds(14);
const open = office.floor.layer;
for (const w of [1250, 1300, 1350, 1400, 1450, 1500, 1550]) { office.size = { width: w, height: 1000 }; rounds(1); }
office.size = { width: 1990, height: 1000 };
render();
const a = office.floor.layer === closed && closed.done;
office.size = { width: 1630, height: 1000 };
render();
console.log(a, office.floor.layer === open && open.done);'
  [ "$status" -eq 0 ]
  [ "$output" = "true true" ]
}

# a cold start: nothing sized from the floor is drawn until the stage's real size is known and the first floor is complete

@test "before herdr has measured the stage, only the bar and a waiting line are drawn" {
  run office_js '
fresh();
office.measured = false;
const root = render();
const stage = find(root, "stage");
const drawn = all(stage).filter((n) => n.fill || /^(person|tag|m|hm|tm)-/.test(id(n) || ""));
console.log(drawn.length, all(stage).some((n) => n.kids.includes("Setting up the office…")), find(root, "totals") !== undefined, office.floor === null || office.floor.layer === null);'
  [ "$status" -eq 0 ]
  [ "$output" = "0 true true true" ]
}

@test "the stage reports its size even while it shows only the waiting line, and that ends the wait" {
  run office_js '
fresh();
office.measured = false;
const stage = find(render(), "stage");
stage.props.on_size_change[0]({ width: 1500, height: 900 }, cx);
console.log(office.measured, office.size.width, office.size.height);'
  [ "$status" -eq 0 ]
  [ "$output" = "true 1500 900" ]
}

@test "once measured, nothing but the waiting line is drawn until the first floor is complete, then floor, people and tags arrive together" {
  run office_js '
fresh();
const stage = (root) => all(find(root, "stage"));
const state = (root) => ({ shapes: stage(root).filter((n) => n.fill && n.fill.length === 7).length, people: stage(root).filter((n) => /^person-/.test(id(n) || "")).length, tags: stage(root).filter((n) => /^tag-/.test(id(n) || "")).length, wait: stage(root).some((n) => n.kids.includes("Setting up the office…")) });
const seen = [];
for (let i = 0; i < 30; i++) seen.push(state(render()));
const firstFull = seen.findIndex((x) => x.shapes > 100);
const before = seen.slice(0, firstFull);
console.log(firstFull > 1, before.every((x) => x.shapes === 0 && x.people === 0 && x.tags === 0 && x.wait), seen[firstFull].people > 5, seen[firstFull].tags > 5, !seen[firstFull].wait);'
  [ "$status" -eq 0 ]
  [ "$output" = "true true true true true" ]
}

@test "a new plan after the first does not bring the waiting line back" {
  run office_js '
for (let i = 0; i < 20; i++) render();
office.size = { width: 1630, height: 1000 };
const wait = [];
for (let i = 0; i < 4; i++) wait.push(all(find(render(), "stage")).some((n) => n.kids.includes("Setting up the office…")));
console.log(wait.join(","));'
  [ "$status" -eq 0 ]
  [ "$output" = "false,false,false,false" ]
}

@test "with the panel open the stage and panel sit in a resizable group, and a drag's end sets the width, within the limits" {
  run office_js '
office.panel.select(office.crewNow.find((a) => a.name === "sheba"), cx);
let root = render();
const g = find(root, "panel");
const split = all(root.node).find((n) => n.props.on_resize);
console.log(!!g, !!split, office.panelW);
split.props.on_resize[0]([1600, 500], cx);
console.log(office.panelW);
split.props.on_resize[0]([1600, 5000], cx);
console.log(office.panelW);
split.props.on_resize[0]([1600, 40], cx);
console.log(office.panelW);'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "true true 360" ]
  [ "${lines[1]}" = "500" ]
  [ "${lines[2]}" = "3300" ]
  [ "${lines[3]}" = "260" ]
}

@test "the panel's Full terminal button opens the agent's own terminal in an overlay window and locks it" {
  run office_js '
const a = office.crewNow.find((c) => c.name === "sheba");
office.panel.select(a, cx);
const btn = find(render(), "panel-full-terminal");
btn.props.on_click[0]({}, cx);
const o = globalThis.OVERLAYS[0];
console.log(!!btn, o.kind, o.layout.children[1].content.terminal === a.address);'
  [ "$status" -eq 0 ]
  [ "$output" = "true window true" ]
}

@test "the notice's Open terminal button opens the Full terminal overlay and docks no split, while the header Terminal button still docks one" {
  run office_js '
terms().find((t) => t.name === "sheba").status = { state: "blocked", kind: "question", msg: "?" };
render();
const a = office.crewNow.find((c) => c.name === "sheba");
office.panel.select(a, cx);
const notice = find(render(), "panel-notice-terminal");
notice.props.on_click[0]({}, cx);
const ov = globalThis.OVERLAYS || [];
const o = ov[0];
const splits = () => (globalThis.RUNS || []).filter(([c]) => c === "pane.split").length;
console.log(!!notice, ov.length, o && o.kind, !!o && o.layout.children[1].content.terminal === a.address, office.panel.host.busy(), splits(), !office.chat);
const head = find(render(), "panel-terminal");
head.props.on_click[0]({}, cx);
console.log(splits(), !!office.chat);'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "true 1 window true true 0 true" ]
  [ "${lines[1]}" = "1 true" ]
}

@test "Full terminal gives the terminal the keyboard, holds the lock once, and a second click opens no second window" {
  run office_js '
const a = office.crewNow.find((c) => c.name === "sheba");
office.panel.select(a, cx);
office.fullTerminal(a, cx);
office.fullTerminal(a, cx);
const focus = (globalThis.RUNS || []).filter(([c, x]) => c === "pane.focus" && x.terminal === a.address).length;
console.log(globalThis.OVERLAYS.length, focus >= 1, /^term-/.test(globalThis.OVERLAYS[0].layout.children[0].content.props.termId), office.panel.host.busy());'
  [ "$status" -eq 0 ]
  [ "$output" = "1 true true true" ]
}

@test "Esc does nothing in the office while a full-terminal window is open" {
  run office_js '
const a = office.crewNow.find((c) => c.name === "sheba");
office.panel.select(a, cx);
office.fullTerminal(a, cx);
const root = render();
let closed = false;
office.panel.close = () => { closed = true; };
root.node.props.on_key_down[0]({ key: "escape" }, { stop_propagation() {}, notify() {} });
console.log(closed);'
  [ "$status" -eq 0 ]
  [ "$output" = "false" ]
}

@test "Esc with the office root focused closes an open chat menu first, and leaves the chat open" {
  run office_js '
const a = office.crewNow.find((c) => c.name === "sheba");
office.panel.select(a, cx);
const root = render();
let closedPanel = false, stops = 0, menuClosed = false;
office.panel.close = () => { closedPanel = true; };
office.panel.menu = { kind: "message", items: [] };
office.panel.closeMenu = () => { menuClosed = true; office.panel.menu = null; };
root.node.props.on_key_down[0]({ key: "escape" }, { stop_propagation() { stops++; }, notify() {} });
console.log(menuClosed, closedPanel, stops);'
  [ "$status" -eq 0 ]
  [ "$output" = "true false 1" ]
}

@test "the full-terminal bar stops a press anywhere on it, so the window cannot be dragged" {
  run office_js '
globalThis.PROPS = { terminalBar: true, agent: { name: "sheba" } };
const bar = new Office({}, cx); bar.init({}, cx);
const root = bar.render(cx);
console.log(id(root.node), !!root.node.props.on_mouse_down, typeof find(root, "term-back").props.on_mouse_down[1]);'
  [ "$status" -eq 0 ]
  [ "$output" = "term-bar true function" ]
}

@test "each office pane has its own divider, the width is kept per picked crew, and the log can shrink so the message box stays" {
  run office_js '
office.panel.select(office.crewNow.find((a) => a.name === "sheba"), cx);
const root = render();
const grp = all(root.node).find((n) => n.props.on_resize);
const log = find(root, "panel-log");
console.log(id(grp), office.panelKey, log.props.min_h[0]);'
  [ "$status" -eq 0 ]
  [ "$output" = "office-split-p1 crew-office.panel-width.sandbox 0" ]
}

@test "the divider's limit comes from the group's own width and stays put while the stage resizes" {
  run office_js '
office.panel.select(office.crewNow.find((a) => a.name === "sheba"), cx);
const max = () => all(render().node).find((n) => n.props.size_range && n.props.size_range.length === 2).props.size_range[1];
const wrap = (r) => all(r.node).find((n) => id(n) === "split-box");
const r = render();
wrap(r).props.on_size_change[0]({ width: 1200, height: 800 }, cx);
const before = max();
office.size = { width: 650, height: 800 };
console.log(before, max());'
  [ "$status" -eq 0 ]
  [ "$output" = "600 600" ]
}

@test "a full-terminal window whose bar never comes up is let go: the keyboard and the lock come back" {
  run office_js '
const a = office.crewNow.find((c) => c.name === "sheba");
office.panel.select(a, cx);
office.fullTerminal(a, cx);
const tick = () => new Promise((r) => setTimeout(r, 5));
render(); const during = office.termOpen;
later(1000); render(); const soon = office.termOpen;
later(5000); render(); await tick();
console.log(during, soon, office.termOpen, office.panel.host.busy(), (globalThis.EXECS || []).join(","));'
  [ "$status" -eq 0 ]
  [ "$output" = "true true false false lock,unlock" ]
}

@test "a full-terminal window whose bar is up keeps its hold past the grace time, and Back lets it go" {
  run office_js '
const { default: Same } = await import("./main.mjs");
const a = office.crewNow.find((c) => c.name === "sheba");
office.panel.select(a, cx);
office.fullTerminal(a, cx);
const barProps = { terminalBar: true, termId: globalThis.OVERLAYS[0].layout.children[0].content.props.termId, loh: "loh", agent: { address: a.address, name: a.name } };
const tick = () => new Promise((r) => setTimeout(r, 5));
globalThis.PROPS = barProps;
const bar = new Same({}, cx); bar.init({}, cx);
globalThis.PROPS = { crew: "sandbox" };
later(9000); render(); const held = office.termOpen;
globalThis.PROPS = barProps;
await bar.close(cx); await tick();
globalThis.PROPS = { crew: "sandbox" };
render();
console.log(held, office.termOpen);'
  [ "$status" -eq 0 ]
  [ "$output" = "true false" ]
}

@test "a reloaded full-terminal bar holds the agent again: a chat closing meanwhile does not unlock it, and Back does" {
  run office_js '
const { default: Reloaded } = await import("./main.mjs?reload");
const a = office.crewNow.find((c) => c.name === "sheba");
const barProps = { terminalBar: true, termId: "term-x", loh: "loh", agent: { address: a.address, name: a.name } };
globalThis.PROPS = barProps;
const bar = new Reloaded({}, cx); bar.init({}, cx);
const tick = () => new Promise((r) => setTimeout(r, 5));
await tick();
const afterInit = (globalThis.EXECS || []).join(",");
globalThis.PROPS = { crew: "sandbox" };
const o = new Reloaded({}, cx); o.init({}, cx);
o.open(a, cx); await tick();
o.closeChat(cx); await tick();
const afterChat = (globalThis.EXECS || []).join(",");
globalThis.PROPS = barProps;
await bar.close(cx); await tick();
console.log(afterInit, "|", afterChat, "|", (globalThis.EXECS || []).join(","));'
  [ "$status" -eq 0 ]
  [ "$output" = "lock | lock | lock,unlock" ]
}

@test "two office panes docking the same agent: the agent is unlocked only when both chats are closed" {
  run office_js '
const a = office.crewNow.find((c) => c.name === "sheba");
office.open(a, cx);
const first = office.chat;
const p1 = globalThis.PANES;
globalThis.PANES = [{ pane: "p2", tab: "u", mod: "crew-office", focused: true }];
const two = new Office({}, cx); two.init({}, cx); two.crewNow = office.crewNow;
two.open(a, cx);
const tick = () => new Promise((r) => setTimeout(r, 5));
await tick();
two.closeChat(cx);
await tick();
const mid = globalThis.EXECS.join(",");
globalThis.PANES = p1;
office.closeChat(cx);
await tick();
console.log(!!two.chat, !!first, mid, globalThis.EXECS.join(","));'
  [ "$status" -eq 0 ]
  [ "$output" = "false true lock lock,unlock" ]
}

@test "an office run as a layout block adopts a saved plan that has no pane, and Full screen never writes over it" {
  run office_js '
const plan = { zoom: false, hide: ["sidebar"], window: false };
const saved = { plan, pane: null };
globalThis.PROPS = { crew: "sandbox" };
globalThis.PANES = [];
globalThis.SHARED["crew-office.fullscreen"] = saved;
const o = new Office({}, cx); o.init({}, cx);
await new Promise((r) => setTimeout(r, 0));
const adopted = o.fs === saved;
o.fs = null;
o.enterFullscreen({ mine: null, zoomed: false }, cx);
console.log(adopted, o.fs === saved, globalThis.SHARED["crew-office.fullscreen"] === saved, (globalThis.RUNS || []).length);'
  [ "$status" -eq 0 ]
  [ "$output" = "true true true 0" ]
}

@test "the blocked Full screen toast says an office is in full screen and how to take it back" {
  run office_js '
globalThis.PANES = [{ pane: "p1", tab: "t", mod: "crew-office", focused: true }, { pane: "p2", tab: "t", mod: "crew-office", focused: false }];
globalThis.PROPS = { crew: "sandbox", pane: "p1" };
globalThis.SHARED["crew-office.fullscreen"] = { plan: { zoom: false, hide: ["sidebar"], window: false }, pane: "p2" };
const o = new Office({}, cx); o.init({}, cx);
o.enterFullscreen({ mine: "p1", zoomed: false }, cx);
console.log(globalThis.NOTES.map((n) => n.body).join("|"));'
  [ "$status" -eq 0 ]
  [ "$output" = "An office is in full screen. Click this office to take it back, or close the other office pane." ]
}

# the floor is a retained view of its own: herdr runs its render when it is told to, not with every render of the office

@test "the office's own render holds no floor shapes: they are in a retained view of their own" {
  run office_js '
for (let i = 0; i < 14; i++) render();
const root = render();
const isEnt = (k) => k && typeof k.inst === "object";
const raw = (n, out = []) => { out.push(n); for (const k of n.kids) if (k && k.node && !isEnt(k)) raw(k.node, out); return out; };
const mine = raw(root.node);
const entity = mine.flatMap((n) => n.kids).filter(isEnt);
const floorNode = entity[0] && entity[0].node;
console.log(entity.length, Math.max(...mine.map((n) => n.kids.length)) < 100, floorNode.kids.length > 100, floorNode.props.size_full !== undefined);'
  [ "$status" -eq 0 ]
  [ "$output" = "1 true true true" ]
}

@test "the floor view fills the floor box with percentage paths, so a new scale needs no new render of it" {
  run office_js '
for (let i = 0; i < 14; i++) render();
const a = office.floorView.inst.render().node;
console.log(JSON.stringify(a.props.left), JSON.stringify(a.props.top), a.props.w, a.props.h);'
  [ "$status" -eq 0 ]
  [ "$output" = "[0] [0] undefined undefined" ]
}

@test "the floor view sits in a box of the floor's own size, the one the people and click targets use" {
  run office_js '
for (let i = 0; i < 14; i++) render();
const root = render();
const stage = find(root, "stage");
const floor = all(stage)[1];
const wrap = floor.kids.map((k) => k.node).find((n) => id(n) === "floor-box");
const fl = floor.props;
const person = find(root, "m-sheba");
console.log(wrap !== undefined, JSON.stringify(wrap.props.w) === JSON.stringify(fl.w), JSON.stringify(wrap.props.h) === JSON.stringify(fl.h), wrap.props.absolute !== undefined, wrap.kids.includes(office.floorView), fl.flex_none !== undefined, fl.w[0] > 0);'
  [ "$status" -eq 0 ]
  [ "$output" = "true true true true true true true" ]
}

@test "steady renders do not ask the floor view to render again" {
  run office_js '
for (let i = 0; i < 14; i++) render();
all(find(render(), "stage"));
globalThis.PROPS = { crew: "sandbox", dir: "/ws" };
const notified = [];
timers.length = 0;
for (let i = 0; i < 6; i++) render();
for (const t of timers.splice(0)) t.fn({ notify: (x) => notified.push(x) });
console.log(notified.includes(office.floorView));'
  [ "$status" -eq 0 ]
  [ "$output" = "false" ]
}

@test "a finished new plan is handed to the floor view, which is asked to render once" {
  run office_js '
for (let i = 0; i < 14; i++) render();
all(find(render(), "stage"));
const first = office.floorView.inst.layer;
office.size = { width: 1630, height: 1000 };
for (let i = 0; i < 16; i++) render();
globalThis.PROPS = { crew: "sandbox", dir: "/ws" };
const notified = [];
for (const t of timers.splice(0)) t.fn({ notify: (x) => notified.push(x) });
office.floorView.inst.render();
console.log(first !== undefined, office.floorView.inst.layer === office.shown.layer, office.shown.layer !== first, notified.filter((x) => x === office.floorView).length);'
  [ "$status" -eq 0 ]
  [ "$output" = "true true true 1" ]
}

@test "the repo list is read and applied though the cx the render passed is long dead (strict cx)" {
  run office_js '
const resolvers = [];
globalThis.PROPS = { crew: "sandbox", dir: "/ws" };
globalThis.EXEC_HOOK = () => new Promise((r) => { resolvers.push(r); });
const kids = [], tasks = [], errors = [];
const mk = () => { const c = { alive: true, notified: 0, dead: [],
  notify() { if (!c.alive) { c.dead.push("notify"); throw new Error("cx is no longer valid"); } c.notified++; },
  spawn(fn) { const child = mk(); kids.push(child); tasks.push(new Promise((ok) => ok(fn(child))).catch((e) => errors.push(e.message)).then(() => { child.alive = false; })); } }; return c; };
const strict = mk();
office.repos = []; office.reposKey = null;
office.loadRepos([], "sandbox", strict);
strict.alive = false;
resolvers[0]({ code: 0, stdout: JSON.stringify([{ name: "api" }, { name: "web" }]) });
await new Promise((r) => setTimeout(r, 0));
resolvers[1]({ code: 0, stdout: JSON.stringify({ idle_minutes: 2 }) });
await new Promise((r) => setTimeout(r, 0));
resolvers[2]({ code: 0, stdout: JSON.stringify({ coordinator: "Mia", reviewer: "Rex", advisor: "Ada", teacher: "Tom", coders: ["Ana"], person: "Dana" }) });
await new Promise((r) => setTimeout(r, 0));
resolvers[3]({ code: 0, stdout: "/ws/.loh/reactions\n" });
await Promise.all(tasks);
console.log(JSON.stringify([office.repos, errors, strict.dead, kids.map((k) => k.notified), office.idleMinutes, office.names.coordinator, office.names.person, office.reactDir]));'
  [ "$status" -eq 0 ]
  [ "$output" = '[["api","web"],[],[],[4],2,"Mia","Dana","/ws/.loh/reactions"]' ]
}

# Scofield's turn ends; nothing in herdr changes after that, so a timer has to bring the office back for the idle time to end.
@test "Scofield stays at his desk after his turn ends and goes to the lounge when the idle time is over, brought back by a timer" {
  run office_js '
const place = () => { const q = office.layoutNow.people.find((p) => p.id === "scofield").place; return q === "kitchen" || q === "lounge" ? "away" : q; };
render();
terms()[0].status = "done";
render();
const at0 = place();
const wake = timers.filter((t) => !t.cancelled && t.ms > 100000).map((t) => t.ms);
later(179000); render();
const before = place();
later(1000); render();
console.log(at0, wake.length, wake[0] > 179000 && wake[0] < 181000, before, place());'
  [ "$status" -eq 0 ]
  [ "$output" = "desk 1 true desk away" ]
}

@test "the idleMinutes prop sets the idle time, and the workspace's setting is used without it" {
  run office_js '
globalThis.PROPS = { crew: "sandbox", idleMinutes: 1 };
const place = () => { const q = office.layoutNow.people.find((p) => p.id === "scofield").place; return q === "kitchen" || q === "lounge" ? "away" : q; };
render();
terms()[0].status = "idle";
render();
later(61000); render();
const withProp = place();
globalThis.PROPS = { crew: "sandbox" };
office.idleMinutes = 5;
later(1000); render();
const settingHolds = place();
later(300000); render();
console.log(withProp, settingHolds, place());'
  [ "$status" -eq 0 ]
  [ "$output" = "away desk away" ]
}

@test "Matt is away until he types in the message box, at his desk for 3 minutes after, with a timer for each hold's end, and away again" {
  run office_js '
const matt = () => office.layoutNow.people.find((p) => p.id === "matt");
render();
const away = matt().place;
office.typed({ notify() {} });
render();
const typing = matt().place;
const wake = timers.filter((t) => !t.cancelled).map((t) => t.ms);
later(19000); render();
const still = matt().place;
later(2000);
office.wake.task.fn({ notify() {} }); render();
const idle = matt().place;
const seatWake = timers.filter((t) => !t.cancelled).map((t) => t.ms).some((m) => m > 158000 && m <= 160100);
later(160000); render();
console.log(away, typing, still, idle, matt().place, wake.some((m) => m > 19000 && m <= 20100), seatWake);'
  [ "$status" -eq 0 ]
  [ "$output" = "lounge matt matt matt lounge true true" ]
}

@test "Matt is at his desk for 3 minutes after focus arrives on a terminal opened from the office, and goes away though it stays focused" {
  run office_js '
const matt = () => office.layoutNow.people.find((p) => p.id === "matt").place;
office.chat = { pane: "p1", office: "p1", address: "tsheba", name: "sheba", agent: {} };
globalThis.FOCUS = { terminal: "tsheba" };
render();
const focused = matt();
later(19000); render();
const still = matt();
later(2000); render();
const mid = matt();
later(160000); render();
const stays = matt();
globalThis.FOCUS = { terminal: "tscofield" }; render();
globalThis.FOCUS = { terminal: "tsheba" }; render();
console.log(focused, still, mid, stays, matt());'
  [ "$status" -eq 0 ]
  [ "$output" = "matt matt matt lounge matt" ]
}

# Hands tapping on a person's figure: the loops of period 260 inside their mover.
HANDS='
const hands = (name) => all(find(render(), "m-" + name)).filter((n) => n.props.loop && n.props.loop[1] && n.props.loop[1].period === 260).length;
const settle = () => { for (let i = 0; i < 6; i++) { timers.filter((t) => !t.cancelled).sort((a, b) => a.ms - b.ms).forEach((t) => { t.cancelled = true; t.fn({ notify() {} }); }); render(); } };
'

@test "an agent summoned from the lounge has no hands on the keys during the hold or the walk, and types once seated" {
  run office_js "$HANDS"'
office.idleMinutes = 1;
terms()[0].status = "idle";
render(); later(120000); render(); later(3000); render(); settle();
const lounge = office.walks.get("scofield").at;
terms()[0].status = "working";
render();
const hold = hands("scofield");
later(3000); render();
const walking = hands("scofield") + ":" + office.walks.get("scofield").legs.length;
const desk = { x: office.layoutNow.people.find((p) => p.id === "scofield").x, y: office.layoutNow.people.find((p) => p.id === "scofield").y };
settle();
const w = office.walks.get("scofield");
console.log(hold, walking.split(":")[0], walking.split(":")[1] > 0, w.at.x === desk.x && w.at.y === desk.y && (lounge.x !== desk.x || lounge.y !== desk.y), hands("scofield"));'
  [ "$status" -eq 0 ]
  [ "$output" = "0 0 true true 2" ]
}

@test "Matt sits and types for 20 s, sits on without typing to 3 minutes with his monitors lit, then dims them on the way to the lounge" {
  run office_js "$HANDS"'
const matt = () => office.screensNow.matt;
render();
const away = hands("matt") + matt();
office.mattLast = clock; render();
const hold = hands("matt") + matt();
later(3000); render(); const walking = hands("matt") + matt();
settle();
const seated = hands("matt") + matt();
later(25000); render();
const idle = hands("matt") + matt();
later(150000); render();
const late = hands("matt") + matt();
later(10000); render();
const leaving = hands("matt") + matt();
later(3000); render(); settle();
const gone = hands("matt") + matt() + office.layoutNow.people.find((p) => p.id === "matt").place;
console.log([away, hold, walking, seated, idle, late, leaving, gone].join(" "));'
  [ "$status" -eq 0 ]
  [ "$output" = "0dim 0dim 0dim 2work 0work 0work 0dim 0dimlounge" ]
}

dim_count='const dim = (root) => all(find(root, "stage")).filter((n) => n.fill === "#060a24a8").length;'

@test "lights start on: no night layers in herdr's dark mode" {
  run office_js 'globalThis.DARK = true; fresh();
for (let i = 0; i < 14; i++) render();
'"$dim_count"'
console.log(office.lights, dim(render()));'
  [ "$status" -eq 0 ]
  [ "$output" = "true 0" ]
}

@test "lights off in herdr's light mode draws the night layers" {
  run office_js 'globalThis.DARK = false; globalThis.SHARED["crew-office.lights"] = "off"; fresh();
for (let i = 0; i < 14; i++) render();
'"$dim_count"'
console.log(office.lights, dim(render()));'
  [ "$status" -eq 0 ]
  [ "$output" = "false 1" ]
}

@test "the toggle flips the lights and the button and L both use it, and the choice is saved" {
  run office_js '
for (let i = 0; i < 14; i++) render();
const label = () => find(render(), "lights").kids.join("");
const a = label();
find(render(), "lights").props.on_click[0]({}, cx);
const b = [office.lights, label(), globalThis.SHARED["crew-office.lights"]];
find(render(), "root").props.on_key_down[0]({ key: "l", modifiers: {} }, { stop_propagation() {}, notify() {} });
console.log(a, b.join("/"), office.lights, globalThis.SHARED["crew-office.lights"]);'
  [ "$status" -eq 0 ]
  [ "$output" = "Lights off false/Lights on/off true on" ]
}

@test "the remembered lights value is read back at start" {
  run office_js 'globalThis.SHARED["crew-office.lights"] = "off"; fresh(); const off = office.lights;
globalThis.SHARED["crew-office.lights"] = "on"; fresh(); const on = office.lights;
delete globalThis.SHARED["crew-office.lights"]; fresh();
console.log(off, on, office.lights);'
  [ "$status" -eq 0 ]
  [ "$output" = "false true true" ]
}

# `loh office lights on|off`: the ping's answer carries the choice, a stamp not seen yet is applied like the button.
lights_ping='
const answer = { out: "" };
globalThis.EXEC_HOOK = (c, a) => Promise.resolve(a[0] === "office-ping" ? { code: 0, stdout: answer.out, stderr: "" } : { code: 1, stdout: "", stderr: "" });
for (const t of terms()) t.cwd = "/ws/" + t.name;
const ping = async () => { office.pingAt = 0; render(); await Promise.resolve(); await Promise.resolve(); await Promise.resolve(); };'

@test "a lights record from loh switches the lights once, whatever the button did, and a newer one wins again" {
  run office_js "$lights_ping"'
await ping();
const none = office.lights;
answer.out = "lights off 100\n"; await ping();
const off = office.lights, saved = globalThis.SHARED["crew-office.lights"];
find(render(), "lights").props.on_click[0]({}, cx);
await ping();
const button = office.lights;
answer.out = "lights off 101\n"; await ping();
const again = office.lights;
answer.out = "lights on 102\n"; await ping();
console.log(none, off, saved, button, again, office.lights, globalThis.SHARED["crew-office.lights"]);'
  [ "$status" -eq 0 ]
  [ "$output" = "true false off true false true on" ]
}

@test "the ping says what the office shows, so the button reaches loh office lights" {
  run office_js "$lights_ping"'
const args = [];
const hook = globalThis.EXEC_HOOK;
globalThis.EXEC_HOOK = (c, a, o) => { if (a[0] === "office-ping") args.push(a.join(" ").replace(/ --renders .*/, "")); return hook(c, a, o); };
await ping();
find(render(), "lights").props.on_click[0]({}, cx);
await ping();
console.log(args.join("|"));'
  [ "$status" -eq 0 ]
  [ "$output" = "office-ping --lights on|office-ping --lights off" ]
}

@test "a lights choice from loh redraws the main view through the spawned cx, not the dead render one" {
  run office_js "$lights_ping"'
await ping();
globalThis.PROPS = { crew: "sandbox", dir: "/ws" };
const notified = [];
const spawned = { notify(v) { notified.push("spawned"); }, spawn() {} };
const renderCx = { notify() { notified.push("render"); }, spawn(fn) { return Promise.resolve(fn(spawned)); } };
answer.out = "lights off 100\n";
office.pingAt = 0;
await office.pingLoh([], Date.now(), renderCx); await Promise.resolve(); await Promise.resolve(); await Promise.resolve();
console.log(office.lights, notified.join(","));'
  [ "$status" -eq 0 ]
  [ "$output" = "false spawned" ]
}

@test "with no props.dir and agent folders that move, an applied command is not applied again after the button" {
  run office_js "$lights_ping"'
answer.out = "lights off 100\n"; await ping();
find(render(), "lights").props.on_click[0]({}, cx);
for (const t of terms()) t.cwd = "/ws/.worktrees/" + t.name;
await ping();
const keys = Object.keys(globalThis.SHARED).filter((k) => k.startsWith("crew-office.lights-seen")).join(",");
console.log(keys, office.lights);'
  [ "$status" -eq 0 ]
  [ "$output" = "crew-office.lights-seen true" ]
}

@test "two crews' offices do not undo each other's lights after a reload: one seen key, only a larger stamp applies" {
  run office_js "$lights_ping"'
answer.out = "lights off 200\n"; await ping();
find(render(), "lights").props.on_click[0]({}, cx);
fresh(); for (const t of terms()) t.cwd = "/wsA/" + t.name;
answer.out = "lights off 100\n"; await ping();
console.log(office.lights, globalThis.SHARED["crew-office.lights-seen"]);'
  [ "$status" -eq 0 ]
  [ "$output" = "true 200" ]
}

@test "a stale office does not lower the shared seen stamp" {
  run office_js "$lights_ping"'
globalThis.SHARED["crew-office.lights-seen"] = "500";
answer.out = "lights off 600\n"; await ping();
const a = globalThis.SHARED["crew-office.lights-seen"];
office.lightsSeen = "100";
globalThis.SHARED["crew-office.lights-seen"] = "900";
answer.out = "lights off 200\n"; await ping();
console.log(a, globalThis.SHARED["crew-office.lights-seen"]);'
  [ "$status" -eq 0 ]
  [ "$output" = "600 900" ]
}

@test "the ping sends the stamp it last applied, once there is one" {
  run office_js "$lights_ping"'
const args = [];
const hook = globalThis.EXEC_HOOK;
globalThis.EXEC_HOOK = (c, a, o) => { if (a[0] === "office-ping") args.push(a.join(" ").replace(/ --renders .*/, "")); return hook(c, a, o); };
await ping();
answer.out = "lights off 100\n"; await ping();
await ping();
console.log(args.join("|"));'
  [ "$status" -eq 0 ]
  [ "$output" = "office-ping --lights on|office-ping --lights on|office-ping --lights off --seen 100" ]
}

@test "the stamp already applied is kept over a reload, so an old record does not undo the button" {
  run office_js "$lights_ping"'
answer.out = "lights off 100\n"; await ping();
find(render(), "lights").props.on_click[0]({}, cx);
fresh();
for (const t of terms()) t.cwd = "/ws/" + t.name;
await ping();
console.log(office.lights, globalThis.SHARED["crew-office.lights"]);'
  [ "$status" -eq 0 ]
  [ "$output" = "true on" ]
}

@test "a ping answer that is not a lights record changes nothing" {
  run office_js "$lights_ping"'
for (const junk of ["", "hello", "lights dim 5", "lights off", "lights off x"]) { answer.out = junk; await ping(); }
console.log(office.lights);'
  [ "$status" -eq 0 ]
  [ "$output" = "true" ]
}

@test "lightsSignal reads the record from the ping's output and skips a stamp already seen" {
  command -v node >/dev/null || skip "node not installed"
  run node --input-type=module -e '
import { lightsSignal } from "'"$REPO_ROOT"'/office/crew-office/crew.js";
const j = (v) => JSON.stringify(v);
console.log([
  j(lightsSignal("lights off 100\n", "")),
  j(lightsSignal("lights on 7\n", "6")),
  j(lightsSignal("lights off 100\n", "100")),
  j(lightsSignal("", "")),
  j(lightsSignal("lights dim 5", "")),
  j(lightsSignal("lights off", "")),
  j(lightsSignal(null, "")),
  j(lightsSignal("noise\nlights off 9\n", null)),
  j(lightsSignal("lights off 5\n", "6")),
  j(lightsSignal("lights off 1000000000000000000001\n", "1000000000000000000000")),
].join(" "))'
  [ "$status" -eq 0 ]
  [ "$output" = '{"on":false,"stamp":"100"} {"on":true,"stamp":"7"} null null null null null {"on":false,"stamp":"9"} null {"on":false,"stamp":"1000000000000000000001"}' ]
}

# The repo list is read again every minute, not only when the workspace, folder or crew size changes.
repos_probe='
globalThis.PROPS = { crew: "sandbox", dir: "/ws" };
const calls = []; let reply = { code: 0, stdout: JSON.stringify([{ name: "api" }]) };
globalThis.EXEC_HOOK = (c, a) => { calls.push(a.join(" ")); return Promise.resolve(a.includes("--repos") ? reply : { code: 1 }); };
const tasks = [];
const cx2 = { notify() {}, spawn(fn) { tasks.push(fn({ notify() {}, spawn: cx2.spawn })); } };
const ask = async () => { office.loadRepos([], "sandbox", cx2); await Promise.all(tasks.splice(0)); };
const asks = () => calls.filter((x) => x.includes("--repos")).length;
office.repos = []; office.reposKey = null; office.reposAt = 0;'

@test "a repo added to the manifest is picked up once the minute is up, and a removed one is dropped" {
  run office_js "$repos_probe"'
await ask();
reply = { code: 0, stdout: JSON.stringify([{ name: "api" }, { name: "mieru" }]) };
later(60000); await ask();
const added = office.repos.join(",");
reply = { code: 0, stdout: JSON.stringify([{ name: "mieru" }]) };
later(60000); await ask();
console.log(added, office.repos.join(","));'
  [ "$status" -eq 0 ]
  [ "$output" = "api,mieru mieru" ]
}

@test "no repo call is made before the minute is up, and a change of crew size asks at once" {
  run office_js "$repos_probe"'
await ask();
later(59000); await ask(); await ask();
const early = asks();
office.loadRepos([{ name: "x", cwd: "/ws" }], "sandbox", cx2); await Promise.all(tasks.splice(0));
const resized = asks();
later(1000); await ask();
console.log(early, resized);'
  [ "$status" -eq 0 ]
  [ "$output" = "1 2" ]
}

@test "a failed repo call keeps the last list, and is tried again a minute later" {
  run office_js "$repos_probe"'
await ask();
reply = { code: 1, stdout: "" };
later(60000); await ask();
const kept = office.repos.join(",");
reply = { code: 0, stdout: JSON.stringify([{ name: "api" }, { name: "web" }]) };
later(60000); await ask();
console.log(kept, office.repos.join(","), asks());'
  [ "$status" -eq 0 ]
  [ "$output" = "api api,web 3" ]
}

@test "a render before the minute is up asks for a render at its end" {
  run office_js "$repos_probe"'
await ask();
timers.length = 0; office.wake = null;
later(20000); office.loadRepos([], "sandbox", cx2);
const t = timers.filter((x) => !x.cancelled).map((x) => x.ms);
console.log(t.some((ms) => ms > 39000 && ms <= 41000), asks());'
  [ "$status" -eq 0 ]
  [ "$output" = "true 1" ] || { echo "GOT: $output" >&2; false; }
}

@test "no walk reuses the link elements of the walk before it, and its links already exist at rest, so each one animates from zero" {
  run office_js '
const ids = (root, who) => all(find(root, who)).map(id).filter((x) => x && x !== who && x.startsWith(who + "-")).sort().join(",");
render();
terms()[1].labels.pr = "9"; terms()[1].status = "done";
render(); later(3000); timers.length = 0;
render(); later(100);
const one = render();
const a = ids(one, "m-sheba"), ta = ids(one, "tm-sheba");
timers.filter((t) => !t.cancelled).sort((x, y) => x.ms - y.ms).forEach((t) => t.fn({ notify() {} }));
const rest = render(); later(2000); const rest2 = render();
const b = ids(rest2, "m-sheba");
terms()[1].labels.note = "escalation:x";
render(); later(3000);
render(); later(100);
const two = render();
const c = ids(two, "m-sheba"), tc = ids(two, "tm-sheba");
const share = (x, y) => x.split(",").filter((i) => y.split(",").includes(i)).length;
console.log(a.split(",").length, share(a, c), share(ids(rest2, "m-sheba"), c) === c.split(",").length, share(ta, tc), ids(rest, "m-sheba") === b);'
  [ "$status" -eq 0 ]
  [ "$output" = "9 0 true 0 true" ]
}

@test "a copy whose source reports its real folder finds its own pane under the mods/ entry that leads to it" {
  run office_js '
globalThis.PANES = [{ pane: "p1", tab: "t", mod: "crew-office", focused: false }, { pane: "p9", tab: "t", mod: "crew-office-test", focused: true }];
globalThis.EXEC_HOOK = (c, a) => Promise.resolve(c === "sh" ? { code: 0, stdout: "own\t/x\ncrew-office-test\t/x\ncrew-office\t/y\n", stderr: "" } : { code: 0 });
fresh();
await new Promise((r) => setTimeout(r, 0));
office.open(terms()[1], cx);
console.log(office.chat && office.chat.office);'
  [ "$status" -eq 0 ]
  [ "$output" = "p9" ]
}

@test "full-screen recovery waits for the name: a copy named by a scan does not adopt another mod's saved plan" {
  run office_js '
globalThis.PANES = [{ pane: "p1", tab: "t", mod: "crew-office", focused: true }, { pane: "p9", tab: "t", mod: "crew-office-test", focused: false }];
globalThis.PROPS = { crew: "sandbox" };
globalThis.SHARED["crew-office.fullscreen"] = { plan: { zoom: false, hide: ["sidebar"], window: false }, pane: "p1" };
globalThis.EXEC_HOOK = (c) => Promise.resolve(c === "sh" ? { code: 0, stdout: "own\t/x\ncrew-office-test\t/x\ncrew-office\t/y\n", stderr: "" } : { code: 0 });
const o = new Office({}, cx); o.init({}, cx);
const before = o.fs;
await new Promise((r) => setTimeout(r, 0));
console.log(before, o.fs, (globalThis.RUNS || []).length);'
  [ "$status" -eq 0 ]
  [ "$output" = "null null 0" ]
}

@test "a coder leaving the kitchen for ping pong keeps its mug until it sets off, though the layout already says ping pong" {
  run office_js '
const fire = () => { for (const t of timers.slice()) if (!t.cancelled && !t.done && t.at + t.ms <= clock) { t.done = true; t.fn(cx); } };
const paths = (root) => all(find(root, "person-sheba")).filter((n) => n.props.size_full).length;
const spot = () => office.layoutNow.people.find((p) => p.id === "sheba").place;
render();
terms()[1].labels.pr = "9"; terms()[1].status = "done";
let kitchen = 0, flipped = 0, drawn = new Set();
for (let i = 0; i < 80; i++) {
  later(500); fire();
  const r = render(), w = office.walks.get("sheba");
  const standing = w.legs.length === 0 && !w.settling && !w.arming;
  if (standing && spot() === "kitchen" && w.at.y > 150) { kitchen++; drawn.add(paths(r)); }
  if (standing && spot() === "pong" && w.at.x < 250) { flipped++; drawn.add(paths(r)); }
}
console.log(kitchen > 0, flipped > 0, drawn.size);'
  [ "$status" -eq 0 ]
  [ "$output" = "true true 1" ]
}

@test "a rest render that was cut off hands over no walk: the render after it draws the rest frame and the one after that hands the walk over" {
  run office_js '
console.error = () => {}; // the office logs the render that did not finish
const fire = () => { for (const t of timers.slice()) if (!t.cancelled && !t.done && t.at + t.ms <= clock) { t.done = true; t.fn(cx); } };
const w = () => office.walks.get("sheba");
render();
terms()[1].labels.pr = "9"; terms()[1].status = "done";
let n = 0;
while (!(w().legs.length > 0) && n++ < 200) { later(250); fire(); render(); }
terms()[1].status = "working";
while (!w().settling && n++ < 600) { later(250); fire(); if (!w().settling) render(); }
const arrived = w().settling;
// The render that draws the rest frame is cut off at the deadline: it ran motion() and never finished.
const frame = office.frame; office.frame = () => { throw new Error("deadline"); };
try { render(); } catch (_) { /* cut off */ }
office.frame = frame;
later(1); render();
const afterCutOff = w().legs.length + (w().arming ? 1 : 0);
later(1); render();
const armed = !!w().arming && w().legs.length === 0;
later(1); render();
console.log(arrived, afterCutOff, armed, w().legs.length > 0);'
  [ "$status" -eq 0 ]
[ "$output" = "true 0 true true" ]
}

@test "someone whose place changes in the same render as a new scale and floor stays where they stood, carried with their room, then walks there once the rest frame was drawn" {
  run office_js '
const fire = () => { for (const t of timers.slice()) if (!t.cancelled && !t.done && t.at + t.ms <= clock) { t.done = true; t.fn(cx); } };
const w = () => office.walks.get("sheba");
render(); later(3000); render();
const before = { ...w().at };
const goalBefore = { ...w().goal };
const roomOf = (L, p) => L.rooms.find((q) => p.x >= q.x && p.x <= q.x + q.w && p.y >= q.y && p.y <= q.y + q.h);
const roomBefore = roomOf(office.motionL, before);
const offBefore = { x: before.x - (roomBefore.x + roomBefore.w / 2), y: before.y - (roomBefore.y + roomBefore.h / 2) };
// The chat closes as she leaves: a new scale and floor, and a new place, in one render.
office.size = { width: 1600, height: 1000 };
terms()[1].labels.pr = "9"; terms()[1].status = "done";
render();
const rn = office.motionL.rooms.find((q) => q.key === roomBefore.key);
const off = { x: w().at.x - (rn.x + rn.w / 2), y: w().at.y - (rn.y + rn.h / 2) };
const stayed = Math.abs(off.x - offBefore.x) < 0.01 && Math.abs(off.y - offBefore.y) < 0.01 && w().legs.length === 0 && !w().arming;
const restDrawnAfterSnap = w().restDrawn;
let armedBeforeDrawn = false, walked = false, n = 0;
while (!walked && n++ < 200) {
  later(100); fire();
  const wasDrawn = w().restDrawn;
  render();
  if (w().arming && !wasDrawn && w().resting === false && n === 1) armedBeforeDrawn = true;
  if (w().legs.length > 0) walked = true;
}
const goal = office.layoutNow.people.find((p) => p.id === "sheba");
const last = w().legs[w().legs.length - 1];
const end = last ? { x: last.x !== undefined ? last.x : last.to.x, y: last.y !== undefined ? last.y : last.to.y } : null;
console.log(stayed, restDrawnAfterSnap, armedBeforeDrawn, walked, goal.x !== goalBefore.x || goal.y !== goalBefore.y);'
  [ "$status" -eq 0 ]
  [ "$output" = "true true false true true" ] || { echo "GOT: $output" >&2; false; }
}

@test "a new scale alone still puts everyone in place without a walk" {
  run office_js '
const w = () => office.walks.get("sheba");
render(); later(3000); render();
office.size = { width: 1600, height: 1000 };
render();
const goal = office.layoutNow.people.find((p) => p.id === "sheba");
console.log(w().at.x === goal.x && w().at.y === goal.y, w().legs.length, !!w().arming, w().resting);'
  [ "$status" -eq 0 ]
  [ "$output" = "true 0 false false" ]
}

@test "a walk's transition policies are drawn on zeroed movers one render before its offsets, so no mover changes policy and value together" {
  run office_js '
const links = (root) => all(find(root, "m-sheba")).filter((n) => /^m-sheba-g[0-9]+-[0-9]/.test(id(n))).map((n) => ({ id: id(n), off: [n.props.left[0], n.props.top[0]], pol: JSON.stringify(n.props.transitions) }));
const base = (r) => { const n = find(r, "m-sheba"); return n.props.left[0] + "," + n.props.top[0]; };
let r0 = render(); const origin = base(r0); let rest = links(r0);
terms()[1].labels.pr = "9"; terms()[1].status = "done";
render(); later(3000);
const frames = [], bases = [];
for (let i = 0; i < 4; i++) { const r = render(); frames.push(links(r)); bases.push(base(r)); later(100); }
const moving = (l) => l.some((x) => x.off[0] !== 0 || x.off[1] !== 0);
const timed = (l) => l.some((x) => JSON.parse(x.pol)[0][1].duration > 1);
const go = frames.find(moving), arm = frames.find((l) => timed(l) && !moving(l));
const zero = (l) => l.every((x) => x.off[0] === 0 && x.off[1] === 0);
const samePol = (a, b) => a.every((x, i) => x.id === b[i].id && x.pol === b[i].pol);
const gi = frames.indexOf(go);
console.log(bases.slice(0, gi).every((b) => b === origin), !!arm, !!go, arm && zero(arm), arm && go && samePol(arm, go), arm && !samePol(rest, arm));'
  [ "$status" -eq 0 ]
  [ "$output" = "true true true true true true" ] || { echo "GOT: $output" >&2; false; }
}

@test "the floor is drawn as a picture once its SVG is written to herdr's folder, and by the floor view until then or if it cannot be" {
  run office_js '
const fs = await import("node:fs/promises");
const os = await import("node:os");
const home = await fs.mkdtemp(os.tmpdir() + "/loh-home-");
const views = (root) => all(root.node).filter((n) => id(n) === "floor-box").map((n) => n.kids.length + ":" + (n.kids[0] && n.kids[0].node ? "div" : "?"));
// A home it cannot write to (a file where the folder should go): the floor view keeps drawing.
await fs.writeFile(home + "/afile", "x");
office.pics.clear(); globalThis.APP_HOME = home + "/afile"; globalThis.IMAGES = [];
const tick = () => { for (const t of timers.splice(0)) if (!t.cancelled && t.ms === 1) t.fn(cx); };
render(); tick(); await new Promise((r) => setTimeout(r, 30)); render();
const noFile = globalThis.IMAGES.length;
// A home it can write to: the first render asks for the file, a later one draws it.
office.pics.clear(); globalThis.APP_HOME = home; globalThis.IMAGES = [];
render();
const before = globalThis.IMAGES.length;
tick();
await new Promise((r) => setTimeout(r, 80));
render();
const names = (await fs.readdir(home + "/crew-office-floors/crew-office")).filter((f) => /^crew-office-floor-[0-9a-f]{8}\.svg$/.test(f));
const text = names.length ? await fs.readFile(home + "/crew-office-floors/crew-office/" + names[0], "utf8") : "";
// The picture is drawn at its own size, a whole number of pixels a world unit, 2 to 6.
const size = /width="([0-9.]+)" height="([0-9.]+)"/.exec(text);
const per = size ? Number(size[1]) / Number(/viewBox="0 0 ([0-9.]+) /.exec(text)[1]) : 0;
console.log(noFile, before, globalThis.IMAGES.length, names.length, globalThis.IMAGES[0] === "crew-office-floors/crew-office/" + names[0], text.startsWith("<svg") && text.endsWith("</svg>"), Math.abs(per - Math.round(per)) < 0.01 && per >= 2 && per <= 6);'
  [ "$status" -eq 0 ]
  [ "$output" = "0 0 1 1 true true true" ]
}

@test "no more than a dozen floor pictures stay in this copy's folder, the one just written among them, and nothing else, another copy's folder included, is touched" {
  run office_js '
const fs = await import("node:fs/promises");
const os = await import("node:os");
const home = await fs.mkdtemp(os.tmpdir() + "/loh-home-");
await fs.mkdir(home + "/crew-office-floors/crew-office", { recursive: true });
await fs.mkdir(home + "/crew-office-floors/other-copy", { recursive: true });
await fs.writeFile(home + "/crew-office-floors/other-copy/crew-office-floor-00000000.svg", "theirs");
for (let i = 0; i < 20; i++) await fs.writeFile(home + "/crew-office-floors/crew-office/crew-office-floor-" + String(i).padStart(8, "0") + ".svg", "old");
await fs.writeFile(home + "/crew-office-floors/crew-office/notes.txt", "mine");
office.pics.clear(); globalThis.APP_HOME = home; globalThis.IMAGES = [];
render();
for (const t of timers.splice(0)) if (!t.cancelled && t.ms === 1) t.fn(cx);
await new Promise((r) => setTimeout(r, 120));
const names = await fs.readdir(home + "/crew-office-floors/crew-office");
const theirs = await fs.readdir(home + "/crew-office-floors/other-copy");
const svgs = names.filter((f) => f.endsWith(".svg"));
console.log(svgs.length <= 12, svgs.filter((f) => !/^crew-office-floor-0000/.test(f)).length === 1, names.includes("notes.txt"), theirs.length === 1);'
  [ "$status" -eq 0 ]
  [ "$output" = "true true true true" ]
}

# ---- toasts (ticket #93) ----

TOAST_HELPERS='
const text = (n) => n.kids.filter((k) => typeof k === "string");
const toasts = (root) => all(root.node).filter((n) => /^toast-/.test(id(n) || ""));
const lines = (n) => all(n).flatMap(text);
const block = (i, kind, msg) => { terms()[i].status = { state: "blocked", kind, msg }; };
'

@test "a coder that blocks on a permission gets a toast with its name, the whole text and the permission colour" {
  run office_js "$TOAST_HELPERS"'
render();
const msg = "Bash: " + "x".repeat(150);
block(1, "permission", msg);
const t = toasts(render());
console.log(t.length, lines(t[0]).join("|") === "Sheba needs you|permission: " + msg + "|Toast, chimed · click to open", t[0].props.border_color[0]);'
  [ "$status" -eq 0 ]
  [ "$output" = "1 true #e7a43a" ]
}

@test "a question is blue, an escalation pink, and the toasts are the newest first" {
  run office_js "$TOAST_HELPERS"'
render();
block(2, "question", "Which?");
render();
terms()[1].labels.note = "escalation:stuck on review";
const t = toasts(render());
console.log(t.map((n) => lines(n)[0] + "@" + n.props.border_color[0]).join(","));'
  [ "$status" -eq 0 ]
  [ "$output" = "Sheba escalates@#d0509f,Sucre needs you@#4f8ff0" ]
}

@test "no toast shows for what was already pending when the office opened" {
  run office_js "$TOAST_HELPERS"'
fresh();
block(1, "permission", "Bash: ls");
console.log(toasts(render()).length, toasts(render()).length);'
  [ "$status" -eq 0 ]
  [ "$output" = "0 0" ]
}

@test "a toast goes 7 s after it came, and the office asks to be drawn again then" {
  run office_js "$TOAST_HELPERS"'
render();
block(1, "question", "A?");
timers.length = 0;
const a = toasts(render()).length;
// (One timer is kept, the earliest wanted: a render for any reason asks for the next again.)
const wake = office.wake ? [office.wake.at - Date.now()].filter((ms) => ms <= 7005) : [];
const solid = () => toasts(render()).filter((n) => n.props.opacity[0] === 1).length;
later(6999); const b = solid();
later(1); const c = solid();
later(249); const d = toasts(render()).length;
later(1); const e = toasts(render()).length;
console.log(a, wake.length > 0, b, c, d, e);'
  [ "$status" -eq 0 ]
  [ "$output" = "1 true 1 0 1 0" ]
}

@test "at most 3 toasts show at once" {
  run office_js "$TOAST_HELPERS"'
terms().push(...["amy", "bo", "cy"].map((n) => ({ address: "t" + n, name: n, state: "live", agent: "claude", status: "working", labels: { crew: "sandbox", role: "reviewer" } })));
render();
for (const t of terms()) t.status = { state: "blocked", kind: "question", msg: "?" };
const at = toasts(render()).length;
later(300);
console.log(office.toasts.list.length, at, toasts(render()).length);'
  [ "$status" -eq 0 ]
  [ "$output" = "3 6 3" ]
}

@test "clicking a toast opens that agent's chat, as clicking the person does, and the toast goes" {
  run office_js "$TOAST_HELPERS"'
const opened = [];
office.panel.select = (a) => opened.push("select:" + a.name);
office.open = (a) => opened.push("open:" + a.name);
office.chat = { pane: "p1", office: "p1", address: "tscofield", name: "scofield", agent: {} };
render();
block(1, "permission", "Bash: ls");
const root = render();
const t = toasts(root)[0];
t.props.on_click[0]({}, cx);
console.log(opened.join(","), toasts(render()).length);'
  [ "$status" -eq 0 ]
  [ "$output" = "select:sheba,open:sheba 0" ]
}

@test "the office tells loh it is open at once, then every 5 s, from the agents' folder" {
  run office_js '
const calls = [];
globalThis.EXEC_HOOK = (c, a, o) => { calls.push([a[0], o && o.cwd]); return Promise.resolve({ code: 0, stdout: "", stderr: "" }); };
for (const t of terms()) t.cwd = "/ws/" + t.name;
office.pingAt = 0;
render(); render();
const first = calls.filter((c) => c[0] === "office-ping").length;
later(4999); render();
const mid = calls.filter((c) => c[0] === "office-ping").length;
later(1); render();
const last = calls.filter((c) => c[0] === "office-ping");
console.log(first, mid, last.length, last[0][1]);'
  [ "$status" -eq 0 ]
  [ "$output" = "1 1 2 /ws/scofield" ]
}

@test "a toast has the prototype's .toast metrics: 280 wide, a 4px edge, 8px radius, padding 7px 10px, 12.5px text on a 1.35 line, a bold head, an 11.5px hint" {
  run office_js "$TOAST_HELPERS"'
render();
block(1, "question", "Which?");
render(); later(100);
const t = toasts(render())[0];
const p = t.props;
const [head, body, hint] = t.kids.map((k) => k.node.props);
console.log(p.w[0], p.border_l[0], p.rounded[0], p.px[0], p.py[0], p.gap[0], p.shadow_lg !== undefined);
console.log(head.text_size[0], head.line_height[0], head.font_bold !== undefined, body.text_size[0], body.line_height[0], body.font_bold === undefined, hint.text_size[0], hint.line_height[0]);'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "280 4 8 10 7 1 true" ]
  [ "${lines[1]}" = "12.5 16.875px true 12.5 16.875px true 11.5 15.525px" ]
}

@test "the toast is the light card while the lights are on and the dark card while they are off, whatever herdr's theme" {
  run office_js "$TOAST_HELPERS"'
const colours = () => { const t = toasts(render())[0]; const k = t.kids.map((x) => x.node.props.text_color[0]); return [t.props.bg[0], ...k].join(" "); };
render();
block(1, "question", "Which?");
render(); later(100);
const out = [];
for (const d of [false, true]) {
  globalThis.DARK = d;
  office.lights = true; out.push(colours());
  office.lights = false; out.push(colours());
}
out.forEach((x) => console.log(x));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "#ffffff #151a24 #151a24 #5b6272" ]
  [ "${lines[1]}" = "#222937 #e3e8f0 #e3e8f0 #9ba5b8" ]
  [ "${lines[2]}" = "#ffffff #151a24 #151a24 #5b6272" ]
  [ "${lines[3]}" = "#222937 #e3e8f0 #e3e8f0 #9ba5b8" ]
}

@test "the edge colours are the prototype's --st-q, --st-perm, --st-esc and --st-idle" {
  run office_js "$TOAST_HELPERS"'
terms().push(...["amy", "bo"].map((n) => ({ address: "t" + n, name: n, state: "live", agent: "claude", status: "working", labels: { crew: "sandbox", role: "reviewer" } })));
render();
block(1, "permission", "a"); block(2, "question", "b"); terms()[3].labels.note = "escalation:c"; terms()[4].labels.note = "undelivered:d";
console.log(toasts(render()).map((n) => n.props.border_color[0]).sort().join(" "));'
  [ "$status" -eq 0 ]
  [ "$output" = "#4f8ff0 #aab2bf #d0509f #e7a43a" ]
}

@test "a toast slides and fades: it is drawn faded and 8px up when it comes, in place a moment later, and it fades out before it goes" {
  run office_js "$TOAST_HELPERS"'
render();
block(1, "question", "Which?");
const at = (ms) => { const t = toasts(render())[0]; return t ? [t.props.opacity[0], t.props.top[0]].join("/") : "none"; };
const first = at(); later(40); const settled = at(); later(7000); const out = at(); later(250); const gone = at();
const t = (render(), toasts(render())); 
console.log(first, settled, out, gone);'
  [ "$status" -eq 0 ]
  [ "$output" = "0/-8 1/0 0/-8 none" ]
}

@test "a toast's top and opacity animate natively: both have a transition, 220 ms ease-out" {
  run office_js "$TOAST_HELPERS"'
render();
block(1, "question", "Which?");
const t = toasts(render())[0];
console.log(JSON.stringify(t.props.transitions));'
  [ "$status" -eq 0 ]
  [ "$output" = '[["top",{"duration":220,"easing":"ease-out"}],["opacity",{"duration":220,"easing":"ease-out"}]]' ]
}

@test "a new toast pushes the older ones down by its measured height and the gap, with the slide" {
  run office_js "$TOAST_HELPERS"'
terms().push({ address: "tamy", name: "amy", state: "live", agent: "claude", status: "working", labels: { crew: "sandbox", role: "reviewer" } });
render();
block(1, "question", "one"); render(); later(100); render();
for (const n of toasts(render())) n.props.on_size_change[0]({ width: 280, height: 50 }, cx);
block(2, "question", "two"); render(); later(100);
const root = render();
const before = toasts(root).map((n) => n.props.top[0]);
for (const n of toasts(root)) n.props.on_size_change[0]({ width: 280, height: 50 }, cx);
const after = toasts(render()).map((n) => n.props.top[0]);
console.log(before.join(","), after.join(","));'
  [ "$status" -eq 0 ]
  [ "$output" = "0,71 0,56" ]
}

@test "the toast stack sits inside the floor, as the prototype's .toasts sit in its stage: 7px under its top, which is where the prototype's 58px under its stage falls on its floor (the floor starts 31px topbar + 20px under the stage), 12px from its right edge, 280 wide, and not scaled with it" {
  run office_js "$TOAST_HELPERS"'
render();
block(1, "question", "Which?");
const root = render();
const floor = find(root, "floor");
const stack = find(root, "toasts");
console.log(all(floor).includes(stack), floor.props.relative !== undefined, stack.props.top[0], stack.props.right[0], stack.props.w[0], stack.props.left === undefined, floor.props.w[0] > 304);'
  [ "$status" -eq 0 ]
  [ "$output" = "true true 7 12 280 true true" ]
}

@test "on a floor narrower than 304 px the toasts shrink to the floor less 24 px, so they never run off its edge (min(280px, 100% - 24px))" {
  run office_js "$TOAST_HELPERS"'
office.size = { width: 200, height: 600 };
render();
block(1, "question", "Which?");
const root = render();
const floorW = find(root, "floor").props.w[0];
const stack = find(root, "toasts");
console.log(floorW < 304, stack.props.w[0] === floorW - 24, toasts(root)[0].props.w[0] === floorW - 24);'
  [ "$status" -eq 0 ]
  [ "$output" = "true true true" ]
}

@test "with the chat panel open the toasts are in the floor, beside the panel and not under it" {
  run office_js "$TOAST_HELPERS"'
office.panel.select(office.crewNow.find((a) => a.name === "sheba"), cx);
render();
block(1, "question", "Which?");
const root = render();
const stack = find(root, "toasts");
console.log(office.panel.open, all(find(root, "floor")).includes(stack), all(find(root, "panel")).includes(stack));'
  [ "$status" -eq 0 ]
  [ "$output" = "true true false" ]
}

# The chime: the ping's `chime <on|off>` line is what the button shows, and the button runs `loh chime on|off`.
@test "chimeSignal reads the chime line from the ping's output, and chimeCall runs loh chime in the agent's folder" {
  command -v node >/dev/null || skip "node not installed"
  run node --input-type=module -e '
import { chimeSignal, chimeCall } from "'"$REPO_ROOT"'/office/crew-office/crew.js";
const j = (v) => JSON.stringify(v);
console.log([
  j(chimeSignal("chime off\n")),
  j(chimeSignal("lights on 5\nchime on\n")),
  j(chimeSignal("")),
  j(chimeSignal("chime loud")),
  j(chimeSignal("chime")),
  j(chimeSignal(null)),
  j(chimeCall(false, { cwd: "/ws" }, "/x/loh")),
  j(chimeCall(true, null, null)),
].join(" "))'
  [ "$status" -eq 0 ]
  [ "$output" = 'false true null null null null {"cmd":"/x/loh","args":["chime","off"],"options":{"cwd":"/ws","timeout":5000}} {"cmd":"loh","args":["chime","on"],"options":{"timeout":5000}}' ]
}

@test "the Chime button names its action, and a click runs loh chime on|off, and C does the same" {
  run office_js "$lights_ping"'
const calls = [];
const hook = globalThis.EXEC_HOOK;
globalThis.EXEC_HOOK = (c, a, o) => { if (a[0] === "chime") calls.push(a.join(" ") + "@" + o.cwd); return hook(c, a, o); };
await ping();
const label = () => find(render(), "chime").kids.join("");
const a = label();
find(render(), "chime").props.on_click[0]({}, cx);
await Promise.resolve();
const b = [office.chime, label()];
find(render(), "root").props.on_key_down[0]({ key: "c", modifiers: {} }, { stop_propagation() {}, notify() {} });
await Promise.resolve();
console.log(a, "/", b.join("/"), "/", office.chime, "/", calls.join("|"));'
  [ "$status" -eq 0 ]
  [ "$output" = "🔇 Chime off / false/🔊 Chime on / true / chime off@/ws/scofield|chime on@/ws/scofield" ]
}

@test "the ping's chime line sets which action the button names, so a terminal change shows within one ping" {
  run office_js "$lights_ping"'
const label = () => find(render(), "chime").kids.join("");
const seen = [label()];
answer.out = "chime off\n"; await ping(); seen.push(label());
answer.out = "lights on 5\nchime on\n"; await ping(); seen.push(label());
answer.out = "junk"; await ping(); seen.push(label());
console.log(seen.join("|"));'
  [ "$status" -eq 0 ]
  [ "$output" = "🔇 Chime off|🔊 Chime on|🔇 Chime off|🔇 Chime off" ]
}

@test "a ping that was already out when the button was pressed does not undo the press" {
  run office_js "$lights_ping"'
let release;
globalThis.EXEC_HOOK = (c, a) => a[0] === "office-ping" ? new Promise((r) => { release = () => r({ code: 0, stdout: "chime on\n", stderr: "" }); }) : Promise.resolve({ code: 0, stdout: "", stderr: "" });
office.pingAt = 0; render();
find(render(), "chime").props.on_click[0]({}, cx);
release(); await Promise.resolve(); await Promise.resolve(); await Promise.resolve();
console.log(office.chime);'
  [ "$status" -eq 0 ]
  [ "$output" = "false" ]
}

@test "the chime button sits next to the lights button" {
  run office_js '
for (let i = 0; i < 14; i++) render();
const bar = find(render(), "totals");
const ids = bar.kids.map((k) => (k && k.node ? id(k.node) : undefined));
console.log(ids[ids.indexOf("lights") + 1]);'
  [ "$status" -eq 0 ]
  [ "$output" = "chime" ]
}

# ---- confetti and a toast on a merge (ticket #70) ----

MERGE_HELPERS='
const pieces = (root) => all(root.node).filter((n) => /^confetti-[0-9]+-x[0-9]+$/.test(id(n) || ""));
const merge = (i) => { const l = terms()[i].labels; delete l.pr; l.prdone = "1"; l.prstate = "merged"; };
const lines = (n) => all(n).flatMap((x) => x.kids.filter((k) => typeof k === "string"));
const toasts = (root) => all(root.node).filter((n) => /^toast-/.test(id(n) || ""));
'

@test "a merge seen draws 40 confetti pieces at the coder's desk and one toast, and every piece is gone by 3 s" {
  run office_js "$MERGE_HELPERS"'
terms()[1].labels.pr = "12";
render();
merge(1);
const a = render();
const t = toasts(a)[0];
const asked = office.wake ? office.wake.at - Date.now() : null;
later(1999); const b = pieces(render()).length;
later(1001); const c = pieces(render()).length;
console.log(pieces(a).length, toasts(a).length, lines(t).slice(0, 2).join("|"), asked !== null && asked <= 3000, b, c, toasts(render()).length);'
  [ "$status" -eq 0 ]
  [ "$output" = "40 1 api PR #12 merged|Sheba merged it true 40 0 1" ]
}

@test "a merge seen while the coder waits in the kitchen: no burst until it reaches its desk, then 40 pieces there, and it goes back to its idle place" {
  run office_js "$MERGE_HELPERS$HANDS"'
terms()[1].status = "idle"; terms()[1].labels.pr = "12";
render(); later(3000); render(); settle();
const people = () => office.layoutNow.people.find((p) => p.id === "sheba");
const before = people().place;
merge(1);
render();
const waiting = office.bursts.length + ":" + people().place + ":" + people().mode;
later(3000); render();
let seat = null, n = 0;
for (let i = 0; i < 12 && !office.bursts.length; i++) {
  timers.filter((t) => !t.cancelled).sort((a, b) => a.ms - b.ms).forEach((t) => { t.cancelled = true; t.fn({ notify() {} }); });
  later(500); render();
  if (office.bursts.length) seat = { x: people().x, y: people().y };
}
const burst = office.bursts[0];
console.log(before, waiting, office.bursts.length, !!burst && Math.abs(burst.x - seat.x) < 1 && Math.abs(burst.y + 6 - seat.y) < 1);
later(100); render(); settle();
console.log(people().mode, people().place === "desk");'
  [ "${lines[0]}" = "kitchen 0:desk:deskfree 1 true" ]
  [ "${lines[1]}" = "away false" ]
}

@test "the chime plays with a toast while it is on, once for a batch, and a merge toast chimes too" {
  run office_js "$MERGE_HELPERS"'
const block = (i, kind, msg) => { terms()[i].status = { state: "blocked", kind, msg }; };
const calls = [];
globalThis.EXEC_HOOK = (c, a) => { if (a[0] === "chime") { calls.push(a.join(" ")); return Promise.resolve({ code: 0 }); } return new Promise(() => {}); };
render();
block(1, "permission", "x"); block(2, "q", "y");
const t = toasts(render());
const hint = lines(t[0]).concat(lines(t[1])).filter((l) => /^Toast/.test(l));
terms()[1].status = "working"; terms()[2].status = "idle"; terms()[1].labels.pr = "12"; render(); merge(1); render();
console.log(calls.length, JSON.stringify(calls), hint.join("|"), toasts(render()).length);'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = '2 ["chime play","chime play"] Toast, chimed · click to open|Toast, chimed · click to open 3' ]
}

@test "a block that clears at once still chimed, because the office chimes on the toast, not on the state it reads later" {
  run office_js "$TOAST_HELPERS"'
const calls = [];
globalThis.EXEC_HOOK = (c, a) => { if (a[0] === "chime") { calls.push(a.join(" ")); return Promise.resolve({ code: 0 }); } return new Promise(() => {}); };
render(); block(1, "permission", "x"); render(); terms()[1].status = "working"; later(500); render();
console.log(calls.length, toasts(render()).length);'
  [ "$status" -eq 0 ]
  [ "$output" = "1 1" ]
}

@test "with the chime off no toast plays it, and the hint says the chime is off" {
  run office_js "$TOAST_HELPERS"'
const calls = [];
globalThis.EXEC_HOOK = (c, a) => { if (a[0] === "chime") { calls.push(a.join(" ")); return Promise.resolve({ code: 0 }); } return new Promise(() => {}); };
office.chime = false;
render(); block(1, "permission", "x");
const t = toasts(render());
console.log(calls.length, lines(t[0]).filter((l) => /^Toast/.test(l)).join("|"));'
  [ "$status" -eq 0 ]
  [ "$output" = "0 Toast, chime off · click to open" ]
}

@test "a pull request already merged when the office opens draws no confetti and no toast" {
  run office_js "$MERGE_HELPERS"'
fresh();
terms()[1].labels.pr = "12"; merge(1);
const a = render();
console.log(pieces(a).length, toasts(a).length);'
  [ "$status" -eq 0 ]
  [ "$output" = "0 0" ]
}

@test "the confetti is drawn once: later renders add no burst" {
  run office_js "$MERGE_HELPERS"'
terms()[1].labels.pr = "12";
render(); merge(1); render();
later(500);
console.log(pieces(render()).length, office.bursts.length);'
  [ "$status" -eq 0 ]
  [ "$output" = "40 1" ]
}

@test "matt=out through the office: out at the entrance; a sign sends loh back once; the coordinator clearing it seats him at his desk" {
  run office_js '
const backs = [];
globalThis.EXEC_HOOK = (c, a) => { if (a[0] === "back") { backs.push(a.join(" ")); return Promise.resolve({ code: 0 }); } return new Promise(() => {}); };
const matt = () => office.layoutNow.people.find((p) => p.id === "matt");
const out = [];
terms().find((t) => t.name === "scofield").labels.matt = "out";
later(5000); render(); out.push(matt().place);
later(5000); render(); out.push(matt().place, backs.length);
office.typed(null); later(1000); render(); render(); out.push(matt().place, backs.join("|"));
delete terms().find((t) => t.name === "scofield").labels.matt;
later(3600000); render(); out.push(matt().place);
terms().find((t) => t.name === "scofield").labels.matt = "out";
later(1000); render(); out.push(matt().place);
delete terms().find((t) => t.name === "scofield").labels.matt;
later(7200000); render(); out.push(matt().place);
console.log(out.join(" "));'
  [ "$status" -eq 0 ]
  [ "$output" = "entrance entrance 0 matt back scofield matt entrance matt" ]
}

# ---------- the meeting-room laptop (#178), through the real render ----------

LAPTOP='
terms().push({ address: "tyoda", name: "yoda", state: "live", agent: "claude", status: "working", labels: { crew: "sandbox", role: "advisor" } });
const yoda = () => terms().find((t) => t.name === "yoda");
// The laptops a render draws: their ids, in drawing order.
const laps = (root) => all(root.node).map(id).filter((i) => /^laptop-/.test(i || "")).join(",") || "-";
const green = (root, name) => { const n = find(root, name); return !!n && all(n).some((q) => q.fill === "#3fae69f2"); };
const walking = () => office.walks.get("yoda").legs.length > 0;
// Before his session he wandered, so he walks to the table first.
const sitDown = () => { render(); later(3000); render(); settle(); };
const settle = () => { for (let i = 0; i < 6; i++) { timers.filter((t) => !t.cancelled).sort((a, b) => a.ms - b.ms).forEach((t) => { t.cancelled = true; t.fn({ notify() {} }); }); render(); } };
'

@test "the office draws Yoda's laptop while he sits at the table, none on the walk out or in, and one again once he is back" {
  run office_js "$LAPTOP"'
let root = render();
const before = laps(root);
sitDown(); root = render();
const out = [laps(root), green(root, "laptop-yoda")];
yoda().status = "done"; yoda().labels.place = "lounge";
root = render();                                   // sent away, not off yet: still seated, the screen dim
out.push(laps(root), green(root, "laptop-yoda"));
later(3000); render(); later(100); root = render();
out.push(walking(), laps(root));
settle(); root = render();
out.push(walking(), laps(root));
yoda().status = "working"; delete yoda().labels.place;
render(); later(3000); render(); later(100); root = render();
out.push(walking(), laps(root));
settle(); root = render();
out.push(walking(), laps(root), green(root, "laptop-yoda"));
console.log(before, out.join(" "));'
  [ "$status" -eq 0 ]
  [ "$output" = "- laptop-yoda true laptop-yoda false true - false - true - false laptop-yoda true" ]
}

@test "a top-row meeting laptop is clear of its owner's name tag at scale 1.5 and larger, and the tag goes below again on the walk" {
  run office_js '
const crew = await import("./crew.mjs");
terms().push({ address: "tsara", name: "sara", state: "live", agent: "claude", status: "working", labels: { crew: "sandbox", role: "teacher", meeting: "1", task: "api#190" } });
const at = (w, h) => {
  office.size = { width: w, height: h };
  let root;
  for (let i = 0; i < 60; i++) { later(3000); root = render(); timers.filter((t) => !t.cancelled).forEach((t) => { t.cancelled = true; t.fn({ notify() {} }); }); }
  const k = crew.fitScale(office.size, office.layoutNow).k;
  const p = office.layoutNow.people.find((q) => q.id === "sara");
  const tag = find(root, "tag-tsara").props;
  // The tag in floor px: its corner from the person, its width, and its height from its three lines (name, ticket, step).
  const x0 = p.x * k + tag.left[0], y0 = p.y * k + tag.top[0], x1 = x0 + tag.w[0], y1 = y0 + 4 + 13 + 11 + 11;
  const parts = find(root, "laptop-sara").kids[0].node.props;
  const l = { x0: parts.left[0], y0: parts.top[0], x1: parts.left[0] + parts.w[0], y1: parts.top[0] + parts.h[0] };
  const apart = x1 <= l.x0 || l.x1 <= x0 || y1 <= l.y0 || l.y1 <= y0;
  return [+k.toFixed(2), p.face, y0 >= 0, y0 < p.y * k, apart].join(" ");
};
// (Below that the room is too short for a tag between the sign and the laptop: the sign wins, see #206.)
console.log(at(800, 480));
console.log(at(1990, 1000));
// Called away: while she walks the tag travels below her.
const sara = terms().find((t) => t.name === "sara");
delete sara.labels.meeting;
sara.labels.place = "kitchen"; sara.status = "idle";
render(); later(3000); render(); later(100); const walk = render();
console.log(office.walks.get("sara").legs.length > 0, find(walk, "tag-tsara").props.top[0] > 0);'
  [ "$status" -eq 0 ]
  # scale, which way she faces, the tag on the floor, the tag above her, the tag and the laptop apart
  [ "${lines[0]}" = "1.61 s true true true" ]
  [ "${lines[1]}" = "3.42 s true true true" ]
  [ "${lines[2]}" = "true true" ]
}

@test "a top-row meeting tag stays on the floor, off the MEETING label and off every other tag, with little or no room above the chairs" {
  run office_js '
const crew = await import("./crew.mjs");
const T = (name, role, repo, extra = {}) => ({ address: "t" + name, name, state: "live", agent: "claude", status: "working", labels: { crew: "sandbox", role, task: repo ? repo + "#190" : "", ...extra } });
const run = () => { let root; for (let i = 0; i < 60; i++) { later(3000); root = render(); timers.filter((t) => !t.cancelled).forEach((t) => { t.cancelled = true; t.fn({ notify() {} }); }); } return root; };
// Every tag as drawn, in floor px: an agent tag is as tall as its lines, a chip 17 with its width from its name.
const check = (terminals, w, h) => {
  globalThis.TERMS = terminals; fresh(); office.size = { width: w, height: h };
  const root = run(), L = office.layoutNow, k = crew.fitScale(office.size, L).k;
  const boxes = L.people.map((p) => {
    const n = find(root, p.agent ? "tag-" + p.agent.address : "tag-" + p.id);
    if (!n) return null;
    const tw = p.agent ? n.props.w[0] : p.name.length * 6.4 + 26;
    const th = p.agent ? 4 + 13 + 11 + (p.agent.repo ? 11 : 0) : 17;
    const x0 = p.x * k + n.props.left[0], y0 = p.y * k + n.props.top[0];
    return { id: p.id, top: p.place === "meeting" && p.face === "s", x0, y0, x1: x0 + tw, y1: y0 + th };
  }).filter(Boolean);
  const lab = all(root.node).find((n) => n.kids.includes("MEETING")).props;
  const label = { x0: lab.left[0], y0: lab.top[0], x1: lab.left[0] + "MEETING".length * lab.text_size[0] * 0.62 + 12, y1: lab.top[0] + lab.h[0] };
  const over = (a, b) => a.x0 < b.x1 - 0.01 && b.x0 < a.x1 - 0.01 && a.y0 < b.y1 - 0.01 && b.y0 < a.y1 - 0.01;
  const ups = boxes.filter((b) => b.top);
  const bad = [];
  for (const a of ups) {
    if (a.x0 < 0 || a.y0 < 0 || a.x1 > L.W * k + 0.01) bad.push(a.id + ":floor");
    if (over(a, label)) bad.push(a.id + ":label");
    for (const b of boxes) if (b !== a && over(a, b)) bad.push(a.id + ":" + b.id);
  }
  return ups.map((b) => b.id).sort().join("+") + " " + (bad.join(",") || "clear");
};
const M = { meeting: "1" };
// Sara and Matt, as on the screen Matt sent, then two agents in the top chairs: Matt takes the top left one when he is in
// the meeting, so he is out here.
const sara = [T("scofield", "coordinator", ""), T("sara", "teacher", "api", M)];
const two = [T("scofield", "coordinator", "api", { ...M, matt: "out" }), ...["amy", "sheba", "sucre", "whip"].map((n) => T(n, n === "amy" ? "reviewer" : "coder", "api", M))];
for (const crewNow of [sara, two]) for (const [w, h] of [[976, 592], [1296, 738], [1990, 1000]]) console.log(check(crewNow, w, h));
// Six repos: the rooms have no spare width, so the top left chair is close under the label.
const six = sara.concat(["web", "app", "docs", "infra", "tools", "api"].map((r, i) => T("zed" + i, "coder", r)));
for (const [w, h] of [[1700, 800], [2400, 900]]) console.log(check(six, w, h));
// Two repos at 976 by 592: the meeting room is too narrow for two tags side by side, so one has to leave it rather than
// lie on the other.
console.log(check(two.concat(T("zed", "coder", "web")), 976, 592));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "matt+sara clear" ]
  [ "${lines[1]}" = "matt+sara clear" ]
  [ "${lines[2]}" = "matt+sara clear" ]
  [[ "${lines[3]}" == *"+"*" clear" ]]
  [[ "${lines[4]}" == *"+"*" clear" ]]
  [[ "${lines[5]}" == *"+"*" clear" ]]
  [ "${lines[6]}" = "matt+sara clear" ]
  [ "${lines[7]}" = "matt+sara clear" ]
  [ "${lines[8]}" = "scofield+sucre clear" ]
}

@test "a top-row meeting tag stays off the wall screen where there is room beside it" {
  run office_js '
const crew = await import("./crew.mjs");
const T = (name, role, repo, extra = {}) => ({ address: "t" + name, name, state: "live", agent: "claude", status: "working", labels: { crew: "sandbox", role, task: repo ? repo + "#190" : "", ...extra } });
const check = (terminals, w, h) => {
  globalThis.TERMS = terminals; fresh(); office.size = { width: w, height: h };
  let root; for (let i = 0; i < 60; i++) { later(3000); root = render(); timers.filter((t) => !t.cancelled).forEach((t) => { t.cancelled = true; t.fn({ notify() {} }); }); }
  const L = office.layoutNow, k = crew.fitScale(office.size, L).k, meet = L.rooms.find((r) => r.kind === "meet");
  // The screen as the floor draws it: 38 by 10, 26 into the room and 17 down (under the sign), in the middle of however wide the room has grown.
  const sx = (crew.meetLeft(meet) + 26 + meet.sx + meet.gw / 2) * k, screen ={ x0: sx, y0: (17 + meet.sy) * k, x1: sx + 38 * k, y1: (27 + meet.sy) * k };
  const ups = L.people.filter((p) => p.place === "meeting" && p.face === "s").map((p) => {
    const n = find(root, p.agent ? "tag-" + p.agent.address : "tag-" + p.id);
    const x0 = p.x * k + n.props.left[0], y0 = p.y * k + n.props.top[0];
    const x1 = x0 + (p.agent ? n.props.w[0] : p.name.length * 6.4 + 26), y1 = y0 + (p.agent ? 4 + 13 + 11 + 11 : 17);
    return { id: p.id, on: x0 < screen.x1 - 0.01 && screen.x0 < x1 - 0.01 && y0 < screen.y1 - 0.01 && screen.y0 < y1 - 0.01 };
  });
  return ups.map((u) => u.id).sort().join("+") + " " + (ups.filter((u) => u.on).map((u) => u.id + ":screen").join(",") || "clear");
};
const M = { meeting: "1" };
const sara = [T("scofield", "coordinator", ""), T("sara", "teacher", "api", M)];
const two = [T("scofield", "coordinator", "api", { ...M, matt: "out" }), ...["amy", "sheba", "sucre", "whip"].map((n) => T(n, n === "amy" ? "reviewer" : "coder", "api", M))];
for (const crewNow of [sara, two]) console.log(check(crewNow, 1990, 1000));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "matt+sara clear" ]
  [ "${lines[1]}" = "scofield+sucre clear" ]
}

@test "raised tags stay in the meeting room at 976 by 592, covering the wall screen rather than leaving" {
  run office_js '
const crew = await import("./crew.mjs");
const T = (name, role, repo, extra = {}) => ({ address: "t" + name, name, state: "live", agent: "claude", status: "working", labels: { crew: "sandbox", role, task: repo ? repo + "#190" : "", ...extra } });
const check = (terminals, w, h) => {
  globalThis.TERMS = terminals; fresh(); office.size = { width: w, height: h };
  let root; for (let i = 0; i < 60; i++) { later(3000); root = render(); timers.filter((t) => !t.cancelled).forEach((t) => { t.cancelled = true; t.fn({ notify() {} }); }); }
  const L = office.layoutNow, k = crew.fitScale(office.size, L).k, meet = L.rooms.find((r) => r.kind === "meet");
  const ups = L.people.filter((p) => p.place === "meeting" && p.face === "s").map((p) => {
    const n = find(root, p.agent ? "tag-" + p.agent.address : "tag-" + p.id);
    const x0 = p.x * k + n.props.left[0], x1 = x0 + (p.agent ? n.props.w[0] : p.name.length * 6.4 + 26);
    return { id: p.id, out: x0 < meet.x * k || x1 > (meet.x + meet.w) * k + 0.01 };
  });
  return ups.map((u) => u.id).sort().join("+") + " " + (ups.filter((u) => u.out).map((u) => u.id + ":outside").join(",") || "inside");
};
const M = { meeting: "1" };
// A coder at a desk gives the office its repo room, which leaves the meeting room 280 px wide at this size.
const repo = T("zed", "coder", "api");
console.log(check([T("scofield", "coordinator", ""), T("sara", "teacher", "api", M), repo], 976, 592));
console.log(check([T("scofield", "coordinator", "api", { ...M, matt: "out" }), ...["amy", "sheba", "sucre", "whip"].map((n) => T(n, n === "amy" ? "reviewer" : "coder", "api", M))], 976, 592));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "matt+sara inside" ]
  [ "${lines[1]}" = "scofield+sucre inside" ]
}

@test "the laptop is drawn under the people, and with the lights off drawn again over the night" {
  run office_js "$LAPTOP"'
const order = (root) => { const ids = all(root.node).map(id).filter(Boolean); return [ids.indexOf("laptop-yoda"), ids.indexOf("m-yoda"), ids.indexOf("laptop-night-yoda"), ids.indexOf("hit-yoda")]; };
sitDown();
const [day, person, none] = order(render());
office.lights = false;
let root; for (let i = 0; i < 40; i++) root = render();
const [d2, p2, night, hit] = order(root);
console.log(day >= 0 && day < person, none, d2 >= 0 && d2 < p2, night > p2 && night < hit, green(root, "laptop-night-yoda"));
office.lights = true;
console.log(laps(render()));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "true -1 true true true" ]
  [ "${lines[1]}" = "laptop-yoda" ]
}

@test "a night built for the laptops is built again when a laptop goes" {
  run office_js "$LAPTOP"'
sitDown();
office.lights = false;
for (let i = 0; i < 40; i++) render();
const pools = () => office.night.layers[1].ops.filter((o) => o.fill === "#3fae690f").length;
const seated = pools();
yoda().status = "done"; yoda().labels.place = "lounge";
render(); later(3000); render(); later(100);
for (let i = 0; i < 40; i++) render();
console.log(seated, pools(), laps(render()));'
  [ "$status" -eq 0 ]
  [ "$output" = "1 0 -" ]
}

@test "the office draws the laptops of a four-person meeting 1 unit apart, and the side one goes back once the bottom owner walks off" {
  run office_js "$LAPTOP"'
terms().splice(0, terms().length, ...[["yoda", "advisor"], ["sara", "teacher"], ["scofield", "coordinator"], ["sheba", "coder"]].map(([n, role]) => ({ address: "t" + n, name: n, state: "live", agent: "claude", status: "idle", labels: { crew: "sandbox", role, meeting: "1" } })));
office.repos = ["api"];
sitDown(); let root = render();
const k = () => find(root, "floor").props.w[0] / office.layoutNow.W;
const box = (name) => { const p = find(root, "laptop-" + name).kids[0].node.props; return { x0: p.left[0] / k(), x1: (p.left[0] + p.w[0]) / k(), y0: p.top[0] / k(), y1: (p.top[0] + p.h[0]) / k() }; };
const who = (id) => office.layoutNow.people.find((p) => p.id === id);
const faces = who("yoda").face + who("sara").face;
const gap = (box("sara").y0 - box("yoda").y1).toFixed(2);
// How far each laptop lies from the middle of its owner, along its own edge of the table.
const yodaOff = () => ((box("yoda").y0 + box("yoda").y1) / 2 - office.walks.get("yoda").at.y).toFixed(2);
const saraOff = ((box("sara").x0 + box("sara").x1) / 2 - office.walks.get("sara").at.x).toFixed(2);
const slid = yodaOff();
const sara = terms().find((t) => t.name === "sara");
delete sara.labels.meeting; sara.labels.place = "lounge";
render(); later(3000); render(); later(100); root = render();
console.log(faces, gap, saraOff, slid, laps(root), yodaOff());'
  [ "$status" -eq 0 ]
  [ "$output" = "wn 1.00 0.00 -3.10 laptop-yoda 0.00" ]
}

@test "the office has Yoda typing and his laptop at work while he works, follows each change of state, and stops both for the walk" {
  run office_js "$LAPTOP"'
const hands = () => all(find(render(), "m-yoda")).filter((n) => n.props.loop && n.props.loop[1] && n.props.loop[1].period === 260).length;
const fills = { work: "#3fae69f2", dim: "#1d2230e6" };
// The colour of the strip on the laptop as drawn: the last shape of its element.
const strip = (root, name) => { const n = find(root, name); if (!n) return "-"; const f = all(n).map((q) => q.fill).filter(Boolean).at(-1); return Object.keys(fills).find((s) => fills[s] === f) || f; };
const colours = (await import("./draw.mjs")).PAL;
const now = () => [hands(), strip(render(), "laptop-yoda")].join(":");
sitDown();
const out = [now()];
yoda().status = "idle"; out.push(now());
yoda().status = { state: "blocked", kind: "permission" }; out.push(now() === "0:" + colours.perm + "f2");
yoda().status = { state: "blocked", kind: "question" }; out.push(now() === "0:" + colours.q + "f2");
yoda().status = "blocked"; out.push(now() === "0:" + colours.esc + "f2");
yoda().status = "done"; out.push(now());
yoda().status = "working"; out.push(now());
// Sent away: during the hold before the walk he is still in his chair, with nothing on the keys and the screen off.
yoda().status = "done"; yoda().labels.place = "lounge"; out.push(now());
later(3000); render(); later(100); render(); out.push(walking(), now());
console.log(out.join(" "));'
  [ "$status" -eq 0 ]
  [ "$output" = "2:work 0:dim true true true 0:dim 2:work 0:dim true 0:-" ]
}

@test "with the lights off a laptop shows through the dark only while it is on, and the night follows its state" {
  run office_js "$LAPTOP"'
const colours = (await import("./draw.mjs")).PAL;
sitDown();
office.lights = false;
const night = () => { let root; for (let i = 0; i < 40; i++) root = render(); const fills = office.night.layers[1].ops.map((o) => o.fill);
  return [!!find(root, "laptop-night-yoda"), ["work", "perm"].filter((s) => fills.includes(colours[s] + (s === "work" ? "0f" : "0f"))).join("+") || "-"].join(":"); };
const out = [night()];
yoda().status = { state: "blocked", kind: "permission" }; out.push(night());
yoda().status = "idle"; out.push(night(), !!find(render(), "laptop-yoda"));
yoda().status = "working"; out.push(night());
console.log(out.join(" "));'
  [ "$status" -eq 0 ]
  [ "$output" = "true:work true:perm false:- true true:work" ]
}

# ---------- the top row's widths (#202) ----------

@test "with 1, 2, 3 and 5 repos on a narrow and a wide pane, every person in a top-row room and their tag are inside it" {
  run office_js '
const crew = await import("./crew.mjs");
const T = (name, role, repo, extra = {}) => ({ address: "t" + name, name, state: "live", agent: "claude", status: "working", labels: { crew: "sandbox", role, task: repo ? repo + "#202" : "", pr: repo ? "12" : "", step: "reading the whole of a long step", ...extra } });
const bad = [];
let seen = 0;
for (const repos of [["api"], ["api", "web"], ["api", "web", "app"], ["api", "web", "app", "docs", "infra"]]) {
  for (const [w, h] of [[520, 900], [1990, 700]]) {
    globalThis.TERMS = [T("scofield", "coordinator", ""), T("amy", "reviewer", ""), T("maya", "", ""), T("opemipo", "", ""), T("yoda", "advisor", ""), T("sara", "teacher", ""),
      ...repos.flatMap((r, i) => [0, 1].map((n) => T("zed" + i + n, "coder", r, { pr: "" })))];
    fresh(); office.repos = repos; office.loadRepos = () => {}; office.size = { width: w, height: h };
    let root; for (let i = 0; i < 60; i++) { later(3000); root = render(); timers.filter((t) => !t.cancelled).forEach((t) => { t.cancelled = true; t.fn({ notify() {} }); }); }
    const L = office.layoutNow, k = crew.fitScale(office.size, L).k;
    for (const p of L.people.filter((q) => q.place === "desk" || q.place === "meeting")) {
      const d = p.place === "desk" ? L.desks.find((q) => q.key === p.desk) : null;
      const r = d ? L.rooms.find((q) => q.key === d.room) : L.rooms.find((q) => q.kind === "meet");
      if (p.x - 7 < r.x || p.x + 7 > r.x + r.w) bad.push(repos.length + "@" + w + ":" + p.id + ":person");
      const n = find(root, "tag-" + p.agent.address);
      const x0 = p.x * k + n.props.left[0], x1 = x0 + n.props.w[0];
      if (x0 < r.x * k - 0.01 || x1 > (r.x + r.w) * k + 0.01) bad.push(repos.length + "@" + w + ":" + p.id + ":tag");
      seen++;
    }
  }
}
console.log(seen, bad.join(" ") || "all inside");'
  [ "$status" -eq 0 ]
  [ "$output" = "92 all inside" ]
}

# The leads room's pill and the repo chips as drawn, against the tags, the desks and the rooms, with 1, 2, 3 and 5 repos
# on panes from the plan's smallest to a wide one. `crewOf(repos)` is who is in the office.
LABELS='
const crew = await import("./crew.mjs");
const T = (name, role, repo, extra = {}) => ({ address: "t" + name, name, state: "live", agent: "claude", status: "working", labels: { crew: "sandbox", role, task: repo ? repo + "#202" : "", step: "reading the whole of a long step", ...extra } });
const over = (a, b) => a.x0 < b.x1 - 0.01 && b.x0 < a.x1 - 0.01 && a.y0 < b.y1 - 0.01 && b.y0 < a.y1 - 0.01;
// A drawn pill: whitespace-nowrap text in a box as wide as its text needs, or as it is told to be.
const pillBox = (n, text) => { const x0 = n.props.left[0], y0 = n.props.top[0], w = n.props.w ? n.props.w[0] : text.length * (n.props.h[0] - 5) * 0.62 + 12; return { x0, y0, x1: x0 + w, y1: y0 + n.props.h[0] }; };
const each = (names, crewOf, fn) => {
  for (const repos of names) for (const [w, h] of [[520, 900], [496, 304], [976, 592], [1990, 700]]) {
    globalThis.TERMS = crewOf(repos);
    fresh(); office.repos = repos; office.loadRepos = () => {}; office.size = { width: w, height: h };
    let root; for (let i = 0; i < 60; i++) { later(3000); root = render(); timers.filter((t) => !t.cancelled).forEach((t) => { t.cancelled = true; t.fn({ notify() {} }); }); }
    const L = office.layoutNow, k = crew.fitScale(office.size, L).k;
    fn(root, L, k, repos.length + "@" + w + "x" + h);
  }
};
'

@test "no name tag covers the leads room's label, with Scofield and Amy seated and the other two leads desks taken or not" {
  run office_js "$LABELS"'
const bad = [];
let seen = 0;
for (const leads of [["scofield", "amy"], ["scofield", "amy", "maya", "opemipo"]]) {
  const crewOf = (repos) => [...leads.map((n) => T(n, n === "scofield" ? "coordinator" : n === "amy" ? "reviewer" : "", "")), T("yoda", "advisor", ""), T("sara", "teacher", ""),
    ...repos.map((r, i) => T("zed" + i, "coder", r))];
  each([["api"], ["api", "web"], ["api", "web", "app"], ["api", "web", "app", "docs", "infra"]], crewOf, (root, L, k, at) => {
    const room = L.rooms.find((r) => r.kind === "leads");
    const n = all(root.node).find((q) => q.kids.includes("LEADS"));
    const pill = pillBox(n, "LEADS");
    if (pill.x0 < room.x * k || pill.x1 > (room.x + room.w) * k || pill.y0 < 0 || pill.y1 > room.h * k) bad.push(at + ":outside");
    for (const p of L.people.filter((q) => q.agent)) {
      const tag = find(root, "tag-" + p.agent.address).props;
      const x0 = p.x * k + tag.left[0], y0 = p.y * k + tag.top[0];
      if (over(pill, { x0, y0, x1: x0 + tag.w[0], y1: y0 + 4 + 13 + 11 + (p.agent.repo ? 11 : 0) })) bad.push(at + ":" + p.id);
    }
    // From the plan'"'"'s own size up, the label lies on no desk.
    if (k >= 1) for (const d of L.desks) if (over(pill, { x0: d.x * k, y0: d.y * k, x1: (d.x + d.w) * k, y1: (d.y + d.h) * k })) bad.push(at + ":desk:" + d.key);
    seen++;
  });
}
console.log(seen, bad.join(" ") || "clear");'
  [ "$status" -eq 0 ]
  [ "$output" = "32 clear" ]
}

@test "a long repo name's sign stays inside its room, cut short where the room is too narrow, and a short one is drawn whole" {
  run office_js "$LABELS"'
const bad = [];
let cut = 0, whole = 0;
const names = [["larceny-on-herdr"], ["larceny-on-herdr", "web"], ["larceny-on-herdr", "web", "app"], ["larceny-on-herdr", "web", "app", "docs", "infra"]];
each(names, () => [T("scofield", "coordinator", "")], (root, L, k, at) => {
  for (const r of L.rooms.filter((q) => q.kind === "repo")) {
    const text = r.label.toUpperCase();
    const n = all(root.node).find((q) => q.kids.includes(text));
    const pill = pillBox(n, text);
    if (pill.x0 < r.x * k - 0.01 || pill.x1 > (r.x + r.w) * k + 0.01) bad.push(at + ":" + r.label + ":outside");
    if (Math.abs((pill.x0 + pill.x1) / 2 - (r.x + r.w / 2) * k) > 0.01) bad.push(at + ":" + r.label + ":off-centre");
    if (n.props.w) { cut++; if (!("truncate" in n.props)) bad.push(at + ":" + r.label + ":not-truncated"); if (r.label === "web") bad.push(at + ":web:cut"); } else whole++;
  }
});
console.log(cut > 0, whole > 0, bad.join(" ") || "inside");'
  [ "$status" -eq 0 ]
  [ "$output" = "true true inside" ]
}

# ---------- the room names as signs (#206) ----------

@test "with 1, 2, 3 and 5 repos on a narrow and a wide pane, the leads, meeting and every repo room's name is a sign centred at its top and inside it, and no repo chip is left" {
  run office_js "$LABELS"'
const bad = [];
let seen = 0;
each([["api"], ["api", "web"], ["api", "web", "app"], ["api", "web", "app", "docs", "infra"]], () => [T("scofield", "coordinator", "")], (root, L, k, at) => {
  const top = [...L.rooms.filter((r) => r.kind === "repo"), ...["leads", "meet"].map((kind) => L.rooms.find((r) => r.kind === kind))];
  const ys = new Set();
  for (const r of top) {
    const text = (r.kind === "meet" ? "meeting" : r.label).toUpperCase();
    const found = all(root.node).filter((q) => q.kids.includes(text));
    // One sign per room, and nothing is left of the chip that used to say the repo under its pod.
    if (found.length !== 1) bad.push(at + ":" + r.key + ":" + found.length + "-signs");
    if (all(root.node).some((q) => q.kids.includes(r.label) && r.label !== text)) bad.push(at + ":" + r.key + ":chip");
    if (!found.length) continue;
    const pill = pillBox(found[0], text);
    ys.add(pill.y0.toFixed(2));
    if (Math.abs((pill.x0 + pill.x1) / 2 - (r.x + r.w / 2) * k) > 0.01) bad.push(at + ":" + r.key + ":off-centre");
    if (pill.x0 < r.x * k - 0.01 || pill.x1 > (r.x + r.w) * k + 0.01 || pill.y0 < 0 || pill.y1 > r.h * k) bad.push(at + ":" + r.key + ":outside");
    // At the top: in the wall'"'"'s own band, 3 units down, so nothing under it is crowded.
    if (Math.abs(pill.y0 - 3 * k) > 0.01) bad.push(at + ":" + r.key + ":not-at-top");
    seen++;
  }
  if (ys.size !== 1) bad.push(at + ":signs-at-different-heights");
});
console.log(seen, bad.join(" ") || "centred");'
  [ "$status" -eq 0 ]
  [ "$output" = "$((4 * (1 + 2 + 3 + 5 + 4 * 2))) centred" ]
}

# Every tag as drawn against every top-row sign, for the crews below. A tag is as tall as its lines and a chip 17.
SIGNS='
const tagBoxes = (root, L, k) => L.people.map((p) => {
  const n = find(root, p.agent ? "tag-" + p.agent.address : "tag-" + p.id);
  if (!n) return null;
  const a = p.agent;
  const tw = a ? n.props.w[0] : (p.name.length + (p.running || p.id === "matt" || p.id === "dog" ? 0 : 9)) * 6.4 + 26;
  const th = a ? 4 + 13 + 11 + (a.repo || a.pr || a.round ? 11 : 0) + (a.withMatt ? 13 : 0) : 17;
  const x0 = p.x * k + n.props.left[0], y0 = p.y * k + n.props.top[0];
  return { id: p.id, place: p.place, x0, y0, x1: x0 + tw, y1: y0 + th };
}).filter(Boolean);
const signBoxes = (root, L) => [...L.rooms.filter((r) => r.kind === "repo"), ...["leads", "meet"].map((kind) => L.rooms.find((r) => r.kind === kind))].map((r) => {
  const text = (r.kind === "meet" ? "meeting" : r.label).toUpperCase();
  return { id: r.key, ...pillBox(all(root.node).find((q) => q.kids.includes(text)), text) };
});
'

@test "with everyone seated at the top desks, no tag covers a sign, and each stays inside its room" {
  run office_js "$LABELS$SIGNS"'
const bad = [];
let seen = 0, tags = 0;
const crewOf = (repos) => [...["scofield", "amy", "maya", "opemipo"].map((n) => T(n, n === "scofield" ? "coordinator" : n === "amy" ? "reviewer" : "", "")),
  ...repos.flatMap((r, i) => [0, 1, 2, 3].map((n) => T("zed" + i + n, "coder", r)))];
each([["api"], ["api", "web"], ["api", "web", "app"], ["api", "web", "app", "docs", "infra"]], crewOf, (root, L, k, at) => {
  const signs = signBoxes(root, L), boxes = tagBoxes(root, L, k);
  for (const a of boxes.filter((b) => b.place === "desk")) {
    tags++;
    for (const s of signs) if (over(a, s)) bad.push(at + ":" + a.id + ":sign-" + s.id);
    const p = L.people.find((q) => q.id === a.id), room = L.rooms.find((r) => r.key === L.desks.find((d) => d.key === p.desk).room);
    if (a.x0 < room.x * k - 0.01 || a.x1 > (room.x + room.w) * k + 0.01) bad.push(at + ":" + a.id + ":outside");
  }
  seen++;
});
console.log(seen, tags > 0, bad.join(" ") || "clear");'
  [ "$status" -eq 0 ]
  [ "$output" = "16 true clear" ]
}

@test "with everyone seated at the top meeting chairs, no tag covers the meeting sign, and each stays on the floor" {
  run office_js "$LABELS$SIGNS"'
const bad = [];
let seen = 0, ups = 0;
const M = { meeting: "1" };
const crewOf = (repos) => [T("scofield", "coordinator", "", { ...M, matt: "out" }), ...["amy", "sheba", "sucre", "whip"].map((n) => T(n, n === "amy" ? "reviewer" : "coder", "", M)),
  T("yoda", "advisor", "", M), T("sara", "teacher", "", M), ...repos.map((r, i) => T("zed" + i, "coder", r))];
each([["api"], ["api", "web"], ["api", "web", "app"], ["api", "web", "app", "docs", "infra"]], crewOf, (root, L, k, at) => {
  const signs = signBoxes(root, L), boxes = tagBoxes(root, L, k);
  for (const a of boxes.filter((b) => b.place === "meeting")) {
    const p = L.people.find((q) => q.id === a.id);
    if (p.face === "s") ups++;
    for (const s of signs) if (over(a, s)) bad.push(at + ":" + a.id + ":sign-" + s.id);
    if (a.x0 < -0.01 || a.x1 > L.W * k + 0.01 || a.y0 < -0.01) bad.push(at + ":" + a.id + ":off-floor");
  }
  seen++;
});
console.log(seen, ups > 0, bad.join(" ") || "clear");'
  [ "$status" -eq 0 ]
  [ "$output" = "16 true clear" ]
}

# ---------- the bottom row's signs (#223) ----------

@test "with 1, 2, 3 and 5 repos on a narrow and a wide pane, every bottom-row room's name is a sign centred at its bottom and inside it" {
  run office_js "$LABELS"'
const bad = [];
let seen = 0;
each([["api"], ["api", "web"], ["api", "web", "app"], ["api", "web", "app", "docs", "infra"]], () => [T("scofield", "coordinator", "")], (root, L, k, at) => {
  const ys = new Set();
  for (const r of L.rooms.filter((q) => q.row === "bottom")) {
    const text = r.label.toUpperCase();
    const found = all(root.node).filter((q) => q.kids.includes(text));
    if (found.length !== 1) { bad.push(at + ":" + r.key + ":" + found.length + "-signs"); continue; }
    const pill = pillBox(found[0], text);
    ys.add(pill.y1.toFixed(2));
    if (Math.abs((pill.x0 + pill.x1) / 2 - (r.x + r.w / 2) * k) > 0.01) bad.push(at + ":" + r.key + ":off-centre");
    if (pill.x0 < r.x * k - 0.01 || pill.x1 > (r.x + r.w) * k + 0.01 || pill.y0 < r.y * k || pill.y1 > (r.y + r.h) * k) bad.push(at + ":" + r.key + ":outside");
    // At the bottom: the mirror of the top row, its lower edge 3 units above the floor'"'"'s bottom.
    if (Math.abs(pill.y1 - (r.y + r.h - 3) * k) > 0.01) bad.push(at + ":" + r.key + ":not-at-bottom");
    seen++;
  }
  if (ys.size !== 1) bad.push(at + ":signs-at-different-heights");
});
console.log(seen, bad.join(" ") || "centred");'
  [ "$status" -eq 0 ]
  [ "$output" = "$((16 * 5)) centred" ]
}

@test "with people at every bottom-row spot, no tag covers a sign" {
  run office_js "$LABELS$SIGNS"'
const bad = [];
let seen = 0, tags = 0;
const rooms = [["kitchen", 6], ["lounge", 8], ["rest", 4], ["pong", 4]];
const crewOf = () => [T("scofield", "coordinator", ""), ...rooms.flatMap(([room, n]) => Array.from({ length: n }, (_, i) => ({ ...T(room + i, "coder", "", { place: room }), status: "idle" })))];
const bottomSigns = (root, L) => L.rooms.filter((r) => r.row === "bottom").map((r) => ({ id: r.key, ...pillBox(all(root.node).find((q) => q.kids.includes(r.label.toUpperCase())), r.label.toUpperCase()) }));
each([["api"], ["api", "web"], ["api", "web", "app"], ["api", "web", "app", "docs", "infra"]], crewOf, (root, L, k, at) => {
  const signs = bottomSigns(root, L), boxes = tagBoxes(root, L, k);
  const rooms = new Set();
  for (const a of boxes) {
    const p = L.people.find((q) => q.id === a.id);
    if (!["kitchen", "lounge", "pong", "rest"].includes(p.place) && p.id !== "matt") continue;
    rooms.add(p.place);
    tags++;
    for (const s of signs) if (over(a, s)) bad.push(at + ":" + a.id + ":" + p.place + ":sign-" + s.id);
    if (a.y0 < -0.01 || a.x0 < -0.01 || a.x1 > L.W * k + 0.01) bad.push(at + ":" + a.id + ":off-floor");
  }
  if (rooms.size < 4) bad.push(at + ":only-" + [...rooms].join(","));
  seen++;
});
console.log(seen, tags > 100, bad.join(" ") || "clear");'
  [ "$status" -eq 0 ]
  [ "$output" = "16 true clear" ]
}

# ---- voice: Read aloud, the speaking mark and the Voices screen (ticket #180) ----

@test "the ping's voice and speaking lines are read, and the switch and Stop run loh in the agent's folder" {
  command -v node >/dev/null || skip "node not installed"
  local d="$BATS_TEST_TMPDIR/voice"
  mkdir -p "$d"
  for f in voice chat; do sed -E 's#from "\./([a-z]+)\.js"#from "./\1.mjs"#' "$(mod_dir)/$f.js" > "$d/$f.mjs"; done
  cat > "$d/run.mjs" <<'JS'
import { voiceSignal, speakingSignal, voiceCall, stopSpeakingCall } from "./voice.mjs";
const j = (v) => JSON.stringify(v);
console.log([voiceSignal("chime on\nvoice on\n"), voiceSignal("voice off\n"), voiceSignal("voice loud"), voiceSignal(""), voiceSignal(null)].map(j).join(" "));
console.log([speakingSignal("voice on\nspeaking sheba\n"), speakingSignal("voice on\n"), speakingSignal("speaking \n"), speakingSignal("speaking two words\n"), speakingSignal(null)].map(j).join(" "));
console.log(j(voiceCall(true, { cwd: "/ws" }, "/x/loh")));
console.log(j(stopSpeakingCall(null, null)));
JS
  run bash -c "cd '$d' && node run.mjs"
  [ "${lines[0]}" = 'true false null null null' ]
  [ "${lines[1]}" = '"sheba" "" "" "" ""' ]
  [ "${lines[2]}" = '{"cmd":"/x/loh","args":["voice","on"],"options":{"cwd":"/ws","timeout":5000}}' ]
  [ "${lines[3]}" = '{"cmd":"loh","args":["speak","stop"],"options":{"timeout":5000}}' ]
}

@test "Read aloud sits beside Lights and Chime, off at first, and Voices sits beside it, on or off" {
  run office_js "$lights_ping"'
for (let i = 0; i < 14; i++) render();
const ids = () => find(render(), "totals").kids.map((k) => (k && k.node ? id(k.node) : undefined)).filter(Boolean).join(",");
const label = () => find(render(), "read-aloud").kids.join("");
console.log(label()); console.log(ids());
answer.out = "chime on\nvoice on\n"; await ping();
console.log(label()); console.log(ids());'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "🔊 Read aloud on" ]
  [[ "${lines[1]}" == *lights,chime,read-aloud,voices,listening,fullscreen* ]]
  [ "${lines[2]}" = "🔇 Read aloud off" ]
  [[ "${lines[3]}" == *lights,chime,read-aloud,voices,listening,fullscreen* ]]
}

# ---- the Listening switch of the wake word (ticket #201) ----

# What the switch, its mark and its error line read, "-" for one that is not there.
listening_look='
const text = (name) => { const n = find(render(), name); return n ? all(n).flatMap((x) => x.kids).filter((k) => typeof k === "string").join("") : "-"; };
const look = () => [text("listening"), text("listening-mark"), text("listening-error")].join(" | ");
const settle = async () => { for (let i = 0; i < 6; i++) await Promise.resolve(); };
const click = async () => { find(render(), "listening").props.on_click[0]({}, cx); await settle(); };'

@test "Listening is off at first, with no mark; the ping's wake-word line shows it, listening or not" {
  run office_js "$lights_ping$listening_look"'
for (let i = 0; i < 14; i++) render();
console.log(look());
answer.out = "chime on\nvoice off\nwake-word on\n"; await ping(); console.log(look());
answer.out = "chime on\nvoice off\nwake-word down\n"; await ping(); console.log(look());
answer.out = "chime on\nvoice off\n"; await ping(); console.log(look());'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "👂 Listening on | - | -" ]
  [ "${lines[1]}" = "👂 Listening off | ● Listening | -" ]
  [ "${lines[2]}" = "👂 Listening off | ○ Not listening | -" ]
  [ "${lines[3]}" = "👂 Listening on | - | -" ]
}

@test "a ping that fails leaves the Listening mark as it was: the mic may well be on" {
  run office_js "$lights_ping$listening_look"'
answer.out = "chime on\nwake-word on\n"; await ping();
answer.out = ""; await ping(); console.log(look());'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "👂 Listening off | ● Listening | -" ]
}

@test "a click on Listening runs loh wake-word on|off, says it is starting, and then that it listens" {
  run office_js "$lights_ping$listening_look"'
const calls = []; let done;
const hook = globalThis.EXEC_HOOK;
globalThis.EXEC_HOOK = (c, a, o) => { if (a[0] !== "wake-word") return hook(c, a, o); calls.push(a.join(" ") + "@" + o.cwd + " " + o.timeout); return new Promise((r) => { done = r; }); };
await ping();
await click(); console.log(look());
done({ code: 0, stdout: "", stderr: "" }); await settle(); console.log(look());
await click(); done({ code: 0, stdout: "", stderr: "" }); await settle(); console.log(look());
console.log(calls.join("|"));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "👂 Listening off | ○ Starting to listen… | -" ]
  [ "${lines[1]}" = "👂 Listening off | ● Listening | -" ]
  [ "${lines[2]}" = "👂 Listening on | - | -" ]
  [ "${lines[3]}" = "wake-word on@/ws/scofield 60000|wake-word off@/ws/scofield 10000" ]
}

@test "Listening that cannot start says why and stays off, until the next click" {
  run office_js "$lights_ping$listening_look"'
const hook = globalThis.EXEC_HOOK;
let why = "no-mic\n";
globalThis.EXEC_HOOK = (c, a, o) => a[0] === "wake-word" ? Promise.resolve({ code: 1, stdout: "", stderr: why }) : hook(c, a, o);
await ping(); await click(); console.log(look());
answer.out = "chime on\nvoice off\n"; await ping(); console.log(look());
why = "no-engine\n"; await click(); console.log(look());
why = "loh: the listener did not start\n"; await click(); console.log(look());'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "👂 Listening on | - | Listening didn't start: no microphone found." ]
  [ "${lines[1]}" = "👂 Listening on | - | Listening didn't start: no microphone found." ]
  [ "${lines[2]}" = "👂 Listening on | - | Listening didn't start: speech-to-text isn't set up." ]
  [ "${lines[3]}" = "👂 Listening on | - | Listening didn't start: the listener did not start" ]
}

@test "a ping from before a click on Listening does not undo it, and an on that returns late does not undo an off" {
  run office_js "$lights_ping$listening_look"'
const waiting = [];
const hook = globalThis.EXEC_HOOK;
globalThis.EXEC_HOOK = (c, a, o) => a[0] === "wake-word" || a[0] === "office-ping" ? new Promise((r) => waiting.push({ a, r })) : hook(c, a, o);
const answerTo = async (verb, stdout) => { const w = waiting.splice(waiting.findIndex((x) => x.a.includes(verb)), 1)[0]; w.r({ code: 0, stdout, stderr: "" }); await settle(); };
office.pingAt = 0; render(); await click(); await answerTo("office-ping", "chime on\n"); console.log(look());
await click(); await answerTo("on", ""); console.log(look());
await answerTo("off", ""); console.log(look());'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "👂 Listening off | ○ Starting to listen… | -" ]
  [ "${lines[1]}" = "👂 Listening on | - | -" ]
  [ "${lines[2]}" = "👂 Listening on | - | -" ]
}

# Which of the three marks stand over anyone.
voice_marks='
const marked = () => all(render().node).map(id).filter((i) => /^(listen|think|speak)-[a-z]+$/.test(i || "")).sort().join(",") || "none";
for (let i = 0; i < 30; i++) render();'

@test "one spoken message: the listening mark, then thinking, then speaking, one at a time, and none after" {
  run office_js "$lights_ping$voice_marks"'
const seen = [];
const step = async (out) => { answer.out = "chime on\nvoice on\nwake-word on\n" + out; await ping(); seen.push(marked()); };
await step("");
await step("listening Sheba\n");
await step("listening sheba\nthinking sheba\n");       // being sent: listening still wins
await step("thinking sheba\n");
await step("speaking sheba\nthinking sheba\n");         // the reply starts: speaking wins
await step("speaking sheba\n");
await step("");
console.log(seen.join(" "));'
  [ "$status" -eq 0 ]
  [ "$output" = "none listen-sheba listen-sheba think-sheba speak-sheba speak-sheba none" ]
}

@test "a mark that changes leaves nothing of the old one: the mover's id names the mark, and only the current mark's elements exist" {
  run office_js "$lights_ping$voice_marks"'
const movers = () => all(render().node).map(id).filter((i) => /^sm-sheba(-[a-z]+)?$/.test(i || "")).join(",");
const state = () => marked() + " " + movers();
const seen = [];
const step = async (out) => { answer.out = "chime on\nvoice on\nwake-word on\n" + out; await ping(); seen.push(state()); };
await step("listening sheba\n");
await step("speaking sheba\n");
await step("");
await step("thinking sheba\n");
await step("speaking sheba\n");
console.log(seen.join("|"));'
  [ "$status" -eq 0 ]
  [ "$output" = "listen-sheba sm-sheba-listening|speak-sheba sm-sheba-speaking|none sm-sheba|think-sheba sm-sheba-thinking|speak-sheba sm-sheba-speaking" ]
}

@test "a mark that changes while its agent walks keeps its mover, so it still walks with them, and takes the mark's name once they are at rest" {
  run office_js "$lights_ping$voice_marks"'
const movers = () => all(render().node).map(id).filter((i) => /^sm-sheba(-[a-z]+)?$/.test(i || "")).join(",");
const walking = () => office.walks.get("sheba").legs.length > 0;
for (let i = 0; i < 6; i++) { later(3000); render(); }
terms()[1].status = "done"; terms()[1].labels.place = "lounge";
answer.out = "chime on\nvoice on\nwake-word on\nlistening sheba\n"; await ping();
render(); later(3000); render(); later(100); render();
const out = [walking(), marked(), movers()];
answer.out = "chime on\nvoice on\nwake-word on\nspeaking sheba\n"; await ping();
out.push(walking(), marked(), movers());
for (let i = 0; i < 60; i++) { later(3000); render(); timers.filter((t) => !t.cancelled).forEach((t) => { t.cancelled = true; t.fn({ notify() {} }); }); }
out.push(walking(), marked(), movers());
console.log(out.join(" "));'
  [ "$status" -eq 0 ]
  [ "$output" = "true listen-sheba sm-sheba true speak-sheba sm-sheba false speak-sheba sm-sheba-speaking" ]
}

@test "two agents can each have a mark, and a ping that fails takes them all down" {
  run office_js "$lights_ping$voice_marks"'
answer.out = "chime on\nwake-word on\nlistening sucre\nthinking sheba\nthinking sucre\n"; await ping();
console.log(marked());
globalThis.EXEC_HOOK = () => Promise.resolve({ code: 1, stdout: "", stderr: "" }); await ping();
console.log(marked());'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "listen-sucre,think-sheba" ]
  [ "${lines[1]}" = "none" ]
}

@test "the listening and thinking marks stand above the night layers, and a question bubble wins over them" {
  run office_js "$lights_ping$voice_marks"'
answer.out = "chime on\nlistening sheba\nthinking sucre\n"; await ping();
office.lights = false;
for (let i = 0; i < 30; i++) render();
const floor = find(render(), "floor").kids.map((k) => k && k.node).filter(Boolean);
const at = (name) => floor.findIndex((n) => all(n).some((x) => id(x) === name));
const lastFigure = floor.map((n) => /^m-/.test(id(n) || "")).lastIndexOf(true);
const night = floor.findIndex((n, i) => i > lastFigure && !id(n));
console.log([at("listen-sheba"), at("think-sucre")].every((i) => i > night && night > lastFigure));
const t = terms().find((x) => x.name === "sheba"); t.status = { ...t.status, state: "blocked", kind: "question" };
for (let i = 0; i < 30; i++) render();
console.log(marked());'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "true" ]
  [ "${lines[1]}" = "think-sucre" ]
}

@test "while Listening is on the office pings within a second, so the speaking mark keeps up" {
  run office_js "$lights_ping"'
let pings = 0;
const hook = globalThis.EXEC_HOOK;
globalThis.EXEC_HOOK = (c, a, o) => { if (a[0] === "office-ping") pings++; return hook(c, a, o); };
answer.out = "chime on\nwake-word on\n"; await ping();
const before = pings; later(800); render(); for (let i = 0; i < 4; i++) await Promise.resolve();
console.log(pings - before);'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "1" ]
}

@test "a click on Read aloud runs loh voice on|off, a terminal change shows within one ping, and an older ping does not undo a click" {
  run office_js "$lights_ping"'
const calls = [];
const hook = globalThis.EXEC_HOOK;
globalThis.EXEC_HOOK = (c, a, o) => { if (a[0] === "voice") calls.push(a.join(" ") + "@" + o.cwd); return hook(c, a, o); };
await ping();
const click = () => find(render(), "read-aloud").props.on_click[0]({}, cx);
click(); const a = office.voice; click(); const b = office.voice;
console.log(a, b, calls.join("|"));
await new Promise((r) => setImmediate(r));                       // both loh calls are back
answer.out = "voice on\n"; await ping(); const c = office.voice;
answer.out = "voice off\n"; await ping();
console.log(c, office.voice);
let release;
globalThis.EXEC_HOOK = (x, args) => args[0] === "office-ping" ? new Promise((r) => { release = () => r({ code: 0, stdout: "voice off\n", stderr: "" }); }) : Promise.resolve({ code: 0, stdout: "", stderr: "" });
office.pingAt = 0; render(); click(); release(); for (let i = 0; i < 4; i++) await Promise.resolve();
console.log(office.voice);'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "true false voice on@/ws/scofield|voice off@/ws/scofield" ]
  [ "${lines[1]}" = "true false" ]
  [ "${lines[2]}" = "true" ]
}

@test "while Read aloud is on or someone is speaking the office pings every 0.8 s, so the mark comes and goes within a second; else every 5 s" {
  run office_js "$lights_ping"'
let pings = 0;
const hook = globalThis.EXEC_HOOK;
globalThis.EXEC_HOOK = (c, a, o) => { if (a[0] === "office-ping") pings++; return hook(c, a, o); };
const count = async (ms) => { const before = pings; later(ms); render(); for (let i = 0; i < 4; i++) await Promise.resolve(); return pings - before; };
await ping();
console.log(await count(800), await count(4200));
answer.out = "voice on\n"; await ping();
console.log(await count(799), await count(1));
answer.out = "voice off\nspeaking sheba\n"; await ping();
console.log(await count(800));'
  [ "${lines[0]}" = "0 1" ]
  [ "${lines[1]}" = "0 1" ]
  [ "${lines[2]}" = "1" ]
}

MARK='
const mark = (root, who) => find(root, "speak-" + who);
const marked = (root) => all(root.node).map(id).filter((i) => /^speak-[a-z]+$/.test(i || "")).join(",");
for (let i = 0; i < 14; i++) render();'

@test "speaking: a mark stands over the one being read, above the night layers, and goes when the voice ends" {
  run office_js "$lights_ping$MARK"'
const before = marked(render());
answer.out = "voice on\nspeaking Sheba\n"; await ping();
office.lights = false;
for (let i = 0; i < 30; i++) render();
const root = render();
const floor = find(root, "floor").kids.map((k) => k && k.node).filter(Boolean);
const at = floor.findIndex((n) => all(n).some((x) => id(x) === "speak-sheba"));
const lastFigure = floor.map((n) => /^m-/.test(id(n) || "")).lastIndexOf(true);
const night = floor.findIndex((n, i) => i > lastFigure && !id(n));
const during = marked(root);
answer.out = "voice on\n"; await ping();
console.log(JSON.stringify(before), during, at > night && night > lastFigure, JSON.stringify(marked(render())));'
  [ "$status" -eq 0 ]
  [ "$output" = '"" speak-sheba true ""' ]
}

@test "speaking: a question or a permission bubble wins over the mark, which comes once the bubble is gone" {
  run office_js "$lights_ping$MARK"'
answer.out = "voice on\nspeaking sheba\n";
const out = [];
for (const kind of ["question", "permission", "other"]) {
  terms()[1].status = { state: "blocked", kind }; await ping();
  const a = render(); out.push(`${kind}:${office.crewNow[1].kind}:${marked(a) || "none"}`);
}
terms()[1].status = "working"; await ping();
out.push(marked(render()));
console.log(out.join(" "));'
  [ "$status" -eq 0 ]
  [ "$output" = "question:question:none permission:permission:none other:other:speak-sheba speak-sheba" ]
}

@test "speaking: a ping that fails clears the mark, so it never stays up with no voice" {
  run office_js "$lights_ping$MARK"'
answer.out = "voice on\nspeaking sheba\n"; await ping();
const a = marked(render());
globalThis.EXEC_HOOK = () => Promise.resolve({ code: 1, stdout: "", stderr: "x" }); await ping();
console.log(a, JSON.stringify(marked(render())), office.voice);'
  [ "$output" = 'speak-sheba "" true' ]
}

@test "speaking: the panel is told who speaks, and its Stop runs loh speak stop and takes the mark down at once" {
  run office_js "$lights_ping$MARK"'
const calls = [];
const hook = globalThis.EXEC_HOOK;
globalThis.EXEC_HOOK = (c, a, o) => { if (a[0] === "speak") calls.push(a.join(" ") + "@" + o.cwd); return hook(c, a, o); };
answer.out = "voice on\nspeaking sheba\n"; await ping(); render();
const told = office.panel.host.speaking();
office.panel.host.stopSpeaking(cx);
console.log(told, JSON.stringify(office.panel.host.speaking()), JSON.stringify(marked(render())), calls.join("|"));'
  [ "$output" = 'sheba "" "" speak stop@/ws/scofield' ]
}

@test "loh voices output is read, each voice gets a readable name, and a change of She or He picks a free voice of that kind" {
  command -v node >/dev/null || skip "node not installed"
  local d="$BATS_TEST_TMPDIR/voices"
  mkdir -p "$d"
  for f in voice chat; do sed -E 's#from "\./([a-z]+)\.js"#from "./\1.mjs"#' "$(mod_dir)/$f.js" > "$d/$f.mjs"; done
  cat > "$d/run.mjs" <<'JS'
import { parseVoices, parseInstalled, voiceLabel, voiceForGender, voicesCall, setVoiceCall, sampleCall } from "./voice.mjs";
const j = (v) => JSON.stringify(v);
console.log(j(parseVoices("scofield he en_US-ryan\njunk\namy she en_GB-jenny_dioco\nx they y\n")), j(parseVoices(null)));
console.log(j(parseInstalled("she en_US-amy\nhe en_US-ryan\nshe en_US-lessac\nshe en_US-lessac\nnope\n")));
console.log(["en_US-ryan", "en_GB-northern_english_male", "en_GB-jenny_dioco", "en_US-hfc_female-medium", "odd"].map(voiceLabel).join(" | "));
const rows = [{ name: "a", gender: "he", voice: "r" }, { name: "b", gender: "she", voice: "s1" }];
const inst = { she: ["s1", "s2"], he: ["r"] };
console.log(voiceForGender(rows, inst, "a", "she"), voiceForGender(rows, { she: ["s1"], he: [] }, "a", "she"), j(voiceForGender(rows, { she: [], he: [] }, "a", "she")));
for (const c of [voicesCall(false, { cwd: "/ws" }, "/x/loh"), voicesCall(true, null, null), setVoiceCall("amy", "she", "en_US-amy", null, null), sampleCall("amy", null, null)]) console.log(c.args.join("/"));
JS
  run bash -c "cd '$d' && node run.mjs"
  [ "${lines[0]}" = '[{"name":"scofield","gender":"he","voice":"en_US-ryan"},{"name":"amy","gender":"she","voice":"en_GB-jenny_dioco"}] []' ]
  [ "${lines[1]}" = '{"she":["en_US-amy","en_US-lessac"],"he":["en_US-ryan"]}' ]
  [ "${lines[2]}" = 'Ryan · US | Northern English · GB | Jenny · GB | Hfc · US | odd' ]
  [ "${lines[3]}" = 's2 s1 ""' ]
  [ "${lines[4]}" = 'voices' ]
  [ "${lines[5]}" = 'voices/--installed' ]
  [ "${lines[6]}" = 'voices/amy/she/en_US-amy' ]
  [ "${lines[7]}" = "speak/amy/Hi, I'm Amy. This is how my replies sound." ]
}

# A fake `loh` that keeps the voices as #179's does: bare `voices` prints them, three more arguments set one.
VOICES='
const held = { scofield: "he en_US-ryan", amy: "she en_GB-jenny_dioco" };
const installed = "he en_US-ryan\nhe en_GB-alan\nshe en_GB-jenny_dioco\nshe en_US-amy\n";
const ran = []; let setFails = "";
for (const t of terms()) t.cwd = "/ws/" + t.name;
globalThis.EXEC_HOOK = (c, a, o) => {
  const done = (stdout, code = 0, stderr = "") => Promise.resolve({ code, stdout, stderr });
  if (a[0] === "office-ping") return done(answer.out);
  if (a[0] === "voices" || a[0] === "speak" || a[0] === "voice") ran.push(a.join(" ") + "@" + o.cwd);
  if (a[0] !== "voices") return done("");
  if (a.length === 1) return done(Object.entries(held).map(([n, v]) => n + " " + v).join("\n") + "\n");
  if (a[1] === "--installed") return done(installed);
  if (setFails) return done("", 1, setFails);
  held[a[1]] = a[2] + " " + a[3]; return done("");
};
const answer = { out: "voice on\n" };
const flush = async () => { for (let i = 0; i < 8; i++) await new Promise((r) => setImmediate(r)); };
const ping = async () => { office.pingAt = 0; render(); await flush(); };
const ev = { stop_propagation() {}, notify() {} };
const press = async (name) => { const n = find(render(), name); if (!n) throw new Error("no " + name); n.props.on_click[0]({}, { ...cx, ...ev }); await flush(); };
const words = (n) => all(n).flatMap((x) => x.kids.filter((k) => typeof k === "string"));
const pop = () => find(render(), "voices-pop");
const row = (name) => words(find(render(), "voice-row-" + name)).filter((w) => w !== "▾").join("|");
for (let i = 0; i < 14; i++) render();
await ping();'

@test "Voices opens a popover that lists each agent with She or He and their voice, as loh holds them, and Done closes it" {
  run office_js "$VOICES"'
const shut = pop();
await press("voices");
console.log(shut === undefined, pop() !== undefined, ran.join("|"));
console.log(row("scofield")); console.log(row("amy"));
await press("voices-done"); const a = pop();
await press("voices"); await press("voices"); const b = pop();
await press("voices");
find(render(), "root").props.on_key_down[0]({ key: "escape", modifiers: {} }, ev);
console.log(a === undefined, b === undefined, pop() === undefined);'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "true true voices@/ws/scofield|voices --installed@/ws/scofield" ]
  [[ "${lines[1]}" == *"Scofield|He|Ryan · US"* ]]
  [[ "${lines[2]}" == *"Amy|She|Jenny · GB"* ]]
  [ "${lines[3]}" = "true true true" ]
}

@test "the voice menu lists only the installed voices of that kind, and a pick is set through loh voices and read back" {
  run office_js "$VOICES"'
await press("voices"); ran.length = 0;
await press("voice-pick-scofield");
const options = all(pop().node || pop()).map(id).filter((i) => /^voice-opt-/.test(i || ""));
console.log(options.join(","));
await press("voice-opt-scofield-en_GB-alan");
console.log(ran.join("|"));
console.log(row("scofield"), find(render(), "voice-opt-scofield-en_GB-alan") === undefined);
ran.length = 0;
await press("voice-gender-scofield"); await press("voice-opt-scofield-she");
console.log(ran[0], "/", row("scofield"));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "voice-opt-scofield-en_US-ryan,voice-opt-scofield-en_GB-alan" ]
  [ "${lines[1]}" = "voices scofield he en_GB-alan@/ws/scofield|voices@/ws/scofield|voices --installed@/ws/scofield" ]
  [[ "${lines[2]}" == *"Scofield|He|Alan · GB"*"true" ]]
  [[ "${lines[3]}" == "voices scofield she en_US-amy@/ws/scofield / "*"Scofield|She|Amy · US"* ]]
}

@test "the sample button plays that agent's voice through loh speak" {
  run office_js "$VOICES"'
await press("voices"); ran.length = 0;
await press("voice-play-amy");
console.log(ran.join("|"));'
  [ "$output" = "speak amy Hi, I'm Amy. This is how my replies sound.@/ws/scofield" ]
}

@test "when loh refuses a voice the popover says why and shows what loh still holds" {
  run office_js "$VOICES"'
await press("voices"); setFails = "loh: no such voice\n";
await press("voice-pick-scofield"); await press("voice-opt-scofield-en_GB-alan");
console.log(words(find(render(), "voices-error")).join(""));
console.log(row("scofield"));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "Voice didn't work: no such voice" ]
  [[ "${lines[1]}" == *"Scofield|He|Ryan · US"* ]]
}

@test "Voices opens with Read aloud off, and switching Read aloud, from the button or a terminal, leaves it open" {
  run office_js "$VOICES"'
answer.out = "voice off\n"; await ping();
await press("voices");
const off = [office.voice, pop() !== undefined];
await press("read-aloud"); await press("read-aloud"); const clicked = pop() !== undefined;
answer.out = "voice on\n"; await ping(); answer.out = "voice off\n"; await ping();
console.log(off.join(" "), clicked, pop() !== undefined);'
  [ "$output" = "false true true true" ]
}

# The mic driven through the office's own Panel host, with a message box that records focus() calls.
MIC_OFFICE='
const ran = []; const answer = { out: "" };
for (const t of terms()) t.cwd = "/ws/" + t.name;
globalThis.EXEC_HOOK = (c, a, o) => {
  if (a[0] === "listen") ran.push(a.join(" ") + "@" + o.cwd);
  return Promise.resolve({ code: 0, stdout: a[0] === "office-ping" ? answer.out : a[0] === "listen" && a[1] === "stop" ? "spoken words" : "", stderr: "" });
};
const flush = async () => { for (let i = 0; i < 8; i++) await new Promise((r) => setImmediate(r)); };
let focuses = 0, text = "";
const box = { value: () => text, set_value(v) { text = v; }, set_selected_range() {}, focus() { focuses++; } };
const sheba = { address: "tsheba", name: "sheba", rawName: "sheba", status: "idle", cwd: "/ws/sheba" };
const select = () => { office.panel.inputs.set("tsheba", box); office.panel.select(sheba, cx); };
const say = async () => { office.panel.micClick(cx); await flush(); office.panel.micClick(cx); await flush(); };'

@test "mic: in the office the landed words take the keyboard only when the office's own pane has it, never from a terminal or another pane" {
  run office_js "$MIC_OFFICE"'
select();
const own = { pane: "p1", terminal: null, agent: null };
const cases = [["office", own], ["terminal", { pane: "p2", terminal: "t5", agent: null }], ["terminal window", { pane: null, terminal: "t5", agent: null }],
  ["agent pane", { pane: "p3", terminal: null, agent: "t6" }], ["another mod", { pane: "p4", terminal: null, agent: null }], ["unknown", null]];
globalThis.PANES = [{ pane: "p1", tab: "t", mod: "crew-office", focused: true }, { pane: "p4", tab: "t", mod: "notes" }];
const out = [];
for (const [what, f] of cases) { globalThis.FOCUS = f; text = ""; const before = focuses; await say(); out.push(`${what}:${focuses - before}:${text}`); }
console.log(out.join("|"));'
  [ "$status" -eq 0 ]
  [ "$output" = "office:1:spoken words|terminal:0:spoken words|terminal window:0:spoken words|agent pane:0:spoken words|another mod:0:spoken words|unknown:0:spoken words" ]
}

@test "mic: an office that closes or reloads while recording runs loh listen stop, so no recording is left on" {
  run office_js "$MIC_OFFICE"'
const out = [];
for (const phase of ["idle", "starting", "listening", "transcribing"]) {
  ran.length = 0;
  office.panel.mic = phase === "idle" ? { phase } : { phase, address: "tsheba", agent: sheba };
  office.close(cx);        // not awaited: on a quit only an exec already started is sure to go out
  out.push(`${phase}:${ran.join(",") || "-"}`);
}
console.log(out.join(" | "));'
  [ "$status" -eq 0 ]
  [ "$output" = "idle:- | starting:listen stop@/ws/sheba | listening:listen stop@/ws/sheba | transcribing:-" ]
}

@test "mic: an office that closes or reloads sends nothing, during the countdown or with words still being transcribed" {
  run office_js "$MIC_OFFICE"'
const out = [];
select(); await say();
out.push(!!office.panel.countdown);
office.close(cx);
out.push(office.panel.countdown);
office.panel.mic = { phase: "transcribing", address: "tsheba", agent: sheba };
office.close(cx);
out.push(office.panel.mic.hold);
console.log(JSON.stringify(out));'
  [ "$status" -eq 0 ]
  [ "$output" = '[true,null,true]' ]
}

@test "a ping that read loh before a click's own command finished does not undo the click, for Read aloud or Stop" {
  run office_js "$lights_ping"'
const flush = async () => { for (let i = 0; i < 8; i++) await new Promise((r) => setImmediate(r)); };
let written;
globalThis.EXEC_HOOK = (c, a) => a[0] === "office-ping" ? Promise.resolve({ code: 0, stdout: answer.out, stderr: "" }) : new Promise((r) => { written = () => r({ code: 0, stdout: "", stderr: "" }); });
const tell = async () => { office.pingAt = 0; render(); await flush(); };
for (let i = 0; i < 14; i++) render();
await flush();
const click = () => find(render(), "read-aloud").props.on_click[0]({}, cx);
answer.out = "voice off\n"; click(); await tell();          // loh voice on has not written yet
const during = office.voice;
written(); await flush(); answer.out = "voice on\n"; await tell();
const after = office.voice;
answer.out = "voice off\n"; await tell();                   // a change from a terminal still shows
console.log(during, after, office.voice);
answer.out = "voice on\nspeaking sheba\n"; office.stopSpeaking(cx); await tell();
const stopping = office.speaking;
written(); await flush(); answer.out = "voice on\nspeaking sucre\n"; await tell();
console.log(JSON.stringify(stopping), office.speaking);'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "true true false" ]
  [ "${lines[1]}" = '"" sucre' ]
}

# The office times its own renders (#232), and each ping hands the counts to loh.
@test "a render is timed, a slow one and one that never finished are logged, and the ping carries the counts" {
  run office_js '
const logged = [];
console.error = (m) => logged.push(m);
const pings = [];
globalThis.EXEC_HOOK = (c, a) => { if (a[0] === "office-ping") pings.push(a[a.indexOf("--renders") + 1]); return Promise.resolve({ code: 0, stdout: "", stderr: "" }); };
for (const t of terms()) t.cwd = "/ws/" + t.name; // a folder to ping from
fresh();
const since = clock;
const draw = office.draw.bind(office);
let takes = 7, fails = false;
office.draw = (c) => { later(takes); if (fails) throw new Error("interrupted"); return draw(c); };
render();                                   // 7 ms
takes = 30; render();                       // slow
fails = true; try { render(); } catch (_) { /* herdr stopped it */ }
fails = false; takes = 9; render();         // finds the one before unfinished
later(6000); render();                      // the next ping is due: it is made within this render, which is not yet counted
const r = office.renders;
console.log(r.n, r.slow, r.cut, r.max, pings.length >= 2, pings[pings.length - 1] === `${since} 3 1 1 30 7:1,9:1,30:1`);
console.log(logged.join("|"));'
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$output" = $'4 1 1 30 true true\noffice render: 30 ms|office render: the one before did not finish' ] || { echo "$output"; return 1; }
}

@test "the slim bar of a full-terminal window counts no renders" {
  run office_js '
globalThis.PROPS = { terminalBar: true, agent: { address: "tsheba", name: "sheba" }, termId: "w1", loh: "loh" };
const bar = new Office({}, cx); bar.init({}, cx);
bar.render(cx);
console.log(bar.renders === undefined);'
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$output" = "true" ]
}

# herdr starts a program with a fork of the whole app, and the script engine stalls while it runs: a render that starts
# one loses most of its 50 ms. So no program is started during a render.
@test "a render starts no program: its loh calls start from a timer once it has returned" {
  run office_js '
let rendering = false;
const started = [];
globalThis.EXEC_HOOK = (c, a) => { started.push([a[0], rendering]); return new Promise(() => {}); };
fresh();
globalThis.TERMS = globalThis.TERMS.map((t) => ({ ...t, cwd: "/work", labels: { ...t.labels, pr: t.name === "sheba" ? "7" : "" } }));
office.panel.select(office.crewNow.find((a) => a.name === "scofield") || { address: "tscofield", name: "scofield", rawName: "scofield", cwd: "/work", status: "working" }, cx);
const before = started.length;
rendering = true; renderOnly(); rendering = false;
const during = started.length - before;
for (const t of timers.splice(0)) if (t.ms <= 1) t.fn(cx);
const names = new Set(started.map((s) => s[0]));
console.log(during, started.some((s) => s[1]), ["office-ping", "status", "transcript"].every((n) => names.has(n)));'
  [ "$status" -eq 0 ]
  [ "$output" = "0 false true" ]
}

@test "a program a cut-off render asked for is still started" {
  run office_js '
const started = [];
globalThis.EXEC_HOOK = (c, a) => { started.push(a[0]); return new Promise(() => {}); };
fresh();
globalThis.TERMS = globalThis.TERMS.map((t) => ({ ...t, cwd: "/work" }));
office.panel.render = () => { throw new Error("interrupted"); };
office.panel.select({ address: "tscofield", name: "scofield", rawName: "scofield", cwd: "/work", status: "working" }, cx);
const before = started.length;
try { renderOnly(); } catch (e) { console.log(e.message); }
const during = started.length - before;
for (const t of timers.splice(0)) if (t.ms <= 1) t.fn(cx);
console.log(during, started.includes("office-ping"));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "interrupted" ]
  [ "${lines[1]}" = "0 true" ]
}

@test "the chat log's own renders are in the office's counts, beside the office's" {
  run office_js '
fresh();
office.panel.select({ address: "tscofield", name: "scofield", rawName: "scofield", cwd: "/work", status: "working", role: "coordinator" }, cx);
const n = office.renders.n;
render();
const office1 = office.renders.n - n;
office.panel.logView.inst.render(cx);
console.log(office1, office.renders.n - n);'
  [ "$status" -eq 0 ]
  [ "$output" = "1 2" ]
}

# herdr shares a mod's module state between its copies, and cancels a closed copy's timers: what one copy waits to start
# must hang on that copy alone.
TWO_COPIES='
const started = [];
globalThis.EXEC_HOOK = (c, a) => { started.push(a.join(" ")); return a[0] === "lock" || a[0] === "unlock" ? Promise.resolve({ code: 0 }) : new Promise(() => {}); };
globalThis.TERMS = globalThis.TERMS.map((t) => ({ ...t, cwd: "/work" }));
const copy = () => { fresh(); return office; };
const draw = (o) => { office = o; renderOnly(); };
// The tasks that start what a render asked for: run them, or lose them as herdr does with those of a closed copy.
const starts = () => timers.filter((t) => t.fn.name === "startWaiting");
const lose = () => { for (const t of starts()) timers.splice(timers.indexOf(t), 1); };
const run1 = () => { for (const t of starts()) { timers.splice(timers.indexOf(t), 1); t.fn(cx); } };
const pings = () => started.filter((s) => s.startsWith("office-ping")).length;
'

@test "a copy whose starting task is lost with it takes no other copy's programs along" {
  run office_js "$TWO_COPIES"'
const a = copy(), b = copy();
timers.length = 0; started.length = 0;
draw(a); lose();
draw(b); run1();
const first = pings();
b.pingAt = 0; draw(b); run1();
console.log(first, pings());'
  [ "$status" -eq 0 ]
  [ "$output" = "1 2" ]
}

@test "an office that closes before its starting task runs still starts what its render asked for" {
  run office_js "$TWO_COPIES"'
const a = copy();
timers.length = 0; started.length = 0;
draw(a);
a.close(cx); lose();
console.log(pings());'
  [ "$status" -eq 0 ]
  [ "$output" = "1" ]
}

@test "after a render herdr cut off, closing the office starts its cleanup at once" {
  run office_js "$TWO_COPIES"'
const a = copy();
a.panel.select({ address: "tscofield", name: "scofield", rawName: "scofield", cwd: "/work", status: "working", role: "coordinator" }, cx);
a.panel.mic = { phase: "listening", agent: { address: "tscofield", name: "scofield", rawName: "scofield", cwd: "/work" } };
a.panel.render = () => { throw new Error("interrupted"); };
try { draw(a); } catch (_) { /* as herdr cuts it off */ }
started.length = 0;
a.close(cx);
console.log(started.some((s) => s.startsWith("listen stop")));'
  [ "$status" -eq 0 ]
  [ "$output" = "true" ]
}

@test "a full-terminal bar closed after another copy's cut-off render unlocks at once" {
  run office_js "$TWO_COPIES"'
const a = copy();
a.panel.select({ address: "tscofield", name: "scofield", rawName: "scofield", cwd: "/work", status: "working", role: "coordinator" }, cx);
a.panel.render = () => { throw new Error("interrupted"); };
globalThis.PROPS = { terminalBar: true, termId: "term-x:1", agent: { address: "tsheba", name: "sheba", rawName: "sheba", cwd: "/work" } };
const bar = new Office({}, cx); bar.init({}, cx);
globalThis.PROPS = { crew: "sandbox" };
try { draw(a); } catch (_) { /* as herdr cuts it off */ }
started.length = 0;
globalThis.PROPS = { terminalBar: true, termId: "term-x:1", agent: { address: "tsheba", name: "sheba", rawName: "sheba", cwd: "/work" } };
bar.close(cx);
for (let i = 0; i < 10; i++) await new Promise((r) => setImmediate(r));
console.log(started.some((s) => s.startsWith("unlock")));'
  [ "$status" -eq 0 ]
  [ "$output" = "true" ]
}
