#!/usr/bin/env bats
# The listener's worker, deadlines, heartbeat and backlog (#235). Transcribing
# is done by a worker process the listener can kill, so one call that never
# returns costs a message and not the listener.

bats_require_minimum_version 1.5.0
load test_helper
load voice_helper
load wake_word_helper

setup() {
  wake_setup
  export LOH_WAKE_QUICK_DEADLINE=0.5 LOH_WAKE_FINAL_DEADLINE=0.5
}
teardown() { wake_teardown; }

# After listen_through the log is $output; a listener started with `on` writes it here.
wake_log() { cat "$WS/.loh/wake/log"; }
sent_count() { [ "$(sent | wc -l)" -eq "$1" ]; }

@test "a quick look that never returns is abandoned at its deadline, the message is looked at again at its end, and the next is sent too" {
  : >"$D/hang"
  heard "Amy, the first one is long." "Amy, the second."
  plan "say 1 3" "quiet 3.5" "say 2 1.5" "quiet 3.5"
  listen_through
  [[ "$output" =~ transcription\ abandoned\ after\ 0\.[5-9]\ s\ \(2\.[0-9]\ s\ of\ audio\):\ number\ 1, ]] || { echo "$output"; return 1; }
  grep -qE ' the transcriber is ready again, after [0-9.]+ s$' <<<"$output"
  [ "$(sent)" = $'say|--queue|amy|🎙 The first one is long.|from=\nsay|--queue|amy|🎙 The second.|from=' ] || { sent; return 1; }
}

@test "speech whose words never come, at its start and at its end, is not heard, and the log says so" {
  echo "1 2" >"$D/hang-calls"
  export LOH_WAKE_PATIENCE_MAX=1 LOH_WAKE_BACKLOG=60
  heard "Amy, the first one is long." "Amy, the second."
  plan "say 1 3" "quiet 3.5" "say 2 1.5" "quiet 3.5"
  listen_through
  [ "$(grep -c ' transcription abandoned after ' <<<"$output")" -eq 2 ] || { echo "$output"; return 1; }
  grep -q ' did not catch what was said: its words never came$' <<<"$output"
  [ "$(sent)" = 'say|--queue|amy|🎙 The second.|from=' ] || { echo "$output"; return 1; }
}

@test "a message whose words never come back is not caught, and Matt is told" {
  # Its words are tried twice, written ahead and at its end: both are abandoned.
  echo 60 >"$D/slow-final"
  heard "Amy, tell me about the first one."
  plan "say 1 3" "quiet 3.5"
  listen_through
  [ "$(grep -c ' transcription abandoned after ' <<<"$output")" -eq 2 ] || { echo "$output"; return 1; }
  grep -q ' did not catch the message for amy$' <<<"$output"
  grep -qx "speak|loh|didn't catch that" "$D/calls.log"
  [ -z "$(sent)" ]
}

@test "words written ahead that are abandoned are asked for again when the message ends" {
  : >"$D/hang-final"
  heard "Amy, tell me about the first one."
  plan "say 1 3" "quiet 3.5"
  listen_through
  [ "$(grep -c ' transcription abandoned after ' <<<"$output")" -eq 1 ]
  [ "$(sent)" = 'say|--queue|amy|🎙 Tell me about the first one.|from=' ]
}

@test "the listener goes on listening after an abandoned transcription, with a new worker" {
  : >"$D/hang"
  heard "blah blah blah"
  plan "say 1 3" "quiet 3.5" hold
  loh_v wake-word on
  wait_for 10 grep -q ' transcription abandoned after ' "$WS/.loh/wake/log"
  wait_for 5 test "$(pgrep -fc "$PLUGIN_TREE/lib/loh/wake_worker.py")" -eq 1
  [ "$(loh_v wake-word status | head -n 1)" = on ]
}

@test "a worker that dies is replaced, and the listener goes on" {
  : >"$D/hang"
  export LOH_WAKE_QUICK_DEADLINE=30
  heard "blah blah blah" "Amy, two."
  plan "say 1 3" "quiet 3.5" "say 2 1.5" "quiet 3.5" hold
  loh_v wake-word on
  wait_for 10 test ! -e "$D/hang" # the worker has the quick look, and is held
  kill -KILL "$(pgrep -f "$PLUGIN_TREE/lib/loh/wake_worker.py")"
  wait_for 10 grep -q ' the transcriber stopped; starting another$' "$WS/.loh/wake/log"
  wait_for 10 sent_count 1
  [ "$(sent)" = 'say|--queue|amy|🎙 Two.|from=' ]
}

