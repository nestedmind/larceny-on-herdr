// Voice in the office: the pure parts. No herdr or gpui imports, so node can test them. The office records and
// speaks nothing itself: it runs `loh listen start|stop` and shows what comes back. panel.js and main.js draw it.

import { displayName, SEND_HINT } from "./chat.js";

/** A recording stops by itself after this long. */
export const MIC_MAX_MS = 60000;
/** Words that landed from the mic are sent after this long, unless Matt stops it. */
export const SEND_AFTER_MS = 3000;
// Starting the recorder is quick. Stopping transcribes up to a minute of speech on the CPU.
const LISTEN_TIMEOUT = { start: 10000, stop: 120000 };

/** `loh listen start|stop`, in an agent's folder so loh finds the workspace. */
export function listenCall(verb, agent, loh) {
  return { cmd: loh || "loh", args: ["listen", verb], options: { cwd: (agent && agent.cwd) || undefined, timeout: LISTEN_TIMEOUT[verb] } };
}

/** The time a recording has run, as "0:07". It never reads past 1:00. */
export function micTime(ms) {
  const s = Math.floor(Math.max(0, Math.min(ms, MIC_MAX_MS)) / 1000);
  return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, "0")}`;
}

// The words loh prints on stderr, and what Matt reads for each.
const MIC_ERRORS = {
  "nothing-heard": "Didn't catch anything. Try again, a little closer to the mic.",
  "no-mic": "No microphone found. Check it's plugged in and not muted.",
  "no-engine": "Speech-to-text isn't set up: whisper-ctranslate2 wasn't found.",
  busy: "The mic is already recording somewhere else. Try again in a minute.",
  "not-listening": "The recording had already ended. Try again.",
};

/** What to say when voice failed for a reason loh has no word for. */
export function voiceTrouble(why) {
  return `Voice didn't work: ${String(why).slice(0, 160)}`;
}

/** The message for a `loh listen` call that did not return 0. */
export function micError(result) {
  if (!result || typeof result.code !== "number") return voiceTrouble("loh did not report back");
  const first = String(result.stderr || "").split("\n").map((l) => l.trim()).find(Boolean) || "";
  const word = first.replace(/^loh:\s*/, "");
  return Object.hasOwn(MIC_ERRORS, word) ? MIC_ERRORS[word] : voiceTrouble(word || `loh exited ${result.code}`);
}

/** The message box after `words` land in it: after any half-typed draft. Nothing heard leaves the draft as it was. */
export function landText(draft, words) {
  const said = String(words || "").replace(/[\u0000-\u0008\u000b-\u001f\u007f]/g, " ").trim();
  if (!said) return draft;
  if (!draft.trim()) return said;
  return (draft.endsWith("\n") ? draft : `${draft.trimEnd()} `) + said;
}

/**
 * How the composer looks for the mic's state. `mic` is { phase: "idle" | "starting" | "listening" | "transcribing",
 * since, address, name, hold (nothing is to be sent by itself) }; `view` is { now, address (the agent shown),
 * landed (words just landed in this box), capped (they came from a recording the 1:00 limit stopped, and wait to be
 * sent by hand), countdown (null, or { at } while this box's landed words wait to be sent) }.
 * `live` is the line that stands in the message box while the mic is on ("" shows the box itself). `cancel` puts a
 * Cancel link after the hint.
 */
export function micFace(mic, view) {
  const check = view.capped ? "Stopped at 1:00 · Enter to send, or record more" : "Check it, then Enter to send";
  const idle = { icon: "mic", label: "Speak a message", live: "", time: "", hint: view.landed ? check : SEND_HINT, sendOff: false };
  // The words go to the box the recording was started from, which may not be the one on screen.
  const away = mic.address !== view.address ? `Your words go into ${mic.name}'s box` : "";
  if (mic.phase === "starting") return { ...idle, label: "Starting the mic", sendOff: true };
  if (mic.phase === "listening") {
    return { icon: "stop", label: "Stop and transcribe", live: "Listening…", time: micTime(view.now - mic.since),
      hint: away ? `${away} · stops by itself at 1:00` : "Click ■ to stop · stops by itself at 1:00", sendOff: true };
  }
  if (mic.phase === "transcribing") {
    return { icon: "spinner", label: "Transcribing", live: "Transcribing…", time: "a few seconds",
      hint: `${away || "Your words go into the box"} ${away || mic.hold ? "to check before sending" : `and send after ${SEND_AFTER_MS / 1000} s`}`, sendOff: true };
  }
  if (view.countdown) {
    const left = Math.max(1, Math.ceil((SEND_AFTER_MS - (view.now - view.countdown.at)) / 1000));
    return { ...idle, hint: `Sending in ${left} s`, cancel: true };
  }
  return idle;
}

