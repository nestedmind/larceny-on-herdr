// Pure placement logic for the crew office. No herdr imports: it takes the
// array that `terminals()` returns (the same shape as `hc ls --json`) and
// returns where everyone sits. All coordinates are in world units; main.js
// scales them to the pane.

// World units are the design prototype's: the floor is 288 high and at least 480 wide.
export const ROOM_H = 120;
export const DESK_H = 16;
// The top row: a repo room and the meeting room at their narrowest, and the leads room, which is always this wide.
export const REPO_W = 90;
export const MEET_W = 90;
export const LEADS_W = 150;
export const WORLD_H = 288;
export const LANE_Y = 140;
export const WALK_SPEED = 62;
const BASE_W = 480;
const ROW_Y = 160;
const ROW_H = 128;

/** The rooms `place=` may name: `desk` is the agent's own seat. */
export const PLACES = ["lounge", "kitchen", "pong", "rest", "meeting", "desk"];
export const STATES = ["working", "blocked", "done", "idle"];

/** The agent state as a plain word: terminals() gives a word, hc get an object. */
export function statusOf(t) {
  const s = t && t.status;
  if (typeof s === "string") return s;
  if (s && typeof s.state === "string") return s.state;
  return "idle";
}

/** Why a blocked agent waits: permission, question or other. */
export function blockedKind(t) {
  const r = t && (t.report || t.status);
  const k = r && typeof r === "object" ? r.kind : null;
  if (k === "permission" || k === "question") return k;
  return "other";
}

/** Strip control characters and cut to n characters, so a label cannot wreck the layout. */
export function clean(value, n) {
  const s = String(value ?? "").replace(/[\u0000-\u001f\u007f]/g, " ").trim();
  return s.length > n ? s.slice(0, n - 1) + "…" : s;
}

/** Control characters and runs of line breaks become single spaces; nothing is cut. */
export function oneLine(value) {
  return String(value ?? "").replace(/[\u0000-\u001f\u007f]+/g, " ").trim();
}

/** Split a `task=<repo>#<n>` label. A label with no `#` is all repo. */
export function parseTask(task) {
  const s = String(task ?? "");
  if (!s) return { repo: "", number: "" };
  const i = s.lastIndexOf("#");
  if (i < 0) return { repo: s, number: "" };
  return { repo: s.slice(0, i), number: s.slice(i + 1) };
}

/** The workspace to show: the prop if given, else the one with the most live agents (ties: name order). */
export function pickWorkspace(terminals, wanted) {
  if (wanted) return wanted;
  const counts = new Map();
  for (const t of terminals) {
    const c = t.labels && t.labels.crew;
    if (c && t.state !== "finished") counts.set(c, (counts.get(c) || 0) + 1);
  }
  let best = null;
  for (const [name, n] of [...counts].sort((a, b) => a[0].localeCompare(b[0]))) {
    if (best === null || n > counts.get(best)) best = name;
  }
  return best;
}

/**
 * Only agents are people. The background notifier (role=watch) and any terminal that
 * reports a program other than a Claude agent (a shell, loh itself) are left out.
 */
export function isAgent(t) {
  const l = (t && t.labels) || {};
  if (l.role === "watch") return false;
  if (typeof t.agent === "string" && !/^claude/i.test(t.agent)) return false;
  return true;
}

/** The repo names in `loh status --repos` output (a JSON array). Anything else gives []. */
export function repoNames(text) {
  let list;
  try { list = JSON.parse(text); } catch { return []; }
  if (!Array.isArray(list)) return [];
  return list.map((r) => (r && typeof r.name === "string" ? clean(r.name, 24) : "")).filter(Boolean);
}

/** The command that lists the workspace's repos. It runs in an agent's folder, inside the workspace. */
export function reposCall(agent, loh) {
  return { cmd: loh || "loh", args: ["status", "--repos"], options: { cwd: (agent && agent.cwd) || undefined, timeout: 5000 } };
}

/** How often the office tells loh it is open, and so how stale `loh watch` may find the word (it allows 15 s). */
export const OFFICE_PING_MS = 5000;

/** The command that tells loh an office is open (`loh office-ping`): `loh watch` then leaves the notices to the toasts. */
export function pingCall(agent, loh, lights, seen, renders) {
  // `lights` (true: on) is what the office shows now, so `loh office lights` can say it; `seen` is the stamp of the last
  // command it applied, so the status knows whether that state already follows the pending command. `renders` is the
  // office's count of its own renders (rendersArg), which loh keeps for `loh loadtest`.
  const args = lights === undefined ? ["office-ping"] : ["office-ping", "--lights", lights ? "on" : "off"];
  if (lights !== undefined && /^\d+$/.test(String(seen || ""))) args.push("--seen", String(seen));
  if (renders) args.push("--renders", renders);
  return { cmd: loh || "loh", args, options: { cwd: (agent && agent.cwd) || undefined, timeout: 5000 } };
}

/** A render that takes this long, in ms, is a slow one: half of the 50 ms at which herdr stops a render. */
export const RENDER_SLOW_MS = 25;
// Renders are counted by their whole milliseconds, and all of this many or more together.
const RENDER_MS_TOP = 100;

/**
 * The office's count of its own renders since `since` (ms): how many ended (`n`), how many of those were slow, how
 * many began and never ended (`cut`: herdr stopped them, or they threw), the longest, and how many took each number
 * of whole milliseconds.
 */
export function newRenders(since) {
  return { since, n: 0, slow: 0, cut: 0, max: 0, ms: new Map(), open: null };
}

/** A render begins at `now`. True when the one before never ended, which is how a cut-off render is found. */
export function renderBegan(r, now) {
  const cut = r.open !== null;
  if (cut) r.cut += 1;
  r.open = now;
  return cut;
}

/** The render that began has ended at `now`: counts it and gives the ms it took. */
export function renderEnded(r, now) {
  const ms = Math.max(0, Math.round(now - r.open));
  r.open = null;
  r.n += 1;
  if (ms >= RENDER_SLOW_MS) r.slow += 1;
  if (ms > r.max) r.max = ms;
  const key = Math.min(ms, RENDER_MS_TOP);
  r.ms.set(key, (r.ms.get(key) || 0) + 1);
  return ms;
}

/** The counts as `loh office-ping --renders` takes them: "<since> <n> <cut> <slow> <max> <ms>:<renders>,...". */
export function rendersArg(r) {
  const times = [...r.ms.keys()].sort((a, b) => a - b).map((k) => `${k}:${r.ms.get(k)}`).join(",");
  return `${r.since} ${r.n} ${r.cut} ${r.slow} ${r.max} ${times}`;
}

/** The command that asks where the reactions are kept (loh react --dir). Same folder rules as reposCall. */
export function reactDirCall(agent, loh) {
  return { cmd: loh || "loh", args: ["react", "--dir"], options: { cwd: (agent && agent.cwd) || undefined, timeout: 5000 } };
}

/** The folder `loh react --dir` printed: its one line when that is an absolute path, else "". */
export function reactDirOf(out) {
  const line = String(out || "").trim();
  return line.startsWith("/") && !line.includes("\n") ? line : "";
}

/** The command that reads the crew's names (loh crew --json). Same folder rules as reposCall. */
export function crewCall(agent, loh) {
  return { cmd: loh || "loh", args: ["crew", "--json"], options: { cwd: (agent && agent.cwd) || undefined, timeout: 5000 } };
}

/**
 * The crew's names from `loh crew --json` output: coordinator, reviewer, advisor, teacher, the coders in order and the
 * person (the owner, "" when none is set). Anything that is not that object gives null, and the office keeps the shipped names.
 */
export function namesOf(text) {
  let o;
  try { o = JSON.parse(text); } catch { return null; }
  if (!o || typeof o !== "object" || Array.isArray(o)) return null;
  const one = (v) => (typeof v === "string" ? clean(v, 24) : "");
  const out = { coordinator: one(o.coordinator), reviewer: one(o.reviewer), advisor: one(o.advisor), teacher: one(o.teacher), coders: [], person: one(o.person) };
  if (!out.coordinator || !out.reviewer || !out.advisor || !out.teacher || !Array.isArray(o.coders)) return null;
  const seen = new Set();
  for (const c of o.coders) {
    const n = one(c);
    if (n && !seen.has(n.toLowerCase())) { seen.add(n.toLowerCase()); out.coders.push(n); }
  }
  return out;
}

/** The crew: terminals labelled crew=<workspace>, as plain records. */
export function crewOf(terminals, workspace) {
  const out = [];
  for (const t of terminals) {
    const l = t.labels || {};
    if (!workspace || l.crew !== workspace) continue;
    if (t.state && t.state !== "live") continue;
    if (!isAgent(t)) continue;
    const task = parseTask(l.task);
    out.push({
      address: t.address,
      name: clean(t.name || t.address, 16),
      // The terminal's real name, for commands. `name` is for the screen only.
      rawName: String(t.name || t.address),
      cwd: typeof t.cwd === "string" ? t.cwd : "",
      role: l.role || "",
      repo: clean(task.repo, 24),
      ticket: clean(task.number, 8),
      status: statusOf(t),
      kind: statusOf(t) === "blocked" ? blockedKind(t) : null,
      // The whole block message and note, on one line, for the toasts: nothing there is cut.
      msg: statusOf(t) === "blocked" ? oneLine(t.status && t.status.msg) : "",
      noteFull: oneLine(l.note),
      step: clean(l.step, 60),
      pr: clean(l.pr, 8),
      // Set with the pr label cleared once the pull request merged or closed: the coder has no work in hand, whatever its ticket.
      prDone: l.prdone === "1",
      // Set with prdone when GitHub says the pull request merged (not closed without merging).
      prMerged: l.prstate === "merged",
      round: clean(l.round, 4),
      note: clean(l.note, 60),
      // Set by the hooks while the session compacts (compact) or has just been cleared (clear).
      ctx: l.ctx === "compact" || l.ctx === "clear" ? l.ctx : "",
      // When herdr says the status last changed (ms), if it says: a person first seen idle counts the idle time from then.
      statusMs: typeof t.status_ms === "number" && Number.isFinite(t.status_ms) ? t.status_ms : null,
      withMatt: l.with_matt === "1",
      // A room Matt sent the agent to (`loh card place=`), until its next turn starts.
      place: PLACES.includes(l.place) ? l.place : "",
      // In a meeting with Matt (`loh card meeting=1`), until the label is cleared.
      meeting: l.meeting === "1",
      // `loh card matt=out`: the coordinator says Matt is away.
      matt: l.matt === "out" ? "out" : "",
    });
  }
  return out.sort((a, b) => a.name.localeCompare(b.name) || a.address.localeCompare(b.address, undefined, { numeric: true }));
}

/**
 * The command that sets the with-Matt lock on an agent. It runs in the agent's own
 * folder, because loh finds the workspace by walking up from there and herdr-app
 * itself runs outside any workspace. The raw terminal name is used, not the shortened one.
 */
export function lockCall(agent, loh) {
  return { cmd: loh || "loh", args: ["lock", agent.rawName], options: { cwd: agent.cwd || undefined, timeout: 5000 } };
}

/** Whether any agent says Matt is away (matt=out on its card). */
export function mattOutOf(crew) {
  return crew.some((a) => a.matt === "out");
}

/**
 * One render's decision about matt=out. `st` is { since, sent } (when the office first saw the label, whether `loh back` was sent
 * for it), `labelOut` whether a card says it now, `last` Matt's last sign (ms, 0 for none). Returns the next state, `out` (show him
 * away), `sendBack` (run loh back now) and `last`: the label going away, set or cleared by the coordinator, counts as Matt back
 * at his desk, so `last` is `now` then. A sign after the office first saw the label brings him back and clears it.
 */
export function mattOutStep(st, labelOut, last, now) {
  const was = st && st.since ? st : { since: 0, sent: false };
  if (!labelOut) return { st: { since: 0, sent: false }, out: false, sendBack: false, last: was.since ? now : last };
  const since = was.since || now;
  if (last > since) return { st: { since, sent: true }, out: false, sendBack: !was.sent, last };
  return { st: { since, sent: false }, out: true, sendBack: false, last };
}

/** The command that clears matt=out on an agent (loh back), run in that agent's folder: the office saw a sign of Matt. */
export function backCall(agent, loh) {
  return { cmd: loh || "loh", args: ["back", agent.rawName], options: { cwd: agent.cwd || undefined, timeout: 5000 } };
}

