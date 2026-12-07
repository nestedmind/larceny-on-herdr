#!/usr/bin/env bats
# panel.js under node, with gpui-kit, gpui-base and herdr replaced by stubs. The cx stub is stricter
# than herdr: a cx from an event handler is dead once the handler returns (as in herdr), and a cx from
# cx.spawn is also dead once its task ends (herdr hands the task an AsyncContext that may be held). Using
# a dead cx throws, so a panel that keeps a handler's cx and uses it after an await fails here.

bats_require_minimum_version 1.5.0
load test_helper

mod_dir() { printf '%s\n' "$REPO_ROOT/office/crew-office"; }

# Runs $1 as module code with `panel`, `agent`, `input`, `calls`, `click`, `settle` and `taskErrors` in scope.
panel_js() {
  command -v node >/dev/null || skip "node not installed"
  local d="$BATS_TEST_TMPDIR/panel"
  mkdir -p "$d/node_modules/gpui-kit" "$d/node_modules/gpui-base" "$d/node_modules/herdr"
  cat > "$d/node_modules/gpui-kit/index.js" <<'JS'
// An element keeps its id, and its handlers are filed in ON under "<id>:<method>". `when` runs its callback, as in
// herdr. With OLD_HERDR set there is no on_selection_change, as in a herdr-app before 0.1.18. It also keeps its
// children and its press and click handlers (`node`), so a test can press an element and have its parents hear it.
const el = () => {
  let id = "";
  const node = { id: "", kids: [], down: {}, click: null };
  const self = new Proxy({}, { get: (_, k) => {
    if (k === "on_selection_change" && globalThis.OLD_HERDR) return undefined;
    if (k === "node") return node;
    return (...a) => {
      if (k === "id") id = node.id = a[0];
      // A retained view put in the tree shows what it holds (see `initcx` in run.mjs).
      if (k === "child" || k === "children") node.kids.push(...[a[0]].flat().map((x) => (x && x.paint ? x.paint() : x)));
      if (k === "on_mouse_down") node.down[a[0]] = a[1];
      if (k === "on_click") node.click = a[0];
      if (k === "tooltip") node.tip = a[0];
      if (k === "when" && a[0]) a[1](self);
      if (k === "on_mouse_down") (globalThis.HANDLERS ||= []).push(a);
      if (k === "on_click" || k === "on_drop" || k === "on_hover" || k === "on_selection_change") (globalThis.ON ||= {})[`${id}:${k}`] = a[0];
      return self;
    };
  } });
  return self;
};
export const div = el;
export class View {}
export const svg = () => el();
export const image = (p) => { (globalThis.IMAGES ||= []).push(p); return el(); };
const pb = () => new Proxy({}, { get: () => () => pb() });
export const PathBuilder = { fill: pb, stroke: pb };
globalThis.window ||= { paint_path: el };
JS
  cat > "$d/node_modules/gpui-base/index.js" <<'JS'
import { div } from "gpui-kit";
export const v_flex = div, h_flex = div, Textarea = { new: () => { const e = div(); e.id("textarea"); return e; } };
export const TextView = { markdown: (id, src) => { (globalThis.VIEWS ||= []).push([id, src]); const e = div(); e.id(id); return e; } };
export const TextareaState = { new: () => { const s = { text: "", sets: [], set_value(v) { s.text = v; s.sets.push(v); delete s.sel; }, set_selected_range(r) { s.sel = r; }, selected_range: () => s.sel || { start: s.text.length, end: s.text.length }, replace(v) { const r = s.selected_range(); s.text = s.text.slice(0, r.start) + v + s.text.slice(r.end); s.sel = { start: r.start + v.length, end: r.start + v.length }; }, value: () => s.text, on(e, h) { (s.handlers ||= {})[e] = h; return true; }, focus() {}, set_soft_wrap() {}, set_auto_grow(a, b) { s.grow = [a, b]; } }; return s; } };
export const ScrollHandle = { new: () => ({ scroll_to_item(i) { (globalThis.SCROLLS ||= []).push(i); } }) };
JS
  cat > "$d/node_modules/herdr/index.js" <<'JS'
export const terminals = () => [];
export const pickFiles = (o) => new Promise((resolve, reject) => { (globalThis.PICKS ||= []).push({ o, resolve, reject }); });
export const home = () => process.env.PHOME || "/nohome";
export const appHome = () => (process.env.PHOME || "/nohome") + "/.config/herdr-app";
import { execFile } from "node:child_process";
export const exec = (c, a, o) => new Promise((resolve, reject) => {
  // `loh photos thumbs` answers at once (set globalThis.THUMBS to what it prints), so a test need not settle it by hand.
  if (a[0] === "photos") { (globalThis.THUMB_CALLS ||= []).push(a.join(" ")); resolve({ code: 0, stdout: globalThis.THUMBS || "thumbs: 0 made, 0 up to date (magick)\n" }); return; }
  // `loh react --set-owner` runs for real: the office saves the owner's reactions through it.
  if (a[0] === "react") { (globalThis.REACT_CALLS ||= []).push({ a, cwd: o && o.cwd }); execFile(process.env.LOH_BIN, a, { cwd: o && o.cwd }, (e, stdout, stderr) => (e && typeof e.code !== "number" ? reject(e) : resolve({ code: e ? e.code : 0, stdout, stderr }))); return; }
  (globalThis.CALLS ||= []).push({ c, a, resolve, reject });
});
JS
  # herdr's fs/promises, as its docs and declarations give it: no rename, and writes only under herdr-app's folder.
  cat > "$d/herdrfs.mjs" <<'JS'
import * as real from "node:fs/promises";
const app = (process.env.PHOME || "/nohome") + "/.config/herdr-app";
const home = (p) => { if (!(p === app || p.startsWith(app + "/"))) throw new Error("fs: write outside " + app + ": " + p); };
export const readFile = real.readFile, readdir = real.readdir, exists = (p) => real.access(p).then(() => true, () => false);
export const writeFile = (p, c) => { home(p); return real.writeFile(p, c); };
export const mkdir = (p, o) => { home(p); return real.mkdir(p, o); };
export const unlink = (p) => { home(p); return real.unlink(p); };
export const rmdir = (p) => { home(p); return real.rmdir(p); };
JS
  echo '{"type":"module"}' > "$d/package.json"
  for f in panel chat crew draw photos reactions voice programs; do sed -E 's#from "\./([a-z]+)\.js"#from "./\1.mjs"#; s#from "fs/promises"#from "./herdrfs.mjs"#' "$(mod_dir)/$f.js" > "$d/$f.mjs"; done
  export LOH_BIN="${LOH_BIN:-$REPO_ROOT/bin/loh}"
  cat > "$d/run.mjs" <<EOF
import { Panel } from "./panel.mjs";
const deadUses = [];
const dead = (what) => { deadUses.push(what); throw new Error("cx is no longer valid: it was captured during an earlier call and used later (" + what + ")"); };
const tasks = [], taskErrors = [];
const mkcx = () => {
  const cx = { alive: true,
    notify() { if (!cx.alive) dead("notify"); globalThis.NOTIFIES = (globalThis.NOTIFIES || 0) + 1; },
    timer: { after(ms, fn) { (globalThis.TIMERS ||= []).push({ ms, fn }); return { cancel() {} }; } },
    stop_propagation() { (globalThis.STOPS ||= []).push(1); },
    write_to_clipboard(t) { (globalThis.CLIP ||= []).push(t); },
    read_from_clipboard() { const c = globalThis.CLIP || []; return c.length ? c[c.length - 1] : undefined; },
    spawn(fn) {
      if (!cx.alive) dead("spawn");
      const c = mkcx();
      tasks.push(new Promise((ok) => ok(fn(c))).catch((e) => { taskErrors.push(String(e.message)); }).then(() => { c.alive = false; }));
    } };
  return cx;
};
// An event handler's call: its cx is valid while the handler runs and dead after.
const click = (fn) => { const cx = mkcx(); try { fn(cx); } finally { cx.alive = false; } };
const settle = async () => { for (let i = 0; i < 5; i++) { await new Promise((r) => setImmediate(r)); await Promise.all(tasks); } };
// The context the office keeps from init, which the panel makes its log view with. A retained view is drawn again
// every time here; with globalThis.RETAINED it is drawn as herdr draws one: when it is first shown, and after a notify.
const initcx = { timer: { after(ms, fn) { (globalThis.LOG_TIMERS ||= []).push({ ms, fn }); return { cancel() {} }; } },
  notify(v) { if (v) v.dirty = true; (globalThis.REPAINTS ||= []).push(v ? "log" : "office"); },
  new(C, p) { const inst = new C(p); inst.init(p); const v = { dirty: true, kept: null, paints: 0,
    paint() { if (v.dirty || !globalThis.RETAINED) { v.dirty = false; v.paints++; v.kept = inst.render(mkcx()); } return v.kept; } }; return v; } };
const made = (host) => { const p = new Panel(host); p.retain(initcx); return p; };
const panel = made({ loh: () => "loh" });
const agent = { address: "t1", name: "Scofield", rawName: "scofield", status: "idle", cwd: "/ws" };
click((cx) => panel.select(agent, cx));
const input = panel.inputs.get("t1");
const calls = () => globalThis.CALLS;
$1
EOF
  (cd "$d" && node run.mjs)
}

@test "send: a message that went out stays sent, with no error and an empty box, though its click cx is long dead" {
  run panel_js '
input.text = "Hey Scofield";
click((cx) => panel.send(cx));
calls()[0].resolve({ code: 0, stdout: "", stderr: "" });
await settle();
console.log(JSON.stringify([panel.error, input.text, panel.pending.length, panel.sending, taskErrors, deadUses]));'
  [ "$status" -eq 0 ]
  [ "$output" = '["","",1,false,[],[]]' ]
}

@test "send: a failure in our own handling after loh returned 0 never puts the text back or says loh could not run" {
  run panel_js '
input.text = "Hey Scofield";
click((cx) => panel.send(cx));
calls()[0].resolve({ code: 0, stdout: "", stderr: "" });
Object.defineProperty(panel, "fetchedKey", { set() { throw new Error("handling blew up"); }, get() { return null; } });
await settle();
console.log(JSON.stringify([panel.error, input.text, input.sets, taskErrors, deadUses]));'
  [ "$status" -eq 0 ]
  [ "$output" = '["","",[""],["handling blew up"],[]]' ]
}

@test "send: loh not starting (quick rejection) restores the text and says so" {
  run panel_js '
input.text = "Hey Scofield";
click((cx) => panel.send(cx));
calls()[0].reject(new Error("spawn loh ENOENT"));
await settle();
console.log(JSON.stringify([panel.error, input.text, panel.pending.length, taskErrors, deadUses]));'
  [ "$status" -eq 0 ]
  [ "$output" = '["could not run loh: spawn loh ENOENT","Hey Scofield",0,[],[]]' ]
}

@test "send: loh refusing with a reason restores the text and shows loh's line" {
  run panel_js '
input.text = "Hey Scofield";
click((cx) => panel.send(cx));
calls()[0].resolve({ code: 9, stdout: "", stderr: "loh: scofield is blocked on a dialog\n" });
await settle();
console.log(JSON.stringify([panel.error, input.text, panel.pending.length, deadUses]));'
  [ "$status" -eq 0 ]
  [ "$output" = '["scofield is blocked on a dialog","Hey Scofield",0,[]]' ]
}

@test "transcript fetch: the log is read and shown though the render cx is long dead" {
  run panel_js '
panel.wantKey = "k1";
click((cx) => panel.load(cx));
calls()[0].resolve({ code: 0, stdout: JSON.stringify([{ role: "assistant", text: "hi", ts: "" }]), stderr: "" });
await settle();
console.log(JSON.stringify([panel.turns.length, panel.fetchedKey, panel.fetching, taskErrors, deadUses]));'
  [ "$status" -eq 0 ]
  [ "$output" = '[1,"k1",false,[],[]]' ]
}

@test "send: a rejection that comes after 6 s may be a timeout: the text stays out of the box and the message shows as unconfirmed" {
  run panel_js '
let now = 1000000; Date.now = () => now;
input.text = "Hey Scofield";
click((cx) => panel.send(cx));
now += 6000;
calls()[0].reject(new Error("timed out"));
await settle();
console.log(JSON.stringify([input.text, input.sets, panel.pending.length, panel.pending[0] && panel.pending[0].unsure, panel.error.startsWith("Not sure Scofield got it"), taskErrors, deadUses]));'
  [ "$status" -eq 0 ]
  [ "$output" = '["",[""],1,true,true,[],[]]' ]
}

@test "send: a call cut off with no word from loh (no exit code) is unconfirmed, not restored" {
  run panel_js '
input.text = "Hey Scofield";
click((cx) => panel.send(cx));
calls()[0].resolve({ code: null, stdout: "", stderr: "" });
await settle();
console.log(JSON.stringify([input.text, input.sets, panel.pending.length, panel.pending[0] && panel.pending[0].unsure, panel.error.startsWith("Not sure Scofield got it"), taskErrors, deadUses]));'
  [ "$status" -eq 0 ]
  [ "$output" = '["",[""],1,true,true,[],[]]' ]
}

@test "send: a refusal code with no stderr is unconfirmed, and so is hc send failing (exit 12)" {
  run panel_js '
input.text = "a";
click((cx) => panel.send(cx));
calls()[0].resolve({ code: 9, stdout: "", stderr: "" });
await settle();
const first = [input.text, panel.pending[0].unsure];
panel.pending = []; panel.error = ""; input.text = "b";
click((cx) => panel.send(cx));
calls()[1].resolve({ code: 12, stdout: "", stderr: "loh: hc send scofield failed (exit 3): x; the message may still have gone out\n" });
await settle();
console.log(JSON.stringify([first, input.text, panel.pending[0].unsure, panel.error.startsWith("Not sure")]));'
  [ "$status" -eq 0 ]
  [ "$output" = '[["",true],"",true,true]' ]
}

@test "message box: Enter sends the text and stops the key, Ctrl+Enter keeps a newline in what is sent" {
  run panel_js '
const key = (k, control) => click((cx) => panel.key({ key: k, modifiers: { shift: false, control: !!control, alt: false, platform: false, function: false } }, cx));
input.text = "line one";
key("enter", true);
console.log(JSON.stringify(input.text), calls() === undefined, (globalThis.STOPS || []).length);
input.text += "line two";
key("enter", false);
console.log(JSON.stringify(calls()[0].a), (globalThis.STOPS || []).length);
calls()[0].resolve({ code: 0, stdout: "", stderr: "" });
await settle();
console.log(JSON.stringify([input.text, taskErrors, deadUses]));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = '"line one\n" true 1' ]
  [ "${lines[1]}" = '["tell","scofield","line one\nline two"] 2' ]
  [ "${lines[2]}" = '["",[],[]]' ]
}

@test "message box: Shift+Enter and other keys are left to the box" {
  run panel_js '
click((cx) => panel.key({ key: "enter", modifiers: { shift: true, control: false, alt: false, platform: false, function: false } }, cx));
click((cx) => panel.key({ key: "a", modifiers: { shift: false, control: false, alt: false, platform: false, function: false } }, cx));
console.log(calls() === undefined, (globalThis.STOPS || []).length, JSON.stringify(input.text));'
  [ "$status" -eq 0 ]
  [ "$output" = 'true 0 ""' ]
}

@test "message box: Enter inside the textarea arrives as a submit event: plain Enter sends, Ctrl and Shift keep the newline" {
  run panel_js '
const sub = (e) => click((cx) => { cx.timer = { after() {} }; input.handlers.submit(e, cx); });
input.text = "one\n";
sub({ secondary: true });
sub({ shift: true });
console.log(calls() === undefined, JSON.stringify(input.text));
input.text = "hello\n";
sub({ secondary: false });
console.log(calls().length, JSON.stringify(calls()[0].a.slice(-1)), JSON.stringify(input.text));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = 'true "one\n"' ]
  [ "${lines[1]}" = '1 ["hello"] ""' ]
}

