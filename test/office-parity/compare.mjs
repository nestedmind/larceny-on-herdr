// What the office drew, against what the prototype says. Every check is a function in CHECKS that gets the
// prototype's data (P), what the office drew (r) and the case, and reports differences through `diff`.
// A difference over LIMIT px in a position or size is a finding. Positions are px at the scale the office fitted.
//
// A thing in a room may sit anywhere the room's growth allows (crew.js grows rooms to match the pane): its expected
// position is a range, [prototype position + the room's shift, + the room's growth]. On the prototype-sized floor
// the growth is nil, so the range is one point.

export const LIMIT = 1;

// The prototype has two repos. A case with two is held to its rooms, desks and seats as they are; for another number
// of repos its floor is worked out from its api room by `ruled` below.
const worldOf = (P, n) => {
  const bottom = ["matt", "kitchen", "lounge", "pong", "rest"].map((k) => [k, P.ROOMS[k]]);
  if (n !== 2) return ruled(P, n, bottom);
  const rooms = new Map([["#0", P.ROOMS.api], ["#1", P.ROOMS.web], ["leads", P.ROOMS.leads], ["meet", P.ROOMS.meet], ...bottom]);
  const desks = new Map([["matt", P.MATT_DESK]]);
  ["api", "web"].forEach((repo, i) => P.DESKS.filter((d) => d.room === repo).forEach((d, j) => desks.set(`#${i}:${j + 1}`, d)));
  for (const key of ["opemipo", "maya", "scofield", "amy"]) desks.set(key, P.DESKS.find((q) => q.key === key));
  return { rooms, desks, spots: P.SPOTS, meetSeats: P.MEET_SEATS, bed: P.DOG_BED };
};

const ruled = (P, n, bottom) => {
  const a = P.ROOMS.api;
  // The rule for the top row, which is crew.js's (the prototype only names the widths, in ROOM_W): each repo room and the
  // meeting room are as wide as each other, their least width or whatever fills the prototype's floor beside the leads
  // room, whose width never changes. KEEP IN STEP WITH worldFor.
  const side = Math.max(P.ROOM_W.repo, P.ROOM_W.meet, (P.W - P.ROOM_W.leads) / (n + 1));
  const rooms = new Map();
  for (let i = 0; i < n; i++) rooms.set("#" + i, { ...a, x: i * side, w: side, door: i * side + side / 2 });
  rooms.set("leads", { ...P.ROOMS.leads, x: n * side, w: P.ROOM_W.leads, door: n * side + (P.ROOMS.leads.door - P.ROOMS.leads.x) });
  const meetX = n * side + P.ROOM_W.leads;
  rooms.set("meet", { ...P.ROOMS.meet, x: meetX, w: side, door: meetX + side / 2 });
  for (const [k, room] of bottom) rooms.set(k, room);
  // Desks, by the office's room key: repo rooms repeat the prototype's api pod; leads moves with its room.
  const desks = new Map();
  const moveBy = (d, dx) => ({ ...d, x: d.x + dx, cx: d.cx + dx, seat: { x: d.seat.x + dx, y: d.seat.y } });
  const pod = P.DESKS.filter((d) => d.room === "api");
  for (let i = 0; i < n; i++) pod.forEach((d, j) => desks.set(`#${i}:${j + 1}`, moveBy(d, rooms.get("#" + i).door - a.door)));
  for (const key of ["opemipo", "maya", "scofield", "amy"]) desks.set(key, moveBy(P.DESKS.find((q) => q.key === key), rooms.get("leads").door - P.ROOMS.leads.door));
  desks.set("matt", P.MATT_DESK);
  const shift = (o) => ({ ...o, x: o.x + rooms.get("meet").door - P.ROOMS.meet.door });
  return { rooms, desks, spots: P.SPOTS, meetSeats: { yoda: shift(P.MEET_SEATS.yoda), sara: shift(P.MEET_SEATS.sara) }, bed: P.DOG_BED };
};

/** Where an item may be, in world units: [lo, hi] on each axis. `room` carries the shift and growth (crew.js mkRoom). */
// Matt's change of 19 Nov (#176 PR): the lounge's sofa stands near the top wall, 6 units lower than the prototype's (its back at y 174, clear of the
// LOUNGE label), so its three seats are 6 units lower than the prototype's and keep to the wall as the room grows (no share of the room's extra height).
const SOFA_SEATS = 3, SOFA_DOWN = 6;
const spotRange = (room, kind, i, s) => (kind === "lounge" && i < SOFA_SEATS ? { x: rangeIn(room, s.x, s.y).x, y: [s.y + SOFA_DOWN + room.sy, s.y + SOFA_DOWN + room.sy] } : rangeIn(room, s.x, s.y));
const rangeIn = (room, x, y) => ({ x: [x + room.sx, x + room.sx + room.gw], y: [y + room.sy, y + room.sy + room.gh] });

