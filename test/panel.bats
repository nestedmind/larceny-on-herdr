#!/usr/bin/env bats

bats_require_minimum_version 1.5.0
load test_helper

# The chat panel's pure logic (office/crew-office/chat.js), checked with node.

mod_dir() { printf '%s\n' "$REPO_ROOT/office/crew-office"; }

# Run a JS snippet against chat.js. The file is copied to .mjs so older node
# versions treat it as an ES module. The snippet sees `chat`, the module.
chat_js() {
  command -v node >/dev/null || skip "node not installed"
  cp "$(mod_dir)/chat.js" "$BATS_TEST_TMPDIR/chat.mjs"
  node --input-type=module -e "import * as chat from '$BATS_TEST_TMPDIR/chat.mjs'; $1"
}

@test "panel: transcript and tell run loh in the agent's folder with the raw name" {
  run chat_js '
const a = { rawName: "scofield", cwd: "/ws/x" };
console.log(JSON.stringify(chat.transcriptCall(a, "/bin/loh", 30)));
console.log(JSON.stringify(chat.tellCall(a, undefined, "--force; rm -rf x")));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = '{"cmd":"/bin/loh","args":["transcript","scofield","--last","30"],"options":{"cwd":"/ws/x","timeout":8000}}' ]
  [ "${lines[1]}" = '{"cmd":"loh","args":["tell","scofield","--force; rm -rf x"],"options":{"cwd":"/ws/x","timeout":75000}}' ]
}

@test "panel: parseTranscript reads what loh transcript prints for the fixture session" {
  command -v node >/dev/null || skip "node not installed"
  proj="$BATS_TEST_TMPDIR/projects/-ws"
  mkdir -p "$proj" "$BATS_TEST_TMPDIR/hcbin"
  cp "$REPO_ROOT/test/fixtures/transcripts/coordinator.jsonl" "$proj/s.jsonl"
  printf '#!/usr/bin/env bash\necho "{\\"state\\":\\"live\\",\\"cwd\\":\\"/ws\\",\\"argv\\":[\\"claude\\"]}"\n' >"$BATS_TEST_TMPDIR/hcbin/hc"
  chmod +x "$BATS_TEST_TMPDIR/hcbin/hc"
  PATH="$BATS_TEST_TMPDIR/hcbin:$PATH" LOH_CLAUDE_PROJECTS="$BATS_TEST_TMPDIR/projects" \
    "$REPO_ROOT/bin/loh" transcript scofield >"$BATS_TEST_TMPDIR/t.json"
  run chat_js '
import fs from "node:fs";
const t = chat.parseTranscript(fs.readFileSync("'"$BATS_TEST_TMPDIR"'/t.json", "utf8"));
console.log(t.map((m) => m.role[0] + ":" + m.text.split("\n")[0]).join("|"));
console.log(chat.parseTranscript("not json").length, chat.parseTranscript("{}").length, chat.parseTranscript(JSON.stringify([{role:"tool",text:"x"},{role:"user",text:""},{role:"user",text:"ok"}])).length);'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "u:Hello coordinator, what is open?|a:Two tickets are open: api#2 and web#1.|u:Please merge api#2|a:web PR #5 squash-merged.|a:Merged." ]
  [ "${lines[1]}" = "0 0 1" ]
}

@test "panel: a sent message shows as pending until the transcript has it" {
  run chat_js '
const turns = [{ role: "user", text: "hi", ts: "" }, { role: "assistant", text: "hello", ts: "" }];
let r = chat.withPending(turns, [{ text: "merge it" }]);
console.log(r.shown.map((m) => m.text + (m.pending ? "*" : "")).join("|"), r.pending.length);
r = chat.withPending([...turns, { role: "user", text: "merge it", ts: "" }], [{ text: "merge it " }]);
console.log(r.shown.length, r.pending.length);'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "hi|hello|merge it* 1" ]
  [ "${lines[1]}" = "3 0" ]
}

