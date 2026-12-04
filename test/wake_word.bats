#!/usr/bin/env bats
# `loh wake-word`: say an agent's name, then the message. The microphone, the
# voice detector and the transcriber are fakes (wake_word_helper.bash), and so
# are hc, `loh say`, `loh speak` and `loh chime`.

bats_require_minimum_version 1.5.0
load test_helper
load voice_helper
load wake_word_helper

setup() { wake_setup; }
teardown() { wake_teardown; }

# ---- routing ----

@test "a name and a message are sent to that agent, marked as spoken, after a chime, and a send makes no other sound" {
  utterance "Scofield, is #200 approved?"
  # Only the wake chime: a successful send speaks nothing and plays nothing.
  diff <(calls) <(printf '%s\n' 'chime|play' 'say|--queue|scofield|🎙 Is #200 approved?|from=')
}

@test "speech that starts right after a send is heard and sent" {
  heard "Amy, first one." "Scofield, second one."
  plan "say 1 1.5" "quiet 3.5" "say 2 1.5" "quiet 3.5"
  listen_through
  diff <(calls) <(printf '%s\n' 'chime|play' 'say|--queue|amy|🎙 First one.|from=' 'chime|play' 'say|--queue|scofield|🎙 Second one.|from=')
}

@test "the message is never tagged as coming from the terminal that started the listener" {
  export HC_TERMINAL_ID=t9
  utterance "Amy, hello there."
  [ "$(sent)" = 'say|--queue|amy|🎙 Hello there.|from=' ]
}

@test "through the real loh say, the message is typed into the agent's terminal, also while it works" {
  cp "$REPO_ROOT/lib/loh/say.sh" "$PLUGIN_TREE/lib/loh/say.sh"
  ln -sf "$(type -P nohup)" "$BIN/nohup"
  fake hc <<'SH'
case "$1" in
  ls) cat "$D/ls.json" ;;
  get) cat "$D/get-$2.json" ;;
  send) printf '%s|from=%s\n' "$*" "${HC_TERMINAL_ID:-}" >>"$D/send.log" ;;
esac
SH
  jq -c '.status = {app:"claude-code", state:"working"}' "$D/get-scofield.json" >"$D/x" && mv "$D/x" "$D/get-scofield.json"
  export HC_TERMINAL_ID=t9
  utterance "Scofield, is #200 approved?"
  wait_for 10 test -s "$D/send.log"
  [ "$(cat "$D/send.log")" = 'send --if working -- scofield 🎙 Is #200 approved?|from=' ]
}

@test "a sentence with no leading crew name sends nothing, makes no sound and leaves nothing on disk" {
  utterance "I asked Scofield about the zebra yesterday."
  [ -z "$(calls)" ]
  [ -z "$(find "$WS" -name '*.wav' -o -name '*.pcm' -o -name '*.raw')" ]
  ! grep -rq zebra "$WS"
}

@test "only the start of a long sentence with no name is ever transcribed" {
  heard "So the thing about lunch is"
  plan "say 1 12" "quiet 2"
  listen_through
  [ -z "$(calls)" ]
  [ "$(wc -l <"$D/transcribe.log")" -eq 1 ]
  awk -F'|' '$1 > 2.7 { exit 1 }' "$D/transcribe.log"
}

@test "the chime comes while a long message is still being spoken, and the whole message is sent" {
  heard "Scofield, please look at" "the failing test, and then" "tell me what you found."
  plan "say 1 3" ran "say 2 3" "say 3 3" "quiet 2"
  listen_through
  [ "$(cat "$D/ran")" = 'chime|play' ]
  [ "$(sent)" = 'say|--queue|scofield|🎙 Please look at the failing test, and then tell me what you found.|from=' ]
}

@test "a short pause inside a message does not cut it" {
  heard "Amy, first this" "and then that."
  plan "say 1 2.5" "quiet 0.8" "say 2 1" "quiet 2"
  listen_through
  [ "$(sent)" = 'say|--queue|amy|🎙 First this and then that.|from=' ]
}

@test "by default a 2.5 s gap inside a message does not cut it, and a 3 s silence ends it" {
  loh_v wake-word conversation 0 # or the stray line would follow without a name
  heard "Amy, first this" "and then that." "and a stray line"
  plan "say 1 2.5" "quiet 2.5" "say 2 1" "quiet 3.2" "say 3 1" "quiet 4"
  listen_through
  [ "$(sent)" = 'say|--queue|amy|🎙 First this and then that.|from=' ]
}