@test "message box: a plain Enter that cannot send still takes its newline back out and says why" {
  run panel_js '
const sub = (e) => click((cx) => { cx.timer = { after() {} }; input.handlers.submit(e, cx); });
input.text = "draft\n";
panel.sending = true;
sub({});
console.log(calls() === undefined, JSON.stringify(input.text), panel.error);
panel.sending = false; panel.error = "";
input.text = "";
sub({});
console.log(JSON.stringify(input.text), panel.sending);'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = 'true "draft" Enter did not send: the last message is still going out.' ]
  [ "${lines[1]}" = '"" false' ]
}

@test "layout: no line height in the panel is a bare number, which the kit reads as a multiplier" {
  run grep -nE 'line_height\([0-9.]+\)' "$(mod_dir)/panel.js"
  [ "$status" -eq 1 ]
}

@test "message box: a stale newline memory is never restored over newer text" {
  run panel_js '
const change = (v) => { input.text = v; input.handlers.change({}, { notify() {} }); };
change("ab"); change("ab\n"); // Ctrl+Enter put a newline in
change("xyz");                  // then the box was cleared and retyped
change("xy\nz");               // a plain Enter with the caret before the z: the newline goes in, then submit
click((cx) => { cx.timer = { after() {} }; input.handlers.submit({}, cx); });
console.log(panel.preNl, JSON.stringify(calls() && calls()[0].a.slice(-1)));'
  [ "$status" -eq 0 ]
  [ "$output" = 'null ["xyz"]' ]
}

@test "scroll: the log follows the newest turn even when the 40-turn window is full, and Matt's own send" {
  run panel_js '
const th = { foreground: "#fff", muted: "#999", border: "#333", canvas: "#000", chrome: "#111", raised: "#222", surface: "#111", accent: "#06f", hover: "#222", blocked: "#f90", working: "#0f0", done: "#09f", idle: "#888" };
const turn = (i) => ({ role: i % 2 ? "assistant" : "user", text: "t" + i, ts: new Date(Date.UTC(2026, 10, 15, 10, i)).toISOString() });
const draw = () => click((cx) => panel.render(th, {}, cx));
panel.turns = Array.from({ length: 40 }, (_, i) => turn(i));
draw(); draw();
panel.turns = Array.from({ length: 40 }, (_, i) => turn(i + 1)); // one arrived, one left: still 40
draw();
panel.pending = [{ text: "mine" }];
draw();
console.log(JSON.stringify(globalThis.SCROLLS));'
  [ "$status" -eq 0 ]
  # The 16 newest rows are drawn, under the "Show earlier" row.
  [ "$output" = "[17,17,17]" ]
}

@test "scroll: a sent message is drawn at once, before loh has delivered it" {
  run panel_js '
input.text = "Hey Scofield";
globalThis.NOTIFIES = 0;
click((cx) => panel.send(cx));
const before = globalThis.NOTIFIES;
calls()[0].resolve({ code: 0, stdout: "", stderr: "" });
await settle();
console.log(before > 0, panel.pending.length);'
  [ "$status" -eq 0 ]
  [ "$output" = "true 1" ]
}

@test "scroll: a reaction added to or taken off one of the newest turns scrolls the log to the end again; one on an older turn does not" {
  run panel_js '
const th = { foreground: "#fff", muted: "#999", border: "#333", canvas: "#000", chrome: "#111", raised: "#222", surface: "#111", accent: "#06f", hover: "#222", blocked: "#f90", working: "#0f0", done: "#09f", idle: "#888" };
const draw = () => click((cx) => panel.render(th, {}, cx));
panel.turns = [{ role: "assistant", id: "a0", text: "old", ts: "2026-11-15T10:00:00Z" }, { role: "user", id: "u0", text: "x", ts: "2026-11-15T10:00:30Z" }, { role: "assistant", id: "a2", text: "y", ts: "2026-11-15T10:00:40Z" }, { role: "user", id: "u1", text: "Hi", ts: "2026-11-15T10:01:00Z" }, { role: "assistant", id: "a1", text: "newest", ts: "2026-11-15T10:02:00Z" }];
draw(); draw();
const n0 = globalThis.SCROLLS.length;
panel.owner = [{ id: "a1", emoji: "👍" }];
draw(); draw();
const n1 = globalThis.SCROLLS.length;
panel.owner = [{ id: "a1", emoji: "👍" }, { id: "a0", emoji: "❤️" }];
draw();
const n2 = globalThis.SCROLLS.length;
panel.owner = [{ id: "a0", emoji: "❤️" }];
draw();
const n3 = globalThis.SCROLLS.length;
panel.pending = [{ text: "mine" }];
draw();
panel.owner = [{ id: "a0", emoji: "❤️" }, { id: "a1", emoji: "😂" }];
draw();
console.log(n0, n1, n2, n3, globalThis.SCROLLS.length);'
  [ "$status" -eq 0 ]
  [ "$output" = "1 2 2 3 5" ]
}

@test "scroll: a new newest row is revealed again a moment later, once it has been laid out; a stale request does nothing" {
  run panel_js '
const th = { foreground: "#fff", muted: "#999", border: "#333", canvas: "#000", chrome: "#111", raised: "#222", surface: "#111", accent: "#06f", hover: "#222", blocked: "#f90", working: "#0f0", done: "#09f", idle: "#888" };
const draw = () => click((cx) => panel.render(th, {}, cx));
const run = () => { const ts = globalThis.TIMERS || []; globalThis.TIMERS = []; ts.forEach((t) => { const c = { notify() {} }; t.fn(c); }); };
panel.turns = [{ role: "user", id: "u1", text: "Hi", ts: "2026-11-15T10:01:00Z" }, { role: "assistant", id: "a1", text: "yo", ts: "2026-11-15T10:02:00Z" }];
draw(); run();
globalThis.SCROLLS = [];
panel.pending = [{ text: "mine" }];
draw();
const now = globalThis.SCROLLS.slice();
run();
const after = globalThis.SCROLLS.slice();
// A request that is overtaken by a newer row does nothing.
panel.pending = [{ text: "mine" }, { text: "two" }];
draw();
panel.pending = [{ text: "mine" }, { text: "two" }, { text: "three" }];
const stale = (globalThis.TIMERS || []).slice(); globalThis.TIMERS = [];
draw();
globalThis.SCROLLS = [];
stale.forEach((t) => t.fn({ notify() {} }));
console.log(JSON.stringify([now, after, globalThis.SCROLLS]));'
  [ "$status" -eq 0 ]
  [ "$output" = "[[3],[3,3],[]]" ]
}

@test "scroll: the activity feed follows its newest row when it is full" {
  run panel_js '
const th = { foreground: "#fff", muted: "#999", border: "#333", canvas: "#000", chrome: "#111", raised: "#222", surface: "#111", accent: "#06f", hover: "#222", blocked: "#f90", working: "#0f0", done: "#09f", idle: "#888" };
panel.tab = "activity";
const draw = () => click((cx) => panel.render(th, {}, cx));
panel.feed = Array.from({ length: 100 }, (_, i) => ({ at: "10:" + i, name: "amy", text: "e" + i, level: "info" }));
draw(); draw();
panel.feed = Array.from({ length: 100 }, (_, i) => ({ at: "10:" + (i + 1), name: "amy", text: "e" + (i + 1), level: "info" }));
draw();
console.log(JSON.stringify(globalThis.SCROLLS));'
  [ "$status" -eq 0 ]
  [ "$output" = "[100,100]" ]
}

@test "layout: a full-width border divider sits above the composer, which pads 8 above and 12 below" {
  run grep -c 'pt(8).pb(12).border_t(1).border_color(t.border)' "$(mod_dir)/panel.js"
  [ "$status" -eq 0 ]
  [ "$output" = "1" ]
}

@test "font: the panel and its message text views use a family that has bold and italic faces" {
  run grep -c 'font_family(FONT)' "$(mod_dir)/panel.js"
  [ "$status" -eq 0 ]
  [ "$output" = "2" ]
}

@test "layout: via Discord follows the time in the time's own style, and the selected tab is underlined in foreground" {
  run grep -c 'child(`${stamp}${viaMark(m)}`)' "$(mod_dir)/panel.js"
  [ "$output" = "1" ]
  run grep -c 'viaMark(m)}`))' "$(mod_dir)/panel.js"
  [ "$output" = "1" ]
  run grep -c 'border_color(on ? t.foreground' "$(mod_dir)/panel.js"
  [ "$output" = "1" ]
}

@test "message box: it wraps and grows from one row to six" {
  run panel_js 'console.log(JSON.stringify(input.grow));'
  [ "$status" -eq 0 ]
  [ "$output" = "[1,6]" ]
}

@test "copy: Copy puts that message on the clipboard, Copy all the turns shown; Copied clears after 1.5 s" {
  run panel_js '
panel.turns = [{ role: "user", text: "Hi", ts: "" }, { role: "assistant", text: "**Hello**\n\n- a", ts: "" }];
let fired = null;
click((cx) => { cx.timer = { after: (ms, fn) => { fired = [ms, fn]; } }; panel.copy("m1", panel.turns[1].text, cx); });
console.log(JSON.stringify(globalThis.CLIP), panel.copied, fired[0]);
fired[1]({ notify() {} });
console.log(panel.copied);
click((cx) => panel.copy("all", "x", cx));
click((cx) => panel.render({ foreground: "#fff", muted: "#999", border: "#333", canvas: "#000", chrome: "#111", raised: "#222", surface: "#111", accent: "#06f", hover: "#222", blocked: "#f90", working: "#0f0", done: "#09f", idle: "#888" }, {}, cx));
console.log(JSON.stringify(globalThis.CLIP[1]));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = '["**Hello**\n\n- a"] m1 1500' ]
  [ "${lines[1]}" = "null" ]
  [ "${lines[2]}" = '"x"' ]
}

# Right-click menus (ticket #170). The panel's handlers are driven the way herdr drives them: a row or the box
# names itself on its own right press (pressRight), then the panel root's right press (rootRight) opens the menu at
# its local position, which is where the pointer is in the panel.
THEME='{ foreground: "#fff", muted: "#999", border: "#333", canvas: "#000", chrome: "#111", raised: "#222", surface: "#111", accent: "#06f", hover: "#222", popover: "#181818", blocked: "#f90", working: "#0f0", done: "#09f", idle: "#888" }'

@test "right-click menu: with nothing highlighted, a message's Copy puts its whole text on the clipboard, shows Copied, and the menu goes" {
  run panel_js '
panel.turns = [{ role: "user", text: "Hi", ts: "" }, { role: "assistant", text: "**Hello**\n\n- a", ts: "" }];
click((cx) => { panel.pressRight({ kind: "message", key: "m1", text: panel.turns[1].text }); panel.rootRight({ button: "right", local_position: { x: 40, y: 90 } }, cx); });
console.log(JSON.stringify([panel.menu.kind, panel.menu.x, panel.menu.y, panel.menu.items]));
click((cx) => panel.pickMenu("copy", cx));
console.log(JSON.stringify([globalThis.CLIP, panel.copied, panel.menu]));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = '["message",40,90,[{"id":"copy","label":"Copy","enabled":true}]]' ]
  [ "${lines[1]}" = '[["**Hello**\n\n- a"],"m1",null]' ]
}

# The highlight and the code chips (#182). Drawn the way herdr draws: render() files each element's handlers under its
# id (ON) and each Markdown view (VIEWS), and a test calls them as herdr would. `row(i)` right-presses row i and opens
# the menu, as a right click does: the row's own press first, then the panel root's.
LOG_JS='
const th = '"$THEME"';
const draw = () => { globalThis.ON = {}; globalThis.VIEWS = []; globalThis.HANDLERS = []; click((cx) => panel.render(th, {}, cx)); };
const view = (src) => globalThis.VIEWS.find((v) => v[1] === src)[0];
const select = (id, text) => click((cx) => globalThis.ON[id + ":on_selection_change"](text === null ? null : { text }, cx));
const row = (i) => {
  // The rows are the handlers that name a message; the root is the one that turns what was named into a menu.
  const hs = globalThis.HANDLERS.filter((a) => a[0] === "right").map((a) => a[1]);
  const named = (h) => { panel.rightFor = null; panel.menu = null; try { click((cx) => h({ local_position: { x: 5, y: 5 } }, cx)); } catch (_) {} return panel.rightFor; };
  const rows = hs.filter((h) => { const n = named(h); return n && n.kind === "message"; });
  const root = hs.find((h) => { panel.menu = null; panel.rightFor = { kind: "message", key: "probe", text: "" }; click((cx) => h({ local_position: { x: 5, y: 5 } }, cx)); return !!panel.menu; });
  panel.menu = null; panel.rightFor = null;
  click((cx) => { rows[i]({}, cx); root({ local_position: { x: 5, y: 5 } }, cx); });
};
const pick = () => click((cx) => panel.pickMenu("copy", cx));
const clip = () => globalThis.CLIP.at(-1);
'

@test "highlight: right-click Copy copies the highlighted text of that message, exactly, and the whole message once the highlight is cleared" {
  run panel_js "$LOG_JS"'
panel.turns = [{ role: "assistant", text: "**Hello** there friend", ts: "" }];
draw();
const v = view("**Hello** there friend");
select(v, "Hello there");
draw();
row(0); pick();
console.log(JSON.stringify([clip(), panel.copied !== null, panel.menu]));
select(v, null);
row(0); pick();
console.log(JSON.stringify(clip()));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = '["Hello there",true,null]' ]
  [ "${lines[1]}" = '"**Hello** there friend"' ]
}

@test "highlight: one in another message does not count, and a highlight cleared by the click on the menu is still the one copied" {
  run panel_js "$LOG_JS"'
panel.turns = [{ role: "assistant", text: "first one", ts: "" }, { role: "user", text: "second one", ts: "" }];
draw();
select(view("first one"), "first");
row(1); pick();
console.log(JSON.stringify(clip()));
row(0);
select(view("first one"), null);
pick();
console.log(JSON.stringify(clip()));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = '"second one"' ]
  [ "${lines[1]}" = '"first"' ]
}

@test "highlight: it is forgotten when the log is drawn afresh (another agent, the other tab)" {
  run panel_js "$LOG_JS"'
panel.turns = [{ role: "assistant", text: "hello all", ts: "" }];
const turns = panel.turns;
draw(); select(view("hello all"), "hello");
click((cx) => globalThis.ON["tab-activity:on_click"]({}, cx));
draw();
click((cx) => globalThis.ON["tab-chat:on_click"]({}, cx));
draw(); row(0); pick();
console.log(JSON.stringify(clip()));
select(view("hello all"), "hello");
click((cx) => panel.select({ ...agent, address: "t2", name: "Amy" }, cx));
click((cx) => panel.select(agent, cx));
panel.turns = turns;
draw(); row(0); pick();
console.log(JSON.stringify(clip()));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = '"hello all"' ]
  [ "${lines[1]}" = '"hello all"' ]
}

TWO_BLOCKS='const md = "Run this:\n\n```sh\nbats test/\n```\n\nthen:\n\n~~~js\nlet a = 1;\n\n  a++;\n~~~\n\ndone";
panel.turns = [{ role: "assistant", text: md, ts: "" }];'

@test "code chip: it shows on the block under the pointer only, copies only that block's code, and reads Copied" {
  run panel_js "$LOG_JS$TWO_BLOCKS"'
const chips = () => Object.keys(globalThis.ON).filter((k) => k.startsWith("copy-code-") && k.endsWith(":on_click")).sort();
const boxes = () => Object.keys(globalThis.ON).filter((k) => k.startsWith("code-") && k.endsWith(":on_hover")).sort();
draw();
console.log(chips().length, boxes().length);
const seen = [];
for (const i of [0, 1]) {
  const box = boxes()[i];
  click((cx) => globalThis.ON[box](true, cx));
  draw();
  const c = chips();
  click((cx) => globalThis.ON[c[0]]({}, cx));
  seen.push([c.length, clip(), panel.copied.startsWith("code-")]);
  click((cx) => globalThis.ON[box](false, cx));
  panel.copied = null;
  draw();
  seen.push(chips().length);
}
console.log(JSON.stringify(seen));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "0 2" ]
  [ "${lines[1]}" = '[[1,"bats test/",true],0,[1,"let a = 1;\n\n  a++;",true],0]' ]
}