@test "panel: Send is off while the agent is blocked, and the reason names the dialog" {
  run chat_js '
const base = { name: "Amy", status: "blocked", kind: "permission" };
console.log(chat.sendBlock(base));
console.log(chat.sendBlock({ ...base, kind: "question" }));
console.log(JSON.stringify(chat.sendBlock({ ...base, status: "working" })), JSON.stringify(chat.sendBlock({ ...base, status: "idle" })));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "Amy is waiting on a permission dialog. Answer it in the terminal; a typed message would answer it for you." ]
  [[ "${lines[1]}" == "Amy is waiting on a question."* ]]
  [ "${lines[2]}" = '"" ""' ]
}

@test "panel: tellError shows loh's own line without its prefix" {
  run chat_js '
console.log(chat.tellError({ code: 9, stderr: "loh: amy is blocked on a dialog; answer it in its terminal\n" }, "Amy"));
console.log(chat.tellError({ code: 3, stderr: "" }, "Amy"));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "amy is blocked on a dialog; answer it in its terminal" ]
  [ "${lines[1]}" = "could not send to Amy (loh exited 3)" ]
}

@test "panel: the activity feed records state changes and escalations, not the first look" {
  run chat_js '
const mk = (status, note = "", kind = null) => [{ address: "t1", name: "Amy", status, note, kind }];
let d = chat.activityDiff(new Map(), mk("working"), true);
console.log(d.events.length);
d = chat.activityDiff(d.seen, mk("working"), false);
console.log(d.events.length);
d = chat.activityDiff(d.seen, mk("blocked", "", "permission"), false);
console.log(d.events.map((e) => e.name + " " + e.text + " " + e.level).join("|"));
d = chat.activityDiff(d.seen, mk("done", "escalation:round 5 open"), false);
console.log(d.events.map((e) => e.text + " " + e.level).join("|"));
d = chat.activityDiff(d.seen, mk("done", "escalation:round 5 open"), false);
console.log(d.events.length);
let f = [];
for (let i = 0; i < 130; i++) f = chat.pushFeed(f, [{ name: "A", text: String(i), level: "info" }], "09:00");
console.log(f.length, f[0].text, f[99].text);'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "0" ]
  [ "${lines[1]}" = "0" ]
  [ "${lines[2]}" = "Amy needs you (permission) blocked" ]
  [ "${lines[3]}" = "finished a turn done|escalates: round 5 open blocked" ]
  [ "${lines[4]}" = "0" ]
  [ "${lines[5]}" = "100 30 129" ]
}

@test "panel: the card shows the facts it has" {
  run chat_js '
const w = { working: "working", blocked: "needs you", done: "done", idle: "idle" };
console.log(JSON.stringify(chat.cardRows({ role: "coder", status: "blocked", kind: "question", repo: "api", ticket: "3", pr: "7", round: "2", step: "", note: "", withMatt: true }, w)));'
  [ "$status" -eq 0 ]
  [ "$output" = '[["Role","coder"],["State","needs you (question)"],["Ticket","api#3"],["PR","7 · round 2"],["Lock","with the owner"]]' ]
}

@test "panel: main.js loads the panel and nothing in the mod sends with --force" {
  grep -q 'from "./panel.js"' "$(mod_dir)/main.js"
  run grep -n -- '--force' "$(mod_dir)/panel.js" "$(mod_dir)/chat.js"
  [ "$status" -ne 0 ]
}

@test "panel: the mod files use no repeating timer; the panel has one one-shot for the Copied label" {
  run grep -nE 'setTimeout|setInterval|timer\.every' "$(mod_dir)/panel.js" "$(mod_dir)/chat.js"
  [ "$status" -ne 0 ]
}

@test "panel: tell outlasts hc send's 60 s draft wait" {
  run chat_js 'console.log(chat.tellCall({ rawName: "a", cwd: "/x" }, "loh", "t").options.timeout > 60000)'
  [ "$output" = "true" ]
}

