// Drawing for the crew office: the prototype's canvas shapes ported onto herdr-app's PathBuilder.
// Every shape is one `window.paint_path(path, colour)` element whose path is in pixels (or, for the floor and the night, percentages), relative to
// the element's own box. A Layer is such a box with its shapes in world units (the prototype's
// units: the floor is 288 high). No state lives here: main.js passes everything in, and the pure
// placement logic is in crew.js.
//
// Motion is native only: .loop() for gaits, typing and the ball, .transition() (with delays) on the
// movers that carry a person across the floor. What the API cannot do is listed in office/README.md.

import { div, svg, PathBuilder } from "gpui-kit";
import { look, hash, shiftOf, anchorOf, isLong, meetLeft } from "./crew.js";

// The prototype's floor palette (its --fl-* and --st-* tokens). The same in light and dark: dark
// mode darkens the floor with the night shading instead.
export const PAL = {
  wall: "#2b2f3a", window: "#a9d8f2", oak: "#d8a874", oakLine: "#c8965f", corr: "#c99a68", corrLine: "#b98a5a",
  runner: "#c0504a", runnerEdge: "#8f3530", slate: "#5a7a9a", slateLine: "#52708e", rugRed: "#b8433c", rugIn: "#e9dcc4",
  woodDark: "#5a3c2a", chair: "#2e3340", screen: "#1d2230", screenInk: "#a9d8f2", cream: "#f3ead6", cream2: "#e4d6b8",
  counter: "#7f8b9b", counterTop: "#d8dde4", appliance: "#2e3340", fridge: "#eef2f6", sage: "#9cb89a", table: "#b98a5e",
  green: "#5f9a6a", greenLine: "#568d60", pong: "#2f7d4f", white: "#ffffff", purple: "#8a7aa8", purpleLine: "#7f6f9d",
  orange: "#e58a3a", sofa: "#4f78b8", sofaDark: "#3d6299", pouf1: "#e8b94a", pouf2: "#d9607a", pouf3: "#4fb3a6",
  teal: "#6f9e9c", tealLine: "#67928f", bean: "#ece0c6", mats: ["#b8a7dd", "#a6d2a4", "#e0c48f", "#9cc3d9"], matLeads: "#95c3e6",
  desk: "#f6f1e8", deskEdge: "#d9cfbf", monitor: "#262a35", plant: "#4f9a55", plant2: "#6dbb5f", pot: "#c46a3c",
  books: ["#d9534f", "#f0ad4e", "#5bc0de", "#5cb85c", "#8e6bbf"], shelf: "#6b4a32",
  dogbed: "#c0504a", dogbedIn: "#f0e0c8", dog: "#d9a066", dogDark: "#8a5a2b", shade: "#0000002e", ball: "#ffffff",
  paddle: "#d9483b", eye: "#1c1c22", accent: "#d9573b", laptopKey: "#b9c1cc",
  work: "#3fae69", perm: "#e7a43a", q: "#4f8ff0", esc: "#d0509f", red: "#d9483b", idle: "#aab2bf",
  label: "#2b2f3ac7", labelInk: "#f6f3ec", chip: "#2b2f3a", chipInk: "#f6f3ec",
};

export const BLOCKED = { permission: [PAL.perm, "allow?"], question: [PAL.q, "?"], other: [PAL.esc, "!"] };
const STATE_RING = { working: PAL.work, done: PAL.work };
const BOX = 30; // half the side of a person's box, in world units: room for a bubble and a flag

// A shape is a list of path commands, built into its own path once and reused by every render.
// `pct` is the size of the layer's box in world units when its paths are to be written as percentages
// of the painted box: such a path does not depend on the scale, so a resize or a panel opening
// builds nothing again. (Plain loops: this runs a few thousand times in a script engine that is not fast.)
function buildPath(cmds, stroke, pct) {
  let b = stroke ? PathBuilder.stroke(stroke) : PathBuilder.fill();
  if (!pct) {
    for (let i = 0; i < cmds.length; i++) { const c = cmds[i]; b = b[c[0]](...c.slice(1)); }
    return b.build();
  }
  const fx = 1e6 / pct.w, fy = 1e6 / pct.h;
  for (let i = 0; i < cmds.length; i++) {
    const c = cmds[i];
    b = c.length === 1 ? b[c[0]]() : b[c[0]](Math.round(c[1] * fx) / 1e4 + "%", Math.round(c[2] * fy) / 1e4 + "%");
  }
  return b.build();
}

// Figures, busts, screens and laptops are described again on every render, mostly just as before, and
// building a path costs herdr's script engine far more than looking one up. A path is its commands (and a
// stroke's width), so a shape seen before takes the path built then; the colour belongs to the element.
const PATHS = new Map();
const PATHS_MAX = 2000; // a window being resized asks for scale after scale
function pathFor(cmds, stroke) {
  const key = `${stroke}|${cmds.join(";")}`;
  let path = PATHS.get(key);
  if (!path) {
    if (PATHS.size >= PATHS_MAX) PATHS.clear();
    path = buildPath(cmds, stroke, null);
    PATHS.set(key, path);
  }
  return path;
}

// The box around a shape's points, when they are all plain numbers (a percentage layer's are).
function boxOf(cmds) {
  let x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity;
  for (let i = 0; i < cmds.length; i++) {
    const c = cmds[i];
    if (c.length < 3) continue;
    const x = c[1], y = c[2];
    if (x < x0) x0 = x; if (x > x1) x1 = x; if (y < y0) y0 = y; if (y > y1) y1 = y;
  }
  return { x0, y0, x1, y1 };
}

/**
 * Opaque shapes of one colour that follow each other draw as one path (one element, in the same
 * order), unless one overlaps another already in that path (overlapping parts of a single path
 * may be left unfilled, and a shape that only touches its neighbour is safe) or the path would
 * pass MAX_CMDS commands.
 */
// A path with more commands than this takes too long to build in one go, so a merged path stops here.
export const MAX_CMDS = 300;

export function mergeOps(ops) {
  const out = [];
  for (let n = 0; n < ops.length; n++) {
    const o = ops[n];
    const last = out[out.length - 1];
    if (o.div) { out.push(o); continue; }
    const same = last && !last.div && !o.stroke && !last.stroke && o.fill === last.fill && o.fill.length === 7 && last.cmds.length + o.cmds.length <= MAX_CMDS;
    const box = same || o.fill.length === 7 ? boxOf(o.cmds) : null;
    let clear = same;
    if (same) {
      const bs = last.boxes;
      for (let i = 0; i < bs.length; i++) {
        const b = bs[i];
        if (box.x0 < b.x1 && b.x0 < box.x1 && box.y0 < b.y1 && b.y0 < box.y1) { clear = false; break; }
      }
    }
    if (clear) { for (let i = 0; i < o.cmds.length; i++) last.cmds.push(o.cmds[i]); last.boxes.push(box); }
    else out.push({ cmds: o.cmds.slice(), fill: o.fill, stroke: o.stroke, boxes: [box] });
  }
  return out;
}

// Corners of the polygon that stands in for a circle in a percentage layer: more for a bigger circle.
const sidesFor = (r) => (r < 2 ? 10 : r < 6 ? 14 : r < 15 ? 20 : 28);
const CORNER = 4; // points on each rounded corner there

