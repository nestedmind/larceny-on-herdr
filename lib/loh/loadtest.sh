# shellcheck shell=bash
# loh loadtest [--suites <n>] [--workers <n>] [--talk <seconds>] [--keep <folder>]
# loh loadtest report <folder>
#
# Loads this machine the way a busy afternoon does, for about a minute and a
# half, and reports what that did to the work that has deadlines: the office's
# render, a message said to an agent, and the listener. It exits 0 when every
# target was met, 1 when one was missed or could not be measured.
#
# What runs, in this order:
#   - a listener of its own (`loh wake-word on` in a scratch workspace), whose
#     microphone is loadtest/mic.py and whose crew is one agent, amy
#   - <suites> stand-ins for test suites (default 2), each of <workers>
#     processes that only use the CPU (default 8), until the end. They are
#     batch work, started as a coder is (class_argv in common.sh)
#   - `herdr-app check` on a probe copy of the office every 2 seconds
#     (loadtest/probe/main.js says what it times), until the end, on an X
#     display of its own (Xvfb), never on the desktop
#   - "Amy, <a message>" into the microphone
#   - a reply read aloud by `loh speak`, once the message was sent
#   - <seconds> of other people talking (default 60), while that conversation
#     is still open
#   - "Thanks, bye.", which closes a conversation that hears it
#
# Nothing is played aloud, no agent is sent anything and the workspace it is
# run from is only read: the speakers, the microphone and hc are stand-ins in
# the scratch workspace, and everything else is loh as it is installed. The
# voices are piper's, made before the load starts.
#
# The report has, with its target after each line that has one:
#   - the render of the probe, and of an open office if one reported its own
#     counts during the run (`loh office-ping --renders`)
#   - how long after the end of speech the message was sent
#   - how far behind the microphone the listener fell, and the longest it was
#     held on one frame
#   - whether the closing word closed the conversation, and how much of the
#     other people's talk was sent
#   - CPU and memory pressure (the share of the time something waited): of the
#     machine, of the crew's cgroup (where the suites ran) and of herdr-app's
#   - memory available, swap used and pages swapped in during the run
#   - the cores' clock speed before the load and at its end, and the hottest
#     sensor: a laptop that is hot or short of power slows every core down as
#     more of them work, and that alone can put a render over its limit
#
# --keep <folder> keeps the run's files there (logs and counts, no audio);
# `loh loadtest report <folder>` prints the report of a kept run again.
#
# For tests: LOH_LOADTEST_AUDIO (a folder with message.raw, talk.raw and
# bye.raw at 16 kHz, in place of piper), LOH_LOADTEST_SETTLE (seconds of load
# before the message, default 5) and LOH_LOADTEST_AFTER (seconds given to the
# closing word, default 15).
set -euo pipefail
# shellcheck source=common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

usage() {
  echo "Usage: loh loadtest [--suites <n>] [--workers <n>] [--talk <seconds>] [--keep <folder>]" >&2
  echo "       loh loadtest report <folder>" >&2
  exit 2
}

here="$(dirname "${BASH_SOURCE[0]}")/loadtest"

# A short message (under 2.2 s said): the listener ends one after 1 s of quiet,
# so the target of 1.5 s leaves it half a second. A longer one waits for the
# whole pause Matt has set, 3 s unless he changed it.
MESSAGE="Amy, is the build green?"
REPLY="The build is green. All of the tests passed on the last commit, and nothing is waiting for review. I will tell you when that changes."
# Other people, near the microphone. No crew name, no stop and no goodbye in it.
TALK=(
  "So we took the early train on Saturday, and it was already full when it came in. We stood as far as the river, and then half the carriage got off at once."
  "That happens every time there is a market on. Last month we waited forty minutes for a table, and when we sat down they had run out of the soup."
  "The soup is the only reason to go there. I would rather cook at home. We made the lentil one again on Sunday, with more lemon in it, and it was better than the first time."
  "You should write that down before you forget what you changed. I never remember whether it was one spoon of cumin or two, and then it tastes different every week."
)

# --- the report --------------------------------------------------------------

# value <file>: its first line, or nothing.
value() {
  local v=""
  if [[ -f "$1" ]]; then read -r v <"$1" || true; fi
  printf '%s\n' "$v"
}

