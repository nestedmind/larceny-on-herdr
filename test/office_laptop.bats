#!/usr/bin/env bats
# The advisor and the teacher get a laptop in the meeting room (ticket #178): who gets one, when it is drawn, and how
# it is drawn on the table edge in front of each chair.

bats_require_minimum_version 1.5.0
load test_helper

mod_dir() { printf '%s\n' "$REPO_ROOT/office/crew-office"; }

crew_js() {
  command -v node >/dev/null || skip "node not installed"
  cp "$(mod_dir)/crew.js" "$BATS_TEST_TMPDIR/crew.mjs"
  node --input-type=module -e "import * as crew from '$BATS_TEST_TMPDIR/crew.mjs'; $1"
}

# draw.js with gpui-kit replaced by a stub that records nothing it does not have to.
draw_js() {
  command -v node >/dev/null || skip "node not installed"
  local d="$BATS_TEST_TMPDIR/draw"
  mkdir -p "$d/node_modules/gpui-kit"
  cat > "$d/node_modules/gpui-kit/index.js" <<'JS'
function el() { const node = { kids: [], props: {} }; const p = new Proxy(node, { get(t, k) { if (k === "node") return t; return (...a) => { if (k === "child") t.kids.push(a[0]); else if (k === "children") t.kids.push(...a[0]); else t.props[k] = a; return p; }; } }); return p; }
export const div = el;
export const svg = () => el();
globalThis.window = { paint_path: (path, fill) => { const e = el(); e.node.fill = fill; return e; } };
const mk = (stroke) => { const cmds = []; const b = new Proxy({}, { get: (t, k) => k === "build" ? () => ({ cmds, stroke }) : (...a) => { cmds.push([k, ...a]); return b; } }); return b; };
export const PathBuilder = { fill: () => mk(0), stroke: (w) => mk(w) };
const paint = window.paint_path;
window.paint_path = (path, fill) => { const e = paint(path, fill); e.node.path = path; return e; };
JS
  echo '{"type":"module"}' > "$d/package.json"
  for f in crew draw; do sed 's#from "\./crew\.js"#from "./crew.mjs"#' "$(mod_dir)/$f.js" > "$d/$f.mjs"; done
  (cd "$d" && node --input-type=module -e "import * as draw from './draw.mjs'; import * as crew from './crew.mjs'; $1")
}

HELPERS='
const T = (name, status, labels = {}) => ({address: "t-" + name, name, state: "live", status, cwd: "/ws/" + name, labels: {crew: "w", ...labels}});
const lay = (ts, o = {}) => crew.layoutCrew(crew.crewOf(ts, "w"), ["api"], 0, o);
const laptops = (L) => L.people.filter((p) => p.laptop).map((p) => p.id).sort().join(",") || "-";
'

@test "Yoda and Sara have a laptop at their own meeting chairs" {
  run crew_js "$HELPERS"'
const L = lay([T("yoda", "working", {role: "advisor"}), T("sara", "idle", {role: "teacher"})]);
console.log(laptops(L), L.people.filter((p) => p.laptop).map((p) => p.place).join(","));'
  [ "$status" -eq 0 ]
  [ "$output" = "sara,yoda meeting,meeting" ]
}

@test "in a meeting only the advisor and the teacher get a laptop: not Matt, Scofield, Amy, a coder, Maya or an extra advisor" {
  run crew_js "$HELPERS"'
const m = (n, role) => T(n, "idle", {role, meeting: "1"});
const both = [m("yoda", "advisor"), m("sara", "teacher")];
const out = [[m("scofield", "coordinator"), m("amy", "reviewer"), m("sheba", "coder")], [m("maya", ""), m("opemipo", ""), m("yoda-2", "advisor")]].map((others) => {
  const L = lay([...both, ...others]);
  return L.people.filter((p) => p.place === "meeting").length + ":" + laptops(L);
});
console.log(out.join(" "));'
  [ "$status" -eq 0 ]
  [ "$output" = "6:sara,yoda 6:sara,yoda" ]
}

@test "the laptop follows a renamed roster: its advisor and teacher by name or by role, and not a coder called yoda" {
  run crew_js "$HELPERS"'
const names = {coordinator: "Boss", reviewer: "Rev", advisor: "Obi", teacher: "Ada", coders: ["Yoda"], person: ""};
const m = (n, role) => T(n, "idle", {role, meeting: "1"});
const byName = lay([m("obi", ""), m("ada", ""), m("yoda", "coder")], {names});
const byRole = lay([m("zed", "advisor"), m("kim", "teacher")], {names});
console.log(laptops(byName), laptops(byRole));'
  [ "$status" -eq 0 ]
  [ "$output" = "sara,yoda sara,yoda" ]
}

@test "Yoda and Sara away from the meeting room have no laptop" {
  run crew_js "$HELPERS"'
const out = [["lounge"], ["kitchen"], ["pong"], ["rest"]].map(([place]) => laptops(lay([T("yoda", "idle", {role: "advisor", place}), T("sara", "idle", {role: "teacher", place})])));
console.log(out.join(" "), laptops(lay([])));'
  [ "$status" -eq 0 ]
  [ "$output" = "- - - - -" ]
}

