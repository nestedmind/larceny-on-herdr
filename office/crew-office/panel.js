// The chat panel beside the office: the selected agent's card, the activity feed, the chat log read
// from the agent's Claude Code session (through `loh transcript`) and a message box that sends
// through `loh tell`, with photos and videos (picked or dropped, copied by `loh upload`). Pure parts live in chat.js and voice.js. The log is fetched again when the agent's
// state, step, note or turn changes, which is when herdr redraws the office, with no timer; the mic's
// clock and the countdown to send what it heard are a one-shot timer each second, only while they run.

import { View, div, image, svg } from "gpui-kit";
import * as fs from "fs/promises";
import { v_flex, h_flex, TextareaState, Textarea, TextView, ScrollHandle } from "gpui-base";
import { terminals, home, appHome, pickFiles } from "herdr";
import { bustEl, iconEl } from "./draw.js";
import { imagePath, imageSize, photoDirs, placement, scanPhotos, squareOf, thumbsCall } from "./photos.js";
import { exec } from "./programs.js";
import { chipsFor, emojiFile, normalise, ownerHas, pngIsSize, pxFor, readStore, REACTIONS, seenId, stripReactionLines, toggleOwner, markTold, mergeStores, ownerWriteCall, withReactionLines } from "./reactions.js";
import { activityDiff, avatarName, blockedCount, cardRows, clock, copyAll, displayName, copyText, ownerName, enterAction, feedRows, fetchKey, groupLog, markdownOf, parseTranscript, rowSpace, pushFeed, SEND_HINT, sendBlock, speaker, tellCall, tellError, rejectOutcome, tellOutcome, transcriptCall, viaMark, withPending, splitCode, admit, attachedText, extensionOf, lengthText, mediaKind, noFramesLine, parseAttached, parseUpload, PASTE_LINE, picturesOf, uploadCall, uploadError, pictureSize, textColumn, SQUARE, SQUARE_GAP, TILE, TILE_GAP } from "./chat.js";
import { PANEL_MIN } from "./crew.js";
import { landText, listenCall, MIC_MAX_MS, micError, micFace, SEND_AFTER_MS, voiceTrouble } from "./voice.js";
// How many of the newest rows' reactions the log follows (see chatLog).
const FOLLOW_ROWS = 3;
// How long after a new newest row the log asks to reveal it again (see chatLog).
const FOLLOW_AGAIN_MS = 50;
// How many agents' conversations are remembered for switching back (see Panel.keep).
const KEPT_CHATS = 10;
// The newest rows of the log that are drawn, and how many more each "Show earlier" draws. The panel is described with
// every redraw of the office, and herdr cuts a redraw off after about 50 ms: 40 rows took most of that by themselves.
const LOG_ROWS = 16;

const WORDS = { working: "working", blocked: "needs you", done: "done", idle: "idle" };
const STATE_WORDS = { working: "Working", blocked: "Needs you", done: "Done", idle: "Idle" };
const COPIED_MS = 1500;
// How often the photo folder is read again, so a photo added while the office is open appears within this.
export const PHOTOS_EVERY_MS = 60000;
// herdr's own UI font has a regular face only, so bold and italics (and semibold names) drew as plain text. Noto
// Sans has them, and is the sans Maya's frames are drawn in. Where it is missing the default font is used, as before.
const FONT = "Noto Sans";
// Whether `now` is `was` with exactly one newline put in somewhere.
export function oneNewline(was, now) {
  if (now.length !== was.length + 1) return false;
  let i = 0;
  while (i < was.length && was[i] === now[i]) i++;
  return now[i] === "\n" && now.slice(i + 1) === was.slice(i);
}
const ATTACH = "Attach photos or videos";
const PILL = "#000000a1"; // black at 63 %, under white: it sits on pictures, so no theme colour fits
const CLEAR = "#00000000";
const MENU_W = 140, MENU_ROW = 28, MENU_PAD = 4; // the right-click menu: width, row height, padding
const cap = (w) => (w ? w[0].toUpperCase() + w.slice(1) : w);

// Building the log's rows is most of what the panel costs, and herdr draws a nested view again only when it is told
// to. So the log is a view of its own, and an office that draws again (a walk, a mark, a clock) leaves it as it is
// until something it shows has changed (see Panel.logEl).
const LOGS = new Map(); // a log view's id (its prop) -> the panel it shows
let logViews = 0;

class ChatLog extends View {
  init(props) { this.id = props && props.id; }
  update(props) { this.id = props && props.id; }
  render(cx) {
    const panel = LOGS.get(this.id);
    return panel ? panel.paintLog(cx) : div();
  }
}

export class Panel {
  // host: { loh: () => path or undefined, terminal: (agent, cx) => void, typed: (cx) => void (a key in the message box) }
  constructor(host) {
    this.host = host;
    this.person = () => (host.person && host.person()) || ""; // the owner's name from the crew config, "" when none
    this.address = null; // the selected agent
    this.agent = null; // its latest record from crewOf
    this.turns = []; // parsed transcript
    this.pending = []; // sent by Matt, not in the transcript yet
    this.error = ""; // last send failure
    this.notSent = false; // the failure was a refusal: nothing went out, and the text is back in the box
    this.sending = false;
    // The one recording: { phase: "idle" | "starting" | "listening" | "transcribing", address and name of the
    // agent whose box the words go to, call context (agent), since, stop (asked for while still starting) }.
    this.mic = { phase: "idle" };
    this.landed = null; // the address whose box words just landed in, until it is edited or sent
    this.landedText = "";
    this.landedCapped = false; // those words came from a recording the 1:00 limit stopped
    // Landed words waiting to be sent: { address (whose box), text (the box then), at }, or null.
    this.countdown = null;
    this.fetching = false;
    this.fetchedKey = null;
    this.loaded = false; // this chat's log has been read at least once (this visit or an earlier one)
    // The conversations of the agents left, newest last, by address: { turns, pending, error, notSent, owner, agentR, ownerFor }.
    // At most KEPT_CHATS; an agent's copy goes when its terminal ends.
    this.kept = new Map();
    this.wantKey = null;
    this.seen = new Map();
    this.started = false;
    this.feed = [];
    this.inputs = new Map(); // one text state per agent, so a half-typed draft stays
    this.scroll = ScrollHandle.new();
    this.feedScroll = ScrollHandle.new();
    this.logRows = LOG_ROWS; // how many of the newest log rows are drawn
    this.logEnd = null; // the newest log row last scrolled to: its key, so a full 40-turn window still follows
    this.feedEnd = null; // the same for the activity feed
    this.tab = "chat"; // "chat" or "activity"
    this.hover = null; // the log row under the pointer: its Copy shows
    this.copied = null; // the row whose Copy was just clicked
    this.codeHover = null; // the code block under the pointer: its Copy shows
    this.picks = new Map(); // the highlighted text in the log: view id -> { key (its row), part, text }
    this.menu = null; // the right-click menu open now: { kind, key, text, x, y, items }
    this.rightFor = null; // what the right press under the pointer is on, until the panel root's handler opens its menu
    this.last = new Map(); // each box's text after its last change
    this.preNl = null; // the text before the newline the last Enter put in
    this.focused = false; // the message box has the keyboard
    this.blocked = 0; // agents that need Matt now: the Crew activity tab's badge
    this.photos = new Map(); // lower-case name -> { path, w, h, crop } of each photo found (photos.js)
    this.photosAt = 0; // when the photo folder was last asked for
    this.photosBusy = false;
    this.thumbsBusy = false; // `loh photos thumbs` is running
    this.owner = []; // the owner's reactions on the selected agent's messages (reactions.js)
    this.agentR = []; // the agent's reactions on the owner's messages
    this.ownerFor = null; // the agent whose owner store this.owner was read from
    this.saved = Promise.resolve(); // the owner's store writes, one after another
    this.unsaved = new Map(); // rawName -> { entries, address, blind }: the owner's store not written yet, the last one for each agent
                              // (blind: made without reading the file first, so it is merged into what the file holds)
    this.emojiAsked = false; // the six images have been looked at (once; see loadEmoji)
    this.emojiSrcs = new Map(); // emoji -> the path of its image, for each that is there and the right size; the rest are drawn as glyphs
    // The files attached and not sent yet, by address, so they stay with their agent as the half-typed text does:
    // { items: [{ id, src, name, kind, upload (what `loh upload add` printed; null while it runs) }], errors: [red lines] }.
    this.trays = new Map();
    this.itemId = 0;
    this.uploading = Promise.resolve(); // one `loh upload add` at a time, in the order the files were added
    // An upload's path -> what to draw for it (readPicture). Replaced, not changed, so the log sees a new one.
    this.pictures = new Map();
  }

  tray(address) {
    if (!this.trays.has(address)) this.trays.set(address, { items: [], errors: [] });
    return this.trays.get(address);
  }

  // The files in the tray of the chat on screen.
  items() {
    return (this.agent && this.trays.has(this.agent.address)) ? this.trays.get(this.agent.address).items : [];
  }

  // The paperclip: herdr's file picker, for the agent whose chat was on screen when it was clicked.
  pick(cx) {
    const a = this.agent;
    if (!a) return;
    cx.spawn(async (cx) => {
      let paths = null;
      try { paths = await pickFiles({ prompt: ATTACH, multiple: true }); }
      catch (e) { this.tray(a.address).errors = [`Couldn't open the file picker: ${String((e && e.message) || e).slice(0, 160)}`]; cx.notify(); }
      if (paths && paths.length) this.attach(a, paths, cx);
    });
  }