/** A box on the floor holding shapes in world units. Built once, then `el()` makes the elements. */
export class Layer {
  // `pct`: write the paths as percentages of the box (floor layers: fills only, no strokes). Curves
  // become polygons there, so a path is only move_to, line_to and close.
  constructor(k, x, y, w, h, alpha = "", pct = false) {
    this.k = k; this.x = x; this.y = y; this.w = w; this.h = h; this.alpha = alpha; this.ops = []; this.pct = pct;
    this.s = pct ? 1 : k; this.merge = false; this.plan = null; this.paths = null;
    this.dx = 0; this.dy = 0; this.divs = false; this.mod = null;
  }
  /**
   * Draw this percentage layer's circles and rounded rectangles as rounded divs, which herdr draws
   * smoothly, and not as polygons, whose corners and steps show. (An ellipse that is not a circle
   * stays a polygon unless `svgs` says where the mod's ellipse images are: a div's radius would make it a pill.)
   */
  rounded() { this.divs = true; return this; }
  /**
   * Draw this rounded layer's ellipses as images from the mod's own `ellipses/` folder, one file per shape
   * ("<width>x<height>.svg", in world units, so the picture has the ellipse's own proportions), tinted with the
   * shape's colour. herdr draws an svg smoothly where it does not smooth a path. `mod` (a function, as the name
   * is settled after the mod starts) gives the folder's name under herdr's mods/.
   */
  svgs(mod) { this.mod = mod; return this; }
  /** Draw this layer's neighbouring same-colour shapes as one path each. */
  merged() { this.merge = true; this.plan = null; this.paths = null; return this; }
  /** The same shapes at another scale. A percentage layer keeps its paths. */
  at(k) {
    if (k === this.k) return this;
    this.k = k;
    if (!this.pct) { this.s = k; this.plan = null; this.paths = null; }
    return this;
  }
  X(x) { return (x + this.dx - this.x) * this.s; }
  Y(y) { return (y + this.dy - this.y) * this.s; }
  /** Draw `fn` with everything moved by (dx, dy): a room's furniture, drawn in the prototype's coordinates. */
  shifted(dx, dy, fn) {
    const [ox, oy] = [this.dx, this.dy];
    this.dx += dx; this.dy += dy;
    fn(this);
    this.dx = ox; this.dy = oy;
    return this;
  }
  add(cmds, fill, stroke = 0) {
    if (this.pct && stroke) throw new Error("a percentage layer draws fills only");
    const c = this.alpha && fill.length === 7 ? fill + this.alpha : fill;
    this.ops.push({ cmds: [...cmds], fill: c, stroke });
    this.plan = null; this.paths = null;
    return this;
  }
  // A rounded div: its box in world units, its corner radius in world units (-1: a circle).
  // `svg`: the file in ellipses/ that draws it instead, an ellipse.
  addDiv(x, y, w, h, r, fill, svg) {
    const c = this.alpha && fill.length === 7 ? fill + this.alpha : fill;
    this.ops.push({ cmds: [], fill: c, stroke: 0, div: svg ? { x, y, w, h, r, svg } : { x, y, w, h, r } });
    this.plan = null; this.paths = null;
    return this;
  }
  rect(x, y, w, h, fill) {
    const X = this.X(x), Y = this.Y(y), W = w * this.s, H = h * this.s;
    return this.add([["move_to", X, Y], ["line_to", X + W, Y], ["line_to", X + W, Y + H], ["line_to", X, Y + H], ["close"]], fill);
  }
  rr(x, y, w, h, r, fill) {
    const X = this.X(x), Y = this.Y(y), W = w * this.s, H = h * this.s;
    const R = Math.min(r * this.s, W / 2, H / 2);
    if (this.pct && this.divs) return this.addDiv(X, Y, W, H, Math.min(r, w / 2, h / 2), fill);
    if (this.pct) {
      // Clockwise on screen, a quarter circle at each corner.
      const pts = [];
      [[X + W - R, Y + R, -Math.PI / 2], [X + W - R, Y + H - R, 0], [X + R, Y + H - R, Math.PI / 2], [X + R, Y + R, Math.PI]].forEach(([cx, cy, a0]) => {
        for (let i = 0; i <= CORNER; i++) { const a = a0 + (Math.PI / 2) * (i / CORNER); pts.push([cx + R * Math.cos(a), cy + R * Math.sin(a)]); }
      });
      return this.add([["move_to", ...pts[0]], ...pts.slice(1).map((p) => ["line_to", ...p]), ["close"]], fill);
    }
    return this.add([["move_to", X + R, Y], ["line_to", X + W - R, Y], ["arc_to", R, R, 0, false, true, X + W, Y + R],
      ["line_to", X + W, Y + H - R], ["arc_to", R, R, 0, false, true, X + W - R, Y + H],
      ["line_to", X + R, Y + H], ["arc_to", R, R, 0, false, true, X, Y + H - R],
      ["line_to", X, Y + R], ["arc_to", R, R, 0, false, true, X + R, Y], ["close"]], fill);
  }
  ell(x, y, rx, ry, fill) {
    const X = this.X(x), Y = this.Y(y), RX = rx * this.s, RY = ry * this.s;
    if (this.pct && this.divs && rx === ry) return this.addDiv(X - RX, Y - RY, 2 * RX, 2 * RY, -1, fill);
    if (this.pct && this.divs && this.mod) return this.addDiv(X - RX, Y - RY, 2 * RX, 2 * RY, 0, fill, `${2 * rx}x${2 * ry}.svg`);
    if (this.pct) {
      const pts = [];
      // (A rounded layer's ellipses are few, so they get many sides: their corners would show as facets.)
      const n = this.divs ? (Math.max(rx, ry) < 6 ? 36 : 120) : sidesFor(Math.max(rx, ry));
      for (let i = 0; i < n; i++) { const a = (2 * Math.PI * i) / n; pts.push([X + RX * Math.cos(a), Y + RY * Math.sin(a)]); }
      return this.add([["move_to", ...pts[0]], ...pts.slice(1).map((p) => ["line_to", ...p]), ["close"]], fill);
    }
    return this.add([["move_to", X + RX, Y], ["arc_to", RX, RY, 0, false, true, X - RX, Y], ["arc_to", RX, RY, 0, false, true, X + RX, Y], ["close"]], fill);
  }
  circ(x, y, r, fill) { return this.ell(x, y, r, r, fill); }
  ring(x, y, r, stroke, lw) {
    const X = this.X(x), Y = this.Y(y), R = r * this.s;
    return this.add([["move_to", X + R, Y], ["arc_to", R, R, 0, false, true, X - R, Y], ["arc_to", R, R, 0, false, true, X + R, Y], ["close"]], stroke, lw * this.s);
  }
  line(x1, y1, x2, y2, stroke, lw) {
    return this.add([["move_to", this.X(x1), this.Y(y1)], ["line_to", this.X(x2), this.Y(y2)]], stroke, lw * this.s);
  }
  poly(points, fill) {
    const [first, ...rest] = points.map(([x, y]) => [this.X(x), this.Y(y)]);
    return this.add([["move_to", ...first], ...rest.map((p) => ["line_to", ...p]), ["close"]], fill);
  }
  // A circular sector of the head, as the prototype's hair: arc a0 to a1 (radians, clockwise on screen).
  fan(cx, cy, r, a0, a1, fill, from) {
    const p = (a) => [this.X(cx + Math.cos(a) * r), this.Y(cy + Math.sin(a) * r)];
    const [sx, sy] = p(a0), [ex, ey] = p(a1);
    const R = r * this.s;
    const cmds = from ? [["move_to", this.X(from[0]), this.Y(from[1])], ["line_to", sx, sy]] : [["move_to", sx, sy]];
    cmds.push(["arc_to", R, R, 0, a1 - a0 > Math.PI, true, ex, ey], ["close"]);
    return this.add(cmds, fill);
  }
  get done() { return !!this.plan && !!this.paths && this.paths.length === this.plan.length; }
  /**
   * Build the paths not built yet, stopping once `limit` ms have gone (after at least one), so a
   * big layer can be built over several renders instead of past herdr's render deadline. Working
   * out which shapes share a path is a step of its own. Without a limit it does everything. Answers
   * whether every path is built.
   */
  build(limit) {
    if (!this.plan) {
      this.plan = this.merge ? mergeOps(this.ops) : this.ops; this.paths = [];
      if (limit !== undefined && this.merge) return this.plan.length === 0;
    }
    const pct = this.pct ? { w: this.w * this.s, h: this.h * this.s } : null;
    const t = Date.now();
    while (this.paths.length < this.plan.length) {
      const o = this.plan[this.paths.length];
      // (A percentage layer keeps its own paths: the floor is built once a plan.)
      this.paths.push(o.div ? { fill: o.fill, div: o.div } : { fill: o.fill, path: pct ? buildPath(o.cmds, o.stroke, pct) : pathFor(o.cmds, o.stroke) });
      if (limit !== undefined && Date.now() - t >= limit) break;
    }
    return this.paths.length === this.plan.length;
  }
  /** The box as an element. Its shapes are absolute children that each fill it. */
  el(limit, size) {
    this.build(limit);
    // `size` ({w, h} in px) stretches a percentage layer over another box: the last finished floor stands in for a new plan's.
    const w = size ? size.w : this.w * this.k, h = size ? size.h : this.h * this.k;
    return div().absolute().left(this.x * this.k).top(this.y * this.k).w(w).h(h)
      .children(this.paths.map((g) => this.shape(g)));
  }
  /** One built shape as an element: a path that fills the box, or a rounded div placed in it by percentages. */
  shape(g) {
    if (!g.div) return window.paint_path(g.path, g.fill).absolute().left(0).top(0).size_full();
    const { x, y, w, h, r } = g.div;
    const P = (v, whole) => Math.round((v / whole) * 1e6) / 1e4 + "%";
    const box = div().absolute().left(P(x, this.w)).top(P(y, this.h)).w(P(w, this.w)).h(P(h, this.h));
    if (g.div.svg) return box.child(svg(`mods/${this.mod()}/ellipses/${g.div.svg}`).size_full().text_color(g.fill));
    const el = box.bg(g.fill);
    return r < 0 ? el.rounded_full() : el.rounded(r * this.k);
  }
  /**
   * A finished percentage layer as an element that fills whatever box it is put in, so it is the same
   * element at every scale. Its paths are all built (`done`); the floor's own view returns it.
   */
  fillEl() {
    if (!this.pct || !this.done) throw new Error("fillEl needs a percentage layer whose paths are all built");
    return div().absolute().left(0).top(0).size_full()
      .children(this.paths.map((g) => this.shape(g)));
  }
}

// ---------- the chat avatar ----------

const BUST = 11.2; // the disc's width in floor units
const BUSTS = new Map();

// The points where the ellipse (cx, cy, rx, ry) and the circle (ox, oy, r) overlap, in order around
// the overlap: every point of one outline that lies inside the other. The overlap of two convex
// shapes is convex, so sorting by angle around its middle draws it. GPUI clips to rectangles, so
// the shoulders are cut to the disc here, in the path, and nothing needs clipping.
// (24 steps round each is smooth at a bust's size, and a log draws a bust on most of its rows.)
function lens(cx, cy, rx, ry, ox, oy, r, n = 24) {
  const pts = [];
  for (let i = 0; i < n; i++) {
    const a = (2 * Math.PI * i) / n;
    const e = [cx + rx * Math.cos(a), cy + ry * Math.sin(a)];
    if (Math.hypot(e[0] - ox, e[1] - oy) <= r) pts.push(e);
    const c = [ox + r * Math.cos(a), oy + r * Math.sin(a)];
    if (((c[0] - cx) / rx) ** 2 + ((c[1] - cy) / ry) ** 2 <= 1) pts.push(c);
  }
  const mx = pts.reduce((t, q) => t + q[0], 0) / pts.length, my = pts.reduce((t, q) => t + q[1], 0) / pts.length;
  return pts.sort((a, b) => Math.atan2(a[1] - my, a[0] - mx) - Math.atan2(b[1] - my, b[0] - mx));
}