@test "standLook gives the laptop on arrival, keeps it while they sit, and takes it away once they walk" {
  run crew_js '
const seat = { laptop: true, face: "e" }, gone = { laptop: false, face: "s" };
let look;
const step = (p, rest, walking) => { look = crew.standLook(look, p, rest, walking); return look.laptop ? look.lapFace : "-"; };
console.log([
  step(gone, true, false),   // at rest in the lounge
  step(seat, false, false),  // sent to the table, not off yet
  step(seat, false, true),   // walking in
  step(seat, true, false),   // sat down
  step(gone, false, false),  // sent away, still seated: it stays, facing as the chair does
  step(gone, false, true),   // walking out
  step(gone, false, false),  // stopped on the way (a new floor), still not there
  step(gone, true, false),
].join(" "));'
  [ "$status" -eq 0 ]
  [ "$output" = "- - - e e - - -" ]
}

@test "standLook never draws a laptop on someone walking, not even from one meeting chair to another or on a first sight" {
  run crew_js '
const seat = { laptop: true, face: "w" };
const sat = crew.standLook(undefined, seat, true, false);
console.log(crew.standLook(sat, { laptop: true, face: "n" }, false, true).laptop, crew.standLook(undefined, seat, false, true).laptop, sat.laptop, sat.lapFace);'
  [ "$status" -eq 0 ]
  [ "$output" = "false false true w" ]
}