  // Picked and dropped files go the same way: into the tray, then copied by `loh upload add`, which also makes a
  // video's frames. The red lines of the last attach go.
  attach(a, paths, cx) {
    const tray = this.tray(a.address);
    const { take, errors } = admit(paths, tray.items.length);
    tray.errors = errors;
    this.cancelCountdown(cx); // words heard are not sent by themselves with files that came after them
    for (const src of take) {
      const item = { id: ++this.itemId, src, name: src.slice(src.lastIndexOf("/") + 1), kind: mediaKind(src), upload: null };
      tray.items.push(item);
      const before = this.uploading;
      let done;
      this.uploading = new Promise((ok) => { done = ok; });
      cx.spawn(async (cx) => {
        await before;
        try { await this.copyIn(a, tray, item); } finally { done(); }
        cx.notify();
      });
    }
    cx.notify();
  }

  async copyIn(a, tray, item) {
    if (item.removed) return;
    const c = uploadCall("add", a, this.host.loh(), item.src);
    let r = null, thrown = "";
    try { r = await exec(c.cmd, c.args, c.options); } catch (e) { thrown = String((e && e.message) || e); }
    const upload = r && r.code === 0 ? parseUpload(r.stdout) : null;
    if (!upload) {
      if (item.removed) return;
      tray.items = tray.items.filter((i) => i !== item);
      tray.errors = [...tray.errors, uploadError(r, item.src, thrown)];
      return;
    }
    if (item.removed) { await this.discard(a, upload.path); return; }
    await this.readPictures([upload.path]);
    item.upload = upload;
  }

  async discard(a, path) {
    const c = uploadCall("rm", a, this.host.loh(), path);
    try { await exec(c.cmd, c.args, c.options); } catch (_) { /* it goes with the uploads of its day */ }
  }

  // The × on a tile: out of the tray, and its copy and frames deleted.
  remove(a, item, cx) {
    const tray = this.tray(a.address);
    tray.items = tray.items.filter((i) => i !== item);
    item.removed = true;
    if (item.upload) cx.spawn(async () => { await this.discard(a, item.upload.path); });
    cx.notify();
  }

  // What there is to draw for an upload: { gone: the file is no longer there, and the paths image() takes for the
  // pictures `loh upload` made (tile, sq, fit), or `full`, the photo itself, when it had no tool to make them;
  // w and h: the size of the fit or full one }.
  async readPicture(path) {
    const at = picturesOf(appHome(), path);
    const info = { gone: false };
    if (!at) return info;
    try { info.gone = !(await fs.exists(path)); } catch (_) { /* cannot say: not missing */ }
    let names = [];
    try { names = await fs.readdir(at.dir); } catch (_) { return info; }
    const base = at.base.slice(at.dir.length + 1);
    for (const kind of ["tile", "sq", "fit"]) {
      if (names.includes(`${base}.${kind}.png`)) info[kind] = imagePath(appHome(), `${at.base}.${kind}.png`);
    }
    const full = `${base}.full.${path.slice(path.lastIndexOf(".") + 1)}`;
    if (!info.fit && names.includes(full)) info.full = imagePath(appHome(), `${at.dir}/${full}`);
    if (info.fit || info.full) {
      try {
        const size = imageSize(await fs.readFile(info.fit ? `${at.base}.fit.png` : `${at.dir}/${full}`));
        if (size) { info.w = size.w; info.h = size.h; }
      } catch (_) { /* drawn as a square */ }
    }
    return info;
  }

  // Read what to draw for these uploads. Returns whether anything changed.
  async readPictures(paths) {
    const read = [];
    for (const path of paths) read.push([path, await this.readPicture(path)]);
    // Put in with no wait between: another read may have finished meanwhile.
    const changed = read.filter(([path, info]) => JSON.stringify(info) !== JSON.stringify(this.pictures.get(path)));
    if (changed.length) this.pictures = new Map([...this.pictures, ...changed]);
    return changed.length > 0;
  }

  // A click on a picture in the log: the system's viewer.
  openFile(path) {
    exec("xdg-open", [path], { timeout: 600000 }).catch(() => { /* nothing to open it with */ });
  }

  // Make the log's view, with the context the office keeps from its init: herdr makes no view during a render.
  retain(cx) {
    this.acx = cx;
    this.logId = `log-${++logViews}`;
    LOGS.set(this.logId, this);
    this.logView = cx.new(ChatLog, { id: this.logId });
    this.logTheme = null;
    this.logDrawn = null; // what the log showed when it was last drawn (logInputs)
    this.logAsked = false; // a repaint of it is on its way
  }

  release() { LOGS.delete(this.logId); }

  // Everything the log is drawn from. What is replaced when it changes is compared as it is; what is changed in place,
  // or made anew on every ask, by its value. Anything chatLog comes to read belongs here, or it shows stale.
  logInputs() {
    const a = this.agent || {};
    return [JSON.stringify(this.logTheme), this.address, a.name, a.rawName, this.turns, JSON.stringify(this.pending), this.owner, this.agentR,
      this.photos, this.emojiSrcs, this.pictures, this.person(), this.width < 320, Math.min(240, textColumn(this.width)), (this.host.speaking && this.host.speaking()) || "",
      this.host.modName && this.host.modName(), this.logRows, this.loaded, this.hover, this.copied, this.codeHover,
      this.logEnd === null]; // (null: the log is to be scrolled to its end again)
  }

  // The log's place in a render of the panel. A view cannot be told to draw from inside a render, so a task does it
  // once this one is over. (Before its first drawing there is nothing to repaint: herdr draws a view it first shows.)
  logEl() {
    const drawn = this.logDrawn;
    if (drawn && !this.logAsked && this.logInputs().some((v, i) => v !== drawn[i])) {
      this.acx.timer.after(1, (c) => {
        this.logAsked = false;
        try { c.notify(this.logView); } catch (_) { /* the view was reloaded or closed */ }
      });
      this.logAsked = true;
    }
    return this.logView;
  }

  // A render of the log's own view. The office times it as it times its own (host.timed).
  paintLog(cx) {
    const draw = () => {
      if (!this.agent) return div();
      const el = this.chatLog(this.logTheme, { ...this.agent, name: displayName(this.agent.name) }, cx);
      this.logDrawn = this.logInputs();
      return el;
    };
    return this.host.timed ? this.host.timed(draw) : draw();
  }

  // The folder the reactions are kept in (`loh react --dir`, found by the office), "" when not known yet.
  get reactDir() { return (this.host.reactDir && this.host.reactDir()) || ""; }

  // The panel's width in px, for the 24 px avatar below 320.
  get width() { return this.host.width ? this.host.width() : 360; }

  get open() { return !!this.address; }

  select(a, cx) {
    if (this.address !== a.address) {
      this.holdSend(); // another chat: nothing is sent by itself, also not what is still being recorded
      this.menu = null;
      this.rightFor = null;
      this.keep();
      this.address = a.address;
      // The copy of a chat seen before shows at once; fetchedKey stays null so a fresh one is read behind it.
      const was = this.kept.get(a.address);
      this.kept.delete(a.address);
      this.turns = was ? was.turns : [];
      this.pending = was ? was.pending : [];
      this.error = was ? was.error : "";
      this.notSent = was ? was.notSent : false;
      this.loaded = !!was;
      this.fetchedKey = null;
      this.logEnd = null; // scrolls to the end of the log shown
      this.logRows = LOG_ROWS;
      this.hover = null;
      this.copied = null;
      this.codeHover = null;
      this.picks.clear();
      this.owner = was ? was.owner : [];
      this.agentR = was ? was.agentR : [];
      this.ownerFor = was ? was.ownerFor : null;
    }
    this.agent = a;
    if (!this.inputs.has(a.address)) {
      const st = TextareaState.new({ placeholder: `Message ${displayName(a.name)}`, rows: 1 });
      // Wraps and grows from 1 row to 6, then scrolls inside itself.
      st.set_soft_wrap(true);
      st.set_auto_grow(1, 6);
      // Every key in the box counts as Matt typing in herdr: the office seats him at his desk.
      st.on("change", (_e, c) => {
        // An edit while the menu is open: its saved selection is no longer the box's.
        if (this.menu && this.menu.kind === "box") { this.menu = null; c.notify(); }
        if (this.landed === a.address && st.value() !== this.landedText) { this.landed = null; c.notify(); }
        if (this.countdown && this.countdown.address === a.address && st.value() !== this.countdown.text) { this.countdown = null; c.notify(); }
        // Remember the text before a lone newline went in, so Enter's newline can be taken back out.
        const v = st.value(), was = this.last.get(a.address) ?? "";
        // Any other change forgets it: only the very last edit being that newline counts.
        this.preNl = oneNewline(was, v) ? was : null;
        this.last.set(a.address, v);
        if (this.host.typed) this.host.typed(c);
      });
      // Enter inside the textarea never reaches a wrapper's on_key_down: the textarea takes it as its own
      // action, inserts the newline and then emits "submit" with the modifiers (kit: InputEvent). So a plain
      // Enter is a send here, and Ctrl/Shift+Enter keeps the newline. send() trims the text, so the newline
      // Enter just put in is not sent; if it lands after the box was cleared, it is cleared again.
      st.on("submit", (e, c) => this.submitted(e, st, c));
      // A paste that brought no text: a picture on the clipboard, which a mod cannot read.
      st.on("paste_other", (_e, c) => { this.tray(a.address).errors = [PASTE_LINE]; c.notify(); });
      // The box's border follows the keyboard: accent at 2 px with focus, muted at rest.
      st.on("focus", (_e, c) => { this.focused = true; c.notify(); });
      st.on("blur", (_e, c) => { this.focused = false; c.notify(); });
      this.inputs.set(a.address, st);
    }
    this.inputs.get(a.address).focus();
    cx.notify();
  }