# share <before file> <after file> <seconds>: the percentage of that time in
# which something waited, from the `some` totals (microseconds) of two pressure
# files. Nothing when either cannot be read.
share() {
  local a b
  a="$(sed -n 's/^some .*total=\([0-9]*\)$/\1/p' "$1" 2>/dev/null)" || a=""
  b="$(sed -n 's/^some .*total=\([0-9]*\)$/\1/p' "$2" 2>/dev/null)" || b=""
  [[ "$a" =~ ^[0-9]+$ && "$b" =~ ^[0-9]+$ ]] || return 0
  awk -v a="$a" -v b="$b" -v s="$3" 'BEGIN { if (s > 0 && b >= a) printf "%.1f\n", (b - a) / s / 10000 }'
}

# spread: "<ms> <renders>" lines on stdin to "<renders> <median> <99th> <longest>".
spread() {
  sort -n | awk '
    { ms[NR] = $1; count[NR] = $2; n += $2 }
    function at(rank,    i, seen) { for (i = 1; i <= NR; i++) { seen += count[i]; if (seen >= rank) return ms[i] } return ms[NR] }
    function up(x) { return x == int(x) ? x : int(x) + 1 }
    END { if (n) print n, at(up(n / 2)), at(up(n * 0.99)), ms[NR] }'
}

# over <a> <b>: true when a >= b, as numbers.
over() { awk -v a="$1" -v b="$2" 'BEGIN { exit !(a + 0 >= b + 0) }'; }

# part <value> <what follows it> <name>: one figure of a pressure line.
part() {
  if [[ -n "$1" ]]; then printf '%s%% %s' "$1" "$2"; else printf '%s not measured' "$3"; fi
}

# ms_or_more <ms>: a time of the open office's count, whose last step is "100 or more".
ms_or_more() {
  if (($1 >= 100)); then printf '100 ms or more'; else printf '%s ms' "$1"; fi
}

# plural <n> <word>: "1 suite", "2 suites".
plural() {
  if [[ "$1" == 1 ]]; then printf '1 %s' "$2"; else printf '%s %ss' "$1" "$2"; fi
}

# log_time <a line of the listener's log>: its time in seconds since 1970.
log_time() { date -d "${1:0:19}" +%s 2>/dev/null || true; }