/**
 * The person's floor figure as a head-and-shoulders bust, facing you, on the counter-top grey
 * (frame ok-cast). `ring` is the 1 px edge's colour. Same look(), long hair and headset as
 * personEls; the head sits 1.7 units above the body so the shoulders show under it.
 */
export function bustEl(name, size, ring, lookKey = "") {
  const key = `${String(name).toLowerCase()}@${size}@${lookKey}`;
  let g = BUSTS.get(key);
  if (!g) {
    const id = String(name).toLowerCase();
    const [hair, skin, shirt] = look(lookKey || id || "?");
    const c = BUST / 2, hy = 5.3, by = 7;
    g = new Layer(size / BUST, 0, 0, BUST, BUST);
    g.poly(lens(c, by, 6.2, 4.8, c, c, c), shirt);
    if (!lookKey && isLong(id)) g.circ(c, hy - 0.8, 4.3, hair);
    g.circ(c, hy, 3.7, skin);
    g.fan(c, hy - 0.4, 3.8, Math.PI * 0.95, Math.PI * 2.05, hair);
    g.poly([[c + 3.6, hy - 1], [c - 3.6, hy - 1], [c - 3.5, hy - 0.4], [c + 3.5, hy - 0.4]], hair);
    if (lookKey === "owner") g.ring(c, hy, 4.1, PAL.monitor, 0.8);
    BUSTS.set(key, g);
  }
  return div().flex_none().relative().w(size).h(size).rounded_full().bg(PAL.counterTop)
    .child(g.el())
    .child(div().absolute().left(0).top(0).w(size).h(size).rounded_full().border_1().border_color(ring));
}

// ---------- the copy icons ----------

const ICONS = new Map();

/**
 * A 24-unit line icon drawn as stroked paths at `size` px in `color`: "copy" (two sheets) or "copied" (a tick).
 * Drawn, not loaded from a file: svg(path) resolves against herdr's folder by the mod's own folder name, which
 * differs between the installed office and a dev copy. Built once per kind, size and colour.
 */
export function iconEl(kind, size, color) {
  const key = `${kind}|${size}|${color}`;
  let g = ICONS.get(key);
  if (!g) {
    g = new Layer(size / 24, 0, 0, 24, 24);
    const X = (x) => g.X(x), Y = (y) => g.Y(y), R = (r) => r * g.s;
    if (kind === "copy") {
      const [x, y, w, h, r] = [9, 9, 12, 12, 2.5];
      g.add([["move_to", X(x + r), Y(y)], ["line_to", X(x + w - r), Y(y)], ["arc_to", R(r), R(r), 0, false, true, X(x + w), Y(y + r)],
        ["line_to", X(x + w), Y(y + h - r)], ["arc_to", R(r), R(r), 0, false, true, X(x + w - r), Y(y + h)],
        ["line_to", X(x + r), Y(y + h)], ["arc_to", R(r), R(r), 0, false, true, X(x), Y(y + h - r)],
        ["line_to", X(x), Y(y + r)], ["arc_to", R(r), R(r), 0, false, true, X(x + r), Y(y), ], ["close"]], color, 2 * g.s);
      g.add([["move_to", X(5), Y(15)], ["line_to", X(4.5), Y(15)], ["arc_to", R(2.5), R(2.5), 0, false, true, X(2), Y(12.5)],
        ["line_to", X(2), Y(4.5)], ["arc_to", R(2.5), R(2.5), 0, false, true, X(4.5), Y(2)],
        ["line_to", X(12.5), Y(2)], ["arc_to", R(2.5), R(2.5), 0, false, true, X(15), Y(4.5)], ["line_to", X(15), Y(5)]], color, 2 * g.s);
    } else {
      g.add([["move_to", X(4), Y(12.5)], ["line_to", X(9), Y(17.5)], ["line_to", X(20), Y(6.5)]], color, 2.4 * g.s);
    }
    ICONS.set(key, g);
  }
  return div().flex_none().relative().w(size).h(size).child(g.el());
}

// ---------- the floor ----------

function planks(g, r, base, line, step) {
  g.rect(r.x, r.y, r.w, r.h, base);
  for (let y = r.y + step, i = 0; y < r.y + r.h; y += step, i++) {
    g.rect(r.x, y, r.w, 0.5, line);
    for (let x = r.x + ((i * 17) % 36); x < r.x + r.w; x += 36) g.rect(x, y - step, 0.5, step, line);
  }
}
function grid(g, r, base, line, step) {
  g.rect(r.x, r.y, r.w, r.h, base);
  for (let y = r.y + step; y < r.y + r.h; y += step) g.rect(r.x, y, r.w, 0.5, line);
  for (let x = r.x + step; x < r.x + r.w; x += step) g.rect(x, r.y, 0.5, r.h, line);
}
function plant(g, x, y, r) {
  g.circ(x, y, r, PAL.pot);
  g.circ(x, y, r * 0.78, PAL.plant);
  g.circ(x - r * 0.35, y - r * 0.3, r * 0.45, PAL.plant2);
  g.circ(x + r * 0.4, y + r * 0.2, r * 0.4, PAL.plant2);
}
function shelf(g, x, y, w, h) {
  g.rr(x, y, w, h, 1.5, PAL.shelf);
  let bx = x + 1.5, i = 0;
  while (bx < x + w - 3) {
    const bw = 2.2 + ((i * 7) % 3) * 0.7;
    g.rr(bx, y + 1, bw, h - 2, 0.5, PAL.books[i % 5]);
    bx += bw + 0.6; i++;
  }
}
const chairDot = (g, x, y) => g.circ(x, y, 4.6, PAL.chair);

function deskArt(g, d, mat) {
  g.rr(d.x, d.y, d.w, d.h, 2, PAL.desk);
  g.rect(d.x + 1, d.side === "n" ? d.y + d.h - 1 : d.y, d.w - 2, 1, PAL.deskEdge);
  const my = d.side === "n" ? d.y + d.h - 5 : d.y + 2;
  g.rr(d.cx - 7, my, 14, 3, 1, PAL.monitor);
  const ky = d.side === "n" ? d.y + 3 : d.y + d.h - 5;
  g.rr(d.cx - 5, ky, 10, 2.4, 0.8, PAL.counterTop);
  const props = [PAL.books[0], PAL.books[1], PAL.books[2], PAL.books[4]];
  const ph = hash(d.key);
  g.circ(d.x + (ph % 2 ? 4 : d.w - 4), ky + 1.2, 1.6, props[ph % 4]);
  if (mat) g.rr(d.x + (ph % 2 ? d.w - 8 : 3), ky - 0.2, 5, 3, 0.6, props[(ph >>> 3) % 4]);
}

/**
 * A percentage floor layer as one SVG picture in world units: what it would draw, as a file herdr can load
 * with image() and keep, so a frame paints a picture and does not build the floor's paths again.
 * Circles and the ellipse images (`div.svg`) become ellipses, other rounded divs rects; an eight-digit colour keeps
 * its alpha as fill-opacity. The viewBox is the world; `scale` sets the picture's own size (width and height) to that
 * many pixels a world unit, because herdr rasterises an image at its own size, so a small one drawn large is blurred.
 */
export function floorSvg(layer, W, H, scale = 1) {
  const n = (v) => +Number(v).toFixed(3);
  const col = (f) => (f.length === 9 ? `fill="${f.slice(0, 7)}" fill-opacity="${n(parseInt(f.slice(7), 16) / 255)}"` : `fill="${f}"`);
  const out = [`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${n(W)} ${n(H)}" width="${n(W * scale)}" height="${n(H * scale)}">`];
  for (const o of layer.ops) {
    if (o.div) {
      const d = o.div;
      out.push(d.r < 0 || d.svg
        ? `<ellipse cx="${n(d.x + d.w / 2)}" cy="${n(d.y + d.h / 2)}" rx="${n(d.w / 2)}" ry="${n(d.h / 2)}" ${col(o.fill)}/>`
        : `<rect x="${n(d.x)}" y="${n(d.y)}" width="${n(d.w)}" height="${n(d.h)}" rx="${n(d.r)}" ${col(o.fill)}/>`);
      continue;
    }
    const d = o.cmds.map((c) => (c[0] === "move_to" ? `M${n(c[1])} ${n(c[2])}` : c[0] === "line_to" ? `L${n(c[1])} ${n(c[2])}` : "Z")).join("");
    out.push(`<path d="${d}" ${col(o.fill)}/>`);
  }
  return out.join("") + "</svg>";
}

/** The file name of a floor's SVG: it follows the plan's key (crew.js floorKey) and the picture's size, so the same plan at the same size finds the same file. */
export function floorSvgName(key, scale) {
  let h = 0x811c9dc5;
  key = `svg2|${scale}|${key}`; // the format of the file: another format, another name
  for (let i = 0; i < key.length; i++) { h ^= key.charCodeAt(i); h = Math.imul(h, 0x01000193) >>> 0; }
  return `crew-office-floor-${h.toString(16).padStart(8, "0")}.svg`;
}

/**
 * The rooms, walls, furniture and floors: everything that does not move. Built once per plan: its
 * paths are percentages of its box, so a new scale (`at(k)`) only resizes the box.
 */
