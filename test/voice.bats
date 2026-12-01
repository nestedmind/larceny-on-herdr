#!/usr/bin/env bats
# `loh voice [on|off]`, `loh voices`, the voice lines of `loh office-ping`, and
# what `loh help` says about the voice commands.

bats_require_minimum_version 1.5.0
load test_helper
load voice_helper

setup() { voice_setup voice.sh voices.sh speak.sh office-ping.sh; }
teardown() { voice_teardown; }

@test "voice with no argument prints off when nothing was set" {
  run loh_v voice
  [ "$status" -eq 0 ]
  [ "$output" = off ]
}

@test "voice on writes .loh/voice and voice off writes it back" {
  run loh_v voice on
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$(cat "$WS/.loh/voice")" = on ]
  run loh_v voice
  [ "$output" = on ]
  loh_v voice off
  [ "$(cat "$WS/.loh/voice")" = off ]
  run loh_v voice
  [ "$output" = off ]
  [ -z "$(ls "$WS/.loh" | grep 'voice\.tmp')" ]
}

@test "voice: a file that holds anything but on or off reads as off" {
  echo loud >"$WS/.loh/voice"
  run loh_v voice
  [ "$output" = off ]
}

@test "voice with another argument prints usage and exits 2, writing nothing" {
  run --separate-stderr loh_v voice loud
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"Usage: loh voice [on|off]"* ]]
  run --separate-stderr loh_v voice on now
  [ "$status" -eq 2 ]
  [ ! -e "$WS/.loh/voice" ]
}

@test "voices prints a line for each of the crew, Maya and Opemipo, with the defaults" {
  run loh_v voices
  [ "$status" -eq 0 ]
  diff <(sort <<<"$output") <(sort <<'OUT'
scofield he en_US-ryan
amy she en_GB-jenny_dioco
yoda he en_GB-alan
sara she en_US-lessac
sucre he en_US-joe
mahone he en_US-john
sheba she en_US-kristin
whip he en_GB-northern_english_male
maya she en_GB-cori
opemipo she en_US-amy
OUT
  )
}

@test "voices follows loh crew's names: a renamed member gets he and the first male voice" {
  mkdir -p "$WS/api/.larceny"
  printf 'reviewer: Bea\ncoders: Boss, Sheba\n' >"$WS/api/.larceny/config.md"
  run loh_v voices
  [ "$status" -eq 0 ]
  grep -qx 'bea he en_US-ryan' <<<"$output"
  grep -qx 'boss he en_US-ryan' <<<"$output"
  grep -qx 'sheba she en_US-kristin' <<<"$output"
  ! grep -qE '^(amy|scofield|whip) ' <<<"$output"
}

@test "voices <name> <she|he> <voice> keeps one plain line per agent" {
  run loh_v voices Amy she en_US-lessac
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  loh_v voices sucre he en_GB-alan-medium
  loh_v voices amy he en_US-john
  diff "$WS/.loh/voices" <(printf '%s\n' 'sucre he en_GB-alan' 'amy he en_US-john')
  run loh_v voices
  grep -qx 'amy he en_US-john' <<<"$output"
  [ "$(grep -c '^amy ' <<<"$output")" -eq 1 ]
}

@test "voices lists a set name that is not in the crew" {
  loh_v voices guest she en_US-amy
  run loh_v voices
  grep -qx 'guest she en_US-amy' <<<"$output"
}

@test "voices refuses a bad gender, a bad name and an unknown voice, writing nothing" {
  run --separate-stderr loh_v voices amy they en_US-amy
  [ "$status" -eq 2 ]
  run --separate-stderr loh_v voices '../x' she en_US-amy
  [ "$status" -eq 2 ]
  run --separate-stderr loh_v voices amy she en_US-nobody
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"unknown voice: en_US-nobody"* ]]
  run --separate-stderr loh_v voices amy she ../voices/en_US-amy
  [ "$status" -eq 1 ]
  [ ! -e "$WS/.loh/voices" ]
}

@test "voices --installed prints each installed voice with its gender" {
  run loh_v voices --installed
  [ "$status" -eq 0 ]
  diff <(sort <<<"$output") <(sort <<'OUT'
she en_US-amy
she en_GB-jenny_dioco
she en_US-lessac
she en_US-kristin
she en_GB-cori
he en_US-ryan
he en_GB-alan
he en_US-joe
he en_US-john
he en_GB-northern_english_male
OUT
  )
}

@test "voices --installed lists a voice of unknown gender as both, and only what is installed" {
  local d="$BATS_TEST_TMPDIR/two"
  mkdir -p "$d"
  : >"$d/en_US-new-medium.onnx"
  : >"$d/en_US-joe-medium.onnx"
  LOH_VOICES_DIR="$d" run loh_v voices --installed
  [ "$output" = $'he en_US-joe\nshe en_US-new\nhe en_US-new' ]
}

@test "voices with one or two arguments prints usage and exits 2" {
  run --separate-stderr loh_v voices amy
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"Usage: loh voices [<name> <she|he> <voice>]"* ]]
  run --separate-stderr loh_v voices amy she
  [ "$status" -eq 2 ]
}

@test "office-ping gives voice off, and voice on once it is switched on" {
  run loh_v office-ping
  [ "$output" = $'chime on\nvoice off' ]
  loh_v voice on
  run loh_v office-ping
  [ "$output" = $'chime on\nvoice on' ]
}

@test "office-ping gives speaking <name> only while that voice plays" {
  : >"$D/hold"
  loh_v speak sheba hello
  wait_for 5 grep -q '^start|' "$D/play.log"
  run loh_v office-ping
  [ "$output" = $'chime on\nvoice off\nspeaking sheba' ]
  f="${D:?}/hold"
  rm -f "$f"
  wait_for 5 flock -n "$WS/.loh/speak/worker.lock" true
  run loh_v office-ping
  [ "$output" = $'chime on\nvoice off' ]
}

@test "office-ping ignores a speaking file left by a player that died" {
  loh_v speak amy hi
  wait_for 5 grep -q '^end|hi$' "$D/play.log"
  wait_for 5 flock -n "$WS/.loh/speak/worker.lock" true
  echo amy >"$WS/.loh/speaking"
  run loh_v office-ping
  [ "$output" = $'chime on\nvoice off' ]
}

@test "office-ping does not stop a voice from starting while it looks" {
  local i
  for i in $(seq 1 15); do
    loh_v speak amy "n$i"
    loh_v office-ping >/dev/null
  done
  wait_for 15 grep -q '^end|n15$' "$D/play.log"
}

@test "loh help lists the voice commands with their exit codes and error words" {
  run "$REPO_ROOT/bin/loh" help
  [ "$status" -eq 0 ]
  local want
  for want in 'loh listen start' 'loh listen stop' 'loh speak <name> <text' 'loh speak stop' \
    'loh voice [on|off]' 'loh voices [<name> <she|he> <voice>]' no-mic busy nothing-heard no-engine \
    not-listening 'voice on|off' 'speaking <name>' 'Exit 0' 'exit 1' 'exit 2'; do
    [[ "$output" == *"$want"* ]] || { echo "missing: $want"; return 1; }
  done
}