# report <folder>: print the report of that run; fails when a target was missed
# or could not be measured.
report() {
  local r="$1" missed=()
  [[ -f "$r/meta" && -f "$r/before/time" && -f "$r/after/time" ]] || die "not a load test's folder: $r"
  local suites workers talk profile batch began ended took
  suites="$(sed -n 's/^suites=//p' "$r/meta")"
  workers="$(sed -n 's/^workers=//p' "$r/meta")"
  talk="$(sed -n 's/^talk=//p' "$r/meta")"
  profile="$(sed -n 's/^profile=//p' "$r/meta")"
  batch="$(sed -n 's/^batch=//p' "$r/meta")"
  began="$(value "$r/before/time")"
  ended="$(value "$r/after/time")"
  took="$(awk -v a="$began" -v b="$ended" 'BEGIN { printf "%.0f\n", b - a }')"
  printf 'Load test: %s of %s, %s s of background talk, %s s in all\n' \
    "$(plural "$suites" suite)" "$(plural "$workers" worker)" "$talk" "$took"
  printf 'Power profile: %s. Load average: %s before, %s after\n' \
    "${profile:-unknown}" "$(value "$r/before/load")" "$(value "$r/after/load")"
  case "$batch" in
    "") ;; # a run from before the classes
    off) echo "Batch work: no cap (the resource classes are off)" ;;
    *) echo "Batch work: capped at $batch" ;;
  esac
  if [[ -s "$r/before/mhz" && -s "$r/after/mhz" ]]; then
    printf 'CPU clock: %s MHz before the load, %s MHz at its end' "$(value "$r/before/mhz")" "$(value "$r/after/mhz")"
    [[ ! -s "$r/after/temp" ]] || printf '. Hottest sensor: %s °C at its end' "$(value "$r/after/temp")"
    echo
  fi
  echo

  # The probe's renders: a line a run, "<time> <ms>|interrupted|failed".
  local stats n median top longest cut failed line ok
  if [[ -s "$r/probe.log" ]]; then
    stats="$(awk '$2 ~ /^[0-9]+$/ { print $2, 1 }' "$r/probe.log" | spread)"
    cut="$(grep -c ' interrupted$' "$r/probe.log" || true)"
    failed="$(grep -c ' failed$' "$r/probe.log" || true)"
    read -r n median top longest <<<"${stats:-0 0 0 0}"
    line="Office render (probe, $((n + cut)) runs): median $median ms, 99th $top ms, longest $longest ms, cut off $cut"
    ((n > 0)) || line="Office render (probe, $cut runs): none finished, cut off $cut"
    [[ "$failed" == 0 ]] || line+=", $(plural "$failed" run) failed"
    printf '%s\n' "$line"
    ok=met
    if ((cut > 0 || n == 0)) || over "$top" 50; then
      ok=MISSED
      missed+=("office render (probe)")
    fi
    printf '  target: none cut off, 99th under 50 ms: %s\n' "$ok"
  else
    line="herdr-app check did not run"
    [[ ! -s "$r/probe.why" ]] || IFS= read -r line <"$r/probe.why"
    echo "Office render (probe): not measured ($line)"
    missed+=("office render (probe, not measured)")
  fi

  # The open office's own counts, "<written> <since> <renders> <cut> <slow>
  # <longest> <ms>:<renders>,...", before and after. They count when both are
  # of the same office (since) and the second was written during the run.
  local b_since b_n b_cut b_slow b_times a_at a_since a_n a_cut a_slow a_times
  [[ ! -f "$r/before/office-renders" ]] || read -r _ b_since b_n b_cut b_slow _ b_times <"$r/before/office-renders" || true
  [[ ! -f "$r/after/office-renders" ]] || read -r a_at a_since a_n a_cut a_slow _ a_times <"$r/after/office-renders" || true
  if [[ -n "${a_since:-}" && "${a_since:-}" == "${b_since:-}" ]] && over "${a_at:-0}" "$began" && ((a_n > b_n)); then
    stats="$(awk -v a="$a_times" -v b="$b_times" 'BEGIN {
      n = split(b, x, ","); for (i = 1; i <= n; i++) { split(x[i], p, ":"); was[p[1]] = p[2] }
      n = split(a, x, ","); for (i = 1; i <= n; i++) { split(x[i], p, ":"); if (p[2] - was[p[1]] > 0) print p[1], p[2] - was[p[1]] } }' | spread)"
    read -r n median top longest <<<"${stats:-0 0 0 0}"
    cut=$((a_cut - b_cut))
    printf 'Office render (open office, %s renders): median %s, 99th %s, longest %s, %s slow, cut off %s\n' \
      "$n" "$(ms_or_more "$median")" "$(ms_or_more "$top")" "$(ms_or_more "$longest")" "$((a_slow - b_slow))" "$cut"
    ok=met
    if ((cut > 0)) || over "$top" 50; then
      ok=MISSED
      missed+=("office render (open office)")
    fi
    printf '  target: none cut off, 99th under 50 ms: %s\n' "$ok"
  else
    echo "Office render (open office): not measured (no open office reported its renders during the run)"
  fi

  # The message: the first one sent, from the listener's line of its times.
  local log="$r/listener.log" timing="" lag sent=0
  [[ -f "$log" ]] || : >"$log"
  timing="$(grep -m 1 -E 'timing ms: .*speech end [0-9]+, .*, sent [0-9]+$' "$log" || true)"
  if [[ -n "$timing" ]]; then
    lag="$(sed -E 's/.*speech end ([0-9]+), .*, sent ([0-9]+)$/\1 \2/' <<<"$timing" | awk '{ printf "%.2f\n", ($2 - $1) / 1000 }')"
    printf 'Spoken message: sent %s s after the end of speech\n' "$lag"
    ok=met
    if ! over 1.5 "$lag"; then
      ok=MISSED
      missed+=("spoken message")
    fi
    printf '  target: within 1.5 s: %s\n' "$ok"
    sent="$(grep -c ' sent to ' "$log" || true)"
  else
    echo "Spoken message: not sent"
    missed+=("spoken message")
  fi

  # The listener: the worst of what its log says of its lag, and of the time
  # one frame held it (a transcription, mostly).
  local behind held
  behind="$(sed -n -E 's/.* (lag|lag at most) ([0-9.]+) s.*/\2/p' "$log" | sort -n | tail -n 1)"
  held="$({
    sed -n -E 's/.* transcribed .* in ([0-9.]+) s, lag .*/\1/p' "$log"
    sed -n -E 's/.* behind: .* ([0-9.]+) s on one frame$/\1/p' "$log"
  } | sort -n | tail -n 1)"
  if [[ -n "$behind" && -n "$held" ]]; then
    printf 'Listener: at most %.2f s behind, at most %.2f s on one frame\n' "$behind" "$held"
    ok=met
    if over "$behind" 1 || ! over 10 "$held"; then
      ok=MISSED
      missed+=("listener")
    fi
    printf '  target: under 1 s behind, no more than 10 s on one frame: %s\n' "$ok"
  else
    echo "Listener: not measured (it transcribed nothing)"
    missed+=("listener (not measured)")
  fi

  # The closing word: the first "conversation closed" from when it ended.
  local bye closed="" at
  bye="$(awk '$1 == "bye" && $2 == "end" { print int($3) }' "$r/mic.log" 2>/dev/null | tail -n 1)"
  if [[ -n "$bye" ]]; then
    while IFS= read -r line; do
      at="$(log_time "$line")"
      if [[ -n "$at" ]] && ((at >= bye)); then
        closed=$((at - bye))
        break
      fi
    done < <(grep ' conversation closed$' "$log" || true)
    if [[ -n "$closed" ]]; then
      printf 'Closing word: the conversation closed %s s after it\n' "$closed"
    else
      printf 'Closing word: the conversation was still open %s s after it\n' \
        "$(awk -v a="$ended" -v b="$bye" 'BEGIN { printf "%.0f\n", a - b }')"
    fi
  else
    echo "Closing word: not said"
  fi
  if ((sent > 1)); then
    printf 'Other speech sent: %s\n' "$(plural $((sent - 1)) message)"
  else
    echo "Other speech sent: none"
  fi

  # Pressure: of the machine, of the cgroup the suites ran in, and of herdr-app's.
  local all crew app
  all="$(share "$r/before/cpu" "$r/after/cpu" "$took")"
  crew="$(share "$r/before/crew.cpu" "$r/after/crew.cpu" "$took")"
  app="$(share "$r/before/app.cpu" "$r/after/app.cpu" "$took")"
  printf 'CPU pressure: %s, %s, %s\n' "$(part "$all" "of the time on the machine" "the machine")" \
    "$(part "$crew" "for the crew" "the crew")" "$(part "$app" "for herdr-app" "herdr-app")"
  if [[ -z "$app" ]]; then
    missed+=("cpu pressure (not measured)")
  else
    ok=met
    if over "$app" 5; then
      ok=MISSED
      missed+=("cpu pressure")
    fi
    printf '  target: herdr-app under 5%%: %s\n' "$ok"
  fi
  all="$(share "$r/before/memory" "$r/after/memory" "$took")"
  crew="$(share "$r/before/crew.memory" "$r/after/crew.memory" "$took")"
  app="$(share "$r/before/app.memory" "$r/after/app.memory" "$took")"
  printf 'Memory pressure: %s, %s, %s\n' "$(part "$all" "of the time on the machine" "the machine")" \
    "$(part "$crew" "for the crew" "the crew")" "$(part "$app" "for herdr-app" "herdr-app")"
  if [[ -z "$all" ]]; then
    missed+=("memory pressure (not measured)")
  else
    ok=met
    if over "$all" 1; then
      ok=MISSED
      missed+=("memory pressure")
    fi
    printf '  target: under 1%% on the machine: %s\n' "$ok"
  fi
  local in_before in_after pages="?"
  in_before="$(value "$r/before/pswpin")"
  in_after="$(value "$r/after/pswpin")"
  [[ ! "$in_before" =~ ^[0-9]+$ || ! "$in_after" =~ ^[0-9]+$ ]] || pages=$((in_after - in_before))
  awk -v pages="$pages" '
    /^MemAvailable:/ { free = $2 } /^SwapTotal:/ { total = $2 } /^SwapFree:/ { left = $2 }
    END { printf "Memory: %.1f GiB available, %.1f of %.1f GiB of swap used, %s pages swapped in\n",
      free / 1048576, (total - left) / 1048576, total / 1048576, pages }' "$r/after/meminfo" 2>/dev/null || true

  printf '\nTargets missed: '
  if ((${#missed[@]})); then
    local list
    list="$(printf '%s, ' "${missed[@]}")"
    printf '%s\n' "${list%, }"
    return 1
  fi
  echo none
}

# --- the scenario ------------------------------------------------------------

# cgroup_dir <pid>: the folder of that process's cgroup, or nothing.
cgroup_dir() {
  local path
  path="$(sed -n 's/^0:://p' "/proc/$1/cgroup" 2>/dev/null)" || path=""
  [[ -n "$path" && -d "/sys/fs/cgroup$path" ]] && printf '/sys/fs/cgroup%s\n' "$path"
  return 0
}

# snapshot <folder>: the counts the report takes the difference of.
snapshot() {
  local to="$run/$1" dir
  mkdir -p "$to"
  date +%s.%N | cut -c1-14 >"$to/time"
  cut -d' ' -f1 /proc/loadavg >"$to/load" 2>/dev/null || true
  cat /proc/pressure/cpu >"$to/cpu" 2>/dev/null || rm -f "$to/cpu"
  cat /proc/pressure/memory >"$to/memory" 2>/dev/null || rm -f "$to/memory"
  dir="$crew_cgroup"
  if [[ -n "$dir" ]]; then
    cat "$dir/cpu.pressure" >"$to/crew.cpu" 2>/dev/null || rm -f "$to/crew.cpu"
    cat "$dir/memory.pressure" >"$to/crew.memory" 2>/dev/null || rm -f "$to/crew.memory"
  fi
  dir="$app_cgroup"
  if [[ -n "$dir" ]]; then
    cat "$dir/cpu.pressure" >"$to/app.cpu" 2>/dev/null || rm -f "$to/app.cpu"
    cat "$dir/memory.pressure" >"$to/app.memory" 2>/dev/null || rm -f "$to/app.memory"
  fi
  awk '$1 == "pswpin" { print $2 }' /proc/vmstat >"$to/pswpin" 2>/dev/null || true
  # The mean of the cores' clocks, and the hottest of the sensors.
  awk -F: '/^cpu MHz/ { sum += $2; n++ } END { if (n) printf "%.0f\n", sum / n }' /proc/cpuinfo >"$to/mhz" 2>/dev/null || true
  cat /sys/class/thermal/thermal_zone*/temp 2>/dev/null | sort -n | tail -n 1 |
    awk '{ printf "%.0f\n", $1 / 1000 }' >"$to/temp" || true
  grep -E '^(MemAvailable|SwapTotal|SwapFree):' /proc/meminfo >"$to/meminfo" 2>/dev/null || true
  [[ -z "$office_ws" || ! -f "$office_ws/.loh/office-renders" ]] || cp "$office_ws/.loh/office-renders" "$to/office-renders"
}

# stand_in <name> <script on stdin>: a command of the scratch workspace that
# takes the place of one that would reach the speakers, the microphone or hc.
stand_in() {
  { echo '#!/usr/bin/env bash'; cat; } >"$run/bin/$1"
  chmod +x "$run/bin/$1"
}

# record <name> <voice> <seconds, or nothing> <text...>: that text in a piper
# voice, as the microphone gives it (16 kHz). Text after the first goes on in
# turn, until there are <seconds> of it.
record() {
  local name="$1" voice="$2" seconds="$3" model rate i=0
  shift 3
  model="$(voice_model "$voice")"
  [[ -f "$model" ]] || die "voice model not found: $model"
  rate="$(jq -r '.audio.sample_rate // 22050' "$model.json" 2>/dev/null)" || rate=22050
  : >"$run/mic/$name.raw"
  while :; do
    printf '%s\n' "${@:$((i % $# + 1)):1}" | piper -m "$model" --output-raw 2>/dev/null |
      "$python" -I "$here/to16k.py" "$rate" >>"$run/mic/$name.raw"
    i=$((i + 1))
    [[ -n "$seconds" ]] || break
    (($(stat -c %s "$run/mic/$name.raw") < seconds * 32000)) || break
  done
  if [[ -n "$seconds" ]]; then
    head -c $((seconds * 32000)) "$run/mic/$name.raw" >"$run/mic/$name.cut"
    mv -f "$run/mic/$name.cut" "$run/mic/$name.raw"
  fi
}

# say_into_mic <name> <seconds to wait at most>: play that recording into the
# microphone and return when it has all been given.
say_into_mic() {
  local end
  printf '%s\n' "$1" >"$run/mic/next.tmp"
  mv -f "$run/mic/next.tmp" "$run/mic/next"
  end=$((SECONDS + $2))
  until grep -q "^$1 end " "$run/mic/log" 2>/dev/null; do
    ((SECONDS < end)) || die "the microphone did not play $1; see $run"
    sleep 0.1
  done
}

# logged <text> <seconds>: wait until the listener's log has that text.
logged() {
  local end=$((SECONDS + $2))
  until grep -q -- "$1" "$run/ws/.loh/wake/log" 2>/dev/null; do
    ((SECONDS < end)) || return 1
    sleep 0.1
  done
}

# in_scratch <loh args...>: loh, in the scratch workspace and with its stand-ins.
in_scratch() { LOH_WORKSPACE="$run/ws" PATH="$run/bin:$PATH" "$LOH_ROOT/bin/loh" "$@"; }

# probe_display_start: an X display of the probe's own (Xvfb), so that
# `herdr-app check`, which opens a window, opens it where nobody looks: on the
# desktop each run showed as an app in the dock (#248). False, with the reason
# in $run/probe.why, when there is none: the probe is then not run at all.
probe_display_start() {
  local pid end
  if ! command -v Xvfb >/dev/null 2>&1; then
    echo "Xvfb is not installed, and the probe is never run on the desktop" >"$run/probe.why"
    return 1
  fi
  # Xvfb picks a free display and writes its number to fd 3. With a time
  # limit, as the suites have: a run that is killed outright ends nothing.
  setsid timeout "$((talk + 300))" Xvfb -displayfd 3 -screen 0 1920x1080x24 -nolisten tcp 3>"$run/display" >/dev/null 2>&1 &
  pid=$!
  groups+=("$pid")
  end=$((SECONDS + 10))
  until [[ -s "$run/display" ]]; do
    if ! kill -0 "$pid" 2>/dev/null || ((SECONDS >= end)); then
      echo "Xvfb did not start, and the probe is never run on the desktop" >"$run/probe.why"
      return 1
    fi
    sleep 0.1
  done
  IFS= read -r probe_display <"$run/display"
}

# probe_loop: time the probe's render every 2 seconds, where the app runs: in
# a scope of its own beside herdr-app's when systemd can make one, and on the
# probe's own display.
probe_loop() {
  local out
  while [[ ! -e "$run/stop" ]]; do
    out="$("${probe_in[@]}" env -u WAYLAND_DISPLAY DISPLAY=":$probe_display" timeout 20 herdr-app check "$run/probe" 2>&1)" || true
    if [[ "$out" =~ PROBE\ render=([0-9]+) ]]; then
      printf '%s %s\n' "$(date +%s)" "${BASH_REMATCH[1]}"
    elif [[ "$out" == *interrupted* ]]; then
      printf '%s interrupted\n' "$(date +%s)"
    else
      printf '%s failed\n' "$(date +%s)"
    fi >>"$run/probe.log"
    sleep 2
  done
}

# finish: end what the scenario started, by the process groups it wrote down,
# and keep or remove its folder.
finish() {
  local pid f
  : >"$run/stop"
  for pid in "${groups[@]}"; do
    kill -TERM -- "-$pid" 2>/dev/null || true
  done
  [[ -z "${probing:-}" ]] || wait "$probing" 2>/dev/null || true
  in_scratch speak stop >/dev/null 2>&1 || true
  in_scratch wake-word off >/dev/null 2>&1 || true
  if [[ -n "$keep" ]]; then
    mkdir -p "$keep"
    for f in meta before after listener.log mic.log probe.log probe.why; do
      [[ ! -e "$run/$f" ]] || cp -r "$run/$f" "$keep/"
    done
  fi
  rm -rf "$run"
}

scenario() {
  local f pid i w batch
  for f in jq flock setsid timeout awk; do need "$f"; done
  python="${LOH_WAKE_PYTHON:-}"
  if [[ -z "$python" ]]; then
    f="$(command -v whisper-ctranslate2)" || die "whisper-ctranslate2 is not installed"
    IFS= read -r python <"$f" || true
    python="${python#'#!'}"
    [[ -x "$python" ]] || die "cannot find the Python of whisper-ctranslate2"
  fi
  # The workspace an open office reports its renders to, if it is run from one.
  office_ws="$(workspace_root 2>/dev/null)" || office_ws=""

  run="$(mktemp -d "${TMPDIR:-/tmp}/loh-loadtest.XXXXXX")"
  groups=()
  trap finish EXIT
  mkdir -p "$run/ws/.loh" "$run/bin" "$run/mic"
  printf 'name: loadtest\nrepos:\n  - name: scratch\n    path: ./scratch\n    branch: main\n    github: none/none\n' >"$run/ws/.loh/workspace.md"

  stand_in pw-record <<EOF
exec "$python" -I "$here/mic.py" "$run/mic"
EOF
  # pw-play <options> -: a voice, taken at the speed it would play. With a
  # file (the chime), nothing.
  stand_in pw-play <<EOF
rate=22050
while [[ \$# -gt 1 ]]; do
  [[ "\$1" != --rate ]] || rate="\$2"
  shift
done
[[ "\${1:-}" == - ]] || exit 0
exec "$python" -I "$here/speaker.py" "\$rate"
EOF
  for f in canberra-gtk-play paplay wpctl; do
    stand_in "$f" <<<'exit 0'
  done
  # hc: one live, idle agent, amy, who takes whatever is sent.
  stand_in hc <<'EOF'
case "${1:-}" in
  ls) echo '{"terminals":[{"name":"amy","agent":"claude-code","state":"live"}]}' ;;
  get) echo '{"name":"amy","state":"live","labels":{"crew":"loadtest"},"status":{"app":"claude-code","state":"idle"}}' ;;
esac
EOF

  # The voices, before any load.
  if [[ -n "${LOH_LOADTEST_AUDIO:-}" ]]; then
    cp "$LOH_LOADTEST_AUDIO"/{message,talk,bye}.raw "$run/mic/"
  else
    need piper
    echo "loh loadtest: making the voices" >&2
    record message en_US-ryan "" "$MESSAGE"
    record bye en_US-ryan "" "Thanks, bye."
    record talk en_GB-cori "$talk" "${TALK[@]}"
  fi

  # The probe: the office as it is here, with herdr replaced and main.js as office.js.
  probe_in=()
  if command -v herdr-app >/dev/null 2>&1 && [[ -d "$LOH_ROOT/office/crew-office" ]]; then
    cp -r "$LOH_ROOT/office/crew-office" "$run/probe"
    mv "$run/probe/main.js" "$run/probe/office.js"
    for f in "$run/probe"/*.js; do
      sed -i 's#from "herdr"#from "./fake-herdr.js"#' "$f"
    done
    cp "$here/probe/"*.js "$run/probe/"
    if command -v systemd-run >/dev/null 2>&1 && systemd-run --user --scope --quiet --slice=app.slice true 2>/dev/null; then
      probe_in=(systemd-run --user --scope --quiet --slice=app.slice --)
    fi
  fi

  echo "loh loadtest: starting the listener" >&2
  in_scratch wake-word on || die "the scratch listener did not start; see $run/ws/.loh/wake/log"
  groups+=("$(cat "$run/ws/.loh/wake/worker.pid")")

  # The suites are batch work, as a coder's tests are.
  class_argv batch loadtest
  batch=off
  [[ ${#CLASS_ARGV[@]} -eq 0 ]] || batch="${CLASS_RULES[1]#CPUQuota=}, each scope at ${CLASS_SCOPE_RULES[0]#CPUQuota=}"
  printf '%s\n' "suites=$suites" "workers=$workers" "talk=$talk" \
    "profile=$(powerprofilesctl get 2>/dev/null || echo unknown)" "batch=$batch" >"$run/meta"
  echo "loh loadtest: loading the machine for about $((talk + 35)) s" >&2
  crew_cgroup="$(cgroup_dir $$)"
  app_cgroup=""
  snapshot idle
  for ((i = 0; i < suites; i++)); do
    # Each in a scope of its own, and with a time limit of its own: `finish`
    # ends them, but not when this run is killed outright, and they would
    # then load the machine until someone found them.
    class_argv batch "loadtest-suite$i"
    # shellcheck disable=SC2016 # $1 is the inner shell's: the number of workers
    setsid ${CLASS_ARGV[@]+"${CLASS_ARGV[@]}"} timeout "$((talk + 300))" \
      bash -c 'for ((w = 0; w < $1; w++)); do while :; do :; done & done; wait' suite "$workers" &
    groups+=("$!")
    # Where the suites run is the crew's cgroup: the batch slice, which holds
    # their scopes, or with the classes off the cgroup they share with this.
    if ((i == 0)); then
      sleep 0.5
      crew_cgroup="$(cgroup_dir "$!")"
      [[ ${#CLASS_ARGV[@]} -eq 0 ]] || crew_cgroup="${crew_cgroup%/*}"
    fi
  done
  pid="$(pgrep -x herdr-app 2>/dev/null | head -n 1)" || pid=""
  [[ -z "$pid" ]] || app_cgroup="$(cgroup_dir "$pid")"
  snapshot before
  # The clock and the load as they were with nothing started.
  cp "$run/idle/mhz" "$run/idle/load" "$run/before/" 2>/dev/null || true
  rm -rf "$run/idle"
  probing=""
  if [[ -d "$run/probe" ]] && probe_display_start; then
    probe_loop &
    probing=$!
  fi

  sleep "${LOH_LOADTEST_SETTLE:-5}"
  say_into_mic message 30
  if logged " sent to amy" 30; then
    # The agent's reply, read aloud as `loh watch` has it read.
    mkdir -p "$run/ws/.loh/thinking"
    printf '%s reading\n' "$(date +%s)" >"$run/ws/.loh/thinking/amy"
    in_scratch speak amy "$REPLY"
    # Until the player has taken it from the queue and read it out: it holds
    # its lock from before it takes it until it has nothing left to read.
    w=$((SECONDS + 90))
    while [[ -n "$(ls "$run/ws/.loh/speak/queue" 2>/dev/null)" ]] ||
      { [[ -f "$run/ws/.loh/speak/worker.lock" ]] && ! flock -n "$run/ws/.loh/speak/worker.lock" true; }; do
      ((SECONDS < w)) || break
      sleep 0.2
    done
    # A moment of quiet: speech that starts as a voice ends is taken for its echo.
    sleep 2
  fi
  say_into_mic talk $((talk + 30))
  # The agent's turn on what it was sent ends, as it would; then a pause, and
  # the closing word.
  rm -f "$run/ws/.loh/thinking"/*
  sleep 4
  rm -f "$run/ws/.loh/thinking"/*
  say_into_mic bye 30
  logged " conversation closed" "${LOH_LOADTEST_AFTER:-15}" || true

  snapshot after
  cp "$run/ws/.loh/wake/log" "$run/listener.log"
  cp "$run/mic/log" "$run/mic.log"
  : >"$run/stop"
  [[ -z "$probing" ]] || wait "$probing" 2>/dev/null || true
  probing=""
  report "$run"
}

if [[ "${1:-}" == report ]]; then
  [[ $# -eq 2 ]] || usage
  report "$2"
  exit
fi

suites=2
workers=8
talk=60
keep=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --suites | --workers | --talk)
      [[ $# -ge 2 && "$2" =~ ^[0-9]+$ ]] || usage
      case "$1" in
        --suites) suites="$2" ;;
        --workers) workers="$2" ;;
        --talk) talk="$2" ;;
      esac
      shift 2
      ;;
    --keep)
      [[ $# -ge 2 && -n "$2" ]] || usage
      keep="$2"
      shift 2
      ;;
    *) usage ;;
  esac
done
[[ "$talk" -ge 1 ]] || usage
[[ -z "$keep" || ! -e "$keep" ]] || die "$keep is already there"
scenario
