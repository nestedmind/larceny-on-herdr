// Voice in the office: the pure parts. No herdr or gpui imports, so node can test them. The office records and
// speaks nothing itself: it runs `loh listen start|stop` and shows what comes back. panel.js and main.js draw it.

import { SEND_HINT } from "./chat.js";

/** A recording stops by itself after this long. */
export const MIC_MAX_MS = 60000;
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
 * since, address, name }; `view` is { now, address (the agent shown), landed (words just landed in this box) }.
 * `live` is the line that stands in the message box while the mic is on ("" shows the box itself).
 */
export function micFace(mic, view) {
  const idle = { icon: "mic", label: "Speak a message", live: "", time: "", hint: view.landed ? "Check it, then Enter to send" : SEND_HINT, sendOff: false };
  // The words go to the box the recording was started from, which may not be the one on screen.
  const away = mic.address !== view.address ? `Your words go into ${mic.name}'s box` : "";
  if (mic.phase === "starting") return { ...idle, label: "Starting the mic", sendOff: true };
  if (mic.phase === "listening") {
    return { icon: "stop", label: "Stop and transcribe", live: "Listening…", time: micTime(view.now - mic.since),
      hint: away ? `${away} · stops by itself at 1:00` : "Click ■ to stop · stops by itself at 1:00", sendOff: true };
  }
  if (mic.phase === "transcribing") {
    return { icon: "spinner", label: "Transcribing", live: "Transcribing…", time: "a few seconds",
      hint: `${away || "Your words go into the box"} to check before sending`, sendOff: true };
  }
  return idle;
}