// ---------- Read aloud ----------

/**
 * How often the office pings while Read aloud is on or a voice plays: under a second, so the speaking mark comes with
 * the voice and goes with it, a short reply's too. A ping takes about 30 ms and a redraw follows it.
 */
export const VOICE_PING_MS = 800;

/** The line `voice <on|off>` of `loh office-ping`: true, false, or null when there is no such line. */
export function voiceSignal(out) {
  for (const line of String(out || "").split("\n")) {
    const m = /^voice (on|off)$/.exec(line.trim());
    if (m) return m[1] === "on";
  }
  return null;
}

/** Whose reply is being read, from the ping's line `speaking <name>`; "" when it has none: nobody is speaking. */
export function speakingSignal(out) {
  for (const line of String(out || "").split("\n")) {
    const m = /^speaking (\S+)$/.exec(line.trim());
    if (m) return m[1];
  }
  return "";
}

const lohCall = (args, agent, loh) => ({ cmd: loh || "loh", args, options: { cwd: (agent && agent.cwd) || undefined, timeout: 5000 } });

/** The command the Read aloud button runs: `loh voice on|off`. */
export function voiceCall(on, agent, loh) {
  return lohCall(["voice", on ? "on" : "off"], agent, loh);
}

/** The command Stop runs: `loh speak stop`. */
export function stopSpeakingCall(agent, loh) {
  return lohCall(["speak", "stop"], agent, loh);
}

// ---------- the marks of a spoken message ----------

/**
 * The ping's lines `listening <name>` (at most one), `thinking <name>` (one per agent) and, while the wake word's
 * conversation is open, `conversation <name>`, lower-cased.
 */
export function wakeMarks(out) {
  const marks = { listening: "", outcome: null, thinking: [] };
  for (const line of String(out || "").split("\n")) {
    const talk = /^conversation (\S+)$/.exec(line.trim());
    if (talk) marks.conversation = talk[1].toLowerCase();
    const m = /^(listening|thinking) (\S+)(?: (sent|failed))?$/.exec(line.trim());
    if (!m) continue;
    if (m[1] === "listening" && m[3]) marks.outcome = { name: m[2].toLowerCase(), kind: m[3] };
    else if (m[1] === "listening") marks.listening = m[2].toLowerCase();
    else if (!m[3]) marks.thinking.push(m[2].toLowerCase());
  }
  return marks;
}

/** How long the ear is tinted after a message ended: green for a send, red for any failure. */
export const OUTCOME_MS = { sent: 1000, failed: 2000 };

/**
 * The tint the ear holds. The ping says `listening <name> sent|failed` for a few seconds; the office keeps the tint for
 * OUTCOME_MS from the ping that first showed it, on its own clock, so the pings never cut it short or repeat it.
 * `state` is { seen, held } from the last call ({ seen: "", held: null } at first); returns the new state, where `held`
 * is { name, kind, until } while the tint shows, else null.
 */
export function outcomeHold(marks, state, now) {
  const key = marks.outcome ? `${marks.outcome.name} ${marks.outcome.kind}` : "";
  let held = state.held;
  if (key && key !== state.seen) held = { ...marks.outcome, until: now + OUTCOME_MS[marks.outcome.kind] };
  if (held && now >= held.until) held = null;
  return { seen: key, held };
}

/**
 * The one mark over `name`: "listening" while a message is heard, else "sent" or "failed" (the ear's tint, `held` from
 * outcomeHold), else "speaking", else "thinking", else "listening" while a conversation with them is open and waits for
 * Matt, else "". `speaking` is who is being read.
 */
export function markOf(name, marks, speaking, held = null) {
  const who = String(name || "").toLowerCase();
  if (!who) return "";
  if (marks.listening === who) return "listening";
  if (held && held.name === who) return held.kind;
  if (String(speaking || "").toLowerCase() === who) return "speaking";
  if (marks.thinking.includes(who)) return "thinking";
  return marks.conversation === who ? "listening" : "";
}

// ---------- Listening: the wake word ----------