@test "pause 4 keeps a 3.5 s gap inside the message; pause 1 ends it after 1 s" {
  loh_v wake-word conversation 0 # what comes after a message is not a follow-up here
  loh_v wake-word pause 4
  heard "Amy, first this" "and then that."
  plan "say 1 2.5" "quiet 3.5" "say 2 1" "quiet 5"
  listen_through
  [ "$(sent)" = 'say|--queue|amy|🎙 First this and then that.|from=' ]
  : >"$D/calls.log"
  loh_v wake-word pause 1
  heard "Amy, first this" "and then that."
  plan "say 1 2.5" "quiet 1.5" "say 2 1" "quiet 5"
  listen_through
  [ "$(sent)" = 'say|--queue|amy|🎙 First this|from=' ]
}

@test "pause takes 1 to 6 seconds and refuses the rest with exit 2; status shows it" {
  run --separate-stderr loh_v wake-word status
  [ "${lines[1]}" = "pause 3 s" ]
  loh_v wake-word pause 6
  loh_v wake-word pause 1.5
  run --separate-stderr loh_v wake-word status
  [ "${lines[1]}" = "pause 1.5 s" ]
  for v in 0 0.9 6.1 7 -1 abc ""; do
    run --separate-stderr loh_v wake-word pause "$v"
    [ "$status" -eq 2 ]
  done
  run --separate-stderr loh_v wake-word status
  [ "${lines[1]}" = "pause 1.5 s" ]
}

@test "the name alone waits for the message that follows the chime" {
  heard "Scofield." "Is the build green?"
  plan "say 1 1" "quiet 1.5" "wait chime" "quiet 1" "say 2 1.5" "quiet 2"
  listen_through
  diff <(calls) <(printf '%s\n' 'chime|play' 'say|--queue|scofield|🎙 Is the build green?|from=')
}

@test "the name alone and then nothing says didn't catch that" {
  heard "Scofield." "Is the build green?"
  plan "say 1 1" "quiet 11" "say 2 1.5" "quiet 4"
  listen_through
  diff <(calls) <(printf '%s\n' 'chime|play' "speak|loh|didn't catch that")
}

@test "a noise with no words after the name does not use up the wait for the message" {
  heard "Scofield." "" "Is the build green?"
  plan "say 1 1" "quiet 1.5" "wait chime" "quiet 1" "say 2 0.3" "quiet 2" "say 3 1.5" "quiet 2"
  listen_through
  [ "$(sent)" = 'say|--queue|scofield|🎙 Is the build green?|from=' ]
  ! calls | grep -q "didn't catch"
}

@test "when the whole message no longer starts with the name, nothing is sent: didn't catch that" {
  # The start is heard as a name; the whole is not.
  cat >>"$D/engine.py" <<'PY'


class Engine(Engine):
    def transcribe(self, pcm, hotwords="", final=False):
        return "something else" if final else "Amy, please"
PY
  heard x
  plan "say 1 5" "quiet 2"
  listen_through
  diff <(calls) <(printf '%s\n' 'chime|play' "speak|loh|didn't catch that")
}

@test "an agent in another window is not sent to, and Matt is told" {
  jq -c '.labels.with_matt = "1"' "$D/get-amy.json" >"$D/x" && mv "$D/x" "$D/get-amy.json"
  utterance "Amy, hello."
  [ -z "$(sent)" ]
  calls | grep -qx 'speak|loh|Amy is with you in another window'
}

@test "a crew member who is not running is not sent to, and Matt is told" {
  utterance "Yoda, what do you think?"
  [ -z "$(sent)" ]
  calls | grep -qx "speak|loh|Yoda isn't running"
}

@test "a message loh cannot queue is reported aloud, not as sent" {
  : >"$D/say-fails"
  utterance "Amy, hello."
  calls | grep -qx "speak|loh|Amy didn't get your message"
  ! calls | grep -q 'sent to'
}

# ---- stop and cancel ----

@test "name, stop: stops the voice and sends nothing" {
  utterance "Scofield, stop."
  [ -z "$(sent)" ]
  calls | grep -qx 'speak|stop'
}

@test "a message that only begins with stop is sent" {
  utterance "Scofield, stop the build and wait."
  [ "$(sent)" = 'say|--queue|scofield|🎙 Stop the build and wait.|from=' ]
  ! calls | grep -qx 'speak|stop'
}