export function floorLayer(world, k, mod = () => "crew-office") {
  const { W, H, corr } = world;
  const g = new Layer(k, 0, 0, W, H, "", true).merged().rounded().svgs(mod);
  const R = (kind) => world.rooms.find((r) => r.kind === kind);
  const repos = world.rooms.filter((r) => r.kind === "repo");
  const leads = R("leads"), meet = R("meet"), matt = R("matt"), kitchen = R("kitchen"), lounge = R("lounge"), pong = R("pong"), rest = R("rest");
  const topH = corr.y, botY = corr.y + corr.h;
  // Furniture in a room is drawn in the prototype's coordinates and moved with the room: as a group
  // from the middle (`mid`), or, for a plant, shelf or counter, to the edge it stands against (`edge`).
  const mid = (r, fn) => { const s = shiftOf(r); g.shifted(s.dx, s.dy, fn); };
  const edge = (r, x, y, fn) => { const a = anchorOf(r, x, y); const s = shiftOf(r, a.ax, a.ay); g.shifted(s.dx, s.dy, fn); };
  const at = (r, ax, ay, fn) => { const s = shiftOf(r, ax, ay); g.shifted(s.dx, s.dy, fn); };
  g.rect(0, 0, W, H, PAL.wall);
  [...repos, leads].forEach((r) => planks(g, r, PAL.oak, PAL.oakLine, 6));
  planks(g, matt, PAL.oak, PAL.oakLine, 6);
  grid(g, meet, PAL.slate, PAL.slateLine, 10);
  g.rect(kitchen.x, kitchen.y, kitchen.w, kitchen.h, PAL.cream);
  for (let y = kitchen.y, j = 0; y < kitchen.y + kitchen.h; y += 8, j++) {
    for (let x = kitchen.x, i = 0; x < kitchen.x + kitchen.w; x += 8, i++) {
      if ((i + j) % 2 === 0) g.rect(x, y, Math.min(8, kitchen.x + kitchen.w - x), Math.min(8, kitchen.y + kitchen.h - y), PAL.cream2);
    }
  }
  grid(g, pong, PAL.green, PAL.greenLine, 12);
  planks(g, lounge, PAL.purple, PAL.purpleLine, 8);
  grid(g, rest, PAL.teal, PAL.tealLine, 12);
  // corridor with its runner
  planks(g, { x: 0, y: corr.y, w: W, h: corr.h }, PAL.corr, PAL.corrLine, 5);
  const runY = corr.y + (corr.h - 16) / 2;
  g.rr(6, runY, W - 12, 16, 3, PAL.runnerEdge);
  g.rr(7.5, runY + 1.5, W - 15, 13, 2, PAL.runner);
  // walls
  const T = 4, t = 2.4;
  g.rect(0, 0, W, T, PAL.wall); g.rect(0, H - T, W, T, PAL.wall); g.rect(W - T, 0, T, H, PAL.wall);
  g.rect(0, 0, T, world.entrance.gap.y0, PAL.wall); g.rect(0, world.entrance.gap.y1, T, H - world.entrance.gap.y1, PAL.wall);
  [[[...repos, leads, meet], topH - 1.2], [[matt, kitchen, lounge, pong, rest], botY - 2.2]].forEach(([row, wy]) => {
    row.forEach((r) => {
      g.rect(r.x, wy, r.door - 9 - r.x, t, PAL.wall);
      g.rect(r.door + 9, wy, r.x + r.w - r.door - 9, t, PAL.wall);
      if (r.x > 0) g.rect(r.x - t / 2, r.y, t, r.h, PAL.wall);
    });
  });
  // windows on the outer walls
  [...repos, leads, meet].forEach((r) => g.rect(r.x + 14, 1.2, r.w - 28, 1.6, PAL.window));
  [matt, kitchen, lounge, pong, rest].forEach((r) => g.rect(r.x + 14, H - 2.8, r.w - 28, 1.6, PAL.window));
  g.rect(W - 2.8, 14, 1.6, topH - 30, PAL.window); g.rect(W - 2.8, botY + 16, 1.6, H - botY - 32, PAL.window);
  g.rect(1.2, 14, 1.6, topH - 30, PAL.window); g.rect(1.2, botY + 16, 1.6, H - botY - 32, PAL.window);
  g.rr(0, world.entrance.y, 10, world.entrance.h, 2, PAL.runnerEdge); // entrance
  // repo rooms: a pod mat under four desks, plants and shelves
  repos.forEach((r, i) => {
    // A mat 76 wide, so it clears the walls of a room 90 wide.
    mid(r, () => g.rr(r.x0 + r.w0 / 2 - 38, 18, 76, 80, 10, PAL.mats[i % PAL.mats.length]));
    world.desks.filter((d) => d.room === r.key).forEach((d) => { chairDot(g, d.seat.x, d.seat.y); deskArt(g, d, true); });
    const left = r.x0 + 12, right = r.x0 + r.w0 - 12;
    edge(r, left, 108, () => plant(g, left, 108, 5)); edge(r, right, 12, () => plant(g, right, 12, 5));
    if (i % 2 === 0) edge(r, left, 6, () => shelf(g, left, 6, 22, 7)); else edge(r, right, 106, () => shelf(g, right - 22, 106, 26, 7));
  });
  // leads: the same pod as a repo room's, on a wider rug of its own
  mid(leads, () => g.rr(leads.x0 + leads.w0 / 2 - 44, 18, 88, 80, 10, PAL.matLeads));
  world.desks.filter((d) => d.room === "leads").forEach((d) => { chairDot(g, d.seat.x, d.seat.y); deskArt(g, d, true); });
  edge(leads, leads.x0 + 12, 6, () => shelf(g, leads.x0 + 12, 6, 30, 7));
  edge(leads, leads.x0 + 138, 108, () => plant(g, leads.x0 + 138, 108, 5)); edge(leads, leads.x0 + 12, 108, () => plant(g, leads.x0 + 12, 108, 4));
  // meeting room
  const ml = meetLeft(meet);
  mid(meet, () => {
    g.rr(ml + 12, 26, 66, 72, 6, PAL.rugRed); g.rr(ml + 15, 29, 60, 66, 4, PAL.rugIn);
    [[20, 50], [20, 66], [70, 50], [70, 66], [34, 32], [56, 32], [34, 84], [56, 84]].forEach(([x, y]) => chairDot(g, ml + x, y));
  });
  const mt = world.meetTable;
  g.rr(mt.x, mt.y, mt.w, mt.h, 6, PAL.woodDark);
  at(meet, 0.5, 0, () => g.rr(ml + WALL.dx, WALL.y, WALL.w, WALL.h, 2, PAL.screen));
  edge(meet, meet.x0 + meet.w0 - 8, 108, () => plant(g, meet.x0 + meet.w0 - 8, 108, 4.5));
  // Matt's desk near the entrance
  const md = world.mattDesk;
  // (the rug ends at 268, clear of the room's sign, which at the plan's own size reaches up to 273)
  mid(matt, () => { g.rr(8, 232, 50, 36, 6, PAL.sage); g.rr(13, 237, 40, 26, 4, PAL.cream); });
  chairDot(g, md.seat.x, md.seat.y);
  g.rr(md.x, md.y, md.w, md.h, 2, PAL.desk);
  g.rr(md.cx - 16, md.y + 2, 14, 3, 1, PAL.monitor); g.rr(md.cx + 2, md.y + 2, 14, 3, 1, PAL.monitor);
  g.rr(md.cx - 6, md.y + 10, 12, 2.4, 0.8, PAL.counterTop);
  g.circ(md.x + 4, md.y + 11, 1.7, PAL.books[1]);
  edge(matt, 88, 278, () => plant(g, 88, 278, 5)); edge(matt, 10, 170, () => plant(g, 10, 170, 4));
  // kitchen: counters along the top wall, the fridge in the bottom corner, the table in the middle
  // the left counter keeps to the left wall and the right counter to the right wall, so a wider kitchen opens up between them
  at(kitchen, 0, 0, () => {
    g.rr(99, 163, 39, 11, 1.5, PAL.counter); g.rr(100, 164, 37, 9, 1, PAL.counterTop);
    g.circ(108, 168.5, 3, PAL.counter); g.circ(108, 168.5, 2, PAL.fridge);
    g.rr(118, 165, 9, 7, 1.2, PAL.appliance); g.circ(122.5, 168.5, 1.2, PAL.accent);
  });
  at(kitchen, 1, 0, () => {
    g.rr(154, 163, 40, 11, 1.5, PAL.counter); g.rr(155, 164, 38, 9, 1, PAL.counterTop);
    g.circ(164, 168.5, 2.2, PAL.appliance); g.circ(172, 168.5, 2.2, PAL.appliance); g.rr(180, 165, 9, 7, 1.2, PAL.appliance);
  });
  at(kitchen, 1, 1, () => { g.rr(175, 262, 18, 22, 2, PAL.fridge); g.rect(176, 270, 16, 0.6, PAL.counter); g.rect(189, 264, 0.8, 4, PAL.counter); });
  mid(kitchen, () => { g.circ(146, 231, 24, PAL.sage); g.circ(146, 231, 11, PAL.table); g.circ(146, 231, 2, PAL.fridge); });
  edge(kitchen, 102, 280, () => plant(g, 102, 280, 4.5));
  // lounge
  // the sofa stands near the top wall and keeps to it as the room grows; its back is at y 174, the smallest gap that clears the LOUNGE label at every scale from 1 up (the label ends at y 173.5 at scale 1)
  at(lounge, 0.5, 0, () => { g.rr(202, 174, 62, 14, 4, PAL.sofaDark); g.rr(204, 180, 58, 10, 3, PAL.sofa); });
  mid(lounge, () => {
    g.ell(241, 228, 30, 19, PAL.orange); g.rr(228, 220, 26, 15, 4, PAL.table);
    g.circ(236, 226, 1.6, PAL.fridge); g.rr(242, 225, 7, 5, 0.8, PAL.books[2]);
    [[210, 228, PAL.pouf1], [272, 228, PAL.pouf2], [226, 258, PAL.pouf3], [254, 258, PAL.pouf1], [284, 200, PAL.pouf2]].forEach(([x, y, c]) => g.circ(x, y, 5.6, c));
  });
  g.ell(world.bed.x, world.bed.y, 11, 8, PAL.dogbed); g.ell(world.bed.x, world.bed.y, 8, 5.6, PAL.dogbedIn);
  edge(lounge, 205, 278, () => plant(g, 205, 278, 5)); edge(lounge, 270, 279, () => shelf(g, 270, 279, 28, 6));
  // ping pong
  mid(pong, () => {
    g.rr(327, 213, 42, 24, 2, PAL.pong);
    [[327, 213, 42, 0.7], [327, 236.3, 42, 0.7], [327, 213, 0.7, 24], [368.3, 213, 0.7, 24], [327, 224.7, 42, 0.5], [347.5, 210, 1.2, 30]].forEach(([x, y, w, h]) => g.rect(x, y, w, h, PAL.white));
  });
  // the shelves keep to the two corners, leaving the middle of the bottom wall to the room's sign
  edge(pong, 304, 276, () => shelf(g, 304, 276, 17, 7)); edge(pong, 375, 276, () => shelf(g, 375, 276, 17, 7));
  edge(pong, 388, 170, () => plant(g, 388, 170, 4.5));
  // rest room
  world.spots.rest.forEach((p) => { g.rr(p.x - 12, p.y - 9, 24, 15, 4, PAL.bean); g.rr(p.x - 11, p.y - 8, 7, 13, 3, PAL.fridge); });
  edge(rest, 470, 278, () => plant(g, 470, 278, 5));
  mid(rest, () => { g.circ(438, 226, 4, PAL.books[1]); g.circ(438, 226, 2.4, PAL.fridge); });
  return g;
}