// `loh wake-word on` returns once the listener has loaded its model, which can take a while on a busy machine.
const WAKE_TIMEOUT = { on: 60000, off: 10000 };

/**
 * The line `wake-word <on|down>` of `loh office-ping`, which has it only while the wake word is on: "on" (listening),
 * "down" (on, with no listener), "off" for a ping without it, or null when `out` is not a ping's answer.
 */
export function listeningSignal(out) {
  const lines = String(out || "").split("\n").map((l) => l.trim());
  for (const line of lines) {
    const m = /^wake-word (on|down)$/.exec(line);
    if (m) return m[1];
  }
  return lines.some((l) => /^chime (on|off)$/.test(l)) ? "off" : null;
}

/** The command the Listening button runs: `loh wake-word on|off`. */
export function listeningCall(on, agent, loh) {
  const verb = on ? "on" : "off";
  return { cmd: loh || "loh", args: ["wake-word", verb], options: { cwd: (agent && agent.cwd) || undefined, timeout: WAKE_TIMEOUT[verb] } };
}

/** The mark beside the switch for a state of listeningSignal, or "starting"; "" for off, which has none. */
export function listeningMark(state) {
  return { on: "● Listening", starting: "○ Starting to listen…", down: "○ Not listening" }[state] || "";
}

const WAKE_ERRORS = { "no-mic": "no microphone found.", "no-engine": "speech-to-text isn't set up." };

/** The message for a `loh wake-word` call that did not return 0. */
export function listeningError(on, result) {
  const first = String((result && result.stderr) || "").split("\n").map((l) => l.trim()).find(Boolean) || "";
  const word = first.replace(/^loh:\s*/, "");
  const why = Object.hasOwn(WAKE_ERRORS, word) ? WAKE_ERRORS[word] : word.slice(0, 120) || "loh did not report back";
  return `Listening didn't ${on ? "start" : "stop"}: ${why}`;
}

// ---------- the Voices screen ----------

export const GENDERS = [["she", "She"], ["he", "He"]];

/** Bare `loh voices`: one line per agent, "<name> <she|he> <voice>". Other lines are skipped. */
export function parseVoices(out) {
  return String(out || "").split("\n").map((l) => /^(\S+) (she|he) (\S+)$/.exec(l.trim())).filter(Boolean)
    .map(([, name, gender, voice]) => ({ name, gender, voice }));
}

/** `loh voices --installed`: "<she|he> <voice>" per installed voice, as { she: [voice], he: [voice] }. */
export function parseInstalled(out) {
  const found = { she: [], he: [] };
  for (const line of String(out || "").split("\n")) {
    const m = /^(she|he) (\S+)$/.exec(line.trim());
    if (m && !found[m[1]].includes(m[2])) found[m[1]].push(m[2]);
  }
  return found;
}

// A voice whose Piper name says more than the person's name does.
const SHORT_NAMES = { jenny_dioco: "Jenny" };

/** A Piper voice's name for the screen: "en_GB-northern_english_male" is "Northern English · GB". */
export function voiceLabel(voice) {
  const m = /^[a-z]{2}_([A-Z]{2})-(.+?)(?:-(?:x_low|low|medium|high))?$/.exec(String(voice));
  if (!m) return String(voice);
  const name = SHORT_NAMES[m[2]] || m[2].replace(/_(female|male)$/, "").split("_").map(displayName).join(" ");
  return `${name} · ${m[1]}`;
}

/** The voice an agent gets on a change of She or He: the first installed one of that kind that nobody else has, else the first. "" for none installed. */
export function voiceForGender(rows, installed, name, gender) {
  const taken = new Set(rows.filter((r) => r.name !== name).map((r) => r.voice));
  return installed[gender].find((v) => !taken.has(v)) || installed[gender][0] || "";
}

/** `loh voices`, or `loh voices --installed`. */
export function voicesCall(installed, agent, loh) {
  return lohCall(installed ? ["voices", "--installed"] : ["voices"], agent, loh);
}

/** `loh voices <name> <she|he> <voice>`. */
export function setVoiceCall(name, gender, voice, agent, loh) {
  return lohCall(["voices", name, gender, voice], agent, loh);
}

/** The sample ▶ plays: `loh speak` says a line in that agent's voice, whether or not Read aloud is on. */
export function sampleCall(name, agent, loh) {
  return lohCall(["speak", name, `Hi, I'm ${displayName(name)}. This is how my replies sound.`], agent, loh);
}