@test "panel: a cut-off send is unknown, a refusal from loh is failed" {
  run chat_js '
console.log(chat.tellOutcome({ code: 0, stderr: "" }));
console.log(chat.tellOutcome({ code: 9, stderr: "loh: amy is blocked\n" }));
console.log(chat.tellOutcome({ code: 1, stderr: "loh: cannot look up amy" }));
console.log(chat.tellOutcome({ code: 124, stderr: "" }), chat.tellOutcome({ code: 137, stderr: "" }), chat.tellOutcome({ code: null }), chat.tellOutcome(undefined));
console.log(chat.tellOutcome({ code: 10, stderr: "" }));
console.log(chat.tellOutcome({ code: 12, stderr: "loh: hc send amy failed (exit 3): x; the message may still have gone out" }));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "sent" ]
  [ "${lines[1]}" = "failed" ]
  [ "${lines[2]}" = "failed" ]
  [ "${lines[3]}" = "unknown unknown unknown unknown" ]
  [ "${lines[4]}" = "unknown" ]
}

@test "panel: another agent's message is labelled with its sender, not Matt" {
  run chat_js '
const t = chat.parseTranscript(JSON.stringify([
  { role: "user", text: "hi", ts: "" },
  { role: "agent", text: "PR merged", from: "whip", ts: "" },
  { role: "agent", text: "no sender", ts: "" },
  { role: "assistant", text: "ok", ts: "" }]));
console.log(t.map((m) => chat.speaker(m, "Scofield")).join("|"));
const r = chat.withPending(t, [{ text: "later", unsure: true }]);
console.log(r.shown[4].pending, r.shown[4].unsure, chat.speaker(r.shown[4], "Scofield"));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "Owner|whip|another agent|Scofield" ]
  [ "${lines[1]}" = "true true Owner" ]
}

@test "panel: the log's turns are direct children of the scroll area" {
  # scroll_to_item reveals a direct child, so no wrapper may sit between the scroll div and the turns
  run grep -n 'overflow_y_scroll().track_scroll' "$(mod_dir)/panel.js"
  [ "$status" -eq 0 ]
  [[ "$output" == *'v_flex().id("panel-log")'* ]]
  run grep -c 'track_scroll(this.scroll)$' "$(mod_dir)/panel.js"
  [ "$output" = "1" ]
  grep -A1 'track_scroll(this.scroll)' "$(mod_dir)/panel.js" | grep -q '^      \.children(rows'
}

@test "panel: clicking a person selects the panel even when a terminal is docked" {
  grep -q 'this.panel.select(p.agent, cx); if (this.chat) this.open(p.agent, cx);' "$(mod_dir)/main.js"
}

@test "panel: a quick rejection is a start failure, a late one may be a timeout" {
  run chat_js '
console.log(chat.rejectOutcome(0), chat.rejectOutcome(40), chat.rejectOutcome(4999));
console.log(chat.rejectOutcome(5000), chat.rejectOutcome(75000), chat.rejectOutcome(undefined), chat.rejectOutcome(-1));
console.log(chat.REJECT_QUICK_MS < chat.TELL_TIMEOUT);'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "failed failed failed" ]
  [ "${lines[1]}" = "unknown unknown unknown unknown" ]
  [ "${lines[2]}" = "true" ]
}