@test "cancel right after the name drops the message" {
  utterance "Scofield, cancel."
  [ "$(calls)" = 'chime|play' ]
}

@test "cancel after the chime, in its own breath, drops the message" {
  heard "Scofield." "Cancel."
  plan "say 1 1" "quiet 1.5" "wait chime" "quiet 1" "say 2 0.6" "quiet 9"
  listen_through
  [ "$(calls)" = 'chime|play' ]
}

@test "cancel as its own sentence at the end of the message drops it" {
  utterance "Scofield, merge the pull request. Cancel."
  [ -z "$(sent)" ]
}

@test "cancel as part of a request is sent" {
  utterance "Scofield, if the run hangs, cancel."
  [ "$(sent)" = 'say|--queue|scofield|🎙 If the run hangs, cancel.|from=' ]
  : >"$D/calls.log"
  utterance "Scofield, cancel the nightly run."
  [ "$(sent)" = 'say|--queue|scofield|🎙 Cancel the nightly run.|from=' ]
}

# ---- name matching ----

# matches <sentence> <agent>: the sentence goes to that agent.
matches() {
  : >"$D/calls.log"
  utterance "$1"
  [[ "$(sent)" == "say|--queue|$2|"* ]] || {
    echo "'$1' did not go to $2: $(calls)" >&2
    return 1
  }
}

# ignored <sentence>: nothing happens at all.
ignored() {
  : >"$D/calls.log"
  utterance "$1"
  [ -z "$(calls)" ] || {
    echo "'$1' was not ignored: $(calls)" >&2
    return 1
  }
}

@test "every roster and live name wakes, including one added later" {
  live mahone sheba whip yoda sara maya opemipo
  local n
  for n in scofield amy sucre mahone sheba whip yoda sara maya opemipo; do
    matches "${n^}, hello." "$n"
  done
  ignored "Linus, hello."
  live linus
  matches "Linus, hello." linus
}

@test "a custom roster's names wake before their agents run" {
  mkdir -p "$WS/api/.larceny"
  printf 'coders: Ada, Grace\nreviewer: Barbara\n' >"$WS/api/.larceny/config.md"
  utterance "Barbara, hello."
  calls | grep -qx "speak|loh|Barbara isn't running"
}

@test "the watch terminal is not a name" {
  ignored "Loh-watch, hello."
}

@test "the crew's names are given to the transcriber as hints" {
  utterance "Amy, hello."
  grep -q 'Scofield' "$D/transcribe.log"
  grep -q 'Amy' "$D/transcribe.log"
}

@test "names are matched the way the transcriber tends to spell them" {
  live mahone sheba sara maya opemipo
  matches "Schofield, hello." scofield
  matches "Scofeld, hello." scofield
  matches "Sco field, hello." scofield
  matches "SCOFIELD! hello." scofield
  matches "Sukre, hello." sucre
  matches "Ma Hone, hello." mahone
  matches "Shiba, hello." sheba
  matches "Meyer, hello." maya
  matches "Myer, hello." maya
  matches "Sofield, hello." scofield
  matches "Sarah, hello." sara
  matches "Aimee, hello." amy
  matches "Opamipo, hello." opemipo
}

@test "words that only sound a little like a name send nothing" {
  live mahone sheba sara maya opemipo
  ignored "Sure, let's go to lunch."
  ignored "May I have the salt?"
  ignored "May a new person join?"
  ignored "Many people said so."
  ignored "Sorry, what was that?"
  ignored "Money is tight."
  ignored "Super, thanks."
  ignored "Scaffold the project."
  ignored "Scofield's plan was fine."
  ignored "Okay, Amy, hello."
}

@test "a spelling that is only close needs the pause after it: ordinary sentences do not wake" {
  live mahone maya
  ignored "Scoffed at the idea."
  ignored "Scofeld said so."
  ignored "Malone was there."
  ignored "Mahoney called."
  ignored "Sacre bleu!"
  ignored "Meyer lemons are sour."
  matches "Mahon, hello." mahone
  matches "Malone, hello." mahone
}

@test ".loh/wake-names adds the spellings of Matt's own voice" {
  ignored "Sugar, hello."
  printf '# how Matt sounds\nsucre sugar soo-kray\n' >"$WS/.loh/wake-names"
  matches "Sugar, hello." sucre
  matches "Soo Kray, hello." sucre
}

# ---- the echo guard ----

@test "nothing said while an agent's voice plays is sent" {
  heard "Amy, I have approved it."
  plan "speaking scofield" "say 1 1.5" "quiet 2" "hush"
  listen_through
  [ -z "$(calls)" ]
}