// ---------- room labels and the wall screen (text, so plain elements) ----------

const pillW = (text, size) => text.length * size * 0.62 + 12;

// `max` (px) cuts a pill whose text needs more: it is then that wide, and its text ends in an ellipsis.
const pill = (text, x, y, k, bg, ink, size, center, max = Infinity) => {
  const full = pillW(text, size);
  const w = Math.min(full, max);
  return div().absolute().left(x * k - (center ? w / 2 : 0)).top(y * k).h(size + 5).px(6).rounded_full().bg(bg)
    .text_size(size).font_semibold().text_color(ink).whitespace_nowrap().when(w < full, (el) => el.w(w).truncate()).child(text);
};

/** The wall screen's line: "1 agent running", "0 agents running", "4 agents running". */
export function agentsRunning(n) {
  return `${n} ${n === 1 ? "agent" : "agents"} running`;
}

const labelSize = (k) => Math.max(8, Math.min(11, 5 * k));

// Every room has its name as a sign at the middle of its outer wall: the top row's at the top, the bottom row's at the bottom.
/** How far in from the floor's edge, in world units, a room's sign lies: in the outer wall's own band, over its window. */
export const SIGN_TOP = 3;

/** The text of a room's name as it is drawn: in capitals, whole. */
export const roomNameText = (r) => r.label.toUpperCase();

/**
 * A room's name: where its pill lies, in floor px. It is a sign centred on the room: in the top row (the repo rooms, the
 * leads room and the meeting room) at the top, SIGN_TOP units down; in the bottom row at the bottom, its lower edge SIGN_TOP
 * units above the floor's bottom. One wider than its room is cut to the room's width (`cut`), and is ended with an ellipsis there.
 */
export function roomNameBox(r, k) {
  const size = Math.max(7, labelSize(k) - 1);
  const full = pillW(roomNameText(r), size);
  const w = Math.min(full, Math.max(0, r.w * k - 4));
  const h = size + 5;
  // The bottom row's mirror of the top: the sign's lower edge is SIGN_TOP units above the floor's bottom, in the bottom wall's band.
  const y = r.row === "bottom" ? (r.y + r.h - SIGN_TOP) * k - h : SIGN_TOP * k;
  return { x: (r.x + r.w / 2) * k - w / 2, y, w, h, size, cut: w < full };
}

export function labels(world, k, crewCount) {
  const out = [];
  for (const r of world.rooms) {
    const box = roomNameBox(r, k);
    out.push(pill(roomNameText(r), box.x / k, box.y / k, k, PAL.label, PAL.labelInk, box.size, false, box.cut ? box.w : Infinity));
  }
  const p = wallScreen(world);
  // "4 agents running" is longer than the "4 on the crew" the screen was drawn for, so the text is sized to fit
  // the screen's 34 usable units (about 0.56 of the text size per character), never above the old 5.
  const said = agentsRunning(crewCount);
  const unit = Math.min(5, 33 / (said.length * 0.56));
  out.push(div().absolute().left((p.x + 4) * k).top((p.y + (p.h - unit) / 2 - 1) * k).text_size(Math.max(5, unit * k)).font_semibold().text_color(PAL.screenInk).whitespace_nowrap().child(said));
  return out;
}

// The meeting room's wall screen, in the room's own units: 26 in from the left of the room's plan, hung under the room's sign,
// clear of it from scale 1 up (the sign is 15 units down at its lowest there) and of the top chairs' tops (27.4).
const WALL = { dx: 26, y: 17, w: 38, h: 10 };

/** The meeting room's wall screen, where the floor draws it. */
export function wallScreen(world) {
  const meet = world.rooms.find((r) => r.kind === "meet");
  const s = shiftOf(meet, 0.5, 0);
  return { x: meetLeft(meet) + WALL.dx + s.dx, y: WALL.y + s.dy, w: WALL.w, h: WALL.h };
}

// ---------- the moving parts ----------

const blink = (el) => el.loop("opacity", { from: 0.35, to: 0.95, period: 1000 });
const blocked = (s) => s === "q" || s === "perm" || s === "esc";
// A screen strip's colour and its alpha, for a desk's monitor and a meeting-room laptop alike.
const screenColour = (s) => (s === "work" ? PAL.work : s === "dim" ? PAL.screen : PAL[s]);
const screenAlpha = (s) => (s === "dim" ? "e6" : "f2");
/** The lit strip on a desk's monitor. `s` is work, perm, q, esc, dim or off (nothing lit). */
export function glow(d, s, k) {
  if (s === "off") return [];
  const col = screenColour(s);
  const y = d.side === "n" ? d.y + d.h - 6.6 : d.y + 5;
  const g = new Layer(k, d.cx - 6.5, y, 13, 1.6, screenAlpha(s)).rr(d.cx - 6.5, y, 13, 1.6, 0.8, col);
  const out = [blocked(s) ? blink(g.el()) : g.el()];
  if (s === "work") {
    // The prototype's cursor is a 3 by 0.8 bar in the middle of the strip that steps two units every 240 ms
    // over four places. herdr's native motion has no steps, so it sweeps the same places back and forth
    // at the same speed (6 units in 720 ms). It sits in the strip's own box, so it cannot drift off it.
    const x0 = d.cx - 5;
    out.push(div().absolute().left(x0 * k).top((y + 0.4) * k).w(3 * k).h(0.8 * k).bg(PAL.screenInk + "e6")
      .loop("left", { from: x0 * k, to: (x0 + 6) * k, period: 1440, easing: "linear" }));
  }
  return out;
}

// Where a laptop's deck starts, from the centre of its owner: 8.6. The trackpad comes first on it and the key rows after,
// so the middle of the keys (LAP_KEYS_MID in from the deck's near edge) is 10.675 out, a little further than a desk's keyboard
// (10.2) and within a desk typist's arm length. The deck goes a little under the person's ring, which is drawn over it.
const LAP_NEAR = 8.6;
// The trackpad is nearest the person (0.15 in, 0.7 deep); the key rows come after it: three of them 0.8 apart from 1 in
// from the deck's near edge, 0.55 deep. Their middle.
const LAP_KEYS_AT = 1;
const LAP_KEYS_MID = LAP_KEYS_AT + (2 * 0.8 + 0.55) / 2;

/**
 * How far into the table, from the edge in front of them, the deck of someone at (x, y) facing `face` starts: LAP_NEAR
 * from their centre, and never less than 0.6 (so a chair further than that from the table has its deck at the edge).
 */
function laptopInset(t, at) {
  return Math.max(0.6, LAP_NEAR - tableGap(t, at));
}

// From someone at (x, y) facing `face` to the table edge in front of them.
function tableGap(t, { x, y, face }) {
  return face === "e" ? t.x - x : face === "w" ? x - t.x - t.w : face === "s" ? t.y - y : y - t.y - t.h;
}

/**
 * A meeting-room laptop's shapes, in world units and drawing order: open, on the table in front of the chair of a person
 * at (x, y) who faces `face`. From the person outwards: the deck (laptopInset from the edge), with three key rows on their
 * side: the trackpad nearest them, then the key rows, where their hands are; then the lid, its screen strip towards them as on a desk's monitor. The strip, the last
 * shape, shows `screen` (work, perm, q, esc or dim) in a desk screen's colour.
 */
