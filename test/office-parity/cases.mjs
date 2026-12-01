// The cases the office is measured in. To add one, add an entry here: a name, the repos, the stage (the area the
// floor is fitted into, in px) and the crew. compare.mjs runs every check on every case, so a new case needs no new code.
// To add a check, add a function to CHECKS in compare.mjs.

const S = (name, status, extra = {}) => ({ name, status, ...extra });

// One crew that puts someone in every kind of place: Scofield and Amy at their desks, coders at repo desks typing,
// coders waiting on a review in the kitchen (six of them), four compacting in the rest room, an escalated coder at ping
// pong, Matt at his desk. Names beyond the cast stand in as extra coders. A coder with a PR and no work in hand is waiting
// on its review (the prototype's waitReview); one whose PR is at round 5 is with Matt (escalated); `ctx` is what the status
// hooks write while the context changes.
const extras = Array.from({ length: 9 }, (_, i) => (i < 5 ? S("Zed" + (i + 1), "done", { repo: "api", pr: String(10 + i), round: "1" }) : S("Zed" + (i + 1), "working", { repo: "api", ctx: "compact" })));
export const CREW = [
  S("scofield", "working", { role: "coordinator" }),
  S("amy", "working", { role: "reviewer" }),
  S("sucre", "working", { repo: "api" }),
  S("whip", "working", { repo: "web" }),
  S("sheba", "idle", { repo: "web", pr: "5", note: "escalation:stuck" }),
  S("mahone", "done", { repo: "api", pr: "6", round: "1" }),
  S("maya", "working", { role: "helper" }),
  S("opemipo", "idle", { role: "helper" }),
  S("yoda", "idle", { role: "advisor" }),
  S("sara", "idle", { role: "teacher" }),
  ...extras,
];

// The id the office gives each person: the cast id for a name in the cast, else "x:" and the terminal's address (t<index>).
const CAST_IDS = ["scofield", "sucre", "mahone", "sheba", "whip", "amy", "maya", "opemipo", "yoda", "sara"];
const idOf = (crew, i) => (CAST_IDS.includes(crew[i].name) ? crew[i].name : "x:t" + i);

// What the prototype's state machine calls each person's state, by name (the key is the name; extras by their name too).
// compare.mjs (states) maps it to a room through the prototype's own PLACE_OF_THEN and checks the office put them there.
const expectFor = (crew, states) => Object.fromEntries([["matt", states.matt || "matt"], ...crew.map((a, i) => [idOf(crew, i), states[a.name]]).filter(([, s]) => s)]);
const BASE_STATES = { scofield: "working", amy: "working", sucre: "working", whip: "working", sheba: "escalated", mahone: "waitReview", maya: "working", opemipo: "desk", yoda: "meeting", sara: "meeting",
  ...Object.fromEntries(extras.map((e, i) => [e.name, i < 5 ? "waitReview" : "resting"])) };

// The prototype's floor is 480 x 288 and has two repos (api, web). A stage whose aspect is the prototype's makes
// the office's floor the same size, so every position must match exactly. Other stages grow the rooms on purpose
// (crew.js worldFor): there a thing may sit anywhere its room's growth allows, and nowhere else.
const NATIVE = { w: 976, h: 592 };
const base = (name, crew, states, extra = {}) => ({ name, repos: ["api", "web"], stage: NATIVE, crew, typing: true, strict: true, expect: expectFor(crew, states), ...extra });

// The seated and room states of ticket #26. A turn that has ended, less than the idle time ago (a minute), and then past it
// (3 minutes and a little); a coder with a PR and nothing to do waiting in the kitchen, then at ping pong (the prototype's
// tick: waitReview goes to pingpong after 15 s); an escalated coder; compacting and clearing; Matt away. Each person is
// checked against the prototype's room for the state in the table, and at a seat or spot it has there.
const TURN_ENDED = [
  S("scofield", "done", { role: "coordinator" }), S("amy", "idle", { role: "reviewer" }), S("yoda", "done", { role: "advisor" }), S("sara", "idle", { role: "teacher" }),
  S("sucre", "done", { repo: "api" }), S("whip", "idle", { repo: "web" }), S("Zed1", "idle", {}), S("maya", "working", { role: "helper" }), S("opemipo", "idle", { role: "helper" }),
];
const WAITING = [S("sucre", "done", { repo: "api", pr: "3", round: "1" }), S("whip", "idle", { repo: "web", pr: "4", round: "2" })];

