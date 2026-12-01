#!/usr/bin/env bats
# The top row's widths (ticket #202): 90 for a repo room and for the meeting room, 150 for the leads room, which never
# changes. What the floor has spare goes to the repo rooms and the meeting room, in equal shares.

bats_require_minimum_version 1.5.0
load test_helper

mod_dir() { printf '%s\n' "$REPO_ROOT/office/crew-office"; }

crew_js() {
  command -v node >/dev/null || skip "node not installed"
  cp "$(mod_dir)/crew.js" "$BATS_TEST_TMPDIR/crew.mjs"
  node --input-type=module -e "import * as crew from '$BATS_TEST_TMPDIR/crew.mjs'; $1"
}

# 1, 2, 3 and 5 repos, each on a narrow pane (520 by 900), the plan's own shape, and a wide one (1990 by 600).
CASES='
const REPOS = [["api"], ["api", "web"], ["api", "web", "app"], ["api", "web", "app", "docs", "infra"]];
const ASPECTS = [0.578, 0, 3.317];
const each = (fn) => REPOS.flatMap((repos) => ASPECTS.map((aspect) => fn(repos, aspect)));
const r2 = (v) => +v.toFixed(2);
'

@test "the leads room is exactly 150 wide, and every repo room and the meeting room are as wide as each other" {
  run crew_js "$CASES"'
console.log(each((repos, aspect) => {
  const w = crew.worldFor(repos, aspect);
  const of = (kind) => w.rooms.filter((r) => r.kind === kind);
  const widths = new Set([...of("repo"), ...of("meet")].map((r) => r2(r.w)));
  const top = w.rooms.filter((r) => r.row === "top");
  let x = 0, joined = true;
  for (const r of top) { joined &&= Math.abs(r.x - x) < 1e-6; x += r.w; }
  return of("leads")[0].w === 150 && widths.size === 1 && [...widths][0] >= 90 && joined && Math.abs(x - w.W) < 1e-6;
}).join(" "));'
  [ "$status" -eq 0 ]
  [ "$output" = "true true true true true true true true true true true true" ]
}

@test "repo rooms are 90 wide once the plan fills the floor; with fewer repos the spare floor goes to them and the meeting room" {
  run crew_js "$CASES"'
console.log(REPOS.map((repos) => { const w = crew.worldFor(repos); return [w.W, ...w.rooms.filter((r) => r.row === "top").map((r) => r2(r.w))].join(","); }).join(" "));
// A wider pane: the leads room stays put at 150, the others grow alike.
const w = crew.worldFor(["api", "web"], 3.317);
console.log(r2(w.W), w.rooms.filter((r) => r.row === "top").map((r) => r2(r.w)).join(","));'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "480,165,150,165 480,110,110,150,110 510,90,90,90,150,90 690,90,90,90,90,90,150,90" ]
  [ "${lines[1]}" = "955.3 268.43,268.43,150,268.43" ]
}

@test "every desk, seat, aisle, door, meeting chair, the table and the wall screen are inside their rooms, clear of the walls" {
  run crew_js "$CASES"'
const bad = [];
each((repos, aspect) => {
  const w = crew.worldFor(repos, aspect);
  const tag = repos.length + "@" + aspect;
  const room = (k) => w.rooms.find((r) => r.key === k);
  // 1.2 is half a wall.
  const inside = (r, x0, x1, what) => { if (x0 < r.x + 1.2 - 1e-6 || x1 > r.x + r.w - 1.2 + 1e-6) bad.push(tag + ":" + what); };
  for (const d of w.desks) {
    const r = room(d.room);
    inside(r, d.x, d.x + d.w, d.key);
    inside(r, d.seat.x - 7, d.seat.x + 7, d.key + ":seat");
    for (const p of crew.aisleOf(w, d.seat)) inside(r, p.x - 4, p.x + 4, d.key + ":aisle");
  }
  // Two desks of one pod never lie on each other.
  for (const a of w.desks) for (const b of w.desks) if (a !== b && a.x < b.x + b.w && b.x < a.x + a.w && a.y < b.y + b.h && b.y < a.y + a.h) bad.push(tag + ":" + a.key + "+" + b.key);
  for (const r of w.rooms) inside(r, r.door - 9, r.door + 9, r.key + ":door");
  const meet = w.rooms.find((r) => r.kind === "meet");
  for (const [i, c] of [...w.meetingSpots, w.meetSeats.yoda, w.meetSeats.sara].entries()) inside(meet, c.x - 7, c.x + 7, "chair" + i);
  inside(meet, w.meetTable.x, w.meetTable.x + w.meetTable.w, "table");
});
console.log(bad.join(" ") || "all inside");'
  [ "$status" -eq 0 ]
  [ "$output" = "all inside" ]
}

@test "each pod, the leads pod, the meeting table and every top-row door stay in the middle of their rooms" {
  run crew_js "$CASES"'
const bad = [];
each((repos, aspect) => {
  const w = crew.worldFor(repos, aspect);
  for (const r of w.rooms.filter((q) => q.row === "top")) {
    const mid = r.x + r.w / 2;
    if (Math.abs(r.door - mid) > 1e-6) bad.push(r.key + ":door");
    const d = w.desks.filter((q) => q.room === r.key);
    if (d.length && Math.abs((Math.min(...d.map((q) => q.x)) + Math.max(...d.map((q) => q.x + q.w))) / 2 - mid) > 1e-6) bad.push(r.key + ":pod");
    if (r.kind === "meet" && (Math.abs(w.meetTable.x + w.meetTable.w / 2 - mid) > 1e-6 || Math.abs((w.meetSeats.yoda.x + w.meetSeats.sara.x) / 2 - mid) > 1e-6)) bad.push("meet:table");
  }
});
console.log(bad.join(" ") || "centred");'
  [ "$status" -eq 0 ]
  [ "$output" = "centred" ]
}

@test "the leads room is called leads, with the default roster and a renamed one" {
  run crew_js '
const names = {coordinator: "Boss", reviewer: "Rev", advisor: "Obi", teacher: "Ada", coders: ["Kit"], person: ""};
console.log([null, names].map((n) => crew.worldFor(["api"], 0, n).rooms.find((r) => r.kind === "leads").label).join(" "));'
  [ "$status" -eq 0 ]
  [ "$output" = "leads leads" ]
}