  // Put the chat on screen away under its address, for when Matt comes back to it. Only the newest KEPT_CHATS stay.
  keep() {
    if (!this.address) return;
    this.kept.delete(this.address);
    if (this.loaded || this.turns.length || this.pending.length) {
      this.kept.set(this.address, { turns: this.turns, pending: this.pending, error: this.error, notSent: this.notSent,
        owner: this.owner, agentR: this.agentR, ownerFor: this.ownerFor });
    }
    while (this.kept.size > KEPT_CHATS) this.kept.delete(this.kept.keys().next().value);
  }

  close(cx) {
    this.holdSend(); // nothing is sent with its panel out of sight
    this.stopMic(cx); // no microphone stays on with its panel out of sight
    this.keep();
    this.menu = null;
    this.rightFor = null;
    this.address = null;
    this.agent = null;
    cx.notify();
  }

  // Called on every render with the crew: record state changes for the feed, keep the selected
  // agent's record fresh (close the panel if it left) and refetch the log when something changed.
  sync(crew, cx) {
    const d = activityDiff(this.seen, crew, !this.started);
    this.seen = d.seen;
    this.started = true;
    this.loadPhotos(cx);
    this.loadEmoji(cx);
    if (d.events.length) this.feed = pushFeed(this.feed, d.events, clock(new Date()));
    // An ended terminal's copy goes.
    for (const addr of [...this.kept.keys()]) if (!crew.some((c) => c.address === addr)) this.kept.delete(addr);
    if (!this.address) return;
    const a = crew.find((c) => c.address === this.address);
    // This runs inside a render, where notify throws, so the recording of an agent that left is stopped from a task.
    const mic = this.mic;
    if (mic.phase !== "idle" && !mic.left && !crew.some((c) => c.address === mic.address)) {
      mic.left = true;
      mic.hold = true;
      cx.spawn(async (cx) => { if (this.mic === mic) this.stopMic(cx); });
    }
    if (!a) { this.countdown = null; this.kept.delete(this.address); this.address = null; this.agent = null; return; }
    this.agent = a;
    this.blocked = blockedCount(crew);
    const raw = terminals().find((t) => t.address === a.address);
    this.wantKey = `${fetchKey(a, raw)}|${this.reactDir}`;
    if (this.wantKey !== this.fetchedKey) this.load(cx);
  }

  // Read the photo folder, at most every PHOTOS_EVERY_MS, on a render (the office already wakes every minute for its repo list); a failure keeps what was found. A photo with no file, or one that
  // cannot be read, is simply absent, and its person keeps the floor figure.
  loadPhotos(cx) {
    const now = Date.now();
    if (this.photosBusy) return;
    if (this.photosAt && now - this.photosAt < PHOTOS_EVERY_MS) return;
    this.photosAt = now;
    this.photosBusy = true;
    cx.spawn(async (cx) => {
      const dirs = photoDirs(home(), appHome(), this.host.photos && this.host.photos());
      const scan = async () => {
        let found = null;
        try { found = await scanPhotos(fs, dirs); } catch (_) { /* keep the last */ }
        if (!found) return null;
        const sig = (m) => JSON.stringify([...m].sort());
        if (sig(found) !== sig(this.photos)) { this.photos = found; cx.notify(); }
        return found;
      };
      const found = await scan();
      this.photosBusy = false;
      // The pictures are drawn at once, as they are. Small copies of them (`loh photos thumbs`) are made in the background
      // and swapped in when ready: herdr draws a big picture shrunk without smoothing, which is grainy.
      if (!found || !found.size || this.thumbsBusy) return;
      this.thumbsBusy = true;
      let made = false;
      for (const d of dirs) {
        const c = thumbsCall(this.host.loh && this.host.loh(), d);
        try { const r = await exec(c.cmd, c.args, c.options); if (r && r.code === 0 && /^made /m.test(String(r.stdout))) made = true; } catch (_) { /* the full pictures stay */ }
      }
      this.thumbsBusy = false;
      if (made) await scan();
    });
  }

  load(cx) {
    if (this.fetching || !this.agent) return;
    const a = this.agent, key = this.wantKey;
    this.fetching = true;
    const c = transcriptCall(a, this.host.loh());
    // The continuation runs in cx.spawn with its own cx: the cx this method was called with is dead by then.
    cx.spawn(async (cx) => {
      let r = null;
      try { r = await exec(c.cmd, c.args, c.options); } catch (_) { /* keep the old log */ }
      this.fetching = false;
      if (!r) { this.fetchedKey = key; this.loaded = true; return; }
      if (this.address !== a.address) return;
      this.fetchedKey = key;
      this.loaded = true;
      if (r.code === 0) {
        // The lines that carried the owner's reactions are not shown: the chips under the messages say it.
        const who = ownerName(this.person());
        this.turns = parseTranscript(r.stdout).map((m) => {
          const text = m.role === "user" ? stripReactionLines(m.text, who) : m.text;
          return text === m.text || text === "" ? m : { ...m, text };
        });
        this.pending = withPending(this.turns, this.pending).pending;
        await this.loadReactions(a);
      }
      cx.notify();
      const files = this.turns.filter((m) => m.role !== "assistant" && !m.launch).flatMap((m) => parseAttached(m.text).files.map((f) => f.path));
      if (files.length && (await this.readPictures(files))) cx.notify();
    });
  }

  // Check the six emoji images once. They sit in emoji/ in a copy of this mod under herdr-app's `mods/` (the same in every
  // copy; a mod cannot read its own folder, import.meta is empty in herdr), so the office's own copy (host.modName) is looked in
  // first and then the others. One that is missing, cut short or not the size its name says is drawn as a glyph instead, so a chip
  // is never empty. herdr shrinks an image without smoothing, so they are made at the size they are drawn at on screen, picked by
  // the office's `emojiScale` prop (host.emojiScale, default 1.25).
  loadEmoji(cx) {
    if (this.emojiAsked) return;
    this.emojiAsked = true;
    const scale = this.host.emojiScale ? this.host.emojiScale() : undefined;
    const own = this.host.modName ? this.host.modName() : "";
    cx.spawn(async (cx) => {
      const names = own ? [own] : [];
      try { for (const n of (await fs.readdir(`${appHome()}/mods`)).sort()) if (!names.includes(n)) names.push(n); } catch (_) { /* no copies to look in */ }
      const found = new Map();
      for (const e of REACTIONS) {
        const file = emojiFile(e, scale);
        for (const n of names) {
          try {
            if (pngIsSize(await fs.readFile(`${appHome()}/mods/${n}/${file}`), pxFor(scale))) { found.set(e, `mods/${n}/${file}`); break; }
          } catch (_) { /* not in this copy */ }
        }
      }
      this.emojiSrcs = found;
      cx.notify();
    });
  }

  // The path `image()` takes for an emoji's image (relative to herdr-app's folder), or null when there is no usable one.
  emojiSrc(emoji) {
    return this.emojiSrcs.get(normalise(emoji)) || null;
  }

  glyphKind(emoji) {
    return this.emojiSrc(emoji) ? "image" : "text";
  }

  // An emoji in a 20 px box: its image at 16 px, or its glyph when there is no usable image.
  glyph(emoji, t) {
    const box = div().flex_none().w(20).h(20).flex().items_center().justify_center();
    if (this.glyphKind(emoji) === "image") return box.child(image(this.emojiSrc(emoji)).w(16).h(16));
    return box.text_size(16).line_height("20px").text_color(t.foreground).child(emoji);
  }

  // Read both reaction stores of the agent. The owner's is read once per agent (this panel is its only writer); the
  // agent's every time, since `loh react` writes it from outside. A folder not known yet, or a failed read, leaves them.
  // An owner store not saved yet is saved first (it was made before the folder was known) and merged with the file.
  async loadReactions(a) {
    const dir = this.reactDir;
    if (!dir || this.address !== a.address) return;
    if (this.unsaved.has(a.rawName)) await this.flushOwner();
    if (this.address !== a.address) return;
    if (this.ownerFor !== a.address) {
      this.owner = await readStore(fs, dir, a.rawName, "owner");
      this.ownerFor = a.address;
    }
    this.agentR = await readStore(fs, dir, a.rawName, "agent");
  }

  // The owner clicks an emoji on one of the agent's messages: it shows at once and is saved. It starts no turn and runs
  // no `loh tell`: the agent hears of it with the owner's next message (send).
  react(m, emoji, cx) {
    const a = this.agent;
    if (!a || !m || !m.id || !normalise(emoji)) return;
    this.owner = toggleOwner(this.owner, m.id, emoji, m.text);
    this.saveOwner(a, this.owner, cx);
    cx.notify();
  }

  // Keep the owner's store of an agent for writing and write it, after any write still going. With no folder known yet
  // it waits for one (the next log load writes it). `loh` does the writing, so a store made before the file was read
  // is merged into the file's entries instead of replacing them.
  saveOwner(a, entries, cx) {
    const old = this.unsaved.get(a.rawName);
    this.unsaved.set(a.rawName, { entries, address: a.address, blind: (old && old.blind) || this.ownerFor !== a.address });
    this.flushOwner();
    if (cx) cx.spawn(async (c) => { await this.saved; c.notify(); });
  }

  // Write every owner store waiting, one after another. A failure is logged (the office's log is the console) and the
  // chips stay on screen for this session; there is no toast for it.
  flushOwner() {
    const dir = this.reactDir;
    if (!dir || !this.unsaved.size) return this.saved;
    const jobs = [...this.unsaved];
    this.unsaved.clear();
    const loh = this.host.loh ? this.host.loh() : "";
    this.saved = this.saved.then(async () => {
      for (const [name, u] of jobs) {
        try {
          let entries = u.entries;
          if (u.blind) {
            entries = mergeStores(await readStore(fs, dir, name, "owner"), entries);
            if (this.address === u.address) { this.owner = entries; this.ownerFor = u.address; }
          }
          const c = ownerWriteCall(loh, dir, name, entries);
          const r = await exec(c.cmd, c.args, c.options);
          if (r.code !== 0) throw new Error(String(r.stderr || `loh exited ${r.code}`).trim().slice(0, 200));
        } catch (e) {
          try { console.error(`office reactions: saving ${name}'s owner reactions failed: ${String((e && e.message) || e).slice(0, 200)}`); } catch (_) { /* logging only */ }
        }
      }
    });
    return this.saved;
  }