@test "code chip: the message's chip and right-click Copy still copy the whole message, fences and all" {
  run panel_js "$LOG_JS$TWO_BLOCKS"'
draw(); row(0); pick();
console.log(clip() === md);'
  [ "$status" -eq 0 ]
  [ "$output" = "true" ]
}

@test "highlight: in a message with code blocks it is copied from the text or from a block, and one that ran over several is joined in order" {
  run panel_js "$LOG_JS$TWO_BLOCKS"'
draw();
const ids = globalThis.VIEWS.map((v) => v[0]);
console.log(ids.length, new Set(ids).size);
select(ids[1], "test/"); row(0); pick(); console.log(JSON.stringify(clip()));
select(ids[2], "then:"); select(ids[1], "bats"); row(0); pick(); console.log(JSON.stringify(clip()));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "5 5" ]
  [ "${lines[1]}" = '"test/"' ]
  [ "${lines[2]}" = '"bats\nthen:"' ]
}

@test "older herdr-app: with no selection API the log draws, and right-click Copy copies the whole message" {
  run panel_js 'globalThis.OLD_HERDR = true;'"$LOG_JS$TWO_BLOCKS"'
draw(); row(0); pick();
console.log(clip() === md, Object.keys(globalThis.ON).some((k) => k.endsWith(":on_selection_change")), JSON.stringify(taskErrors));'
  [ "$status" -eq 0 ]
  [ "$output" = "true false []" ]
}

@test "code chip: on a grouped turn that starts with a block, the block's chip moves left of the message's chip" {
  run panel_js '
console.log(JSON.stringify([panel.codeChipRight(0, true, false), panel.codeChipRight(1, false, false), panel.codeChipRight(0, false, false), panel.codeChipRight(0, false, true)]));'
  [ "$status" -eq 0 ]
  [ "$output" = "[6,6,34,190]" ]
}

@test "right-click menu: the chat box offers Cut, Copy and Paste; Cut takes the selection out and onto the clipboard" {
  run panel_js '
input.text = "hello world"; input.sel = { start: 0, end: 5 };
globalThis.CLIP = ["from elsewhere"];
click((cx) => { panel.pressRight({ kind: "box" }); panel.rootRight({ button: "right", local_position: { x: 40, y: 400 } }, cx); });
console.log(JSON.stringify(panel.menu.items));
click((cx) => panel.pickMenu("cut", cx));
console.log(JSON.stringify([input.text, globalThis.CLIP.at(-1), panel.menu]));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = '[{"id":"cut","label":"Cut","enabled":true},{"id":"copy","label":"Copy","enabled":true},{"id":"paste","label":"Paste","enabled":true}]' ]
  [ "${lines[1]}" = '[" world","hello",null]' ]
}

@test "right-click menu: a selection that is lost between opening the menu and choosing (the click moved the keyboard) is put back first" {
  run panel_js '
input.text = "hello world"; input.sel = { start: 0, end: 5 };
click((cx) => { panel.pressRight({ kind: "box" }); panel.rootRight({ button: "right", local_position: { x: 5, y: 400 } }, cx); });
input.sel = { start: 11, end: 11 };
click((cx) => panel.pickMenu("cut", cx));
console.log(JSON.stringify([input.text, globalThis.CLIP]));'
  [ "$status" -eq 0 ]
  [ "$output" = '[" world",["hello"]]' ]
}

@test "right-click menu: typing while the menu is open closes it, and a stale choice cuts nothing" {
  run panel_js '
input.text = "hello world"; input.sel = { start: 6, end: 11 };
const open = () => click((cx) => { panel.pressRight({ kind: "box" }); panel.rootRight({ button: "right", local_position: { x: 5, y: 400 } }, cx); });
open();
input.handlers.change({}, { notify() {} });
console.log(panel.menu);
open();
input.text = "XXXX hello world";
click((cx) => panel.pickMenu("cut", cx));
console.log(JSON.stringify([input.text, globalThis.CLIP || null]));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "null" ]
  [ "${lines[1]}" = '["XXXX hello world",null]' ]
}

@test "right-click menu: choosing another agent closes an open menu" {
  run panel_js '
click((cx) => { panel.pressRight({ kind: "message", key: "m0", text: "x" }); panel.rootRight({ button: "right", local_position: { x: 1, y: 1 } }, cx); });
click((cx) => panel.select({ ...agent, address: "t2", name: "Amy" }, cx));
console.log(panel.menu, panel.rightFor);'
  [ "$status" -eq 0 ]
  [ "$output" = "null null" ]
}

@test "right-click menu: render wires a right press on a row, on the box and on the panel root" {
  run panel_js '
panel.turns = [{ role: "assistant", text: "Hello", ts: "" }];
globalThis.HANDLERS = [];
click((cx) => panel.render('"$THEME"', {}, cx));
const hs = globalThis.HANDLERS.filter((a) => a[0] === "right").map((a) => a[1]);
const kinds = hs.map((h) => {
  panel.menu = null; panel.rightFor = { kind: "pre" };
  click((cx) => h({ local_position: { x: 1, y: 1 } }, cx));
  return panel.menu ? "root:" + panel.menu.kind : panel.rightFor.kind;
});
console.log(JSON.stringify(kinds.sort()));'
  [ "$status" -eq 0 ]
  [ "$output" = '["box","message","root:pre"]' ]
}

@test "right-click menu: chat box Copy copies the selection and leaves the text alone" {
  run panel_js '
input.text = "hello world"; input.sel = { start: 6, end: 11 };
click((cx) => { panel.pressRight({ kind: "box" }); panel.rootRight({ button: "right", local_position: { x: 5, y: 400 } }, cx); });
click((cx) => panel.pickMenu("copy", cx));
console.log(JSON.stringify([input.text, globalThis.CLIP, panel.menu]));'
  [ "$status" -eq 0 ]
  [ "$output" = '["hello world",["world"],null]' ]
}

@test "right-click menu: with no selection Cut and Copy are disabled and do nothing" {
  run panel_js '
input.text = "hello"; input.sel = { start: 2, end: 2 };
click((cx) => { panel.pressRight({ kind: "box" }); panel.rootRight({ button: "right", local_position: { x: 5, y: 400 } }, cx); });
console.log(JSON.stringify(panel.menu.items.map((i) => [i.id, i.enabled])));
click((cx) => panel.pickMenu("cut", cx));
click((cx) => panel.pickMenu("copy", cx));
console.log(JSON.stringify([input.text, globalThis.CLIP || null, panel.menu === null]));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = '[["cut",false],["copy",false],["paste",false]]' ]
  [ "${lines[1]}" = '["hello",null,false]' ]
}

@test "right-click menu: Paste puts the clipboard at the cursor, or over the selection, and is disabled when the clipboard is empty" {
  run panel_js '
input.text = "hello world"; input.sel = { start: 5, end: 5 };
globalThis.CLIP = ["XY"];
click((cx) => { panel.pressRight({ kind: "box" }); panel.rootRight({ button: "right", local_position: { x: 5, y: 400 } }, cx); });
click((cx) => panel.pickMenu("paste", cx));
console.log(JSON.stringify([input.text, panel.menu]));
input.sel = { start: 0, end: 5 };
click((cx) => { panel.pressRight({ kind: "box" }); panel.rootRight({ button: "right", local_position: { x: 5, y: 400 } }, cx); });
click((cx) => panel.pickMenu("paste", cx));
console.log(input.text);
globalThis.CLIP = [];
click((cx) => { panel.pressRight({ kind: "box" }); panel.rootRight({ button: "right", local_position: { x: 5, y: 400 } }, cx); });
console.log(JSON.stringify(panel.menu.items.map((i) => [i.id, i.enabled])));
click((cx) => panel.pickMenu("paste", cx));
console.log(input.text);'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = '["helloXY world",null]' ]
  [ "${lines[1]}" = "XYXY world" ]
  [ "${lines[2]}" = '[["cut",false],["copy",false],["paste",false]]' ]
  [ "${lines[3]}" = "XYXY world" ]
}

@test "right-click menu: it closes on Escape and on a press outside it, and a right press on nothing opens none" {
  run panel_js '
const open = () => click((cx) => { panel.pressRight({ kind: "message", key: "m0", text: "x" }); panel.rootRight({ button: "right", local_position: { x: 1, y: 1 } }, cx); });
open(); click((cx) => panel.menuKey({ key: "a", modifiers: {} }, cx)); console.log(panel.menu !== null);
click((cx) => panel.menuKey({ key: "escape", modifiers: {} }, cx)); console.log(panel.menu === null);
open(); click((cx) => panel.closeMenu(cx)); console.log(panel.menu === null);
open(); click((cx) => panel.rootRight({ button: "right", local_position: { x: 9, y: 9 } }, cx)); console.log(panel.menu === null);
click((cx) => panel.rootRight({ button: "right", local_position: { x: 9, y: 9 } }, cx)); console.log(panel.menu === null);'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "true" ]
  [ "${lines[1]}" = "true" ]
  [ "${lines[2]}" = "true" ]
  [ "${lines[3]}" = "true" ]
  [ "${lines[4]}" = "true" ]
}

@test "right-click menu: the panel draws with either menu open, and closing the chat closes the menu" {
  run panel_js '
panel.turns = [{ role: "assistant", text: "Hello", ts: "" }];
for (const target of [{ kind: "message", key: "m0", text: "Hello" }, { kind: "box" }]) {
  click((cx) => { panel.pressRight(target); panel.rootRight({ button: "right", local_position: { x: 400, y: 200 } }, cx); });
  click((cx) => panel.render('"$THEME"', {}, cx));
}
console.log(panel.menu.x <= panel.width);
click((cx) => panel.close(cx));
console.log(panel.menu);'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "true" ]
  [ "${lines[1]}" = "null" ]
}

@test "render: a log with Matt's, the agent's, another agent's and a launch turn draws without error" {
  run panel_js '
panel.turns = [{ role: "user", text: "L", launch: true, ts: "" }, { role: "user", text: "Hi", ts: "2026-11-15T10:00:00Z" }, { role: "assistant", text: "**Hello**", ts: "2026-11-15T10:01:00Z" }, { role: "agent", from: "amy", text: "ok", ts: "2026-11-15T10:02:00Z" }];
const th = { foreground: "#fff", muted: "#999", border: "#333", canvas: "#000", chrome: "#111", raised: "#222", surface: "#111", accent: "#06f", hover: "#222", blocked: "#f90", working: "#0f0", done: "#09f", idle: "#888" };
click((cx) => { panel.render(th, {}, cx); panel.tab = "activity"; panel.render(th, {}, cx); });
console.log("drawn");'
  [ "$status" -eq 0 ]
  [ "$output" = "drawn" ]
}

# Photos (#35): the avatar is the person's photo when the folder has one, else the floor figure.
photo_home() {
  local h="$BATS_TEST_TMPDIR/phome"
  mkdir -p "$h/.config/herdr-app/photos"
  printf '\x89PNG\r\n\x1a\n\0\0\0\rIHDR\0\0\1\x2c\0\0\2\x58\x08\x02\0\0\0' > "$h/.config/herdr-app/photos/yoda.png"
  printf 'not a picture' > "$h/.config/herdr-app/photos/sara.png"
  printf '%s' "$h"
}

@test "photos: a person with a photo gets it as an image from the herdr-app folder; one with none, or an unreadable one, gets the floor figure" {
  local h; h="$(photo_home)"
  PHOME="$h" run panel_js '
const t = { raised: "a", border: "b" };
click((cx) => panel.loadPhotos(cx));
await settle();
const before = (globalThis.IMAGES || []).length;
panel.avatar("Yoda", 36, t); const afterYoda = globalThis.IMAGES.length;
panel.avatar("sara", 36, t); panel.avatar("matt", 36, t); panel.avatar("", 36, t);
console.log(JSON.stringify([[...panel.photos.keys()], before, afterYoda, globalThis.IMAGES.length, globalThis.IMAGES[0], taskErrors]));'
  [ "$status" -eq 0 ]
  [ "$output" = '[["yoda"],0,1,1,"photos/yoda.png",[]]' ]
}

@test "photos: a photo added while the office is open shows on the next read, and nothing is read again before then" {
  local h; h="$(photo_home)"
  PHOME="$h" run panel_js '
const fs = await import("node:fs/promises");
click((cx) => panel.loadPhotos(cx)); await settle();
await fs.writeFile(process.env.PHOME + "/.config/herdr-app/photos/amy.png", await fs.readFile(process.env.PHOME + "/.config/herdr-app/photos/yoda.png"));
click((cx) => panel.loadPhotos(cx)); await settle();
const early = [...panel.photos.keys()].sort();
panel.photosAt -= 61000;
click((cx) => panel.loadPhotos(cx)); await settle();
console.log(JSON.stringify([early, [...panel.photos.keys()].sort(), taskErrors]));'
  [ "$status" -eq 0 ]
  [ "$output" = '[["yoda"],["amy","yoda"],[]]' ]
}

@test "photos: a photo's crop shows in how the image is placed; with no folder at all the panel still draws" {
  local h; h="$(photo_home)"
  PHOME="$h" run panel_js '
click((cx) => panel.loadPhotos(cx)); await settle();
console.log(JSON.stringify(panel.photos.get("yoda")));'
  [ "$status" -eq 0 ]
  [ "$output" = '{"path":"'"$h"'/.config/herdr-app/photos/yoda.png","w":300,"h":600,"crop":null}' ]
  PHOME="$BATS_TEST_TMPDIR/empty" run panel_js '
click((cx) => panel.loadPhotos(cx)); await settle();
panel.avatar("yoda", 36, { raised: "a", border: "b" });
console.log(JSON.stringify([panel.photos.size, taskErrors]));'
  [ "$status" -eq 0 ]
  [ "$output" = '[0,[]]' ]
}

@test "photos: loh photos thumbs is asked for the folder once the pictures are drawn, and a made thumb replaces the picture" {
  local h; h="$(photo_home)"
  PHOME="$h" run panel_js '
const fs = await import("node:fs/promises");
const dir = process.env.PHOME + "/.config/herdr-app/photos";
click((cx) => panel.loadPhotos(cx)); await settle();
const first = panel.photos.get("yoda").path.slice(dir.length);
await fs.mkdir(dir + "/.thumbs");
await fs.writeFile(dir + "/.thumbs/yoda.default.png", Buffer.from("89504e470d0a1a0a0000000d49484452000000800000008008020000", "hex"));
globalThis.THUMBS = "made yoda\nthumbs: 1 made, 0 up to date (magick)\n";
panel.photosAt -= 61000;
click((cx) => panel.loadPhotos(cx)); await settle();
const p = panel.photos.get("yoda");
console.log(JSON.stringify([first, globalThis.THUMB_CALLS.length, globalThis.THUMB_CALLS[0] === "photos thumbs " + dir, p.path.slice(dir.length), p.w, p.h, p.crop, taskErrors]));'
  [ "$status" -eq 0 ]
  [ "$output" = '["/yoda.png",2,true,"/.thumbs/yoda.default.png",128,128,null,[]]' ]
}

# Reactions (#77): the owner's clicks, the lines the next message carries, and the stores read back.
react_dir() { mkdir -p "$BATS_TEST_TMPDIR/ws/.loh/reactions"; : >"$BATS_TEST_TMPDIR/ws/.loh/workspace.md"; printf '%s' "$BATS_TEST_TMPDIR/ws/.loh/reactions"; }