@test "an engine that fails in the worker ends the listener with no-engine" {
  heard "Amy, one."
  plan "say 1 3" "quiet 3.5" hold
  cat >>"$D/engine.py" <<'PY'


def broken(self, pcm, hotwords="", final=False):
    raise RuntimeError("the model's inputs changed")


Engine.transcribe = broken
PY
  mkdir -p "$WS/.loh/wake"
  run --separate-stderr env PATH="$BIN" LOH_WAKE_WORKER=1 "$LOH" wake-word
  [ "$status" -eq 1 ]
  [[ "$output" == *"no-engine: "*"inputs changed"* ]] || { echo "$output"; return 1; }
  [ "$(cat "$WS/.loh/wake/why")" = no-engine ]
  ! pgrep -f "$PLUGIN_TREE/lib/loh/wake_worker.py" >/dev/null
}

@test "what the engine prints goes to the log, not into the worker's pipe" {
  cat >>"$D/engine.py" <<'PY'
print("base.en did not load, so small.en does the quick checks too", flush=True)
PY
  utterance "Amy, is it merged?"
  [ "$(sent)" = 'say|--queue|amy|🎙 Is it merged?|from=' ]
  grep -q 'base.en did not load' <<<"$stderr$output"
}

@test "words written ahead are not waited for: the frames go on while they are written" {
  # A message's words take 2 s, and are written in its closing pause: the
  # listener is not held on one frame meanwhile, and the message is sent.
  echo 2 >"$D/slow-final"
  export LOH_WAKE_FINAL_DEADLINE=10
  heard "Amy, the tests are green."
  plan "say 1 3" "quiet 1" hold
  loh_v wake-word on
  wait_for 10 sent_count 1
  [ "$(sent)" = 'say|--queue|amy|🎙 The tests are green.|from=' ]
  [ "$(grep -c '|final$' "$D/transcribe.log")" -eq 1 ]
  ! grep -q ' behind: ' "$WS/.loh/wake/log" || { wake_log; return 1; }
}

@test "once it listens, the listener writes a heartbeat every second" {
  plan hold
  loh_v wake-word on
  wait_for 5 test -s "$WS/.loh/wake/heartbeat"
  read -r at lag <"$WS/.loh/wake/heartbeat"
  (($(date +%s) - at <= 2))
  [[ "$lag" =~ ^[0-9]+\.[0-9]$ ]]
  sleep 1.3
  read -r later _ <"$WS/.loh/wake/heartbeat"
  ((later > at))
  loh_v wake-word off
  [ ! -e "$WS/.loh/wake/heartbeat" ]
}

@test "a listener whose heartbeat is old counts as down, and resume ends it and starts another, without its marks" {
  cp "$REPO_ROOT/lib/loh/office-ping.sh" "$PLUGIN_TREE/lib/loh/"
  plan hold
  loh_v wake-word on
  wait_for 5 test -s "$WS/.loh/wake/heartbeat"
  local old
  old="$(cat "$WS/.loh/wake/worker.pid")"
  # Frozen: it lives and holds its lock, and writes nothing.
  kill -STOP -- "-$old"
  export LOH_WAKE_BEAT_MAX=1
  sleep 2.5
  [ "$(loh_v wake-word status | head -n 1)" = "on (not listening)" ]
  grep -qx 'wake-word down' <(loh_v office-ping)
  echo amy >"$WS/.loh/conversation"
  echo "amy $(date +%s)" >"$WS/.loh/listening"
  loh_v wake-word resume
  wait_for 10 test -e "$WS/.loh/wake/ready"
  [ "$(cat "$WS/.loh/wake/worker.pid")" != "$old" ]
  ! kill -0 "$old" 2>/dev/null
  [ ! -e "$WS/.loh/conversation" ] && [ ! -e "$WS/.loh/listening" ]
  wait_for 5 test -s "$WS/.loh/wake/heartbeat"
  [ "$(loh_v wake-word status | head -n 1)" = on ]
}