# World units. For a chair facing east, the table edge is 5 east of the person; the numbers are Maya's design.
@test "an east-facing laptop at a side chair: the deck 3.6 inside the table edge, the trackpad by the person, three key rows beyond it, the lid beyond that with its strip facing them" {
  run draw_js '
const table = { x: 100, y: 40, w: 40, h: 36 };
const s = draw.laptopShapes({ meetTable: table }, { x: 95, y: 50, face: "e", screen: "work" });
const r = (v) => +v.toFixed(2);
console.log(s.map((q) => [r(q.x), r(q.y), r(q.w), r(q.h), q.r, q.fill].join(",")).join("\n"));'
  [ "$status" -eq 0 ]
  [ "$output" = "103.6,45.5,4.6,9,0.8,#d8dde4
103.75,48.4,0.7,3.2,0.3,#b9c1cc
104.6,46.5,0.55,7,0.2,#b9c1cc
105.4,46.5,0.55,7,0.2,#b9c1cc
106.2,46.5,0.55,7,0.2,#b9c1cc
108.2,45.3,2.2,9.4,0.7,#262a35
108.45,46.2,0.8,7.6,0.4,#3fae69f2" ]
}

@test "the laptop turns with the seat: west, south and north are the east one mirrored and turned onto their own table edges" {
  run draw_js '
const table = { x: 100, y: 40, w: 40, h: 36 }, W = { meetTable: table };
const r = (v) => +v.toFixed(2);
const draw1 = (at) => draw.laptopShapes(W, { ...at, screen: "work" });
// Each shape as [distance into the table from the edge in front of the person, offset along the edge, depth, width].
const local = (at) => draw1(at).map((q) => {
  const f = at.face;
  const u = f === "e" ? q.x - 100 : f === "w" ? 140 - q.x - q.w : f === "s" ? q.y - 40 : 76 - q.y - q.h;
  const across = f === "e" || f === "w";
  const v = across ? q.y - at.y : q.x - at.x;
  return [r(u), r(v), r(across ? q.w : q.h), r(across ? q.h : q.w), q.r, q.fill].join(",");
}).join(";");
const east = local({ x: 95, y: 50, face: "e" });
console.log(local({ x: 145, y: 66, face: "w" }) === east, local({ x: 109, y: 35, face: "s" }) === east, local({ x: 131, y: 81, face: "n" }) === east);'
  [ "$status" -eq 0 ]
  [ "$output" = "true true true" ]
}

# Ticket #220: Matt's screenshot had the keys nearest the typist and the trackpad between them and the screen.
@test "at the east, west, top and bottom chairs the trackpad is nearest the typist, then the keys, then the screen farthest" {
  run draw_js '
const table = { x: 100, y: 40, w: 40, h: 36 }, W = { meetTable: table };
// Distance into the table from the edge in front of the person, of a shape'"'"'s near and far sides.
const span = (at, q) => { const f = at.face; return f === "e" ? [q.x - 100, q.x - 100 + q.w] : f === "w" ? [140 - q.x - q.w, 140 - q.x] : f === "s" ? [q.y - 40, q.y - 40 + q.h] : [76 - q.y - q.h, 76 - q.y]; };
const order = (at) => {
  const s = draw.laptopShapes(W, { ...at, screen: "work" });
  // The parts by what they are, not by their place in the list: the keys are 7 wide, the trackpad 3.2, the lid 9.4.
  const wide = (q) => (at.face === "e" || at.face === "w" ? q.h : q.w);
  const of = (w) => s.filter((q) => Math.abs(wide(q) - w) < 1e-6).map((q) => span(at, q));
  const deck = span(at, s[0]), strip = span(at, s.at(-1));
  const [pad] = of(3.2), [lid] = of(9.4), [k1, k2, k3] = of(7).sort((a, b) => a[0] - b[0]);
  const padFirst = pad[1] <= k1[0];
  const keysFirst = k3[1] <= lid[0] && k1[0] < k2[0] && k2[0] < k3[0];
  const padOnDeck = pad[0] >= deck[0] && pad[1] <= deck[1];
  return [padFirst, keysFirst, padOnDeck, strip[0] >= lid[0] && strip[0] > k3[1]].join(":");
};
console.log([{ x: 95, y: 50, face: "e" }, { x: 145, y: 66, face: "w" }, { x: 109, y: 35, face: "s" }, { x: 131, y: 81, face: "n" }].map(order).join(" "));'
  [ "$status" -eq 0 ]
  [ "$output" = "true:true:true:true true:true:true:true true:true:true:true true:true:true:true" ]
}

@test "a chair further from the table has its deck nearer the edge, and never nearer than 0.6" {
  run draw_js '
const W = { meetTable: { x: 100, y: 40, w: 40, h: 36 } };
console.log([5, 6, 7.6, 8, 12, 20].map((gap) => +(draw.laptopShapes(W, { x: 100 - gap, y: 50, face: "e", screen: "work" })[0].x - 100).toFixed(2)).join(" "));'
  [ "$status" -eq 0 ]
  [ "$output" = "3.6 2.6 1 0.6 0.6 0.6" ]
}

@test "every meeting chair's laptop lies on the table in front of that chair, centred on it and clear of the person's body" {
  run draw_js '
const out = [];
for (const aspect of [0, 1, 3]) {
  const w = crew.worldFor(["api", "web"], aspect);
  const t = w.meetTable;
  const chairs = [...w.meetingSpots, w.meetSeats.yoda, w.meetSeats.sara];
  const boxes = chairs.map((c) => {
    const s = draw.laptopShapes(w, { x: c.x, y: c.y, face: c.face, screen: "work" });
    const x0 = Math.min(...s.map((q) => q.x)), y0 = Math.min(...s.map((q) => q.y));
    const x1 = Math.max(...s.map((q) => q.x + q.w)), y1 = Math.max(...s.map((q) => q.y + q.h));
    const inside = x0 >= t.x - 1e-6 && y0 >= t.y - 1e-6 && x1 <= t.x + t.w + 1e-6 && y1 <= t.y + t.h + 1e-6;
    const centred = c.face === "e" || c.face === "w" ? Math.abs((y0 + y1) / 2 - c.y) < 1e-6 : Math.abs((x0 + x1) / 2 - c.x) < 1e-6;
    // From the centre of the person to the near edge of the laptop: 8.6 (never nearer, and further only where the chair is
    // so far from the table that the laptop is at its edge), clear of the body (an ellipse 6.2 at most from the centre). The
    // ring, which is drawn over the laptop, reaches a little further.
    const near = c.face === "e" ? x0 - c.x : c.face === "w" ? c.x - x1 : c.face === "s" ? y0 - c.y : c.y - y1;
    return { ok: inside && centred && Math.abs(near - 8.6) < 1e-6 && near > 6.2 };
  });
  out.push(chairs.length + ":" + boxes.every((b) => b.ok));
}
console.log(out.join(" "));'
  [ "$status" -eq 0 ]
  [ "$output" = "8:true 8:true 8:true" ]
}

@test "the table the floor draws is the table the laptops are placed on" {
  run draw_js '
const w = crew.worldFor(["api"], 3);
const g = draw.floorLayer(w, 1);
const t = w.meetTable;
console.log(g.ops.filter((o) => o.fill === draw.PAL.woodDark && o.div && [o.div.x - t.x, o.div.y - t.y, o.div.w - t.w, o.div.h - t.h].every((d) => Math.abs(d) < 1e-6)).length, t.w, t.h);'
  [ "$status" -eq 0 ]
  [ "$output" = "1 40 36" ]
}

@test "a laptop's strip has a desk screen's colour for each state: work, perm, q, esc and dim" {
  run draw_js '
const W = { meetTable: { x: 100, y: 40, w: 40, h: 36 } };
const desk = { side: "n", cx: 50, y: 40, h: 16 };
console.log(["work", "perm", "q", "esc", "dim"].map((screen) => {
  const mine = draw.laptopShapes(W, { x: 95, y: 50, face: "e", screen }).at(-1).fill;
  const theirs = draw.glow(desk, screen, 1)[0].node.kids.map((k) => k.node.fill)[0];
  return screen + ":" + (mine === theirs);
}).join(" "), draw.PAL.laptopKey);'
  [ "$status" -eq 0 ]
  [ "$output" = "work:true perm:true q:true esc:true dim:true #b9c1cc" ]
}

# The elements of a laptop that loop: what each loops, from and to (in world units), and the box of what carries it.
LOOPS='
const walk = (n, f) => { f(n); (n.kids || []).forEach((c) => c && c.node && walk(c.node, f)); };
const loops = (el) => { const out = []; walk(el.node, (n) => { if (n.props.loop) out.push(n); }); return out; };
'

@test "a laptop screen blinks while blocked, as a desk screen does, and does not at work or dim" {
  run draw_js "$LOOPS"'
const W = { meetTable: { x: 100, y: 40, w: 40, h: 36 } };
console.log(["perm", "q", "esc", "work", "dim"].map((screen) => {
  const l = loops(draw.laptopEl(W, { x: 95, y: 50, face: "e", screen }, 2, "l")).filter((n) => n.props.loop[0] === "opacity");
  return screen + ":" + l.map((n) => [n.props.loop[1].from, n.props.loop[1].to, n.props.loop[1].period].join("/")).join("+");
}).join(" "));'
  [ "$status" -eq 0 ]
  [ "$output" = "perm:0.35/0.95/1000 q:0.35/0.95/1000 esc:0.35/0.95/1000 work: dim:" ]
}

@test "a working laptop screen has a cursor sweeping inside its strip, whichever way it faces; no other screen has one" {
  run draw_js "$LOOPS"'
const w = crew.worldFor(["api"]);
const k = 4;
const chairs = [w.meetSeats.yoda, w.meetSeats.sara, w.meetingSpots[2], w.meetingSpots[4]];
console.log(chairs.map((c) => {
  const lap = { ...c, screen: "work" };
  const strip = draw.laptopShapes(w, lap).at(-1);
  const bars = loops(draw.laptopEl(w, lap, k, "l"));
  if (bars.length !== 1) return c.face + ":" + bars.length;
  const p = bars[0].props, [axis, l] = p.loop;
  const box = { left: p.left[0] / k, top: p.top[0] / k, w: p.w[0] / k, h: p.h[0] / k };
  const along = c.face === "e" || c.face === "w" ? "top" : "left";
  const inside = (at) => { const b = { ...box, [axis]: at / k }; return b.left >= strip.x - 1e-6 && b.top >= strip.y - 1e-6 && b.left + b.w <= strip.x + strip.w + 1e-6 && b.top + b.h <= strip.y + strip.h + 1e-6; };
  return [c.face, axis === along, inside(l.from), inside(l.to), l.to > l.from, l.period].join(":");
}).join(" "));
console.log(["perm", "q", "esc", "dim"].map((screen) => loops(draw.laptopEl(w, { ...chairs[0], screen }, k, "l")).filter((n) => n.props.loop[0] !== "opacity").length).join(""));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "e:true:true:true:true:1440 w:true:true:true:true:1440 s:true:true:true:true:1440 n:true:true:true:true:1440" ]
  [ "${lines[1]}" = "0000" ]
}