@test "reactions: a transcript turn's id is kept and its leading reaction lines are not shown" {
  run panel_js '
panel.host.person = () => "Matt";
panel.wantKey = "k";
click((cx) => panel.load(cx));
calls()[0].resolve({ code: 0, stdout: JSON.stringify([{ role: "assistant", id: "a1", text: "Done", ts: "" }, { role: "user", id: "u1", text: "(Matt reacted 👍 to your message \"Done\")\nThanks", ts: "" }]), stderr: "" });
await settle();
console.log(JSON.stringify(panel.turns.map((m) => [m.id, m.text])));'
  [ "$status" -eq 0 ]
  [ "$output" = '[["a1","Done"],["u1","Thanks"]]' ]
}

@test "reactions: a click shows at once, starts no turn and is saved; a second click takes it back" {
  local d; d="$(react_dir)"
  RDIR="$d" run panel_js '
const fs = await import("node:fs/promises");
panel.host.reactDir = () => process.env.RDIR;
const m = { role: "assistant", id: "a1", text: "#61 is merged", ts: "", pending: false };
click((cx) => panel.react(m, "👍", cx)); await settle();
const on = JSON.parse(await fs.readFile(process.env.RDIR + "/scofield.owner.json", "utf8"));
click((cx) => panel.react(m, "👍", cx)); await settle();
const off = JSON.parse(await fs.readFile(process.env.RDIR + "/scofield.owner.json", "utf8"));
console.log(JSON.stringify([on, off, globalThis.CALLS || [], taskErrors, deadUses]));'
  [ "$status" -eq 0 ]
  [ "$output" = '[[{"id":"a1","emoji":"👍","excerpt":"#61 is merged","told":false,"gone":false}],[],[],[],[]]' ]
}

@test "reactions: a click is saved under herdr's fs rules, in a folder not made yet, and a new panel reads it back (the office reopened)" {
  local d; d="$BATS_TEST_TMPDIR/ws2/.loh/reactions"
  mkdir -p "$BATS_TEST_TMPDIR/ws2/.loh"; : >"$BATS_TEST_TMPDIR/ws2/.loh/workspace.md"
  RDIR="$d" run panel_js '
panel.host.reactDir = () => process.env.RDIR;
click((cx) => panel.react({ role: "assistant", id: "a1", text: "#61 is merged", ts: "" }, "👍", cx)); await settle();
const again = made({ loh: () => "loh", reactDir: () => process.env.RDIR });
click((cx) => again.select(agent, cx));
await again.loadReactions(agent);
console.log(JSON.stringify([again.owner, globalThis.REACT_CALLS.map((c) => [c.a.slice(0, 3), c.cwd]), taskErrors, deadUses]));'
  [ "$status" -eq 0 ]
  [ "$output" = '[[{"id":"a1","emoji":"👍","excerpt":"#61 is merged","told":false,"gone":false}],[[["react","--set-owner","scofield"],"'"$BATS_TEST_TMPDIR"'/ws2"]],[],[]]' ]
}

@test "reactions: a click made before the folder is known is saved once it is, merged with what the file holds" {
  local d; d="$(react_dir)"
  printf '[{"id":"old","emoji":"✅","excerpt":"older","told":true,"gone":false}]\n' >"$d/scofield.owner.json"
  RDIR="$d" run panel_js '
let dir = "";
panel.host.reactDir = () => dir;
click((cx) => panel.react({ role: "assistant", id: "a1", text: "hi", ts: "" }, "👍", cx)); await settle();
const before = [globalThis.REACT_CALLS || [], panel.owner.length];
dir = process.env.RDIR;
panel.wantKey = "k";
click((cx) => panel.load(cx));
calls()[0].resolve({ code: 0, stdout: "[]", stderr: "" });
await settle();
const fs = await import("node:fs/promises");
const saved = JSON.parse(await fs.readFile(dir + "/scofield.owner.json", "utf8"));
console.log(JSON.stringify([before, saved.map((e) => e.id + e.emoji), panel.owner.map((e) => e.id + e.emoji), taskErrors, deadUses]));'
  [ "$status" -eq 0 ]
  [ "$output" = '[[[],1],["old✅","a1👍"],["old✅","a1👍"],[],[]]' ]
}

@test "reactions: a save that fails is logged and shows no error in the panel, and the chip stays" {
  local d; d="$(react_dir)"
  printf '#!/bin/sh\necho "disk full" >&2\nexit 1\n' >"$BATS_TEST_TMPDIR/failing-loh"; chmod +x "$BATS_TEST_TMPDIR/failing-loh"
  LOH_BIN="$BATS_TEST_TMPDIR/failing-loh" RDIR="$d" run panel_js '
const logged = []; console.error = (...a) => logged.push(a.join(" "));
panel.host.reactDir = () => process.env.RDIR;
click((cx) => panel.react({ role: "assistant", id: "a1", text: "hi", ts: "" }, "👍", cx)); await settle();
console.log(JSON.stringify([logged, panel.error, panel.owner.length, taskErrors, deadUses]));'
  [ "$status" -eq 0 ]
  [ "$output" = '[["office reactions: saving scofield'"'"'s owner reactions failed: disk full"],"",1,[],[]]' ]
}

@test "reactions: the next message carries a line for each reaction, shows only what was typed, and marks them told once sent" {
  local d; d="$(react_dir)"
  RDIR="$d" run panel_js '
const fs = await import("node:fs/promises");
panel.host.reactDir = () => process.env.RDIR;
panel.host.person = () => "Matt";
click((cx) => panel.react({ role: "assistant", id: "a1", text: "#61 is merged\nmore", ts: "" }, "👍", cx)); await settle();
input.text = "Thanks";
click((cx) => panel.send(cx));
const tell = calls()[0].a;
calls()[0].resolve({ code: 0, stdout: "", stderr: "" });
await settle();
const saved = JSON.parse(await fs.readFile(process.env.RDIR + "/scofield.owner.json", "utf8"));
console.log(JSON.stringify([tell, panel.pending.map((p) => p.text), saved.map((e) => e.told), taskErrors, deadUses]));'
  [ "$status" -eq 0 ]
  [ "$output" = '[["tell","scofield","(Matt reacted 👍 to your message \"#61 is merged\")\nThanks"],["Thanks"],[true],[],[]]' ]
}

@test "reactions: a message that was refused leaves its reactions untold" {
  local d; d="$(react_dir)"
  RDIR="$d" run panel_js '
panel.host.reactDir = () => process.env.RDIR;
panel.host.person = () => "Matt";
click((cx) => panel.react({ role: "assistant", id: "a1", text: "hi", ts: "" }, "✅", cx)); await settle();
input.text = "Thanks";
click((cx) => panel.send(cx));
calls()[0].resolve({ code: 9, stdout: "", stderr: "loh: scofield is blocked on a dialog\n" });
await settle();
console.log(JSON.stringify([panel.owner.map((e) => e.told), taskErrors, deadUses]));'
  [ "$status" -eq 0 ]
  [ "$output" = '[[false],[],[]]' ]
}

@test "reactions: the sent message, back in the transcript with its lines, is the pending one and is not shown twice" {
  local d; d="$(react_dir)"
  RDIR="$d" run panel_js '
panel.host.reactDir = () => process.env.RDIR;
panel.host.person = () => "Matt";
click((cx) => panel.react({ role: "assistant", id: "a1", text: "hi", ts: "" }, "👍", cx)); await settle();
input.text = "Thanks";
click((cx) => panel.send(cx));
const sent = calls()[0].a[2];
calls()[0].resolve({ code: 0, stdout: "", stderr: "" });
await settle();
panel.wantKey = "k2";
click((cx) => panel.load(cx));
calls()[1].resolve({ code: 0, stdout: JSON.stringify([{ role: "user", id: "u1", text: sent, ts: "2026-11-15T10:00:00Z" }]), stderr: "" });
await settle();
console.log(JSON.stringify([panel.pending.length, panel.turns.map((m) => m.text)]));'
  [ "$status" -eq 0 ]
  [ "$output" = '[0,["Thanks"]]' ]
}

@test "reactions: both stores are read with the log, so a reload keeps them" {
  local d; d="$(react_dir)"
  printf '[{"id":"a1","emoji":"❤️","excerpt":"hi","told":true,"gone":false}]\n' >"$d/scofield.owner.json"
  printf '[{"id":"u1","emoji":"👍"}]\n' >"$d/scofield.agent.json"
  RDIR="$d" run panel_js '
panel.host.reactDir = () => process.env.RDIR;
panel.wantKey = "k";
click((cx) => panel.load(cx));
calls()[0].resolve({ code: 0, stdout: "[]", stderr: "" });
await settle();
console.log(JSON.stringify([panel.owner, panel.agentR, taskErrors, deadUses]));'
  [ "$output" = '[[{"id":"a1","emoji":"❤️","excerpt":"hi","told":true,"gone":false}],[{"id":"u1","emoji":"👍"}],[],[]]' ]
}

@test "reactions: a log with chips on both sides, the bar and the owner's pending message draws without error" {
  local d; d="$(react_dir)"
  RDIR="$d" run panel_js '
panel.host.reactDir = () => process.env.RDIR;
panel.turns = [{ role: "user", text: "L", launch: true, ts: "" }, { role: "assistant", id: "a1", text: "**Hello**", ts: "2026-11-15T10:01:00Z" }, { role: "user", id: "u1", text: "Hi", ts: "2026-11-15T10:02:00Z" }, { role: "agent", from: "amy", id: "g1", text: "ok", ts: "2026-11-15T10:03:00Z" }];
panel.owner = [{ id: "a1", emoji: "👍", excerpt: "x", told: false, gone: false }];
panel.agentR = [{ id: "u1", emoji: "✅" }];
panel.pending = [{ text: "Sending" }];
const { groupLog } = await import("./chat.mjs");
panel.hover = "m-" + groupLog(panel.turns, "Scofield", "")[1].key;
let bars = 0; globalThis.BARS = () => bars++;
const th = { foreground: "#fff", muted: "#999", border: "#333", canvas: "#000", chrome: "#111", raised: "#222", surface: "#111", accent: "#06f", hover: "#222", blocked: "#f90", working: "#0f0", done: "#09f", idle: "#888", popover: "#101010" };
click((cx) => panel.render(th, {}, cx));
console.log("drawn");'
  [ "$output" = "drawn" ]
}

# The six as images (#77): drawn from emoji/ in a mod's folder under herdr-app's (import.meta.url is empty in herdr, so the
# folders are searched), and a glyph when an image cannot be used.
emoji_home() {
  local h="$BATS_TEST_TMPDIR/ehome" m="$BATS_TEST_TMPDIR/ehome/.config/herdr-app/mods"
  mkdir -p "$m/aaa-old" "$m/crew-office-test"
  cp -r "$REPO_ROOT/office/crew-office/emoji" "$m/crew-office-test/emoji"
  printf '%s' "$h"
}

@test "emoji images: each of the six is an image once checked, and a glyph before that" {
  PHOME="$(emoji_home)" run panel_js '
const six = ["👍", "✅", "❌", "👀", "❤️", "😂"];
const before = six.map((e) => panel.glyphKind(e));
click((cx) => panel.loadEmoji(cx)); await settle();
console.log(JSON.stringify([before, six.map((e) => panel.glyphKind(e)), panel.emojiSrc("👍"), taskErrors, deadUses]));'
  [ "$status" -eq 0 ]
  [ "$output" = '[["text","text","text","text","text","text"],["image","image","image","image","image","image"],"mods/crew-office-test/emoji/1f44d-20.png",[],[]]' ]
}

@test "emoji images: a missing, cut-short or wrong-size image is a glyph, and the rest stay images" {
  PHOME="$(emoji_home)" run panel_js '
const fs = await import("node:fs/promises");
const d = process.env.PHOME + "/.config/herdr-app/mods/crew-office-test/emoji/";
await fs.rm(d + "2705-20.png");
await fs.truncate(d + "274c-20.png", 10);
await fs.copyFile(d + "1f440-32.png", d + "1f440-20.png");
click((cx) => panel.loadEmoji(cx)); await settle();
console.log(JSON.stringify(["👍", "✅", "❌", "👀", "❤️", "😂"].map((e) => panel.glyphKind(e))));'
  [ "$output" = '["image","text","text","text","image","image"]' ]
}

@test "emoji images: an image missing from one copy of the mod is taken from another, and the office's own copy comes first" {
  local h; h="$(emoji_home)"
  local m="$h/.config/herdr-app/mods"
  mkdir "$m/zzz-mine"
  cp -r "$REPO_ROOT/office/crew-office/emoji" "$m/zzz-mine/emoji"
  rm "$m/crew-office-test/emoji/2705-20.png" "$m/zzz-mine/emoji/1f44d-20.png"
  PHOME="$h" run panel_js '
panel.host.modName = () => "zzz-mine";
click((cx) => panel.loadEmoji(cx)); await settle();
console.log(JSON.stringify([panel.emojiSrc("👍"), panel.emojiSrc("✅"), panel.emojiSrc("❌")]));'
  [ "$output" = '["mods/crew-office-test/emoji/1f44d-20.png","mods/zzz-mine/emoji/2705-20.png","mods/zzz-mine/emoji/274c-20.png"]' ]
}

@test "emoji images: the emojiScale the office gives picks the size" {
  PHOME="$(emoji_home)" run panel_js '
panel.host.emojiScale = () => 2;
click((cx) => panel.loadEmoji(cx)); await settle();
console.log(JSON.stringify([panel.glyphKind("👍"), panel.emojiSrc("👍"), panel.emojiSrc("🎉")]));'
  [ "$output" = '["image","mods/crew-office-test/emoji/1f44d-32.png",null]' ]
}

@test "emoji images: with no mods folder at all every chip is a glyph, never empty" {
  PHOME="$BATS_TEST_TMPDIR/nohome" run panel_js '
click((cx) => panel.loadEmoji(cx)); await settle();
console.log(JSON.stringify([["👍", "❤️"].map((e) => panel.glyphKind(e)), taskErrors]));'
  [ "$output" = '[["text","text"],[]]' ]
}

@test "emoji images: the images are read once, not again on a later render or hover" {
  local h; h="$(emoji_home)"
  PHOME="$h" run panel_js '
const fs = await import("node:fs/promises");
click((cx) => panel.loadEmoji(cx)); await settle();
await fs.rm(process.env.PHOME + "/.config/herdr-app/mods", { recursive: true });
click((cx) => panel.loadEmoji(cx)); await settle();
console.log(panel.glyphKind("👍"));'
  [ "$output" = "image" ]
}

@test "scroll: the log ends in a spacer row, which is what the log reveals, so the gap above the message box shows" {
  run grep -c 'id("panel-log").*\.pb(8)' "$(mod_dir)/panel.js"
  [ "$output" = "0" ]
  run grep -c 'id("panel-log-end")' "$(mod_dir)/panel.js"
  [ "$output" = "1" ]
}

# ---------- the mic (ticket #180) ----------

voice_js() {
  command -v node >/dev/null || skip "node not installed"
  local d="$BATS_TEST_TMPDIR/voice"
  mkdir -p "$d"
  for f in voice chat; do sed -E 's#from "\./([a-z]+)\.js"#from "./\1.mjs"#' "$(mod_dir)/$f.js" > "$d/$f.mjs"; done
  printf 'import * as V from "./voice.mjs";\n%s\n' "$1" > "$d/run.mjs"
  (cd "$d" && node run.mjs)
}

# `clock` is moved by hand; `tick(ms)` moves it and runs the timers waiting. `mic()` clicks the mic.
MIC_JS='
let clock = 1000000; Date.now = () => clock;
const mic = () => click((cx) => panel.micClick(cx));
// Lets an answered call run on, without waiting (as settle does) for one the test has not answered yet.
const flush = async () => { for (let i = 0; i < 5; i++) await new Promise((r) => setImmediate(r)); };
const tick = async (ms) => { clock += ms; const due = (globalThis.TIMERS || []).splice(0); for (const t of due) click((cx) => t.fn(cx)); await flush(); };
const ok = { code: 0, stdout: "", stderr: "" };
const argv = () => (calls() || []).map((c) => c.a.join(" "));
'