@test "with no message being heard, audio the listener is far behind on is dropped, and the log says how much" {
  echo 1 >"$D/slow"
  export LOH_WAKE_QUICK_DEADLINE=5 LOH_WAKE_BACKLOG=0.2
  heard "blah blah blah" "Amy, the second."
  plan "say 1 3" "quiet 3.5" "say 2 1.5" "quiet 3.5"
  listen_through
  [[ "$output" =~ dropped\ [0-9]+\.[0-9]\ s\ of\ audio:\ [0-9]+\.[0-9]\ s\ behind\ with\ no\ message\ being\ heard ]] || { echo "$output"; return 1; }
  [ -z "$(sent)" ]
}

@test "audio it is a little behind on is heard late, not dropped" {
  echo 1 >"$D/slow"
  export LOH_WAKE_QUICK_DEADLINE=5 LOH_WAKE_FINAL_DEADLINE=5
  heard "blah blah blah" "Amy, the second."
  plan "say 1 3" "quiet 3.5" "say 2 1.5" "quiet 3.5"
  listen_through
  [[ "$output" != *" dropped "* ]]
  [ "$(sent)" = 'say|--queue|amy|🎙 The second.|from=' ]
}

@test "the crew's names are read when it starts and every few seconds after, not for each look" {
  export LOH_WAKE_NAMES_EVERY=0.3
  heard "Amy, one." "Amy, two." "Amy, three."
  plan "say 1 1.5" "quiet 3.5" "say 2 1.5" "quiet 3.5" "say 3 1.5" "quiet 3.5" hold
  : >"$D/hc.log"
  loh_v wake-word on
  wait_for 10 sent_count 3
  local before
  before="$(grep -c '^ls ' "$D/hc.log")"
  sleep 1
  # Nothing is being said, and the names are still read again.
  [ "$(grep -c '^ls ' "$D/hc.log")" -gt "$before" ]
}

# A machine too busy for the deadlines: killing the worker at every one would
# never hear a "stop", and each load adds to the load (#246 review).
@test "looks that take longer than their deadline are waited for after the first is abandoned, so stop still stops the voice" {
  echo 0.8 >"$D/slow"
  heard "the tests all pass and" "Scofield, stop."
  plan "speaking scofield" "say 1 2" "say 2 1" "quiet 2" "hush"
  listen_through
  calls | grep -qx 'speak|stop' || { echo "$output"; return 1; }
  [ "$(grep -c ' transcription abandoned after ' <<<"$output")" -eq 1 ]
  grep -q ' number 1, the deadlines are 2 times longer for now$' <<<"$output"
}

@test "a transcriber that never answers is ended less and less often, up to a limit" {
  echo 60 >"$D/slow"
  export LOH_WAKE_QUICK_DEADLINE=0.2 LOH_WAKE_PATIENCE_MAX=0.8
  heard "blah blah blah"
  plan "speaking scofield" "say 1 9" "quiet 1" "hush" hold
  loh_v wake-word on
  wait_for 15 grep -q ' number 5, ' "$WS/.loh/wake/log"
  # 0.2 s, then 0.4 s, then 0.8 s each: never sooner.
  local took
  took="$(sed -n 's/.* transcription abandoned after \([0-9.]*\) s .*/\1/p' "$WS/.loh/wake/log" | head -n 5 | tr '\n' ' ')"
  [[ "$took" =~ ^0\.[23]\ 0\.[45]\ 0\.[89]\ 0\.[89]\ 0\.[89]\ $ ]] || { echo "$took"; return 1; }
}

@test "the deadlines come back down after a while without an abandoned transcription" {
  : >"$D/hang"
  export LOH_WAKE_PATIENCE_FOR=1
  heard "blah blah blah" "more blah blah"
  plan "say 1 3" "quiet 3.5" "sh sleep 1.5; : >$D/hang" "say 2 3" "quiet 3.5"
  listen_through
  [ "$(grep -c ' number [12], the deadlines are 2 times longer for now$' <<<"$output")" -eq 2 ] || { echo "$output"; return 1; }
}

