#!/usr/bin/env bats
# draw.js under node, with gpui-kit replaced by a recorder: how shapes become paths, and how many.

bats_require_minimum_version 1.5.0
load test_helper

mod_dir() { printf '%s\n' "$REPO_ROOT/office/crew-office"; }

# Runs $1 (module code) with draw.js and crew.js copied next to a gpui-kit that records what it is asked.
draw_js() {
  command -v node >/dev/null || skip "node not installed"
  local d="$BATS_TEST_TMPDIR/draw"
  mkdir -p "$d/node_modules/gpui-kit"
  cat > "$d/node_modules/gpui-kit/index.js" <<'EOF'
export const log = { builds: 0 };
function el() {
  const node = { kids: [], props: {} };
  const p = new Proxy(node, { get(t, k) {
    if (k === "node") return t;
    return (...a) => { if (k === "loop") (t.loops = t.loops || []).push(a); if (k === "child") t.kids.push(a[0]); else if (k === "children") t.kids.push(...a[0]); else t.props[k] = a; return p; };
  } });
  return p;
}
export const div = el;
export const svg = (path) => { const e = el(); e.node.svg = path; return e; };
globalThis.window = { paint_path: (path, fill) => { const e = el(); e.node.path = path; e.node.fill = fill; return e; } };
const mk = (stroke) => { const cmds = []; const b = new Proxy({}, { get: (t, k) => k === "build" ? () => { log.builds++; return { cmds, stroke }; } : (...a) => { cmds.push([k, ...a]); return b; } }); return b; };
export const PathBuilder = { fill: () => mk(0), stroke: (w) => mk(w) };
EOF
  echo '{"type":"module"}' > "$d/package.json"
  for f in crew draw; do sed 's#from "\./crew\.js"#from "./crew.mjs"#' "$(mod_dir)/$f.js" > "$d/$f.mjs"; done
  (cd "$d" && node --input-type=module -e "import * as draw from './draw.mjs'; import { log } from 'gpui-kit'; $1")
}

@test "a floor layer's paths use percentages of its box, so they do not depend on the scale" {
  run draw_js '
const mk = (k) => new draw.Layer(k, 0, 0, 100, 50, "", true).rect(10, 5, 20, 10, "#112233").circ(50, 25, 5, "#445566").rr(60, 10, 30, 20, 4, "#778899");
const cmds = (k) => JSON.stringify(mk(k).el().node.kids.map((e) => e.node.path.cmds));
const a = cmds(2), b = cmds(7.24);
const flat = JSON.parse(a).flat(2).filter((v) => typeof v === "string" && !/^[a-z_]+$/.test(v));
console.log(a === b, flat.length > 20, flat.every((v) => /^-?[0-9.]+%$/.test(v)));'
  [ "$status" -eq 0 ]
  [ "$output" = "true true true" ]
}

@test "a floor layer's first rect is at 10 percent across and 10 percent down, its box at the scale it is asked for" {
  run draw_js '
const g = new draw.Layer(2, 0, 0, 100, 50, "", true).rect(10, 5, 20, 10, "#112233");
const el = g.el();
const first = el.node.kids[0].node.path.cmds[0];
console.log(JSON.stringify(first), JSON.stringify(el.node.props.w), JSON.stringify(el.node.props.h));
g.at(3);
console.log(JSON.stringify(g.el().node.props.w));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = '["move_to","10%","10%"] [200] [100]' ]
  [ "${lines[1]}" = "[300]" ]
}

@test "asking for the same layer at another scale builds no new paths" {
  run draw_js '
const g = new draw.Layer(2, 0, 0, 100, 50, "", true).rect(0, 0, 5, 5, "#111111").circ(20, 20, 4, "#222222");
g.el(); const n = log.builds; g.at(9).el(); g.at(1).el();
console.log(n, log.builds);'
  [ "$status" -eq 0 ]
  [ "$output" = "2 2" ]
}

@test "a circle in a percentage layer stays round at both scales: its points are an even polygon" {
  run draw_js '
const g = new draw.Layer(1, 0, 0, 200, 100, "", true).circ(100, 50, 10, "#111111");
const cmds = g.el().node.kids[0].node.path.cmds;
const pts = cmds.filter((c) => c[0] === "move_to" || c[0] === "line_to").map((c) => [parseFloat(c[1]) * 2, parseFloat(c[2])]);
const dist = pts.map(([x, y]) => Math.hypot(x - 100, y - 50));
console.log(pts.length, Math.max(...dist).toFixed(2), Math.min(...dist).toFixed(2));'
  [ "$status" -eq 0 ]
  [ "$output" = "20 10.00 10.00" ]
}

@test "neighbouring shapes of one opaque colour share a path when the layer merges, others do not" {
  run draw_js '
const g = new draw.Layer(1, 0, 0, 100, 50, "", true).merged();
g.rect(0, 0, 5, 5, "#111111").rect(10, 0, 5, 5, "#111111").rect(20, 0, 5, 5, "#222222").rect(30, 0, 5, 5, "#111111").rect(40, 0, 5, 5, "#33333380").rect(50, 0, 5, 5, "#33333380");
const el = g.el();
console.log(el.node.kids.length, el.node.kids.map((e) => e.node.fill).join(","));'
  [ "$status" -eq 0 ]
  [ "$output" = "5 #111111,#222222,#111111,#33333380,#33333380" ]
}

@test "shapes that overlap stay in separate paths, shapes that only touch share one" {
  run draw_js '
const g = new draw.Layer(1, 0, 0, 100, 50, "", true).merged();
g.rect(0, 0, 10, 10, "#111111").rect(10, 0, 10, 10, "#111111").rect(15, 5, 10, 10, "#111111").rect(40, 0, 5, 5, "#111111");
const el = g.el();
console.log(el.node.kids.length, el.node.kids.map((e) => e.node.path.cmds.filter((c) => c[0] === "move_to").length).join(","));'
  [ "$status" -eq 0 ]
  # the third rect overlaps the second, so it starts a new path, and the fourth, clear of it, joins that one
  [ "$output" = "2 2,2" ]
}