export function laptopShapes(world, { x, y, face, screen, slide = 0 }) {
  const t = world.meetTable;
  const u0 = laptopInset(t, { x, y, face });
  // A box `du` deep, `u` into the table from the edge in front of the person, `dv` along the edge, `v` from their middle.
  const box = (u, du, v, dv, r, fill) => {
    if (face === "e" || face === "w") return { x: face === "e" ? t.x + u : t.x + t.w - u - du, y: y + slide + v, w: du, h: dv, r, fill };
    return { x: x + v, y: face === "s" ? t.y + u : t.y + t.h - u - du, w: dv, h: du, r, fill };
  };
  const keys = [0, 1, 2].map((i) => box(u0 + LAP_KEYS_AT + i * 0.8, 0.55, -3.5, 7, 0.2, PAL.laptopKey));
  return [
    box(u0, 4.6, -4.5, 9, 0.8, PAL.counterTop),
    box(u0 + 0.15, 0.7, -1.6, 3.2, 0.3, PAL.laptopKey),
    ...keys,
    box(u0 + 4.6, 2.2, -4.7, 9.4, 0.7, PAL.monitor),
    box(u0 + 4.85, 0.8, -3.8, 7.6, 0.4, screenColour(screen) + screenAlpha(screen)),
  ];
}

// The box round a set of shapes.
function boundsOf(shapes) {
  return {
    x0: Math.min(...shapes.map((s) => s.x)), y0: Math.min(...shapes.map((s) => s.y)),
    x1: Math.max(...shapes.map((s) => s.x + s.w)), y1: Math.max(...shapes.map((s) => s.y + s.h)),
  };
}

/**
 * The laptops as they lie together: one at a top or bottom chair never moves, and one at a side chair that would overlap it
 * slides along its edge, away from the corner they share and towards the middle of that edge, until they are 1 unit apart,
 * by 6 at most (`slide`, in world units along y). With only the advisor's and the teacher's, one slide is always enough.
 */
export function placeLaptops(world, laps) {
  const t = world.meetTable;
  const isSide = (l) => l.face === "e" || l.face === "w";
  const fixed = laps.filter((l) => !isSide(l)).map((l) => boundsOf(laptopShapes(world, l)));
  return laps.map((l) => {
    if (!isSide(l)) return l;
    const b = boundsOf(laptopShapes(world, l));
    const o = fixed.find((f) => f.x0 < b.x1 && b.x0 < f.x1 && f.y0 < b.y1 && b.y0 < f.y1);
    if (!o) return l;
    const down = l.y < t.y + t.h / 2;
    return { ...l, slide: (down ? 1 : -1) * Math.min(6, down ? o.y1 + 1 - b.y0 : b.y1 - (o.y0 - 1)) };
  });
}

/**
 * A laptop (laptopShapes) as an element, in a box of its own with the id `id`. Its screen moves as a desk screen does:
 * blinking while blocked, with a cursor sweeping along it at work.
 */
export function laptopEl(world, lap, k, id) {
  const shapes = laptopShapes(world, lap);
  const strip = shapes.at(-1);
  const { x0, y0, x1, y1 } = boundsOf(shapes);
  const layer = (list) => {
    const g = new Layer(k, x0, y0, x1 - x0, y1 - y0);
    for (const s of list) g.rr(s.x, s.y, s.w, s.h, s.r, s.fill);
    return g.el();
  };
  const screen = layer([strip]);
  const out = [layer(shapes.slice(0, -1)), blocked(lap.screen) ? blink(screen) : screen];
  if (lap.screen === "work") {
    // The desk screen's cursor (see glow), in the same proportions along this shorter strip, which runs down the table
    // at a side chair.
    const down = strip.h > strip.w;
    const long = down ? strip.h : strip.w, short = down ? strip.w : strip.h;
    const axis = down ? "top" : "left";
    const from = (down ? strip.y : strip.x) + (long * 1.5) / 13;
    const size = { w: down ? short / 2 : (long * 3) / 13, h: down ? (long * 3) / 13 : short / 2 };
    out.push(div().absolute().left((down ? strip.x + short / 4 : from) * k).top((down ? from : strip.y + short / 4) * k)
      .w(size.w * k).h(size.h * k).bg(PAL.screenInk + "e6")
      .loop(axis, { from: from * k, to: (from + (long * 6) / 13) * k, period: 1440, easing: "linear" }));
  }
  return div().id(id).absolute().left(0).top(0).w(0).h(0).children(out);
}

/** The ping-pong ball: a rally across the table while two people play, else resting in the middle. */
export function ball(world, k, rally) {
  const { dx, dy } = shiftOf(world.rooms.find((r) => r.kind === "pong"));
  if (!rally) return [new Layer(k, 346.7 + dx, 228.7 + dy, 2.6, 2.6).circ(348 + dx, 230 + dy, 1.3, PAL.ball).el()];
  const b = new Layer(k, 0, 0, 2.6, 2.6).circ(1.3, 1.3, 1.3, PAL.ball);
  return [b.el().left((325 + dx) * k).top((222.7 + dy) * k)
    .loop("left", { from: (325 + dx) * k, to: (369 + dx) * k, period: 1300, easing: "linear" })
    .loop("top", { from: (223.7 + dy) * k, to: (219.7 + dy) * k, period: 650 })];
}

function bubble(g, x, y, label, fill, ink, k) {
  const w = Math.max(9, label.length * 3 + 6);
  g.rr(x - w / 2, y - 5, w, 9, 4.5, fill);
  g.poly([[x - 2, y + 3.5], [x + 2, y + 3.5], [x, y + 6.5]], fill);
  return div().absolute().left((x - w / 2 - g.x) * k).top((y - 5 - g.y) * k).w(w * k).h(9 * k).flex().items_center().justify_center()
    .text_size(Math.max(5, 5 * k)).font_semibold().text_color(ink).child(label);
}

// A person whose name tag is above them (the top row of a pod or of the meeting table) gets their bubble or flag higher,
// clear of it.
const liftOf = (p) => (p.tag?.up ? 11 : 0);

const MARK_BACKS = new Map();

// The shape behind a voice mark, as an element: a layer over someone's box that `draw` fills at (x, y). Its paths are
// built once for a shape, scale and place and reused, as a render with a mark up comes with every ping, often while
// transcribing keeps the processor busy.
function markBack(shape, k, x, y, draw) {
  const key = `${shape}|${k}|${x}|${y}`;
  let g = MARK_BACKS.get(key);
  if (!g) {
    // A window being resized asks for scale after scale.
    if (MARK_BACKS.size >= 32) MARK_BACKS.clear();
    g = new Layer(k, 0, 0, 2 * BOX, 2 * BOX);
    draw(g, x, y);
    MARK_BACKS.set(key, g);
  }
  return g.el();
}

const speechBubble = (k) => (g, x, y) => bubble(g, x, y, "", PAL.chip, PAL.chip, k);

/**
 * The mark over someone whose reply is being read aloud: the question bubble's shape in its place, in `chip`, with
 * three sound bars that pulse. Null while they have a question or a permission bubble, which wins. The office draws it
 * above the night layers, so it stays bright with the lights off.
 */
export function speakingEl(p, k, world) {
  if (p.state === "blocked" && (p.kind || "other") !== "other") return null;
  const B = BOX, x = B + 7, y = B - 15 - liftOf(p, world);
  const back = markBack("bubble", k, x, y, speechBubble(k));
  const bars = [2.2, 3.8, 2.6].map((h, i) => div().id(`speak-${p.id}-bar${i}`).absolute().left((x - 2.55 + i * 2) * k).top((y - 0.5 - h / 2) * k)
    .w(1.1 * k).h(h * k).rounded(0.55 * k).bg(PAL.screenInk).loop("opacity", { from: 0.45, to: 1, period: 600 + i * 150 }));
  return div().id(`speak-${p.id}`).absolute().left(-B * k).top(-B * k).w(2 * B * k).h(2 * B * k).child(back).children(bars);
}

// Hands on the keys: the layout says the person is typing (`typing`, where they are going), and they are at rest on their seat.
const TYPING = (p, rest) => !!p.typing && !!rest;
const swing = (k, skin, a, id, cx, cy, ax, ay, rev) => {
  const hand = new Layer(k, 0, 0, 3.2, 3.2, a).circ(1.6, 1.6, 1.4, skin);
  const [fx, tx] = rev ? [cx + ax, cx - ax] : [cx - ax, cx + ax];
  const [fy, ty] = rev ? [cy + ay, cy - ay] : [cy - ay, cy + ay];
  // Both axes always loop (one of them between equal values), and the hand has an id of its own, so a turn at a corner
  // changes the loops' values and leaves the elements and their phase in place.
  return hand.el().id(id).left((fx - 1.6) * k).top((fy - 1.6) * k)
    .loop("left", { from: (fx - 1.6) * k, to: (tx - 1.6) * k, period: 534 })
    .loop("top", { from: (fy - 1.6) * k, to: (ty - 1.6) * k, period: 534 });
};

// The marks of a spoken message (`loh wake-word`) stand where the speaking mark does, as it does: the listening mark
// while the message is heard, a thinking bubble until the reply is read, then speakingEl.
function wakeMark(p, k, world, id, shape, tail, parts) {
  if (p.state === "blocked" && (p.kind || "other") !== "other") return null;
  const B = BOX, x = B + 7, y = B - 15 - liftOf(p, world);
  const back = markBack(shape, k, x, y, tail);
  const box = (px, py, w, h) => div().absolute().left((x + px) * k).top((y + py) * k).w(w * k).h(h * k);
  return div().id(`${id}-${p.id}`).absolute().left(-B * k).top(-B * k).w(2 * B * k).h(2 * B * k).child(back).children(parts(box));
}

/**
 * The listening mark: the speech bubble's shape with a line ear that pulses. The ear is Maya's: the outline of an ear
 * (rim, lobe and one inner fold) in the speaking bars' stroke (1.1 units, round ends), in the ink. Curves cannot be made
 * from rounded boxes, so it is icons/ear.svg, which fills the bubble's box and is tinted through svg() as the
 * panel's icons are. `mod` (a function) gives the mod's folder name under herdr's mods/.
 */