@test "panel: only the turn loh flagged is the launch prompt, so a pasted turn of Matt's at the start of the window stays his" {
  run chat_js '
const wrapped = "<pasted_content id=\"fbdb\">\nYou are running in a herdr terminal.\n\nLoad these skills first.\n</pasted_content id=\"fbdb\">";
const flagged = chat.parseTranscript(JSON.stringify([
  { role: "user", text: wrapped, launch: true }, { role: "assistant", text: "ok" }, { role: "user", text: "Hey" }]));
console.log(flagged.map((m) => !!m.launch).join(","));
console.log(chat.speaker(flagged[0], "Scofield"), "|", chat.speaker(flagged[2], "Scofield"));
console.log(chat.shownText(flagged[0]));
console.log(chat.shownText(flagged[2]));
// The window starts after the launch prompt, with a long paste of Matt'"'"'s: no flag, so it is his.
const late = chat.parseTranscript(JSON.stringify([
  { role: "user", text: "<pasted_content id=\"x\">my notes</pasted_content id=\"x\">" }, { role: "assistant", text: "ok" }]));
console.log(late[0].launch, chat.speaker(late[0], "Scofield"), chat.shownText(late[0]));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "true,false,false" ]
  [ "${lines[1]}" = "launch prompt | Owner" ]
  [ "${lines[2]}" = "You are running in a herdr terminal. Load these skills first." ]
  [ "${lines[3]}" = "Hey" ]
  [ "${lines[4]}" = 'false Owner <pasted_content id="x">my notes</pasted_content id="x">' ]
}

@test "panel: a turn that came via Discord keeps the field and gets a via Discord mark" {
  run chat_js '
const t = chat.parseTranscript(JSON.stringify([{role:"user",text:"hi",ts:"",via:"discord"},{role:"user",text:"yo",ts:""},{role:"user",text:"x",via:"<b>"}]));
console.log(t.map((m) => JSON.stringify(chat.viaMark(m))).join("|"));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = '" · via Discord"|""|""' ]
}

@test "panel: a message over 1200 characters is shown whole" {
  run chat_js '
const long = "word ".repeat(600).trim();
const m = { role: "assistant", text: long, ts: "" };
console.log(long.length, chat.shownText(m).length, chat.shownText(m) === long);'
  [ "$status" -eq 0 ]
  [ "$output" = "2999 2999 true" ]
}

@test "panel: Enter sends, Ctrl+Enter adds a line, other chords do nothing" {
  run chat_js '
const k = (key, mods = {}) => chat.enterAction({ key, modifiers: { shift: false, control: false, alt: false, platform: false, function: false, ...mods } });
console.log(k("enter"), k("enter", { control: true }), k("enter", { shift: true }), k("enter", { alt: true }), k("a"), k("a", { control: true }));'
  [ "$status" -eq 0 ]
  [ "$output" = "send newline null null null null" ]
}

@test "panel: turns of one speaker within 7 minutes are grouped, others start a new group" {
  run chat_js '
const t = (min) => new Date(Date.UTC(2026, 10, 15, 10, min)).toISOString();
const turns = [
  { role: "assistant", text: "a", ts: t(0) }, { role: "assistant", text: "b", ts: t(6) },
  { role: "assistant", text: "c", ts: t(14) },
  { role: "user", text: "d", ts: t(15) }, { role: "user", text: "e", ts: t(16) },
  { role: "assistant", text: "f", ts: t(17) },
  { role: "agent", from: "amy", text: "g", ts: t(18) }, { role: "agent", from: "yoda", text: "h", ts: t(19) },
  { role: "user", text: "i", ts: "", pending: true }];
console.log(chat.groupLog(turns, "Scofield").map((r) => (r.head ? "H" : "-")).join(""));'
  [ "$status" -eq 0 ]
  [ "$output" = "H-HH-HHHH" ]
}

@test "panel: a Discord turn after a typed one starts a group, two Discord turns in a row stay grouped" {
  run chat_js '
const t = (min) => new Date(Date.UTC(2026, 10, 16, 6, min)).toISOString();
const turns = [
  { role: "user", text: "typed", ts: t(0), via: "" }, { role: "user", text: "d1", ts: t(1), via: "discord" },
  { role: "user", text: "d2", ts: t(2), via: "discord" }, { role: "user", text: "typed2", ts: t(3), via: "" }];
console.log(chat.groupLog(turns, "Scofield").map((r) => (r.head ? "H" : "-")).join(""));'
  [ "$status" -eq 0 ]
  [ "$output" = "HH-H" ]
}