# ---------- Yoda and Sara type, and their screens follow their state (#202) ----------

@test "a working Yoda or Sara at their meeting seat is typing; idle, done, blocked, elsewhere or with no session they are not" {
  run crew_js "$HELPERS"'
const at = (status, extra = {}) => {
  const L = lay([T("yoda", status, {role: "advisor", ...extra}), T("sara", status, {role: "teacher", ...extra})]);
  return ["yoda", "sara"].map((i) => { const p = L.people.find((q) => q.id === i); return p.place + ":" + p.typing; }).join(",");
};
console.log(at("working"));
console.log(at("idle"));
console.log(at("done"));
console.log(at("blocked"));
console.log(at("idle", {place: "lounge"}));
console.log(lay([]).people.filter((p) => p.id === "yoda" || p.id === "sara").map((p) => !!p.typing).join(","));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "meeting:true,meeting:true" ]
  [ "${lines[1]}" = "meeting:false,meeting:false" ]
  [ "${lines[2]}" = "meeting:false,meeting:false" ]
  [ "${lines[3]}" = "meeting:false,meeting:false" ]
  [ "${lines[4]}" = "lounge:false,lounge:false" ]
  [ "${lines[5]}" = "false,false" ]
}

@test "in a meeting Matt called, the advisor and the teacher type and light their laptops by state; a coder there does neither" {
  run crew_js "$HELPERS"'
const m = (n, status, role) => T(n, status, {role, meeting: "1"});
const who = (L) => ["yoda", "sara", "sheba", "matt"].map((i) => { const p = L.people.find((q) => q.id === i); return [i, !!p.typing, p.lapScreen || "-"].join(":"); }).join(" ");
console.log(who(lay([m("yoda", "working", "advisor"), m("sara", "idle", "teacher"), m("sheba", "working", "coder")])));
console.log(who(lay([m("yoda", "blocked", "advisor"), m("sara", "working", "teacher"), m("sheba", "idle", "coder")])));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "yoda:true:work sara:false:dim sheba:false:- matt:false:-" ]
  [ "${lines[1]}" = "yoda:false:esc sara:true:work sheba:false:- matt:false:-" ]
}