export function listeningEl(p, k, world, mod = () => "crew-office", tint = "") {
  return wakeMark(p, k, world, "listen", "bubble", speechBubble(k), (box) => {
    const ear = box(-4.5, -5, 9, 9).id(`listen-${p.id}-ear`).child(svg(`mods/${mod()}/icons/ear.svg`).size_full().text_color(tint || PAL.screenInk));
    // A tinted ear is the message's result: it holds still.
    return [tint ? ear : ear.loop("opacity", { from: 0.45, to: 1, period: 700 })];
  });
}

/** The ear after a message: green when it was sent, red when it was not (the failure is also spoken). */
export const sentEl = (p, k, world, mod) => listeningEl(p, k, world, mod, PAL.work);
export const failedEl = (p, k, world, mod) => listeningEl(p, k, world, mod, PAL.red);

/** The thinking bubble: a cloud with two small puffs under it in place of a pointer, and three dots that come and go. */
export function thinkingEl(p, k, world) {
  return wakeMark(p, k, world, "think", "cloud", (g, x, y) => {
    g.rr(x - 5.5, y - 5, 11, 8.4, 4.2, PAL.chip);
    g.circ(x - 2.6, y + 4.8, 1.3, PAL.chip);
    g.circ(x - 4.2, y + 7, 0.8, PAL.chip);
  }, (box) => [0, 1, 2].map((i) => box(-3.4 + i * 2.7, -1.5, 1.4, 1.4).id(`think-${p.id}-dot${i}`).rounded(0.7 * k).bg(PAL.screenInk)
    .loop("opacity", { from: 0.25, to: 1, period: 600 + i * 180 })));
}

/** The status ring round a person: a rounded_full div with a border, which herdr draws smoothly (a stroked arc is not anti-aliased). Its line is 1.5 units wide, centred 8.4 from the person. */
export function statusRing(x, y, k, colour) {
  const R = 8.4 + 0.75;
  return div().absolute().left((x - R) * k).top((y - R) * k).w(2 * R * k).h(2 * R * k).rounded_full().border(1.5 * k).border_color(colour);
}

/**
 * One person, seen from above: the prototype's person(). `face` is where they look (n, s, e, w) and
 * `walking` swings their arms and bobs them; `rest` is that they are standing on their goal, which typing needs. Returns the elements to put in the person's wrapper.
 * Draw order is the prototype's: shadow, ring, hands, then the body over them, so a hand shows only
 * where it sticks out; the hands bob with the body.
 */
export function personEls(p, k, face, walking, world, rest = false) {
  const [hair, skin, shirt] = look(p.role === "owner" ? "owner" : p.key || p.name);
  const B = BOX;
  const x = B, y = B;
  const a = p.dim ? "b3" : "";
  const box = () => new Layer(k, 0, 0, 2 * B, 2 * B, a);
  const out = [new Layer(k, 0, 0, 2 * B, 2 * B).ell(x, y + 4.4, 6.4, 2.4, PAL.shade).el()];
  const kind = p.kind || "other";
  const ringCol = p.state === "blocked" ? BLOCKED[kind][0] : STATE_RING[p.state];
  const under = box();
  const fy = face === "n" ? -1 : 1;
  const side = face === "e" ? 1 : face === "w" ? -1 : 0;
  const hands = [];
  if (TYPING(p, rest) && !walking) {
    // Both hands on the keyboard in front of this person (their own desk's, or their laptop's at the meeting table),
    // tapping in turn. The table's side chairs face east or west, so "ahead" runs along x there.
    const across = side !== 0;
    const ahead = face === "n" || face === "w" ? -1 : 1;
    // A point `f` ahead of the person and `l` to the side of their middle.
    const at = (f, l) => (across ? [x + ahead * f, y + l] : [x + l, y + ahead * f]);
    let reach = 4.6, slide = 0;
    if (p.laptop) {
      // The middle of the laptop's key rows, wherever it has slid to: as far out as a desk's keyboard.
      reach = tableGap(world.meetTable, p) + laptopInset(world.meetTable, p) + LAP_KEYS_MID;
      slide = p.lapSlide || 0;
    } else {
      const d = p.id === "matt" ? world.mattDesk : world.desks.find((q) => q.key === p.desk);
      if (d) reach = Math.abs((p.id === "matt" ? d.y + 11.2 : d.side === "n" ? d.y + 4.2 : d.y + d.h - 3.8) - p.y);
    }
    // Each sleeve runs to the hand's nearest place in its tap, so the hand covers its end at every moment of the tap.
    const near = reach - 0.7;
    for (const l of [-1, 1]) under.line(...at(1.5, l * 4.2), ...at(near, l * 2.6 + slide), shirt, 1.8);
    for (const [from, to, l] of [[reach, near, -2.6], [near, reach, 2.6]]) {
      const [hx, hy] = at(from, l + slide);
      const [tx, ty] = at(to, l + slide);
      const hand = new Layer(k, 0, 0, 3.2, 3.2, a).circ(1.6, 1.6, 1.4, skin);
      const [axis, a0, a1] = across ? ["left", hx, tx] : ["top", hy, ty];
      hands.push(hand.el().left((hx - 1.6) * k).top((hy - 1.6) * k)
        .loop(axis, { from: (a0 - 1.6) * k, to: (a1 - 1.6) * k, period: 260, easing: "linear" }));
    }
  }
  if (walking) {
    if (side) hands.push(swing(k, skin, a, `${p.id}-arm0`, x, y - 5.4, 1.28, 0, false), swing(k, skin, a, `${p.id}-arm1`, x, y + 5.4, 1.28, 0, true));
    else hands.push(swing(k, skin, a, `${p.id}-arm0`, x - 5.4, y, 0, 0.96, false), swing(k, skin, a, `${p.id}-arm1`, x + 5.4, y, 0, 0.96, true));
  }
  // body, long hair behind the head, head, hair on top
  const body = box();
  if (side) body.ell(x, y, 4.8, 6.2, shirt); else body.ell(x, y, 6.2, 4.8, shirt);
  if (p.long) { if (side) body.circ(x - side * 1.2, y, 4.3, hair); else body.circ(x, y - fy * 0.8, 4.3, hair); }
  body.circ(x, y, 3.7, skin);
  if (side) {
    const back = side > 0 ? Math.PI : 0;
    body.fan(x, y, 3.8, back - Math.PI * 0.62, back + Math.PI * 0.62, hair, [x + side * 1.2, y]);
  } else if (face === "n") {
    body.circ(x, y, 3.8, hair);
  } else {
    body.fan(x, y - 0.4, 3.8, Math.PI * 0.95, Math.PI * 2.05, hair);
    body.poly([[x + 3.6, y - 1], [x - 3.6, y - 1], [x - 3.5, y - 0.4], [x + 3.5, y - 0.4]], hair);
  }
  if (face === "n") body.circ(x, y - 2.4, 1.6, skin);
  if (p.headset) body.ring(x, y, 4.1, PAL.monitor, 0.8);
  if (p.mug) { body.circ(x + 6.6, y + 1, 1.9, PAL.fridge); body.circ(x + 6.6, y + 1, 1.1, PAL.shelf); }
  if (p.paddle) body.circ(x + p.paddle * 6, y - 1.5, 2.4, PAL.paddle);
  // A raised hand for a question or a permission prompt only.
  if (p.state === "blocked" && kind !== "other") { body.circ(x + 6, y - 7.5, 1.7, skin); body.line(x + 4, y - 2, x + 5.6, y - 6.4, shirt, 1.6); }
  const figure = div().absolute().left(0).top(0).w(2 * B * k).h(2 * B * k).children(ringCol ? [statusRing(x, y, k, ringCol + a)] : []).child(under.el()).children(hands).child(body.el());
  out.push(walking ? figure.id(`${p.id}-bob`).loop("top", { from: -0.5 * k, to: 0.5 * k, period: 534 }) : figure);
  // The bubble over a question or a permission prompt; a flag over anything else that blocks.
  const up = liftOf(p, world);
  if (p.state === "blocked" && kind !== "other") {
    const bl = new Layer(k, 0, 0, 2 * B, 2 * B);
    const text = bubble(bl, x + 7, y - 15 - up, BLOCKED[kind][1], BLOCKED[kind][0], kind === "permission" ? PAL.eye : PAL.white, k);
    out.push(bl.el(), text);
  }
  if (p.state === "blocked" && kind === "other") {
    out.push(new Layer(k, 0, 0, 2 * B, 2 * B).line(x - 7, y + 2, x - 7, y - 15 - up, PAL.wall, 0.8).el());
    const pennant = new Layer(k, 0, 0, 2 * B, 2 * B).poly([[x - 7, y - 15 - up], [x + 1, y - 12.5 - up], [x - 7, y - 10 - up]], PAL.esc);
    out.push(pennant.el().loop("opacity", { from: 0.6, to: 1, period: 900 }));
  }
  // zz over someone resting in the rest room, drifting up
  if (p.place === "rest") {
    out.push(div().absolute().left((x + 7) * k).top((y - 12) * k).text_size(Math.max(6, 5.5 * k)).font_semibold().text_color(PAL.white).child("zz")
      .loop("top", { from: (y - 9) * k, to: (y - 15) * k, period: 1800, easing: "linear" }));
  }
  return out;
}

/**
 * Waffles: curled asleep with a slow "zz" only once she has settled on
 * her bed; on her feet, facing the way she walks, with her legs stepping while she moves. Only the tail's tip wags.  On her feet she is drawn from above, like the rest of the office.
 */
