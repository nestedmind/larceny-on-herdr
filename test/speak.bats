#!/usr/bin/env bats
# `loh speak <name> <text>` and `loh speak stop`: piper makes the voice, pw-play
# plays it, one at a time from a queue.

bats_require_minimum_version 1.5.0
load test_helper
load voice_helper

setup() { voice_setup speak.sh; }
teardown() { voice_teardown; }

plays() { [ "$(grep -c "^$1|" "$D/play.log")" -ge "$2" ]; }
idle() { flock -n "$WS/.loh/speak/worker.lock" true; }
# all_done <n>: n voices have finished and the player has stopped.
all_done() { wait_for 10 plays end "$1" && wait_for 5 idle; }
release() { local f="${D:?}/hold"; rm -f "$f"; }

@test "speak returns at once and plays the text in that agent's voice" {
  : >"$D/hold"
  run --separate-stderr loh_v speak amy "Hello Matt."
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  wait_for 5 plays start 1
  release
  all_done 1
  [ "$(cat "$D/piper.log")" = en_GB-jenny_dioco-medium.onnx ]
  grep -q '^end|Hello Matt\.$' "$D/play.log"
}

@test "each confirmed default voice is used, whatever the case of the name" {
  local n
  for n in Opemipo amy sara sheba maya scofield yoda sucre mahone whip; do
    loh_v speak "$n" hi
  done
  all_done 10
  diff "$D/piper.log" <(printf '%s-medium.onnx\n' en_US-amy en_GB-jenny_dioco en_US-lessac en_US-kristin \
    en_GB-cori en_US-ryan en_GB-alan en_US-joe en_US-john en_GB-northern_english_male)
}

@test "a name with no line and no default gets the first male voice" {
  loh_v speak bea hi
  all_done 1
  [ "$(cat "$D/piper.log")" = en_US-ryan-medium.onnx ]
}

@test "a line in .loh/voices wins over the default" {
  printf 'amy he en_US-joe-medium\n' >"$WS/.loh/voices"
  loh_v speak amy hi
  all_done 1
  [ "$(cat "$D/piper.log")" = en_US-joe-medium.onnx ]
}

@test ".loh/speaking holds the name while the voice plays and is gone after" {
  loh_v speak sara hi
  all_done 1
  grep -qx 'start|hi|sara' "$D/play.log"
  [ ! -s "$WS/.loh/speaking" ]
}

# slow_voice: a piper that makes "first " and then, while $D/piper-hold is there,
# no more (with $D/piper-mute, nothing before that); a player that notes the
# first it gets, then all of it.
slow_voice() {
  : >"$D/piper-hold"
  fake piper <<'SH'
cat >/dev/null
[[ ! -e "$D/piper-mute" ]] || while [[ -e "$D/piper-hold" ]]; do sleep 0.05; done
printf 'first '
while [[ -e "$D/piper-hold" ]]; do sleep 0.05; done
printf 'rest'
: >"$D/piper-done"
SH
  fake pw-play <<'SH'
first="$(head -c 5)"
printf 'start|%s|%s\n' "$first" "$(cat "$WS/.loh/speaking" 2>/dev/null)" >>"$D/play.log"
rest="$(cat)"
printf 'end|%s%s\n' "$first" "$rest" >>"$D/play.log"
SH
}
made() { rm -f "${D:?}/piper-hold"; }

@test "the voice is streamed: it plays before piper has made the whole text, with the speaking mark and the lock held" {
  slow_voice
  loh_v speak amy "One. Two."
  wait_for 5 plays start 1
  [ ! -e "$D/piper-done" ]
  grep -qx 'start|first|amy' "$D/play.log"
  [ "$(cat "$WS/.loh/speaking")" = amy ]
  ! idle
  made
  all_done 1
  grep -qx 'end|first rest' "$D/play.log"
  [ ! -e "$WS/.loh/speaking" ]
}

@test "until the first audio is made, there is no speaking mark and the thinking mark stays" {
  slow_voice
  : >"$D/piper-mute"
  think amy "123 reading"
  loh_v speak amy hi
  sleep 0.5
  [ ! -e "$WS/.loh/speaking" ]
  [ -f "$WS/.loh/thinking/amy" ]
  [ ! -e "$D/play.log" ]
  made
  all_done 1
  [ ! -e "$WS/.loh/thinking/amy" ]
}