@test "a renamed roster's advisor and teacher type and have the same screens; a coder called yoda does not" {
  run crew_js "$HELPERS"'
const names = {coordinator: "Boss", reviewer: "Rev", advisor: "Obi", teacher: "Ada", coders: ["Yoda"], person: ""};
const L = lay([T("obi", "working", {role: "advisor"}), T("ada", "idle", {role: "teacher"}), T("yoda", "working", {role: "coder", meeting: "1"})], {names});
console.log(L.people.filter((p) => p.agent).map((p) => [p.agent.rawName, !!p.typing, p.lapScreen || "-"].join(":")).sort().join(" "));'
  [ "$status" -eq 0 ]
  [ "$output" = "ada:false:dim obi:true:work yoda:false:-" ]
}

@test "the laptop screen is what a desk screen is for the same state: work, each blocked kind, idle and done" {
  run crew_js "$HELPERS"'
const state = (name, role, status) => T(name, status.split("/")[0], {role});
console.log(["working", "blocked/permission", "blocked/question", "blocked/other", "idle", "done"].map((s) => {
  const [st, kind] = s.split("/");
  const ts = [["yoda", "advisor"], ["scofield", "coordinator"]].map(([n, role]) => ({ ...T(n, st, {role}), status: kind ? {state: st, kind} : st }));
  const L = lay(ts);
  const desk = L.screens[L.people.find((p) => p.id === "scofield").desk];
  const lap = L.people.find((p) => p.id === "yoda").lapScreen;
  return lap + (lap === desk ? "" : "!=" + desk);
}).join(" "));'
  [ "$status" -eq 0 ]
  [ "$output" = "work perm q esc dim dim" ]
}

@test "as seen, a work screen is lit only while its owner is at rest; a blocked or dim one stays as it is" {
  run crew_js '
console.log(["work", "perm", "q", "esc", "dim"].map((s) => crew.screenAtRest(s, true) + "/" + crew.screenAtRest(s, false)).join(" "));'
  [ "$status" -eq 0 ]
  [ "$output" = "work/dim perm/perm q/q esc/esc dim/dim" ]
}

# The two hands of a person at a meeting chair, at both ends of their tap, against the key rows of their own laptop.
TABLE_HANDS='
const walk = (n, f) => { f(n); (n.kids || []).forEach((c) => c && c.node && walk(c.node, f)); };
const k = 4;
const w = crew.worldFor(["api"]);
const run = (chair, extra = {}, rest = true, walking = false) => {
  const p = { id: "sara", key: "sara", name: "sara", role: "teacher", place: "meeting", laptop: true, typing: true, state: "working", x: chair.x, y: chair.y, face: chair.face, ...extra };
  const els = draw.personEls(p, k, p.face, walking, w, rest);
  const hands = [], sleeves = [];
  for (const e of els) walk(e.node, (n) => {
    if (n.path && n.path.stroke > 0) { const c = n.path.cmds; sleeves.push(c[c.length - 1].slice(1)); }
    if (n.props.loop && n.props.loop[1].period === 260) {
      const [axis, l] = n.props.loop;
      hands.push([l.from, l.to].map((at) => ({ left: n.props.left[0], top: n.props.top[0], [axis]: at })).map((h) => [h.left + 1.6 * k, h.top + 1.6 * k]));
    }
  });
  return { p, hands, sleeves };
};
'

@test "at every meeting chair a typing person has two hands tapping on their own laptop's keys, sleeves ending inside them" {
  run draw_js "$TABLE_HANDS"'
const chairs = [w.meetSeats.yoda, w.meetSeats.sara, ...w.meetingSpots];
console.log(chairs.map((chair) => {
  const { p, hands, sleeves } = run(chair);
  const keys = draw.laptopShapes(w, { x: p.x, y: p.y, face: p.face, screen: "work" }).filter((s) => s.fill === draw.PAL.laptopKey).slice(0, 3);
  const box = { x0: Math.min(...keys.map((s) => s.x)), x1: Math.max(...keys.map((s) => s.x + s.w)), y0: Math.min(...keys.map((s) => s.y)), y1: Math.max(...keys.map((s) => s.y + s.h)) };
  // From the figure box (the person at BOX, BOX, in px) back to floor units.
  const world = ([x, y]) => [p.x + x / k - draw.BOX, p.y + y / k - draw.BOX];
  const onKeys = hands.every((ends) => ends.map(world).every(([x, y]) => x >= box.x0 - 1e-6 && x <= box.x1 + 1e-6 && y >= box.y0 - 1e-6 && y <= box.y1 + 1e-6));
  const moves = hands.every(([a, b]) => Math.hypot(a[0] - b[0], a[1] - b[1]) > 0);
  // The two hands are on different sides of the keyboard.
  const apart = hands.length === 2 && Math.hypot(hands[0][0][0] - hands[1][0][0], hands[0][0][1] - hands[1][0][1]) >= 4 * k;
  const gap = hands.length === 2 && sleeves.length === 2 && hands.every((ends) => { const e = sleeves.reduce((a, c) => (Math.hypot(c[0] - ends[0][0], c[1] - ends[0][1]) < Math.hypot(a[0] - ends[0][0], a[1] - ends[0][1]) ? c : a)); return ends.every(([x, y]) => Math.hypot(e[0] - x, e[1] - y) <= 1.4 * k); });
  return [chair.face, hands.length, onKeys, moves, apart, gap].join(":");
}).join(" "));'
  [ "$status" -eq 0 ]
  [ "$output" = "e:2:true:true:true:true w:2:true:true:true:true e:2:true:true:true:true w:2:true:true:true:true s:2:true:true:true:true s:2:true:true:true:true n:2:true:true:true:true n:2:true:true:true:true" ]
}