@test "panel: Copy puts the whole message on the clipboard, Copy all the turns shown with speaker and time" {
  run chat_js '
const turns = [{ role: "user", text: "Hi **there**", ts: "2026-11-15T10:05:00" }, { role: "assistant", text: "a\n\n- b", ts: "" }, { role: "user", text: "later", ts: "", pending: true }];
console.log(JSON.stringify(chat.copyText(turns[1])));
console.log(JSON.stringify(chat.copyAll(turns, "Scofield")));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = '"a\n\n- b"' ]
  [ "${lines[1]}" = '"Owner · 10:05\nHi **there**\n\nScofield\na\n\n- b\n\nOwner\nlater"' ]
}

@test "panel: a message with no code block stays one part, as written" {
  run chat_js '
for (const md of ["**hi** `x`\n\n- a", "a ``` b", "```not`a fence```", "    ```\n    indented code\n    ```"]) {
  const p = chat.splitCode(md);
  console.log(p.length === 1 && p[0].src === md && p[0].code === null);
}'
  [ "$status" -eq 0 ]
  [ "$output" = $'true\ntrue\ntrue\ntrue' ]
}

@test "panel: fenced blocks are parts of their own, whose code has no fences and no language tag" {
  run chat_js '
console.log(JSON.stringify(chat.splitCode("a\n\n```sh title\nls -l\n\n  x\n```\nb")));
console.log(JSON.stringify(chat.splitCode("````md\n```\nin\n```\n````").map((p) => p.code)));
console.log(JSON.stringify(chat.splitCode("~~~\n```\n~~~\n```\nopen\n").map((p) => p.code)));
console.log(JSON.stringify(chat.splitCode("```\r\none\r\ntwo\r\n```").map((p) => p.code)));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = '[{"src":"a","code":null},{"src":"```sh title\nls -l\n\n  x\n```","code":"ls -l\n\n  x"},{"src":"b","code":null}]' ]
  [ "${lines[1]}" = '["```\nin\n```"]' ]
  [ "${lines[2]}" = '["```","open"]' ]
  [ "${lines[3]}" = '["one\ntwo"]' ]
}

@test "panel: a block inside a list item loses the item's indent, and so does the item's text after it" {
  run chat_js '
console.log(JSON.stringify(chat.splitCode("1. Run:\n\n   ```sh\n   if x; then\n     y\n   fi\n   ```\n\n   Then wait.\n2. Next")));
console.log(JSON.stringify(chat.splitCode("- a\n  - b\n\n    ```\n    deep\n    ```").map((p) => p.code)));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = '[{"src":"1. Run:","code":null},{"src":"```sh\nif x; then\n  y\nfi\n```","code":"if x; then\n  y\nfi"},{"src":"Then wait.\n2. Next","code":null}]' ]
  [ "${lines[1]}" = '[null,"deep"]' ]
}

@test "panel: markdown goes to the text view as written, with nothing dropped or added" {
  run chat_js '
const md = "**bold** `code`\n\n```js\nlet a = 1;\n```\n\n- one\n- two\n\n| a | b |\n|---|---|\n\n<div>raw</div> ~~x~~";
console.log(chat.markdownOf({ role: "assistant", text: md }) === md);
console.log(JSON.stringify(chat.markdownOf({ role: "user", text: "  hi  ", launch: false })));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "true" ]
  [ "${lines[1]}" = '"hi"' ]
}

@test "panel: the activity list opens with the office-opened row and keeps every change in order" {
  run chat_js '
console.log(JSON.stringify(chat.feedRows([])));
console.log(JSON.stringify(chat.feedRows([{ at: "10:01", name: "Amy", text: "is idle", level: "info" }, { at: "10:02", name: "Sucre", text: "needs you (permission)", level: "blocked" }])));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = '[{"at":"","text":"Office opened. Changes before this are not shown.","level":"info"}]' ]
  [ "${lines[1]}" = '[{"at":"","text":"Office opened. Changes before this are not shown.","level":"info"},{"at":"10:01","text":"Amy is idle","level":"info"},{"at":"10:02","text":"Sucre needs you (permission)","level":"blocked"}]' ]
}