@test "mic: the timer reads minutes and seconds, and stops at 1:00" {
  run voice_js 'console.log([0, 999, 7000, 59999, 60000, 75000, -5].map(V.micTime).join(" "), V.MIC_MAX_MS);'
  [ "$output" = "0:00 0:00 0:07 0:59 1:00 1:00 0:00 60000" ]
}

@test "mic: each state has its own button, box line and hint, and Send is off while listening and transcribing" {
  run voice_js '
for (const phase of ["idle", "starting", "listening", "transcribing"]) {
  const f = V.micFace({ phase, since: 1000, address: "t1" }, { now: 8000, address: "t1", landed: false });
  console.log([phase, f.icon, f.label, f.live, f.time, f.hint, f.sendOff].join("|"));
}
console.log(V.micFace({ phase: "idle" }, { now: 0, address: "t1", landed: true }).hint);'
  [ "${lines[0]}" = "idle|mic|Speak a message|||Enter sends · Ctrl+Enter adds a line|false" ]
  [ "${lines[1]}" = "starting|mic|Starting the mic|||Enter sends · Ctrl+Enter adds a line|true" ]
  [ "${lines[2]}" = "listening|stop|Stop and transcribe|Listening…|0:07|Click ■ to stop · stops by itself at 1:00|true" ]
  [ "${lines[3]}" = "transcribing|spinner|Transcribing|Transcribing…|a few seconds|Your words go into the box and send after 3 s|true" ]
  [ "${lines[4]}" = "Check it, then Enter to send" ]
}

@test "mic: seen from another agent's chat, the hint says whose box the words go to" {
  run voice_js '
const m = { phase: "listening", since: 0, address: "t1", name: "Sara" };
console.log(V.micFace(m, { now: 0, address: "t2" }).hint);
console.log(V.micFace({ ...m, phase: "transcribing" }, { now: 0, address: "t2" }).hint);'
  [ "${lines[0]}" = "Your words go into Sara's box · stops by itself at 1:00" ]
  [ "${lines[1]}" = "Your words go into Sara's box to check before sending" ]
}

@test "mic: each of loh's error words has its own message, and anything else shows loh's line" {
  run voice_js '
const e = (stderr, code = 1) => V.micError({ code, stdout: "", stderr });
for (const w of ["nothing-heard\n", "no-mic\n", "loh: no-engine\n", "busy\n", "not-listening\n", "loh: disk full\n"]) console.log(e(w));
console.log(e("", 7));
console.log(V.micError(null));'
  [ "${lines[0]}" = "Didn't catch anything. Try again, a little closer to the mic." ]
  [ "${lines[1]}" = "No microphone found. Check it's plugged in and not muted." ]
  [ "${lines[2]}" = "Speech-to-text isn't set up: whisper-ctranslate2 wasn't found." ]
  [ "${lines[3]}" = "The mic is already recording somewhere else. Try again in a minute." ]
  [ "${lines[4]}" = "The recording had already ended. Try again." ]
  [ "${lines[5]}" = "Voice didn't work: disk full" ]
  [ "${lines[6]}" = "Voice didn't work: loh exited 7" ]
  [ "${lines[7]}" = "Voice didn't work: loh did not report back" ]
}

@test "mic: the words are added after a half-typed draft, trimmed, with control characters gone" {
  run voice_js '
console.log(JSON.stringify([V.landText("", "  What happens?\n"), V.landText("About #12:  ", "is it done?"), V.landText("first line\n", "second"), V.landText("a", "b\u0007c"), V.landText("keep", "  ")]));'
  [ "$output" = '["What happens?","About #12: is it done?","first line\nsecond","a b c","keep"]' ]
}

@test "mic: click starts, click stops, and the words land in the box with the cursor at the end, not sent yet" {
  run panel_js "$MIC_JS"'
mic();
const starting = panel.mic.phase;
calls()[0].resolve(ok); await settle();
const listening = panel.mic.phase;
mic();
const transcribing = panel.mic.phase;
calls()[1].resolve({ code: 0, stdout: "What happens if the list is empty?\n", stderr: "" }); await settle();
console.log(JSON.stringify([starting, listening, transcribing, panel.mic.phase]));
console.log(JSON.stringify(argv()));
console.log(JSON.stringify([input.text, input.sel, panel.pending.length, panel.error, panel.landed, taskErrors, deadUses]));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = '["starting","listening","transcribing","idle"]' ]
  [ "${lines[1]}" = '["listen start","listen stop"]' ]
  [ "${lines[2]}" = '["What happens if the list is empty?",{"start":34,"end":34},0,"","t1",[],[]]' ]
}

@test "mic: Send and Enter do nothing while the mic is on, so a draft is never sent mid-recording" {
  run panel_js "$MIC_JS"'
input.text = "half a thought";
const tryBoth = () => { click((cx) => panel.send(cx)); click((cx) => panel.submitted({}, input, cx)); };
mic(); tryBoth();
calls()[0].resolve(ok); await settle(); tryBoth();
mic(); tryBoth();
console.log(JSON.stringify([argv(), input.text, panel.pending.length]));'
  [ "$output" = '[["listen start","listen stop"],"half a thought",0]' ]
}

@test "mic: it stops by itself at 1:00, and the timer asks for a render each second until then" {
  run panel_js "$MIC_JS"'
mic(); calls()[0].resolve(ok); await settle();
const before = globalThis.NOTIFIES;
await tick(1000);
const ticked = globalThis.NOTIFIES - before;
await tick(58000);
const at59 = [panel.mic.phase, calls().length];
await tick(1000);
console.log(JSON.stringify([ticked > 0, at59, panel.mic.phase, argv()[1]]));
await tick(1000);
console.log(calls().length, (globalThis.TIMERS || []).length, JSON.stringify([taskErrors, deadUses]));'
  [ "${lines[0]}" = '[true,["listening",1],"transcribing","listen stop"]' ]
  [ "${lines[1]}" = '2 0 [[],[]]' ]
}

@test "mic: a second click while starting or transcribing runs nothing more" {
  run panel_js "$MIC_JS"'
mic(); mic();
const a = calls().length;
calls()[0].resolve(ok); await settle();
mic(); mic(); mic();
console.log(a, calls().length, panel.mic.phase);'
  [ "$output" = "1 2 transcribing" ]
}

@test "mic: each error leaves the box as it was, shows its words and goes back to idle" {
  run panel_js "$MIC_JS"'
input.text = "draft";
mic(); calls()[0].resolve({ code: 1, stdout: "", stderr: "no-mic\n" }); await settle();
console.log(panel.mic.phase, input.text, panel.error);
for (const word of ["nothing-heard", "no-engine"]) {
  mic(); const n = calls().length; calls()[n - 1].resolve(ok); await settle();
  mic(); calls()[n].resolve({ code: 1, stdout: "", stderr: word + "\n" }); await settle();
  console.log(panel.mic.phase, input.text, panel.error);
}
mic(); const n = calls().length;
console.log(JSON.stringify(panel.error));
calls()[n - 1].resolve(ok); await settle(); mic(); calls()[n].resolve({ code: 0, stdout: "  \n", stderr: "" }); await settle();
console.log(panel.error, JSON.stringify([panel.notSent, panel.landed]));'
  [ "${lines[0]}" = "idle draft No microphone found. Check it's plugged in and not muted." ]
  [ "${lines[1]}" = "idle draft Didn't catch anything. Try again, a little closer to the mic." ]
  [ "${lines[2]}" = "idle draft Speech-to-text isn't set up: whisper-ctranslate2 wasn't found." ]
  [ "${lines[3]}" = '""' ]
  [ "${lines[4]}" = "Didn't catch anything. Try again, a little closer to the mic. [false,null]" ]
}

@test "mic: loh not starting, at either end, says so and returns to idle" {
  run panel_js "$MIC_JS"'
mic(); calls()[0].reject(new Error("spawn loh ENOENT")); await settle();
console.log(panel.mic.phase, panel.error);
mic(); calls()[1].resolve(ok); await settle(); mic(); calls()[2].reject(new Error("timed out")); await settle();
console.log(panel.mic.phase, panel.error);'
  [ "${lines[0]}" = "idle Voice didn't work: spawn loh ENOENT" ]
  [ "${lines[1]}" = "idle Voice didn't work: timed out" ]
}

@test "mic: the words land in the box it was started from, though Matt has moved to another agent" {
  run panel_js "$MIC_JS"'
mic(); calls()[0].resolve(ok); await settle();
click((cx) => panel.select({ address: "t2", name: "Maya", rawName: "maya", status: "idle", cwd: "/ws" }, cx));
mic(); calls().filter((c) => c.a[1] === "stop")[0].resolve({ code: 0, stdout: "for Scofield", stderr: "" }); await settle();
console.log(JSON.stringify([input.text, panel.inputs.get("t2").text, panel.agent.rawName]));'
  [ "$output" = '["for Scofield","","maya"]' ]
}

@test "mic: closing the panel stops the recording, so no mic stays on out of sight, even one still starting" {
  run panel_js "$MIC_JS"'
mic(); calls()[0].resolve(ok); await settle();
click((cx) => panel.close(cx));
console.log(panel.mic.phase, argv().join(","));
calls()[1].resolve({ code: 0, stdout: "kept", stderr: "" }); await settle();
console.log(input.text);
click((cx) => panel.select(agent, cx));
mic(); click((cx) => panel.close(cx));
calls()[2].resolve(ok); await flush();
console.log(panel.mic.phase, argv().slice(2).join(","));'
  [ "${lines[0]}" = "transcribing listen start,listen stop" ]
  [ "${lines[1]}" = "kept" ]
  [ "${lines[2]}" = "transcribing listen start,listen stop" ]
}

@test "mic: an agent that leaves the crew while it is being spoken to stops the recording, from a render, where notify throws" {
  run panel_js "$MIC_JS"'
mic(); calls()[0].resolve(ok); await settle();
// sync runs inside the office render, and herdr throws on cx.notify there.
click((cx) => { const n = cx.notify; cx.notify = () => { throw new Error("notify during render"); }; try { panel.sync([], cx); panel.sync([], cx); } finally { cx.notify = n; } });
await flush();
console.log(panel.mic.phase, argv().join(","), JSON.stringify([taskErrors, deadUses]));'
  [ "$status" -eq 0 ]
  [ "$output" = "transcribing listen start,listen stop [[],[]]" ]
}

@test "mic: it is not started while a message is still going out or a full terminal window has the keyboard" {
  run panel_js "$MIC_JS"'
panel.sending = true; mic();
panel.sending = false; panel.host.busy = () => true; mic();
console.log(calls() === undefined, panel.mic.phase);'
  [ "$output" = "true idle" ]
}

@test "mic: the landed hint goes once the box is edited or the message is sent" {
  run panel_js "$MIC_JS"'
const say = async (words) => { mic(); let n = calls().length; calls()[n - 1].resolve(ok); await settle(); mic(); calls()[n].resolve({ code: 0, stdout: words, stderr: "" }); await settle(); };
await say("one");
click((cx) => input.handlers.change({}, cx));
const same = panel.landed;
input.text = "one!"; click((cx) => input.handlers.change({}, cx));
const edited = panel.landed;
input.text = ""; await say("two");
click((cx) => panel.send(cx));
console.log(JSON.stringify([same, edited, panel.landed, argv().at(-1)]));'
  [ "$output" = '["t1",null,null,"tell scofield two"]' ]
}

@test "mic: loh listen runs in the agent's folder, and stop is given long enough to transcribe a full minute" {
  run voice_js '
for (const verb of ["start", "stop"]) console.log(JSON.stringify(V.listenCall(verb, { cwd: "/ws" }, "/x/loh")));'
  [ "${lines[0]}" = '{"cmd":"/x/loh","args":["listen","start"],"options":{"cwd":"/ws","timeout":10000}}' ]
  [ "${lines[1]}" = '{"cmd":"/x/loh","args":["listen","stop"],"options":{"cwd":"/ws","timeout":120000}}' ]
}

@test "mic: the box takes the keyboard when the words land, but not from a terminal Matt has moved to" {
  run panel_js "$MIC_JS"'
let focused = 0; input.focus = () => { focused++; };
const say = async () => { mic(); const n = calls().length; calls()[n - 1].resolve(ok); await settle(); mic(); calls()[n].resolve({ code: 0, stdout: "hi", stderr: "" }); await settle(); };
await say();
const here = focused;
panel.host.keyboardElsewhere = () => true;
await say();
console.log(here, focused, input.text);'
  [ "$output" = "1 1 hi hi" ]
}

@test "speaking: the line goes under the newest reply of the one being read, in that agent's chat only" {
  run panel_js '
const turns = [{ m: { role: "assistant", text: "one" }, key: "a" }, { m: { role: "assistant", text: "two" }, key: "b" }, { m: { role: "user", text: "more" }, key: "c" }];
const at = () => panel.speakingRow(turns);
const out = [at()];
panel.host.speaking = () => "Scofield"; out.push(at());
panel.host.speaking = () => "maya"; out.push(at());
panel.host.speaking = () => "scofield"; out.push(panel.speakingRow([turns[2]]));
console.log(JSON.stringify(out));'
  [ "$output" = '[-1,1,-1,-1]' ]
}

@test "speaking: the log follows to the line when it appears, as it does for a new reply" {
  run panel_js '
panel.turns = [{ role: "assistant", text: "hello", ts: "" }];
const theme = new Proxy({}, { get: () => "#808080" });
const draw = () => { globalThis.SCROLLS = []; click((cx) => panel.render(theme, {}, cx)); return globalThis.SCROLLS.length; };
const out = [draw(), draw()];
panel.host.speaking = () => "scofield"; out.push(draw(), draw());
panel.host.speaking = () => ""; out.push(draw());
console.log(out.join(" "));'
  [ "$output" = "1 0 1 0 1" ]
}

# ---------- the countdown after a voice message lands (ticket #187) ----------

# `speak(words)` records and transcribes, and the words land. `second(ms)` runs the clock on a second at a time.
# `maya` is another agent, and `choose(a)` opens that agent's chat. `sent()` lists the `loh tell` calls.
COUNT_JS="$MIC_JS"'
const speak = async (words = "ship it") => { mic(); let n = calls().length; calls()[n - 1].resolve(ok); await settle(); mic(); calls()[n].resolve({ code: 0, stdout: words, stderr: "" }); await settle(); };
const second = async (s = 1) => { for (let i = 0; i < s; i++) await tick(1000); };
const maya = { address: "t2", name: "Maya", rawName: "maya", status: "idle", cwd: "/ws" };
const choose = (a) => click((cx) => panel.select(a, cx));
const sent = () => argv().filter((c) => c.startsWith("tell "));
const theme = new Proxy({}, { get: () => "#808080" });
const face = () => V.micFace(panel.mic, { now: Date.now(), address: panel.address, landed: panel.landed === panel.address, capped: panel.landedCapped, countdown: panel.countdown });
const V = await import("./voice.mjs");
'

@test "countdown: the line reads 3, 2, 1 s with Cancel, and at 0 the message goes out as Send would send it" {
  run panel_js "$COUNT_JS"'
await speak();
const seen = [];
const look = () => { const f = face(); seen.push([f.hint, !!f.cancel, sent().length]); };
look(); await second(); look(); await second(); look();
await tick(999); look();
await tick(1);
look();
console.log(JSON.stringify(seen));
console.log(JSON.stringify([sent(), input.text, panel.pending.map((p) => p.text), panel.sending]));
calls().at(-1).resolve(ok); await settle(); await second(5);
console.log(JSON.stringify([sent().length, panel.error, (globalThis.TIMERS || []).length, taskErrors, deadUses]));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = '[["Sending in 3 s",true,0],["Sending in 2 s",true,0],["Sending in 1 s",true,0],["Sending in 1 s",true,0],["Enter sends · Ctrl+Enter adds a line",false,1]]' ]
  [ "${lines[1]}" = '[["tell scofield ship it"],"",["ship it"],true]' ]
  [ "${lines[2]}" = '[1,"",0,[],[]]' ]
}