@test "a merged layer works out its paths in a step of its own, a plain layer draws something at once" {
  run draw_js '
const mk = (m) => { const g = new draw.Layer(1, 0, 0, 100, 50, "", true); if (m) g.merged(); for (let i = 0; i < 5; i++) g.rect(i * 3, 0, 2, 2, "#111111"); return g; };
console.log(mk(false).el(0).node.kids.length, mk(true).el(0).node.kids.length);'
  [ "$status" -eq 0 ]
  [ "$output" = "1 0" ]
}

@test "a merged path never holds more than 300 commands, unless one shape alone is bigger" {
  run draw_js '
const g = new draw.Layer(1, 0, 0, 1000, 50, "", true).merged();
for (let i = 0; i < 200; i++) g.rect(i * 4, 0, 4, 4, "#111111");
const sizes = g.el().node.kids.map((e) => e.node.path.cmds.length);
console.log(Math.max(...sizes) <= 300, sizes.length > 2, sizes.reduce((a, b) => a + b, 0));'
  [ "$status" -eq 0 ]
  [ "$output" = "true true 1000" ]
}

@test "a merged path keeps every shape's own subpath" {
  run draw_js '
const g = new draw.Layer(1, 0, 0, 100, 50, "", true).merged();
g.rect(0, 0, 5, 5, "#111111").rect(10, 0, 5, 5, "#111111");
const cmds = g.el().node.kids[0].node.path.cmds.map((c) => c[0]);
console.log(cmds.join(" "));'
  [ "$status" -eq 0 ]
  [ "$output" = "move_to line_to line_to line_to close move_to line_to line_to line_to close" ]
}

@test "a build with a time limit stops early, carries on where it left off, and builds each path once" {
  run draw_js '
const g = new draw.Layer(1, 0, 0, 100, 50, "", true);
for (let i = 0; i < 40; i++) g.rect(i, 0, 1, 1, i % 2 ? "#111111" : "#222222");
const steps = [];
let calls = 0;
while (!g.done && calls < 1000) { g.build(0); calls++; steps.push(g.paths.length); }
console.log(g.done, log.builds, steps[0], steps[1], calls);'
  [ "$status" -eq 0 ]
  # a layer that is not merged has nothing to work out first: each call builds one, as the limit is 0
  [ "$output" = "true 40 1 2 40" ]
}

@test "a layer that is not finished still draws what it has built" {
  run draw_js '
const g = new draw.Layer(1, 0, 0, 100, 50, "", true);
for (let i = 0; i < 10; i++) g.rect(i, 0, 1, 1, i % 2 ? "#111111" : "#222222");
const el = g.el(0);
console.log(el.node.kids.length, g.done);'
  [ "$status" -eq 0 ]
  [ "$output" = "1 false" ]
}

@test "a rounded layer draws a circle as a rounded_full div placed by percentages, and keeps rect and polygon paths in order" {
  run draw_js '
const g = new draw.Layer(2, 0, 0, 100, 50, "", true).merged().rounded().rect(0, 0, 100, 50, "#111111").circ(50, 25, 5, "#222222").rect(0, 0, 4, 4, "#111111");
const kids = g.el().node.kids.map((e) => e.node);
const c = kids[1];
console.log(kids.length, !!kids[0].path, !!kids[2].path, JSON.stringify([c.props.left, c.props.top, c.props.w, c.props.h]), "rounded_full" in c.props);'
  [ "$status" -eq 0 ]
  [ "$output" = '3 true true [["45%"],["40%"],["10%"],["20%"]] true' ]
}

@test "a rounded layer draws a rounded rectangle as a div whose radius follows the scale" {
  run draw_js '
const g = new draw.Layer(2, 0, 0, 100, 50, "", true).rounded().rr(10, 5, 20, 10, 3, "#334455");
const r2 = JSON.stringify(g.el().node.kids[0].node.props.rounded);
const r5 = JSON.stringify(g.at(5).el().node.kids[0].node.props.rounded);
console.log(r2, r5);'
  [ "$status" -eq 0 ]
  [ "$output" = '[6] [15]' ]
}

@test "a rounded layer draws an ellipse as an svg of its own shape, placed by percentages and tinted with its colour" {
  run draw_js '
const g = new draw.Layer(2, 0, 0, 100, 50, "", true).rounded().svgs(() => "crew-office-x").ell(50, 25, 6, 3, "#556677");
const box = g.el().node.kids[0].node;
const s = box.kids[0].node;
console.log(JSON.stringify([box.props.left, box.props.top, box.props.w, box.props.h]), s.svg, JSON.stringify(s.props.text_color), !!box.path);'
  [ "$status" -eq 0 ]
  [ "$output" = '[["44%"],["44%"],["12%"],["12%"]] mods/crew-office-x/ellipses/12x6.svg ["#556677"] false' ]
}

@test "the floor draws no ellipse as a polygon, and every ellipse it draws has its svg file" {
  run draw_js '
const crew = await import("./crew.mjs");
const fs = await import("node:fs");
const g = draw.floorLayer(crew.layoutCrew([], ["api", "web"], 1.6), 1);
g.build();
const files = g.paths.filter((p) => p.div && p.div.svg).map((p) => p.div.svg);
const have = (f) => fs.existsSync(process.env.REPO_ROOT + "/office/crew-office/ellipses/" + f);
console.log(files.length >= 3, files.every(have), files.sort().join(","));'
  [ "$status" -eq 0 ]
  [ "$output" = "true true 16x11.2.svg,22x16.svg,60x38.svg" ]
}

@test "the floor's circles and rounded rectangles are divs, not polygons" {
  run draw_js '
const crew = await import("./crew.mjs");
const g = draw.floorLayer(crew.layoutCrew([], ["api", "web"], 1.6), 1);
g.build();
const divs = g.paths.filter((p) => p.div).length;
const polys = g.paths.filter((p) => p.path).length;
console.log(divs > 60, polys > 20, g.paths.filter((p) => p.div && !(p.div.w > 0 && p.div.h > 0)).length);'
  [ "$status" -eq 0 ]
  [ "$output" = "true true 0" ]
}

