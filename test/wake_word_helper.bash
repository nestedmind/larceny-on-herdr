# Helpers for the wake-word tests. Load after test_helper and voice_helper.
#
# Fake audio is a plan in $D/plan that the fake pw-record turns into 16 kHz
# samples: `say <k> <seconds>` is speech whose every sample is <k>, and the fake
# engine "hears" it as line <k> of $D/transcripts. `quiet <seconds>` is
# silence. So a transcript holds exactly the words of the audio it was given.

# wake_setup: a workspace with the wake word's commands, a crew of live agents
# and recorders for `loh say`, `loh speak` and `loh chime`.
wake_setup() {
  voice_setup wake-word.sh wake_word.py wake_worker.py crew.sh
  local t p
  for t in python3 sh; do
    p="$(type -P "$t")"
    ln -sf "$p" "$BIN/$t"
  done
  export LOH_WAKE_PYTHON="$BIN/python3" LOH_WAKE_ENGINE="$D/engine.py" LOH_WAKE_START_WAIT=10
  unset HC_TERMINAL_ID
  export LOH

  # The recorders: one line per call in $D/calls.log.
  cat >"$PLUGIN_TREE/lib/loh/say.sh" <<'SH'
{ printf 'say'; printf '|%s' "$@"; printf '|from=%s\n' "${HC_TERMINAL_ID:-}"; } >>"$D/calls.log"
[[ ! -e "$D/say-fails" ]] || exit 1
SH
  cat >"$PLUGIN_TREE/lib/loh/speak.sh" <<'SH'
{ printf 'speak'; printf '|%s' "$@"; printf '\n'; } >>"$D/calls.log"
SH
  cat >"$PLUGIN_TREE/lib/loh/chime.sh" <<'SH'
{ printf 'chime'; printf '|%s' "$@"; printf '\n'; } >>"$D/calls.log"
SH

  cat >"$D/engine.py" <<'PY'
import array, os, time

D = os.environ["D"]


class Engine:
    def __init__(self):
        if os.path.exists(D + "/engine-fails"):
            raise RuntimeError("no model")

    def speech_prob(self, frame):
        if os.path.exists(D + "/vad-fails"):
            raise RuntimeError("the detector's inputs changed")
        if os.path.exists(D + "/slow-vad"):  # a detector that takes its time
            with open(D + "/slow-vad") as f:
                time.sleep(float(f.read()))
        return 1.0 if array.array("h", frame)[0] else 0.0

    def transcribe(self, pcm, hotwords="", final=False):
        # A transcription that never ends: the next one, or the next of a
        # message's whole words. Once: the worker that takes over is not held.
        # hang-calls: the transcriptions that never end, by their number
        # ("1 3": the first and the third asked of any worker).
        if os.path.exists(D + "/hang-calls"):
            with open(D + "/calls-asked", "a") as f:
                f.write("x")
            with open(D + "/hang-calls") as f:
                if str(os.path.getsize(D + "/calls-asked")) in f.read().split():
                    time.sleep(60)
        for name in ("hang", "hang-final" if final else ""):
            if name and os.path.exists(D + "/" + name):
                os.remove(D + "/" + name)
                time.sleep(60)
        if final and os.path.exists(D + "/slow-final"):  # only a message's whole words are slow
            with open(D + "/slow-final") as f:
                time.sleep(float(f.read()))
        if os.path.exists(D + "/slow"):  # a transcriber that takes its time
            with open(D + "/slow") as f:
                time.sleep(float(f.read()))
        samples = array.array("h", pcm)
        ids = []
        for v in samples[::512]:
            if v and (not ids or ids[-1] != v):
                ids.append(v)
        with open(D + "/transcribe.log", "a") as log:
            log.write("%.1f|%s|%s\n" % (len(samples) / 16000, hotwords, "final" if final else "quick"))
        with open(D + "/transcripts") as f:
            lines = f.read().split("\n")
        return " ".join(lines[v - 1] for v in ids)
PY

  fake pw-record <<'SH'
printf '%s\n' "$*" >>"$D/record.log"
[[ ! -e "$D/record-fails" ]] || exit 1
exec python3 -I "$D/mic.py"
SH
  cat >"$D/mic.py" <<'PY'
import array, fcntl, os, subprocess, sys, time

D, WS = os.environ["D"], os.environ["WS"]
out = sys.stdout.buffer
held = {}


def audio(value, seconds):
    n = int(seconds * 16000 / 512 + 0.5)
    out.write(array.array("h", [value] * 512 * n).tobytes())
    out.flush()


def hold(path):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    f = open(path, "a")
    fcntl.flock(f, fcntl.LOCK_EX)
    held[path] = f


audio(0, 0.1)
plan = open(D + "/plan").read().split("\n") if os.path.exists(D + "/plan") else ["hold"]
for line in plan:
    word = line.split()
    if not word:
        continue
    if word[0] == "say":
        audio(int(word[1]), float(word[2]))
    elif word[0] == "quiet":
        audio(0, float(word[1]))
    elif word[0] == "hold":
        while True:
            audio(0, 0.1)
            time.sleep(0.1)
    else:
        # What the listener has been given is read before the state changes.
        time.sleep(0.5)
        if word[0] == "speaking":
            # speaking <name> [<the text being read>]
            hold(WS + "/.loh/speak/worker.lock")
            if len(word) > 2:
                with open(WS + "/.loh/speak/current.txt", "w") as f:
                    f.write(line.split(None, 2)[2] + "\n")
            with open(WS + "/.loh/speaking", "w") as f:
                f.write(word[1] + "\n")
        elif word[0] == "wait":
            # Until loh has been called with this word, as Matt waits for the chime.
            for _ in range(200):
                if os.path.exists(D + "/calls.log") and word[1] in open(D + "/calls.log").read():
                    break
                time.sleep(0.05)
            time.sleep(0.2)
        elif word[0] == "listen-command":
            # `loh listen` is starting or stopping: it holds its own lock.
            hold(WS + "/.loh/listen/lock")
            open(WS + "/.loh/listen/rec.pid", "w").close()
        elif word[0] == "stale-recording":
            os.makedirs(WS + "/.loh/listen", exist_ok=True)
            for name in ("rec.pid", "rec.lock"):
                open(WS + "/.loh/listen/" + name, "w").close()
        elif word[0] == "stale-speaking":
            os.makedirs(WS + "/.loh/speak", exist_ok=True)
            with open(WS + "/.loh/speaking", "w") as f:
                f.write(word[1] + "\n")
        elif word[0] == "hush":
            os.remove(WS + "/.loh/speaking")
            held.pop(WS + "/.loh/speak/worker.lock").close()
        elif word[0] == "office-mic":
            hold(WS + "/.loh/listen/rec.lock")
            open(WS + "/.loh/listen/rec.pid", "w").close()
        elif word[0] == "look":
            time.sleep(1.5)  # the listener is done with what it has been given
            subprocess.run(["bash", D + "/marks.sh", "look"], check=True)
        elif word[0] == "turn-end":
            # The agent's turn took the spoken message and is over (`loh watch`).
            os.remove(WS + "/.loh/thinking/" + word[1])
        elif word[0] == "sh":
            subprocess.run(["bash", "-c", line.split(None, 1)[1]], check=True)
        elif word[0] == "ran":
            # How many calls had been made by now.
            calls = open(D + "/calls.log").read() if os.path.exists(D + "/calls.log") else ""
            with open(D + "/ran", "w") as f:
                f.write(calls)
        time.sleep(0.1)
PY

  # hc: `ls` is $D/ls.json, `get <name>` is $D/get-<name>.json.
  fake hc <<'SH'
printf '%s\n' "$*" >>"$D/hc.log"
case "$1" in
  ls) cat "$D/ls.json" ;;
  get) cat "$D/get-$2.json" 2>/dev/null || exit 11 ;;