  // After a message with the reaction lines went out: those reactions are told. Done on the stored list, so an agent
  // the owner has since left for is marked too.
  async told(a, included, cx) {
    const dir = this.reactDir;
    const list = dir && this.ownerFor !== a.address ? await readStore(fs, dir, a.rawName, "owner") : this.owner;
    const next = markTold(list, included);
    if (this.address === a.address) this.owner = next;
    else if (this.kept.has(a.address)) Object.assign(this.kept.get(a.address), { owner: next, ownerFor: a.address });
    this.unsaved.set(a.rawName, { entries: next, address: a.address, blind: !dir && this.ownerFor !== a.address });
    await this.flushOwner();
    cx.notify();
  }

  send(cx) {
    const a = this.agent;
    const st = a && this.inputs.get(a.address);
    // While a full-terminal window is open the keyboard belongs to that terminal, never to this box.
    if (!a || !st || this.sending || this.mic.phase !== "idle" || (this.host.busy && this.host.busy())) return;
    const items = this.items();
    // Send is off while a file is still being copied.
    if (items.some((i) => !i.upload)) return;
    const text = st.value().trim();
    if (!text && !items.length) return;
    this.countdown = null;
    const why = sendBlock(a);
    if (why) { this.error = why; this.notSent = false; cx.notify(); return; }
    this.sending = true;
    this.error = "";
    this.notSent = false;
    const uploads = items.map((i) => i.upload);
    const tray = this.tray(a.address);
    tray.items = [];
    tray.errors = [];
    const putBack = () => { st.set_value(text); tray.items = [...items, ...tray.items]; };
    // The pending turn is the message as loh will send it, so the transcript's copy replaces it.
    const entry = { text: attachedText(text, uploads) };
    this.pending.push(entry);
    st.set_value("");
    this.landed = null;
    // Draw the message now, so it shows and the log scrolls to it at once, not when loh has delivered it.
    cx.notify();
    // The reactions the agent has not heard of go in front of the text, one line each.
    const included = this.owner.filter((e) => e.gone || !e.told);
    const c = tellCall(a, this.host.loh(), withReactionLines(this.owner, ownerName(this.person()), text), uploads.map((u) => u.path));
    // Only a "failed" call (loh refused, nothing was sent) puts the text back. A call that was cut
    // off may still deliver: keep the message in the log as unconfirmed and say so, so a second Send
    // does not send it twice.
    // The chat this message belongs to: this panel while it is on screen, else its kept copy (a gone one takes the writes).
    const own = () => (this.address === a.address ? this : this.kept.get(a.address) || { pending: [] });
    const unknown = () => {
      entry.unsure = true;
      own().error = `Not sure ${a.name} got it: the send did not report back and may still go out. Check the log before sending again.`;
    };
    const began = Date.now();
    cx.spawn(async (cx) => {
      // Only a rejection of exec itself says loh could not run. Everything after it is our own
      // handling, outside the try: a failure there must never read as "loh could not run".
      let r = null, rejected = null;
      try { r = await exec(c.cmd, c.args, c.options); } catch (e) { rejected = e || new Error("exec failed"); }
      this.sending = false;
      if (rejected) {
        // exec rejects when the program could not be started (loh missing, folder gone): nothing ran,
        // and the text goes back in the box. A rejection that came late may be a timeout with the
        // send still going out: treat that as unconfirmed (rejectOutcome).
        if (rejectOutcome(Date.now() - began) === "failed") {
          const o = own();
          o.pending = o.pending.filter((p) => p !== entry);
          o.notSent = true;
          o.error = `could not run loh: ${String(rejected.message || rejected || "").slice(0, 160)}`.trim();
          putBack();
        } else {
          unknown();
        }
      } else {
        const outcome = tellOutcome(r);
        if (outcome === "failed") {
          const o = own();
          o.pending = o.pending.filter((p) => p !== entry);
          o.notSent = true;
          o.error = tellError(r, a.name);
          putBack();
        } else if (outcome === "unknown") {
          unknown();
        } else if (included.length) {
          await this.told(a, included, cx);
        }
      }
      this.fetchedKey = null;
      cx.notify();
    });
  }

  // The countdown after words land in the box on screen: a render a second, and at its end the same send as the
  // button's. Another chat, a hidden panel or its agent leaving ends it first, so it only ever runs for the chat
  // shown. A text that is no longer what landed is never sent, whether or not the box reported the edit.
  countdownTick(count, cx) {
    const left = SEND_AFTER_MS - (Date.now() - count.at);
    cx.timer.after(Math.max(0, Math.min(1000, left)), (c) => {
      if (this.countdown !== count) return;
      if (Date.now() - count.at < SEND_AFTER_MS) this.countdownTick(count, c);
      else {
        this.countdown = null;
        // send() sends the box on screen, so that has to be the one the words landed in.
        if (this.address === count.address && this.inputs.get(count.address).value() === count.text) this.send(c);
      }
      try { c.notify(); } catch (_) { /* the view was reloaded or closed */ }
    });
  }

  cancelCountdown(cx) {
    if (!this.countdown) return;
    this.countdown = null;
    cx.notify();
  }

  // The box is leaving the screen: stop the countdown, and start none for a recording still going.
  holdSend() {
    this.countdown = null;
    if (this.mic.phase !== "idle") this.mic.hold = true;
  }

  // The textarea's submit event: plain Enter sends, Ctrl+Enter (secondary) and Shift+Enter keep their newline.
  // A plain Enter always takes back the one newline the textarea put in, whether or not the message goes out.
  submitted(e, st, cx) {
    const keep = !!(e && (e.secondary || e.shift));
    if (keep) { cx.notify(); return; }
    const v = st.value();
    if (this.preNl !== null && oneNewline(this.preNl, v)) st.set_value(this.preNl);
    else if (v.endsWith("\n")) st.set_value(v.slice(0, -1));
    this.preNl = null;
    const a = this.agent;
    const items = this.items();
    const nothing = !st.value().trim() && !items.length;
    const why = this.mic.phase !== "idle" ? "the mic is on" : this.sending ? "the last message is still going out" : this.host.busy && this.host.busy() ? "a full terminal window has the keyboard" : items.some((i) => !i.upload) ? "a file is still being prepared" : nothing ? "the box is empty" : a && sendBlock(a) ? "the agent is waiting on a dialog" : "";
    if (!why) this.send(cx);
    else if (nothing) cx.notify();
    else { this.error = `Enter did not send: ${why}.`; this.notSent = false; cx.notify(); }
    if (cx.timer) {
      cx.timer.after(40, (c) => {
        if (st.value() === "\n") st.set_value("");
        try { c.notify(); } catch (_) { /* the view was reloaded or closed */ }
      });
    }
  }

  // The mic button: a click starts a recording and the next one stops it. loh does the recording and the
  // transcription (`loh listen start|stop`). The words land in the message box and are sent after a countdown
  // that Matt can stop.
  micClick(cx) {
    if (this.mic.phase === "listening") { this.stopMic(cx); return; }
    const a = this.agent;
    if (this.mic.phase !== "idle" || !a || this.sending || (this.host.busy && this.host.busy())) return;
    const mic = { phase: "starting", address: a.address, name: displayName(a.name), agent: a, since: 0, stop: false };
    this.mic = mic;
    this.countdown = null;
    this.error = "";
    this.notSent = false;
    this.landed = null;
    cx.notify();
    const c = listenCall("start", a, this.host.loh());
    cx.spawn(async (cx) => {
      let r = null, rejected = null;
      try { r = await exec(c.cmd, c.args, c.options); } catch (e) { rejected = e || new Error("exec failed"); }
      if (rejected || r.code !== 0) {
        this.micOff(rejected ? voiceTrouble(rejected.message || rejected) : micError(r), cx);
        return;
      }
      mic.phase = "listening";
      mic.since = Date.now();
      if (mic.stop) { this.stopMic(cx); return; }
      this.micTick(mic, cx);
      cx.notify();
    });
  }

  // A render a second while recording, for the clock, and the stop at 1:00.
  micTick(mic, cx) {
    if (!cx.timer) return;
    const left = MIC_MAX_MS - (Date.now() - mic.since);
    cx.timer.after(Math.max(0, Math.min(1000, left)), (c) => {
      if (this.mic !== mic || mic.phase !== "listening") return;
      if (Date.now() - mic.since >= MIC_MAX_MS) { this.stopMic(c); return; }
      this.micTick(mic, c);
      try { c.notify(); } catch (_) { /* the view was reloaded or closed */ }
    });
  }