@test "a sentence that runs into a voice is not sent" {
  heard "Amy, I was saying" "this when the reply began."
  plan "say 1 1" "speaking scofield" "say 2 1.5" "quiet 2" "hush"
  listen_through
  [ -z "$(sent)" ]
}

@test "a voice that starts after the chime drops the message, and Matt is told" {
  heard "Amy, I was saying" "this when the reply began."
  plan "say 1 3" "speaking scofield" "say 2 1.5" "quiet 2" "hush"
  listen_through
  diff <(calls) <(printf '%s\n' 'chime|play' "speak|loh|didn't catch that")
}

@test "the end of a voice is not heard as Matt either" {
  heard "Amy, the last words."
  plan "speaking scofield" "quiet 1" "hush" "say 1 1" "quiet 2"
  listen_through
  [ -z "$(calls)" ]
}

@test "Matt is heard again once the voice has ended" {
  heard "Amy, hello."
  plan "speaking scofield" "quiet 1" "hush" "quiet 2" "say 1 1.5" "quiet 2"
  listen_through
  [ "$(sent)" = 'say|--queue|amy|🎙 Hello.|from=' ]
}

@test "Matt is heard again within a second of a voice's end" {
  heard "Amy, hello."
  plan "speaking scofield" "quiet 1" "hush" "quiet 0.9" "say 1 1.5" "quiet 2"
  listen_through
  [ "$(sent)" = 'say|--queue|amy|🎙 Hello.|from=' ]
}

@test "while a voice plays, what is heard is checked in pieces of 1 s or less" {
  heard "blah"
  plan "speaking scofield" "say 1 5" "quiet 1" "hush"
  listen_through
  [ "$(wc -l <"$D/transcribe.log")" -ge 8 ]
  awk -F'|' '$1 > 1.05 { exit 1 }' "$D/transcribe.log"
}

@test "when a check takes longer than a piece, the next pieces grow with it, to 4 s at most, so the listener keeps up" {
  echo 1.5 >"$D/slow"
  heard "blah"
  plan "speaking scofield" "say 1 8" "quiet 1" "hush"
  listen_through
  awk -F'|' '$1 > 4.05 { exit 1 } $1 > 1.9 { long = 1 } END { exit !long }' "$D/transcribe.log"
  # No audio is skipped: the pieces cover all 8 s.
  awk -F'|' '{ s += $1 } END { exit !(s >= 8) }' "$D/transcribe.log"
}

# ---- the times in the log ----

timing='timing ms: speech start 0, chime ([0-9]+), speech end ([0-9]+), transcribed ([0-9]+), sent ([0-9]+)$'

@test "each message sent has one line of stage times in the log, in ms, with none of its words" {
  echo 0.2 >"$D/slow"
  utterance "Amy, the zebra is loose."
  [ "$(grep -c 'timing ms' <<<"$output")" -eq 1 ]
  [[ "$(grep 'timing ms' <<<"$output")" =~ $timing ]]
  local chime="${BASH_REMATCH[1]}" end="${BASH_REMATCH[2]}" written="${BASH_REMATCH[3]}" sent="${BASH_REMATCH[4]}"
  ((written >= end && written >= 200 && sent >= written && sent >= chime))
  [[ "${output,,}" != *zebra* && "${output,,}" != *loose* ]]
}

@test "after the name alone, the message's line of times starts with the name" {
  echo 0.2 >"$D/slow"
  heard "Scofield." "Is the build green?"
  plan "say 1 1" "quiet 1.5" "wait chime" "quiet 1" "say 2 1.5" "quiet 2"
  listen_through
  [ "$(grep -c 'timing ms' <<<"$output")" -eq 1 ]
  [[ "$(grep 'timing ms' <<<"$output")" =~ $timing ]]
  # The chime came before the message was over.
  ((BASH_REMATCH[1] < BASH_REMATCH[2]))
  [[ "${output,,}" != *green* ]]
}

@test "a message that could not be sent has its times too, and says so; speech that is not sent has none" {
  : >"$D/say-fails"
  utterance "Amy, hello."
  grep -Eq 'timing ms: speech start 0, .*, not sent [0-9]+$' <<<"$output"
  utterance "Nobody in particular."
  [[ "$output" != *"timing ms"* ]]
}

# ---- the engine's models ----