@test "countdown: each second asks for a render, and one one-shot timer at a time runs it" {
  run panel_js "$COUNT_JS"'
await speak();
await second(); // the recording clock left its last timer behind: it runs once more and does nothing
const waiting = () => (globalThis.TIMERS || []).map((t) => t.ms);
const out = [waiting()];
let n = globalThis.NOTIFIES; await second(); out.push(globalThis.NOTIFIES > n, waiting());
console.log(JSON.stringify(out));'
  [ "$output" = '[[1000],true,[1000]]' ]
}

@test "countdown: the panel draws the line with a Cancel link, also over the notice of a blocked agent" {
  run panel_js "$COUNT_JS"'
await speak();
const draw = () => { globalThis.ON = {}; click((cx) => panel.render(theme, {}, cx)); return !!globalThis.ON["panel-send-cancel:on_click"]; };
const out = [draw()];
panel.agent = { ...agent, status: "blocked" }; out.push(draw());
click((cx) => globalThis.ON["panel-send-cancel:on_click"]({}, cx));
out.push(draw());
console.log(JSON.stringify(out));'
  [ "$status" -eq 0 ]
  [ "$output" = '[true,true,false]' ]
}

@test "countdown: Cancel stops it, nothing is sent and the words stay in the box" {
  run panel_js "$COUNT_JS"'
await speak(); await second();
click((cx) => panel.render(theme, {}, cx));
click((cx) => globalThis.ON["panel-send-cancel:on_click"]({}, cx));
await second(5);
console.log(JSON.stringify([sent(), input.text, face().hint, taskErrors, deadUses]));'
  [ "$status" -eq 0 ]
  [ "$output" = '[[],"ship it","Check it, then Enter to send",[],[]]' ]
}

# `press(id, button)` presses the mouse on the element with that id in a fresh render, as herdr delivers it: the press
# goes to that element and then to each parent, and a left press that is released there is a click, in the same order.
PRESS_JS="$COUNT_JS"'
const pathTo = (n, id) => { if (n.id === id) return [n]; for (const k of n.kids) { const p = k && k.node && pathTo(k.node, id); if (p) return [...p, n]; } return null; };
const press = (id, button = "left") => {
  let root; click((cx) => { root = panel.render(theme, {}, cx); });
  const path = pathTo(root.node, id);
  if (!path) throw new Error("nothing drawn with the id " + id);
  for (const pick of [(n) => n.down[button], (n) => button === "left" && n.click]) {
    let stopped = false;
    for (const n of path) {
      const h = pick(n);
      if (h && !stopped) click((cx) => { cx.stop_propagation = () => { stopped = true; }; h({ button, local_position: { x: 5, y: 5 } }, cx); });
    }
  }
};
'

@test "countdown: a click in the message box stops it: nothing is sent at 0, and the words stay to be checked" {
  run panel_js "$PRESS_JS"'
await speak(); await second();
const n = globalThis.NOTIFIES;
press("textarea");
const redrawn = globalThis.NOTIFIES > n;
await second(5);
console.log(JSON.stringify([redrawn, panel.countdown, sent(), input.text, face().hint, !!face().cancel, taskErrors, deadUses]));'
  [ "$status" -eq 0 ]
  [ "$output" = '[true,null,[],"ship it","Check it, then Enter to send",false,[],[]]' ]
}

@test "countdown: a right click in the message box stops it too, and opens the box's menu" {
  run panel_js "$PRESS_JS"'
await speak(); await second();
press("textarea", "right");
const menu = panel.menu && panel.menu.kind;
await second(5);
console.log(JSON.stringify([menu, sent(), input.text, face().hint, taskErrors, deadUses]));'
  [ "$status" -eq 0 ]
  [ "$output" = '["box",[],"ship it","Check it, then Enter to send",[],[]]' ]
}

@test "countdown: a click in the log or on the tabs leaves it running, and it sends at 0" {
  run panel_js "$PRESS_JS"'
panel.turns = [{ role: "assistant", text: "Hello", ts: "" }];
await speak();
const hints = [];
for (const [id, button] of [["panel-log", "left"], ["panel-log-end", "left"], ["panel-log-end", "right"], ["tab-activity", "left"], ["panel-activity", "left"], ["tab-chat", "left"]]) {
  press(id, button); hints.push(face().hint);
}
await second(3);
console.log(JSON.stringify([[...new Set(hints)], sent(), taskErrors, deadUses]));'
  [ "$status" -eq 0 ]
  [ "$output" = '[["Sending in 3 s"],["tell scofield ship it"],[],[]]' ]
}

@test "countdown: typing in the box stops it for good, even when the text is put back as it was" {
  run panel_js "$COUNT_JS"'
await speak();
click((cx) => input.handlers.change({}, cx));
const unchanged = !!panel.countdown;
input.text = "ship it!"; click((cx) => input.handlers.change({}, cx));
input.text = "ship it"; click((cx) => input.handlers.change({}, cx));
await second(5);
console.log(JSON.stringify([unchanged, panel.countdown, sent(), input.text]));'
  [ "$output" = '[true,null,[],"ship it"]' ]
}

@test "countdown: an edit that raised no change event is still never sent" {
  run panel_js "$COUNT_JS"'
await speak();
const ran = !!panel.countdown;
input.text = "ship it not";
await second(5);
console.log(JSON.stringify([ran, sent(), input.text, panel.countdown]));'
  [ "$output" = '[true,[],"ship it not",null]' ]
}

@test "countdown: switching to another agent's chat stops it, and nothing is sent, also after switching back" {
  run panel_js "$COUNT_JS"'
await speak();
choose(agent);
const same = !!panel.countdown;
choose(maya);
await second(2); choose(agent); await second(5);
console.log(JSON.stringify([same, sent(), input.text]));'
  [ "$output" = '[true,[],"ship it"]' ]
}

@test "countdown: closing the panel stops it, and nothing is sent" {
  run panel_js "$COUNT_JS"'
await speak();
const ran = !!panel.countdown;
click((cx) => panel.close(cx));
await second(5);
console.log(JSON.stringify([ran, sent(), input.text, panel.countdown]));'
  [ "$output" = '[true,[],"ship it",null]' ]
}

@test "countdown: a new recording stops it, and nothing is sent; a mic click that starts nothing leaves it" {
  run panel_js "$COUNT_JS"'
await speak();
panel.host.busy = () => true; mic();
const left = !!panel.countdown;
panel.host.busy = () => false; mic();
const n = calls().length; calls()[n - 1].resolve(ok); await settle();
await second(5);
console.log(JSON.stringify([left, panel.countdown, panel.mic.phase, sent(), input.text]));'
  [ "$output" = '[true,null,"listening",[],"ship it"]' ]
}

@test "countdown: pressing Send or Enter during it sends once" {
  run panel_js "$COUNT_JS"'
await speak("one");
click((cx) => panel.send(cx));
calls().at(-1).resolve(ok); await settle(); await second(5);
await speak("two");
input.text = "two\n"; click((cx) => input.handlers.change({}, cx));
click((cx) => panel.submitted({}, input, cx));
calls().at(-1).resolve(ok); await settle(); await second(5);
console.log(JSON.stringify([sent(), panel.countdown]));'
  [ "$output" = '[["tell scofield one","tell scofield two"],null]' ]
}

@test "countdown: the Terminal and Full terminal buttons hide the box, so they stop it" {
  run panel_js "$COUNT_JS"'
panel.host.terminal = () => {}; panel.host.fullTerminal = () => {};
const ran = [];
for (const [id, status] of [["panel-terminal", "idle"], ["panel-full-terminal", "idle"], ["panel-notice-terminal", "blocked"]]) {
  panel.agent = agent; input.text = ""; await speak(); ran.push(!!panel.countdown);
  panel.agent = { ...agent, status };
  globalThis.ON = {}; click((cx) => panel.render(theme, {}, cx));
  click((cx) => globalThis.ON[`${id}:on_click`]({}, cx));
  panel.agent = agent;
  await second(5);
}
console.log(JSON.stringify([ran, sent(), panel.countdown]));'
  [ "$status" -eq 0 ]
  [ "$output" = '[[true,true,true],[],null]' ]
}

@test "countdown: words that land after the panel was closed or a terminal opened never start one, even once reopened" {
  run panel_js "$COUNT_JS"'
const run1 = async (hide) => {
  input.text = ""; mic(); let n = calls().length; calls()[n - 1].resolve(ok); await settle();
  mic(); hide(); choose(agent);
  const hint = face().hint;
  calls()[n].resolve({ code: 0, stdout: "kept", stderr: "" }); await settle(); await second(5);
  return [hint, panel.countdown, input.text];
};
const out = [await run1(() => click((cx) => panel.close(cx)))];
panel.host.terminal = () => {};
out.push(await run1(() => { globalThis.ON = {}; click((cx) => panel.render(theme, {}, cx)); click((cx) => globalThis.ON["panel-terminal:on_click"]({}, cx)); }));
console.log(JSON.stringify([out, sent()]));'
  [ "$status" -eq 0 ]
  [ "$output" = '[[["Your words go into the box to check before sending",null,"kept"],["Your words go into the box to check before sending",null,"kept"]],[]]' ]
}

@test "countdown: an agent that leaves the crew is sent nothing" {
  run panel_js "$COUNT_JS"'
await speak();
const ran = !!panel.countdown;
click((cx) => { const n = cx.notify; cx.notify = () => { throw new Error("notify during render"); }; try { panel.sync([maya], cx); } finally { cx.notify = n; } });
await second(5);
console.log(JSON.stringify([ran, sent(), panel.countdown]));'
  [ "$status" -eq 0 ]
  [ "$output" = '[true,[],null]' ]
}

@test "countdown: a recording stopped because its agent left starts none" {
  run panel_js "$COUNT_JS"'
mic(); calls()[0].resolve(ok); await settle();
click((cx) => panel.sync([], cx)); await flush();
calls().filter((c) => c.a[1] === "stop")[0].resolve({ code: 0, stdout: "late", stderr: "" }); await settle(); await second(5);
console.log(JSON.stringify([sent(), panel.countdown]));'
  [ "$output" = '[[],null]' ]
}

@test "countdown: no voice error starts one" {
  run panel_js "$COUNT_JS"'
input.text = "draft";
const out = [];
mic(); calls()[0].resolve({ code: 1, stdout: "", stderr: "no-mic\n" }); await settle(); out.push(panel.countdown || null);
for (const r of [{ code: 1, stdout: "", stderr: "nothing-heard\n" }, { code: 1, stdout: "", stderr: "no-engine\n" }, { code: 1, stdout: "", stderr: "not-listening\n" }, { code: 0, stdout: "  \n", stderr: "" }]) {
  mic(); const n = calls().length; calls()[n - 1].resolve(ok); await settle(); mic(); calls()[n].resolve(r); await settle(); out.push(panel.countdown || null);
}
await second(5);
console.log(JSON.stringify([out, sent(), input.text]));'
  [ "$output" = '[[null,null,null,null,null],[],"draft"]' ]
}

@test "countdown: a switch while recording or transcribing means none: the words stay in the starting box, also after switching back" {
  run panel_js "$COUNT_JS"'
// One recording in the chat of Scofield, with the switch made while listening or while transcribing, and back before or after the words land.
const run1 = async (when, backFirst) => {
  choose(agent); input.text = ""; mic(); let n = calls().length; calls()[n - 1].resolve(ok); await settle();
  if (when === "listening") choose(maya);
  mic(); if (when === "transcribing") choose(maya);
  const away = face().hint;
  if (backFirst) choose(agent);
  calls()[n].resolve({ code: 0, stdout: "for Scofield", stderr: "" }); await settle();
  const started = panel.countdown;
  await second(5); choose(agent); await second(5);
  return [away, started, input.text, panel.inputs.get("t2").text];
};
for (const when of ["listening", "transcribing"]) for (const backFirst of [false, true]) console.log(JSON.stringify(await run1(when, backFirst)));
console.log(JSON.stringify(sent()));'
  [ "$status" -eq 0 ]
  for i in 0 1 2 3; do [ "${lines[$i]}" = "[\"Your words go into Scofield's box to check before sending\",null,\"for Scofield\",\"\"]" ]; done
  [ "${lines[4]}" = '[]' ]
}

@test "countdown: words recorded in another chat go to the agent they were recorded for when Send is pressed there" {
  run panel_js "$COUNT_JS"'
mic(); calls()[0].resolve(ok); await settle();
choose(maya);
mic(); calls()[1].resolve({ code: 0, stdout: "for Scofield", stderr: "" }); await settle(); await second(5);
click((cx) => panel.send(cx));
const underMaya = sent();
choose(agent); click((cx) => panel.send(cx));
console.log(JSON.stringify([underMaya, sent()]));'
  [ "$output" = '[[],["tell scofield for Scofield"]]' ]
}

@test "countdown: a second recording cancels it, appends its words, and counts down again over the whole box" {
  run panel_js "$COUNT_JS"'
await speak("first part"); await second(2);
mic();
const cancelled = panel.countdown;
let n = calls().length; calls()[n - 1].resolve(ok); await settle();
await second(5);
const during = sent();
mic(); calls()[n].resolve({ code: 0, stdout: "second part", stderr: "" }); await settle();
console.log(JSON.stringify([cancelled, during, input.text, face().hint]));
await second(3);
console.log(JSON.stringify(sent()));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = '[null,[],"first part second part","Sending in 3 s"]' ]
  [ "${lines[1]}" = '["tell scofield first part second part"]' ]
}

@test "countdown: an agent now waiting on a dialog is not sent to at 0, and the line says why" {
  run panel_js "$COUNT_JS"'
await speak();
panel.fetching = true; // sync would fetch the shown log, which nothing here answers
click((cx) => panel.sync([{ ...agent, status: "blocked", kind: "permission" }], cx));
await second(3); await settle();
console.log(JSON.stringify([sent(), input.text]));
console.log(panel.error);'
  [ "${lines[0]}" = '[[],"ship it"]' ]
  [[ "${lines[1]}" == "Scofield is waiting on a permission dialog."* ]]
}

@test "countdown: words from a recording that the 1:00 limit stopped are held, and the line says it stopped at 1:00" {
  run panel_js "$COUNT_JS"'
mic(); calls()[0].resolve(ok); await settle();
await tick(60000);
const during = face().hint;
calls()[1].resolve({ code: 0, stdout: "a long one", stderr: "" }); await settle();
const landed = [panel.countdown, face().hint, !!face().cancel];
await second(5);
console.log(JSON.stringify([argv(), during, landed, input.text]));
// Recording again adds to the held words, and that recording, stopped by a click, counts down over the whole box.
await speak("and more");
const again = face().hint;
await second(3);
console.log(JSON.stringify([again, sent()]));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = '[["listen start","listen stop"],"Your words go into the box to check before sending",[null,"Stopped at 1:00 · Enter to send, or record more",false],"a long one"]' ]
  [ "${lines[1]}" = '["Sending in 3 s",["tell scofield a long one and more"]]' ]
}

@test "countdown: a click on stop that comes at or after 1:00 is held too, and one just before it counts down" {
  run panel_js "$COUNT_JS"'
const stopAt = async (ms) => {
  input.text = ""; mic(); let n = calls().length; calls()[n - 1].resolve(ok); await settle();
  clock += ms; mic(); calls()[n].resolve({ code: 0, stdout: "words", stderr: "" }); await settle();
  return [!!panel.countdown, face().hint];
};
console.log(JSON.stringify([await stopAt(60000), await stopAt(59999)]));'
  [ "$output" = '[[false,"Stopped at 1:00 · Enter to send, or record more"],[true,"Sending in 3 s"]]' ]
}