class Findings {
  constructor(k) { this.k = k; this.list = []; this.counted = 0; }
  /** `lo`..`hi` is the range the prototype allows (world units); `got` the office's value (world units). Compared in px. */
  axis(check, id, field, got, [lo, hi], extra = {}) {
    this.counted++;
    const px = (got - (got < lo ? lo : got > hi ? hi : got)) * this.k;
    if (Math.abs(px) > LIMIT) this.list.push({ check, id, field, got: +(got * this.k).toFixed(2), want: [+(lo * this.k).toFixed(2), +(hi * this.k).toFixed(2)], off: +px.toFixed(2), ...extra });
  }
  point(check, id, got, range, extra) { this.axis(check, id, "x", got.x, range.x, { ...extra, y: got.y }); this.axis(check, id, "y", got.y, range.y, { ...extra, x: got.x }); }
  px(check, id, field, got, want) { this.axis(check, id, field, got / this.k, [want / this.k, want / this.k]); }
}

const roomsOf = (L) => {
  const repos = L.rooms.filter((r) => r.kind === "repo");
  return { repos, byKind: (kind) => L.rooms.find((r) => r.kind === kind), keyed: (key) => (key.startsWith("#") ? repos[+key.slice(1)] : L.rooms.find((r) => r.kind === key)) };
};