# engine_run [<models that are not downloaded>]: the real wake_engine.py over
# stand-ins for numpy and faster-whisper, which write what they are asked into
# $D/engine.log: a check (not final) and then a final transcript.
engine_run() {
  local s="$BATS_TEST_TMPDIR/stubs"
  mkdir -p "$s/faster_whisper"
  cat >"$s/numpy.py" <<'PY'
float32 = int16 = None


class A:
    def astype(self, kind):
        return self

    def __truediv__(self, other):
        return self


def frombuffer(*a, **k):
    return A()


def zeros(*a, **k):
    return A()
PY
  cat >"$s/faster_whisper/__init__.py" <<'PY'
import os


def note(*words):
    with open(os.environ["D"] + "/engine.log", "a") as f:
        f.write("|".join(str(w) for w in words) + "\n")


class WhisperModel:
    def __init__(self, name, device, compute_type, cpu_threads, local_files_only):
        if name in os.environ.get("MISSING", "").split():
            raise FileNotFoundError(name + " is not downloaded")
        self.name = name
        note("load", name, device, compute_type, cpu_threads, local_files_only)

    def transcribe(self, audio, **how):
        note("run", self.name, how["beam_size"], how.get("temperature", "fallback"))
        return [], None
PY
  cat >"$s/faster_whisper/vad.py" <<'PY'
class get_vad_model:
    session = None
PY
  : >"$D/engine.log"
  MISSING="${1:-}" PYTHONPATH="$s" PYTHONDONTWRITEBYTECODE=1 python3 - "$REPO_ROOT/lib/loh/wake_engine.py" <<'PY'
import importlib.util, sys

spec = importlib.util.spec_from_file_location("wake_engine", sys.argv[1])
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
engine = module.Engine()
engine.transcribe(b"", "Amy", False)
engine.transcribe(b"", "Amy", True)
PY
}

# A message's words get two tries (temperatures), not faster-whisper's six: each
# can take as long as the first, and the words have a deadline (#235).
@test "the engine checks for names and stops with base.en and writes the final text with small.en in two tries at most, on 4 threads, from this machine only" {
  engine_run
  diff <(sort "$D/engine.log") <(printf '%s\n' 'load|base.en|cpu|int8|4|True' 'load|small.en|cpu|int8|4|True' \
    'run|base.en|1|0.0' 'run|small.en|5|(0.0, 0.4)' | sort)
}

@test "without base.en downloaded, the engine does its checks with small.en and says so" {
  run engine_run base.en
  [ "$status" -eq 0 ]
  [[ "$output" == *"base.en"*"small.en"* ]]
  diff "$D/engine.log" <(printf '%s\n' 'load|small.en|cpu|int8|4|True' 'run|small.en|1|0.0' 'run|small.en|5|(0.0, 0.4)')
}

@test "name, stop works while the voice plays, even in the middle of what is heard" {
  heard "the tests all pass and" "Scofield, stop."
  plan "speaking scofield" "say 1 2" "say 2 1" "quiet 2" "hush"
  listen_through
  [ "$(calls)" = 'speak|stop' ]
}

@test "name, stop is caught while a long voice is still playing" {
  heard "blah blah" "Amy stop." "more blah"
  plan "speaking scofield" "say 1 2" "say 2 1" "say 3 3" ran "quiet 2" "hush"
  listen_through
  grep -qx 'speak|stop' "$D/ran"
}

@test "a voice that says stop in a sentence does not stop itself" {
  heard "Then Amy, stop the build, he said."
  plan "speaking scofield Then Amy, stop the build, he said." "say 1 2" "quiet 2" "hush"
  listen_through
  [ -z "$(calls)" ]
}

@test "a reply that itself says a name and stop does not stop itself" {
  heard "Amy, stop."
  plan "speaking scofield When it hangs, tell Amy stop." "say 1 1" "quiet 2" "hush"
  listen_through
  [ -z "$(calls)" ]
}

@test "a reply that does not say it can still be stopped" {
  heard "Amy, stop."
  plan "speaking scofield Amy approved it, so I will stop here." "say 1 1" "quiet 2" "hush"
  listen_through
  [ "$(calls)" = 'speak|stop' ]
}

@test "the chime coming back through the mic is not taken for the message" {
  heard "Scofield." "Thank you."
  plan "say 1 1" "quiet 1.5" "wait chime" "say 2 0.4" "quiet 9"
  listen_through
  diff <(calls) <(printf '%s\n' 'chime|play' "speak|loh|didn't catch that")
}