export const CASES = [
  { name: "two-repos-native", repos: ["api", "web"], stage: { w: 976, h: 592 }, crew: CREW, typing: true, expect: expectFor(CREW, BASE_STATES), strict: true, route: true },
  { name: "two-repos-16x9", repos: ["api", "web"], stage: { w: 1296, h: 738 }, crew: CREW, typing: true, expect: expectFor(CREW, BASE_STATES) },
  { name: "two-repos-narrow", repos: ["api", "web"], stage: { w: 520, h: 900 }, crew: CREW, typing: true, expect: expectFor(CREW, BASE_STATES) },
  { name: "six-repos", repos: ["api", "web", "app", "docs", "infra", "tools"], stage: { w: 1700, h: 800 }, crew: CREW.map((a) => (a.repo === "web" ? { ...a, repo: "docs" } : a)), typing: true, expect: expectFor(CREW, BASE_STATES) },
  base("seated-after-turn", TURN_ENDED, { scofield: "desk", amy: "desk", yoda: "meeting", sara: "meeting", sucre: "working", whip: "working", Zed1: "working", maya: "working", opemipo: "desk" }, { advance: 60000 }),
  base("idle-3-minutes", TURN_ENDED, { scofield: "lounge", amy: "lounge", yoda: "lounge", sara: "lounge", sucre: "working", whip: "working", Zed1: "lounge", maya: "working", opemipo: "lounge" }, { advance: 190000 }),
  base("waiting-on-review", WAITING, { sucre: "waitReview", whip: "waitReview" }, { advance: 5000 }),
  base("ping-pong-after-15s", WAITING, { sucre: "pingpong", whip: "pingpong" }, { advance: 20000 }),
  base("escalated-to-matt", [S("sheba", "idle", { repo: "web", pr: "5", note: "escalation:stuck" }), S("sucre", "done", { repo: "api", pr: "3", round: "1" })], { sheba: "escalated", sucre: "waitReview" }),
  base("rest-room-and-away", [S("sheba", "working", { repo: "web", ctx: "compact" }), S("mahone", "idle", { repo: "api", pr: "6", round: "1", ctx: "clear" }), S("sucre", "working", { repo: "api" }), S("whip", "working", { repo: "web" }), S("yoda", "idle", { role: "advisor" }), S("sara", "idle", { role: "teacher" })],
    { sheba: "resting", mahone: "lounge", sucre: "working", whip: "working", yoda: "meeting", sara: "meeting", matt: "away" }, { typing: false, advance: 6000 }),
];

// The walk checked on cases with `route`: from a kitchen spot to the leads room's desk seat.
export const ROUTE = { id: "mahone", from: { room: "kitchen", spot: 0 }, to: { desk: "scofield" }, samples: 24 };

// Where the office differs from the prototype and a ticket is open for it. Each entry names the case, the check, the
// person (or tag), the field and by how many px the office is off (to 0.1 px); a difference that matches all of them is
// printed as "known (<ticket>)" and does not fail the run. Anything else fails, so a known difference that gets worse
// fails too. An entry that matches nothing (the office was fixed, or its number moved) fails the run until it is
// removed or updated. Empty this list as the ticket lands.
// #29: name tags are stacked and clamped as the prototype does (a gap of 0.6 units, kept 2 units inside the floor's
// edges, pulled back inside its bottom edge). Sara's tag stacks differently once Opemipo stands in the lounge.
// The floor's edge is one of these: the office keeps a tag 2 px inside it and the prototype 2 units, so a tag held there
// is off by 2k - 2 px at k px a unit. In six-repos (k 2.159) that is the whole 2.32 px for Sara's: her chair in the
// 90-wide meeting room puts her tag at the office's inset (in a 150-wide plan it stopped 1.12 px past the prototype's).
// #206: the room signs hang at the top of each top-row room, and the office keeps a tag above someone at a top desk under its
// room's sign (1 px clear of it). Where two such tags overlap, the second cannot stack above the first as the prototype does,
// so it moves beside it: Maya's, beside Opemipo's in the leads room.
// #223: the bottom row's room signs lie at the bottom middle of each room, and the office puts a tag that would cover one on the other
// side of its person (above, for one below), as the replay in compare.mjs does for those at rest. That took the place of the tag
// differences at the bottom (the tags the prototype pulls up inside the floor's edge) of two-repos-native, -16x9, -narrow, six-repos and idle-3-minutes.
const known = (kase, list, ticket = "#29") => list.map(([id, field, off]) => ({ case: kase, check: "tags", id, field, off, ticket }));
export const KNOWN = [
  ...known("two-repos-native", [["x:t15", "x", 2], ["x:t17", "x", 2], ["dog", "y", 3]]),
  ...known("two-repos-native", [["maya", "x", 41.01], ["maya", "y", 2.99]], "#206"),
  ...known("two-repos-16x9", [["maya", "x", 25.8], ["maya", "y", 13.65]], "#206"),
  ...known("two-repos-narrow", [["x:t10", "y", 1.11], ["x:t17", "y", 1.11]]),
  ...known("six-repos", [["sara", "x", 2.32]]),
  // The seating cases: the same tag stacking and clamping differences, in the rooms they stand in.
  ...known("seated-after-turn", [["dog", "y", 3]]),
  ...known("seated-after-turn", [["maya", "x", 41.01], ["maya", "y", 2.99]], "#206"),
  ...known("idle-3-minutes", [["sara", "y", -9.99], ["mahone", "y", -29.2], ["sheba", "y", -29.4], ["x:t6", "y", -45.6], ["amy", "y", -18.81], ["dog", "y", 3]]),
  ...known("waiting-on-review", [["dog", "y", 3]]),
  ...known("ping-pong-after-15s", [["amy", "y", -37.01], ["whip", "y", -4.81], ["dog", "y", 3]]),
  ...known("escalated-to-matt", [["dog", "y", 3]]),
  ...known("rest-room-and-away", [["matt", "y", 17.8], ["scofield", "y", -18.4], ["maya", "y", -18.6], ["dog", "y", 3]]),
];
