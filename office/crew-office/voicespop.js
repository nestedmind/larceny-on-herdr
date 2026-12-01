// The Voices popover, under its button in the office bar: each agent with She or He, their voice and a ▶ sample.
// loh keeps the choices (`loh voices`); this reads them, sets them through it and reads them back. The pure parts
// are in voice.js. The menus are drawn here, opening in the list under their row.

import { div } from "gpui-kit";
import { v_flex, h_flex } from "gpui-base";
import { exec } from "herdr";
import { displayName } from "./chat.js";
import { GENDERS, parseInstalled, parseVoices, sampleCall, setVoiceCall, voiceForGender, voiceLabel, voicesCall, voiceTrouble } from "./voice.js";

const WIDTH = 440;

export class VoicesPopover {
  // host: { loh: () => path or undefined, dir: () => a folder in the workspace, avatar: (name, t) => element, icon: (name, size, color) => element }
  constructor(host) {
    this.host = host;
    this.open = false;
    this.rows = []; // [{ name, gender, voice }], as loh last printed them
    this.installed = { she: [], he: [] };
    this.menu = null; // the menu open now: { name, field: "gender" | "voice" }
    this.error = "";
    this.loaded = false;
    this.seq = 0; // counts reads, so an older one that answers late is dropped
  }

  toggle(cx) {
    if (this.open) { this.close(cx); return; }
    this.open = true;
    this.menu = null;
    this.error = "";
    this.load(cx);
    cx.notify();
  }

  close(cx) {
    if (!this.open) return;
    this.open = false;
    this.menu = null;
    cx.notify();
  }

  // Run one loh call: { out } when it returned 0, else { why }, loh's own line.
  async run(c) {
    let r = null;
    try { r = await exec(c.cmd, c.args, c.options); } catch (e) { return { why: String((e && e.message) || e) }; }
    if (r && r.code === 0) return { out: String(r.stdout) };
    return { why: String((r && r.stderr) || "").trim().split("\n")[0].replace(/^loh:\s*/, "") || `loh exited ${r && r.code}` };
  }

  load(cx) {
    cx.spawn((cx) => this.reload(cx));
  }

  async reload(cx) {
    const seq = ++this.seq;
    const agent = { cwd: this.host.dir() }, loh = this.host.loh();
    const held = await this.run(voicesCall(false, agent, loh));
    const have = await this.run(voicesCall(true, agent, loh));
    if (seq !== this.seq) return;
    if (held.why || have.why) this.error = voiceTrouble(held.why || have.why);
    if (!held.why) { this.rows = parseVoices(held.out); this.loaded = true; }
    if (!have.why) this.installed = parseInstalled(have.out);
    cx.notify();
  }

  // A pick from a menu: shown at once, set through loh, then read back, so a refusal shows what loh still holds.
  choose(name, field, value, cx) {
    this.menu = null;
    const row = this.rows.find((r) => r.name === name);
    const current = row && (field === "gender" ? row.gender : row.voice);
    if (!row || current === value) { cx.notify(); return; }
    const gender = field === "gender" ? value : row.gender;
    const voice = field === "voice" ? value : voiceForGender(this.rows, this.installed, name, value);
    if (!voice) { this.error = voiceTrouble(`no "${value}" voice is installed`); cx.notify(); return; }
    this.error = "";
    this.rows = this.rows.map((r) => (r === row ? { name, gender, voice } : r));
    this.seq++; // a read already out is older than this pick
    cx.notify();
    const c = setVoiceCall(name, gender, voice, { cwd: this.host.dir() }, this.host.loh());
    cx.spawn(async (cx) => {
      const set = await this.run(c);
      if (set.why) this.error = voiceTrouble(set.why);
      await this.reload(cx);
    });
  }

  sample(name, cx) {
    this.menu = null;
    this.error = "";
    cx.notify();
    const c = sampleCall(name, { cwd: this.host.dir() }, this.host.loh());
    cx.spawn(async (cx) => {
      const said = await this.run(c);
      if (said.why) { this.error = voiceTrouble(said.why); cx.notify(); }
    });
  }