@test "while loh listen is starting or stopping, its lock is left alone and nothing is sent" {
  heard "Amy, hello."
  plan "listen-command" "quiet 0.5" "say 1 1.5" "quiet 2"
  listen_through
  [ -z "$(calls)" ]
}

@test "a recording that ended and was never collected does not deafen the mic" {
  heard "Amy, hello."
  plan "stale-recording" "quiet 2" "say 1 1.5" "quiet 2"
  listen_through
  [ -n "$(sent)" ]
}

@test "a speaking file left by a player that died does not deafen the mic" {
  heard "Amy, hello."
  plan "stale-speaking scofield" "quiet 1" "say 1 1.5" "quiet 2"
  listen_through
  [ -n "$(sent)" ]
}

@test "what the office mic is recording is not sent a second time" {
  heard "Amy, hello."
  plan "office-mic" "say 1 1.5" "quiet 2"
  listen_through
  [ -z "$(calls)" ]
}

# ---- the office's marks: listening, then thinking ----

# mark_log: the recorders note, at each call, who the listener says it is
# listening for (L) and who is marked as thinking (T). `look` in a plan notes
# the same while Matt speaks.
mark_log() {
  cat >"$D/marks.sh" <<'SH'
l="" t=""
[[ ! -f "$WS/.loh/listening" ]] || read -r l _ <"$WS/.loh/listening" || true
for f in "$WS"/.loh/thinking/*; do [[ ! -f "$f" ]] || t="$t${f##*/}"; done
printf '%s L=%s T=%s\n' "$1" "$l" "$t" >>"$D/marks.log"
SH
  local c
  for c in say speak chime; do
    printf 'bash "$D/marks.sh" %s\n' "$c" >>"$PLUGIN_TREE/lib/loh/$c.sh"
  done
}
marks() { cat "$D/marks.log"; }
no_marks() { [ ! -e "$WS/.loh/listening" ] && [ -z "$(ls "$WS/.loh/thinking" 2>/dev/null)" ]; }
# outcome <name> <sent|failed>: what the listener left in .loh/listening when it ended: the ear's green or red for that
# agent, written just now. office-ping shows it for a few seconds, and only while a listener lives.
outcome() {
  local n t o
  read -r n t o <"$WS/.loh/listening"
  [ "$n $o" = "$1 $2" ] && [ $(($(date +%s) - t)) -le 30 ]
}
no_thinking() { [ -z "$(ls "$WS/.loh/thinking" 2>/dev/null)" ]; }

@test "listening is marked while Matt speaks, and gives way to thinking when the message is sent" {
  mark_log
  heard "Scofield, please look at" "the failing test."
  plan "say 1 3" look "say 2 2" "quiet 2"
  listen_through
  diff <(marks) <(printf '%s\n' 'chime L=scofield T=' 'look L=scofield T=' 'say L=scofield T=scofield')
  [[ "$(cat "$WS/.loh/thinking/scofield")" =~ ^[0-9]+$ ]]
}

@test "the listening mark stays while the message after the name alone is awaited" {
  mark_log
  heard "Amy." "Hello."
  plan "say 1 1" "quiet 1.5" "wait chime" "quiet 1" look "say 2 1.5" "quiet 2"
  listen_through
  grep -qx 'look L=amy T=' "$D/marks.log"
}

@test "the listening mark clears on cancel, with no thinking" {
  utterance "Amy, cancel."
  no_marks
}

@test "the listening mark clears on stop" {
  utterance "Amy, stop."
  no_marks
}

@test "the ear turns red when nothing is caught" {
  heard "Amy."
  plan "say 1 1" "quiet 9"
  listen_through
  outcome amy failed
  no_thinking
}

@test "the ear turns red when a voice drops the message" {
  heard "Amy, I was saying" "this when the reply began."
  plan "say 1 3" "speaking scofield" "say 2 1.5" "quiet 2" "hush"
  listen_through
  outcome amy failed
  no_thinking
}

@test "the ear turns red when a message cannot be sent, and leaves no thinking mark" {
  : >"$D/say-fails"
  utterance "Amy, hello."
  outcome amy failed
  no_thinking
}

@test "the ear turns red for an agent that is not running" {
  utterance "Yoda, hello."
  outcome yoda failed
  no_thinking
}

@test "the ear turns red for an agent in another window" {
  jq -c '.labels.with_matt = "1"' "$D/get-amy.json" >"$D/x" && mv "$D/x" "$D/get-amy.json"
  utterance "Amy, hello."
  outcome amy failed
  no_thinking
}