@test "panel: the tab badge counts blocked agents and is empty when none are" {
  run chat_js '
console.log(chat.blockedCount([{ status: "blocked" }, { status: "idle" }, { status: "blocked" }]), chat.blockedCount([{ status: "done" }]));'
  [ "$status" -eq 0 ]
  [ "$output" = "2 0" ]
}

@test "panel: the hint and the block messages say how to send" {
  run chat_js 'console.log(chat.SEND_HINT);'
  [ "$output" = "Enter sends · Ctrl+Enter adds a line" ]
}

@test "panel: a turn keeps its key when the window slides, and identical turns get different keys" {
  run chat_js '
const mk = (t, min) => ({ role: "assistant", text: t, ts: "2026-11-15T10:0" + min + ":00Z" });
const full = [mk("a", 0), mk("b", 1), mk("b", 1), mk("c", 2)];
const slid = full.slice(1);
const k1 = chat.groupLog(full, "S").map((r) => r.key), k2 = chat.groupLog(slid, "S").map((r) => r.key);
console.log(k2.every((k, i) => k === k1[i + 1]), new Set(k1).size === 4);'
  [ "$status" -eq 0 ]
  [ "$output" = "true true" ]
}

@test "panel: the space between turns is Maya's: 16 new speaker, 4 grouped, bands 8 above and below" {
  run chat_js '
const T = (role, min, extra = {}) => ({ role, text: "x" + min, ts: new Date(Date.UTC(2026, 10, 15, 10, min)).toISOString(), ...extra });
const log = chat.groupLog([T("assistant", 0), T("assistant", 1), T("user", 2), T("user", 3), T("assistant", 4), T("user", 30)], "Scofield");
const sp = log.map((_, i) => chat.rowSpace(log, i));
// What sits between the content of row i-1 and row i: the row above ends pb inside its band, then mt outside, then pt inside.
const gaps = sp.slice(1).map((r, k) => sp[k].pb + r.mt + r.pt);
console.log(JSON.stringify(log.map((r) => r.head)), JSON.stringify(gaps));
console.log(JSON.stringify(sp.map((r) => [r.mt, r.pt, r.pb])));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = '[true,false,true,false,true,true] [4,16,4,16,16]' ]
  [ "${lines[1]}" = '[[0,8,0],[0,4,0],[8,8,0],[0,4,8],[0,8,0],[8,8,8]]' ]
}

@test "panel: a turn's avatar is the floor figure of whoever wrote it" {
  run chat_js '
const a = { rawName: "scofield", name: "Scofield" };
console.log(chat.avatarName({ role: "user" }, a), chat.avatarName({ role: "assistant" }, a), chat.avatarName({ role: "agent", from: "Amy" }, a), JSON.stringify(chat.avatarName({ role: "agent" }, a)));'
  [ "$status" -eq 0 ]
  [ "$output" = 'owner scofield amy ""' ]
}

# --- photos and videos (#250) ------------------------------------------------

@test "panel: parseAttached reads the list loh tell writes and leaves the text" {
  run chat_js '
const dir = "/home/m/my ws/.loh/uploads/2026-12-07";
const msg = `Here are the kitchen and a walk-through.\n\nAttached (3):\n${dir}/153012-kitchen.jpg (photo)\n${dir}/153012-walkthrough.mp4 (video, 0:42)\n  frames: ${dir}/153012-walkthrough-f1.jpg ${dir}/153012-walkthrough-f2.jpg\n${dir}/153012-old.mov`;
const r = chat.parseAttached(msg);
console.log(r.text);
for (const f of r.files) console.log([f.name, f.kind, f.length, f.path.slice(dir.length + 1)].join("|"));
console.log(JSON.stringify(chat.parseAttached(`Attached (1):\n${dir}/153012-a.png (photo)`).text));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "Here are the kitchen and a walk-through." ]
  [ "${lines[1]}" = "kitchen.jpg|photo||153012-kitchen.jpg" ]
  [ "${lines[2]}" = "walkthrough.mp4|video|0:42|153012-walkthrough.mp4" ]
  [ "${lines[3]}" = "old.mov|video||153012-old.mov" ]
  [ "${lines[4]}" = '""' ]
}