@test "a working person's status ring is a bordered rounded_full div that a dimmed person's draws dimmed and an idle person has none" {
  run draw_js '
const crew = await import("./crew.mjs");
const L = crew.layoutCrew([], ["api"], 0);
const all = (n) => [n, ...n.kids.flatMap((x) => all(x.node))];
const ring = (p) => { const f = draw.personEls(p, 2, "s", false, L, true); return f.flatMap((e) => all(e.node)).filter((n) => "rounded_full" in n.props && n.props.border_color).map((n) => [n.props.border[0], n.props.border_color[0], n.props.w[0]]); };
const base = { role: "coder", key: "x", name: "x", id: "x", kind: "other" };
console.log(JSON.stringify(ring({ ...base, state: "working" })), JSON.stringify(ring({ ...base, state: "idle" })), JSON.stringify(ring({ ...base, state: "working", dim: true })));'
  [ "$status" -eq 0 ]
  [ "$output" = '[[3,"#3fae69",36.6]] [] [[3,"#3fae69b3",36.6]]' ]
}

@test "every shape on the floor has a colour, for up to six repos at several shapes of pane" {
  run draw_js '
const crew = await import("./crew.mjs");
let bad = 0, total = 0;
for (const n of [0, 1, 2, 3, 4, 5, 6]) for (const a of [1, 1.6, 2.5]) {
  const g = draw.floorLayer(crew.layoutCrew([], ["api", "web", "docs", "ops", "site", "lib"].slice(0, n), a), 1);
  total += g.ops.length; bad += g.ops.filter((o) => typeof o.fill !== "string").length;
}
console.log(bad, total > 1000);'
  [ "$status" -eq 0 ]
  [ "$output" = "0 true" ]
}

@test "Matt's two hands tap on his keyboard only while he is at his desk typing, each hand looping 130 ms each way" {
  run draw_js '
import("./crew.mjs").then((crew) => {
  const loops = (nodes) => { let n = []; const walk = (x) => { if (x && x.node) { if (x.node.props.loop) n.push(x.node.props.loop); for (const k of x.node.kids) walk(k); } }; nodes.forEach(walk); return n; };
  const at = (typing, rest = true) => { const L = crew.layoutCrew([], ["api"], 0, { mattTyping: typing }); const m = L.people.find((p) => p.id === "matt"); return { m, L, loops: loops(draw.personEls(m, 2, m.face, false, L, rest)) }; };
  const on = at(true), off = at(false), moving = at(true, false);
  console.log(on.m.place, on.loops.length, JSON.stringify(on.loops.map((l) => [l[0], l[1].period])), off.m.place, off.loops.length, moving.loops.length);
});'
  [ "$status" -eq 0 ]
  [ "$output" = 'matt 2 [["top",260],["top",260]] lounge 0 0' ]
}

@test "a working screen's cursor is a bar inside its green strip that sweeps along it, on desks facing either way" {
  run draw_js '
const world = (await import("./crew.mjs")).worldFor(["api", "web"]);
const k = 4;
const num = (v) => parseFloat(v[0]);
const rows = [world.desks.find((d) => d.side === "n"), world.desks.find((d) => d.side === "s"), world.mattDesk].map((d) => {
  const [strip, cur] = draw.glow(d, "work", k).map((e) => e.node);
  const [x0, y0] = [d.cx - 6.5, d.side === "n" ? d.y + d.h - 6.6 : d.y + 5];
  const [l, t, w, h] = ["left", "top", "w", "h"].map((n) => num(cur.props[n]) / k);
  const loop = cur.props.loop[1];
  const [a, b] = [loop.from / k, loop.to / k];
  const inside = (left) => left >= x0 - 1e-6 && left + w <= x0 + 13 + 1e-6 && t >= y0 - 1e-6 && t + h <= y0 + 1.6 + 1e-6;
  return [inside(l), inside(a), inside(b), Math.abs(l - a) < 1e-6, b > a, w, h];
});
console.log(JSON.stringify(rows));'
  [ "$status" -eq 0 ]
  [ "$output" = '[[true,true,true,true,true,3,0.8],[true,true,true,true,true,3,0.8],[true,true,true,true,true,3,0.8]]' ]
}

@test "a typing person's sleeves end inside their hands at both ends of every tap, facing either way" {
  run draw_js '
const crew = await import("./crew.mjs");
const k = 4;
const walk = (n, f) => { f(n); (n.kids || []).forEach((c) => walk(c.node, f)); };
const wrap = (els) => ({ kids: els });
const rows = [["north", "api"], ["south", "api"]].map(([facing]) => {
  const L = crew.layoutCrew([], ["api"], 0, { mattTyping: true });
  const people = L.people.filter((p) => p.id !== "matt" && p.id !== "dog");
  const m = L.people.find((p) => p.id === "matt");
  const d = facing === "north" ? L.desks.find((q) => q.side === "n") : L.desks.find((q) => q.side === "s");
  const p = { ...people[0], typing: true, desk: d.key, x: d.seat.x, y: d.seat.y, face: facing === "north" ? "s" : "n" };
  const root = wrap(draw.personEls(p, k, p.face, false, L, true));
  const ends = [], hands = [];
  walk(root, (n) => {
    if (n.path && n.path.stroke > 0) { const c = n.path.cmds; const last = c[c.length - 1]; ends.push([last[1], last[2]]); }
    if (n.props && n.props.loop && n.props.loop[0] === "top") { const l = n.props.loop[1]; hands.push({ x: n.props.left[0] + 1.6 * k, ys: [l.from + 1.6 * k, l.to + 1.6 * k] }); }
  });
  const gap = Math.max(...hands.map((h) => { const e = ends.reduce((b, c) => (Math.abs(c[0] - h.x) < Math.abs(b[0] - h.x) ? c : b)); return Math.max(...h.ys.map((y) => Math.hypot(e[0] - h.x, e[1] - y))); }));
  return [ends.length, hands.length, gap <= 1.4 * k];
});
console.log(JSON.stringify(rows));'
  [ "$status" -eq 0 ]
  [ "$output" = '[[2,2,true],[2,2,true]]' ]
}

