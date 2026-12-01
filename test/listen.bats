#!/usr/bin/env bats
# `loh listen start|stop`: record with pw-record, transcribe with whisper-ctranslate2.

bats_require_minimum_version 1.5.0
load test_helper
load voice_helper

setup() { voice_setup listen.sh; }
teardown() { voice_teardown; }

recording() { ! flock -n "$WS/.loh/listen/rec.lock" true; }
no_audio() { [ -z "$(find "$WS/.loh" -name '*.wav')" ]; }

@test "listen start records to a file under .loh/ and prints nothing" {
  run --separate-stderr loh_v listen start
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ -z "$stderr" ]
  recording
  [ -f "$WS/.loh/listen/rec.wav" ]
  grep -q "$WS/.loh/listen/rec.wav" "$D/record.log"
}

@test "listen stop prints the text, ends the recording and deletes the audio" {
  printf 'Hello Amy.\nHow are you?\n' >"$D/transcript"
  loh_v listen start
  run --separate-stderr loh_v listen stop
  [ "$status" -eq 0 ]
  [ "$output" = "Hello Amy. How are you?" ]
  [ -z "$stderr" ]
  ! recording
  no_audio
}

@test "listen stop runs whisper-ctranslate2 with small.en, int8, on the CPU, without the network" {
  echo hi >"$D/transcript"
  loh_v listen start
  loh_v listen stop
  grep -q -- '--model small.en' "$D/whisper.log"
  grep -q -- '--compute_type int8' "$D/whisper.log"
  grep -q -- '--device cpu' "$D/whisper.log"
  grep -q -- '--local_files_only True' "$D/whisper.log"
}

@test "listen start while recording says busy and leaves the recording running" {
  loh_v listen start
  run --separate-stderr loh_v listen start
  [ "$status" -ne 0 ]
  [ "$stderr" = busy ]
  recording
  [ "$(wc -l <"$D/record.log")" -eq 1 ]
}

@test "listen start with no pw-record says no-mic" {
  drop_fake pw-record
  run --separate-stderr loh_v listen start
  [ "$status" -ne 0 ]
  [ "$stderr" = no-mic ]
}

@test "listen start with no default audio source says no-mic and records nothing" {
  : >"$D/no-source"
  run --separate-stderr loh_v listen start
  [ "$status" -ne 0 ]
  [ "$stderr" = no-mic ]
  [ ! -e "$D/record.log" ]
}

@test "listen start when pw-record ends at once says no-mic, and nothing is left listening" {
  : >"$D/record-fails"
  run --separate-stderr loh_v listen start
  [ "$status" -ne 0 ]
  [ "$stderr" = no-mic ]
  run --separate-stderr loh_v listen stop
  [ "$stderr" = not-listening ]
}

@test "a recorder that is slow to get going on a loaded machine is not called no-mic" {
  # The recorder's lock is taken later than the grace period.
  local real
  real="$(type -P flock)"
  drop_fake flock
  fake flock <<SH
[[ "\$*" != "-n 7" ]] || sleep 0.8
exec "$real" "\$@"
SH
  run --separate-stderr loh_v listen start
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  sleep 1
  recording
  echo hi >"$D/transcript"
  run loh_v listen stop
  [ "$output" = hi ]
}

@test "listen stop with nothing recording says not-listening" {
  run --separate-stderr loh_v listen stop
  [ "$status" -ne 0 ]
  [ -z "$output" ]
  [ "$stderr" = not-listening ]
}

@test "listen stop with an empty transcript says nothing-heard and deletes the audio" {
  printf '  \n\n' >"$D/transcript"
  loh_v listen start
  run --separate-stderr loh_v listen stop
  [ "$status" -ne 0 ]
  [ -z "$output" ]
  [ "$stderr" = nothing-heard ]
  no_audio
}

@test "listen stop without whisper-ctranslate2 says no-engine, ends the recording and deletes the audio" {
  loh_v listen start
  drop_fake whisper-ctranslate2
  run --separate-stderr loh_v listen stop
  [ "$status" -ne 0 ]
  [ "$stderr" = no-engine ]
  ! recording
  no_audio
}

@test "listen stop when whisper-ctranslate2 fails gives one line and deletes the audio" {
  : >"$D/whisper-fails"
  loh_v listen start
  run --separate-stderr loh_v listen stop
  [ "$status" -ne 0 ]
  [ "$stderr" = "loh: whisper-ctranslate2 failed" ]
  no_audio
}

@test "the recording stops by itself at the limit, and stop still gives its text" {
  echo 'long talk' >"$D/transcript"
  LOH_LISTEN_MAX=1 loh_v listen start
  wait_for 5 flock -n "$WS/.loh/listen/rec.lock" true
  run loh_v listen stop
  [ "$status" -eq 0 ]
  [ "$output" = "long talk" ]
}

@test "the recording limit is 60 s" {
  fake timeout <<'SH'
printf '%s\n' "$*" >>"$D/timeout.log"
while [[ "$1" != pw-record ]]; do shift; done
exec "$@"
SH
  loh_v listen start
  grep -qE '(^| )60 pw-record ' "$D/timeout.log"
}

@test "after a recording stopped by itself, start records anew" {
  LOH_LISTEN_MAX=1 loh_v listen start
  wait_for 5 flock -n "$WS/.loh/listen/rec.lock" true
  run loh_v listen start
  [ "$status" -eq 0 ]
  recording
}

@test "listen with no or another argument prints usage and exits 2" {
  run --separate-stderr loh_v listen
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"Usage: loh listen start|stop"* ]]
  run --separate-stderr loh_v listen start now
  [ "$status" -eq 2 ]
}