@test "speak stop ends a voice that is still being made" {
  slow_voice
  loh_v speak amy "One. Two."
  wait_for 5 plays start 1
  loh_v speak stop
  idle
  [ ! -e "$WS/.loh/speaking" ]
  made
  sleep 0.4
  [ ! -e "$D/piper-done" ]
  ! grep -q '^end' "$D/play.log"
}

@test "the player gets raw audio at the voice's own sample rate" {
  fake pw-play <<'SH'
printf '%s\n' "$*" >>"$D/args.log"
cat >/dev/null
printf 'end|x\n' >>"$D/play.log"
SH
  echo '{"audio": {"sample_rate": 16000}}' >"$LOH_VOICES_DIR/en_GB-jenny_dioco-medium.onnx.json"
  loh_v speak amy hi
  loh_v speak sara hi # no .onnx.json: piper's usual rate
  all_done 2
  diff "$D/args.log" <(printf -- '--raw --rate %s --channels 1 --format s16 -\n' 16000 22050)
}

@test "only one voice plays at a time, in arrival order" {
  : >"$D/hold"
  loh_v speak amy one
  loh_v speak sara two
  loh_v speak whip three
  wait_for 5 plays start 1
  sleep 0.4
  [ "$(grep -c '^start|' "$D/play.log")" -eq 1 ]
  release
  all_done 3
  diff <(cut -d'|' -f1,2 "$D/play.log") <(printf '%s\n' 'start|one' 'end|one' 'start|two' 'end|two' 'start|three' 'end|three')
}

@test "speak stop stops the current voice and empties the queue" {
  : >"$D/hold"
  loh_v speak amy one
  loh_v speak sara two
  wait_for 5 plays start 1
  run --separate-stderr loh_v speak stop
  [ "$status" -eq 0 ]
  [ -z "$output$stderr" ]
  idle
  [ ! -s "$WS/.loh/speaking" ]
  [ -z "$(ls "$WS/.loh/speak/queue")" ]
  release
  sleep 0.4
  [ "$(cat "$D/play.log")" = 'start|one|amy' ]
}

@test "speak works again after speak stop" {
  : >"$D/hold"
  loh_v speak amy one
  wait_for 5 plays start 1
  loh_v speak stop
  release
  loh_v speak amy again
  wait_for 5 grep -q '^end|again$' "$D/play.log"
}

# The thinking mark of a spoken message (#201): "<time> reading" once the reply
# is queued, which the player takes down as the reply starts.
think() { mkdir -p "$WS/.loh/thinking"; echo "$2" >"$WS/.loh/thinking/$1"; }

@test "the reply starting to play takes the thinking mark down, after the speaking mark is up" {
  fake pw-play <<'SH'
printf '%s|%s\n' "$(cat "$WS/.loh/speaking")" "$(ls "$WS/.loh/thinking")" >>"$D/order.log"
printf 'end|x\n' >>"$D/play.log"
SH
  think amy "123 reading"
  think sara "123 reading"
  loh_v speak amy hi
  all_done 1
  [ "$(cat "$D/order.log")" = "amy|sara" ]
}

@test "while a voice plays, speak/current.txt holds what it says, and is gone after" {
  fake pw-play <<'SH'
cat "$WS/.loh/speak/current.txt" >>"$D/order.log"
printf 'end|x\n' >>"$D/play.log"
SH
  loh_v speak amy "Tell Sucre, stop."
  all_done 1
  [ "$(cat "$D/order.log")" = "Tell Sucre, stop." ]
  [ ! -e "$WS/.loh/speak/current.txt" ]
}

@test "a voice does not take down the mark of a message still waiting for its reply" {
  think amy 123
  loh_v speak amy "an earlier reply"
  loh_v speak loh "sent to Amy"
  all_done 2
  [ -f "$WS/.loh/thinking/amy" ]
}

@test "a reply that cannot be voiced, or has nothing to say, takes the thinking mark down" {
  fake piper <<<'exit 1'
  think amy "123 reading"
  loh_v speak amy hi
  wait_for 10 test ! -e "$WS/.loh/thinking/amy"
  think amy "123 reading"
  loh_v speak amy '`only code`'
  [ ! -e "$WS/.loh/thinking/amy" ]
}