@test "the live crew's layers still use pixel coordinates, scaled when drawn" {
  run draw_js '
const g = new draw.Layer(3, 0, 0, 10, 10).rect(1, 2, 3, 4, "#111111");
console.log(JSON.stringify(g.el().node.kids[0].node.path.cmds[0]));'
  [ "$status" -eq 0 ]
  [ "$output" = '["move_to",3,6]' ]
}

@test "the top row's names are signs at their top middle, and the bottom row's at their bottom middle, 3 units up" {
  run draw_js '
const world = (await import("./crew.mjs")).worldFor(["api", "web"]);
const k = 2;
const out = draw.labels(world, k, 10).map((e) => e.node);
const find = (text) => out.find((n) => n.kids.includes(text));
const sign = (text) => { const n = find(text); return [n.props.left[0], n.props.top[0], n.props.h[0]].join(","); };
console.log(["API", "WEB", "LEADS", "MEETING"].map(sign).join(" "));
console.log(["OWNER", "KITCHEN", "LOUNGE", "PING PONG", "REST ROOM"].map(sign).join(" "));
console.log(out.some((n) => n.kids.includes("api")));'
  [ "$status" -eq 0 ]
  # Centred on rooms 110, 110, 150 and 110 wide (at x 0, 110, 220 and 370, so with middles at 55, 165, 295 and 425) and 3
  # units down, at 2 px a unit; each sign is as wide as its text (size 9: 0.62 an em a letter, and 12 across) and 14 high.
  # API: 110 - 28.74 / 2, WEB: 330 - 28.74 / 2, LEADS: 590 - 39.9 / 2, MEETING: 850 - 51.06 / 2.
  [ "${lines[0]}" = "95.63,6,14 315.63,6,14 570.05,6,14 824.47,6,14" ]
  # The bottom row's rooms (96, 100, 104, 96 and 84 wide, from x 0) have middles 48, 146, 248, 348 and 438; their signs end 3
  # units above the floor's bottom (288), so at 2 px a unit they end at 570 and, 14 high, start at 556.
  # OWNER (5 letters, 39.9 wide): 96 - 19.95. KITCHEN (7, 51.06): 292 - 25.53. LOUNGE (6, 45.48): 496 - 22.74.
  # PING PONG (9, 62.22): 696 - 31.11. REST ROOM (9, 62.22): 876 - 31.11.
  [ "${lines[1]}" = "76.05,556,14 266.47,556,14 473.26,556,14 664.89,556,14 844.89,556,14" ]
  [ "${lines[2]}" = "false" ]
}

@test "no furniture is drawn under a bottom-row room's sign, on any pane from the plan's own size up" {
  run draw_js '
const crew = await import("./crew.mjs");
const floorOf = new Set([draw.PAL.wall, draw.PAL.window, draw.PAL.oak, draw.PAL.oakLine, draw.PAL.slate, draw.PAL.slateLine, draw.PAL.cream, draw.PAL.cream2,
  draw.PAL.green, draw.PAL.greenLine, draw.PAL.purple, draw.PAL.purpleLine, draw.PAL.teal, draw.PAL.tealLine, draw.PAL.corr, draw.PAL.corrLine, draw.PAL.runner, draw.PAL.runnerEdge]);
const box = (o) => {
  if (o.div) return { x0: o.div.x, y0: o.div.y, x1: o.div.x + o.div.w, y1: o.div.y + o.div.h };
  const pts = o.cmds.filter((c) => c.length >= 3).map((c) => [c[c.length - 2], c[c.length - 1]]);
  return { x0: Math.min(...pts.map((p) => p[0])), y0: Math.min(...pts.map((p) => p[1])), x1: Math.max(...pts.map((p) => p[0])), y1: Math.max(...pts.map((p) => p[1])) };
};
const bad = new Set();
let seen = 0;
for (const repos of [["api"], ["api", "web"], ["api", "web", "docs", "ops", "site"]]) for (const aspect of [0, 1.2, 1.7, 2.6]) for (const k of [1, 1.5, 2, 3.5]) {
  const L = crew.layoutCrew([], repos, aspect, {});
  const g = draw.floorLayer(L, k);
  g.build();
  const items = g.ops.filter((o) => !floorOf.has(o.fill.slice(0, 7)));
  for (const r of L.rooms.filter((q) => q.row === "bottom")) {
    const s = draw.roomNameBox(r, k);
    const sign = { x0: s.x / k, x1: (s.x + s.w) / k, y0: s.y / k, y1: (s.y + s.h) / k };
    seen++;
    for (const o of items) {
      const b = box(o);
      if (b.x0 < sign.x1 && sign.x0 < b.x1 && b.y0 < sign.y1 && sign.y0 < b.y1) bad.add(r.kind + ":" + o.fill + ":" + [b.x0, b.y0, b.x1, b.y1].map((v) => Math.round(v * 10) / 10).join("/") + "@" + k);
    }
  }
}
console.log(seen, [...bad].join(" ") || "clear");'
  [ "$status" -eq 0 ]
  [ "$output" = "240 clear" ]
}