@test "panel: parseAttached leaves a text that is not that list as it is" {
  run chat_js '
const d = "/ws/.loh/uploads/2026-12-07";
const not = [
  "Attached (1):",
  `Attached (2):\n${d}/a.jpg (photo)`,                       // the count does not match
  `Attached (1):\n/etc/passwd.jpg (photo)`,                   // not under .loh/uploads
  `Attached (1):\n${d}/../../x.jpg (photo)`,
  `Attached (1):\n${d}/a.pdf`,                                // not a photo or video
  `Attached (1):\n${d}/a.jpg`,                                // a photo is always marked
  `Attached (1):\n${d}/a.jpg (photo)\nand more after it`,     // the list ends a message
  "no list at all",
];
console.log(not.every((t) => { const r = chat.parseAttached(t); return r.text === t && r.files.length === 0; }));'
  [ "$status" -eq 0 ]
  [ "$output" = true ]
}

@test "panel: only photos and videos are taken, and 10 a message" {
  run chat_js '
let r = chat.admit(["/a/kitchen.JPG", "/a/floorplan.pdf", "/a/w.webm", "/a/noext"], 0);
console.log(r.take.join(" "));
console.log(r.errors.join("\n"));
r = chat.admit(["/a/1.png", "/a/2.png", "/a/3.png"], 8);
console.log(r.take.length, r.errors.join("|"));
console.log(chat.admit(["/a/x.gif"], 10).take.length, chat.admit(["/a/x.gif"], 9).errors.length);'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "/a/kitchen.JPG /a/w.webm" ]
  [ "${lines[1]}" = "floorplan.pdf isn't a photo or video, so it wasn't attached." ]
  [ "${lines[2]}" = "noext isn't a photo or video, so it wasn't attached." ]
  [ "${lines[3]}" = "2 A message can carry 10 files. The rest weren't attached." ]
  [ "${lines[4]}" = "0 0" ]
}

@test "panel: a refused file shows loh's own line, the size limit included" {
  run chat_js '
console.log(chat.uploadError({ code: 3, stderr: "loh: garden.mov is 1.4 GB. A video can be up to 500 MB, so it wasn\x27t attached.\n" }, "/a/garden.mov"));
console.log(chat.uploadError({ code: 1, stderr: "loh: no .loh/workspace.md found in /x or any parent\n" }, "/a/kitchen.jpg"));
console.log(chat.uploadError(null, "/a/kitchen.jpg", "spawn loh ENOENT"));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "garden.mov is 1.4 GB. A video can be up to 500 MB, so it wasn't attached." ]
  [ "${lines[1]}" = "Couldn't save kitchen.jpg to .loh/uploads: no .loh/workspace.md found in /x or any parent. It wasn't attached." ]
  [ "${lines[2]}" = "Couldn't save kitchen.jpg to .loh/uploads: spawn loh ENOENT. It wasn't attached." ]
}

@test "panel: a video without frames says the agent cannot see it" {
  run chat_js '
console.log(chat.noFramesLine("Sara", { name: "walkthrough.mp4", ffmpeg: false }));
console.log(chat.noFramesLine("Sara", { name: "broken.mp4", ffmpeg: true }));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "ffmpeg isn't installed, so Sara gets walkthrough.mp4 without frames and can't see it." ]
  [ "${lines[1]}" = "Couldn't make frames from broken.mp4, so Sara gets it without them and can't see it." ]
}