esac
SH
  : >"$D/ls.json.names"
  live scofield amy sucre
}

# live <name>...: add live agents to the crew's `hc ls`.
live() {
  local n
  for n in "$@"; do
    printf '%s\n' "$n" >>"$D/ls.json.names"
    jq -nc --arg n "$n" '{name:$n,state:"live",labels:{crew:"demo"},status:{state:"idle"}}' >"$D/get-$n.json"
  done
  jq -Rnc '{terminals: ([inputs | {name: ., agent: "claude-code", state: "live"}]
    + [{name: "loh-watch", agent: "loh", state: "live"}])}' <"$D/ls.json.names" >"$D/ls.json"
}

# heard <line>...: what the fake engine hears for `say 1`, `say 2`, ...
heard() { printf '%s\n' "$@" >"$D/transcripts"; }

# plan <line>...: the audio the microphone gives.
plan() { printf '%s\n' "$@" >"$D/plan"; }

# listen_through: run the listener in the foreground until the audio ends.
listen_through() {
  mkdir -p "$WS/.loh/wake"
  run --separate-stderr env PATH="$BIN" LOH_WAKE_WORKER=1 "$LOH" wake-word
  [ "$status" -eq 0 ] || {
    echo "$stderr" >&2
    return 1
  }
}

# utterance <text>: one sentence that is <text>, then a pause.
utterance() {
  heard "$1"
  plan "say 1 1.5" "quiet 2"
  listen_through
}

calls() { cat "$D/calls.log" 2>/dev/null || true; }
sent() { calls | grep '^say|' || true; }

wake_teardown() {
  local f="${WS:?}/.loh/wake/worker.pid" pid
  if [[ -f "$f" ]]; then
    pid="$(cat "$f")"
    [[ "$pid" =~ ^[0-9]+$ ]] && ((pid > 1)) && kill -KILL -- "-$pid" 2>/dev/null
  fi
  voice_teardown
}
