#!/usr/bin/env bats
# `loh wake-word`: the lag from the end of speech to the send (#229). The fakes
# are those of wake_word.bats (wake_word_helper.bash); the engine's log says for
# each transcription whether it was a quick look or the final words.

bats_require_minimum_version 1.5.0
load test_helper
load voice_helper
load wake_word_helper

setup() { wake_setup; }
teardown() { wake_teardown; }

# looks: "quick" or "final" for each transcription made, in order.
looks() { cut -d'|' -f3 "$D/transcribe.log" | tr '\n' ' '; }

@test "a short message is sent after 1 s of quiet, though the pause set is longer" {
  heard "Amy, is it merged?"
  plan "say 1 1.5" "quiet 1.2" ran "quiet 3"
  listen_through
  grep -qx 'say|--queue|amy|🎙 Is it merged?|from=' "$D/ran"
  [ "$(sent | wc -l)" -eq 1 ]
}

@test "a short message's final words are written during the pause, once" {
  utterance "Amy, is it merged?"
  [ "$(looks)" = 'final ' ]
}

@test "a longer message still waits for the whole pause" {
  heard "Amy, please look at the build."
  plan "say 1 3" "quiet 2.5" ran "quiet 2"
  listen_through
  ! grep -q '^say|' "$D/ran"
  [ "$(sent)" = 'say|--queue|amy|🎙 Please look at the build.|from=' ]
}

@test "a longer message's final words are written during the pause, and are not written again" {
  heard "Amy, please look at the build."
  plan "say 1 3" "quiet 3.5"
  listen_through
  [ "$(looks)" = 'quick final ' ]
}

@test "speech that goes on after a pause is transcribed again, whole" {
  heard "Amy, first this" "and then that."
  plan "say 1 3" "quiet 1" "say 2 1" "quiet 3.5"
  listen_through
  [ "$(sent)" = 'say|--queue|amy|🎙 First this and then that.|from=' ]
  [ "$(looks)" = 'quick final final ' ]
}

@test "a short message that trails off waits for the whole pause" {
  local trail
  for trail in "..." "…" "," " -"; do
    : >"$D/calls.log"
    heard "Amy, can you$trail" "check it."
    plan "say 1 1.5" "quiet 1.5" "say 2 1" "quiet 3.5"
    listen_through
    [ "$(sent | wc -l)" -eq 1 ] || { echo "cut at $trail"; sent; return 1; }
    [[ "$(sent)" == *"check it."* ]]
  done
}

@test "a listener that is behind writes nothing ahead for pauses already over" {
  echo 1 >"$D/slow"
  heard "Amy, one" "two" "three."
  plan "say 1 3" "quiet 1" "say 2 1" "quiet 1" "say 3 1" "quiet 3.5"
  listen_through
  [ "$(sent)" = 'say|--queue|amy|🎙 One two three.|from=' ]
  [ "$(looks)" = 'quick final ' ]
}

# Whisper's encoder costs the same for 2 s of speech as for 30, unless it is
# given only as much of its window as the audio needs. The real wake_engine.py
# over stand-ins for numpy and faster-whisper, which say how many mel frames
# (100 a second) reached the encoder for each length of audio.
@test "the encoder is given a window that fits the audio: 5 s more than it, 10 s at least (15 s for the final words), 30 s at most" {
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
class Features:
    def __getitem__(self, key):
        assert key[0] is Ellipsis
        return key[1].stop


class WhisperModel:
    def __init__(self, name, **how):
        self.name = name

    def encode(self, features):
        print(self.name, features)

    def transcribe(self, audio, **how):
        self.encode(Features())  # as faster-whisper does for each 30 s piece
        return [], None
PY
  cat >"$s/faster_whisper/vad.py" <<'PY'
class get_vad_model:
    session = None
PY
  run env PYTHONPATH="$s" PYTHONDONTWRITEBYTECODE=1 python3 - "$REPO_ROOT/lib/loh/wake_engine.py" <<'PY'
import importlib.util, sys

spec = importlib.util.spec_from_file_location("wake_engine", sys.argv[1])
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
engine = module.Engine()
for seconds, final in ((2, False), (8, False), (2, True), (10, True), (12, True), (12.005, True), (25, True), (28, True), (45, True)):
    engine.transcribe(bytes(int(seconds * 16000) * 2), "Amy", final)
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  diff <(printf '%s\n' "$output") <(printf '%s\n' 'base.en 1000' 'base.en 1300' 'small.en 1500' 'small.en 1500' \
    'small.en 1700' 'small.en 1702' 'small.en 3000' 'small.en 3000' 'small.en 3000')
}

@test "a name with nothing but filler, or nothing at all, waits for the whole pause" {
  local said
  for said in "Amy, um." "Amy."; do
    : >"$D/calls.log"
    heard "$said" "check it."
    plan "say 1 1.5" "quiet 1.5" "say 2 1" "quiet 3.5"
    listen_through
    [ "$(sent | wc -l)" -eq 1 ] || { echo "cut at $said"; sent; return 1; }
    [[ "$(sent)" == *"heck it."* ]]
  done
}

# The load report (#232) reads these lines. None of them holds what was said.
@test "each transcription logs its audio, how long it took and how far behind the listener was" {
  utterance "Amy, is it merged?"
  local line='transcribed ([0-9]+\.[0-9]) s of audio \((quick|final)\) in ([0-9]+\.[0-9]{2}) s, lag ([0-9]+\.[0-9]{2}) s$'
  [ "$(grep -c ' s of audio ' <<<"$output")" -eq 1 ] || { echo "$output"; return 1; }
  [[ "$(grep ' s of audio ' <<<"$output")" =~ $line ]]
  # 1.5 s said, with the half second kept from before it and the pause it was written in.
  [ "${BASH_REMATCH[2]}" = final ]
  awk -v s="${BASH_REMATCH[1]}" 'BEGIN { exit !(s >= 1.5 && s <= 2.6) }'
  [[ "$output" != *"merged"* ]]
}

@test "a listener held on one frame says how far behind it is, and when it has caught up" {
  echo 2.5 >"$D/slow"
  utterance "Amy, is it merged?"
  local behind='behind: lag ([0-9]+\.[0-9]) s, ([0-9]+) frames waiting, ([0-9]+\.[0-9]) s on one frame$'
  [[ "$(grep ' behind: ' <<<"$output" | head -n 1)" =~ $behind ]] || { echo "$output"; return 1; }
  awk -v lag="${BASH_REMATCH[1]}" -v held="${BASH_REMATCH[3]}" 'BEGIN { exit !(lag >= 1 && held >= 1) }'
  grep -Eq ' caught up: behind for [0-9]+\.[0-9] s, lag at most [0-9]+\.[0-9] s$' <<<"$output"
}

@test "a listener that keeps up says nothing of being behind" {
  utterance "Amy, is it merged?"
  [[ "$output" != *"behind"* && "$output" != *"caught up"* ]]
}