@test "countdown: the held words of a 1:00 stop lose the line once edited or sent" {
  run panel_js "$COUNT_JS"'
const capped = async () => { mic(); let n = calls().length; calls()[n - 1].resolve(ok); await settle(); await tick(60000); calls()[n].resolve({ code: 0, stdout: "long", stderr: "" }); await settle(); };
await capped();
input.text = "long!"; click((cx) => input.handlers.change({}, cx));
const edited = face().hint;
input.text = ""; await capped();
click((cx) => panel.send(cx));
console.log(JSON.stringify([edited, face().hint, sent()]));'
  [ "$output" = '["Enter sends · Ctrl+Enter adds a line","Enter sends · Ctrl+Enter adds a line",["tell scofield long"]]' ]
}

@test "countdown: at 0 nothing is sent if the chat on screen is not the one the words landed in" {
  run panel_js "$COUNT_JS"'
await speak();
const ran = !!panel.countdown;
choose(maya); const countdown = panel.countdown;
choose(agent); await speak("again");
// No path does this today, so it is forced: the shown chat changes with the countdown left running.
panel.inputs.get("t2").text = "a draft for Maya";
panel.address = "t2"; panel.agent = maya;
await second(5);
console.log(JSON.stringify([ran, countdown, sent()]));'
  [ "$output" = '[true,null,[]]' ]
}

@test "countdown: typed messages start none" {
  run panel_js "$COUNT_JS"'
input.text = "typed"; click((cx) => input.handlers.change({}, cx));
console.log(JSON.stringify([panel.countdown || null, (globalThis.TIMERS || []).length, face().hint]));'
  [ "$output" = '[null,0,"Enter sends · Ctrl+Enter adds a line"]' ]
}

# ---------- remembering each agent's conversation (ticket #188) ----------

# `go(a)` opens an agent's chat, `shows()` is every string the drawn panel holds, `reply(i, turns)` answers the i-th
# `loh transcript` call, and `agentN(n)` makes another agent.
KEEP_JS='
const th = '"$THEME"';
const go = (a) => click((cx) => panel.select(a, cx));
const agentN = (n) => ({ address: "t" + n, name: "Agent" + n, rawName: "agent" + n, status: "idle", cwd: "/ws" });
const strings = (n, out = []) => { for (const k of (n && n.node ? n.node.kids : [])) { if (typeof k === "string") out.push(k); else strings(k, out); } return out; };
const shows = () => { let root; click((cx) => { root = panel.render(th, {}, cx); }); return strings(root); };
const loading = () => shows().some((s) => s.startsWith("Loading the conversation"));
const sync = (crew) => click((cx) => panel.sync(crew, cx));
const reply = async (i, texts) => { calls()[i].resolve({ code: 0, stdout: JSON.stringify(texts.map((t) => ({ role: "assistant", text: t, ts: "" }))), stderr: "" }); await settle(); };
'

@test "keep: switching back to a visited agent shows its messages at once, with no Loading, and the fresh copy replaces them" {
  run panel_js "$KEEP_JS"'
sync([agent]); await reply(0, ["one"]);
go(agentN(2)); const first = loading();
go(agent); const back = [panel.turns.map((m) => m.text), loading()];
sync([agent]);
await reply(calls().length - 1, ["one", "two"]);
console.log(JSON.stringify([first, back, panel.turns.map((m) => m.text), loading(), taskErrors, deadUses]));'
  [ "$status" -eq 0 ]
  [ "$output" = '[true,[["one"],false],["one","two"],false,[],[]]' ]
}

@test "keep: a visited agent with no messages does not show Loading on the way back" {
  run panel_js "$KEEP_JS"'
sync([agent]); await reply(0, []);
go(agentN(2)); go(agent);
console.log(loading());'
  [ "$output" = "false" ]
}

@test "keep: an agent whose terminal ended loses its copy, and a return starts from Loading" {
  run panel_js "$KEEP_JS"'
const two = agentN(2);
sync([agent]); await reply(0, ["one"]);
go(two); sync([two]);
console.log(panel.kept.has("t1"));
go(agent); console.log(panel.turns.length, loading());'
  [ "${lines[0]}" = "false" ]
  [ "${lines[1]}" = "0 true" ]
}

@test "keep: at most the 10 most recent agents are remembered" {
  run panel_js "$KEEP_JS"'
const all = Array.from({ length: 14 }, (_, i) => agentN(i + 1));
sync(all); await reply(0, ["x"]);
for (let n = 2; n <= 14; n++) { go(all[n - 1]); sync(all); await reply(n - 1, ["x"]); }
console.log(panel.kept.size, panel.kept.has("t1"), panel.kept.has("t3"), panel.kept.has("t4"), panel.kept.has("t13"), panel.kept.has("t14"));'
  [ "$output" = "10 false false true true false" ]
}

@test "keep: a message being sent stays with its agent, and its failure does not show on the agent now on screen" {
  run panel_js "$KEEP_JS"'
input.text = "Hey";
click((cx) => panel.send(cx));
go(agentN(2));
const other = [panel.pending.length, panel.error];
calls()[0].resolve({ code: 9, stdout: "", stderr: "loh: scofield is blocked on a dialog\n" });
await settle();
const mid = [panel.pending.length, panel.error, panel.notSent];
go(agent);
console.log(JSON.stringify([other, mid, panel.pending.length, panel.error, panel.notSent, input.text]));'
  [ "$output" = '[[0,""],[0,"",false],0,"scofield is blocked on a dialog",true,"Hey"]' ]
}

# ---------- the ear after a spoken message (ticket #218) ----------

@test "ear: the ping's 'listening <name> sent|failed' is an outcome, and never a listening or thinking mark" {
  run voice_js 'console.log(JSON.stringify([
  V.wakeMarks("listening amy\nthinking sucre"),
  V.wakeMarks("listening Amy sent\nthinking sucre"),
  V.wakeMarks("listening yoda failed"),
  V.wakeMarks("listening amy later"),
]));'
  [ "$status" -eq 0 ]
  [ "$output" = '[{"listening":"amy","outcome":null,"thinking":["sucre"]},{"listening":"","outcome":{"name":"amy","kind":"sent"},"thinking":["sucre"]},{"listening":"","outcome":{"name":"yoda","kind":"failed"},"thinking":[]},{"listening":"","outcome":null,"thinking":[]}]' ]
}

@test "ear: green for 1 s after a send, then thinking; red for 2 s after a failure, then nothing; once per outcome" {
  run voice_js '
const sent = V.wakeMarks("listening amy sent\nthinking amy"), failed = V.wakeMarks("listening yoda failed");
const none = V.wakeMarks("thinking amy");
const show = (name, marks, st, now) => V.markOf(name, marks, "", st.held && now < st.held.until ? st.held : null) || "-";
let st = { seen: "", held: null };
const out = [];
st = V.outcomeHold(sent, st, 10000);
out.push(show("amy", sent, st, 10000), show("amy", sent, st, 10999), show("amy", none, st, 11000));
// The next ping still says it: not shown again.
st = V.outcomeHold(sent, st, 12000);
out.push(show("amy", sent, st, 12000));
st = V.outcomeHold(failed, { seen: "", held: null }, 20000);
out.push(show("yoda", failed, st, 20000), show("yoda", failed, st, 21999), show("yoda", V.wakeMarks(""), st, 22000));
// Listening again wins over a tint still held; a new outcome after a gap is shown again.
st = V.outcomeHold(failed, { seen: "", held: null }, 30000);
out.push(V.markOf("yoda", V.wakeMarks("listening yoda"), "", st.held));
st = V.outcomeHold(V.wakeMarks(""), st, 30500);
st = V.outcomeHold(sent, st, 31000);
out.push(show("amy", sent, st, 31000));
console.log(out.join(" "));'
  [ "$status" -eq 0 ]
  [ "$output" = "sent sent thinking thinking failed failed - listening sent" ]
}

@test "ear: in a conversation ('conversation <name>') the marks follow what happens: listening > speaking > thinking > the open conversation" {
  run voice_js '
const open = V.wakeMarks("conversation Amy"), works = V.wakeMarks("conversation amy\nthinking amy");
const heard = V.wakeMarks("listening amy\nconversation amy\nthinking amy"), held = { name: "amy", kind: "sent", until: 1 };
console.log([
  V.markOf("amy", open, ""),            // waiting for Matt
  V.markOf("amy", works, ""),           // working on his message
  V.markOf("amy", works, "amy"),        // the reply is read, the thinking mark not yet down
  V.markOf("amy", open, "Amy"),         // the reply is read
  V.markOf("amy", heard, "amy"),        // Matt is being heard
  V.markOf("amy", works, "", held),     // the tint of the send
  V.markOf("amy", V.wakeMarks("listening scofield\nconversation amy"), ""),
  V.markOf("scofield", open, "") || "-",
].join(" "));'
  [ "$status" -eq 0 ]
  [ "$output" = "listening thinking speaking speaking listening sent listening -" ]
}

# The whole log was drawn on every redraw of the office, and 40 turns took most of herdr's deadline for it (#229).

# long_log: JS for a theme `th`, `draw()` and a log of 40 turns, "t0" to "t39", each its own row.
long_log='
const th = { foreground: "#fff", muted: "#999", border: "#333", canvas: "#000", chrome: "#111", raised: "#222", surface: "#111", accent: "#06f", hover: "#222", blocked: "#f90", working: "#0f0", done: "#09f", idle: "#888" };
const turn = (i) => ({ role: i % 2 ? "assistant" : "user", text: "t" + i, ts: new Date(Date.UTC(2026, 10, 15, 10, i)).toISOString() });
const draw = () => { globalThis.ON = {}; globalThis.VIEWS = []; click((cx) => panel.render(th, {}, cx)); return globalThis.VIEWS.map((v) => v[1]); };
panel.turns = Array.from({ length: 40 }, (_, i) => turn(i));'

@test "a long log draws its newest 16 turns, and 'Show earlier' draws 16 more each press until all are there" {
  run panel_js "$long_log"'
let seen = draw();
console.log(seen.length, seen[0], seen.at(-1), !!globalThis.ON["panel-earlier:on_click"]);
const scrolls = globalThis.SCROLLS.length;
click((cx) => globalThis.ON["panel-earlier:on_click"]({}, cx));
seen = draw();
console.log(seen.length, seen[0], globalThis.SCROLLS.length - scrolls);
click((cx) => globalThis.ON["panel-earlier:on_click"]({}, cx));
seen = draw();
console.log(seen.length, seen[0], !!globalThis.ON["panel-earlier:on_click"]);'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "16 t24 t39 true" ]
  [ "${lines[1]}" = "32 t8 0" ] # and the log does not jump back to its end
  [ "${lines[2]}" = "40 t0 false" ]
}

@test "another agent's chat, and a return to this one, start at the newest 16 again" {
  run panel_js "$long_log"'
panel.loaded = true;
draw();
click((cx) => globalThis.ON["panel-earlier:on_click"]({}, cx));
click((cx) => panel.select({ address: "t2", name: "Amy", rawName: "amy", status: "idle", cwd: "/ws" }, cx));
click((cx) => panel.select(agent, cx));
console.log(draw().length);'
  [ "$status" -eq 0 ]
  [ "$output" = "16" ]
}

@test "a log of 16 turns or fewer has no 'Show earlier'" {
  run panel_js "$long_log"'
panel.turns = panel.turns.slice(-16);
console.log(draw().length, !!globalThis.ON["panel-earlier:on_click"]);'
  [ "$status" -eq 0 ]
  [ "$output" = "16 false" ]
}

# Building the log's rows is most of what the panel costs, so the log is a view of its own: herdr draws it again only
# when told to, and the office tells it only when something the log shows has changed.
LOG_VIEW_JS='
globalThis.RETAINED = true;
let th = '"$THEME"';
let speaking = "", person = "Matt", width = 360;
const p = made({ loh: () => "loh", speaking: () => speaking, person: () => person, width: () => width });
click((cx) => p.select(agent, cx));
p.loaded = true;
p.turns = [{ role: "user", id: "u0", text: "Hi", ts: "" }, { role: "assistant", id: "a0", text: "Hello", ts: "" }];
const draw = () => click((cx) => p.render(th, {}, cx));
// The tasks the office set to repaint the log, run as herdr runs them once the render is over, and then the frame
// that follows: the log alone, if it was told to draw.
const run1 = () => { const due = (globalThis.LOG_TIMERS || []).splice(0); for (const t of due) t.fn(initcx); if (p.logView.dirty) p.logView.paint(); return due.length; };
draw(); draw(); run1(); draw();
const paints = () => p.logView.paints;
'

@test "log view: an office render leaves the chat log as it is while nothing it shows has changed" {
  run panel_js "$LOG_VIEW_JS"'
const before = paints();
draw(); draw(); draw();
console.log(run1(), paints() - before);'
  [ "$status" -eq 0 ]
  [ "$output" = "0 0" ]
}

@test "log view: each thing the log shows repaints it once when it changes" {
  run panel_js "$LOG_VIEW_JS"'
const changes = {
  turns: () => { p.turns = p.turns.concat({ role: "assistant", id: "a1", text: "More", ts: "" }); },
  sent: () => { p.pending.push({ text: "mine" }); },
  unsure: () => { p.pending[0].unsure = true; },
  reaction: () => { p.owner = [{ id: "a0", emoji: "x" }]; },
  theirs: () => { p.agentR = []; },
  photos: () => { p.photos = new Map(); },
  emoji: () => { p.emojiSrcs = new Map(); },
  hover: () => { p.hover = "m-a0"; },
  copied: () => { p.copied = "m-a0"; },
  code: () => { p.codeHover = "code-a0-1"; },
  earlier: () => { p.logRows += 16; },
  loading: () => { p.loaded = false; },
  theme: () => { th = { ...th, canvas: "#123456" }; },
  speaking: () => { speaking = "scofield"; },
  owner: () => { person = "Sam"; },
  narrow: () => { width = 300; },
  tabbed: () => { p.logEnd = null; },
  renamed: () => { click((cx) => p.sync([{ ...agent, name: "michael" }], cx)); },
};
const wrong = [];
for (const [what, change] of Object.entries(changes)) {
  const before = paints();
  change(); draw();
  const asked = run1(); draw(); draw();
  const again = run1();
  if (asked !== 1 || again !== 0 || paints() - before !== 1) wrong.push(`${what}:${asked}/${again}/${paints() - before}`);
}
console.log(wrong.join(" ") || "all");'
  [ "$status" -eq 0 ]
  [ "$output" = "all" ]
}

@test "log view: the log shown is the one for the agent selected, after a repaint" {
  run panel_js "$LOG_VIEW_JS"'
globalThis.VIEWS = [];
click((cx) => p.select({ ...agent, address: "t2", name: "amy", rawName: "amy" }, cx));
p.turns = [{ role: "assistant", id: "b0", text: "From Amy", ts: "" }];
draw(); run1(); draw();
console.log(globalThis.VIEWS.map((v) => v[1]).join("|"));'
  [ "$status" -eq 0 ]
  [ "$output" = "From Amy" ]
}

@test "log view: Stop on the Speaking line, and a row's Copy after Copy all, repaint the office too" {
  run panel_js "$LOG_VIEW_JS"'
const stopped = [];
p.host.stopSpeaking = (cx) => { stopped.push(cx === initcx); };
speaking = "scofield";
globalThis.ON = {}; draw(); run1(); draw();
click((cx) => globalThis.ON["panel-speak-stop:on_click"]({}, cx));
click((cx) => p.copy("all", "x", cx));
globalThis.REPAINTS = [];
click((cx) => p.copy("m-a0", "y", cx));
console.log(stopped.join(), globalThis.REPAINTS.join());'
  [ "$status" -eq 0 ]
  [ "$output" = "true office" ]
}