@test "the ear turns green when a message is sent, with the thinking mark up" {
  utterance "Amy, hello."
  outcome amy sent
  [ -f "$WS/.loh/thinking/amy" ]
}

@test "a listener that starts clears the listening mark a dead one left" {
  echo "amy 1" >"$WS/.loh/listening"
  plan "quiet 0.5"
  listen_through
  [ ! -e "$WS/.loh/listening" ]
}

@test "office-ping says who is listened to only while a listener lives, and not for ever" {
  cp "$REPO_ROOT/lib/loh/office-ping.sh" "$PLUGIN_TREE/lib/loh/"
  mkdir -p "$WS/.loh/wake"
  echo on >"$WS/.loh/wake-word"
  echo "amy $(date +%s)" >"$WS/.loh/listening"
  run loh_v office-ping
  [[ "$output" != *listening* ]]
  exec 9>"$WS/.loh/wake/worker.lock"
  flock 9
  run loh_v office-ping
  grep -qx 'listening amy' <<<"$output"
  echo "amy $(($(date +%s) - 121))" >"$WS/.loh/listening"
  run loh_v office-ping
  [[ "$output" != *"listening amy"* ]]
  exec 9>&-
}

@test "office-ping says how a message ended, as 'listening <name> sent|failed', for 3 s, only while a listener lives, never beside a plain listening line" {
  cp "$REPO_ROOT/lib/loh/office-ping.sh" "$PLUGIN_TREE/lib/loh/"
  mkdir -p "$WS/.loh/wake"
  echo on >"$WS/.loh/wake-word"
  echo "amy $(date +%s) sent" >"$WS/.loh/listening"
  run loh_v office-ping
  [[ "$output" != *listening* ]]
  exec 9>"$WS/.loh/wake/worker.lock"
  flock 9
  run loh_v office-ping
  [ "$(grep '^listening' <<<"$output")" = 'listening amy sent' ]
  echo "yoda $(date +%s) failed" >"$WS/.loh/listening"
  run loh_v office-ping
  [ "$(grep '^listening' <<<"$output")" = 'listening yoda failed' ]
  echo "yoda $(($(date +%s) - 4)) failed" >"$WS/.loh/listening"
  run loh_v office-ping
  [[ "$output" != *listening* ]]
  echo "amy $(($(date +%s) - 4)) sent" >"$WS/.loh/listening"
  run loh_v office-ping
  [[ "$output" != *listening* ]]
  echo "amy $(date +%s)" >"$WS/.loh/listening"
  run loh_v office-ping
  [ "$(grep '^listening' <<<"$output")" = 'listening amy' ]
  exec 9>&-
}

@test "office-ping says who is thinking, each one, until the mark is too old" {
  cp "$REPO_ROOT/lib/loh/office-ping.sh" "$PLUGIN_TREE/lib/loh/"
  mkdir -p "$WS/.loh/thinking"
  date +%s >"$WS/.loh/thinking/amy"
  echo "$(date +%s) reading" >"$WS/.loh/thinking/scofield"
  echo $(($(date +%s) - 901)) >"$WS/.loh/thinking/sucre"
  run loh_v office-ping
  [ "$(grep '^thinking' <<<"$output")" = $'thinking amy\nthinking scofield' ]
}

# ---- on, off and status ----

listening() { [ -f "$WS/.loh/wake/worker.lock" ] && ! flock -n "$WS/.loh/wake/worker.lock" true; }
not_listening() { ! listening; }
setting() { loh_v wake-word status | head -n 1; }

@test "the wake word is off until it is switched on" {
  run --separate-stderr loh_v wake-word status
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = off ]
  [ ! -e "$D/record.log" ]
}

@test "on starts one listener that outlives the command; off ends it and the microphone" {
  plan hold
  run --separate-stderr loh_v wake-word on
  [ "$status" -eq 0 ]
  [ -z "$output$stderr" ]
  listening
  [ "$(setting)" = on ]
  grep -q -- '--rate 16000 --channels 1' "$D/record.log"
  loh_v wake-word on
  [ "$(wc -l <"$D/record.log")" -eq 1 ]
  local group
  group="$(cat "$WS/.loh/wake/worker.pid")"
  run --separate-stderr loh_v wake-word off
  [ "$status" -eq 0 ]
  not_listening
  [ "$(setting)" = off ]
  wait_for 5 eval "! kill -0 -- -$group 2>/dev/null"
}