@test "what is said while a new worker loads is heard, however long the load took" {
  : >"$D/hang-final"
  export LOH_WAKE_BACKLOG=0.2
  cat >>"$D/engine.py" <<'PY'


def load(self):
    if os.path.exists(D + "/loaded"):
        time.sleep(1.5)  # the second worker's models
    open(D + "/loaded", "w").close()


Engine.load = load
PY
  # The first message's words wait for the new worker, and the second is said
  # meanwhile: by then it is further behind than the backlog allows.
  heard "Amy, tell me about the first one." "Amy, the second."
  plan "say 1 3" "quiet 3.5" "sh sleep 0.5" "say 2 1.5" "quiet 3.5"
  listen_through
  grep -q ' transcription abandoned after ' <<<"$output"
  [ "$(sent | wc -l)" -eq 2 ] || { echo "$output"; return 1; }
  sent | grep -qx 'say|--queue|amy|🎙 The second.|from='
  # The wait for the worker shows in the lag.
  [[ "$output" =~ \(final\)\ in\ 0\.[0-9]+\ s,\ lag\ [1-9] ]] || { echo "$output"; return 1; }
}

@test "a listener that is killed takes its worker with it, also in the middle of a transcription" {
  : >"$D/hang"
  heard "blah blah blah"
  plan "say 1 3" "quiet 3.5" hold
  export LOH_WAKE_QUICK_DEADLINE=30
  loh_v wake-word on
  wait_for 10 test ! -e "$D/hang"
  local listener
  listener="$(pgrep -f "$PLUGIN_TREE/lib/loh/wake_word.py")"
  kill -KILL "$listener"
  wait_for 5 test -z "$(pgrep -f "$PLUGIN_TREE/lib/loh/wake_worker.py")"
}

# The window in which audio is kept ends when the new worker is ready (#246 r2).
@test "after an abandoned transcription, audio the listener falls behind on is dropped again" {
  : >"$D/hang"
  export LOH_WAKE_BACKLOG=0.3
  heard "blah blah blah"
  # Then a detector that takes 0.1 s a frame, three times what a frame lasts.
  plan "say 1 3" "quiet 3.5" "sh sleep 1; echo 0.1 >$D/slow-vad" hold
  loh_v wake-word on
  wait_for 10 grep -q ' the transcriber is ready again, ' "$WS/.loh/wake/log"
  wait_for 10 test -e "$D/slow-vad"
  # From here on: what was dropped before is of the time of the abandoned look.
  local before
  before="$(wc -l <"$WS/.loh/wake/log")"
  dropped_since() { tail -n "+$(($1 + 1))" "$WS/.loh/wake/log" | grep -q ' dropped [0-9.]* s of audio: '; }
  wait_for 10 dropped_since "$before" || { wake_log; return 1; }
}

@test "a steady spell of dropping says so every few seconds, not for every batch" {
  export LOH_WAKE_BACKLOG=0.3
  plan "sh echo 0.1 >$D/slow-vad" hold
  loh_v wake-word on
  wait_for 10 grep -q ' dropped ' "$WS/.loh/wake/log"
  sleep 3
  [ "$(grep -c ' dropped ' "$WS/.loh/wake/log")" -le 2 ] || { wake_log; return 1; }
}

@test "the deadlines stop growing once the shortest is at its limit, and are back at the usual one in as many steps" {
  echo 60 >"$D/slow"
  export LOH_WAKE_QUICK_DEADLINE=0.2 LOH_WAKE_PATIENCE_MAX=0.8 LOH_WAKE_PATIENCE_FOR=1
  heard "blah blah blah" "Amy, the second."
  plan "speaking scofield" "say 1 9" "quiet 1" "hush" "sh until [ -e $D/go ]; do sleep 0.1; done" "say 1 3" "quiet 3.5" hold
  loh_v wake-word on
  wait_for 15 grep -q ' number 5, the deadlines are 4 times longer for now$' "$WS/.loh/wake/log" || { wake_log; return 1; }
  ! grep -q 'are 8 times longer' "$WS/.loh/wake/log"
  rm "$D/slow"
  sleep 3.5
  # Two steps down in two "minutes": a look that hangs now is ended at 0.2 s.
  : >"$D/hang"
  : >"$D/go"
  wait_for 15 grep -q ' abandoned after 0\.[23] s .*, the deadlines are 2 times longer for now$' "$WS/.loh/wake/log" || { wake_log; return 1; }
}

# `loh watch` and a listener that starts and then fails: resume returns 0 each
# time, and each start loads the models (#246 r2).
@test "watch starts a listener that cannot stay up less and less often" {
  cp "$REPO_ROOT/lib/loh/watch.sh" "$REPO_ROOT/lib/loh/chime.sh" "$PLUGIN_TREE/lib/loh/"
  fake hc <<'SH'
case "$1" in
  events) read -r -t 6 _ <> <(:) ;;
  ls) cat "$D/ls.json" ;;
  get) cat "$D/get-$2.json" 2>/dev/null || exit 11 ;;
