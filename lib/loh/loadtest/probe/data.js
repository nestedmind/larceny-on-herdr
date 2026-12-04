// What the probe's office shows: a crew of 11 at work, three repos and a chat of 40 turns. All of it is made up.
const agent = (n, name, role, state, labels = {}) => ({
  address: `t${n}`, name, state: "live", agent: "claude-code", cwd: `/probe/${name}`,
  labels: { crew: "probe", role, ...labels },
  status: { app: "claude-code", state, msg: "" },
});

export const TERMINALS = [
  agent(1, "scofield", "coordinator", "working", { step: "reading" }),
  agent(2, "amy", "reviewer", "working", { step: "running a command" }),
  agent(3, "yoda", "advisor", "idle"),
  agent(4, "sara", "teacher", "idle"),
  agent(5, "maya", "designer", "idle"),
  agent(6, "opemipo", "researcher", "done"),
  agent(7, "mahone", "coder", "working", { task: "api#101", step: "editing", pr: "12", round: "1" }),
  agent(8, "sheba", "coder", "working", { task: "web#102", step: "running a command" }),
  agent(9, "sucre", "coder", "blocked", { task: "api#103", step: "waiting", note: "escalation: a question" }),
  agent(10, "whip", "coder", "done", { task: "mobile#104", pr: "14", round: "2" }),
  { ...agent(11, "loh-watch", "watch", "working"), agent: "loh" },
];

export const REPOS = ["api", "web", "mobile"];

const ASKS = [
  "Where are we with the export ticket?",
  "Can you check why the build went red, and say what you would change?",
  "Thanks. Merge it when the review is in.",
  "What is left before the release?",
];
const ANSWERS = [
  "The export ticket is in review. Two findings are open:\n\n- the last row is dropped when the page is full\n- the header is written twice on a retry\n\nBoth have a failing test now, and the fix for the first is pushed.",
  "The build is red because of one test:\n\n```\nnot ok 14 export keeps the last row\n#   expected 500 rows, got 499\n```\n\nThe page loop stops one short. I would change the bound in `pages()` and keep the test.",
  "Merged. The branch is deleted and the worktree is gone. **Nothing else** is waiting on you for this one.",
  "Three things are left before the release:\n\n1. the changelog entry\n2. a second look at the migration, which locks the table for longer than I like\n3. your go\n\nI can have the first two done today.",
];

/** `loh transcript` output for a chat of `turns` turns. */
export function transcript(turns) {
  const list = [];
  for (let i = 0; i < turns; i++) {
    const user = i % 2 === 0;
    const text = (user ? ASKS : ANSWERS)[(i >> 1) % 4];
    list.push({ role: user ? "user" : "assistant", text, ts: `2026-01-01T10:${String(i).padStart(2, "0")}:00Z`, id: `turn-${i}` });
  }
  return JSON.stringify(list);
}