@test "panel: the upload and tell calls pass paths as arguments of their own" {
  run chat_js '
const a = { rawName: "sara", cwd: "/ws" };
console.log(JSON.stringify(chat.uploadCall("add", a, "/bin/loh", "/a/-rf; x.jpg")));
console.log(JSON.stringify(chat.tellCall(a, undefined, "", ["/ws/u/1.jpg", "/ws/u/2.mp4"]).args));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = '{"cmd":"/bin/loh","args":["upload","add","/a/-rf; x.jpg"],"options":{"cwd":"/ws","timeout":300000}}' ]
  [ "${lines[1]}" = '["tell","sara","","--attach","/ws/u/1.jpg","/ws/u/2.mp4"]' ]
}

@test "panel: a sent message with files stays pending until the transcript has those files" {
  run chat_js '
const d = "/ws/.loh/uploads/2026-12-07";
const sent = chat.attachedText("look", [{ path: `${d}/1.jpg`, kind: "photo", frames: [] }]);
// The same files under a text the session wrote differently.
let r = chat.withPending([{ role: "user", text: `look\nAttached (1):\n${d}/1.jpg (photo)`, ts: "" }], [{ text: sent }]);
console.log(r.shown.length, r.pending.length);
r = chat.withPending([{ role: "user", text: `look\n\nAttached (1):\n${d}/other.jpg (photo)`, ts: "" }], [{ text: sent }]);
console.log(r.shown.length, r.pending.length);'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "1 0" ]
  [ "${lines[1]}" = "2 1" ]
}

@test "panel: an Attached path that climbs out of its own root is not read as a file" {
  run chat_js '
const r = chat.parseAttached("look\n\nAttached (1):\n/a/../b/.loh/uploads/2026-12-07/x.jpg (photo)");
console.log(r.files.length);'
  [ "$status" -eq 0 ]
  [ "$output" = "0" ]
}

@test "panel: the office's pictures of an upload are where loh puts them" {
  run chat_js '
const p = chat.picturesOf("/home/m/.config/herdr-app", "/home/m/my ws/é_x/.loh/uploads/2026-12-07/153012-a.jpg");
console.log(p.dir);
console.log(p.base);
console.log(chat.picturesOf("/app", "/etc/passwd"));'
  [ "$status" -eq 0 ]
  expect="/home/m/.config/herdr-app/crew-office-uploads/$(printf '%s' "/home/m/my ws/é_x" | LC_ALL=C tr -cs 'A-Za-z0-9' '-')/2026-12-07"
  [ "${lines[0]}" = "$expect" ]
  [ "${lines[1]}" = "$expect/153012-a.jpg" ]
  [ "${lines[2]}" = "null" ]
}

@test "panel: at 260 px three tiles fit a row of the tray, five at 360, and the log's squares go two and three to a row" {
  run chat_js '
const row = (width, size, gap) => Math.floor((width + gap) / (size + gap));
for (const w of [260, 360]) console.log(w, row(w - 24, chat.TILE, chat.TILE_GAP), chat.textColumn(w), row(chat.textColumn(w), chat.SQUARE, chat.SQUARE_GAP));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "260 3 204 2" ]
  [ "${lines[1]}" = "360 5 294 3" ]
}

@test "panel: one picture keeps its shape, within 240 by 180 and the text column at 260 px" {
  run chat_js '
const at = (w, h, width) => JSON.stringify(chat.pictureSize({ w, h }, chat.textColumn(width)));
console.log(at(480, 320, 360), at(480, 320, 260), at(240, 360, 260), at(40, 30, 360), JSON.stringify(chat.pictureSize(undefined, 204)));'
  [ "$status" -eq 0 ]
  [ "$output" = '{"w":240,"h":160} {"w":204,"h":136} {"w":120,"h":180} {"w":40,"h":30} {"w":92,"h":92}' ]
}