  // Stop the recording and put its words in the box it was started from. One still starting is stopped once it has.
  stopMic(cx) {
    const mic = this.mic;
    if (mic.phase === "starting") mic.stop = true;
    if (mic.phase !== "listening") return;
    // The 1:00 limit stopped it, or had by now: Matt may have walked away from it, so nothing is sent by itself.
    if (Date.now() - mic.since >= MIC_MAX_MS) { mic.capped = true; mic.hold = true; }
    mic.phase = "transcribing";
    cx.notify();
    const c = listenCall("stop", mic.agent, this.host.loh());
    cx.spawn(async (cx) => {
      let r = null, rejected = null;
      try { r = await exec(c.cmd, c.args, c.options); } catch (e) { rejected = e || new Error("exec failed"); }
      if (rejected || r.code !== 0) { this.micOff(rejected ? voiceTrouble(rejected.message || rejected) : micError(r), cx); return; }
      const st = this.inputs.get(mic.address);
      const words = String(r.stdout || "");
      if (!words.trim()) { this.micOff(micError({ code: 1, stderr: "nothing-heard" }), cx); return; }
      const text = landText(st.value(), words);
      st.set_value(text);
      st.set_selected_range({ start: text.length, end: text.length });
      this.last.set(mic.address, text);
      this.preNl = null;
      this.landed = mic.address;
      this.landedText = text;
      this.landedCapped = !!mic.capped;
      // The keyboard goes to the box, ready for Enter, but is never taken from a terminal: an Enter meant
      // for the terminal would send the message.
      if (this.address === mic.address && !(this.host.busy && this.host.busy()) && !(this.host.keyboardElsewhere && this.host.keyboardElsewhere())) st.focus();
      if (!mic.hold && cx.timer) {
        this.countdown = { address: mic.address, text, at: Date.now() };
        this.countdownTick(this.countdown, cx);
      }
      this.micOff("", cx);
    });
  }

  // The recording is over: the mic is at rest, with what went wrong on the composer's red line.
  micOff(error, cx) {
    this.mic = { phase: "idle" };
    if (error) { this.error = error; this.notSent = false; }
    cx.notify();
  }

  // A key in the message box, caught on the wrapper around it. Enter sends; Ctrl+Enter adds a line at the caret.
  key(e, cx) {
    const act = enterAction(e);
    const st = this.agent && this.inputs.get(this.agent.address);
    if (!act || !st) return;
    cx.stop_propagation();
    if (act === "send") this.send(cx);
    else st.replace("\n");
  }

  // Right-click menus (ticket #170). herdr gives a mod the right button's press (`on_mouse_down("right")`), the
  // pointer's place in the element it is on (`local_position`), the clipboard (`cx.read_from_clipboard`,
  // `cx.write_to_clipboard`) and the text box's selection and replace (`selected_range`, `replace`). A press goes to
  // the element under the pointer first and then to its parents, so a row or the box says what it is with pressRight,
  // and the panel's root, which is the only element that knows where the pointer is in the panel, opens the menu.
  // For the box it also keeps the selection as it was at this press: a click on a menu item may move the keyboard
  // off the box, and Cut and Copy act on what was selected when the menu opened.
  pressRight(target) {
    const st = target.kind === "box" && this.agent && this.inputs.get(this.agent.address);
    this.rightFor = st ? { ...target, sel: st.selected_range(), value: st.value() } : target;
  }

  rootRight(e, cx) {
    const target = this.rightFor;
    this.rightFor = null;
    if (!target) { this.closeMenu(cx); return; }
    const p = (e && e.local_position) || { x: 0, y: 0 };
    const box = target.kind === "box";
    const items = box ? this.boxItems(target.sel, cx) : [{ id: "copy", label: "Copy", enabled: true }];
    // A row's Copy takes its highlight as it is now: the click on the menu item may clear it.
    const text = box ? undefined : this.highlighted(target.key) || target.text;
    const h = items.length * MENU_ROW + 2 * MENU_PAD + 2;
    // The box is at the bottom of the panel, so its menu opens upward from the pointer; one is kept inside the panel.
    const x = Math.max(0, Math.min(p.x, this.width - MENU_W));
    const y = Math.max(0, box ? p.y - h : p.y);
    this.menu = { kind: target.kind, key: target.key, text, sel: target.sel, value: target.value, x, y, items };
    cx.notify();
  }

  // The text highlighted in a row, "" for none. A highlight that ran over several of the row's parts is joined in
  // their order, a line apart.
  highlighted(key) {
    return [...this.picks.values()].filter((p) => p.key === key).sort((a, b) => a.part - b.part).map((p) => p.text).join("\n");
  }

  // One Markdown view of row `key`, its `part`th. herdr-app 0.1.18 says what is highlighted in it
  // (on_selection_change); an older one has no such method, and Copy then takes the whole message.
  textView(viewId, src, key, part, t) {
    const view = TextView.markdown(viewId, src).selectable(true).font_family(FONT).text_size(14).line_height("20px").text_color(t.foreground);
    try {
      view.on_selection_change((s) => {
        if (s && s.text) this.picks.set(viewId, { key, part, text: s.text });
        else this.picks.delete(viewId);
      });
    } catch (_) { /* herdr-app before 0.1.18 */ }
    return view;
  }

  // Where a code block's chip sits, from its right edge. Its top right corner, except in the first block of a turn
  // with no name row: the message's own chip (24 px, or the reaction bar's 182) is there, so it sits left of that.
  codeChipRight(part, head, bar) {
    return part > 0 || head ? 6 : bar ? 190 : 34;
  }

  // A message's body. One with fenced code blocks is drawn in parts, so that each block can be hovered and shows a
  // Copy of its own, which takes the block's code alone.
  messageBody(m, id, key, head, bar, t) {
    const parts = splitCode(markdownOf(m));
    if (parts.length === 1 && parts[0].code === null) return this.textView(`msg-${id}`, parts[0].src, key, 0, t);
    return v_flex().w_full().min_w(0).gap(8).children(parts.map((p, n) => {
      const view = this.textView(`msg-${id}-${n}`, p.src, key, n, t);
      if (p.code === null) return view;
      const code = `code-${id}-${n}`;
      const done = this.copied === code;
      return div().id(code).relative().w_full()
        .on_hover((h, c) => { const was = this.codeHover; if (h) this.codeHover = code; else if (this.codeHover === code) this.codeHover = null; if (this.codeHover !== was) c.notify(); })
        .child(view)
        // The backing is solid: the chip's hover colour is see-through, and the block's language label is under it.
        .when(this.codeHover === code || done, (el) => el.child(div().absolute().top(6).right(this.codeChipRight(n, head, bar)).rounded(5).bg(t.popover)
          .child(this.copyChip(`copy-${code}`, done, (_e, c) => { c.stop_propagation(); this.copy(code, p.code, c); }, t))));
    }));
  }

  // Cut and Copy need a selection; Paste needs text on the clipboard.
  boxItems(r, cx) {
    r = r || { start: 0, end: 0 };
    const sel = r.end > r.start;
    const clip = !!cx.read_from_clipboard();
    return [{ id: "cut", label: "Cut", enabled: sel }, { id: "copy", label: "Copy", enabled: sel }, { id: "paste", label: "Paste", enabled: clip }];
  }

  closeMenu(cx) {
    if (!this.menu) return;
    this.menu = null;
    cx.notify();
  }

  // Escape closes the menu. It is caught on the panel's root, so it works wherever the keyboard is.
  menuKey(e, cx) {
    if (this.menu && e && e.key === "escape") { cx.stop_propagation(); this.closeMenu(cx); }
  }

  pickMenu(id, cx) {
    const m = this.menu;
    if (!m) return;
    const item = m.items.find((i) => i.id === id);
    if (!item || !item.enabled) return;
    this.menu = null;
    if (m.kind === "message") { this.copy(m.key, m.text, cx); return; }
    const st = this.agent && this.inputs.get(this.agent.address);
    if (!st) { cx.notify(); return; }
    // Put the selection back as it was when the menu opened, then act on it (replace works on the selection).
    // The saved range is only good for the text it was taken from: if the box changed since (typing while the
    // menu was open), act on nothing rather than on the wrong span.
    if (m.value !== undefined && st.value() !== m.value) { cx.notify(); return; }
    const r = m.sel || st.selected_range();
    st.set_selected_range(r);
    if (id === "copy" || id === "cut") {
      if (r.end > r.start) {
        cx.write_to_clipboard(st.value().slice(r.start, r.end));
        if (id === "cut") st.replace("");
      }
    } else if (id === "paste") {
      const text = cx.read_from_clipboard();
      if (text) st.replace(text);
    }
    st.focus();
    cx.notify();
  }

  menuView(t) {
    const m = this.menu;
    const row = (i) => h_flex().id(`menu-${i.id}`).h(MENU_ROW).px(8).items_center().rounded(4).text_size(13)
      .text_color(i.enabled ? t.foreground : t.muted).opacity(i.enabled ? 1 : 0.5)
      .when(i.enabled, (el) => el.cursor_pointer().hover((e) => e.bg(t.hover)).on_click((_e, c) => { c.stop_propagation(); this.pickMenu(i.id, c); }))
      .child(i.label);
    return v_flex().id("panel-menu").absolute().left(m.x).top(m.y).w(MENU_W).p(MENU_PAD).gap(0).rounded(6).border_1().border_color(t.border).bg(t.popover).shadow_lg()
      .on_mouse_down_out((_e, c) => this.closeMenu(c))
      .on_mouse_down("right", (_e, c) => c.stop_propagation())
      .children(m.items.map(row));
  }

  // Copy puts text on the clipboard and shows "Copied" on that row for COPIED_MS.
  copy(key, text, cx) {
    cx.write_to_clipboard(text);
    const was = this.copied;
    this.copied = key;
    cx.notify();
    // A row's Copy is clicked in the log's view; the "Copied" that Copy all showed is the office's to take down.
    if (was === "all" && key !== "all") this.acx.notify();
    if (cx.timer) {
      cx.timer.after(COPIED_MS, (c) => {
        if (this.copied === key) this.copied = null;
        try { c.notify(); } catch (_) { /* the view was reloaded or closed */ }
      });
    }
  }

  button(id, label, onClick, t) {
    return h_flex().id(id).px(8).py(2).rounded(5).border_1().border_color(t.border).text_size(12).text_color(t.foreground)
      .cursor_pointer().hover((e) => e.bg(t.hover)).on_click(onClick).child(label);
  }

