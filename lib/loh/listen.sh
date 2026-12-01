# shellcheck shell=bash
# loh listen start|stop: record from the microphone, then turn it into text.
# Everything runs on this machine.
#
# `start` records with pw-record and returns at once; the recording stops by
# itself after 60 s. `stop` ends it, if it has not ended, transcribes it with
# whisper-ctranslate2 (small.en, int8, on the CPU, no network), prints the text
# and deletes the audio. `stop` after the 60 s still gives the text.
# On failure each exits 1 with one word on stderr:
#   start  no-mic (no pw-record, no default audio source, or pw-record ended at
#          once), busy (a recording is running)
#   stop   not-listening (nothing was started, or it was already collected),
#          nothing-heard (no text), no-engine (no whisper-ctranslate2)
#
# In <workspace>/.loh/listen/: rec.wav is the audio; rec.pid is the recorder's
# process group; the recorder holds rec.lock while it runs.
# LOH_LISTEN_MAX (seconds, default 60) and LOH_LISTEN_GRACE (how long `start`
# watches for pw-record to end at once, default 0.3) are used by tests.
set -euo pipefail
# shellcheck source=common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

usage() {
  echo "Usage: loh listen start|stop" >&2
  exit 2
}

# fail <word>: one of the words the office reads.
fail() {
  printf '%s\n' "$1" >&2
  exit 1
}

# recording: true while the recorder is alive.
recording() { ! flock -n "$dir/rec.lock" true; }

start() {
  local pid
  command -v pw-record >/dev/null 2>&1 || fail no-mic
  # With no source pw-record just waits and records nothing, so ask first.
  if command -v wpctl >/dev/null 2>&1; then
    wpctl inspect @DEFAULT_AUDIO_SOURCE@ >/dev/null 2>&1 || fail no-mic
  fi
  need setsid
  need timeout
  mkdir -p "$dir"
  exec 8>"$dir/lock"
  flock 8
  ! recording || fail busy
  # A recording that ended by itself and was never collected is dropped.
  rm -f "$dir/rec.wav" "$dir/rec.pid"
  # The lock is taken here and handed down, so the recorder counts as running
  # from the start, however slow a loaded machine is to get it going.
  exec 7>"$dir/rec.lock"
  flock -n 7 || fail busy
  setsid timeout -k 2 "${LOH_LISTEN_MAX:-60}" \
    pw-record --rate 16000 --channels 1 "$dir/rec.wav" \
    </dev/null >/dev/null 2>&1 3>&- 8>&- &
  pid=$!
  exec 7>&-
  printf '%s\n' "$pid" >"$dir/rec.pid"
  sleep "${LOH_LISTEN_GRACE:-0.3}"
  if ! recording; then
    rm -f "$dir/rec.wav" "$dir/rec.pid"
    fail no-mic
  fi
}

# end_recorder: stop the recorder, if it still runs, and wait until it is gone,
# so the audio file is complete.
end_recorder() {
  local pid
  recording || return 0
  pid="$(cat "$dir/rec.pid" 2>/dev/null)" || pid=""
  [[ "$pid" =~ ^[1-9][0-9]*$ && "$pid" != 1 ]] || die "cannot find the recorder"
  kill -TERM -- "-$pid" 2>/dev/null || true
  if ! flock -w 5 "$dir/rec.lock" true; then
    kill -KILL -- "-$pid" 2>/dev/null || true
    flock -w 2 "$dir/rec.lock" true || die "the recording did not stop"
  fi
}

# take is this run's own folder; the audio is deleted with it however it ends.
take=""
cleanup() { [[ -z "$take" ]] || rm -rf "${take:?}"; }

stop() {
  local text f
  [[ -f "$dir/rec.pid" ]] || fail not-listening
  need flock
  exec 8>"$dir/lock"
  flock 8
  [[ -f "$dir/rec.pid" ]] || fail not-listening
  end_recorder
  trap cleanup EXIT
  take="$(mktemp -d "$dir/take.XXXXXX")"
  [[ ! -f "$dir/rec.wav" ]] || mv "$dir/rec.wav" "$take/audio.wav"
  rm -f "$dir/rec.pid"
  # A new recording may start while this one is being transcribed.
  exec 8>&-

  command -v whisper-ctranslate2 >/dev/null 2>&1 || fail no-engine
  [[ -s "$take/audio.wav" ]] || fail nothing-heard
  # The voice-activity filter keeps silence from being heard as words.
  whisper-ctranslate2 --model small.en --compute_type int8 --device cpu \
    --language en --local_files_only True --vad_filter True --verbose False \
    --output_format txt --output_dir "$take" "$take/audio.wav" >/dev/null 2>&1 ||
    die "whisper-ctranslate2 failed"
  text=""
  for f in "$take"/*.txt; do
    [[ ! -f "$f" ]] || text="$(tr '\r\n\t' '   ' <"$f" | tr -s ' ' | sed -e 's/^ //' -e 's/ $//')"
  done
  [[ -n "$text" ]] || fail nothing-heard
  printf '%s\n' "$text"
}

[[ $# -eq 1 ]] || usage
case "$1" in
  start | stop)
    root="$(workspace_root)" || exit 1
    [[ -d "$root/.loh" ]] || die "no .loh folder in $root"
    dir="$root/.loh/listen"
    # The recorder gets an absolute path whatever folder loh runs in.
    [[ "$dir" == /* ]] || dir="$PWD/$dir"
    if [[ "$1" == start ]]; then
      need flock
      start
    else
      stop
    fi
    ;;
  *) usage ;;
esac