export function dogEls(p, k, walking, face) {
  const B = BOX, x = B, y = B;
  const out = [new Layer(k, 0, 0, 2 * B, 2 * B).ell(x, y + 3, 7, 2.4, PAL.shade).el()];
  if (p.state === "sleep" && !walking) {
    const g = new Layer(k, 0, 0, 2 * B, 2 * B);
    g.ell(x, y, 6.5, 4.6, PAL.dog); g.circ(x - 4, y + 1, 2.8, PAL.dog); g.ell(x - 5.4, y - 0.6, 1.4, 2, PAL.dogDark);
    const R = 6 * k;
    g.add([["move_to", ...arcPt(g, x, y, 6, 0.2)], ["arc_to", R, R, 0, false, true, ...arcPt(g, x, y, 6, 1.4)]], PAL.dogDark, 1.2 * k);
    out.push(g.el());
    out.push(div().absolute().left((x + 6) * k).top((y - 10) * k).text_size(Math.max(7, 5.5 * k)).font_semibold().text_color(PAL.white).child("zz")
      .loop("top", { from: (y - 7) * k, to: (y - 13) * k, period: 2100, easing: "linear" }));
    return out;
  }
  // Walking, she faces the way the leg goes. Standing, she faces the way she last walked, which the layout gives as `dir`:
  // `face` is always "s" at rest, so it says nothing about her.
  const dir = walking ? face : p.dir < 0 ? "w" : "e";
  return out.concat(dogTop(k, walking, dir));
}
/**
 * Waffles on her feet, seen from above like everyone else in the office: long along the way she faces (n, s, e or w),
 * head first, her legs stepping along the walk and only the tail's tip wagging.
 */
function dogTop(k, walking, dir) {
  const B = BOX, x = B, y = B;
  const vert = dir === "n" || dir === "s";
  const g = dir === "n" || dir === "w" ? -1 : 1;
  // a point `a` along her length (signed, world) and `c` across it, as an offset from her centre
  const at = (a, c) => (vert ? [x + c, y + a] : [x + a, y + c]);
  const legs = [[-2.6, -3], [2.6, -3], [-2.6, 3], [2.6, 3]].map(([c, a], i) => {
    const [lx, ly] = at(a, c);
    const el = new Layer(k, 0, 0, 2.4, 2.4).circ(1.2, 1.2, 1.1, PAL.dogDark).el().left((lx - 1.2) * k).top((ly - 1.2) * k);
    const step = (i % 2 ? -1 : 1);
    return walking ? (vert ? el.loop("top", { from: (ly - 1.2 + step) * k, to: (ly - 1.2 - step) * k, period: 377 })
      : el.loop("left", { from: (lx - 1.2 + step) * k, to: (lx - 1.2 - step) * k, period: 377 })) : el;
  });
  const ell = (a, c, ra, rc, fill, b) => b.ell(...at(a, c), vert ? rc : ra, vert ? ra : rc, fill);
  const b = new Layer(k, 0, 0, 2 * B, 2 * B);
  ell(0, 0, 6, 3.6, PAL.dog, b);
  b.circ(...at(g * 6, 0), 3, PAL.dog);
  ell(g * 5.6, -2.6, 1.6, 1.2, PAL.dogDark, b); ell(g * 5.6, 2.6, 1.6, 1.2, PAL.dogDark, b);
  b.circ(...at(g * 7.6, -1.1), 0.6, PAL.eye); b.circ(...at(g * 7.6, 1.1), 0.6, PAL.eye);
  b.line(...at(-g * 5.6, 0), ...at(-g * 7.1, 0), PAL.dog, 1.4);
  const tip = new Layer(k, 0, 0, 2 * B, 2 * B).line(...at(-g * 7.1, 0), ...at(-g * 8.6, 0), PAL.dog, 1.4).el()
    .loop(vert ? "left" : "top", { from: -1.5 * k, to: 1.5 * k, period: 440 });
  return [...legs, b.el(), tip];
}
const arcPt = (g, cx, cy, r, a) => [g.X(cx + Math.cos(a) * r), g.Y(cy + Math.sin(a) * r)];

/** How many legs a walk can have in one go; a walk has at most nine (the pod aisle out, door, lane, lane, door, the pod aisle in, spot). */
export const SLOTS = 9;

/**
 * Where something stands on the floor, as nested movers: the first sits at `at` (world units), and
 * each one inside it is shifted by one link of the chain from crew.js's walkChain. When someone
 * walks, every link carries its own native `left`/`top` transition with its own start delay, so the
 * renderer's clock takes the person around every corner and no JavaScript timer has to arrive in
 * time. Every mover always carries transitions, because herdr animates a change only for an element
 * that already had one: at rest they last 1 ms, so a change is a jump, and a walk gives them their
 * real times. `leaf` is what moves with them. The same chain drawn twice (the figure, then its name
 * tag) moves in step, because both are told the same times.
 */
export function mover(prefix, at, chain, k, walking, leaf) {
  const instant = { duration: 1 };
  const slide = (el, policy) => el.transition("left", policy).transition("top", policy);
  // Each walk has links of its own (chain.gen counts the walks), so no element carries what an earlier walk left on it.
  const gen = chain.gen === undefined ? "" : `g${chain.gen}-`;
  let inner = leaf;
  for (let i = chain.links.length - 1; i >= 0; i--) {
    const l = chain.links[i];
    const el = div().id(`${prefix}-${gen}${i}`).absolute().left(l.dx * k).top(l.dy * k).w(0).h(0).child(inner);
    inner = slide(el, walking ? { duration: l.ms, delay: l.delay, easing: "linear" } : instant);
  }
  return slide(div().id(prefix).absolute().left(at.x * k).top(at.y * k).w(0).h(0).child(inner), instant);
}

/**
 * One burst of confetti (ticket #70), as the prototype draws it: pieces 2 by 1.2 units in the five state colours, thrown from
 * `b` ({ id, x, y, pieces }) and pulled down by gravity (50 units/s^2). Motion is native, as everywhere here: a piece is three
 * nested boxes whose loops add up to x + vx t, y + vy t + 25 t^2 for t up to its life (the office stops drawing it then, so no
 * loop is seen turning back). The colours are the floor's, the same in both themes. `pieces` are those still alive.
 */
export function confettiEls(b, pieces, k) {
  const cols = [PAL.work, PAL.q, PAL.esc, PAL.perm, PAL.accent];
  const box = () => div().absolute().left(0).top(0).w(0).h(0);
  return pieces.map((p, i) => {
    const t = p.life / 1000, period = Math.max(100, 2 * p.life);
    const leaf = div().absolute().left(-1 * k).top(-0.6 * k).w(2 * k).h(1.2 * k).rounded(0.4 * k).bg(cols[p.c]);
    const fall = box().id(`${b.id}-f${i}`).child(leaf).loop("top", { from: 0, to: 25 * t * t * k, period, easing: "ease-in" });
    const rise = box().id(`${b.id}-r${i}`).child(fall).loop("top", { from: 0, to: p.vy * t * k, period, easing: "linear" });
    return box().id(`${b.id}-x${i}`).left(b.x * k).top(b.y * k).child(rise)
      .loop("left", { from: b.x * k, to: (b.x + p.vx * t) * k, period, easing: "linear" });
  });
}

/** A person's drawing box, centred on the mover that carries it. */
export function figureBox(id, k, kids) {
  return div().id("person-" + id).absolute().left(-BOX * k).top(-BOX * k).w(2 * BOX * k).h(2 * BOX * k).children(kids);
}

/** The click target over a person's body, centred on the mover that carries it; drawn above the night layers. */
export function hitBox(id, k, onClick) {
  return div().id("hit-" + id).absolute().left(-7 * k).top(-8 * k).w(14 * k).h(16 * k).cursor_pointer().on_click(onClick);
}

/**
 * The dark of lights-off: the floor dimmed, each lit screen pooling light on its desk (a lit meeting-room
 * laptop a smaller pool on the table), the wall screen kept on. Three layers in the floor's own percentage
 * form, built once for a set of lit screens and laptops.
 */
export function nightLayers(world, lit, laptops = []) {
  const box = () => new Layer(1, 0, 0, world.W, world.H, "", true);
  const dim = box().rect(0, 0, world.W, world.H, "#060a24a8");
  const pools = box();
  for (const [d, s] of lit) {
    const col = s === "work" ? PAL.work : PAL[s];
    const y = d.side === "n" ? d.y + d.h - 6 : d.y + 6;
    [[22, "10"], [16, "18"], [11, "24"], [6, "34"]].forEach(([r, al]) => pools.circ(d.cx, y, r, col + al));
  }
  for (const lap of laptops.filter((l) => l.screen !== "dim")) {
    // Centred on the key rows, LAP_KEYS_MID past the near edge of the deck.
    const t = world.meetTable;
    const u = laptopInset(t, lap) + LAP_KEYS_MID;
    const cx = lap.face === "e" ? t.x + u : lap.face === "w" ? t.x + t.w - u : lap.x;
    const cy = lap.face === "s" ? t.y + u : lap.face === "n" ? t.y + t.h - u : lap.y + (lap.slide || 0);
    [[12, "0f"], [8, "1a"], [5, "29"]].forEach(([r, al]) => pools.circ(cx, cy, r, screenColour(lap.screen) + al));
  }
  const ws = wallScreen(world);
  [[18, "0c"], [12, "18"], [7, "28"]].forEach(([r, al]) => pools.circ(ws.x + 19, ws.y + 5, r, PAL.screenInk + al));
  const keep = box().rr(ws.x, ws.y, ws.w, ws.h, 2, PAL.screen).rr(1, world.entrance.light.y, 7, world.entrance.light.h, 1, PAL.work);
  return [dim, pools, keep];
}

export { BOX };