@test "the hands follow a laptop that slid along the table, and there are none off the seat or on the walk" {
  run draw_js "$TABLE_HANDS"'
const mid = (r) => (r.hands[0][0][1] + r.hands[1][0][1]) / 2 / k - draw.BOX;
const chair = w.meetSeats.sara;
console.log(+mid(run(chair)).toFixed(2), +mid(run(chair, { lapSlide: -3.4 })).toFixed(2), run(chair, {}, false).hands.length, run(chair, {}, true, true).hands.length, run(chair, { typing: false }).hands.length);'
  [ "$status" -eq 0 ]
  [ "$output" = "0 -3.4 0 0 0" ]
}

@test "at night each lit laptop pools a little work light on its key rows, 2.075 units past the near edge of its deck, and an unlit one none" {
  run draw_js '
const w = crew.worldFor(["api"]);
const t = w.meetTable;
const r = (v) => +v.toFixed(2);
const pools = (laps) => draw.nightLayers(w, [], laps)[1].ops.filter((o) => o.fill.startsWith(draw.PAL.work)).map((o) => {
  const xs = o.cmds.filter((c) => c.length > 1).map((c) => c[1]), ys = o.cmds.filter((c) => c.length > 1).map((c) => c[2]);
  const x0 = Math.min(...xs), x1 = Math.max(...xs), y0 = Math.min(...ys), y1 = Math.max(...ys);
  return [r((x0 + x1) / 2 - t.x), r((y0 + y1) / 2 - t.y), r((x1 - x0) / 2), o.fill.slice(7)].join(",");
}).join(" ");
console.log(pools([{ x: t.x - 5, y: t.y + 10, face: "e", screen: "work" }]));
console.log(pools([{ x: t.x + 45, y: t.y + 10, face: "w", screen: "work" }]));
console.log(pools([{ x: t.x + 9, y: t.y - 8, face: "s", screen: "work" }]));
console.log(pools([{ x: t.x + 31, y: t.y + 46, face: "n", screen: "work" }]));
console.log("[" + pools([{ x: t.x - 5, y: t.y + 10, face: "e", screen: "dim" }]) + "]", draw.nightLayers(w, [])[1].ops.length > 0);'
  [ "$status" -eq 0 ]
  # East chair: 5 to the edge, the deck 3.6 in, the keys' middle 2.075 further (5.675). Top and bottom chairs here are 8
  # from the table, so the deck is at its 0.6 inset and the middle at 2.675.
  [ "${lines[0]}" = "5.68,10,12,0f 5.68,10,8,1a 5.68,10,5,29" ]
  [ "${lines[1]}" = "34.32,10,12,0f 34.32,10,8,1a 34.32,10,5,29" ]
  [ "${lines[2]}" = "9,2.67,12,0f 9,2.67,8,1a 9,2.67,5,29" ]
  [ "${lines[3]}" = "31,33.33,12,0f 31,33.33,8,1a 31,33.33,5,29" ]
  [ "${lines[4]}" = "[] true" ]
}

# Boxes round placed laptops, for the sliding rule. There are only ever two: the advisor's and the teacher's.
BOXES='
const box = (w, lap) => { const s = draw.laptopShapes(w, { ...lap, screen: "work" }); const x0 = Math.min(...s.map((q) => q.x)), y0 = Math.min(...s.map((q) => q.y)); return { x0, y0, x1: Math.max(...s.map((q) => q.x + q.w)), y1: Math.max(...s.map((q) => q.y + q.h)) }; };
const over = (a, b) => a.x0 < b.x1 - 1e-6 && b.x0 < a.x1 - 1e-6 && a.y0 < b.y1 - 1e-6 && b.y0 < a.y1 - 1e-6;
const side = (l) => l.face === "e" || l.face === "w";
const r = (v) => +v.toFixed(2);
'