@test "speak stop takes down the marks of replies it drops, not of messages still waiting" {
  think amy "123 reading"
  think sara 123
  mkdir -p "$WS/.loh/speak"
  loh_v speak stop
  [ ! -e "$WS/.loh/thinking/amy" ]
  [ -f "$WS/.loh/thinking/sara" ]
}

@test "speak stop with nothing playing succeeds" {
  run loh_v speak stop
  [ "$status" -eq 0 ]
}

@test "a voice that fails does not stop the queue" {
  fake piper <<'SH'
text="$(cat)"
[[ "$text" != bad ]] || exit 1
printf '%s' "$text"
SH
  loh_v speak amy bad
  loh_v speak amy good
  all_done 1
  [ "$(cut -d'|' -f1,2 "$D/play.log")" = $'start|good\nend|good' ]
}

@test "fenced code blocks are not read" {
  loh_v speak amy $'Before.\n```bash\nrm -rf build\n```\nBetween.\n  ~~~~\ntilde code\n```\nstill code\n  ~~~~\nAfter.'
  all_done 1
  grep -qx 'end|Before. Between. After.' "$D/play.log"
}

@test "an unclosed fence hides everything after it" {
  loh_v speak amy $'Before.\n```\nsecret code'
  all_done 1
  grep -qx 'end|Before.' "$D/play.log"
}

@test "indented code blocks are not read, but indented list lines are" {
  loh_v speak amy $'Run this:\n\n    make all\n    make test\n\nThen:\n\n- first\n\n    more about first\n- second'
  all_done 1
  grep -qx 'end|Run this: Then: - first     more about first - second' "$D/play.log"
}

@test "indented code at the very start is not read" {
  loh_v speak amy $'    git push --force origin main\n\nDone.'
  all_done 1
  grep -qx 'end|Done\.' "$D/play.log"
}

@test "indented code straight after a heading is not read, and the heading is" {
  loh_v speak amy $'## Steps\n    make all\nDone.'
  all_done 1
  grep -qx 'end|Steps Done\.' "$D/play.log"
}

@test "indented code straight after a closing fence is not read" {
  loh_v speak amy $'Run:\n```\nls\n```\n    make all\nDone.'
  all_done 1
  grep -qx 'end|Run: Done\.' "$D/play.log"
}

@test "inline code is not read, across lines and with double backticks" {
  loh_v speak amy $'Run `loh up` now, or ``a ` b`` or `two\nlines` here.'
  all_done 1
  grep -qx 'end|Run  now, or  or  here\.' "$D/play.log"
}

@test "a lone backtick is not code" {
  loh_v speak amy 'A ` stays.'
  all_done 1
  grep -qx 'end|A ` stays\.' "$D/play.log"
}

@test "links are read by their text, and bold and heading marks are dropped" {
  loh_v speak amy $'## Result\n**Done**: see [the pull request](https://example.com/pull/1).'
  all_done 1
  grep -qx 'end|Result Done: see the pull request\.' "$D/play.log"
}

@test "a reply that is only code queues nothing" {
  run loh_v speak amy $'```\nls\n```'
  [ "$status" -eq 0 ]
  run loh_v speak amy '`ls`'
  [ "$status" -eq 0 ]
  sleep 0.3
  [ ! -e "$D/piper.log" ]
}

@test "text that starts with a dash is text" {
  loh_v speak amy -n hello
  all_done 1
  grep -qx 'end|-n hello' "$D/play.log"
}

@test "speak without piper, pw-play or the voice model fails and says which" {
  drop_fake piper
  run --separate-stderr loh_v speak amy hi
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"required command not found: piper"* ]]
  fake piper <<<'true'
  drop_fake pw-play
  run --separate-stderr loh_v speak amy hi
  [[ "$stderr" == *"required command not found: pw-play"* ]]
  fake pw-play <<<'true'
  LOH_VOICES_DIR="$BATS_TEST_TMPDIR/empty" run --separate-stderr loh_v speak amy hi
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"voice model not found"* ]]
}

@test "speak with too few arguments or a bad name prints usage or refuses, exit 2" {
  run --separate-stderr loh_v speak
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"Usage: loh speak <name> <text...> | loh speak stop"* ]]
  run --separate-stderr loh_v speak amy
  [ "$status" -eq 2 ]
  run --separate-stderr loh_v speak '../x' hi
  [ "$status" -eq 2 ]
}