  // A cell that opens its row's menu: the current choice and a ▾.
  pick(id, name, field, label, t) {
    const on = !!this.menu && this.menu.name === name && this.menu.field === field;
    return h_flex().id(id).h(26).px(8).gap(6).items_center().justify_between().rounded(6).border_1().border_color(on ? t.accent : t.border).bg(t.surface)
      .text_size(12).text_color(t.foreground).whitespace_nowrap().cursor_pointer().hover((e) => e.bg(t.hover))
      .accessibility_label(`${displayName(name)}'s ${field === "gender" ? "She or He" : "voice"}: ${label}`)
      .on_click((_e, c) => { c.stop_propagation(); this.menu = on ? null : { name, field }; c.notify(); })
      .child(div().child(label))
      .child(div().text_size(10).text_color(t.muted).child("▾"));
  }

  menuRows(row, t) {
    const gender = this.menu.field === "gender";
    const options = gender ? GENDERS : this.installed[row.gender].map((v) => [v, voiceLabel(v)]);
    const current = gender ? row.gender : row.voice;
    return v_flex().flex_none().ml(102).mb(8).p(4).rounded(6).border_1().border_color(t.border).bg(t.surface)
      .children(options.length ? options.map(([value, label]) => h_flex().id(`voice-opt-${row.name}-${value}`).flex_none().h(24).px(8).items_center().rounded(4)
        .text_size(12).text_color(t.foreground).cursor_pointer().when(value === current, (el) => el.bg(t.raised)).hover((e) => e.bg(t.hover))
        .on_click((_e, c) => { c.stop_propagation(); this.choose(row.name, this.menu ? this.menu.field : "voice", value, c); })
        .child(label)) : [div().px(8).text_size(12).text_color(t.muted).child("No voice of this kind is installed.")]);
  }

  row(r, t) {
    const line = h_flex().id(`voice-row-${r.name}`).flex_none().items_center().gap(8).py(8)
      .child(this.host.avatar(r.name, t))
      .child(div().flex_none().w(70).text_size(13).font_semibold().text_color(t.foreground).truncate().child(displayName(r.name)))
      .child(this.pick(`voice-gender-${r.name}`, r.name, "gender", r.gender === "she" ? "She" : "He", t).flex_none().w(58))
      .child(this.pick(`voice-pick-${r.name}`, r.name, "voice", voiceLabel(r.voice), t).flex_1().min_w(0))
      .child(h_flex().id(`voice-play-${r.name}`).flex_none().w(26).h(26).items_center().justify_center().rounded(6).border_1().border_color(t.border).bg(t.surface)
        .cursor_pointer().hover((e) => e.bg(t.hover)).accessibility_label(`Play a sample of ${displayName(r.name)}'s voice`).tooltip("Play a sample")
        .on_click((_e, c) => { c.stop_propagation(); this.sample(r.name, c); })
        .child(this.host.icon("play", 14, t.muted)));
    const open = !!this.menu && this.menu.name === r.name;
    return v_flex().flex_none().border_t(1).border_color(t.border).child(line).when(open, (el) => el.child(this.menuRows(r, t)));
  }

  // `room` is { width, height }, the space under the bar: a short office scrolls the list, a narrow one narrows it.
  render(t, room) {
    const width = Math.max(0, Math.min(WIDTH, room.width - 16));
    const head = h_flex().flex_none().items_center().px(12).py(8).border_b(1).border_color(t.border)
      .child(div().flex_1().text_size(14).font_semibold().text_color(t.foreground).child("Voices"))
      .child(div().id("voices-done").text_size(12).text_color(t.muted).cursor_pointer().hover((e) => e.text_color(t.foreground))
        .on_click((_e, c) => { c.stop_propagation(); this.close(c); }).child("Done"));
    const list = v_flex().id("voices-list").flex_1().min_h(0).px(12).pb(12).overflow_y_scroll()
      .child(div().flex_none().py(8).text_size(12).text_color(t.muted).child("Each agent's replies are read in their own voice."))
      .when(!!this.error, (el) => el.child(div().id("voices-error").flex_none().pb(8).text_size(12).text_color(t.blocked).child(this.error)))
      .children(this.rows.length ? this.rows.map((r) => this.row(r, t)) : [div().text_size(12).text_color(t.muted).child(this.loaded ? "No agents to list." : this.error ? "" : "Reading the voices…")]);
    // A click inside it stays in it: nothing under the popover is picked.
    return v_flex().id("voices-pop").absolute().top(36).right(Math.max(8, Math.min(96, room.width - width - 8))).w(width).max_h(Math.max(120, room.height - 48))
      .rounded(8).border_1().border_color(t.border).bg(t.popover).shadow_lg()
      .on_click((_e, c) => c.stop_propagation())
      .on_mouse_down("right", (_e, c) => c.stop_propagation())
      .child(head).child(list);
  }
}