@test "for any two meeting chairs, a top or bottom laptop never moves and a side one that would overlap it slides along its edge towards the middle until 1 unit clear" {
  run draw_js "$BOXES"'
const out = [];
for (const aspect of [0, 1, 3]) {
  const w = crew.worldFor(["api", "web"], aspect), t = w.meetTable;
  const chairs = [...w.meetingSpots, w.meetSeats.yoda, w.meetSeats.sara].map((c) => ({ x: c.x, y: c.y, face: c.face }));
  let slid = 0, bad = 0;
  for (let i = 0; i < 8; i++) for (let j = 0; j < 8; j++) {
    if (i === j) continue;
    const raw = [chairs[i], chairs[j]], placed = draw.placeLaptops(w, raw);
    const was = raw.map((l) => box(w, l)), now = placed.map((l) => box(w, l));
    if (over(now[0], now[1])) bad++;
    for (let n = 0; n < 2; n++) {
      const a = was[n], b = now[n], o = now[1 - n];
      const same = r(a.x0) === r(b.x0) && r(a.y0) === r(b.y0);
      // Never shrunk, and never moved off its own edge of the table.
      if (r(a.x1 - a.x0) !== r(b.x1 - b.x0) || r(a.y1 - a.y0) !== r(b.y1 - b.y0) || r(a.x0) !== r(b.x0)) bad++;
      const should = side(raw[n]) && over(a, was[1 - n]);
      if (!should) { if (!same) bad++; continue; }
      slid++;
      const towards = Math.sign(t.y + t.h / 2 - (a.y0 + a.y1) / 2) === Math.sign(b.y0 - a.y0);
      const clear = r(b.y0 > o.y0 ? b.y0 - o.y1 : o.y0 - b.y1);
      if (!towards || clear !== 1 || Math.abs(b.y0 - a.y0) > 6 || b.y0 < t.y || b.y1 > t.y + t.h) bad++;
    }
  }
  out.push(slid + ":" + bad);
}
console.log(out.join(" "));'
  [ "$status" -eq 0 ]
  # Four chair pairs overlap, each tried in both orders.
  [ "$output" = "8:0 8:0 8:0" ]
}

@test "in the four-person meeting the side laptop slides up, clear of the bottom one, which stays" {
  run draw_js "$BOXES"'
const T = (name, role) => ({address: "t-" + name, name, state: "live", status: "idle", labels: {crew: "w", role, meeting: "1"}});
const L = crew.layoutCrew(crew.crewOf([T("yoda", "advisor"), T("sara", "teacher"), T("scofield", "coordinator"), T("sheba", "coder")], "w"), ["api"]);
const raw = L.people.filter((p) => p.laptop).map((p) => ({ id: p.id, x: p.x, y: p.y, face: p.face }));
const was = raw.map((l) => box(L, l)), placed = draw.placeLaptops(L, raw), now = placed.map((l) => box(L, l));
const moved = (i) => [r(now[i].x0 - was[i].x0), r(now[i].y0 - was[i].y0)].join(",");
console.log(raw.map((l) => l.id + ":" + l.face).join(" "), over(was[0], was[1]), over(now[0], now[1]), moved(0), moved(1), r(now[1].y0 - now[0].y1));'
  [ "$status" -eq 0 ]
  [ "$output" = "yoda:w sara:n true false 0,-3.1 0,0 1" ]
}

@test "a side laptop by a top chair slides down, and no side laptop slides further than 6" {
  run draw_js '
const W = { meetTable: { x: 100, y: 40, w: 40, h: 36 } };
const slideOf = (top) => +(draw.placeLaptops(W, [{ x: 95, y: 50, face: "e", screen: "work" }, top])[0].slide || 0).toFixed(2);
// A top chair as the office has it (8 from the table), then one close enough that its laptop lies much deeper.
console.log(slideOf({ x: 109, y: 32, face: "s", screen: "work" }), slideOf({ x: 109, y: 35, face: "s", screen: "work" }));'
  [ "$status" -eq 0 ]
  [ "$output" = "3.1 6" ]
}

@test "at night a blocked laptop pools its own screen's colour, as a desk's blocked screen does" {
  run draw_js '
const w = crew.worldFor(["api"]), t = w.meetTable;
console.log(["perm", "q", "esc"].map((screen) => {
  const ops = draw.nightLayers(w, [], [{ x: t.x - 5, y: t.y + 10, face: "e", screen }])[1].ops;
  return screen + ":" + ["0f", "1a", "29"].every((a) => ops.some((o) => o.fill === draw.PAL[screen] + a));
}).join(" "));'
  [ "$status" -eq 0 ]
  [ "$output" = "perm:true q:true esc:true" ]
}

@test "the night pool of a slid laptop slides with it" {
  run draw_js '
const w = crew.worldFor(["api"]), t = w.meetTable;
const laps = draw.placeLaptops(w, [{ x: t.x + 45, y: t.y + 26, face: "w", screen: "work" }, { x: t.x + 31, y: t.y + 46, face: "n", screen: "dim" }]);
const pool = draw.nightLayers(w, [], laps)[1].ops.find((o) => o.fill === draw.PAL.work + "0f");
const ys = pool.cmds.filter((c) => c.length > 1).map((c) => c[2]);
const shapes = draw.laptopShapes(w, laps[0]);
console.log(+((Math.min(...ys) + Math.max(...ys)) / 2 - t.y).toFixed(2), +(shapes[0].y + shapes[0].h / 2 - t.y).toFixed(2));'
  [ "$status" -eq 0 ]
  # The pool's centre and the deck's middle, down from the table's top edge: 26 less the slide of 3.1.
  [ "$output" = "22.9 22.9" ]
}