export const CHECKS = {
  /** Each room's place, size and door in the prototype's own coordinates, and that a row of rooms fills the floor. */
  rooms(f, { P, r }) {
    const { L } = r;
    const n = L.rooms.filter((q) => q.kind === "repo").length;
    const W = worldOf(P, n);
    const { keyed } = roomsOf(L);
    for (const [key, e] of W.rooms) {
      const q = keyed(key);
      const id = q ? q.key : key;
      if (!q) { f.list.push({ check: "rooms", id, field: "missing", got: null, want: key, off: Infinity }); continue; }
      const door0 = q.door - (q.sx + 0.5 * q.gw);
      for (const [field, got, want] of [["x0", q.x0, e.x], ["y0", q.y0, e.y], ["w0", q.w0, e.w], ["h0", q.h0, e.h], ["door0", door0, e.door]]) f.axis("rooms", id, field, got, [want, want]);
    }
    for (const row of ["top", "bottom"]) {
      const rs = L.rooms.filter((q) => q.row === row).sort((a, b) => a.x - b.x);
      let x = 0;
      for (const q of rs) { f.axis("rooms", q.key, "row-contiguous", q.x, [x, x]); x = q.x + q.w; }
      f.axis("rooms", row + "-row", "fills-floor", x, [L.W, L.W]);
    }
    const leads = keyed("leads");
    if (leads) f.axis("rooms", leads.key, "w", leads.w, [P.ROOM_W.leads, P.ROOM_W.leads]);
    f.axis("rooms", "floor", "width-at-least-prototype", Math.max(L.W, P.W), [L.W, L.W]);
  },

  /** Desks, their seats, Matt's desk, the standing spots, the meeting seats and the dog's bed. */
  furniture(f, { P, r }) {
    const { L } = r;
    const n = L.rooms.filter((q) => q.kind === "repo").length;
    const W = worldOf(P, n);
    const { repos } = roomsOf(L);
    const roomOf = (d) => (d.room === "leads" || d.room === "matt" ? L.rooms.find((q) => q.kind === d.room) : L.rooms.find((q) => q.key === d.room));
    const mapKey = (d) => { const i = repos.findIndex((q) => q.key === d.room); return i >= 0 ? `#${i}:${d.key.slice(d.key.lastIndexOf(":") + 1)}` : d.key; };
    for (const d of [...L.desks, L.mattDesk]) {
      const e = W.desks.get(mapKey(d));
      if (!e) { f.list.push({ check: "desks", id: d.key, field: "missing", got: null, want: mapKey(d), off: Infinity }); continue; }
      const q = roomOf(d);
      f.point("desks", d.key, { x: d.x, y: d.y }, rangeIn(q, e.x, e.y));
      f.point("seats", d.key, d.seat, rangeIn(q, e.seat.x, e.seat.y));
      f.axis("desks", d.key, "w", d.w, [e.w, e.w]); f.axis("desks", d.key, "h", d.h, [e.h, e.h]);
    }
    for (const [room, list] of Object.entries(L.spots)) {
      const q = L.rooms.find((x) => x.kind === room);
      list.forEach((p, i) => f.point("spots", `${room}:${i}`, p, spotRange(q, room, i, W.spots[room][i])));
    }
    const meet = L.rooms.find((q) => q.kind === "meet");
    for (const id of ["yoda", "sara"]) f.point("seats", "meet:" + id, L.meetSeats[id], rangeIn(meet, W.meetSeats[id].x, W.meetSeats[id].y));
    f.point("furniture", "dog-bed", L.bed, rangeIn(L.rooms.find((q) => q.kind === "lounge"), W.bed.x, W.bed.y));
  },

  /** Where each person stands: at a desk's seat, on one of a room's spots, at a meeting seat, at Matt's desk. */
  people(f, { P, r, c }) {
    const { L } = r;
    // A person the case names (c.expect) has the place the prototype's state for them gives: see the `states` check.
    const named = (id) => !!c && !!c.expect && id in c.expect;
    const n = L.rooms.filter((q) => q.kind === "repo").length;
    const W = worldOf(P, n);
    const { repos } = roomsOf(L);
    const deskBy = new Map(L.desks.concat([L.mattDesk]).map((d) => [d.key, d]));
    // Who sits at which desk is the prototype's: Scofield and Amy at their own, Matt at his, and the helpers at the
    // desks its HOME_DESK names, which are in the leads room ("maya", "opemipo").
    const wantDesk = { scofield: "scofield", amy: "amy", matt: "matt", maya: P.HOME_DESK.maya, opemipo: P.HOME_DESK.opemipo };
    for (const p of L.people) {
      const want = wantDesk[p.id];
      const atDesk = named(p.id) ? P.PLACE_OF_THEN[c.expect[p.id]] === "desk" : p.id === "matt" || ((p.id === "scofield" || p.id === "amy") ? p.state === "working" || p.state === "blocked" : p.running);
      if (want && atDesk && p.place !== "desk" && p.place !== "matt") f.list.push({ check: "people", id: p.id, field: "place", got: p.place, want: "desk " + want, off: Infinity });
      else if (want && atDesk && p.desk !== want) f.list.push({ check: "people", id: p.id, field: "desk", got: p.desk, want, off: Infinity });
      if (!named(p.id) && (p.id === "yoda" || p.id === "sara") && p.running && p.place !== "meeting") f.list.push({ check: "people", id: p.id, field: "place", got: p.place, want: "meeting", off: Infinity });
    }
    for (const p of L.people) {
      if (p.id === "dog") { if (p.state === "sleep") f.point("people", p.id, p, rangeIn(L.rooms.find((q) => q.kind === "lounge"), W.bed.x, W.bed.y)); continue; }
      if (p.place === "desk" || p.place === "matt") {
        const d = deskBy.get(p.desk);
        const i = repos.findIndex((q) => q.key === d.room);
        const e = W.desks.get(i >= 0 ? `#${i}:${d.key.slice(d.key.lastIndexOf(":") + 1)}` : d.key);
        const q = i >= 0 ? repos[i] : L.rooms.find((x) => x.kind === d.room);
        f.point("people", p.id, p, rangeIn(q, e.seat.x, e.seat.y), { place: p.place + ":" + p.desk });
      } else if (p.place === "meeting") {
        const e = W.meetSeats[p.id];
        f.point("people", p.id, p, rangeIn(L.rooms.find((q) => q.kind === "meet"), e.x, e.y), { place: "meeting" });
      } else {
        const q = L.rooms.find((x) => x.kind === p.place);
        const spots = W.spots[p.place] || [];
        // The spot is the one nearest to where the person stands; the distance from it is the finding.
        let best = null;
        const out = (v, [lo, hi]) => (v < lo ? lo - v : v > hi ? v - hi : 0);
        spots.forEach((s, i) => { const g = spotRange(q, p.place, i, s); const d = Math.hypot(out(p.x, g.x), out(p.y, g.y)); if (!best || d < best.d) best = { d, g }; });
        if (!best) f.list.push({ check: "people", id: p.id, field: "place", got: p.place, want: "a room with spots", off: Infinity });
        else f.point("people", p.id, p, best.g, { place: p.place });
      }
    }
  },

  /**
   * Where the prototype's state machine puts someone in each state a case names (c.expect: { id: prototype state }): its own
   * PLACE_OF_THEN says the room (waitReview in the kitchen, pingpong and escalated at ping pong, resting in the rest room, away
   * and lounge in the lounge, a working state at the desk). Each named person must be in that room, and (people check) at a
   * seat or spot the prototype has there. Which state a real session is in is the ticket's table, in cases.mjs next to each case.
   * The prototype's own timings, 15 s in the kitchen and 2 s when someone plays alone before ping pong, are in the cases' `advance`.
   */
  states(f, { P, r, c }) {
    const rooms = { desk: ["desk"], "ping pong": ["pong"], "rest room": ["rest"], kitchen: ["kitchen"], lounge: ["lounge"], meeting: ["meeting"] };
    for (const [id, state] of Object.entries((c && c.expect) || {})) {
      const p = r.L.people.find((q) => q.id === id);
      const want = P.PLACE_OF_THEN[state];
      const ok = rooms[want];
      if (!p || !ok) { f.list.push({ check: "states", id, field: "state", got: p ? p.place : null, want: `a place for prototype state ${state}`, off: Infinity }); continue; }
      f.counted++;
      const place = p.place === "matt" ? "desk" : p.place;
      if (!ok.includes(place)) f.list.push({ check: "states", id, field: "place", got: p.place, want: `${want} (the prototype's ${state})`, off: Infinity });
    }
  },

  /** What the render drew: each figure on its person, the floor element at the size the office fitted, each click target on its figure. */
  render(f, { r }) {
    const { L, k } = r;
    f.px("render", "floor", "w", r.floorBox.w, L.W * k);
    f.px("render", "floor", "h", r.floorBox.h, L.H * k);
    for (const p of L.people) {
      const d = r.people[p.id];
      if (!d) { f.list.push({ check: "render", id: p.id, field: "figure-missing", got: null, want: [p.x * k, p.y * k], off: Infinity }); continue; }
      f.px("render", p.id, "figure-x", d.x, p.x * k); f.px("render", p.id, "figure-y", d.y, p.y * k);
      // Everyone with an agent, and everyone not running except Matt and the dog, opens something when clicked.
      const clickable = !!p.agent || (!p.running && p.id !== "matt" && p.id !== "dog");
      const h = r.hits[p.id];
      if (!h) { if (clickable) f.list.push({ check: "hit", id: p.id, field: "click-target-missing", got: null, want: "a click target on the figure", off: Infinity }); continue; }
      f.px("hit", p.id, "centre-x", h.x + h.w / 2, p.x * k); f.px("hit", p.id, "centre-y", h.y + h.h / 2, p.y * k);
      // The prototype opens an agent for a click within 8 units of them: the target is that circle's square at most,
      // and at least the 14 units the office gives it, so a target shrunk to nothing is reported.
      for (const [field, size] of [["w", h.w], ["h", h.h]]) f.axis("hit", p.id, field, size / k, [14, 16]);
    }
  },

  /**
   * Name tags, as the prototype places them (its syncTags): every figure has one; it is centred on its person (kept 2 units
   * inside the floor's edge, and inside its bottom edge), 9 units below them, or above them when they are seated at a desk of side "n" (the
   * prototype's topRowSeated, taken from the prototype's own desk data, not from the office's layout). Tags are placed
   * in order of their person's y, then x; one that would cover a tag already placed moves to just clear of it (below
   * it, or above it for a tag above; 0.6 units of gap), up to four times. This replays that, so a crowd is exact. The office's known differences are KNOWN in cases.mjs.
   *
   * KEEP IN STEP WITH main.js: the sizes below (a tag's height from its lines, a chip's width from its text) are
   * main.js's own sizing rules in `sized` (render) and its tag() lines, copied here because the node stub has no layout.
   * If either place changes, change both, or this check fails for the right reason.
   */
  tags(f, { P, r }) {
    const { L, k } = r;
    const fw = r.floorBox.w;
    const n = L.rooms.filter((q) => q.kind === "repo").length;
    const W = worldOf(P, n);
    const { repos } = roomsOf(L);
    const deskBy = new Map(L.desks.concat([L.mattDesk]).map((d) => [d.key, d]));
    const sideOf = (p) => {
      if (p.place !== "desk") return null;
      const d = deskBy.get(p.desk);
      const i = repos.findIndex((q) => q.key === d.room);
      const e = W.desks.get(i >= 0 ? `#${i}:${d.key.slice(d.key.lastIndexOf(":") + 1)}` : d.key);
      return e ? e.side : null;
    };
    const items = [];
    for (const p of L.people) {
      const t = r.tags[p.agent ? p.agent.address : p.id];
      const d = r.people[p.id];
      if (!t || !d) { f.list.push({ check: "tags", id: p.id, field: "tag-missing", got: null, want: "a name tag on the figure", off: Infinity }); continue; }
      const a = p.agent;
      const where = a ? [a.repo, a.pr, a.round].some(Boolean) : false;
      const w = a ? t.w : (p.name.length + (p.running || p.id === "matt" || p.id === "dog" ? 0 : 9)) * 6.4 + 26;
      const h = a ? 4 + 13 + 11 + (where ? 11 : 0) + (a.withMatt ? 13 : 0) : 17;
      // The office's rule for the top row's narrow rooms (not the prototype's): the tag of someone at a desk or at the
      // meeting table stays 2 px inside that room. (An upper tag at the table has its own rules; no case has one.)
      const desk = p.place === "desk" ? deskBy.get(p.desk) : null;
      const room = desk ? L.rooms.find((q) => q.key === desk.room) : p.place === "meeting" && p.face !== "s" ? L.rooms.find((q) => q.kind === "meet") : null;
      const held = (x) => (room ? Math.min(Math.max(x, room.x * k + 2), Math.max(room.x * k + 2, (room.x + room.w) * k - w - 2)) : x);
      // The office's rule for the room signs (ticket #206, also not the prototype's): a tag above someone at a top desk goes no
      // higher than 1 px under the room's sign, which hangs 3 units down and is as high as its text (draw.js roomNameBox).
      const size = Math.max(7, Math.max(8, Math.min(11, 5 * k)) - 1);
      items.push({ p, t, d, w, h, held, up: sideOf(p) === "n", under: desk ? 3 * k + size + 5 + 1 : 0 });
    }
    // Another office rule (ticket #223, not the prototype's): no tag covers a bottom-row room's sign, which lies at the room's bottom
    // middle, its lower edge 3 units above the floor's bottom and as high as its text. A tag that would goes to the other side of its person.
    const size = Math.max(7, Math.max(8, Math.min(11, 5 * k)) - 1);
    const signs = L.rooms.filter((q) => q.row === "bottom").map((q) => {
      const full = q.label.length * size * 0.62 + 12, sw = Math.min(full, Math.max(0, q.w * k - 4));
      return { x: (q.x + q.w / 2) * k - sw / 2, y: (q.y + q.h - 3) * k - (size + 5), w: sw, h: size + 5 };
    });
    const onSign = (x, y, a) => signs.some((s) => x < s.x + s.w && s.x < x + a.w && y < s.y + s.h && s.y < y + a.h);
    // The prototype's own rules, in its units (u = px a unit here): a 0.6 unit gap, the tag kept 2 units inside the
    // floor's edges, and pulled back inside the bottom edge. One rule here is the office's and not the prototype's,
    // `held` above (ticket #202): it is part of the office's design for the narrow rooms, so it is not listed as a
    // difference, and a change to it in main.js must be made here too. Where the office differs from this replay, the
    // difference is listed in KNOWN (cases.mjs) with its ticket and is not counted as a failure.
    const placed = [];
    for (const a of [...items].sort((s, u) => s.d.y - u.d.y || s.d.x - u.d.x)) {
      const x0 = a.held(a.d.x - a.w / 2); // the prototype tests overlap on the box before the floor's edges hold it
      let y = a.up ? a.d.y - 10 * k - a.h : a.d.y + 9 * k;
      for (let i = 0; i < 4; i++) {
        const hit = placed.find((q) => x0 < q.x + q.w && q.x < x0 + a.w && y < q.y + q.h && q.y < y + a.h);
        if (!hit) break;
        y = a.up ? hit.y - a.h - 0.6 * k : hit.y + hit.h + 0.6 * k;
      }
      y = Math.max(2 * k, y);
      if (a.up) y = Math.max(y, a.under);
      const left = a.held(Math.min(Math.max(a.d.x, a.w / 2 + 2 * k), fw - a.w / 2 - 2 * k) - a.w / 2);
      // (Someone still walking has the tag just below them, wherever that is: the rule is for those at rest.)
      if (!a.up && !r.walking.has(a.p.id) && onSign(left, y, a)) {
        let alt = a.d.y - 10 * k - a.h;
        for (let i = 0; i < 4; i++) {
          const hit = placed.find((q) => x0 < q.x + q.w && q.x < x0 + a.w && alt < q.y + q.h && q.y < alt + a.h);
          if (!hit) break;
          alt = hit.y - a.h - 0.6 * k;
        }
        if (!onSign(left, alt, a)) y = Math.max(2 * k, alt);
      }
      placed.push({ x: x0, y, w: a.w, h: a.h });
      f.px("tags", a.p.id, "x", a.t.x, left);
      f.px("tags", a.p.id, "y", a.t.y, Math.min(y, r.floorBox.h - a.h - 2 * k));
    }
  },

  /** One walk, kitchen to leads: the office's route is the prototype's pathTo, and every sample along it is on that route. */
  async route(f, { P, r, crew, proto, route }) {
    if (!route) return;
    const { L, k } = r;
    const n = L.rooms.filter((q) => q.kind === "repo").length;
    if (n !== 2) return; // the prototype has two repos: no route of its own to compare with
    const from = P.SPOTS[route.from.room][route.from.spot];
    const toDesk = P.DESKS.find((d) => d.key === route.to.desk);
    const to = toDesk.seat;
    const theirs = await proto.pathTo(route.id, from, to);
    const mine = crew.pathTo(L, route.id, from, to);
    f.axis("route", route.id, "points", mine.length, [theirs.length, theirs.length]);
    theirs.forEach((p, i) => { if (mine[i]) f.point("route", route.id + ":" + i, mine[i], { x: [p.x, p.x], y: [p.y, p.y] }); });
    // Samples along the walk the office would make: each must lie on a leg of the prototype's route.
    const legs = crew.legsOf(from, mine);
    const total = legs.reduce((s, l) => s + l.ms, 0);
    const poly = [from, ...theirs];
    for (let i = 0; i <= route.samples; i++) {
      const pos = crew.posAt(from, legs, (total * i) / route.samples);
      let best = Infinity;
      for (let j = 1; j < poly.length; j++) best = Math.min(best, distToSegment(pos, poly[j - 1], poly[j]));
      f.axis("route", route.id, `sample-${i}-off-route`, best, [0, 0]);
    }
  },
};