@test "the setting survives a restart: resume starts the listener again, only while on" {
  plan hold
  loh_v wake-word resume
  not_listening
  loh_v wake-word on
  loh_v wake-word pause
  not_listening
  [ "$(setting)" = "on (not listening)" ]
  loh_v wake-word resume
  wait_for 5 listening
  wait_for 5 test -e "$WS/.loh/wake/ready"
  [ "$(setting)" = on ]
}

@test "on with no microphone says no-mic and stays off" {
  drop_fake pw-record
  run --separate-stderr loh_v wake-word on
  [ "$status" -eq 1 ]
  [ "$stderr" = no-mic ]
  [ "$(setting)" = off ]
}

@test "on with no default audio source says no-mic" {
  : >"$D/no-source"
  run --separate-stderr loh_v wake-word on
  [ "$stderr" = no-mic ]
  [ ! -e "$D/record.log" ]
}

@test "on when pw-record ends at once says no-mic and stays off" {
  : >"$D/record-fails"
  run --separate-stderr loh_v wake-word on
  [ "$status" -eq 1 ]
  [ "$stderr" = no-mic ]
  [ "$(setting)" = off ]
  not_listening
}

@test "on when the speech engine does not load says no-engine and never opens the mic" {
  : >"$D/engine-fails"
  run --separate-stderr loh_v wake-word on
  [ "$status" -eq 1 ]
  [ "$stderr" = no-engine ]
  [ "$(setting)" = off ]
  [ ! -e "$D/record.log" ]
}

@test "on with a detector that loads but cannot run says no-engine, not that it listens" {
  : >"$D/vad-fails"
  plan hold
  run --separate-stderr loh_v wake-word on
  [ "$status" -eq 1 ]
  [ "$stderr" = no-engine ]
  [ "$(setting)" = off ]
  not_listening
}

@test "on with no whisper-ctranslate2 says no-engine" {
  unset LOH_WAKE_PYTHON
  drop_fake whisper-ctranslate2
  run --separate-stderr loh_v wake-word on
  [ "$status" -eq 1 ]
  [ "$stderr" = no-engine ]
}

@test "the listener runs on the Python that whisper-ctranslate2 is installed in" {
  unset LOH_WAKE_PYTHON
  printf '#!/bin/sh\necho "$0" >>"$D/python.log"\nexec python3 "$@"\n' >"$BIN/venv-python"
  chmod +x "$BIN/venv-python"
  fake whisper-ctranslate2 <<<'true'
  sed -i "1s|.*|#!$BIN/venv-python|" "$BIN/whisper-ctranslate2"
  plan hold
  loh_v wake-word on
  grep -q venv-python "$D/python.log"
}

@test "anything but on, off or status is a usage error" {
  run loh_v wake-word
  [ "$status" -eq 2 ]
  run loh_v wake-word maybe
  [ "$status" -eq 2 ]
}

# What transcribes is in the voice class, where the kernel caps it. The listener
# itself is left where it starts: it has the microphone to keep up with (#235).
@test "the listener's worker runs in a scope of the voice class, and the listener itself does not" {
  printf '#!/usr/bin/env bash\nexit 0\n' >"$BIN/systemctl"
  cat >"$BIN/systemd-run" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$D/systemd-run.log"
while [[ $# -gt 0 && "$1" != -- ]]; do shift; done
shift
exec "$@"
SH
  chmod +x "$BIN/systemctl" "$BIN/systemd-run"
  LOH_CLASSES=on XDG_RUNTIME_DIR="$BATS_TEST_TMPDIR" run --separate-stderr loh_v wake-word on
  [ "$status" -eq 0 ] || { echo "$stderr"; return 1; }
  [ "$(wc -l <"$D/systemd-run.log")" -eq 1 ]
  grep -qE -- "^--user --scope --quiet --slice=loh_voice\.slice --unit=loh-voice-whisper-[0-9]+-[0-9]+-1 -- $BIN/python3 -I -B $PLUGIN_TREE/lib/loh/wake_worker\.py $D/engine\.py\$" "$D/systemd-run.log"
  # The pid file still names the listener's process group, so it and its worker can be ended.
  run --separate-stderr loh_v wake-word off
  [ "$status" -eq 0 ]
  flock -n "$WS/.loh/wake/worker.lock" true
  ! pgrep -f "$PLUGIN_TREE/lib/loh/wake_worker.py" >/dev/null
}