@test "every walk between any two desk seats or room spots, as the renderer draws it, crosses a wall only through a door" {
  run draw_js '
const crew = await import("./crew.mjs");
let walks = 0, tooLong = 0;
const bad = new Set();
for (const [repos, aspect] of [[["api", "web"], 0], [["api", "web", "docs"], 2.2], [["api"], 1.2]]) {
  const L = crew.worldFor(repos, aspect);
  const t = 2.4, botY = L.corr.y + L.corr.h;
  const walls = [];
  for (const r of L.rooms) {
    const wy = r.row === "top" ? L.corr.y - 1.2 : botY - 2.2;
    walls.push({ x: r.x, y: wy, w: r.door - 9 - r.x, h: t }, { x: r.door + 9, y: wy, w: r.x + r.w - r.door - 9, h: t });
    if (r.x > 0) walls.push({ x: r.x - t / 2, y: r.y, w: t, h: r.h });
  }
  const places = [...L.desks, L.mattDesk].map((d) => d.seat).concat(Object.values(L.spots).flat());
  const hits = (a, b) => { for (let i = 0; i <= 300; i++) { const x = a.x + (b.x - a.x) * i / 300, y = a.y + (b.y - a.y) * i / 300; if (walls.some((w) => x > w.x + 0.3 && x < w.x + w.w - 0.3 && y > w.y + 0.3 && y < w.y + w.h - 0.3)) return true; } return false; };
  for (const a of places) for (const b of places) {
    if (a === b) continue;
    walks++;
    const legs = crew.legsOf(a, crew.pathTo(L, "p", a, b));
    if (legs.length > draw.SLOTS) tooLong++;
    // The renderer draws the walk as SLOTS links: link i moves by (dx, dy) from where the one before ended.
    const links = crew.walkChain(a, legs, draw.SLOTS).links;
    let at = a;
    for (const l of links) { const to = { x: at.x + l.dx, y: at.y + l.dy }; if (hits(at, to)) bad.add(Math.round(a.x) + "," + Math.round(a.y) + " to " + Math.round(b.x) + "," + Math.round(b.y)); at = to; }
    if (Math.abs(at.x - b.x) > 0.01 || Math.abs(at.y - b.y) > 0.01) bad.add("ends off the goal");
  }
}
console.log(walks > 2000, tooLong, [...bad].length, [...bad].slice(0, 3).join(" | "));'
  [ "$status" -eq 0 ]
  [ "$output" = "true 0 0 " ]
}

@test "a walk from any kitchen spot to any ping pong spot, as drawn, goes out by the kitchen door, along the corridor and in by the ping pong door" {
  run draw_js '
const crew = await import("./crew.mjs");
let bad = 0, walks = 0;
for (const repos of [["api"], ["api", "web"], []]) for (const aspect of [0, 1.2, 1.6, 2.2]) {
  const L = crew.worldFor(repos, aspect);
  const kit = L.rooms.find((r) => r.kind === "kitchen"), pong = L.rooms.find((r) => r.kind === "pong");
  for (const a of L.spots.kitchen) for (const b of L.spots.pong) {
    walks++;
    const legs = crew.legsOf(a, crew.pathTo(L, "p", a, b));
    let at = a; const pts = [];
    for (const l of crew.walkChain(a, legs, draw.SLOTS).links) { at = { x: at.x + l.dx, y: at.y + l.dy }; pts.push(at); }
    const corr = (p) => p.y >= L.corr.y && p.y <= L.corr.y + L.corr.h;
    const inKitchen = (p) => p.x >= kit.x && p.x <= kit.x + kit.w && p.y >= kit.y && p.y <= kit.y + kit.h;
    const inPong = (p) => p.x >= pong.x && p.x <= pong.x + pong.w && p.y >= pong.y && p.y <= pong.y + pong.h;
    const first = pts[0], lane = pts.filter(corr);
    // the first stop is the kitchen door, above the spot; the corridor is walked between the doors; the last stop is the spot
    if (!(Math.abs(first.x - kit.door) < 0.01 && first.y < a.y && inKitchen(first))) bad++;
    else if (lane.length !== 2 || lane[0].x !== kit.door || lane[1].x !== pong.door) bad++;
    else if (!pts.every((p) => inKitchen(p) || corr(p) || inPong(p))) bad++;
    else if (Math.abs(at.x - b.x) > 0.01 || Math.abs(at.y - b.y) > 0.01) bad++;
  }
}
console.log(walks, bad);'
  [ "$status" -eq 0 ]
  [ "$output" = "288 0" ]
}

@test "the wall screen says how many agents are running, in the singular for one, and the text fits the screen" {
  run draw_js '
console.log([0, 1, 4, 12].map(draw.agentsRunning).join(" | "));'
  [ "$status" -eq 0 ]
  [ "$output" = "0 agents running | 1 agent running | 4 agents running | 12 agents running" ]
}

@test "the copy icons are drawn paths, built once per kind, size and colour" {
  run draw_js '
const a = draw.iconEl("copy", 14, "#999999"), b = draw.iconEl("copy", 14, "#999999"), c = draw.iconEl("copied", 14, "#999999");
const builds = () => JSON.stringify(a.node.kids[0].node.kids.length);
console.log(builds(), c.node.kids[0].node.kids.length, log.builds);
draw.iconEl("copy", 14, "#999999").node.kids[0];
console.log(log.builds);'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "2 1 3" ]
  [ "${lines[1]}" = "3" ]
}

@test "message text is 14 px on a 20 px line, and the message box and Send are 30 px tall" {
  run grep -c 'text_size(14).line_height("20px")' "$BATS_TEST_DIRNAME/../office/crew-office/panel.js"
  [ "$output" = "4" ]  # the log, the box (its frame and its text) and the mic line that stands in for the box
  run grep -c 'min_h(30)\|\.h(30)' "$BATS_TEST_DIRNAME/../office/crew-office/panel.js"
  [ "$output" = "5" ]  # the box and Send, the mic button and its live line, and the paperclip, all 30
}

@test "Waffles is drawn from above: long left-right facing east or west, long up and down facing north or south" {
  run draw_js '
const seen = [];
const el = draw.Layer.prototype.el;
draw.Layer.prototype.el = function () { seen.push(this); return el.call(this); };
const extent = (face) => {
  seen.length = 0;
  draw.dogEls({ id: "dog", state: "sit", dir: 1 }, 1, true, face);
  const pts = seen.flatMap((l) => l.ops).filter((o) => o.fill === draw.PAL.dog).flatMap((o) => o.cmds).filter((c) => c.length >= 3 && typeof c[1] === "number" && typeof c[2] === "number");
  const xs = pts.map((c) => c[1]), ys = pts.map((c) => c[2]);
  return (Math.max(...xs) - Math.min(...xs)) > (Math.max(...ys) - Math.min(...ys)) ? "wide" : "tall";
};
console.log(["e", "w", "n", "s"].map(extent).join(" "));'
  [ "$status" -eq 0 ]
  [ "$output" = "wide wide tall tall" ]
}