/** Whether Matt is out of sight: away, and at rest at the entrance (`rest` says he is not walking). */
export function hiddenAt(p, rest) {
  return !!p.out && !!rest;
}

/** The command that releases the lock when the chat closes. Same folder and name rules as lockCall. */
export function unlockCall(agent, loh) {
  return { cmd: loh || "loh", args: ["unlock", agent.rawName], options: { cwd: agent.cwd || undefined, timeout: 5000 } };
}

const MIN_SCALE = 0.2;

/**
 * Scale that fits the floor into the stage, the area main.js measures for it (the bar and the offer row are outside it; PAD px of padding all round).
 * It may drop below 1, so a narrow pane (the chat takes half the tab) shrinks the floor instead of
 * cutting it. `fits` is false only when even the smallest scale overflows: main.js then stops centring.
 */
export function fitScale(size, floor) {
  const raw = Math.min((size.width - 2 * PAD) / floor.W, (size.height - 2 * PAD) / floor.H);
  const k = Math.min(8, Math.max(MIN_SCALE, raw));
  return { k, fits: floor.W * k <= size.width - 2 * PAD + 0.5 };
}

// ---------- full-screen mode ----------

/** herdr's chrome, by the node ids in layouts/main.json. */
export const CHROME = ["sidebar", "tabs", "panel", "status"];

/** The node with this id in the shown layout, or null. */
export function findNode(node, id) {
  if (!node || typeof node !== "object") return null;
  if (node.id === id) return node;
  for (const c of Array.isArray(node.children) ? node.children : []) {
    const f = findNode(c, id);
    if (f) return f;
  }
  return null;
}

/**
 * What entering full screen does. `layout` is the shown layout (herdr's layout()), `fullscreen` the
 * window's state, `zoomed` whether the office pane is zoomed already, `siblings` whether another
 * pane shares its tab (a chat split: with none, zoom has nothing to hide). Only chrome that is
 * visible now is hidden, and only what the plan did is undone, so a bar the person had hidden
 * stays hidden. A layout that cannot be read hides nothing.
 */
export function fullscreenPlan(layout, { fullscreen, zoomed, siblings }) {
  const hide = CHROME.filter((id) => { const n = findNode(layout, id); return !!n && !n.hidden; });
  return { zoom: !!siblings && !zoomed, hide, window: !fullscreen };
}

/** The steps that undo a plan, last first: window, then each hidden node, then the zoom. */
export function restoreSteps(plan) {
  const out = [];
  if (plan.window) out.push({ window: true });
  for (const id of [...plan.hide].reverse()) out.push({ show: id });
  if (plan.zoom) out.push({ zoom: true });
  return out;
}

/**
 * What a copy of the office does at startup with a full-screen plan saved by an earlier one
 * ({ plan, pane }): "adopt" it when it is this copy's own pane (a reload), "undo" it when its pane
 * no longer exists (a crash or a restart), "leave" it when another live pane owns it, else "none".
 * A saved plan with no pane at all is "adopt"ed too: it belongs to an office run as a layout block, which has no pane.
 */
export function recoveryFor(saved, paneIds, ownPane, officeIds = []) {
  if (!saved || !saved.plan) return "none";
  // A plan with no pane belongs to an office run as a layout block, which has no pane of its own: it is live.
  if (!saved.pane) return "adopt";
  if (saved.pane === ownPane) return "adopt";
  if (!(paneIds || []).includes(saved.pane)) return "undo";
  // A copy that cannot tell which pane is its own may still be the owner's reload: it is when the
  // saved pane is the only office pane there is.
  if (!ownPane && officeIds.length === 1 && officeIds[0] === saved.pane) return "adopt";
  return "leave";
}

/**
 * What pressing Full screen does given the saved plan: "enter" with none, "adopt" a live one that
 * is this office's own (it is on already), "blocked" when another live office's plan is saved, and
 * "restore" when the saved plan's pane is gone (put its chrome back first, then press again).
 * Never "enter" over a saved plan, so the plan that knows what was hidden is not lost.
 */
export function entryFor(saved, paneIds, mine, officeIds = []) {
  const r = recoveryFor(saved, paneIds, mine, officeIds);
  return r === "none" ? "enter" : r === "adopt" ? "adopt" : r === "leave" ? "blocked" : "restore";
}

/** A restore step as the arguments of `herdr-app do`, or null for one with no command (the window). */
export function doArgs(step, pane) {
  if (step.show) return ["do", "layout.show", "--id", step.show];
  if (step.zoom && pane) return ["do", "pane.zoom", "--pane", pane];
  return null;
}

/** Everything the cached floor drawing depends on: change any of these and it is drawn again. The scale is not one of them. */
export function floorKey(L) {
  return `${L.W}|${L.H}|${L.pods.map((p) => p.repo).join(",")}`;
}

/** The name this copy of the mod is loaded under: the folder its source sits in (mods/<name>/main.js). */
export function modNameOf(url) {
  const m = /([^/]+)\/[^/]+$/.exec(String(url || ""));
  return m ? decodeURIComponent(m[1]) : "crew-office";
}

/**
 * The command that lists where each mods/<name> entry leads, so a copy can tell which entry is its own.
 * herdr may report the real folder of a symlinked mod in import.meta.url, and then the folder's name is not
 * the name the mod is loaded under. Prints "own<TAB><real dir of this source>", then "<name><TAB><real dir>" per entry.
 */