# ---------- name tags at the table (#190) ----------

@test "at a full table a person at each top-row meeting chair has the tag above, and a bottom or side chair keeps it below" {
  run crew_js "$HELPERS"'
const M = {meeting: "1"};
const L = lay([T("scofield", "working", {role: "coordinator", ...M}), T("amy", "working", {role: "reviewer", ...M}), T("sheba", "working", {role: "coder", ...M}),
  T("sucre", "working", {role: "coder", ...M}), T("whip", "working", {role: "coder", ...M}), T("yoda", "idle", {role: "advisor"}), T("sara", "idle", {role: "teacher"})]);
const chairs = [...L.meetingSpots, L.meetSeats.yoda, L.meetSeats.sara];
// Every one of the eight chairs is taken: who sits there, which way they face and whether the tag is up.
console.log(chairs.map((c) => { const p = L.people.find((q) => q.place === "meeting" && q.x === c.x && q.y === c.y); return p ? p.face + ":" + p.tag.up : "empty"; }).join(" "));
// The tag keeps its anchor under the person; only the side it goes to changes.
console.log(L.people.filter((p) => p.place === "meeting").every((p) => p.tag.x === p.x && p.tag.y === p.y + 9));
// Elsewhere nothing changes: the top row of a pod is up, everyone else away from the table is not.
const rest = L.people.filter((p) => p.place !== "meeting");
console.log(rest.every((p) => p.tag.up === (p.place === "desk" && L.desks.find((d) => d.key === p.desk).side === "n")));'
  [ "$status" -eq 0 ]
  # The chairs in meetingSpots order (two side, two top, two bottom), then Yoda's and Sara's side chairs.
  [ "${lines[0]}" = "e:false w:false s:true s:true n:false n:false e:false w:false" ]
  [ "${lines[1]}" = "true" ]
  [ "${lines[2]}" = "true" ]
}

@test "Matt's chip at a top-row meeting chair is up too, beside Sara's tag" {
  run crew_js "$HELPERS"'
const L = lay([T("sara", "idle", {role: "teacher", meeting: "1"})]);
console.log(["sara", "matt"].map((i) => L.people.find((p) => p.id === i)).map((p) => [p.id, p.place, p.face, p.tag.up].join(":")).join(" "));'
  [ "$status" -eq 0 ]
  [ "$output" = "sara:meeting:s:true matt:meeting:s:true" ]
}

@test "someone at a top-row meeting chair has their bubble or flag lifted clear of the tag, as at a top-row desk" {
  run draw_js '
const w = crew.worldFor(["api"]);
const top = (tag) => { const p = { id: "x", name: "x", key: "x", state: "blocked", kind: "question", place: "meeting", face: "s", x: 100, y: 32, tag: { up: tag } };
  const y = draw.speakingEl({ ...p, state: "working" }, 1, w).node; return y.kids.map((k) => k.node && k.node.props.top && k.node.props.top[0]).filter((v) => v !== undefined)[1]; };
console.log(+(top(false) - top(true)).toFixed(2));'
  [ "$status" -eq 0 ]
  [ "$output" = "11" ]
}

# Ticket #217: at the table the arms are a desk typist's, not stretched across the table edge to a far laptop.
@test "at every meeting chair a typing person's arms are as long as a desk typist's" {
  run draw_js "$TABLE_HANDS"'
// A sleeve is a stroked line: its length from the shoulder to the hand'"'"'s nearest place, in world units.
const lens = (els) => { const out = []; for (const e of els) walk(e.node, (n) => { if (n.path && n.path.stroke > 0) { const c = n.path.cmds; const a = c[0].slice(1), b = c[c.length - 1].slice(1); out.push(Math.hypot(a[0] - b[0], a[1] - b[1]) / k); } }); return out; };
const desk = (d) => { const p = { id: "scofield", key: "scofield", name: "scofield", role: "coordinator", place: "desk", desk: d.key, typing: true, state: "working", x: d.seat.x, y: d.seat.y, face: d.side === "n" ? "s" : "n" }; return Math.max(...lens(draw.personEls(p, k, p.face, false, w, true))); };
const deskLens = w.desks.slice(0, 4).map(desk);
const chairs = [w.meetSeats.yoda, w.meetSeats.sara, ...w.meetingSpots];
const table = chairs.map((chair) => {
  const p = { id: "sara", key: "sara", name: "sara", role: "teacher", place: "meeting", laptop: true, typing: true, state: "working", x: chair.x, y: chair.y, face: chair.face };
  return Math.max(...lens(draw.personEls(p, k, p.face, false, w, true)));
});
const lo = Math.min(...deskLens) - 0.5, hi = Math.max(...deskLens) + 0.5;
console.log(table.length, table.every((l) => l >= lo && l <= hi), table.map((l) => +l.toFixed(1)).join(" "), "desk", deskLens.map((l) => +l.toFixed(1)).join(" "));'
  [ "$status" -eq 0 ]
  [[ "$output" == "8 true "* ]]
}