@test "Waffles standing still is drawn from above, long along the way she last walked: the layout's face is always south at rest, so dir decides" {
  run draw_js '
const seen = [];
const el = draw.Layer.prototype.el;
draw.Layer.prototype.el = function () { seen.push(this); return el.call(this); };
const head = (dir) => {
  seen.length = 0;
  draw.dogEls({ id: "dog", state: "sit", face: "s", dir }, 1, false, "s");
  const pts = seen.flatMap((l) => l.ops).filter((o) => o.fill === draw.PAL.dog).flatMap((o) => o.cmds).filter((c) => c.length >= 3 && typeof c[1] === "number");
  const xs = pts.map((c) => c[1]), ys = pts.map((c) => c[2]);
  const eyes = seen.flatMap((l) => l.ops).filter((o) => o.fill === draw.PAL.eye);
  const ex = eyes.map((o) => o.cmds[0][1]);
  return [(Math.max(...xs) - Math.min(...xs)) > (Math.max(...ys) - Math.min(...ys)) ? "wide" : "tall", Math.min(...ex) > 30 ? "east" : "west"].join(":");
};
console.log([head(1), head(-1)].join(" "));'
  [ "$status" -eq 0 ]
  [ "$output" = "wide:east wide:west" ]
}

@test "a walker's bob and arm elements keep their ids and loops through a turn, so the swing keeps its phase at a corner" {
  run draw_js '
import("./crew.mjs").then((crew) => {
  const L = crew.layoutCrew([], ["api"], 0, {});
  const m = L.people.find((p) => p.id === "matt");
  // Every element with an id or a loop, in draw order: what the renderer would match from one render to the next.
  const keyed = (nodes) => { const n = []; const walk = (x) => { if (x && x.node) { const p = x.node.props, l = x.node.loops || []; if (p.id || l.length) n.push((p.id ? p.id[0] : "-") + ":" + l.map((q) => q[0] + "/" + q[1].period).join(",")); } for (const k of (x && x.node ? x.node.kids : [])) walk(k); }; nodes.forEach(walk); return n; };
  const shape = (face) => JSON.stringify(keyed(draw.personEls(m, 2, face, true, L, false)));
  const e = shape("e"), w = shape("w"), s = shape("s"), n = shape("n");
  console.log(e === w, e === s, e === n, JSON.parse(e).length, new Set(JSON.parse(e).map((k) => k.split(":")[0]).filter((k) => k !== "-")).size);
});'
  [ "$status" -eq 0 ]
  [ "$output" = "true true true 3 3" ]
}