  // Copy on hover, as an icon (design decision 10): a 24 px square in `popover` with a `border` edge and a 14 px
  // glyph in `muted`; a tick for 1.5 s after a click. The glyphs are drawn paths (draw.js iconEl).
  copyChip(id, done, onClick, t) {
    return h_flex().id(id).w(24).h(24).items_center().justify_center().rounded(5).border_1().border_color(t.border).bg(t.popover)
      .cursor_pointer().tooltip(done ? "Copied" : "Copy").hover((e) => e.bg(t.hover)).on_click(onClick)
      .child(iconEl(done ? "copied" : "copy", 14, t.muted));
  }

  // The hover bar on an agent's own message (Maya's reactions.md): the six, a divider, then Copy, where the Copy chip was.
  // 28 px tall: a 1 px edge, 1 px inside it, seven 24 px cells and 4 px either side of the divider. A cell the owner
  // has is lit with `accent` at 15 % and a 1 px accent edge. A click on a cell reacts and goes no further.
  reactBar(id, m, copied, onCopy, t) {
    const cell = (emoji) => {
      const on = ownerHas(this.owner, m.id, emoji);
      return h_flex().id(`react-${id}-${emoji}`).w(24).h(24).flex_none().items_center().justify_center().rounded(5)
        .cursor_pointer().tooltip(on ? `Remove ${emoji}` : `React ${emoji}`)
        .when(on, (el) => el.bg(t.accent + "26").border_1().border_color(t.accent))
        .hover((e) => e.bg(t.hover))
        .on_click((_e, c) => { c.stop_propagation(); this.react(m, emoji, c); })
        .child(this.glyph(emoji, t));
    };
    return h_flex().items_center().p(1).rounded(6).border_1().border_color(t.border).bg(t.popover)
      .children(REACTIONS.map(cell))
      .child(div().w(1).h(16).mx(4).bg(t.border))
      .child(h_flex().id(`copy-${id}`).w(24).h(24).items_center().justify_center().rounded(5)
        .cursor_pointer().tooltip(copied ? "Copied" : "Copy").hover((e) => e.bg(t.hover)).on_click(onCopy)
        .child(iconEl(copied ? "copied" : "copy", 14, t.muted)));
  }

  // The reactions under a message: the last child of its text column, so its 4 px gap sets them 4 px under the body.
  // The owner's own are clickable (they take the reaction back); the agent's are not.
  chips(list, m, agentName, t) {
    return h_flex().flex_wrap().gap(4)
      .children(list.map((c) => {
        const mine = c.by === "owner";
        const el = h_flex().id(`chip-${m.id}-${c.emoji}`).h(24).px(6).items_center().rounded_full().border_1()
          .tooltip(mine ? `You reacted ${c.emoji}. Click to remove` : c.seen ? `Seen by ${agentName}` : `${agentName} reacted ${c.emoji}`)
          .child(this.glyph(c.emoji, t));
        return mine
          ? el.bg(t.accent + "26").border_color(t.accent).cursor_pointer().hover((e) => e.bg(t.hover))
            .on_click((_e, cx) => { cx.stop_propagation(); this.react(m, c.emoji, cx); })
          : el.bg(t.canvas).border_color(t.border);
      }));
  }

  render(t, F, cx) {
    this.logTheme = t;
    const raw = this.agent;
    const a = { ...raw, name: displayName(raw.name) };
    const color = a.status === "blocked" ? t.blocked : a.status === "working" ? t.working : a.status === "done" ? t.done : t.idle;
    const why = sendBlock(a);

    // Name, then role and state once; Terminal and Full terminal on their own row.
    const state = `${STATE_WORDS[a.status] || cap(a.status)}${a.status === "blocked" && a.kind && a.kind !== "other" ? ` · ${a.kind}` : ""}`;
    const head = h_flex().flex_none().items_center().gap(10)
      .child(this.avatar(avatarName({ role: "assistant" }, raw), 36, t))
      .child(v_flex().flex_1().min_w(0).child(div().text_size(15).line_height("20px").font_semibold().text_color(t.foreground).child(a.name))
        .child(h_flex().gap(5).items_center().text_size(12).line_height("16px").text_color(t.muted)
          .child(div().child(`${cap(a.role || "agent")} ·`))
          .child(div().w(8).h(8).rounded_full().bg(color))
          .child(div().child(state))))
      .child(this.button("panel-close", "Close", (_e, c) => this.close(c), t));

    const actions = h_flex().flex_none().gap(8)
      .child(this.button("panel-terminal", "Terminal", (_e, c) => { this.holdSend(); this.host.terminal(raw, c); }, t).flex_1().justify_center())
      .child(this.button("panel-full-terminal", "Full terminal", (_e, c) => { this.holdSend(); this.host.fullTerminal(raw, c); }, t).flex_1().justify_center());

    // Facts the header does not carry: ticket, PR, step, note, lock.
    const facts = cardRows(a, WORDS, this.person()).filter(([k]) => k !== "Role" && k !== "State" && !(k === "Step" && (a.step === "idle" || a.step === a.status)));
    const factRows = facts.length ? v_flex().flex_none().gap(2).children(facts.map(([k, v]) => h_flex().gap(8)
      .child(div().w(52).text_size(12).text_color(t.muted).child(k))
      .child(div().flex_1().min_w(0).text_size(12).text_color(t.foreground).child(v)))) : null;

    const notice = why
      ? h_flex().flex_none().gap(8).items_center().p(8).rounded(6).bg(t.raised).border_l(3).border_color(t.blocked)
        .child(div().flex_1().min_w(0).text_size(12).text_color(t.foreground).child(why))
        .child(this.button("panel-notice-terminal", "Open terminal", (_e, c) => { this.holdSend(); this.host.fullTerminal(raw, c); }, t))
      : null;

    const tabs = h_flex().flex_none().items_center().gap(4).px(12).border_b(1).border_color(t.border)
      .child(this.tabButton("tab-chat", "Chat", "chat", 0, t))
      .child(this.tabButton("tab-activity", "Crew activity", "activity", this.blocked, t))
      .child(div().flex_1())
      .when(this.tab === "chat", (el) => el.child(div().id("panel-copy-all").text_size(12).line_height("16px").text_color(t.muted).cursor_pointer()
        .hover((e) => e.text_color(t.foreground))
        .on_click((_e, c) => this.copy("all", copyAll(withPending(this.turns, this.pending).shown, a.name, this.person()), c))
        .child(this.copied === "all" ? "Copied" : "Copy all")));

    // Header, tabs and log run edge to edge (the log's rows carry their own 12 px, so Matt's band reaches both
    // edges); a full-width divider sits between the log and the composer, which has 8 px above and 12 below.
    const top = v_flex().flex_none().gap(8).px(12).pt(12).pb(8)
      .child(head).child(actions).when(!!factRows, (el) => el.child(factRows)).when(!!notice, (el) => el.child(notice));
    const redLine = (line) => div().text_size(12).text_color(t.blocked).whitespace_normal().child(line);
    const tray = this.trays.get(raw.address) || { items: [], errors: [] };
    // A video without frames keeps its line until it is sent or removed.
    const lines = [...tray.errors, ...tray.items.filter((i) => i.upload && i.kind === "video" && !i.upload.frames.length).map((i) => noFramesLine(a.name, i.upload))];
    // Files dropped anywhere on the composer are attached, for a blocked agent too: attaching is drafting.
    const composer = v_flex().id("panel-composer").flex_none().gap(8).px(12).pt(8).pb(12).border_t(1).border_color(t.border)
      .on_drop((e, c) => this.attach(raw, (e && e.paths) || [], c))
      .when(!!this.error, (el) => el.child(redLine(this.notSent ? `Not sent: ${this.error} Your message is back in the box.` : this.error)))
      .when(lines.length > 0, (el) => el.child(v_flex().gap(4).children(lines.map(redLine))))
      .when(tray.items.length > 0, (el) => el.child(this.trayView(raw, tray.items, t)))
      .child(this.form(t, raw, why));
    return v_flex().id("panel").relative().size_full().overflow_hidden().gap(0).font_family(FONT).bg(t.canvas).border_l(1).border_color(t.border)
      .on_mouse_down("right", (e, c) => this.rootRight(e, c))
      .on_key_down((e, c) => this.menuKey(e, c))
      .child(top)
      .child(tabs)
      .child(this.tab === "chat" ? this.logEl() : this.activity(t))
      .child(composer)
      .when(!!this.menu, (el) => el.child(this.menuView(t)));
  }

  // The avatar: the person's photo in a circle with a thin border, cropped to a square (the default crop, or the
  // photo's .crop sidecar); with no photo, their floor figure as a head-and-shoulders bust (draw.js's bustEl).
  // `bg` is the colour behind the avatar. GPUI's overflow_hidden clips to the rectangle, not to rounded corners, so the
  // circle is cut by a mask: a ring twice the avatar's size whose hole is the circle, in the background colour, laid
  // over the picture (its outer circle, radius `size`, reaches past the square's corners).
  avatar(name, size, t, bg = t.canvas, owner = false) {
    const p = name ? this.photos.get(String(name).toLowerCase()) : null;
    if (!p) return bustEl(name || "?", size, t.border, owner ? "owner" : "");
    const at = placement(size, p.w, p.h, squareOf(p.w, p.h, p.crop));
    return div().flex_none().relative().w(size).h(size).overflow_hidden().bg(t.raised)
      .child(image(imagePath(appHome(), p.path)).absolute().left(at.left).top(at.top).w(at.width).h(at.height))
      .child(div().absolute().left(-size / 2).top(-size / 2).w(size * 2).h(size * 2).rounded(size).border(size / 2).border_color(bg))
      .child(div().absolute().left(0).top(0).w(size).h(size).rounded_full().border_1().border_color(t.border));
  }