# --- photos and videos (#250) -------------------------------------------------
# The tray, the paperclip, drop and the log's pictures. loh is not run: a test answers each `loh upload` itself.
ATT_JS='
const th = '"$THEME"';
let root;
const draw = () => { globalThis.ON = {}; globalThis.VIEWS = []; globalThis.IMAGES = []; click((cx) => { root = panel.render(th, {}, cx); }); return root; };
const nodes = (n, out = []) => { if (n && n.node) { out.push(n.node); for (const k of n.node.kids) nodes(k, out); } return out; };
const find = (id) => nodes(draw()).find((n) => n.id === id);
const ids = (re) => nodes(draw()).map((n) => n.id).filter((id) => re.test(id));
const strings = (n, out = []) => { for (const k of (n && n.node ? n.node.kids : [])) { if (typeof k === "string") out.push(k); else strings(k, out); } return out; };
const shows = () => strings(draw());
const shown = (re) => shows().filter((s) => re.test(s));
const tick = () => new Promise((r) => setTimeout(r, 20));
const press = async (id) => { draw(); click((cx) => globalThis.ON[id + ":on_click"]({ }, { ...cx, stop_propagation() {}, notify: cx.notify, spawn: cx.spawn, timer: cx.timer })); await tick(); };
const drop = async (...paths) => { draw(); click((cx) => globalThis.ON["panel-composer:on_drop"]({ paths }, cx)); await tick(); };
const tiles = () => ids(/^tray-\d+$/);
const ran = () => (globalThis.CALLS || []).map((c) => c.a.join(" "));
const U = "/ws/.loh/uploads/2026-12-07";
const upload = (name, more = {}) => ({ path: `${U}/153012-${name}`, name, kind: /\.(mp4|mov|webm)$/.test(name) ? "video" : "photo", secs: null, frames: [], ffmpeg: true, ...more });
const video = (name = "walkthrough.mp4") => upload(name, { secs: 42, frames: [1, 2, 3, 4].map((i) => `${U}/153012-${name.split(".")[0]}-f${i}.jpg`) });
// Answer the oldest `loh upload add` still waiting.
let answered = 0;
const adds = () => globalThis.CALLS.filter((c) => c.a[0] === "upload" && c.a[1] === "add");
const answer = async (u) => { const c = adds()[answered++]; c.resolve(u.code ? u : { code: 0, stdout: JSON.stringify(u), stderr: "" }); await tick(); };
const tells = () => globalThis.CALLS.filter((c) => c.a[0] === "tell");
'

@test "attach: the paperclip picks files, they are copied one at a time, and Send waits for them" {
  run panel_js "$ATT_JS"'
console.log(find("panel-attach").tip);
await press("panel-attach");
console.log(JSON.stringify(globalThis.PICKS[0].o));
globalThis.PICKS[0].resolve(["/home/m/kitchen.jpg", "/home/m/walkthrough.mp4"]);
await tick();
console.log(JSON.stringify([ran(), adds()[0].c, tiles().length]));
await answer(upload("kitchen.jpg"));
console.log(JSON.stringify([ran().length, shown(/Making frames/)]));
input.text = "look";
click((cx) => panel.send(cx));
click((cx) => input.handlers.submit({}, cx));
console.log(JSON.stringify([tells().length, panel.error]));
await answer(video());
console.log(JSON.stringify([tiles().length, shown(/Making frames/), shown(/^▶/)]));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "Attach photos or videos" ]
  [ "${lines[1]}" = '{"prompt":"Attach photos or videos","multiple":true}' ]
  [ "${lines[2]}" = '[["upload add /home/m/kitchen.jpg"],"loh",2]' ]
  [ "${lines[3]}" = '[2,["Making frames from walkthrough.mp4…"]]' ]
  [ "${lines[4]}" = '[0,"Enter did not send: a file is still being prepared."]' ]
  [ "${lines[5]}" = '[2,[],["▶ 0:42"]]' ]
}

@test "attach: Send passes the uploads to loh tell, empties the tray and shows the message at once" {
  run panel_js "$ATT_JS"'
await drop("/home/m/kitchen.jpg", "/home/m/walkthrough.mp4");
await answer(upload("kitchen.jpg")); await answer(video());
input.text = "look";
click((cx) => panel.send(cx));
await tick();
console.log(JSON.stringify(tells()[0].a));
console.log(JSON.stringify([tiles().length, input.text, panel.pending[0].text.split("\n").slice(0, 4)]));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = '["tell","scofield","look","--attach","/ws/.loh/uploads/2026-12-07/153012-kitchen.jpg","/ws/.loh/uploads/2026-12-07/153012-walkthrough.mp4"]' ]
  [ "${lines[1]}" = '[0,"",["look","","Attached (2):","/ws/.loh/uploads/2026-12-07/153012-kitchen.jpg (photo)"]]' ]
}

@test "attach: a message can be only files, by Enter too, and a refused send puts them back" {
  run panel_js "$ATT_JS"'
await drop("/home/m/kitchen.jpg");
await answer(upload("kitchen.jpg"));
input.text = "";
click((cx) => input.handlers.submit({}, cx));
await tick();
console.log(JSON.stringify(tells()[0].a.slice(2, 4)), tiles().length);
tells()[0].resolve({ code: 9, stdout: "", stderr: "loh: scofield is blocked on a dialog\n" });
await tick();
console.log(JSON.stringify([tiles().length, panel.pending.length, panel.notSent]));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = '["","--attach"] 0' ]
  [ "${lines[1]}" = '[1,0,true]' ]
}

@test "attach: refused files say why on the red line, the others stay, and the next attach clears it" {
  run panel_js "$ATT_JS"'
await drop("/home/m/floorplan.pdf", "/home/m/garden.mov", "/home/m/kitchen.jpg");
await answer({ code: 3, stdout: "", stderr: "loh: garden.mov is 1.4 GB. A video can be up to 500 MB, so it wasn\x27t attached.\n" });
await answer(upload("kitchen.jpg"));
console.log(JSON.stringify([tiles().length, shown(/wasn.t attached/)]));
await drop(...Array.from({ length: 10 }, (_, i) => `/home/m/${i}.png`));
console.log(JSON.stringify([tiles().length, shown(/attached/)]));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "[1,[\"floorplan.pdf isn't a photo or video, so it wasn't attached.\",\"garden.mov is 1.4 GB. A video can be up to 500 MB, so it wasn't attached.\"]]" ]
  [ "${lines[1]}" = "[10,[\"A message can carry 10 files. The rest weren't attached.\"]]" ]
}

@test "attach: the × takes a file out and deletes its copy, also one still being copied" {
  run panel_js "$ATT_JS"'
await drop("/home/m/kitchen.jpg", "/home/m/hall.jpg");
await answer(upload("kitchen.jpg"));
const [first, second] = tiles();
const x = (id) => id.replace("tray-", "tray-x-");
console.log(find(x(first)).tip, "|", find(x(second)).tip);
await press(x(second));
await press(x(first));
console.log(JSON.stringify([tiles().length, ran().filter((c) => c.startsWith("upload rm"))]));
await answer(upload("hall.jpg"));
console.log(JSON.stringify(ran().filter((c) => c.startsWith("upload rm"))));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "Remove kitchen.jpg | Remove hall.jpg" ]
  [ "${lines[1]}" = '[0,["upload rm /ws/.loh/uploads/2026-12-07/153012-kitchen.jpg"]]' ]
  [ "${lines[2]}" = '["upload rm /ws/.loh/uploads/2026-12-07/153012-kitchen.jpg","upload rm /ws/.loh/uploads/2026-12-07/153012-hall.jpg"]' ]
}

@test "attach: the tray belongs to its agent and stays when Matt switches chats" {
  run panel_js "$ATT_JS"'
await drop("/home/m/kitchen.jpg");
await answer(upload("kitchen.jpg"));
click((cx) => panel.select({ ...agent, address: "t2", name: "Amy", rawName: "amy" }, cx));
console.log(tiles().length);
click((cx) => panel.select(agent, cx));
console.log(tiles().length);'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "0" ]
  [ "${lines[1]}" = "1" ]
}

@test "attach: without ffmpeg the video is a film tile and the line stays until it is removed" {
  run panel_js "$ATT_JS"'
await drop("/home/m/walkthrough.mp4");
await answer(upload("walkthrough.mp4", { ffmpeg: false }));
console.log(JSON.stringify([shown(/ffmpeg/), shown(/^MP4$/), shown(/^▶/)]));
await drop("/home/m/kitchen.jpg");
await answer(upload("kitchen.jpg"));
console.log(shown(/ffmpeg/).length);
await press(tiles()[0].replace("tray-", "tray-x-"));
console.log(shown(/ffmpeg/).length);'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "[[\"ffmpeg isn't installed, so Scofield gets walkthrough.mp4 without frames and can't see it.\"],[\"MP4\"],[]]" ]
  [ "${lines[1]}" = "1" ]
  [ "${lines[2]}" = "0" ]
}

@test "attach: a pasted picture gets the paste line" {
  run panel_js "$ATT_JS"'
click((cx) => input.handlers.paste_other({}, cx));
console.log(shown(/pasted/)[0]);'
  [ "$status" -eq 0 ]
  [ "$output" = "A pasted picture can't be read here. Drop the file on the box, or use the paperclip." ]
}

@test "attach: at the narrowest width the paperclip is hidden and dropping still works" {
  run panel_js "$ATT_JS"'
let width = 260;
panel.host.width = () => width;
console.log(!!find("panel-attach"));
await drop("/home/m/kitchen.jpg");
console.log(tiles().length);
width = 261;
console.log(!!find("panel-attach"));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "false" ]
  [ "${lines[1]}" = "1" ]
  [ "${lines[2]}" = "true" ]
}

@test "attach: a blocked agent takes files into the tray, and they stay until Send is back" {
  run panel_js "$ATT_JS"'
const blocked = { ...agent, status: "blocked", kind: "permission" };
panel.agent = blocked;
console.log(!!find("panel-attach"));
await drop("/home/m/kitchen.jpg");
await answer(upload("kitchen.jpg"));
click((cx) => panel.send(cx));
console.log(tells().length, tiles().length);'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "true" ]
  [ "${lines[1]}" = "0 1" ]
}

# A message with files in the log, its pictures laid out as `loh upload` leaves them.
LOG_ATT_JS='
const fsx = await import("node:fs");
const app = process.env.PHOME + "/.config/herdr-app";
const ws = process.env.PHOME + "/ws";
const up = `${ws}/.loh/uploads/2026-12-07`;
const dir = `${app}/crew-office-uploads/${ws.replace(/[^A-Za-z0-9]+/g, "-")}/2026-12-07`;
fsx.mkdirSync(up, { recursive: true }); fsx.mkdirSync(dir, { recursive: true });
const png = (w, h) => { const b = Buffer.alloc(24); b.writeUInt32BE(0x89504e47, 0); b.writeUInt32BE(w, 16); b.writeUInt32BE(h, 20); return b; };
const put = (name, w, h) => { fsx.writeFileSync(`${up}/${name}`, "x"); for (const [k, s] of [["tile", [112, 112]], ["sq", [184, 184]], ["fit", [w, h]]]) fsx.writeFileSync(`${dir}/${name}.${k}.png`, png(...s)); };
put("153012-kitchen.jpg", 480, 120); put("153012-walk.mp4", 480, 270);
const load = async (text) => { click((cx) => { panel.wantKey = "k"; panel.fetchedKey = null; panel.load(cx); });
  calls().filter((c) => c.a[0] === "transcript").at(-1).resolve({ code: 0, stdout: JSON.stringify([{ role: "user", text, ts: "", id: "u1" }]) }); await tick(); await tick(); };
const msg = `The kitchen.\n\nAttached (3):\n${up}/153012-kitchen.jpg (photo)\n${up}/153012-walk.mp4 (video, 0:42)\n  frames: ${up}/153012-walk-f1.jpg\n${up}/153012-gone.jpg (photo)`;
'

@test "log: pictures under the text, opening a file, Missing, and Copy with the paths" {
  mkdir -p "$BATS_TEST_TMPDIR/home"
  PHOME="$BATS_TEST_TMPDIR/home" run panel_js "$ATT_JS$LOG_ATT_JS"'
await load(msg);
draw();
console.log(JSON.stringify(globalThis.VIEWS.map((v) => v[1])));
console.log(JSON.stringify(globalThis.IMAGES.filter((p) => p.includes("crew-office-uploads")).map((p) => p.split("/").at(-1))));
const pics = nodes(draw()).filter((n) => /^pic-(?!edge)/.test(n.id));
console.log(JSON.stringify(pics.map((n) => n.tip)), JSON.stringify([shown(/^▶/), shown(/^Missing$/)]));
click((cx) => pics[1].click({}, { ...cx, stop_propagation() {} }));
console.log(JSON.stringify([calls().at(-1).c, calls().at(-1).a[0] === `${up}/153012-walk.mp4`]));
click((cx) => panel.pressRight({ kind: "message", key: "m1", text: panel.turns[0].text }));
click((cx) => panel.rootRight({ local_position: { x: 1, y: 1 } }, cx));
click((cx) => panel.pickMenu("copy", cx));
console.log(globalThis.CLIP.at(-1) === msg);'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = '["The kitchen."]' ]
  [ "${lines[1]}" = '["153012-kitchen.jpg.sq.png","153012-walk.mp4.sq.png"]' ]
  [ "${lines[2]}" = '["Open kitchen.jpg","Open walk.mp4","Open gone.jpg"] [["▶ 0:42"],["Missing"]]' ]
  [ "${lines[3]}" = '["xdg-open",true]' ]
  [ "${lines[4]}" = "true" ]
}

@test "log: one picture keeps its shape, a message of files alone has no text, and a missing one does not open" {
  mkdir -p "$BATS_TEST_TMPDIR/home"
  PHOME="$BATS_TEST_TMPDIR/home" run panel_js "$ATT_JS$LOG_ATT_JS"'
await load(`Attached (1):\n${up}/153012-kitchen.jpg (photo)`);
draw();
console.log(globalThis.VIEWS.length, JSON.stringify(globalThis.IMAGES.filter((p) => p.includes("crew-office-uploads")).map((p) => p.split("/").at(-1))));
console.log(JSON.stringify([panel.pictures.get(`${up}/153012-kitchen.jpg`).w, panel.pictures.get(`${up}/153012-kitchen.jpg`).h]));
await load(`Attached (1):\n${up}/153012-gone.jpg (photo)`);
const n = calls().length;
const pic = nodes(draw()).find((n) => /^pic-/.test(n.id));
if (pic.click) click((cx) => pic.click({}, { ...cx, stop_propagation() {} }));
console.log(calls().length - n, shown(/^Missing$/).length);'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = '0 ["153012-kitchen.jpg.fit.png"]' ]
  [ "${lines[1]}" = '[480,120]' ]
  [ "${lines[2]}" = "0 1" ]
}

@test "log: two reads of pictures that overlap keep each other's" {
  run panel_js '
const waiting = {};
panel.readPicture = (path) => new Promise((ok) => { waiting[path] = () => ok({ gone: false }); });
const tick = () => new Promise((r) => setImmediate(r));
const first = panel.readPictures(["/a", "/b"]);
waiting["/a"](); await tick();          // the first read is part way
const second = panel.readPictures(["/c"]);
waiting["/c"](); await second;          // another one comes and goes
waiting["/b"](); await first;
console.log([...panel.pictures.keys()].sort().join(" "));'
  [ "$status" -eq 0 ]
  [ "$output" = "/a /b /c" ]
}

@test "log: it is drawn again when a narrower panel changes the width a picture can take" {
  run panel_js "$ATT_JS"'
let width = 300;
panel.host.width = () => width;
const was = panel.logInputs();
width = 270;
console.log(panel.logInputs().some((v, i) => v !== was[i]));'
  [ "$status" -eq 0 ]
  [ "$output" = "true" ]
}
