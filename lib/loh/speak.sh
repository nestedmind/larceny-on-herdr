# shellcheck shell=bash
# loh speak <name> <text...>: queue text to be read in that agent's voice.
# loh speak stop: stop the voice that is playing and empty the queue.
#
# `loh speak` queues and returns at once. Code blocks and inline code are left
# out; links are read by their text. A player, one per workspace, works through
# the queue in arrival order, so only one voice plays at a time: piper makes
# each voice (`loh voices` says which) and streams it to pw-play, which starts
# on the first sentence while the rest is made. While it plays,
# <workspace>/.loh/speaking holds the agent's name.
#
# In <workspace>/.loh/speak/: queue/<number> holds one waiting text (the name
# on the first line); `lock` guards the queue; the player holds `worker.lock`
# while it lives and writes its process group to worker.pid, which is how
# `speak stop` ends it together with piper or pw-play. The player runs in its
# own session, so it outlives the turn or terminal that started it.
set -euo pipefail
# shellcheck source=common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

usage() {
  echo "Usage: loh speak <name> <text...> | loh speak stop" >&2
  exit 2
}

# readable: stdin without fenced and indented code blocks and inline code.
# A fence is a line of three or more ` or ~ (it may be indented or quoted) and
# ends at a line of at least as many of the same, or with the text. An indented
# code block is a 4-space or tab line at the start of the text, or after a blank
# line, a heading or a fence, outside a list.
readable() {
  awk '
    function strip_inline(s,    out, n, run, rest, off, found) {
      out = ""
      while (match(s, /`+/)) {
        out = out substr(s, 1, RSTART - 1)
        n = RLENGTH
        run = substr(s, RSTART, n)
        s = substr(s, RSTART + n)
        rest = s; off = 0; found = 0
        while (match(rest, /`+/)) {
          if (RLENGTH == n) { s = substr(s, off + RSTART + n); found = 1; break }
          off += RSTART + RLENGTH - 1
          rest = substr(rest, RSTART + RLENGTH)
        }
        if (!found) out = out run
      }
      return out s
    }
    function links(s,    out, m) {
      out = ""
      while (match(s, /!?\[[^]]*\]\([^)]*\)/)) {
        m = substr(s, RSTART, RLENGTH)
        out = out substr(s, 1, RSTART - 1)
        s = substr(s, RSTART + RLENGTH)
        sub(/^!?\[/, "", m)
        sub(/\]\([^)]*\)$/, "", m)
        out = out m
      }
      return out s
    }
    # Inline code may run over a line break, so it is cut a paragraph at a time.
    function flush(    n, i, line, part) {
      if (para == "") return
      n = split(links(strip_inline(para)), part, "\n")
      for (i = 1; i <= n; i++) {
        line = part[i]
        sub(/^#+[ \t]+/, "", line)
        gsub(/\*\*/, "", line)
        if (line !~ /^[ \t]*$/) print line
      }
      para = ""
    }
    BEGIN { blank = 1 } # as if a blank line came before the text
    {
      sub(/\r$/, "")
      bare = $0
      sub(/^[ \t>]*/, "", bare)
      if (fence != "") {
        if (index(bare, fence) == 1) {
          tail = bare
          while (substr(tail, 1, 1) == substr(fence, 1, 1)) tail = substr(tail, 2)
          if (tail ~ /^[ \t]*$/) { fence = ""; blank = 1 }
        }
        next
      }
      if (match(bare, /^(```+|~~~+)/)) {
        mark = substr(bare, 1, RLENGTH)
        # ```like this``` on one line is inline code, not a fence.
        if (substr(mark, 1, 1) == "~" || index(substr(bare, RLENGTH + 1), "`") == 0) {
          flush(); fence = mark; blank = 0; next
        }
      }
      if ($0 ~ /^[ \t]*$/) { flush(); blank = 1; next }
      indented = ($0 ~ /^(    |\t)/)
      if (indented && (blank || block) && !list) { block = 1; blank = 0; next }
      block = 0; blank = 0
      # A heading is a paragraph of its own.
      if ($0 ~ /^ ? ? ?#+([ \t]|$)/) { flush(); para = $0; flush(); list = 0; blank = 1; next }
      if ($0 ~ /^[ \t]*([-*+]|[0-9]+[.)])[ \t]/) list = 1
      else if ($0 !~ /^[ \t]/) list = 0
      para = (para == "" ? $0 : para "\n" $0)
    }
    END { flush() }
  '
}

# player_running: true while a player (or its piper or pw-play) is alive. Call
# it only with the queue lock held.
player_running() { ! flock -n "$dir/worker.lock" true; }

# next_item: print the path of the oldest waiting text, or nothing.
next_item() {
  local f
  for f in "$dir"/queue/[0-9]*; do
    [[ -e "$f" ]] && printf '%s\n' "$f"
    return 0
  done
}

# sample_rate <model>: the rate of the voice's audio, from its .onnx.json, else
# piper's usual one.
sample_rate() {
  local rate=""
  [[ ! -f "$1.json" ]] || rate="$(jq -r '.audio.sample_rate // empty' "$1.json" 2>/dev/null)" || rate=""
  [[ "$rate" =~ ^[0-9]+$ ]] || rate=22050
  printf '%s\n' "$rate"
}

# piper_words: set PIPER to the words that run piper. A piper that is a Python
# script (as `uv tool install piper-tts` leaves it) is run by its own Python
# through piper_threads.py, which holds it to LOH_VOICE_THREADS threads
# (default 2); any other piper is run as it is. A piper_threads.py that turns
# out not to work (another Python layout, a later piper) is dropped by `play`.
piper_words() {
  local tool line threads="${LOH_VOICE_THREADS:-2}"
  [[ "$threads" =~ ^[1-9][0-9]*$ ]] || die "LOH_VOICE_THREADS must be a whole number above zero, got: $threads"
  PIPER=(piper)
  tool="$(command -v piper)" || return 0
  { IFS= read -r line <"$tool"; } 2>/dev/null || return 0
  [[ "$line" == '#!'/* ]] || return 0
  line="${line#'#!'}"
  # Its first line names a Python only when the script itself is Python.
  [[ -x "$line" ]] && grep -qE '^(import|from) ' "$tool" 2>/dev/null || return 0
  PIPER=("$line" -I -B "$(dirname "${BASH_SOURCE[0]}")/piper_threads.py" "$threads")
}

# play_stream <name> <text> <rate>: play the raw audio on stdin as it comes. The
# speaking mark goes up with the first of it, so nothing is shown, and the wake
# word is not deafened, while the voice is still loading; with no audio at all,
# nothing is played.
play_stream() {
  local first="$dir/current.first"
  head -c 1 >"$first"
  [[ -s "$first" ]] || return 1
  # What it says, for the wake word: a reply must not stop itself.
  printf '%s\n' "$2" >"$dir/current.txt"
  printf '%s\n' "$1" >"$root/.loh/speaking"
  # After the speaking mark is up, so the office always has one of the two.
  thinking_read "$root" "$1"
  cat "$first" - | pw-play --raw --rate "$3" --channels 1 --format s16 - >/dev/null 2>&1
}

# play: work through the queue. Only the detached player runs this.
play() {
  local item name text model why PIPER
  exec 8>"$dir/lock"
  flock 8
  exec 9>"$dir/worker.lock"
  flock -n 9 || exit 0 # another player is at work
  printf '%s\n' "$$" >"$dir/worker.pid"
  rm -f "$root/.loh/speaking"
  flock -u 8
  piper_words
  while :; do
    flock 8
    item="$(next_item)"
    if [[ -z "$item" ]]; then
      # Give up the player's lock before the queue's: a text queued from now on
      # finds no player and starts one.
      rm -f "$dir/current.first"
      exec 9>&-
      flock -u 8
      return 0
    fi
    { IFS= read -r name && text="$(cat)"; } <"$item" || text=""
    rm -f "$item"
    flock -u 8
    model="$(voice_model "$(voice_of "$root" "$name" | cut -d' ' -f2)")"
    # A voice that cannot be made or played is skipped; the queue goes on.
    printf '%s\n' "$text" | "${PIPER[@]}" -m "$model" --output-raw 2>"$dir/piper.err" 8>&- |
      play_stream "$name" "$text" "$(sample_rate "$model")" 8>&- || true
    # No audio at all from piper_threads.py: plain piper makes this reply and
    # the rest, and the log says why, once. A reply must not be silently lost
    # to the thread limit.
    if [[ ${#PIPER[@]} -gt 1 && ! -s "$dir/current.first" ]]; then
      why="$(tail -n 1 "$dir/piper.err" 2>/dev/null | cut -c1-200)" || why=""
      printf '%s piper_threads.py made no audio (%s); piper runs as it is, with no thread limit\n' \
        "$(date '+%Y-%m-%d %H:%M:%S')" "${why:-no error given}" >>"$dir/log"
      PIPER=(piper)
      printf '%s\n' "$text" | piper -m "$model" --output-raw 2>/dev/null 8>&- |
        play_stream "$name" "$text" "$(sample_rate "$model")" 8>&- || true
    fi
    rm -f "$dir/piper.err"
    rm -f "$root/.loh/speaking" "$dir/current.txt"
    thinking_read "$root" "$name" # still up when there was no audio
  done
}

# stop_all: empty the queue and end the player's process group.
stop_all() {
  local pid
  [[ -d "$dir" ]] || return 0
  need flock
  exec 8>"$dir/lock"
  flock 8
  rm -f "$dir"/queue/*
  if player_running; then
    pid="$(cat "$dir/worker.pid" 2>/dev/null)" || pid=""
    if [[ "$pid" =~ ^[0-9]+$ ]] && ((pid > 1)); then
      kill -TERM -- "-$pid" 2>/dev/null || true
      if ! flock -w 2 "$dir/worker.lock" true; then
        kill -KILL -- "-$pid" 2>/dev/null || true
        flock -w 2 "$dir/worker.lock" true || die "the voice did not stop"
      fi
    fi
  fi
  rm -f "$root/.loh/speaking" "$dir/current.first" "$dir/current.txt"
  # The replies that were waiting to be read never will be.
  local mark
  for mark in "$root"/.loh/thinking/*; do
    [[ ! -f "$mark" ]] || thinking_read "$root" "${mark##*/}"
  done
}

if [[ -n "${LOH_SPEAK_WORKER:-}" ]]; then
  root="$(workspace_root)" || exit 1
  dir="$root/.loh/speak"
  play
  exit 0
fi

if [[ $# -eq 1 && "$1" == stop ]]; then
  root="$(workspace_root)" || exit 1
  dir="$root/.loh/speak"
  stop_all
  exit 0
fi

[[ $# -ge 2 ]] || usage
name="${1,,}"
shift
[[ "$name" =~ ^[a-z0-9][a-z0-9._-]*$ ]] || usage
root="$(workspace_root)" || exit 1
[[ -d "$root/.loh" ]] || die "no .loh folder in $root"
dir="$root/.loh/speak"

text="$(printf '%s\n' "$*" | readable)"
# Nothing to say once the code is gone.
[[ "$text" =~ [[:alnum:]] ]] || {
  thinking_read "$root" "$name"
  exit 0
}

for tool in piper pw-play flock setsid jq; do need "$tool"; done
piper_words # a thread count that cannot be used is refused here, not in the player
model="$(voice_model "$(voice_of "$root" "$name" | cut -d' ' -f2)")"
[[ -f "$model" ]] || die "voice model not found: $model"

mkdir -p "$dir/queue"
exec 8>"$dir/lock"
flock 8
number=0
[[ ! -f "$dir/number" ]] || read -r number <"$dir/number" || true
[[ "$number" =~ ^[0-9]+$ ]] || number=0
number=$((10#$number + 1))
printf '%s\n' "$number" >"$dir/number"
item="$(printf '%012d' "$number")"
printf '%s\n%s\n' "$name" "$text" >"$dir/queue/.$item"
mv -f "$dir/queue/.$item" "$dir/queue/$item"
flock -u 8
exec 8>&-

# A player that is already at work leaves at once; see play. fd 3 is closed so
# a caller waiting on it (bats does) is not held for as long as the voice. The
# player, and so piper and pw-play, runs in the voice class (class_argv).
class_argv voice speak
LOH_WORKSPACE="$root" LOH_SPEAK_WORKER=1 setsid ${CLASS_ARGV[@]+"${CLASS_ARGV[@]}"} bash "${BASH_SOURCE[0]}" \
  </dev/null >/dev/null 2>&1 3>&- &