esac
SH
  echo on >"$WS/.loh/wake-word"
  mkdir -p "$WS/.loh/wake"
  : >"$D/record-fails" # the microphone is gone: each start loads, then fails
  LOH_WATCH_WAKE_EVERY=0.3 LOH_WATCH_RESTARTS=0 LOH_WAKE_START_WAIT=1 run loh_v watch demo
  [ "$(cat "$WS/.loh/wake/why")" = no-mic ]
  # As watch starts, then after 0.3, 0.6, 1.2 and 2.4 s: not every 0.3 s.
  local n
  n="$(wc -l <"$D/record.log")"
  ((n >= 3 && n <= 6)) || { echo "$n starts"; echo "$output"; return 1; }
}

# Each worker lost has its own stretch of kept audio (#246 r3).
@test "what is said while a worker loads is still heard when a second transcription is abandoned before the listener gets to it" {
  export LOH_WAKE_BACKLOG=0.3
  cat >>"$D/engine.py" <<'PY'


def load(self):
    if os.path.exists(D + "/loaded"):
        time.sleep(1.5)  # every worker after the first
    open(D + "/loaded", "w").close()


Engine.load = load
PY
  # The look at the first speech hangs, and so does the look at the second,
  # which was said, as the message was, while the first new worker loaded.
  echo "1 3" >"$D/hang-calls"
  heard "blah blah blah" "more blah blah" "Amy, the third."
  plan "say 1 3" "quiet 3.5" "sh sleep 0.3" "say 2 3" "quiet 3.5" "say 3 1.5" "quiet 3.5"
  listen_through
  [ "$(grep -c ' transcription abandoned after ' <<<"$output")" -eq 2 ] || { echo "$output"; return 1; }
  [ "$(sent)" = 'say|--queue|amy|🎙 The third.|from=' ] || { echo "$output"; return 1; }
}

@test "a microphone that stalls and closes while audio is being dropped reads as a closed microphone" {
  echo 1 >"$D/slow"
  export LOH_WAKE_QUICK_DEADLINE=5 LOH_WAKE_BACKLOG=0.2
  heard "blah blah blah"
  plan "say 1 3" "quiet 3.5" "sh sleep 1.5"
  listen_through
  [[ "$output" == *" dropped "*"the microphone closed" ]] || { echo "$output"; return 1; }
  [[ "$output" != *no-engine* ]]
  [ ! -e "$WS/.loh/wake/why" ]
}

# The words written ahead count as its words, also after a lost look (#246 r4).
@test "a message whose look for a name was abandoned is sent from the words written ahead in its closing pause" {
  : >"$D/hang"
  heard "Amy, the tests are green and the build is done."
  # The head, where the look hangs; then the rest of it, said once the
  # listener is at the microphone again, so its pause is written ahead.
  plan "say 1 2.2" "sh sleep 0.5" "say 1 2" "quiet 0.7" "sh sleep 0.3" "quiet 3"
  listen_through
  [ "$(grep -c ' transcription abandoned after ' <<<"$output")" -eq 1 ] || { echo "$output"; return 1; }
  [ "$(grep -c '|final$' "$D/transcribe.log")" -eq 1 ] || { cat "$D/transcribe.log"; return 1; }
  [[ "$output" != *"did not catch"* ]] || { echo "$output"; return 1; }
  [ "$(sent)" = 'say|--queue|amy|🎙 The tests are green and the build is done.|from=' ] || { echo "$output"; return 1; }
}

# The kept stretch starts at the frame the listener had in hand, not when the
# request was sent: a listener that was behind has audio between the two (#246 r4).
@test "a listener that was behind when a transcription was abandoned still hears what was queued by then" {
  : >"$D/hang"
  export LOH_WAKE_BACKLOG=0.2
  heard "blah blah blah" "Amy, the second."
  # All of it is at the microphone before the look at the first is asked for.
  plan "say 1 3" "quiet 3.5" "say 2 1.5" "quiet 3.5"
  listen_through
  grep -q ' transcription abandoned after ' <<<"$output"
  [ "$(sent)" = 'say|--queue|amy|🎙 The second.|from=' ] || { echo "$output"; return 1; }
}
