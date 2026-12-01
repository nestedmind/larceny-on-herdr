#!/usr/bin/env node
// The office's three speech marks (listening, thinking, speaking) from draw.js, drawn through a gpui-kit that writes HTML
// and shot with the parity Chrome, at a small and a large scale, on the lit floor and on the night one.
//
//   node test/office-parity/marks.mjs --out FILE.png [--small 1] [--large 10]
//
// The pulse is held at full brightness, so the shot shows the marks at their clearest.

import { mkdirSync, mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { Chrome } from "./chrome.mjs";

const here = dirname(fileURLToPath(import.meta.url));
const mod = join(here, "..", "..", "office", "crew-office");
const args = process.argv.slice(2);
const opt = (name, fallback) => { const i = args.indexOf("--" + name); return i >= 0 ? args[i + 1] : fallback; };
const [small, large] = [parseFloat(opt("small", "1")), parseFloat(opt("large", "10"))];

const d = mkdtempSync(join(tmpdir(), "marks-"));
mkdirSync(join(d, "node_modules/gpui-kit"), { recursive: true });
writeFileSync(join(d, "package.json"), '{"type":"module"}');
writeFileSync(join(d, "node_modules/gpui-kit/index.js"), `
import { readFileSync } from "node:fs";
import { join } from "node:path";
const MOD = ${JSON.stringify(mod)};
const css = { absolute: () => "position:absolute", flex: () => "display:flex", items_center: () => "align-items:center", justify_center: () => "justify-content:center",
  left: (v) => "left:" + v + "px", top: (v) => "top:" + v + "px", w: (v) => "width:" + v + "px", h: (v) => "height:" + v + "px",
  rounded: (v) => "border-radius:" + v + "px", rounded_full: () => "border-radius:50%", border: (v) => "border:" + v + "px solid", border_color: (v) => "border-color:" + v,
  bg: (v) => "background:" + v, size_full: () => "width:100%;height:100%", text_color: (v) => "color:" + v, text_size: (v) => "font-size:" + v + "px", font_semibold: () => "font-weight:600" };
function el() {
  const n = { style: [], kids: [], pid: "" };
  const p = new Proxy(n, { get(t, k) {
    if (k === "node") return t;
    return (...a) => {
      if (k === "id") t.pid = a[0]; else if (k === "child") t.kids.push(a[0]); else if (k === "children") t.kids.push(...a[0]);
      else if (css[k]) t.style.push(css[k](...a));
      return p;
    };
  } });
  return p;
}
export const div = el;
export const svg = (path) => { const e = el(); e.node.icon = path; return e; };
globalThis.window = { paint_path: (path, fill) => { const e = el(); e.node.path = path; e.node.fill = fill; return e; } };
const mk = () => { const cmds = []; const b = new Proxy({}, { get: (t, k) => k === "build" ? () => ({ cmds }) : (...a) => { cmds.push([k, ...a]); return b; } }); return b; };
export const PathBuilder = { fill: mk, stroke: mk };
export function html(e) {
  const n = e.node || e;
  if (typeof n === "string") return n;
  if (n.icon) {
    // An icon of the mod (mods/<mod>/icons/NAME.svg), tinted by the colour it is given, as herdr tints it: its black becomes that colour.
    const file = readFileSync(join(MOD, "icons", n.icon.split("/").pop()), "utf8").replace(/#000/g, n.style.find((s) => s.startsWith("color:")).slice(6));
    return '<div style="position:absolute;left:0;top:0;width:100%;height:100%">' + file.replace("<svg ", '<svg style="width:100%;height:100%" ') + "</div>";
  }
  if (n.path) {
    const dd = n.path.cmds.map((c) => c[0] === "close" ? "Z" : c[0] === "move_to" ? "M" + c[1] + " " + c[2] : c[0] === "line_to" ? "L" + c[1] + " " + c[2] : c[0] === "arc_to" ? "A" + c[1] + " " + c[2] + " 0 0 1 " + c[6] + " " + c[7] : "").join("");
    return '<svg style="position:absolute;left:0;top:0;width:100%;height:100%;overflow:visible"><path d="' + dd + '" fill="' + n.fill + '"/></svg>';
  }
  return '<div style="box-sizing:border-box;' + n.style.join(";") + '">' + n.kids.map((k) => (typeof k === "string" ? k : html(k))).join("") + "</div>";
}
`);
for (const f of ["crew", "draw"]) writeFileSync(join(d, f + ".mjs"), readFileSync(join(mod, f + ".js"), "utf8").replace(/from "\.\/crew\.js"/g, 'from "./crew.mjs"'));
const draw = await import("file://" + join(d, "draw.mjs"));
const crew = await import("file://" + join(d, "crew.mjs"));
const { html } = await import("file://" + join(d, "node_modules/gpui-kit/index.js"));
const world = crew.worldFor(["api"]);
const p = { id: "sheba", state: "idle" };

// One mark on a floor colour, cropped to its bubble: the mark's box starts at (-30, -30) from the person, and the bubble stands 7 right and 15 above.
const cell = (fn, k, floor) => `<div style="position:relative;overflow:hidden;width:${24 * k}px;height:${26 * k}px;background:${floor};margin:6px"><div style="position:absolute;left:${(4) * k}px;top:${(22) * k}px">${html(fn(p, k, world))}</div></div>`;
const row = (k, floor) => `<div style="display:flex">${[draw.listeningEl, draw.thinkingEl, draw.speakingEl].map((fn) => cell(fn, k, floor)).join("")}</div>`;
const label = (t) => `<div style="padding:4px 6px">${t}</div>`;
const page = `<!doctype html><meta charset="utf-8"><body style="margin:0;background:#d5dae3;font:12px sans-serif;width:max-content">
${label(`${small} px a unit: listening, thinking, speaking; lights on, then off`)}<div style="display:flex">${row(small, "#e9e2cf")}${row(small, "#1a1d2b")}</div>
${label(`${large} px a unit: lights on`)}${row(large, "#e9e2cf")}${label("lights off")}${row(large, "#1a1d2b")}`;
const file = join(d, "marks.html");
writeFileSync(file, page);
const W = Math.ceil(3 * (24 * large + 12)) + 20, H = Math.ceil(2 * (26 * large + 12) + 150);
const chrome = await Chrome.launch({ width: W, height: H });
try { await chrome.open("file://" + file); await chrome.shot(resolve(opt("out")), W, H); } finally { chrome.close(); }