@test "the floor as an SVG: its paths, circles and rounded rectangles in world units, alpha as fill-opacity" {
  run draw_js '
const g = new draw.Layer(1, 0, 0, 100, 50, "", true).rounded().rect(10, 5, 20, 10, "#112233").circ(50, 25, 5, "#445566").rr(60, 10, 30, 20, 4, "#77889988");
console.log(draw.floorSvg(g, 100, 50));'
  [ "$status" -eq 0 ]
  [ "$output" = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 50" width="100" height="50"><path d="M10 5L30 5L30 15L10 15Z" fill="#112233"/><ellipse cx="50" cy="25" rx="5" ry="5" fill="#445566"/><rect x="60" y="10" width="30" height="20" rx="4" fill="#778899" fill-opacity="0.533"/></svg>' ]
}

@test "the floor's SVG can be drawn at a larger size, with the same viewBox, so a bigger picture is not a stretched small one" {
  run draw_js '
const g = new draw.Layer(1, 0, 0, 100, 50, "", true).rect(10, 5, 20, 10, "#112233");
console.log(draw.floorSvg(g, 100, 50, 4));'
  [ "$status" -eq 0 ]
  [ "$output" = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 50" width="400" height="200"><path d="M10 5L30 5L30 15L10 15Z" fill="#112233"/></svg>' ]
}

@test "the live floor's SVG has one shape for every shape the floor layer draws, and no bad number or colour" {
  run draw_js '
import("./crew.mjs").then((crew) => {
  const L = crew.layoutCrew([], ["api", "web"], 0, {});
  const g = draw.floorLayer(L, 3);
  const svg = draw.floorSvg(g, L.W, L.H);
  const shapes = (svg.match(/<(path|rect|ellipse) /g) || []).length;
  // Each kind to its own element: circles and the ellipse images are ellipses, other rounded divs rects, the rest paths.
  const ellipses = g.ops.filter((o) => o.div && (o.div.r < 0 || o.div.svg)).length;
  const rects = g.ops.filter((o) => o.div && o.div.r >= 0 && !o.div.svg).length;
  const kinds = [(svg.match(/<ellipse /g) || []).length === ellipses, (svg.match(/<rect /g) || []).length === rects, ellipses > 10 && g.ops.some((o) => o.div && o.div.svg)].join("");
  const fills = [...svg.matchAll(/fill="([^"]*)"/g)].map((m) => m[1]);
  console.log(kinds, shapes === g.ops.length, g.ops.length > 500, /NaN|undefined|Infinity/.test(svg), fills.every((f) => /^#[0-9a-f]{6}$/i.test(f)), svg.length < 400000);
});'
  [ "$status" -eq 0 ]
  [ "$output" = "truetruetrue true true false true true" ]
}

@test "a floor's SVG file name follows its plan and its size: the same, the same name; another plan or another size, another" {
  run draw_js '
import("./crew.mjs").then((crew) => {
  const k1 = crew.floorKey(crew.layoutCrew([], ["api"], 0, {})), k2 = crew.floorKey(crew.layoutCrew([], ["api", "web"], 0, {}));
  const a = draw.floorSvgName(k1, 4), b = draw.floorSvgName(k1, 4), c = draw.floorSvgName(k2, 4), d = draw.floorSvgName(k1, 6);
  console.log(/^crew-office-floor-[0-9a-f]{8}\.svg$/.test(a), a === b, a === c, a === d);
});'
  [ "$status" -eq 0 ]
  [ "$output" = "true true false false" ]
}

@test "on a wide floor the kitchen's left counter keeps 3 units from the left wall and its right counter 2 from the right wall" {
  run draw_js '
import("./crew.mjs").then((crew) => {
  const out = [];
  for (const repos of [["api", "web"], ["api", "web", "docs"]]) {
    const L = crew.layoutCrew([], repos, 0, {});
    const g = draw.floorLayer(L, 3);
    const kit = L.rooms.find((r) => r.kind === "kitchen");
    // A counter is a 11 unit tall rounded box in the counter grey: the div is in world units.
    const cs = g.ops.filter((o) => o.div && o.div.r >= 0 && o.fill === draw.PAL.counter && o.div.h === 11)
      .map((o) => ({ x: o.div.x, w: o.div.w })).sort((a, b) => a.x - b.x);
    out.push(cs.length, +(cs[0].x - kit.x).toFixed(2), +(kit.x + kit.w - (cs[1].x + cs[1].w)).toFixed(2));
  }
  console.log(out.join(" "));
});'
  [ "$status" -eq 0 ]
  [ "$output" = "2 3 2 2 3 2" ]
}

# Everything a dogEls call draws: each layer's ops, plus the node tree's props and loops.
DOG_DUMP='
const seen = [];
const el = draw.Layer.prototype.el;
draw.Layer.prototype.el = function () { seen.push(this); return el.call(this); };
const dump = (p, walking, face) => {
  seen.length = 0;
  const out = draw.dogEls(p, 1, walking, face);
  const tree = (x) => x && x.node ? { p: x.node.props, l: x.node.loops, k: x.node.kids.map(tree) } : x;
  return JSON.stringify([seen.map((l) => l.ops), out.map(tree)]);
};
const sha = (s) => require("crypto").createHash("sha1").update(s).digest("hex").slice(0, 12);'

@test "Waffles asleep, and walking north or south, are drawn exactly as before" {
  run draw_js "import('crypto').then(({ createHash }) => { globalThis.require = () => ({ createHash });
$DOG_DUMP
console.log([dump({ id: 'dog', state: 'sleep', dir: 1 }, false, 'e'), dump({ id: 'dog', state: 'sit', dir: 1 }, true, 'n'), dump({ id: 'dog', state: 'sit', dir: 1 }, true, 's')].map(sha).join(' ')); });"
  [ "$status" -eq 0 ]
  [ "$output" = "2d060788b7b1 c4cd75f8b713 42ab32f3fa59" ]
}

@test "Waffles walking or standing, facing any way, has her head on the facing side, two ears, two eyes and four legs, and no snout" {
  run draw_js "
const calls = [], circs = [];
const ell = draw.Layer.prototype.ell;
draw.Layer.prototype.ell = function (x, y, rx, ry, fill) { calls.push({ x, y, rx, ry, fill }); return ell.call(this, x, y, rx, ry, fill); };
const circ = draw.Layer.prototype.circ;
draw.Layer.prototype.circ = function (x, y, r, fill) { circs.push({ x, y, r, fill }); return circ.call(this, x, y, r, fill); };
const out = [];
const cases = [['n', true, 0, -1], ['s', true, 0, 1], ['e', true, 1, 0], ['w', true, -1, 0], ['s', false, 1, 0], ['s', false, -1, 0]];
for (const [face, walking, fx, fy] of cases) {
  calls.length = 0; circs.length = 0;
  const dir = walking ? 1 : fx;
  const els = draw.dogEls({ id: 'dog', state: 'sit', face: 's', dir }, 1, walking, face);
  const ahead = (c) => fx * (c.x - 30) + fy * (c.y - 30);
  const body = calls.find((c) => c.fill === draw.PAL.dog && Math.max(c.rx, c.ry) === 6 && Math.min(c.rx, c.ry) === 3.6);
  const head = circs.find((c) => c.fill === draw.PAL.dog && c.r === 3);
  const ears = calls.filter((c) => c.fill === draw.PAL.dogDark && Math.max(c.rx, c.ry) === 1.6);
  const eyes = circs.filter((c) => c.fill === draw.PAL.eye);
  const feet = els.slice(1, 5);
  out.push([
    ahead(head) === 6,                                         // the head is out in front of the body
    ears.length === 2 && ears.every((e) => ahead(e) > 5),      // both ears at the head
    eyes.length === 2 && eyes.every((e) => ahead(e) > 7),      // both eyes on its front
    feet.length === 4 && feet.every((e) => e.node.props.top && e.node.props.left),  // four feet
    calls.filter((c) => c.fill === draw.PAL.dog && c.rx !== c.ry).length === 1, // one body, no snout
  ].join(','));
}
console.log(out.join(' '));"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'true,true,true,true,true %.0s' 1 2 3 4 5 6 | sed 's/ $//')" ]
}

@test "a screen that is off draws nothing, where a dim one and a working one draw a strip" {
  run draw_js '
const world = (await import("./crew.mjs")).worldFor(["api"]);
const d = world.mattDesk;
console.log(draw.glow(d, "off", 4).length, draw.glow(d, "dim", 4).length, draw.glow(d, "work", 4).length);'
  [ "$status" -eq 0 ]
  [ "$output" = "0 1 2" ]
}

# The ids and pulse of every element under the listening mark, at the smallest and largest scales the office fits.
listen_look='
const world = (await import("./crew.mjs")).worldFor(["api"]);
const all = (n, out = []) => { out.push(n); for (const k of n.kids) if (k && k.node) all(k.node, out); return out; };
const mark = (k) => all(draw.listeningEl({ id: "sheba", state: "idle" }, k, world).node);
const ids = (k) => mark(k).map((n) => n.props.id && n.props.id[0]).filter(Boolean);'

@test "a voice mark's bubble is built once and reused by every render, and again only for another scale or place" {
  run draw_js '
const world = (await import("./crew.mjs")).worldFor(["api"]);
const out = [];
for (const fn of [draw.listeningEl, draw.sentEl, draw.thinkingEl, draw.speakingEl]) {
  const p = { id: "sheba", state: "idle" };
  fn(p, 3, world);
  const first = log.builds;
  fn(p, 3, world); fn({ id: "amy", state: "idle" }, 3, world);
  out.push(log.builds - first);
}
const n = log.builds;
draw.listeningEl({ id: "sheba", state: "idle" }, 5, world);
const scaled = log.builds - n;
draw.listeningEl({ id: "sheba", state: "idle", tag: { up: true } }, 5, world);
console.log(n > 0, out.join(","), scaled > 0, log.builds - n > scaled);'
  [ "$status" -eq 0 ]
  [ "$output" = "true 0,0,0,0 true true" ]
}

@test "the listening mark is an ear that pulses, and no microphone, at the smallest and the largest scale" {
  run draw_js "$listen_look"'
for (const k of [1, 8]) {
  const pulse = mark(k).filter((n) => n.loops && n.loops.some(([prop, o]) => prop === "opacity" && o.from === 0.45 && o.to === 1 && o.period === 700));
  console.log(k, ids(k).join(","), pulse.length, pulse.map((n) => n.props.id && n.props.id[0]).join(","));
}'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "1 listen-sheba,listen-sheba-ear 1 listen-sheba-ear" ]
  [ "${lines[1]}" = "8 listen-sheba,listen-sheba-ear 1 listen-sheba-ear" ]
}

@test "the listening mark's ear is Maya's line ear: one icon in the ink, filling the bubble's box, drawn in the speaking bars' stroke" {
  run draw_js "$listen_look"'
const fs = await import("node:fs");
const ear = mark(8).find((n) => n.props.id && n.props.id[0] === "listen-sheba-ear");
const icons = all(ear).slice(1);
console.log(icons.length, icons[0].svg, icons[0].props.text_color[0] === draw.PAL.screenInk, ear.props.w[0] / 8, ear.props.h[0] / 8);
const file = fs.readFileSync(process.env.REPO_ROOT + "/office/crew-office/icons/ear.svg", "utf8");
console.log(/viewBox="-4.5 -5 9 9"/.test(file), /stroke-width="1.1"/.test(file), /stroke-linecap="round"/.test(file), (file.match(/<path /g) || []).length);'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "1 mods/crew-office/icons/ear.svg true 9 9" ]
  [ "${lines[1]}" = "true true true 2" ]
}

@test "the ear is green after a send and red after a failure, holds still, and keeps the one ear icon" {
  run draw_js "$listen_look"'
const one = (fn) => {
  const nodes = all(fn({ id: "sheba", state: "idle" }, 8, world).node);
  const ear = nodes.find((n) => n.props.id && n.props.id[0] === "listen-sheba-ear");
  const icon = all(ear).slice(1)[0];
  return [icon.svg, icon.props.text_color[0], (ear.loops || []).length, ids(8).length];
};
console.log(JSON.stringify([one(draw.sentEl), draw.PAL.work]));
console.log(JSON.stringify([one(draw.failedEl), draw.PAL.red]));
console.log(JSON.stringify(one(draw.listeningEl)[1] === draw.PAL.screenInk));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = '[["mods/crew-office/icons/ear.svg","#3fae69",0,2],"#3fae69"]' ]
  [ "${lines[1]}" = '[["mods/crew-office/icons/ear.svg","#d9483b",0,2],"#d9483b"]' ]
  [ "${lines[2]}" = "true" ]
}