export function modScanCall(url, appHome) {
  const dir = decodeURIComponent(String(url || "").replace(/^file:\/\//, "")).replace(/\/[^/]*$/, "");
  const script = 'printf "own\\t%s\\n" "$(cd "$1" 2>/dev/null && pwd -P)"; for d in "$2"/mods/*/; do printf "%s\\t%s\\n" "$(basename "$d")" "$(cd "$d" 2>/dev/null && pwd -P)"; done';
  return { cmd: "sh", args: ["-c", script, "sh", dir, appHome], options: { timeout: 5000 } };
}

/** The name this copy is loaded under, from modScanCall's output: the mods/ entry whose real folder is this source's. `fallback` (the folder name in the URL) when none, or when it is one of several. */
export function resolveModName(fallback, out) {
  const rows = String(out || "").split("\n").map((l) => l.split("\t"));
  const own = (rows.find((r) => r[0] === "own") || [])[1];
  if (!own) return fallback;
  const names = rows.filter((r) => r[0] !== "own" && r[1] === own).map((r) => r[0]);
  return !names.length || names.includes(fallback) ? fallback : names[0];
}

/** The pane this mod (loaded as `mod`) runs in: the one named in props, else its focused pane, else null. */
export function officePane(panes, props, mod = "crew-office") {
  if (props && props.pane) return props.pane;
  const mine = (panes || []).find((p) => p.mod === mod && p.focused);
  return mine ? mine.pane : null;
}

/** True when an open chat's pane has gone (the person closed it): the lock must be released. */
export function chatGone(panes, chat) {
  return !!chat && !(panes || []).some((p) => p.pane === chat.pane);
}

export function totals(crew) {
  const n = { working: 0, blocked: 0, done: 0, idle: 0 };
  for (const a of crew) n[STATES.includes(a.status) ? a.status : "idle"] += 1;
  return n;
}
export function hash(s) {
  let h = 2166136261;
  for (let i = 0; i < s.length; i++) { h ^= s.charCodeAt(i); h = Math.imul(h, 16777619); }
  return h >>> 0;
}

// ---------- the cast ----------

// Hair, skin and shirt, from the design prototype. Anyone else gets a shirt by name.
const LOOKS = {
  scofield: ["#2a211c", "#e8b98f", "#3f5f93"], sucre: ["#16130f", "#b97a50", "#c4533a"],
  mahone: ["#8c6c4c", "#efc9a3", "#6d7d40"], sheba: ["#4a2618", "#8d5a3b", "#8e4fa8"],
  whip: ["#d8b04a", "#f0c8a0", "#2f8f8a"], amy: ["#b8432f", "#f1cfb0", "#39404f"],
  owner: ["#3a2a1f", "#d9a27a", "#e0603f"], yoda: ["#e4e1d6", "#93b36c", "#8a6e4b"],
  sara: ["#2b1d14", "#c68a62", "#3f7fbf"], opemipo: ["#141110", "#6b4630", "#d2a03a"],
  maya: ["#6a2c4a", "#e0b08c", "#e46b8f"],
};
const SHIRTS = ["#c4533a", "#6d7d40", "#8e4fa8", "#2f8f8a", "#d2a03a", "#e46b8f"];

/** Whether the shipped person of this name has long hair. */
export function isLong(name) {
  return LONG.has(String(name).toLowerCase());
}

/** [hair, skin, shirt] for a name. */
export function look(name) {
  const k = String(name).toLowerCase();
  if (LOOKS[k]) return LOOKS[k];
  return ["#2a211c", "#d9a27a", SHIRTS[hash(k) % SHIRTS.length]];
}

/** The names the office uses when the crew config says nothing (and the owner's, when no `person:` is set). */
export const DEFAULT_NAMES = { coordinator: "Scofield", reviewer: "Amy", advisor: "Yoda", teacher: "Sara", coders: ["Sucre", "Mahone", "Sheba", "Whip"], person: "" };
/** What the owner is called when no `person:` is set. */
export const OWNER_WORD = "Owner";
// Long hair belongs to the shipped person of that name, not to whoever takes the seat.
const LONG = new Set(["sheba", "amy", "sara", "maya"]);

const FIXED_IDS = ["scofield", "amy", "maya", "opemipo", "yoda", "sara", "matt", "dog"];

/**
 * Everyone who is always in the office, in the prototype's order: a seat each for the coordinator, the coders, the
 * reviewer, the advisor, the teacher and the owner, and Maya, Opemipo and the dog. `names` is namesOf's result (none
 * means the shipped names). A seat's `id` is its place in the office: the coordinator is "scofield", the reviewer "amy",
 * the advisor "yoda", the teacher "sara" and the owner "matt", whatever they are called. A coder's id is the lower-case
 * name. `key` is the lower-case name a terminal answers to, and what a person's look and photo are keyed by.
 */
export function castFor(names) {
  const n = names || DEFAULT_NAMES;
  const seat = (id, name, title, role, extra = {}) => ({ id, name, key: name.toLowerCase(), title, role, ...(LONG.has(name.toLowerCase()) ? { long: true } : {}), ...extra });
  return [
    seat("scofield", n.coordinator, "coordinator", "coordinator"),
    // A coder named like a fixed seat (the teacher, say) keeps its own id, so two people never share one.
    ...n.coders.map((c) => seat(FIXED_IDS.includes(c.toLowerCase()) ? "c:" + c.toLowerCase() : c.toLowerCase(), c, "coder", "coder")),
    seat("amy", n.reviewer, "reviewer", "reviewer"),
    { id: "maya", name: "Maya", key: "maya", title: "designer", role: "helper", long: true },
    { id: "opemipo", name: "Opemipo", key: "opemipo", title: "researcher", role: "helper" },
    seat("yoda", n.advisor, "advisor", "advisor"),
    seat("sara", n.teacher, "teacher", "teacher"),
    { id: "matt", name: n.person || OWNER_WORD, key: (n.person || "owner").toLowerCase(), title: "owner", role: "owner", headset: true },
    { id: "dog", name: "Waffles", key: "waffles", title: "office dog", role: "dog" },
  ];
}
/** The shipped cast. */
export const CAST = castFor(null);
// A terminal whose name is not in the cast but whose role label is stands in for that cast member.
const ROLE_CAST = { coordinator: "scofield", reviewer: "amy", advisor: "yoda", teacher: "sara" };

const lower = (a) => String(a.rawName || a.name || "").toLowerCase();

/** The cast id for an agent: its name when that is in the cast, else its role's stand-in, else null. */
export function castKey(agent, all = [agent], cast = CAST) {
  const name = lower(agent);
  const agents = cast.filter((c) => c.role !== "owner" && c.role !== "dog");
  const hit = agents.find((c) => c.key === name);
  if (hit) return hit.id;
  const target = ROLE_CAST[agent.role];
  if (!target) return null;
  const seatKey = agents.find((c) => c.id === target).key;
  if (all.some((a) => lower(a) === seatKey)) return null;
  const first = all.find((a) => !agents.some((c) => c.key === lower(a)) && a.role === agent.role);
  return first === agent ? target : null;
}

// ---------- the world ----------

/** The padding the office leaves round the floor inside its stage, in pixels. */
export const PAD = 8;

/** The pane's width over its height, as the floor wants it: the stage's size less the padding. */
export function aspectOf(size) {
  const w = Math.max(1, size.width - 2 * PAD);
  const h = Math.max(1, size.height - 2 * PAD);
  return Math.round((w / h) * 1000) / 1000;
}

/**
 * The floor's size for a row `minW` wide at the least (the prototype's 480, or more with many
 * repos) and an `aspect` (width over height; none or 0 keeps the prototype's). The short side grows
 * and the long side stays at its least, so the floor is never smaller than the prototype's.
 */
export function floorSize(minW, aspect) {
  if (!(aspect > 0)) return { W: minW, H: WORLD_H };
  if (aspect >= minW / WORLD_H) return { W: WORLD_H * aspect, H: WORLD_H };
  return { W: minW, H: minW / aspect };
}

/** The stage behind the floor, in the prototype's two colours (never the theme's canvas). */
export function stageBg(dark) {
  return dark ? "#0b0e14" : "#d5dae3";
}

// A room's place in the prototype (x0, y0, w0, h0) and where it is now (x, y, w, h). Everything the
// prototype puts in a room is written in prototype coordinates and moved with shiftOf, so people,
// desks and furniture keep their size and their place in the room however the room grows.
const mkRoom = (key, kind, label, row, p, door) => ({ key, kind, label, row, x0: p[0], y0: p[1], w0: p[2], h0: p[3], door, x: p[0], y: p[1], w: p[2], h: p[3], sx: 0, sy: 0, gw: 0, gh: 0 });

/**
 * How far to move a point of the prototype's room to where it is now. `ax` and `ay` say which edge
 * it keeps: 0 the left or top, 1 the right or bottom, 0.5 (the default) the middle, so a group of
 * furniture and the people at it grow away from the middle together.
 */
export function shiftOf(room, ax = 0.5, ay = 0.5) {
  return { dx: room.sx + ax * room.gw, dy: room.sy + ay * room.gh };
}

/** Which edges a decoration at a prototype point keeps: the nearest third of the room, or the middle. */
export function anchorOf(room, x, y) {
  const third = (v, lo, size) => ((v - lo) < size / 3 ? 0 : (v - lo) > (2 * size) / 3 ? 1 : 0.5);
  return { ax: third(x, room.x0, room.w0), ay: third(y, room.y0, room.h0) };
}

const mkDesk = (key, room, cx, y, side, w = 28) => ({
  key, room, cx, x: cx - w / 2, y, w, h: DESK_H, side,
  seat: { x: cx, y: side === "n" ? y - 6 : y + DESK_H + 6 },
});

// A pod of four desks centred on the room's middle: two facing south on top, two facing north below. `keys` name them
// top left, top right, bottom left, bottom right.
function podDesks(room, keys) {
  const { dx, dy } = shiftOf(room);
  const px = room.x0 + room.w0 / 2 + dx;
  return [mkDesk(keys[0], room.key, px - 15, 42 + dy, "n"), mkDesk(keys[1], room.key, px + 15, 42 + dy, "n"),
    mkDesk(keys[2], room.key, px - 15, 58 + dy, "s"), mkDesk(keys[3], room.key, px + 15, 58 + dy, "s")];
}

/**
 * The left edge, in the prototype's coordinates, of the MEET_W units the meeting room's furniture and chairs are written
 * in: in the middle of the room's plan.
 */
export const meetLeft = (room) => room.x0 + (room.w0 - MEET_W) / 2;

export function repoDesks(room) {
  return podDesks(room, [1, 2, 3, 4].map((n) => `${room.key}:${n}`));
}

/** The leads room's pod: Opemipo and Maya on top, Scofield and Amy below. Each desk's key is its person's id. */
export function leadsDesks(room) {
  return podDesks(room, ["opemipo", "maya", "scofield", "amy"]);
}

/**
 * The floor plan, from the prototype: a row of repo rooms (one per repo, four desks each), then the
 * leads room and the meeting room; a corridor; then Matt's room, kitchen, lounge, ping pong and the
 * rest room. The prototype's floor is at least 480 wide and 288 high; `aspect` (the pane's width
 * over its height) makes it match the pane. Extra width is shared across the rooms of the bottom
 * row, and in the top row across the repo rooms and the meeting room only (the leads room is always
 * LEADS_W wide); extra height across the two rows and the corridor in proportion to their height.
 * With few repos the top row would fall short of the floor's 480, so the plan itself then has wider
 * repo and meeting rooms, which the prototype's two-repo floor shows.
 */
export function worldFor(repoNames = [], aspect = 0, names = null) {
  const nm = names || DEFAULT_NAMES;
  const repos = [...new Set(repoNames)];
  const n = repos.length;
  // The plan's width for each repo room and for the meeting room.
  const side = Math.max(REPO_W, MEET_W, (BASE_W - LEADS_W) / (n + 1));
  const topW = (n + 1) * side + LEADS_W;
  const { W, H } = floorSize(Math.max(topW, BASE_W), aspect);
  const rooms = repos.map((r, i) => mkRoom("repo:" + r, "repo", r, "top", [i * side, 0, side, ROOM_H], i * side + side / 2));
  const leftEdge = n * side;
  rooms.push(mkRoom("leads", "leads", "leads", "top", [leftEdge, 0, LEADS_W, ROOM_H], leftEdge + LEADS_W / 2));
  rooms.push(mkRoom("meet", "meet", "meeting", "top", [leftEdge + LEADS_W, 0, side, ROOM_H], leftEdge + LEADS_W + side / 2));
  rooms.push(mkRoom("matt", "matt", nm.person || OWNER_WORD, "bottom", [0, ROW_Y, 96, ROW_H], 50));
  rooms.push(mkRoom("kitchen", "kitchen", "kitchen", "bottom", [96, ROW_Y, 100, ROW_H], 146));
  rooms.push(mkRoom("lounge", "lounge", "lounge", "bottom", [196, ROW_Y, 104, ROW_H], 284));
  rooms.push(mkRoom("pong", "pong", "ping pong", "bottom", [300, ROW_Y, 96, ROW_H], 348));
  rooms.push(mkRoom("rest", "rest", "rest room", "bottom", [396, ROW_Y, 84, ROW_H], 438));

  // Grow the rooms: each row's extra width is shared out, then the extra height by row.
  const extra = H - WORLD_H;
  const topH = ROOM_H + (extra * ROOM_H) / WORLD_H;
  const corrH = (ROW_Y - ROOM_H) + (extra * (ROW_Y - ROOM_H)) / WORLD_H;
  const botH = ROW_H + (extra * ROW_H) / WORLD_H;
  for (const row of ["top", "bottom"]) {
    const rs = rooms.filter((r) => r.row === row);
    const grows = rs.filter((r) => r.kind !== "leads");
    const gw = (W - rs.reduce((s, r) => s + r.w0, 0)) / grows.length;
    let x = 0;
    for (const r of rs) {
      r.gw = grows.includes(r) ? gw : 0; r.gh = (row === "top" ? topH : botH) - r.h0;
      r.x = x; r.w = r.w0 + r.gw; r.sx = r.x - r.x0;
      r.y = row === "top" ? 0 : topH + corrH; r.h = row === "top" ? topH : botH; r.sy = r.y - r.y0;
      x += r.w;
    }
  }
  const at = (r, x, y, ax = 0.5, ay = 0.5) => { const s = shiftOf(r, ax, ay); return { x: x + s.dx, y: y + s.dy }; };
  const room = (k) => rooms.find((r) => r.kind === k);
  for (const r of rooms) r.door += shiftOf(r).dx;

  const desks = [];
  for (const r of rooms.filter((x) => x.kind === "repo")) desks.push(...repoDesks(r));
  const leads = room("leads");
  desks.push(...leadsDesks(leads));
  const mattAt = at(room("matt"), 36, 194);
  const mattDesk = mkDesk("matt", "matt", mattAt.x, mattAt.y, "s", 46);

  const meet = room("meet");
  const seat = (id, x, face) => ({ ...at(meet, meetLeft(meet) + x, 50), face });
  const pts = (key, list) => list.map(([x, y]) => at(room(key), x, y));
  const spots = {
    kitchen: pts("kitchen", [[126, 216], [166, 216], [126, 246], [166, 246], [146, 206], [146, 256]]),
    // the first three are the sofa's seats: it stands against the top wall (see draw.js), so they keep to the wall as well
    lounge: [...[[214, 190], [232, 190], [250, 190]].map(([x, y]) => at(room("lounge"), x, y, 0.5, 0)), ...pts("lounge", [[210, 228], [272, 228], [226, 258], [254, 258], [284, 200]])],
    pong: pts("pong", [[318, 224], [378, 224], [332, 264], [364, 264]]),
    rest: pts("rest", [[418, 200], [458, 200], [418, 252], [458, 252]]),
  };
  // The meeting table's chairs, less the two Yoda and Sara sit in: each faces the table. Kept apart from `spots`, which
  // is the prototype's. The top and bottom chairs are each 8 from the table, so a laptop on the table is as near to either
  // as a desk's keyboard is.
  const meetingSpots = [[20, 66, "e"], [70, 66, "w"], [34, 32, "s"], [56, 32, "s"], [34, 84, "n"], [56, 84, "n"]]
    .map(([x, y, face]) => ({ ...at(meet, meetLeft(meet) + x, y), face }));
  // The meeting table, in world units: the floor draws it, and the laptops lie on its edges.
  const meetTable = { ...at(meet, meetLeft(meet) + 25, 40), w: 40, h: 36 };
  return {
    W, H, rooms, desks, mattDesk, spots, meetingSpots, meetTable,
    corr: { y: topH, h: corrH },
    // The entrance in the outer left wall: its mat, the light over it and the gap in the wall,
    // all centred on the corridor.
    // `door`: where Matt stands when he has left, and where Waffles waits for him, just inside the gap.
    door: { x: 6, y: topH + corrH / 2 },
    entrance: { y: topH + (corrH - 24) / 2, h: 24, light: { y: topH + corrH / 2 - 4, h: 8 }, gap: { y0: topH + (corrH - 24) / 2 - 2, y1: topH + (corrH + 24) / 2 + 2 } },
    bed: at(room("lounge"), 196 + 88, 270),
    meetSeats: { yoda: seat("yoda", 20, "e"), sara: seat("sara", 70, "w") },
    pods: rooms.filter((r) => r.kind === "repo").map((r) => ({ repo: r.label, px: r.x + r.w / 2 })),
  };
}

/** The room a point is in, or null in the corridor. */
export function roomAt(world, x, y) {
  if (y >= world.corr.y && y <= world.corr.y + world.corr.h) return null;
  return world.rooms.find((r) => x >= r.x && x < r.x + r.w && y >= r.y && y < r.y + r.h) || null;
}

/** The point just inside a room's door. */
export function doorInner(room) {
  return { x: room.door, y: room.row === "top" ? room.y + room.h - 10 : room.y + 10 };
}

/** The corridor lane a walker uses: a little different for each person, so two do not overlap. */
export function laneFor(id, world) {
  const mid = world && world.corr ? world.corr.y + world.corr.h / 2 : LANE_Y;
  return mid + ((hash(String(id)) % 5) - 2) * 3;
}

/**
 * The way out of a top-row pod seat and back in: sideways to the aisle 7 units outside the desk, then down it to the
 * aisle below the pod (50 below the desk's top), so no one walks over a desk. Empty for any other point.
 */
export function aisleOf(world, p) {
  const d = world.desks.find((x) => x.side === "n" && x.room !== "matt" && Math.abs(x.seat.x - p.x) < 0.01 && Math.abs(x.seat.y - p.y) < 0.01);
  if (!d) return [];
  const mid = world.rooms.find((r) => r.key === d.room);
  const left = d.cx < mid.x0 + mid.w0 / 2 + shiftOf(mid).dx;
  const x = left ? d.x - 7 : d.x + d.w + 7;
  return [{ x, y: d.seat.y }, { x, y: d.y + 50 }];
}

/** Door-to-door waypoints from one point to another (the destination is the last one). */
export function pathTo(world, id, from, to) {
  const lane = laneFor(id, world);
  const rf = roomAt(world, from.x, from.y);
  const rt = roomAt(world, to.x, to.y);
  const out = aisleOf(world, from), into = aisleOf(world, to).reverse();
  if (rf && rf === rt) return [...out, ...into, { x: to.x, y: to.y }];
  const pts = [...out];
  if (rf) { const d = doorInner(rf); pts.push(d, { x: d.x, y: lane }); } else pts.push({ x: from.x, y: lane });
  if (rt) { const d = doorInner(rt); pts.push({ x: d.x, y: lane }, d); } else pts.push({ x: to.x, y: lane });
  pts.push(...into, { x: to.x, y: to.y });
  return pts;
}

/** Waypoints as timed steps: where to, which way the walker faces, and how long it takes at `speed` units a second. */
export function legsOf(from, points, speed = WALK_SPEED) {
  const legs = [];
  let at = from;
  for (const p of points) {
    const dx = p.x - at.x;
    const dy = p.y - at.y;
    const dist = Math.hypot(dx, dy);
    if (dist < 0.01) continue;
    const face = Math.abs(dy) > Math.abs(dx) ? (dy < 0 ? "n" : "s") : (dx < 0 ? "w" : "e");
    legs.push({ x: p.x, y: p.y, face, ms: Math.round((dist / speed) * 1000) });
    at = p;
  }
  return legs;
}

/** How long a new place has to hold before the person sets off for it, in ms. */
export const GOAL_HOLD = 1000;

/**
 * One render's decision about where someone goes. `planned` is the place they are at or walking to,
 * `goal` the place the crew's state gives them now, `pending` what an earlier render saw first
 * ({ goal, since } or null). Someone sets off only once the new place has held for GOAL_HOLD ms, so a
 * state that flips back within moments (a message answered in a few seconds) moves nobody, and never
 * while they are walking: a walk is not redirected, because its movers are already running in the
 * renderer. It ends, and the new walk starts from where it ended. `wakeIn` is when to render again
 * to find out, or null when something else (the end of the walk, another change) will.
 */
export function nextGoal(pending, planned, goal, now, walking) {
  if (goal.x === planned.x && goal.y === planned.y) return { pending: null, go: false, wakeIn: null };
  const p = pending && pending.goal.x === goal.x && pending.goal.y === goal.y ? pending : { goal, since: now };
  const left = GOAL_HOLD - (now - p.since);
  if (left > 0) return { pending: p, go: false, wakeIn: left };
  if (walking) return { pending: p, go: false, wakeIn: null };
  return { pending: null, go: true, wakeIn: null };
}

/** How long a whole walk takes, in ms. */
export function walkMs(legs) {
  return legs.reduce((s, l) => s + l.ms, 0);
}

/**
 * A walk as one chain of nested movers, so the whole walk can be handed to the renderer at once. Link i
 * moves by (dx, dy) from where link i-1 left it, `ms` long, starting `delay` ms in (the sum of the legs
 * before it). The links add up to the walk; the renderer's own clock times every corner, so no timer
 * has to land on time for the walker not to stop. There are always `slots` links, the spare ones
 * going nowhere, so the same elements are drawn whether or not someone is walking. A walk with more
 * legs than slots ends its last link at the goal in one go.
 */
export function walkChain(from, legs, slots = 6) {
  const links = [];
  let at = from, delay = 0;
  legs.forEach((leg, i) => {
    if (i < slots) {
      links.push({ dx: leg.x - at.x, dy: leg.y - at.y, delay, ms: leg.ms });
    } else {
      const last = links[slots - 1];
      last.dx = leg.x - (at.x - last.dx); last.dy = leg.y - (at.y - last.dy); last.ms += leg.ms;
    }
    at = leg; delay += leg.ms;
  });
  while (links.length < slots) links.push({ dx: 0, dy: 0, delay: 0, ms: 1 });
  return { from, links };
}

/** Where a walker is `elapsed` ms into a walk, and which leg `i` that is (legs.length once it has arrived). */
/**
 * On a frame drawn without walking (a new scale or floor), where someone stays instead of being put at `goal`:
 * where they stand now, carried onto the new floor `L` (from `Lold`, the floor of their walk record), when
 * their place changed in this render or they were still walking. Null: put them at `goal`, as before.
 * `w` is main.js's walk record { at, goal, from, legs, t0 }.
 */
export function snapStay(w, goal, now, Lold, L) {
  if (!w || !w.goal || !Lold || !L) return null;
  const walking = w.legs && w.legs.length > 0;
  const was = carryPoint(w.goal, Lold, L);
  const moved = Math.abs(was.x - goal.x) > 0.5 || Math.abs(was.y - goal.y) > 0.5;
  if (!moved && !walking) return null;
  return carryPoint(walking ? posAt(w.from, w.legs, now - w.t0) : w.at, Lold, L);
}

/**
 * A point of floor `Lold` on floor `L`: a point in a room moves with that room's middle, as the room's own
 * furniture and seats do (shiftOf); a point outside every room (the corridor) keeps its share of the floor.
 */
export function carryPoint(p, Lold, L) {
  const r = (Lold.rooms || []).find((q) => p.x >= q.x && p.x <= q.x + q.w && p.y >= q.y && p.y <= q.y + q.h);
  const n = r && (L.rooms || []).find((q) => q.key === r.key);
  if (r && n) {
    const a = shiftOf(r), b = shiftOf(n);
    return { x: p.x - a.dx + b.dx, y: p.y - a.dy + b.dy };
  }
  return { x: (p.x * L.W) / Lold.W, y: (p.y * L.H) / Lold.H };
}

export function posAt(from, legs, elapsed) {
  let at = from, t = elapsed;
  for (let i = 0; i < legs.length; i++) {
    const l = legs[i];
    if (t < l.ms) {
      const f = Math.max(0, t) / l.ms;
      return { x: at.x + (l.x - at.x) * f, y: at.y + (l.y - at.y) * f, i };
    }
    t -= l.ms; at = l;
  }
  return { x: at.x, y: at.y, i: legs.length };
}

/**
 * The stage's size as the next render should see it. herdr reports a size only after a layout, so for
 * one render after the panel opens or closes the size is still the old one: it is out by the panel's
 * width. `measuredWith` is whether the panel was showing when the size was measured.
 */
export function stageSize(size, measuredWith, showPanel, panelW) {
  if (!!measuredWith === !!showPanel) return size;
  const width = Math.max(1, size.width + (showPanel ? -panelW : panelW));
  return { width, height: size.height };
}

export const PANEL_DEFAULT = 360;
export const PANEL_MIN = 260;

/** A panel width kept inside its limits: PANEL_MIN up to half of `total` (the office pane's width). Anything that is not a number is the default. */
export function clampPanelW(w, total) {
  if (typeof w !== "number" || !Number.isFinite(w)) return PANEL_DEFAULT;
  const max = Math.max(PANEL_MIN, Math.floor((total || 0) / 2));
  return Math.min(max, Math.max(PANEL_MIN, Math.round(w)));
}

/** Where a crew's panel width is kept (shared state, so a reload keeps it). */
export function panelWidthKey(crew) {
  return `crew-office.panel-width.${crew || ""}`;
}

/** Where the lights choice is kept (shared state, so a reload and a restart keep it). One for the office, not per crew. */
export const LIGHTS_KEY = "crew-office.lights";

/** The remembered lights choice, read back: on unless it was saved as off. */
export function lightsFrom(saved) {
  return saved !== "off";
}

/** Where the stamp of the last `loh office lights` choice applied is kept: one for the office, like the choice itself. */
export const LIGHTS_SEEN_KEY = "crew-office.lights-seen";

/**
 * The lights choice `loh office lights on|off` made, read from `loh office-ping`'s output, which carries the line
 * `lights <on|off> <stamp>`. Gives { on, stamp } when the stamp is larger than the one already applied (`seen`), else null:
 * a missing, malformed, already applied or older record changes nothing. The stamp is kept as text (it is nanoseconds).
 */
export function lightsSignal(out, seen) {
  for (const line of String(out || "").split("\n")) {
    const m = /^lights (on|off) (\d+)$/.exec(line.trim());
    if (m) {
      const was = /^\d+$/.test(String(seen == null ? "" : seen)) ? BigInt(seen) : 0n;
      return BigInt(m[2]) > was ? { on: m[1] === "on", stamp: m[2] } : null;
    }
  }
  return null;
}

/**
 * The chime setting `loh office-ping` reports as the line `chime <on|off>` (the button shows it, so a change made with
 * `loh chime` in a terminal shows within one ping). Gives true (on), false (off), or null when there is no such line.
 */
export function chimeSignal(out) {
  for (const line of String(out || "").split("\n")) {
    const m = /^chime (on|off)$/.exec(line.trim());
    if (m) return m[1] === "on";
  }
  return null;
}

/** The command the Chime button runs: `loh chime on|off`, in an agent's folder so loh finds the workspace. */
export function chimeCall(on, agent, loh) {
  return { cmd: loh || "loh", args: ["chime", on ? "on" : "off"], options: { cwd: (agent && agent.cwd) || undefined, timeout: 5000 } };
}

/** The command that plays the chime once: `loh chime play`, in an agent's folder so loh finds the workspace. */
export function chimePlayCall(agent, loh) {
  return { cmd: loh || "loh", args: ["chime", "play"], options: { cwd: (agent && agent.cwd) || undefined, timeout: 5000 } };
}

/** The value to save for a lights choice. */
export function lightsValue(on) {
  return on ? "on" : "off";
}

/**
 * The window that shows an agent's own terminal over the whole herdr window: a slim bar from this
 * mod (its Back button, and the unlock when the window goes) above the terminal block.
 * Esc goes to the terminal, as herdr documents for windows with terminals, so the bar is the way back.
 */
export function fullTerminalOverlay(agent, loh, termId, mod = "crew-office") {
  return {
    kind: "window",
    key: `${mod}-terminal`,
    width: 1,
    height: 1,
    at: { x: 0, y: 0 },
    layout: {
      type: "column",
      children: [
        { type: "block", size: { px: 34 }, content: { mod, props: { terminalBar: true, termId: termId || null, loh: loh || null, agent: { address: agent.address, name: agent.name, rawName: agent.rawName, cwd: agent.cwd || null } } } },
        { type: "block", content: { terminal: agent.address } },
      ],
    },
  };
}

/**
 * Who holds an agent's with-Matt lock: the docked chat and a full-terminal window, each by an id. The first
 * holder sets the lock and the last one to go releases it. `state` is { address: [ids] }, kept in module state (main.js holds it), shared by every copy of this source.
 */
const idsOf = (state, address) => {
  const v = state && typeof state === "object" ? state[address] : null;
  return Array.isArray(v) ? v : [];
};

export function holdersAcquire(state, address, id) {
  const cur = idsOf(state, address);
  return { state: { ...(state || {}), [address]: cur.includes(id) ? cur : [...cur, id] }, lock: cur.length === 0 };
}

export function holdersRelease(state, address, id) {
  const cur = idsOf(state, address);
  const next = cur.filter((x) => x !== id);
  const out = { ...(state || {}) };
  if (next.length) out[address] = next; else delete out[address];
  return { state: out, unlock: cur.includes(id) && next.length === 0 };
}

/** The id of a full-terminal window opened by the copy loaded as `mod`: it names the copy, so copies do not see each other's windows. */
export function termId(mod, unique) {
  return `term-${mod}:${unique}`;
}

/** Whether a full-terminal window is open (for `address`, or for anyone when it is left out). Its ids start with "term-"; with `mod`, only that copy's windows count. */
export function termHeld(state, address, mod) {
  const prefix = mod === undefined ? "term-" : `term-${mod}:`;
  const lists = state && typeof state === "object" ? (address ? [state[address]] : Object.values(state)) : [];
  return lists.some((l) => Array.isArray(l) && l.some((i) => String(i).startsWith(prefix)));
}

/** One queue per key: each call starts when the one before it has finished, and a failure does not stop the ones after. */
export function serialQueue() {
  const tails = new Map();
  return (key, fn) => {
    const next = (tails.get(key) || Promise.resolve()).then(fn).catch(() => {});
    tails.set(key, next);
    return next;
  };
}

// ---------- who stands where ----------


// How long someone sits at their desk after their turn ends before going to the kitchen or the lounge.
export const IDLE_MS = 3 * 60 * 1000;
// A coder waiting on a review sits in the kitchen this long before ping pong, or PONG_LONE when someone plays alone.
export const PONG_AFTER = 15000;
export const PONG_LONE = 2000;
// After a clear, someone rests this long (zz) and then goes to the lounge.
export const REST_MS = 4000;

// Naps (ticket #167): anyone idle this long since their last turn lies down in the rest room, for at most NAP_MAX_MS.
export const NAP_AFTER_MS = 60 * 60 * 1000;
export const NAP_MAX_MS = 90 * 60 * 1000;
/** At most this many sleep at once; compaction, a clear and a sent agent count toward it, and are never bumped by a nap. */
export const NAP_BEDS = 3;

/** The idle time in ms from a setting in minutes (a number or a numeric string). Anything else gives IDLE_MS. */
export function idleMsOf(minutes) {
  const n = typeof minutes === "string" && minutes.trim() !== "" ? Number(minutes) : minutes;
  return typeof n === "number" && Number.isFinite(n) && n > 0 ? Math.round(n * 60000) : IDLE_MS;
}

/** The idle time in ms: the mod's `idleMinutes` prop when it is a positive number, else the workspace's setting, else IDLE_MS. */
export function pickIdleMs(prop, setting) {
  const ok = (v) => (typeof v === "number" || (typeof v === "string" && v.trim() !== "")) && Number.isFinite(Number(v)) && Number(v) > 0;
  return idleMsOf(ok(prop) ? prop : setting);
}

/** `idle_minutes` from `loh status --settings` output (a JSON object), or undefined. */
export function idleMinutesOf(text) {
  let v;
  try { v = JSON.parse(text); } catch { return undefined; }
  const n = v && typeof v === "object" ? v.idle_minutes : undefined;
  return typeof n === "number" && Number.isFinite(n) && n > 0 ? n : undefined;
}

// Matt's hands are on the keys this long after his last sign of activity (the prototype's away time is 20 s), and he stays
// seated at his desk, not typing, until MATT_SEAT_HOLD after it, before he goes to the lounge.
export const TYPING_HOLD = 20000;
export const MATT_SEAT_HOLD = 180000;

/**
 * Whether Matt is typing in herdr: `last` is when his last sign of activity was (0 for none). A mod sees keys only in its
 * own views, so a sign is a key in the office's message box, a click on a person, or herdr's focus moving onto the
 * terminal of an agent he opened from the office (see main.js). Never a key typed in a terminal.
 */
export function mattTypingAt(now, last) {
  return typeof last === "number" && last > 0 && now - last < TYPING_HOLD;
}

/** Whether Matt is still at his desk: within MATT_SEAT_HOLD of his last sign, typing or not. */
export function mattSeatedAt(now, last) {
  return typeof last === "number" && last > 0 && now - last < MATT_SEAT_HOLD;
}

/** Whether someone is at rest on their goal: standing exactly on it and not walking. Where the layout puts someone is
 * where they are going; only this says they are there. */
export function restAt(at, goal, walking) {
  return !walking && !!at && !!goal && at.x === goal.x && at.y === goal.y;
}

/**
 * What a room puts on someone (the kitchen's mug, the table's paddle, the place at the table, the meeting room's laptop) as
 * drawn: it follows where they stand, as the screens do, and not where the layout is sending them, which changes up to
 * GOAL_HOLD before they set off. `prev` is what was drawn for them last; `p` the layout's look; `rest` that they stand on
 * their goal; `walking` that they are on their way. A first sight takes the layout's. The laptop stays on the table, so
 * nobody who is walking has one. `lapFace` is the way the chair it was put down at faces: before they set off, the layout
 * already gives the next chair's.
 */
export function standLook(prev, p, rest, walking = false) {
  const look = rest || !prev ? { mug: !!p.mug, paddle: p.paddle || 0, spot: p.spot || null, laptop: !!p.laptop, lapFace: p.laptop ? p.face : null } : prev;
  return walking && look.laptop ? { ...look, laptop: false, lapFace: null } : look;
}

/** Whether a rally is on: both table places are held by people who stand there (`look` from standLook, `walking`). */
export function rallyOf(people) {
  return people.filter((q) => !q.walking && (q.look.spot === "pong:0" || q.look.spot === "pong:1")).length === 2;
}

/**
 * The screens as they are seen: a desk's screen is lit as `work` only while its owner is at rest on their seat (`rest` is
 * a set of person ids to true), dim otherwise. Matt's monitors (`screens.matt`) follow the same rule. Other states
 * (a blocked agent's perm, question or esc screen) stay as the layout gives them.
 */
export function screensSeen(L, rest) {
  const out = { ...L.screens };
  for (const p of L.people) {
    if (p.desk && p.desk in out) out[p.desk] = screenAtRest(out[p.desk], rest[p.id]);
  }
  out.matt = screenAtRest(out.matt, rest.matt);
  return out;
}

/** A screen (a desk's, or a meeting-room laptop's) as seen: `work` only while its owner is at rest on their seat. */
export function screenAtRest(screen, rest) {
  return screen === "work" && !rest ? "dim" : screen;
}

// What the screen in front of someone shows for their state: work, a blocked agent's perm, q or esc, else dim.
const screenOf = (p) => (p.state === "working" ? "work" : p.state === "blocked" ? (p.kind === "permission" ? "perm" : p.kind === "question" ? "q" : "esc") : "dim");

/** Whether herdr's focus has just moved onto one of `open` (addresses of terminals opened from the office): the last focus was elsewhere. */
export function focusArrived(focusedTerminal, lastFocus, open) {
  return !!focusedTerminal && focusedTerminal !== lastFocus && (open || []).includes(focusedTerminal);
}

/**
 * How often the office asks GitHub whether the waiting coders' pull requests are still open: one `gh pr view` per coder
 * with a pr label (none when nobody waits), every 2 minutes, in the background, never in a render. A pull request merged
 * or closed by someone else ends the wait within that time; the coder's own merge or close ends it at once (the hook).
 */
export const PRS_EVERY_MS = 120000;
// How often the repo list is read again, whatever else changed: a manifest edit changes no key the office sees.
export const REPOS_EVERY_MS = 60000;

/** The command that has loh clear the pr label of every coder whose pull request ended. Same folder rules as reposCall. */
export function prsCall(agent, loh) {
  return { cmd: loh || "loh", args: ["status", "--prs"], options: { cwd: (agent && agent.cwd) || undefined, timeout: 30000 } };
}

/** The command that reads the workspace's settings. Same folder rules as reposCall. */
export function settingsCall(agent, loh) {
  return { cmd: loh || "loh", args: ["status", "--settings"], options: { cwd: (agent && agent.cwd) || undefined, timeout: 5000 } };
}

/**
 * What layoutCrew remembers between renders, so that people keep their places: when each person's turn ended (the
 * idle time counts from there), when a waiting coder sat down, when a clear began, and the spot and desk each person
 * held last time. Whoever is no longer in the office is forgotten. Keep one per office, never share it.
 */
export function newMemory() {
  return { act: new Map(), wait: new Map(), cleared: new Map(), prs: null, merged: new Map(), spots: new Map(), nap: new Map(), napped: new Map(), last: new Map(), born: null, desks: new Map(), pos: new Map(), desk: new Map(), wander: new Map(), dog: null, rand: null };
}

/** How long Yoda and Sara stay in a room with no session, and how long Waffles sleeps between walks: 5 to 15 minutes, random each time. */
export const WANDER_MIN = 5 * 60000;
export const WANDER_MAX = 15 * 60000;
/** How long Waffles stays at each stop of a walk, in ms. */
export const DOG_STOP_MS = 30000;
/** A small seeded random source (mulberry32), for tests and for layouts given none: the same seed gives the same numbers. */
export function seededRand(seed = 1) {
  let a = seed | 0;
  return () => {
    a = (a + 0x6D2B79F5) | 0;
    let t = Math.imul(a ^ (a >>> 15), 1 | a);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}
const WANDER_ROOMS = ["lounge", "kitchen", "pong"];

// A random wait of 5 to 15 minutes, in ms.
const nextWander = (rand) => Math.round(WANDER_MIN + rand() * (WANDER_MAX - WANDER_MIN));

/**
 * Where someone with no session who wanders (Yoda, Sara) is now: the chain of rooms to take a spot from. Each stay is a
 * one-shot wake time pushed on `wakes`; at its end they move to another of the lounge, the kitchen and ping pong, never
 * the meeting room (that is for a real meeting). Nothing repeats on a timer: the next move is only known to the next render.
 */
function wanderChain(mem, id, now, rand, wakes) {
  let w = mem.wander.get(id);
  if (!w) w = { room: WANDER_ROOMS[Math.floor(rand() * WANDER_ROOMS.length)], until: now + nextWander(rand) };
  else if (now >= w.until) {
    const others = WANDER_ROOMS.filter((r) => r !== w.room);
    w = { room: others[Math.floor(rand() * others.length)], until: now + nextWander(rand) };
  }
  mem.wander.set(id, w);
  wakes.push(w.until - now);
  return w.room === "pong" ? ["pong", "lounge", "kitchen"] : w.room === "kitchen" ? KITCHEN : AWAY;
}

/**
 * Waffles: asleep on her bed until her next walk (5 to 15 minutes after the last one began), then one or two stops among
 * Matt's room, the kitchen and the lounge, DOG_STOP_MS each, and back to bed. Returns { stop } (a point and the way she faces)
 * while she is on a walk, else null. Her wake times go on `wakes`.
 */
function dogWalk(mem, now, rand, wakes, stops) {
  let d = mem.dog;
  if (!d) d = mem.dog = { next: now + nextWander(rand), trip: null };
  if (d.trip && now >= d.trip.until) {
    d.trip.i += 1;
    if (d.trip.i >= d.trip.stops.length) d.trip = null; else d.trip.until = now + DOG_STOP_MS;
  }
  if (!d.trip && now >= d.next) {
    const pool = [0, 1, 2];
    const picked = [];
    for (let n = 1 + Math.floor(rand() * 2); n > 0; n--) picked.push(pool.splice(Math.floor(rand() * pool.length), 1)[0]);
    d.trip = { stops: picked, i: 0, until: now + DOG_STOP_MS };
    d.next = now + nextWander(rand);
  }
  wakes.push((d.trip ? d.trip.until : d.next) - now);
  return d.trip ? stops[d.trip.stops[d.trip.i]] : null;
}

// Who `loh start <name>` can start: the standing personas that are not Scofield and Amy.
const PERSONAS = ["yoda", "sara", "maya", "opemipo"];
const AWAY = ["lounge", "kitchen"];
const KITCHEN = ["kitchen", "lounge"];

/**
 * Everyone, placed from real state. All twelve are always there. Where each stands (ticket #26):
 *  - a session that is open: at its own desk while working, blocked, or after its turn ends. Scofield, Amy, Yoda,
 *    Sara, Maya, Opemipo and a coder with no ticket go to the lounge once idle for `idleMs` (the kitchen when the lounge is full);
 *    a coder with a ticket stays at its desk;
 *  - a coder with a PR and no work in hand is waiting on its review: in the kitchen with a mug, at ping pong after
 *    about 15 s (2 s when someone plays alone); one that has escalated (its note starts with "escalation:", set by `loh card`) is at ping pong at once;
 *  - compacting (label ctx=compact) or clearing (ctx=clear): the rest room, zz; a compaction ends at the desk, a
 *    clear ends in the lounge after REST_MS;
 *  - idle for NAP_AFTER_MS (an hour), anyone the office draws but Matt and Waffles, with a session (a coder with a ticket too) or
 *    without (the hour counts from the last turn the office saw, else from when the office started): the rest room, zz, for at
 *    most NAP_MAX_MS, then their usual idle place (the lounge, or the wander for Yoda and Sara), and a new nap after another
 *    NAP_AFTER_MS idle, a turn or not; a new turn wakes them at once. Never in a meeting or a room Matt chose, at most NAP_BEDS at
 *    once together with compaction, clear and sent agents (first to reach the hour first);
 *  - a coder whose pull request it just saw merge (the pr label gone, prstate=merged): its usual idle place (lounge or
 *    kitchen) once its turn ends, never the rest room; its desk is free as soon as the pr label is gone;
 *  - no session: the lounge (Yoda and Sara wander), or a nap, as above;
 *  - Matt out (`opts.mattOut`): at the entrance, gone from the floor, Waffles on her bed (at the entrance while an agent is blocked);
 *  - Matt at his desk while `mattTyping`, else away in the lounge; Waffles on her bed, or beside Matt while an agent is blocked.
 * Places are kept: `opts.mem` (see newMemory) remembers every desk and spot, and only someone who arrives or leaves
 * moves. `opts.now` is the time in ms and `opts.idleMs` the idle time. `wakeIn` in the result is when time alone changes
 * something next (ms), or null.
 * `aspect` is the pane's width over its height (see aspectOf); the floor is made to match it.
 * Repo rooms come from `repoList` (the manifest), then any repo a coder's task names.
 */
export function layoutCrew(crew, repoList = [], aspect = 0, opts = {}) {
  const now = typeof opts.now === "number" ? opts.now : 0;
  const idleMs = opts.idleMs > 0 ? opts.idleMs : IDLE_MS;
  const mem = opts.mem || newMemory();
  if (mem.born === null) mem.born = now; // when this office started, for someone it never saw take a turn
  // The office passes Math.random; with none given the numbers are fixed, so a layout is the same every time.
  const rand = typeof opts.rand === "function" ? opts.rand : (mem.rand ||= seededRand(1));
  const extraRepos = [...new Set(crew.filter((a) => a.role === "coder" && a.repo).map((a) => a.repo))].filter((r) => !repoList.includes(r)).sort();
  const world = worldFor([...repoList, ...extraRepos], aspect, opts.names);
  const cast = castFor(opts.names);
  const { desks, rooms } = world;
  const spots = { ...world.spots, meeting: world.meetingSpots };
  const deskBy = new Map(desks.map((d) => [d.key, d]));
  const repoRooms = rooms.filter((r) => r.kind === "repo");

  const byCast = new Map();
  const extras = [];
  for (const a of crew) {
    const k = castKey(a, crew, cast);
    if (k) byCast.set(k, a); else extras.push(a);
  }

  // Everyone as a record, before they are placed.
  const people = cast.map((c) => ({ ...c, agent: byCast.get(c.id) || null }));
  for (const a of extras) people.push({ id: "x:" + a.address, name: a.name, title: a.role || "agent", role: a.role === "coder" ? "coder" : "extra", agent: a });
  for (const p of people) {
    p.running = !!p.agent;
    p.state = p.agent ? p.agent.status : "off";
    p.kind = p.agent ? p.agent.kind : null;
    p.dim = !p.running && p.id !== "matt" && p.id !== "dog" && !PERSONAS.includes(p.id);
    p.desk = null; p.place = null; p.face = "s"; p.spot = null; p.mug = false; p.paddle = 0; p.laptop = false; p.dir = 1; p.mode = null;
  }
  const by = (id) => people.find((p) => p.id === id);
  const wakes = [];
  for (const id of [...mem.wander.keys()]) if (by(id) && by(id).running) mem.wander.delete(id);

  // When each turn ended. Someone is busy while working or blocked or changing context; the idle time counts from the
  // render that first saw them not busy, and a done that turns idle does not restart it. Not seen before: counted from now.
  const live = new Set(people.filter((p) => p.agent).map((p) => p.id));
  for (const id of [...mem.act.keys()]) if (!live.has(id)) mem.act.delete(id);
  for (const p of people) {
    if (!p.agent) continue;
    const a = p.agent;
    p.busy = a.status === "working" || a.status === "blocked";
    const active = p.busy || !!a.ctx;
    const prev = mem.act.get(p.id);
    if (active) mem.act.set(p.id, { busy: true, since: now });
    else if (!prev) mem.act.set(p.id, { busy: false, since: a.statusMs !== null && a.statusMs <= now ? a.statusMs : now });
    else if (prev.busy) mem.act.set(p.id, { busy: false, since: now });
    p.idleFor = active ? 0 : now - mem.act.get(p.id).since;
    // place=desk (back to your seat): the idle time counts from when the label was first seen, if that is later than the turn's end.
    if (a.place === "desk" && !p.busy) {
      if (!mem.desk.has(p.id)) mem.desk.set(p.id, now);
      p.idleFor = Math.min(p.idleFor, now - mem.desk.get(p.id));
    } else mem.desk.delete(p.id);
    p.recent = p.idleFor < idleMs;
    mem.last.set(p.id, mem.act.get(p.id).since); // the last turn the office saw, kept after the session ends
  }

  // A merge seen: a coder whose pr label was there at the last render and is gone, with the pull request merged. It goes to
  // its usual idle place once its turn is over (below). The first render only records the labels, so a pull request
  // that merged before the office opened sends nobody to rest.
  if (mem.prs) {
    for (const p of people) { const a = p.agent; if (a && mem.prs.get(p.id) && !a.pr && a.prDone && a.prMerged) mem.merged.set(p.id, null); }
  }
  mem.prs = new Map(people.filter((p) => p.agent).map((p) => [p.id, p.agent.pr]));
  for (const id of [...mem.merged.keys()]) if (!live.has(id) || by(id).agent.pr) mem.merged.delete(id);

  // Each running person's mode: what they are doing, which says where they are.
  const stillWait = new Set();
  for (const p of people) {
    if (!p.agent) continue;
    const a = p.agent;
    const ticket = a.repo !== "" && !(a.prDone && !a.pr);
    // A meeting holds whatever the agent is doing: working, idle, compacting or finished.
    if (a.meeting) { p.mode = "meeting"; mem.cleared.delete(p.id); continue; }
    if (a.ctx === "compact") { p.mode = "rest"; mem.cleared.delete(p.id); continue; }
    if (a.ctx === "clear") {
      if (!mem.cleared.has(p.id)) mem.cleared.set(p.id, now);
      const left = REST_MS - (now - mem.cleared.get(p.id));
      if (left > 0) { p.mode = "rest"; wakes.push(left); } else p.mode = "lounge";
      continue;
    }
    mem.cleared.delete(p.id);
    // Matt sent the agent to a room: honoured once its turn has ended, and held until the next turn starts.
    if (!p.busy && a.place && a.place !== "desk") { p.mode = "go:" + a.place; continue; }
    // A merger goes to the lounge or the kitchen once its turn ends; while it works (it cleans up) it keeps its desk.
    // Its next turn after that is ordinary work again.
    if (mem.merged.has(p.id)) {
      if (!p.busy) {
        // The turn is over: the merger goes to its desk, if it is not there, and the confetti goes off on arrival (the office
        // calls cheerDone then); after that it goes to its usual idle place. Not for longer than CHEER_MAX_MS.
        let m = mem.merged.get(p.id);
        if (m === null) { m = { at: now }; mem.merged.set(p.id, m); }
        if (m !== true && now - m.at < CHEER_MAX_MS) { p.mode = "deskfree"; wakes.push(CHEER_MAX_MS - (now - m.at)); continue; }
        mem.merged.set(p.id, true); p.mode = "away"; continue;
      }
      if (mem.merged.get(p.id) === true) mem.merged.delete(p.id);
    }
    const sitting = p.busy || p.recent;
    if (!p.busy && p.recent && !(p.role === "coder" && ticket)) wakes.push(idleMs - p.idleFor);
    if (p.role === "coder") {
      if (ticket) p.mode = p.busy || (a.place === "desk" && p.recent) ? "desk" : /^escalation:/.test(a.note) ? "esc" : a.pr ? "wait" : "desk";
      else p.mode = sitting ? "deskfree" : "away";
    } else if (["scofield", "amy", "yoda", "sara", "maya", "opemipo"].includes(p.id)) p.mode = sitting ? "home" : "away";
    else p.mode = "away";
    if (p.mode === "wait") stillWait.add(p.id);
  }
  // Naps (tickets #167, #176). Everyone the office draws, with a session or without, lies down in the rest room after an hour
  // idle, the longest idle first (first come, first served), while fewer than NAP_BEDS sleep, naps and compaction, clear and sent
  // agents together. Not Matt or Waffles, and a meeting, a compaction or a room Matt chose wins (their mode is not one of the
  // kinds below). With a session the hour counts from the end of the last turn; without one, from the last turn the office saw,
  // or from when the office started if it never saw one. A nap ends at NAP_MAX_MS (the usual idle place: the lounge, or the
  // wander for Yoda and Sara) or with the next turn. After waking, someone who stays idle naps again NAP_AFTER_MS later, a turn
  // or not: `napped` keeps the turn and when the nap ended. A new turn restarts the hour.
  // Limit: the memory lives in the open office, so a reload forgets it and may restart the 90 minutes.
  {
    const kinds = ["home", "away", "deskfree", "desk", "wait", "esc"];
    // A merger whose confetti has not gone off yet is at its desk for it (mem.merged, see above): the merge wins over a nap.
    const cheering = (p) => mem.merged.has(p.id) && mem.merged.get(p.id) !== true;
    const sleeper = (p) => p.id !== "matt" && p.id !== "dog" && !cheering(p) && (p.agent ? kinds.includes(p.mode) && !p.busy : true);
    const turn = (p) => (p.agent ? mem.act.get(p.id).since : mem.last.has(p.id) ? mem.last.get(p.id) : -1);
    const idleOf = (p) => { const n = mem.napped.get(p.id); return n && n.turn === turn(p) ? now - n.at : p.agent ? p.idleFor : now - (mem.last.has(p.id) ? mem.last.get(p.id) : mem.born); };
    // The merge counted as the end of a nap: after the confetti the hour starts again (it does not nap at once for the hour it was idle).
    for (const p of people) {
      const n = mem.napped.get(p.id);
      if (p.agent && mem.merged.get(p.id) === true && (!n || n.turn !== turn(p))) mem.napped.set(p.id, { turn: turn(p), at: now });
    }
    for (const [id, n] of [...mem.nap]) {
      const p = by(id);
      if (!p || !sleeper(p) || turn(p) !== n.turn) mem.nap.delete(id);
      else if (now - n.since >= NAP_MAX_MS) { mem.nap.delete(id); mem.napped.set(id, { turn: n.turn, at: now }); }
    }
    // kept through a meeting or a room Matt chose (no turn): the 60 minutes after waking go on, and only a new turn restarts them
    for (const [id, n] of [...mem.napped]) { const p = by(id); if (!p || turn(p) !== n.turn) mem.napped.delete(id); }
    const fixed = people.filter((p) => p.agent && (p.mode === "go:rest" || p.mode === "rest")).length;
    // Compaction, a clear and a sent agent always get a bed: the napper who lay down last gets up and goes to its usual place.
    const byLatest = [...mem.nap].sort((a, b) => b[1].since - a[1].since || (a[0] < b[0] ? 1 : -1));
    for (const [id] of byLatest) if (mem.nap.size + fixed > NAP_BEDS) mem.nap.delete(id);
    const room = NAP_BEDS - fixed - mem.nap.size;
    const ready = people.filter((p) => sleeper(p) && !mem.nap.has(p.id) && idleOf(p) >= NAP_AFTER_MS)
      .sort((a, b) => idleOf(b) - idleOf(a) || (a.id < b.id ? -1 : 1));
    for (const p of ready.slice(0, Math.max(0, room))) mem.nap.set(p.id, { since: now, turn: turn(p) });
    for (const p of people) {
      const n = mem.nap.get(p.id);
      if (n) { p.mode = "rest"; p.napping = true; stillWait.delete(p.id); wakes.push(NAP_MAX_MS - (now - n.since)); }
      else if (sleeper(p) && idleOf(p) < NAP_AFTER_MS) wakes.push(NAP_AFTER_MS - idleOf(p));
    }
  }
  for (const id of [...mem.wait.keys()]) if (!stillWait.has(id)) mem.wait.delete(id);
  for (const id of [...mem.cleared.keys()]) if (!live.has(id)) mem.cleared.delete(id);

  // The coders' free desks in each repo room: all four, for the leads have their own room.
  const slots = new Map(repoRooms.map((r) => [r.key, repoDesks(r).map((d) => d.key)]));

  const sit = (p, d) => { p.desk = d.key; p.place = "desk"; p.x = d.seat.x; p.y = d.seat.y; p.face = d.side === "n" ? "s" : "n"; };
  const coders = people.filter((p) => p.role === "coder" && p.agent);
  const seeks = (c) => c.mode === "desk" || c.mode === "deskfree";
  // Desks stay with whoever held them: a coder with a task keeps its desk in its own room, and a coder who joins takes
  // a free one, so nobody slides. Then a working or blocked coder with none takes a free desk in the first room that has
  // one; if every desk is held, it takes the desk of a coder who is not working or blocked (who goes to the kitchen,
  // ping pong or lounge instead), never the lounge for itself.
  // A coder with no task who only sits there after its turn takes a free desk, and never takes one from anyone.
  const free = (key) => [...slots.values()].find((l) => l.includes(key));
  const take = (p, list, key) => { list.splice(list.indexOf(key), 1); p.desk = key; };
  // A merger gone to the lounge has handed its desk back: the next coder can take it.
  const ticketed = coders.filter((c) => c.agent.repo && !(c.mode === "away" && mem.merged.has(c.id)));
  for (const p of ticketed) {
    const list = slots.get("repo:" + p.agent.repo), held = mem.desks.get(p.id);
    if (list && held && list.includes(held)) take(p, list, held);
  }
  for (const p of ticketed.filter((c) => !c.desk)) { const list = slots.get("repo:" + p.agent.repo); if (list && list.length) { p.desk = list[0]; list.shift(); } }
  const seekers = coders.filter((c) => !c.desk && seeks(c)).sort((a, b) => Number(b.busy) - Number(a.busy));
  for (const p of seekers) {
    const held = mem.desks.get(p.id);
    const heldList = held ? free(held) : null;
    if (heldList) { take(p, heldList, held); continue; }
    const list = [...slots.values()].find((l) => l.length);
    if (list) { p.desk = list.shift(); continue; }
    if (!p.busy) continue;
    const victim = [...coders].reverse().find((c) => c.desk && !c.busy);
    if (victim) { p.desk = victim.desk; victim.desk = null; }
  }
  mem.desks = new Map(coders.filter((c) => c.desk).map((c) => [c.id, c.desk]));

  // Matt: at his desk only while he is typing, else away in the lounge.
  const matt = by("matt");
  // Seated at his desk while a sign is recent (3 minutes); his hands type only for the first part of it (`mattTyping`). With only
  // `mattTyping` given, he is seated for as long as he types.
  // While any agent is in a meeting he sits in the meeting room with them, whatever his typing says.
  const out = !!opts.mattOut;
  const meeting = !out && people.some((p) => p.mode === "meeting");
  const seated = !out && !meeting && (opts.mattSeated !== undefined ? !!opts.mattSeated : !!opts.mattTyping);
  matt.state = out ? "out" : meeting ? "meeting" : seated ? "matt" : "away";
  matt.out = out;
  matt.typing = seated && !!opts.mattTyping;

  // Who is at ping pong now, for the waiting coder who goes there sooner when someone plays alone.
  const atPong = new Set(people.filter((p) => p.mode === "esc" || p.mode === "go:pong").map((p) => p.id));
  for (const [id, s] of mem.spots) if (s.room === "pong" && live.has(id)) atPong.add(id);

  // Standing places first: desks, the meeting table, Matt.
  const needSpot = [];
  const need = (p, chain, wander) => needSpot.push({ p, chain, wander });
  for (const p of people) {
    if (p.id === "dog") continue;
    if (p.id === "matt") {
      if (out) { p.x = world.door.x; p.y = world.door.y; p.face = "w"; p.place = "entrance"; }
      else if (meeting) need(p, ["meeting"]);
      else if (seated) { p.x = world.mattDesk.seat.x; p.y = world.mattDesk.seat.y; p.face = "n"; p.place = "matt"; p.desk = "matt"; } else need(p, AWAY);
      continue;
    }
    if (!p.running && !p.napping) { if (p.id === "yoda" || p.id === "sara") need(p, wanderChain(mem, p.id, now, rand, wakes), true); else need(p, AWAY); continue; }
    switch (p.mode) {
      case "rest": need(p, ["rest"]); break;
      case "lounge": need(p, AWAY); break;
      case "meeting": need(p, ["meeting", ...AWAY]); break;
      case "go:lounge": need(p, AWAY); break;
      case "go:kitchen": need(p, KITCHEN); break;
      case "go:pong": need(p, ["pong", "kitchen", "lounge"]); break;
      case "go:rest": need(p, ["rest"]); break;
      case "go:meeting": need(p, ["meeting", ...AWAY]); break;
      case "home":
        if (p.id === "yoda" || p.id === "sara") {
          const m = world.meetSeats[p.id];
          p.place = "meeting"; p.x = m.x; p.y = m.y; p.face = m.face;
        } else sit(p, deskBy.get(p.id));
        break;
      case "desk":
      case "deskfree":
        if (p.desk) sit(p, deskBy.get(p.desk)); else need(p, AWAY);
        break;
      case "esc": need(p, ["pong", "kitchen", "lounge"]); break;
      case "wait": {
        let w = mem.wait.get(p.id);
        if (!w) {
          const from = mem.pos.get(p.id) || null;
          const walk = from ? walkMs(legsOf(from, pathTo(world, p.id, from, spots.kitchen[0]))) : 0;
          // Counted from herdr's time for the status change when it gives one (a coder first seen after a long wait).
          const sat = p.agent.statusMs !== null && p.agent.statusMs <= now ? p.agent.statusMs : now;
          w = { arrive: sat + GOAL_HOLD + walk, pong: false };
          mem.wait.set(p.id, w);
        }
        const left = w.arrive + ([...atPong].filter((id) => id !== p.id).length === 1 ? PONG_LONE : PONG_AFTER) - now;
        if (left <= 0) w.pong = true; else if (!w.pong) wakes.push(left);
        need(p, w.pong ? ["pong", "kitchen", "lounge"] : KITCHEN);
        break;
      }
      default: need(p, AWAY);
    }
  }

  // Spots: someone who held a spot in a room last time, for the same reason, keeps it. The rest claim in order:
  // running people first, waiting coders before the rest, so ping pong goes to those who wait.
  const rank = (n) => (n.p.id === "matt" ? -1 : n.p.running ? 0 : 3) + (n.chain[0] === "pong" ? 0 : n.chain[0] === "kitchen" ? 1 : 2);
  const used = new Set();
  const claim = (room, id) => {
    const list = spots[room];
    const usable = room === "pong" ? [0, 1] : list.map((_, i) => i);
    const start = hash(id + room) % usable.length;
    for (let i = 0; i < usable.length; i++) {
      const idx = usable[(start + i) % usable.length];
      if (!used.has(room + ":" + idx)) { used.add(room + ":" + idx); return { ...list[idx], idx }; }
    }
    return null;
  };
  const why = (n) => n.chain.join(">");
  // Everyone placed last time keeps their spot, running or not: an arrival takes a free one along its rooms. Someone whose
  // chain starts at the table but who holds a spot elsewhere (a coder who lost the race for the table) keeps that spot
  // only until the table has a free place: `upgrade` has them try it first below.
  // (Someone who wanders keeps no ping pong spot: they give way to those who wait on a review, and take what is free.)
  for (const n of needSpot.filter((x) => !(x.wander && (mem.spots.get(x.p.id) || {}).room === "pong"))) {
    const h = mem.spots.get(n.p.id);
    if (h && h.why === why(n) && n.chain.includes(h.room) && !used.has(h.room + ":" + h.idx)) {
      used.add(h.room + ":" + h.idx); n.got = { ...spots[h.room][h.idx], idx: h.idx }; n.where = h.room;
      n.upgrade = n.chain[0] === "pong" && h.room !== "pong" ? h : null;
    }
  }
  needSpot.map((n, i) => ({ n, i })).sort((a, b) => rank(a.n) - rank(b.n) || a.i - b.i).forEach(({ n }) => {
    const { p, chain } = n;
    let got = n.got || null;
    let where = n.where || "lounge";
    if (n.upgrade) {
      const up = claim("pong", p.id);
      if (up) { used.delete(n.upgrade.room + ":" + n.upgrade.idx); got = up; where = "pong"; }
    }
    if (!got) for (const room of chain) { got = claim(room, p.id); if (got) { where = room; break; } }
    // Someone who wanders to the lounge or the kitchen is seen there even when every spot is held: they stand beside one.
    if (n.wander && chain[0] !== "pong" && where !== chain[0]) {
      if (got) used.delete(where + ":" + got.idx);
      const s = spots[chain[0]][hash(p.id) % spots[chain[0]].length];
      got = { x: s.x + 6, y: s.y + 4, idx: -1 }; where = chain[0];
    }
    if (!got) { const s = spots.lounge[hash(p.id) % spots.lounge.length]; got = { x: s.x + 6, y: s.y + 4, idx: -1 }; where = "lounge"; }
    p.place = where; p.x = got.x; p.y = got.y; p.face = got.face || "s";
    if (where === "pong") { p.spot = "pong:" + got.idx; p.paddle = got.idx === 0 ? 1 : -1; }
    p.mug = where === "kitchen" || (where === "lounge" && p.role !== "coder");
    n.final = { room: where, idx: got.idx, why: why(n) };
  });
  mem.spots = new Map(needSpot.filter((n) => n.final && n.final.idx >= 0).map((n) => [n.p.id, n.final]));
  mem.pos = new Map(people.filter((p) => p.place).map((p) => [p.id, { x: p.x, y: p.y }]));

  // Waffles: asleep on her bed, or sitting beside Matt while an agent is blocked and needs him.
  // Matt's room, the kitchen and the lounge are where she walks to now and then; a blocked agent wins over a walk.
  const dog = by("dog");
  const ms = world.mattDesk.seat, kit = spots.kitchen[4], lng = spots.lounge[7];
  const walk = out ? null : dogWalk(mem, now, rand, wakes, [{ x: ms.x + 11, y: ms.y + 5, dir: -1 }, { x: kit.x + 8, y: kit.y + 4, dir: 1 }, { x: lng.x + 8, y: lng.y + 6, dir: 1 }]);
  if (out && people.some((p) => p.state === "blocked")) { dog.state = "sit"; dog.x = world.door.x + 14; dog.y = world.door.y; dog.dir = -1; }
  else if (people.some((p) => p.state === "blocked")) { dog.state = "sit"; dog.x = matt.x + 11; dog.y = matt.y + 5; dog.dir = -1; }
  else if (walk) { dog.state = "sit"; dog.x = walk.x; dog.y = walk.y; dog.dir = walk.dir; }
  else { dog.state = "sleep"; dog.x = world.bed.x; dog.y = world.bed.y; }
  dog.place = "dog";

  // The advisor and the teacher, by their cast role (so a renamed roster's), get a laptop on the table at any meeting chair.
  for (const p of people) {
    p.laptop = p.place === "meeting" && (p.role === "advisor" || p.role === "teacher");
    p.lapScreen = p.laptop ? screenOf(p) : null;
  }

  // Name tags sit below a person, above one who sits at the top row of a pod or of the meeting table (a top chair faces
  // south, and the table, with any laptop, lies below it).
  for (const p of people) {
    const d = p.place === "desk" ? deskBy.get(p.desk) : null;
    p.tag = { x: p.x, y: p.y + 9, up: (!!d && d.side === "n") || (p.place === "meeting" && p.face === "s") };
  }

  // What each desk's screen shows.
  const screens = {};
  for (const p of people) {
    if (!p.desk || p.id === "matt") continue;
    screens[p.desk] = p.place === "desk" ? screenOf(p) : "dim";
  }
  screens.matt = out ? "off" : seated ? "work" : "dim";
  // At a keyboard: their own desk's, or the laptop in front of them at the meeting table.
  for (const p of people) if (p.id !== "matt") p.typing = p.state === "working" && (p.place === "desk" || p.laptop);

  const rally = people.filter((p) => p.spot === "pong:0" || p.spot === "pong:1").length === 2;
  const next = wakes.filter((w) => w > 0);
  return { ...world, people, dog, screens, rally, wakeIn: next.length ? Math.min(...next) : null, totals: totals(people.filter((p) => (p.role !== "owner" && p.role !== "dog" && !p.id.startsWith("x:")) || p.id.startsWith("x:")).map((p) => ({ status: p.state === "off" ? "idle" : p.state }))) };
}

/**
 * Lay name tags out top to bottom. Each item is {id, x, y, w, h, up} in pixels (x, y the top left).
 * A tag that would cover one already placed moves clear of it: down, or up when it sits above its person.
 * An item with `bounds` {top, left, right, floor} (the highest y it may take, which no place it ends in is above, and the range of its x) must also stay off
 * `blocks` ({x, y, w, h, soft}): if moving up would pass `top`, or it would end on a block, it goes to the free place
 * nearest the one it wanted, beside what is in the way, at its own height or at `top`. A `soft` block is kept off only
 * where such a place leaves it clear; where none does, the tag may lie on it. The x leaves its range, for the wider one
 * in `floor` {left, right}, only where it could not otherwise be clear of the other tags and the blocks that are not soft.
 * An item without `bounds` may have `avoid`, a list of such rects it may not cover, and `alt`, the y it would have on the other
 * side of its person: where stacking leaves it on one of them, it takes `alt` instead (stacked there, away from the first side), if that is clear.
 * Returns each tag's y by id; `.x` holds the x of each tag by id.
 */
export function stackTags(items, blocks = []) {
  const placed = [];
  const out = new Map();
  out.x = new Map();
  const order = [...items].sort((a, b) => a.y - b.y || a.x - b.x || String(a.id).localeCompare(String(b.id)));
  for (const t of order) {
    const under = (x, y, list) => list.find((p) => x < p.x + p.w && p.x < x + t.w && y < p.y + p.h && p.y < y + t.h);
    let x = t.x, y = t.y;
    for (let n = 0; n < 8; n++) {
      const hit = under(x, y, placed);
      if (!hit) break;
      y = t.up ? hit.y - t.h - 1 : hit.y + hit.h + 1;
    }
    // A tag with `avoid` (rects it may not cover: the bottom row's signs) and `alt` (its y on the other side of its person)
    // that came to lie on one goes to the other side, stacked there against the tags already placed.
    if (!t.bounds && t.avoid && under(x, y, t.avoid) && t.alt !== undefined) {
      let alt = t.alt;
      for (let n = 0; n < 8; n++) {
        const hit = under(x, alt, placed);
        if (!hit) break;
        alt = t.up ? hit.y + hit.h + 1 : hit.y - t.h - 1;
      }
      if (!under(x, alt, t.avoid)) y = alt;
    }
    const b = t.bounds;
    if (b) {
      const stacked = y, own = Math.max(t.y, b.top);
      const within = (range) => Math.min(Math.max(t.x, range.left), range.right);
      // A place within `range` clear of `list`: where stacking put it if that will do, else the nearest one beside something.
      const clearOf = (list, range) => {
        const want = within(range);
        if (!(stacked !== t.y && stacked < b.top) && !under(want, Math.max(stacked, b.top), list)) return { x: want, y: Math.max(stacked, b.top) };
        const xs = [want, ...list.flatMap((p) => [p.x - t.w - 1, p.x + p.w + 1])].filter((v) => v >= range.left && v <= range.right);
        const free = [own, b.top].flatMap((fy) => xs.filter((fx) => !under(fx, fy, list)).map((fx) => ({ x: fx, y: fy, far: Math.abs(fx - want) + Math.abs(fy - own) })));
        return free.sort((p, q) => p.far - q.far)[0];
      };
      const all = [...placed, ...blocks], firm = [...placed, ...blocks.filter((k) => !k.soft)];
      ({ x, y } = clearOf(all, b) || clearOf(firm, b) || (b.floor && clearOf(firm, b.floor)) || { x: within(b), y: Math.max(stacked, b.top) });
    }
    placed.push({ x, y, w: t.w, h: t.h });
    out.set(t.id, y);
    out.x.set(t.id, x);
  }
  return out;
}

// ---------- starting someone who is not running ----------

/**
 * What a click on a person who is not running can offer. `loh up` starts Scofield and Amy. A coder
 * starts with `loh spawn <coder> <repo> <ticket>`: the offer lists `repos` (the manifest's) and
 * takes a ticket number. `loh start` starts Yoda, Sara, Maya and Opemipo. loh has no command for anyone else.
 */
export function startPlan(p, repos = [], dir = "", names = null) {
  const nm = names || DEFAULT_NAMES;
  if (!p || p.running) return { kind: "running" };
  if (p.id === "scofield" || p.id === "amy") return { kind: "up", ask: dir ? `Start ${nm.coordinator} and ${nm.reviewer} in ${dir}?` : `Start ${nm.coordinator} and ${nm.reviewer} with loh up?`, hint: "loh up" };
  if (p.role === "coder") return { kind: "spawn", coder: p.id, repos: [...repos], hint: `loh spawn ${p.id} <repo> <ticket>` };
  if (PERSONAS.includes(p.id)) return { kind: "start", persona: p.id, ask: dir ? `Start ${p.name} in ${dir}?` : `Start ${p.name} with loh start?`, hint: `loh start ${p.id}` };
  return { kind: "none", hint: `loh has no command to start ${p.name}` };
}

/** A ticket number: digits only, not zero. */
export function validTicket(s) {
  return /^[0-9]+$/.test(String(s)) && Number(s) > 0;
}

/**
 * The command that runs a start plan, or null when the office cannot run it yet. A coder needs
 * `choice` = {repo, ticket}: the repo one of the plan's, the ticket digits.
 */
export function startCall(plan, cwd, loh, choice) {
  if (!plan) return null;
  if (plan.kind === "up") return { cmd: loh || "loh", args: ["up"], options: { cwd: cwd || undefined, timeout: 60000 } };
  if (plan.kind === "start") return { cmd: loh || "loh", args: ["start", plan.persona], options: { cwd: cwd || undefined, timeout: 120000 } };
  if (plan.kind === "spawn" && choice && plan.repos.includes(choice.repo) && validTicket(choice.ticket)) {
    // spawn fetches, makes a worktree and reads the issue, so it gets longer than the lock calls.
    return { cmd: loh || "loh", args: ["spawn", plan.coder, choice.repo, String(choice.ticket)], options: { cwd: cwd || undefined, timeout: 180000 } };
  }
  return null;
}

/** The folder loh runs in to find the workspace: the coordinator's, any agent's, else the `dir` prop. */
export function anchorCwd(crew, props) {
  const a = crew.find((x) => x.role === "coordinator" && x.cwd) || crew.find((x) => x.cwd);
  if (a) return a.cwd;
  return props && typeof props.dir === "string" ? props.dir : "";
}

/**
 * With no agent running, the folder of another pane in the office's own tab (a terminal in the
 * same workspace). "" when there is none.
 */
export function ownCwd(panes, minePane) {
  const list = panes || [];
  const mine = list.find((p) => p.pane === minePane);
  const same = mine ? list.find((p) => p.tab === mine.tab && p.pane !== minePane && typeof p.cwd === "string" && p.cwd) : null;
  return same ? same.cwd : "";
}

/** The folder loh runs in: the `dir` prop, else a running agent's, else a pane in the office's own tab, else "". */
export function workspaceDir(crew, props, panes, minePane) {
  if (props && typeof props.dir === "string" && props.dir) return props.dir;
  return anchorCwd(crew, {}) || ownCwd(panes, minePane);
}


// ---------- toasts (ticket #93) ----------
// What the office tells Matt, as the prototype's toasts do: a card with a bold head, a body and a hint, a colour by kind
// (q question, perm permission, esc escalation, done, info), at most TOAST_MAX at once, each gone TOAST_MS after it came.
// These are what `loh watch` would otherwise send to the desktop, and they carry the whole text: nothing is cut.
export const TOAST_MAX = 3;
export const TOAST_MS = 7000;
// A toast is drawn faded and a little up for TOAST_ENTER_MS (so the renderer has a first frame to slide from), then slides and
// fades in; at its end it fades and slides out for TOAST_EXIT_MS before it is taken away. Both slides take TOAST_SLIDE_MS.
export const TOAST_ENTER_MS = 40;
export const TOAST_EXIT_MS = 250;
export const TOAST_SLIDE_MS = 220;
// The hint line says what the toast did about sound (#177): the office plays the chime with each batch of toasts while the
// chime is on, so a toast says "chimed", or "chime off" when it is off.
function toastHint(chimed) {
  return `${chimed ? "Toast, chimed" : "Toast, chime off"} · click to open`;
}

/** The state the toasts keep between renders: what each agent was last seen with, and what is showing. */
export function newToasts() {
  return { seen: null, list: [], leaving: [], n: 0 };
}

function titleCase(word) {
  const w = String(word || "");
  return w.slice(0, 1).toUpperCase() + w.slice(1);
}

/**
 * The toasts the crew's change raises, newest last: an agent that has become blocked (once per block), a new
 * escalation note, a new undelivered note. The first look at a crew only records what is there, as `loh watch`'s
 * first snapshot does: what was already pending is not announced.
 */
function raised(mem, crew) {
  const now = new Map();
  const out = [];
  for (const a of crew) {
    const before = mem.seen ? mem.seen.get(a.address) : null;
    const who = titleCase(a.name);
    const blocked = a.status === "blocked";
    const note = a.noteFull;
    now.set(a.address, { blocked, note, pr: a.pr });
    if (!mem.seen) continue;
    // A merge the office watches happen: the pr label was there at the last look and is gone, with the pull request merged.
    if (before && before.pr && !a.pr && a.prDone && a.prMerged) {
      out.push({ kind: "done", head: `${a.repo || "?"} PR #${before.pr} merged`, body: `${who} merged it`, who: a.address, burst: true });
    }
    if (blocked && !(before && before.blocked)) {
      const kind = a.kind === "permission" ? "perm" : "q";
      const body = a.kind === "other" ? a.msg || "blocked" : a.msg ? `${a.kind}: ${a.msg}` : a.kind;
      out.push({ kind, head: `${who} needs you`, body, who: a.address });
    }
    if (note !== (before ? before.note : "")) {
      if (note.startsWith("escalation:")) out.push({ kind: "esc", head: `${who} escalates`, body: note.slice("escalation:".length), who: a.address });
      else if (note.startsWith("undelivered:")) out.push({ kind: "info", head: `${who}'s message was not delivered`, body: note.slice("undelivered:".length), who: a.address });
    }
  }
  mem.seen = now;
  return out;
}

/** Put a toast on the list as of `at` (ms): newest first. The oldest past TOAST_MAX leaves (fades out) at once. */
export function toastPush(mem, ev, at) {
  mem.n += 1;
  // New arrays each time: a list a caller was handed never changes under it.
  const all = [{ id: `toast-${mem.n}`, kind: ev.kind, head: ev.head, body: ev.body, hint: ev.hint || toastHint(true), who: ev.who || "", at, out: null }, ...mem.list];
  mem.list = all.slice(0, TOAST_MAX);
  mem.leaving = [...mem.leaving, ...all.slice(TOAST_MAX).map((t) => ({ ...t, out: at }))];
}

/** Take a toast away (it was clicked): at once, with no leaving. */
export function toastDismiss(mem, id) {
  mem.list = mem.list.filter((t) => t.id !== id);
  mem.leaving = mem.leaving.filter((t) => t.id !== id);
}

/** Where a toast is in its life at `now`: "in" (just mounted, drawn faded and up), "show", or "out" (leaving). */
export function toastPhase(t, now) {
  if (t.out !== null && t.out !== undefined) return "out";
  return now - t.at < TOAST_ENTER_MS ? "in" : "show";
}

/**
 * One step: raise what the crew's change calls for, move the toasts whose time is up to `leaving`, drop those that have
 * finished leaving, and say how long until the next one goes (`nextMs`, null when none is showing) and until the next
 * change of phase (`animMs`, null when none), so the office asks for a render then and no timer repeats.
 */
export function toastStep(mem, crew, now, chime = true) {
  const bursts = [];
  const fresh = raised(mem, crew);
  for (const ev of fresh) {
    toastPush(mem, { ...ev, hint: toastHint(!!chime) }, now);
    if (ev.burst) bursts.push({ who: ev.who });
  }
  const expired = mem.list.filter((t) => now - t.at >= TOAST_MS);
  mem.list = mem.list.filter((t) => now - t.at < TOAST_MS);
  mem.leaving = [...mem.leaving, ...expired.map((t) => ({ ...t, out: t.at + TOAST_MS }))].filter((t) => now - t.out < TOAST_EXIT_MS);
  const next = mem.list.length ? Math.min(...mem.list.map((t) => t.at + TOAST_MS - now)) : null;
  const marks = [...mem.list.map((t) => t.at + TOAST_ENTER_MS), ...mem.leaving.map((t) => t.out + TOAST_EXIT_MS)].map((x) => x - now).filter((ms) => ms > 0);
  return { list: mem.list, leaving: mem.leaving, bursts, raised: fresh.length, nextMs: next, animMs: marks.length ? Math.min(...marks) : null };
}

// ---------- confetti (ticket #70) ----------
// The prototype's burst, made longer (Matt, 20 Nov): 40 pieces in five colours, each living 2 to 3 s, thrown up and pulled down by gravity.
export const BURST_PIECES = 40;
/** How long a burst lasts in all: its longest piece. The office takes it away then. */
export const BURST_MS = 3000;

/** A merger waits at its desk for its confetti at most this long (ms); then it goes to its usual idle place anyway. */
export const CHEER_MAX_MS = 60000;
/** The office fired the merger's confetti: it may go to its usual idle place now. */
export function cheerDone(mem, id) { if (mem.merged.has(id)) mem.merged.set(id, true); }

/** The pieces of one burst: { c: colour 0-4, vx, vy (units per s, up is negative), life (ms) }, from `rand`. Gravity is the drawing's. */
export function confettiPieces(rand = Math.random) {
  const out = [];
  for (let i = 0; i < BURST_PIECES; i++) out.push({ c: i % 5, vx: (rand() - 0.5) * 60, vy: -25 - rand() * 35, life: Math.round(2000 + rand() * 1000) });
  return out;
}