  tabButton(id, label, name, badge, t) {
    const on = this.tab === name;
    return h_flex().id(id).px(8).py(4).gap(6).items_center().text_size(12).font_semibold().cursor_pointer()
      .text_color(on ? t.foreground : t.muted).border_b(2).border_color(on ? t.foreground : "#00000000")
      .on_click((_e, c) => { this.tab = name; this.logEnd = null; this.feedEnd = null; this.picks.clear(); c.notify(); })
      .child(label)
      .when(badge > 0, (el) => el.child(div().px(5).h(16).flex().items_center().rounded_full().bg(t.blocked).text_size(11).text_color(t.canvas).child(String(badge))));
  }

  // One of the mod's own icons (icons/), found under herdr-app's mods/ by the name of the office's copy.
  icon(name, size, color) {
    const el = svg(`mods/${this.host.modName ? this.host.modName() : "crew-office"}/icons/${name}.svg`).flex_none().w(size).h(size);
    // With no colour it takes the surrounding text's.
    return color ? el.text_color(color) : el;
  }

  // The row of the log the Speaking line goes under: the newest reply of the agent shown, while it is being read. -1 for none.
  speakingRow(log) {
    const who = String((this.host.speaking && this.host.speaking()) || "").toLowerCase();
    if (!who || !this.agent || who !== String(this.agent.rawName || this.agent.name).toLowerCase()) return -1;
    return log.findLastIndex((r) => r.m.role === "assistant");
  }

  speakingLine(t) {
    return h_flex().id("panel-speaking").gap(6).items_center().text_size(12).line_height("16px")
      .child(this.icon("speaker", 14, t.accent))
      .child(div().text_color(t.accent).child("Speaking"))
      .child(h_flex().id("panel-speak-stop").px(6).rounded(4).border_1().border_color(t.border).text_color(t.muted)
        .cursor_pointer().hover((e) => e.bg(t.hover)).accessibility_label("Stop reading aloud")
        // (The office owns the voice: its own context, as the click is in the log's view.)
        .on_click((_e, c) => { c.stop_propagation(); this.host.stopSpeaking(this.acx); })
        .child("■ Stop"));
  }

  // The log, Discord-style: a photo column (the placeholder is a round swatch until #35), the name and time,
  // and every line of text aligned with the name. Matt's turns sit in a shaded band across the panel.
  chatLog(t, a, cx) {
    const { shown } = withPending(this.turns, this.pending);
    const all = groupLog(shown, a.name, this.person());
    // The newest rows only. The first one drawn names its speaker, though it may continue a turn above it.
    const hidden = Math.max(0, all.length - this.logRows);
    const log = all.slice(hidden).map((r, i) => (i === 0 && hidden > 0 ? { ...r, head: true } : r));
    const eyes = seenId(shown);
    let lastChips = "";
    const speaking = this.speakingRow(log);
    const rows = log.map(({ m, head, key: id }, i) => {
      const who = speaker(m, a.name, this.person());
      const mine = m.role === "user" && !m.launch;
      const stamp = m.pending ? (m.unsure ? "Not confirmed" : "Sending…") : m.ts ? clock(new Date(m.ts)) : "";
      const key = `m-${id}`;
      // The agent's own messages get the reaction bar; every other row keeps the Copy chip alone.
      const bar = m.role === "assistant" && !m.pending && !!m.id;
      // The list of files at the end of a message to an agent is drawn as pictures, not as lines. Copy keeps it.
      const sent = m.role !== "assistant" && !m.launch ? parseAttached(m.text) : { files: [] };
      const body = m.launch
        ? div().text_size(12).text_color(t.muted).whitespace_normal().child(`Launch prompt · ${markdownOf(m)}`)
        : sent.files.length && !sent.text ? null : this.messageBody(sent.files.length ? { ...m, text: sent.text } : m, id, key, head, bar, t);
      const hovered = this.hover === key || this.copied === key;
      // Maya's spacing (changes-p1.md, Round 2): a new speaker starts 16 px under the last turn, a grouped turn 4 px;
      // 4 px between the name row and the body; 10 px between photo and text (8 at 24 px). Matt's band is 8 px
      // taller above and below his group, so its edge sits 8 px from the neighbour and 8 px from his own content.
      const pic = this.width < 320 ? 24 : 32;
      const chips = chipsFor(m, { owner: this.owner, agent: this.agentR, eyes });
      // (Counted from the end, so drawing earlier rows does not read as something new.)
      // A picture that arrives makes its row taller too.
      if (i >= log.length - FOLLOW_ROWS) lastChips += `${log.length - i}:${chips.map((c) => `${c.by}${c.emoji}`).join("")}${sent.files.map((f) => (this.pictures.has(f.path) ? "p" : "-")).join("")};`;
      const sp = rowSpace(log, i);
      const text = v_flex().flex_1().min_w(0).gap(4)
        .when(head, (el) => el.child(h_flex().gap(6).items_baseline()
          .child(div().text_size(12).line_height("16px").font_semibold().text_color(t.foreground).child(who))
          .child(div().text_size(12).line_height("16px").text_color(m.unsure ? t.blocked : t.muted).child(`${stamp}${viaMark(m)}`))))
        .when(!!body, (el) => el.child(body))
        .when(sent.files.length > 0, (el) => el.child(this.logPictures(sent.files, id, textColumn(this.width), t)))
        .when(i === speaking, (el) => el.child(this.speakingLine(t)))
        .when(chips.length > 0, (el) => el.child(this.chips(chips, m, a.name, t)));
      const row = h_flex().id(key).relative().w_full().gap(pic === 24 ? 8 : 10).px(12)
        .mt(sp.mt).pt(sp.pt).pb(sp.pb).items_start()
        .when(mine, (el) => el.bg(t.raised)).opacity(m.pending && !m.unsure ? 0.6 : 1)
        .on_mouse_down("right", () => this.pressRight({ kind: "message", key, text: copyText(m) }))
        .on_hover((h, c) => { const was = this.hover; if (h) this.hover = key; else if (this.hover === key) this.hover = null; if (this.hover !== was) c.notify(); })
        .child(head ? this.avatar(m.launch ? "" : avatarName(m, a, this.person()), pic, t, mine ? t.raised : t.canvas, m.role === "user" && !m.launch) : div().flex_none().w(pic))
        .child(text)
        .when(hovered && !m.launch, (el) => {
          const onCopy = (_e, c) => this.copy(key, copyText(m), c);
          return el.child(div().absolute().top(2).right(12)
            .child(bar ? this.reactBar(id, m, this.copied === key, onCopy, t) : this.copyChip(`copy-${id}`, this.copied === key, onCopy, t)));
        });
      return row;
    });
    // Follow the newest turn. The window holds at most 40 turns, so once it is full a new turn leaves the count
    // unchanged: the newest row's key is what says something arrived (or that Matt just sent one). A reaction
    // added to or taken off one of the last FOLLOW_ROWS rows makes it taller or shorter and pushes the newest
    // row out of view, so their chips are part of the key too. One on an older row leaves the log where it is.
    // The kit cannot read the scroll offset, so this always jumps.
    const end = log.length ? `${log[log.length - 1].key}|${lastChips}|${speaking < 0 ? speaking : log.length - speaking}` : null;
    const earlier = hidden > 0 ? [div().id("panel-earlier").flex_none().px(12).py(6).text_size(12).text_color(t.muted).cursor_pointer()
      .hover((e) => e.bg(t.hover)).on_click((_e, c) => { this.logRows += LOG_ROWS; c.notify(); })
      .child(`Show earlier messages (${hidden} more)`)] : [];
    if (end !== this.logEnd && end !== null) {
      this.logEnd = end;
      // The last child is an empty spacer that stands for the gap above the message box, so revealing it
      // brings the end of the newest row and that gap into view; a row's own bounds stop short of the gap.
      const last = earlier.length + rows.length;
      this.scroll.scroll_to_item(last);
      // A row added in this render is not laid out yet when the request is read, so the reveal can stop short
      // of it (or miss it) until something redraws the log. Ask once more a moment later, with a render.
      if (cx && cx.timer) {
        cx.timer.after(FOLLOW_AGAIN_MS, (c) => {
          if (this.logEnd !== end) return;
          this.scroll.scroll_to_item(last);
          try { c.notify(); } catch (_) { /* the view was reloaded or closed */ }
        });
      }
    }
    // The rows are direct children of the scroll area: scroll_to_item reveals a direct child
    // (gpui-kit.d.ts, ScrollHandle), so a wrapper would leave the newest one out of reach.
    const empty = !this.loaded && !shown.length ? "Loading the conversation…" : `No messages with ${a.name} yet. Anything you send goes to their terminal.`;
    return v_flex().id("panel-log").flex_1().min_h(0).gap(0).overflow_y_scroll().track_scroll(this.scroll)
      .children(rows.length ? [...earlier, ...rows, div().id("panel-log-end").flex_none().h(8)] : [div().px(12).text_size(12).text_color(t.muted).child(empty)]);
  }

  // Every change since the office opened, oldest first, scrolled to the newest.
  activity(t) {
    const rows = feedRows(this.feed);
    // Keyed on the newest row, not the count: the feed keeps its last 100 changes, so a full one stays 100 long.
    const end = `${rows.length}|${rows[rows.length - 1].at}|${rows[rows.length - 1].text}`;
    if (end !== this.feedEnd) {
      this.feedEnd = end;
      this.feedScroll.scroll_to_item(rows.length - 1);
    }
    return v_flex().id("panel-activity").flex_1().min_h(0).gap(4).px(12).py(8).overflow_y_scroll().track_scroll(this.feedScroll)
      .children(rows.map((e) => h_flex().gap(8)
        .child(div().w(36).flex_none().text_size(12).text_color(t.muted).child(e.at))
        .child(div().flex_1().min_w(0).text_size(12).text_color(e.level === "blocked" ? t.blocked : t.foreground).whitespace_normal().child(e.text))));
  }