# The office is redrawn on every ping and every change of an agent, within herdr's deadline for a render (#229).

@test "a figure drawn again builds no new path, and a figure at another scale builds its own" {
  run draw_js '
const world = (await import("./crew.mjs")).worldFor(["api"]);
const person = { id: "sheba", name: "sheba", state: "idle", x: 40, y: 40 };
draw.personEls(person, 2, "s", false, world);
const first = log.builds;
draw.personEls(person, 2, "s", false, world);
draw.personEls({ ...person }, 2, "s", false, world);
const again = log.builds - first;
const el = draw.personEls(person, 3, "s", false, world);
console.log(first > 0, again, log.builds - first === first, el.length > 0);'
  [ "$status" -eq 0 ]
  [ "$output" = "true 0 true true" ]
}

@test "a reused path is of the same shape, colour apart: a stroke of another width builds its own" {
  run draw_js '
const line = (w, c) => new draw.Layer(1, 0, 0, 10, 10).line(0, 0, 5, 5, c, w).el().node.kids[0].node;
const a = line(1, "#111111"), b = line(1, "#222222"), c = line(2, "#111111");
console.log(a.path === b.path, a.fill, b.fill, a.path === c.path);'
  [ "$status" -eq 0 ]
  [ "$output" = "true #111111 #222222 false" ]
}

@test "the paths kept for reuse stay bounded: a window being resized does not pile them up" {
  run draw_js '
const dot = (k) => new draw.Layer(k, 0, 0, 10, 10).circ(5, 5, 2, "#111111").el().node.kids[0].node.path;
const first = dot(1);
for (let i = 2; i < 5000; i++) dot(i);
console.log(dot(4999) === dot(4999), dot(1) === first);'
  [ "$status" -eq 0 ]
  [ "$output" = "true false" ]
}

@test "a bust in the chat, drawn for most rows of a log, is under 80 path commands" {
  run draw_js '
const el = draw.bustEl("matt", 32, "#333333", "owner");
const paths = el.node.kids[0].node.kids.map((e) => e.node.path);
const n = paths.reduce((t, p) => t + p.cmds.length, 0);
console.log(paths.length > 2, n < 80 ? "under" : n);'
  [ "$status" -eq 0 ]
  [ "$output" = "true under" ]
}
