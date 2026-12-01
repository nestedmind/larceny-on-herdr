# shellcheck shell=bash
# loh wake-word on|off|status: talk to an agent by voice, with no window open.
# Matt says "<name>, <message>"; wake_word.py has what happens then. It is off
# until it is switched on. Everything runs on this machine. (This is not
# `loh wake`, which the coordinator waits on.)
#
#   on      save "on" and start the listener; returns once it is listening.
#           On failure exits 1 with one word on stderr, and the setting stays as
#           it was: no-mic, no-engine (no whisper-ctranslate2, or it or its
#           small.en model does not load)
#   off     save "off" and end the listener
#   status  print on, off, or "on (not listening)" when it is on and no
#           listener runs, then "pause <seconds> s"
#   pause <seconds>
#           the silence that ends a message, 1 to 6 (default 3), saved in
#           .loh/wake-pause; read when the next message starts. Else exit 2
# Two more, used by loh itself:
#   resume  start the listener again if the setting is on, without waiting for
#           it (`loh up` and `loh watch`, after a restart)
#   pause   end the listener and leave the setting (`loh down --all`)
#
# The setting is <workspace>/.loh/wake-word ("on" or "off"). There is one
# listener per workspace, in its own session like the `loh speak` player, so it
# outlives the turn or terminal that started it. In <workspace>/.loh/wake/:
# `lock` guards starting and ending it; the listener holds `worker.lock` while
# it lives and worker.pid is its process group; `ready` is there once it
# listens; `why` is the word a failed start gave; `log` is what it did (never
# what was said).
#
# LOH_WAKE_PYTHON (the Python to run it with), LOH_WAKE_ENGINE (another engine
# file) and LOH_WAKE_START_WAIT (seconds `on` waits, default 40) are used by
# tests.
set -euo pipefail
# shellcheck source=common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

usage() {
  echo "Usage: loh wake-word on|off|status|pause <seconds>" >&2
  exit 2
}

# fail <word>: one of the words the office reads.
fail() {
  printf '%s\n' "$1" >&2
  exit 1
}

# engine_python: the Python that whisper-ctranslate2 is installed in, which has
# the voice detector and Whisper, or nothing.
engine_python() {
  local tool line
  if [[ -n "${LOH_WAKE_PYTHON:-}" ]]; then
    printf '%s\n' "$LOH_WAKE_PYTHON"
    return 0
  fi
  tool="$(command -v whisper-ctranslate2)" || return 1
  IFS= read -r line <"$tool" || return 1
  [[ "$line" == '#!'* ]] || return 1
  line="${line#'#!'}"
  [[ -x "$line" ]] || return 1
  printf '%s\n' "$line"
}

save() {
  local tmp="$root/.loh/wake-word.tmp.$$"
  printf '%s\n' "$1" >"$tmp"
  mv -f "$tmp" "$root/.loh/wake-word"
}

# check_tools: fail with the office's word when the listener cannot work.
check_tools() {
  command -v pw-record >/dev/null 2>&1 || fail no-mic
  # With no source pw-record just waits and records nothing, so ask first.
  if command -v wpctl >/dev/null 2>&1; then
    wpctl inspect @DEFAULT_AUDIO_SOURCE@ >/dev/null 2>&1 || fail no-mic
  fi
  engine_python >/dev/null || fail no-engine
  need jq
  need setsid
}

# lock: one start or end at a time.
lock() {
  need flock
  mkdir -p "$dir"
  exec 8>"$dir/lock"
  flock 8
}

# launch: start the listener, unless one runs. Call it with the lock held.
launch() {
  wake_running "$root" && return 0
  rm -f "$dir/ready" "$dir/why"
  # The lock is taken here and handed down, so the listener counts as running
  # from the start, however slow a loaded machine is to get it going.
  # A look at the lock (wake_running) holds it for an instant, so wait for it.
  exec 7>"$dir/worker.lock"
  flock -w 2 7 || die "cannot take the listener's lock"
  LOH_WORKSPACE="$root" LOH_WAKE_WORKER=1 setsid bash "${BASH_SOURCE[0]}" \
    </dev/null >"$dir/log" 2>&1 3>&- 8>&- &
  printf '%s\n' "$!" >"$dir/worker.pid"
  exec 7>&-
}