  // The picture itself, filling a w by h box: the one `loh upload` made at that shape, or the photo cut to it.
  // null when there is none to show.
  pictureEl(info, kind, w, h) {
    const src = info && !info.gone && (info[kind] || null);
    if (src) return image(src).w(w).h(h).rounded(6);
    if (!info || info.gone || !info.full || !info.w) return null;
    const k = Math.max(w / info.w, h / info.h);
    return image(info.full).absolute().left((w - info.w * k) / 2).top((h - info.h * k) / 2).w(info.w * k).h(info.h * k);
  }

  // In a picture's place when there is none: a film glyph and the file's kind, or that the file is gone.
  filmTile(label, t) {
    return v_flex().size_full().items_center().justify_center().gap(2)
      .child(this.icon("film", 16, t.muted))
      .child(div().text_size(10).line_height("12px").text_color(t.muted).child(label));
  }

  // "▶ 0:42" at the bottom left of a video's picture.
  pill(length, size, line) {
    return h_flex().absolute().left(3).bottom(3).px(4).rounded(4).bg(PILL).text_size(size).line_height(line).font_semibold().text_color("#ffffff")
      .child(length ? `▶ ${length}` : "▶");
  }

  // The files of a message in the log: one keeps its shape, two or more are squares, three to a row at 360.
  logPictures(files, id, column, t) {
    const one = files.length === 1;
    const cell = (f, n) => {
      const info = this.pictures.get(f.path);
      const size = one && info && !info.gone ? pictureSize(info, column) : { w: SQUARE, h: SQUARE };
      const picture = this.pictureEl(info, one ? "fit" : "sq", size.w, size.h);
      const gone = !!(info && info.gone);
      return div().id(`pic-${id}-${n}`).relative().flex_none().w(size.w).h(size.h).rounded(6).overflow_hidden().bg(t.raised)
        .tooltip(`Open ${f.name}`).accessibility_label(`Open ${f.name}`)
        .when(!gone, (el) => el.cursor_pointer().on_click((_e, c) => { c.stop_propagation(); this.openFile(f.path); }))
        .child(picture || this.filmTile(gone ? "Missing" : extensionOf(f.path).toUpperCase(), t))
        .when(!!picture && f.kind === "video", (el) => el.child(this.pill(f.length, 11, "18px")))
        .when(!gone, (el) => el.child(div().id(`pic-edge-${id}-${n}`).absolute().left(0).top(0).w(size.w).h(size.h).rounded(6).border_2().border_color(CLEAR)
          .hover((e) => e.border_color(t.accent))));
    };
    return h_flex().flex_wrap().items_start().gap(SQUARE_GAP).children(files.map(cell));
  }

  // The tray above the box: a 56 px tile for each file, in the order added, with a × that is always there.
  trayView(a, items, t) {
    const tile = (item) => {
      const u = item.upload;
      const info = u && this.pictures.get(u.path);
      const picture = u && this.pictureEl(info, "tile", TILE, TILE);
      const face = !u ? h_flex().size_full().items_center().justify_center().child(this.icon("spinner", 16, t.muted).spin(900))
        : picture || this.filmTile(extensionOf(u.path).toUpperCase(), t);
      return div().id(`tray-${item.id}`).relative().flex_none().w(TILE).h(TILE).rounded(6).overflow_hidden().bg(t.raised)
        .child(face)
        .when(!!u && item.kind === "video" && u.frames.length > 0, (el) => el.child(this.pill(u.secs == null ? "" : lengthText(u.secs), 10, "12px")))
        .child(div().absolute().left(0).top(0).w(TILE).h(TILE).rounded(6).border_1().border_color(t.border))
        .child(h_flex().id(`tray-x-${item.id}`).absolute().top(3).right(3).w(18).h(18).items_center().justify_center().rounded_full()
          .bg(t.popover).border_1().border_color(t.input).text_size(12).line_height("12px").text_color(t.muted).cursor_pointer()
          .hover((e) => e.text_color(t.foreground))
          .tooltip(`Remove ${item.name}`).accessibility_label(`Remove ${item.name}`)
          .on_click((_e, c) => { c.stop_propagation(); this.remove(a, item, c); })
          .child("×"));
    };
    return h_flex().flex_wrap().gap(TILE_GAP).children(items.map(tile));
  }

  // The paperclip: the mic's twin, on the box's left.
  attachButton(t) {
    return h_flex().id("panel-attach").flex_none().w(30).h(30).items_center().justify_center().rounded(6).border_1()
      .border_color(t.border).bg(t.surface).text_color(t.muted).cursor_pointer().hover((e) => e.bg(t.hover).text_color(t.foreground))
      .accessibility_label(ATTACH).tooltip(ATTACH)
      .on_click((_e, c) => this.pick(c))
      .child(this.icon("clip", 16));
  }

  // The message box, as designed: 13 px on an 18 px line, 8 px inside the border (4 above and below), grows from
  // 1 row (28 px) to 6 (118 px). Border: muted at rest, accent at 2 px with focus; the padding gives 1 px back so
  // the box does not change size. Send is a solid button the height of the one-row box, at the box's bottom, with
  // the mic between them. While the mic records or transcribes, a line saying so stands where the box was. The
  // paperclip is on the left, except at the panel's narrowest, where dropping a file is the way in.
  form(t, a, why) {
    const on = this.focused;
    const items = this.items();
    const preparing = items.some((i) => !i.upload);
    const making = items.find((i) => !i.upload && i.kind === "video");
    const face = micFace(this.mic, { now: Date.now(), address: a.address, landed: this.landed === a.address, capped: this.landedCapped, countdown: this.countdown });
    const box = face.live ? this.liveBox(face, t) : div().flex_1().min_w(0).min_h(30).rounded(6).bg(t.surface).text_size(14).line_height("20px").text_color(t.foreground)
      .when(on, (el) => el.border_2().border_color(t.accent).px(7).py(3))
      .when(!on, (el) => el.border_1().border_color(t.muted).px(8).py(4))
      .on_key_down((e, c) => this.key(e, c))
      // A press in the box means Matt wants to edit. Not the textarea's focus event: the box often has the keyboard
      // already when the words land, and then a click on it is no new focus.
      .on_mouse_down("left", (_e, c) => this.cancelCountdown(c))
      .on_mouse_down("right", (_e, c) => { this.pressRight({ kind: "box" }); this.cancelCountdown(c); })
      .child(Textarea.new(this.inputs.get(a.address)).text_size(14).line_height("20px").p(0).border_0());
    const send = h_flex().id("panel-send").flex_none().h(30).px(14).items_center().justify_center().rounded(6).bg(t.solid)
      .text_size(13).font_bold().text_color(t.solid_foreground).opacity(why || this.sending || preparing || face.sendOff ? 0.5 : 1)
      .cursor_pointer().on_click((_e, c) => this.send(c)).child(this.sending ? "Sending…" : "Send");
    const hint = making && this.mic.phase === "idle" ? `Making frames from ${making.name}…` : face.hint;
    return v_flex().flex_none().gap(4)
      .child(h_flex().gap(6).items_end().when(this.width > PANEL_MIN, (el) => el.child(this.attachButton(t))).child(box).child(this.micButton(face, t)).child(send))
      .when(!why || this.mic.phase !== "idle" || !!face.cancel || !!making, (el) => el.child(face.cancel ? this.countdownLine(face, t) : div().text_size(11).text_color(t.muted).child(hint)));
  }

  // "Sending in 3 s · Cancel": the hint line, with a link in the style of Copy all.
  countdownLine(face, t) {
    return h_flex().gap(3).items_center().text_size(11).text_color(t.muted)
      .child(div().child(`${face.hint} ·`))
      .child(div().id("panel-send-cancel").text_color(t.foreground).cursor_pointer().hover((e) => e.text_color(t.accent))
        .on_click((_e, c) => { c.stop_propagation(); this.cancelCountdown(c); }).child("Cancel"));
  }

  // "Listening… 0:07" with a red dot, or "Transcribing…", in the box's place.
  liveBox(face, t) {
    return h_flex().id("panel-mic-live").flex_1().min_w(0).h(30).px(8).gap(8).items_center().rounded(6).border_1().border_color(t.muted).bg(t.surface)
      .text_size(14).line_height("20px").whitespace_nowrap().overflow_hidden()
      .when(this.mic.phase === "listening", (el) => el.child(div().flex_none().w(8).h(8).rounded_full().bg(t.blocked)))
      .child(div().flex_none().text_color(t.foreground).child(face.live))
      .child(div().text_color(t.muted).child(face.time));
  }

  // 30 px square, as Send is tall: the mic; a red ■ while listening; a spinner while transcribing. The icons are
  // the mod's own files (icons/), found under herdr-app's mods/ by the name of the office's copy.
  micButton(face, t) {
    const rec = face.icon === "stop";
    const busy = face.icon === "spinner" || this.mic.phase === "starting";
    const icon = this.icon(face.icon, 16, rec ? t.canvas : t.muted);
    return h_flex().id("panel-mic").flex_none().w(30).h(30).items_center().justify_center().rounded(6).border_1()
      .border_color(rec ? t.blocked : t.border).bg(rec ? t.blocked : t.surface).opacity(busy || this.sending ? 0.5 : 1)
      .accessibility_label(face.label).tooltip(face.label)
      .when(!busy, (el) => el.cursor_pointer())
      .when(!busy && !rec, (el) => el.hover((e) => e.bg(t.hover)))
      .on_click((_e, c) => this.micClick(c))
      .child(face.icon === "spinner" ? icon.spin(900) : icon);
  }
}