function distToSegment(p, a, b) {
  const dx = b.x - a.x, dy = b.y - a.y;
  const len2 = dx * dx + dy * dy;
  const t = len2 === 0 ? 0 : Math.max(0, Math.min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2));
  return Math.hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy));
}

/** Runs every check on one case. Returns { counted, findings }. */
export async function compareCase(ctx) {
  const f = new Findings(ctx.r.k);
  for (const [name, check] of Object.entries(CHECKS)) {
    const before = f.list.length;
    await check(f, ctx);
    for (let i = before; i < f.list.length; i++) f.list[i].group = f.list[i].check || name;
  }
  return { counted: f.counted, findings: f.list };
}

/** Colours the office draws with, against the prototype's tokens: any that differ, or are missing, as findings. */
export function comparePalette(officePal, protoPal, look) {
  const out = [];
  // Each person's hair, skin and shirt (the prototype's --p-<id>-* tokens) against the office's look(id).
  for (const [id, c] of Object.entries(protoPal.people || {})) {
    const have = look(id === "matt" ? "owner" : id);
    ["hair", "skin", "shirt"].forEach((part, i) => { if (String(have[i]).toLowerCase() !== String(c[part]).toLowerCase()) out.push({ check: "palette", id: `${id}.${part}`, field: "colour", got: have[i], want: c[part], off: Infinity }); });
  }
  const same = (a, b) => String(a).toLowerCase() === String(b).toLowerCase();
  for (const [k, want] of Object.entries(protoPal)) {
    if (k === "people" || !(k in officePal)) continue; // a token the office does not draw with
    if (Array.isArray(want)) want.forEach((w, i) => { if (w && officePal[k][i] && !same(officePal[k][i], w)) out.push({ check: "palette", id: `${k}[${i}]`, field: "colour", got: officePal[k][i], want: w, off: Infinity }); });
    else if (!same(officePal[k], want)) out.push({ check: "palette", id: k, field: "colour", got: officePal[k], want, off: Infinity });
  }
  return out;
}