# end_listener: end the listener's process group. Call it with the lock held.
end_listener() {
  local pid
  if wake_running "$root"; then
    pid="$(cat "$dir/worker.pid" 2>/dev/null)" || pid=""
    [[ "$pid" =~ ^[1-9][0-9]*$ && "$pid" != 1 ]] || die "cannot find the listener"
    kill -TERM -- "-$pid" 2>/dev/null || true
    if ! flock -w 5 "$dir/worker.lock" true; then
      kill -KILL -- "-$pid" 2>/dev/null || true
      flock -w 2 "$dir/worker.lock" true || die "the listener did not stop"
    fi
  fi
  # A listener that was ended mid-message leaves its mark.
  rm -f "$dir/ready" "$root/.loh/listening"
}

on() {
  local before word wait="${LOH_WAKE_START_WAIT:-40}" end
  check_tools
  manifest_load
  lock
  before="$(wake_setting "$root")"
  save on
  launch
  end=$((SECONDS + wait))
  until [[ -e "$dir/ready" ]]; do
    if ! wake_running "$root" || ((SECONDS >= end)); then
      word="$(cat "$dir/why" 2>/dev/null)" || word=""
      end_listener
      save "$before"
      [[ -z "$word" ]] || fail "$word"
      die "the listener did not start; see $dir/log"
    fi
    sleep 0.1
  done
}

# The listener itself: only the detached process runs this.
worker() {
  local python
  printf '%s\n' "$$" >"$dir/worker.pid"
  manifest_load
  python="$(engine_python)" || {
    printf 'no-engine\n' >"$dir/why"
    exit 1
  }
  # What it sends is Matt's. From inside a herdr terminal hc would mark it as
  # that terminal's, so the listener forgets which one started it.
  unset HC_TERMINAL_ID LOH_WAKE_WORKER
  export LOH_WORKSPACE="$root" LOH_WAKE_CREW="$WS_NAME" LOH_BIN="$LOH_ROOT/bin/loh"
  # -I -B: nothing is imported from the folder it runs in, and no __pycache__.
  exec "$python" -I -B "$(dirname "${BASH_SOURCE[0]}")/wake_word.py"
}

root="$(workspace_root)" || exit 1
dir="$root/.loh/wake"
# The listener gets absolute paths whatever folder loh runs in.
if [[ "$root" != /* ]]; then
  root="$PWD/$root"
  dir="$root/.loh/wake"
fi

if [[ -n "${LOH_WAKE_WORKER:-}" ]]; then
  worker
fi

[[ $# -ge 1 ]] || usage
if [[ $# -eq 2 && "$1" == pause ]]; then
  # pause <seconds>: how long a silence ends a message, 1 to 6.
  if ! [[ "$2" =~ ^[0-9]+(\.[0-9]+)?$ ]] || ! awk -v s="$2" 'BEGIN { exit !(s >= 1 && s <= 6) }'; then
    echo "Usage: loh wake-word pause <seconds from 1 to 6>" >&2
    exit 2
  fi
  [[ -d "$root/.loh" ]] || die "no .loh folder in $root"
  tmp="$root/.loh/wake-pause.tmp.$$"
  printf '%s\n' "$2" >"$tmp"
  mv -f "$tmp" "$root/.loh/wake-pause"
  exit 0
fi
[[ $# -eq 1 ]] || usage
case "$1" in
  on | off | resume | pause) [[ -d "$root/.loh" ]] || die "no .loh folder in $root" ;;
esac
case "$1" in
  on) on ;;
  off)
    lock
    save off
    end_listener
    ;;
  status)
    if [[ "$(wake_state "$root")" == down ]]; then
      echo "on (not listening)"
    else
      wake_setting "$root"
    fi
    seconds=3
    if [[ -f "$root/.loh/wake-pause" ]]; then
      read -r seconds <"$root/.loh/wake-pause" || seconds=3
    fi
    echo "pause $seconds s"
    ;;
  resume)
    [[ "$(wake_setting "$root")" == on ]] || exit 0
    check_tools
    manifest_load
    lock
    launch
    ;;
  pause)
    [[ -d "$dir" ]] || exit 0
    lock
    end_listener
    ;;
  *) usage ;;
esac
