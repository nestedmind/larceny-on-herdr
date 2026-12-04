# shellcheck shell=bash
# loh watch [crew]: desktop notifications for a crew.
#
# Follows `hc events --json --label crew=<crew>` and notifies when
#   - an agent becomes blocked: "<Name> needs you", body "<kind>: <msg>";
#   - an agent's `note` label becomes "escalation:<text>" (what
#     `loh card note=escalation:...` sets): "<Name> escalates", body <text>;
#   - an agent's `note` label becomes "undelivered:<text>" (what a queued
#     `loh say --queue` sets when it finally cannot deliver): "<Name>'s message
#     was not delivered", body <text>.
# While an office tab is open (`loh office-ping`, read by office_open) it shows
# these as toasts and plays the chime itself: no desktop notification and no sound
# are sent from here. With none open, they are.
# Bodies are cut to 120 characters. An agent is notified once per block, and an
# escalation once per distinct note. An event only tells us *which* terminal
# changed, so the status, kind, msg and note are read with `hc get`, which is
# the source of truth.
#
# Chime: each notice also makes a sound unless the chime is off (`loh chime`,
# .loh/chime, `chime: off` in workspace.md, LOH_CHIME=0|1; see chime_state in
# common.sh). Linux: canberra-gtk-play, else pw-play or paplay, after notify-send;
# macOS: sound name "Glass"; stdout: a terminal bell. One chime per batch of notes.
#
# Read aloud: while `loh voice` is on, a turn that ends here and answered a
# message from Matt (terminal, office panel or Discord) has its final message
# read in that agent's voice with `loh speak`; messages between agents are not
# read. A start of `loh watch` starts the listener of `loh wake-word` again if
# it is on and not running, as does a look every 15 s while it runs (a
# listener that is stuck is ended first), and each turn end settles the thinking mark of a
# message said by wake word (read_aloud below), with Read aloud on or off.
# `loh transcript --turn` says which turns are Matt's. A turn ends at a
# status event of done or idle (done turning into idle is Matt looking, not a
# new turn), or when the step label changes to idle (the plugin's Stop hook,
# hooks/status-card.sh): while a background task runs, the status stays working
# after the turn has ended. Each reply is read once, and only while it is recent
# (LOH_REPLY_FRESH seconds, default 120). A final message not yet written when
# the event arrives is looked for again, LOH_TURN_TRIES times (default 6), half a
# second apart. Each lookup runs in the background, so it never holds back a
# notice; .loh/speak/said-<key> holds the id of the last final message looked at
# for a terminal. It does not depend on the chime or on an open office.
#
# Notifier: notify-send, else osascript, else a line on stdout. Text is always
# passed as arguments, never spliced into a script. Never needs root.
#
# If `hc events` exits, it is started again after 1 s, doubling up to
# LOH_WATCH_BACKOFF_MAX seconds (default 30); the delay resets after a run of
# 60 s or more. LOH_WATCH_RESTARTS limits the restarts (default -1: forever;
# used by tests).
#
# The crew is the `name:` of .loh/workspace.md, the value `loh up` and
# `loh spawn` put in their crew=<name> label; an argument overrides it.
#
# The workspace is found as every loh command finds it: LOH_WORKSPACE, else from
# the current folder up. With a crew argument and neither, the live terminals of
# that crew say where it is. When none does, `loh watch` exits 1 with one line
# on stderr, before it follows anything.
#
# Written for bash 3.2 (macOS): no associative arrays or ${var^}.
set -euo pipefail
# shellcheck source=common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

if [[ $# -gt 1 ]]; then
  echo "Usage: loh watch [crew]" >&2
  exit 2
fi
need hc
need jq

# crew_workspace <crew>: print the workspace folder of a crew from its live
# terminals: the nearest folder above one terminal's own whose manifest names
# the crew. Fails when none does (or hc cannot list them).
crew_workspace() {
  local crew="$1" listing cwd dir parent name
  listing="$(hc_json ls --label "crew=$crew" 2>/dev/null)" || return 1
  while IFS= read -r cwd; do
    [[ "$cwd" == /* ]] || continue
    dir="$cwd"
    while :; do
      if [[ -f "$dir/.loh/workspace.md" ]]; then
        name="$(config_values "$dir/.loh/workspace.md" name | head -n 1)"
        if [[ "$name" == "$crew" ]]; then
          printf '%s\n' "$dir"
          return 0
        fi
      fi
      parent="$(dirname "$dir")"
      [[ "$parent" != "$dir" ]] || break
      dir="$parent"
    done
  done < <(jq -r '.terminals[]? | .cwd? | strings' <<<"$listing" 2>/dev/null)
  return 1
}

# The workspace root: LOH_WORKSPACE, else the folder above the current one that
# holds .loh/workspace.md, else (with a crew argument) the workspace of that
# crew's live terminals. A watcher that has none would run and do nothing at
# each turn end (no reply read aloud, thinking marks left up), so it refuses.
open_root=""
if [[ -n "${LOH_WORKSPACE:-}" ]]; then
  [[ -d "$LOH_WORKSPACE" ]] || die "LOH_WORKSPACE is not a directory: $LOH_WORKSPACE; run it from the workspace, or set LOH_WORKSPACE to its folder"
  open_root="$LOH_WORKSPACE"
elif ! open_root="$(workspace_root 2>/dev/null)"; then
  if [[ $# -eq 1 ]]; then
    open_root="$(crew_workspace "$1")" || open_root=""
  else
    open_root=""
  fi
fi
[[ -n "$open_root" ]] ||
  die "no .loh/workspace.md in $PWD or any parent, so no workspace to watch: run it from the workspace, or set LOH_WORKSPACE to its folder"
LOH_WORKSPACE="$open_root"

if [[ $# -eq 1 ]]; then
  crew="$1"
else
  manifest_load # dies with a clear message on a missing or malformed manifest
  crew="$WS_NAME"
fi

restarts="${LOH_WATCH_RESTARTS:--1}"
max_backoff="${LOH_WATCH_BACKOFF_MAX:-30}"
[[ "$restarts" =~ ^-?[0-9]+$ ]] || die "LOH_WATCH_RESTARTS must be an integer, got: $restarts"
[[ "$max_backoff" =~ ^[1-9][0-9]*$ ]] || die "LOH_WATCH_BACKOFF_MAX must be a positive integer, got: $max_backoff"

# CHIMED is set once a chime was given in the current batch (one line of
# `hc events`, which may announce several notes at once): a batch chimes once.
CHIMED=""

# notify <title> <body>: no desktop notice while an office tab is open, because its
# toast says the same thing (the chime still plays); the office is checked at each notice, so closing the tab
# brings the desktop notices back within office_open's window. The chime is
# decided here, at each notice, so `loh chime` takes effect without a restart.
notify() {
  local title="$1" body="$2" sound=""
  if [[ -n "$open_root" ]] && office_open "$open_root"; then
    # The toast replaces the desktop notice, and the office plays the chime with its toasts (`loh chime play`), so
    # nothing is sent here: a second sound would double it.
    return 0
  fi
  if [[ -z "$CHIMED" && "$(chime_state "$open_root")" == on ]]; then
    sound=1
    CHIMED=1
  fi
  if command -v notify-send >/dev/null 2>&1; then
    notify-send -- "$title" "$body" || true
    [[ -z "$sound" ]] || chime_play
  elif command -v osascript >/dev/null 2>&1; then
    local script='display notification (item 1 of argv) with title (item 2 of argv)'
    [[ -z "$sound" ]] || script="$script sound name \"Glass\""
    osascript -e 'on run argv' \
      -e "$script" \
      -e 'end run' -- "$body" "$title" || true
  else
    [[ -z "$sound" ]] || printf '\a'
    printf '%s: %s\n' "$title" "$body"
  fi
}

# cut_body <text>: one line, at most 120 characters.
cut_body() {
  local t="${1//$'\r'/ }"
  t="${t//$'\n'/ }"
  printf '%s' "${t:0:120}"
}

# capitalise <word>
capitalise() {
  local first rest="${1:1}"
  first="$(printf '%s' "${1:0:1}" | tr '[:lower:]' '[:upper:]')"
  printf '%s%s' "$first" "$rest"
}

# State per terminal lives in variables B_<key> (1 while a block has been
# announced), N_<key> (last note seen), T_<key> (last turn state seen) and
# S_<key> (last step seen: "idle" or "busy"), key = address with
# non-alphanumerics replaced by "_".
key_of() { printf '%s' "${1//[^A-Za-z0-9]/_}"; }

forget() {
  local k nm
  k="$(key_of "$1")"
  # An agent whose terminal has ended is not thinking about anything.
  nm="NM_$k"
  [[ -z "$open_root" || ! "${!nm:-}" =~ ^[a-z0-9][a-z0-9._-]*$ ]] || thinking_done "$open_root" "${!nm}"
  printf -v "$nm" '%s' ""
  printf -v "B_$k" '%s' ""
  printf -v "N_$k" '%s' ""
  printf -v "T_$k" '%s' ""
  printf -v "S_$k" '%s' ""
}

# read_aloud <name> <key>: a turn of <name>'s has ended. Read its final message,
# if Read aloud is on and the turn was Matt's, and settle the thinking mark of a
# message said by wake word (thinking_names in common.sh): once the turn that
# took the message is over, the mark is left to the player when the reply is
# queued to be read, and taken down when nothing is. It runs in the background,
# one at a time for a terminal (fd 6, which `loh speak` must not inherit: its
# player lives on).
read_aloud() {
  local name="$1" said="$open_root/.loh/speak/said-$2" info="" try=0 tries="${LOH_TURN_TRIES:-6}" id text="" seen=""
  local voice mark since="" reading="" delivered="" mic=""
  [[ -n "$open_root" && "$name" =~ ^[a-z0-9][a-z0-9._-]*$ ]] || return 0
  voice="$(voice_setting "$open_root")"
  mark="$open_root/.loh/thinking/$name"
  [[ "$voice" == on || -f "$mark" ]] || return 0
  mkdir -p "$open_root/.loh/speak" || return 0
  if command -v flock >/dev/null 2>&1; then
    exec 6>>"$said.lock"
    flock 6
  fi
  while :; do
    info="$(LOH_WORKSPACE="$open_root" "$LOH_ROOT/bin/loh" transcript --turn "$name" 2>/dev/null)" || return 0
    # "open": the session goes on past the last final message, so the one that
    # just ended may not be written yet.
    [[ "$(jq -r '.open' <<<"$info" 2>/dev/null)" == true ]] || break
    try=$((try + 1))
    ((try < tries)) || break
    sleep 0.5
  done
  # The turn that took the spoken message is over: the session holds one from the
  # time of the mark on (with 2 s of slack), and nothing is still going on.
  [[ ! -f "$mark" ]] || read -r since reading _ <"$mark" || true
  if [[ "$since" =~ ^[0-9]+$ && -z "$reading" ]] &&
    jq -e --argjson since "$since" '.open != true and (.spoken // 0) >= $since - 2' <<<"$info" >/dev/null 2>&1; then
    delivered=1
  fi
  if [[ "$voice" == on ]]; then
    id="$(jq -r '.id // ""' <<<"$info" 2>/dev/null)" || return 0
    [[ ! -f "$said" ]] || read -r seen <"$said" || true
    if [[ -n "$id" && "$id" != "$seen" ]]; then
      printf '%s\n' "$id" >"$said"
      text="$(jq -r --argjson fresh "${LOH_REPLY_FRESH:-120}" \
        'select(.matt == true and .age <= $fresh) | .text' <<<"$info" 2>/dev/null)" || text=""
      mic="$(jq -r '.mic // false' <<<"$info" 2>/dev/null)" || mic=""
    fi
  fi
  if [[ -n "$delivered" ]]; then
    # Before `loh speak`: its player may start at once.
    if [[ -n "$text" && "$mic" == true ]]; then
      printf '%s reading\n' "$since" >"$mark"
    else
      thinking_done "$open_root" "$name"
    fi
  fi
  [[ -n "$text" ]] || return 0
  LOH_WORKSPACE="$open_root" "$LOH_ROOT/bin/loh" speak "$name" "$text" >/dev/null 6>&- || {
    thinking_read "$open_root" "$name"
    echo "loh: could not read ${name}'s reply aloud" >&2
  }
}

# turn_state <address> <state>: note the state a status event carries, which is
# the state at that moment (the terminal may have moved on since), and read the
# reply when it ends a turn.
turn_state() {
  local k tv prev
  k="$(key_of "$1")"
  tv="T_$k"
  prev="${!tv:-}"
  printf -v "$tv" '%s' "$2"
  [[ "$2" == "done" || "$2" == "idle" ]] || return 0
  [[ "$prev" != "done" && "$prev" != "idle" ]] || return 0
  read_aloud "$CHECKED_NAME" "$k" </dev/null &
}

# step_state <address> <idle|busy>: note the step a labels event carries, and
# read the reply when it turns idle. A labels event carries every label, so only
# the change to idle ends a turn.
step_state() {
  local k sv prev
  k="$(key_of "$1")"
  sv="S_$k"
  prev="${!sv:-}"
  printf -v "$sv" '%s' "$2"
  [[ "$2" == "idle" && "$prev" != "idle" ]] || return 0
  read_aloud "$CHECKED_NAME" "$k" </dev/null &
}

# check <address> <mode>: read the terminal and notify as needed. Mode "snap"
# (the startup snapshot) records escalation notes without announcing them.
check() {
  local addr="$1" mode="$2" info k bv nv name state kind msg step note body
  CHECKED_NAME=""
  # The address comes from an event and goes to hc as a bare argument, so an
  # address starting with "-" would be read as an option. Real addresses are
  # like t11 or machine/t7.
  [[ "$addr" =~ ^[A-Za-z0-9][A-Za-z0-9._/-]*$ ]] || return 0
  k="$(key_of "$addr")"
  bv="B_$k"
  nv="N_$k"
  if ! info="$(hc_json get "$addr" 2>/dev/null)"; then
    forget "$addr"
    return 0
  fi
  local sep=$'\x1f'
  IFS="$sep" read -r name state kind msg step note < <(
    jq -r '[ (.name // ""),
             (if .state == "live" then (.status.state // "") else "gone" end),
             (.status.kind // ""),
             ((.status.msg // "") | tostring | gsub("[\\r\\n]+"; " ")),
             (if .labels.step == "idle" then "idle" else "busy" end),
             ((.labels.note // "") | tostring | gsub("[\\r\\n]+"; " ")) ] | join("\u001f")' <<<"$info" 2>/dev/null
  ) || return 0
  CHECKED_NAME="$name"
  printf -v "NM_$k" '%s' "$name"
  if [[ "$state" == gone && -n "$open_root" && "$name" =~ ^[a-z0-9][a-z0-9._-]*$ ]]; then
    thinking_done "$open_root" "$name"
  fi
  # What had already finished when the snapshot was taken is not a turn ending.
  if [[ "$mode" == "snap" ]]; then
    printf -v "T_$k" '%s' "$state"
    printf -v "S_$k" '%s' "$step"
  fi
  [[ -n "$name" ]] || name="$addr"
  name="$(capitalise "$name")"

  if [[ "$state" == "blocked" ]]; then
    if [[ -z "${!bv:-}" ]]; then
      if [[ -n "$kind" && -n "$msg" ]]; then
        body="$kind: $msg"
      elif [[ -n "$kind$msg" ]]; then
        body="$kind$msg"
      else
        body="blocked"
      fi
      notify "$name needs you" "$(cut_body "$body")"
      printf -v "$bv" '%s' 1
    fi
  else
    printf -v "$bv" '%s' ""
  fi

  if [[ "$note" == escalation:* && "$note" != "${!nv:-}" && "$mode" != "snap" ]]; then
    notify "$name escalates" "$(cut_body "${note#escalation:}")"
  fi
  if [[ "$note" == undelivered:* && "$note" != "${!nv:-}" && "$mode" != "snap" ]]; then
    notify "$name's message was not delivered" "$(cut_body "${note#undelivered:}")"
  fi
  printf -v "$nv" '%s' "$note"
}

# SNAPSHOT_SEEN is set once the first snapshot has been handled. Only that
# first snapshot records escalation notes without announcing them (what was
# already pending before the watch started). Every later snapshot, after an
# `hc events` restart or a `missed` resync, announces notes it has not seen:
# the stored N_* values already prevent repeats.
SNAPSHOT_SEEN=""

# handle <line>: act on one line of `hc events --json`. The first line is a
# snapshot ({"terminals":[...]}); later lines are JSON-RPC "event" objects.
# Any other line that carries a terminals array at any depth (hc documents a
# `missed` message followed by a fresh snapshot, whose exact shape was not
# observed) is treated as a snapshot too. Which terminals to look at is decided
# here; the facts come from check().
handle() {
  local line="$1" kind addr turn snap_mode="event"
  CHIMED=""
  [[ -n "$SNAPSHOT_SEEN" ]] || snap_mode="snap"
  while IFS=$'\t' read -r kind addr turn; do
    case "$kind" in
      snap)
        check "$addr" "$snap_mode"
        SNAPSHOT_SEEN=1
        ;;
      seen) SNAPSHOT_SEEN=1 ;; # a terminals array, even an empty one, is a snapshot
      chk)
        check "$addr" event
        [[ -z "$turn" ]] || turn_state "$addr" "$turn"
        ;;
      lab)
        check "$addr" event
        step_state "$addr" "$turn"
        ;;
      gone) forget "$addr" ;;
    esac
  done < <(jq -r '
    if type == "object" and .method == "event" then
      .params as $p
      | if ($p.type == "finished" or $p.type == "removed") then "gone\t\($p.terminal)"
        elif $p.type == "labels" then "lab\t\($p.terminal)\t\(if $p.data.labels.step? == "idle" then "idle" else "busy" end)"
        elif (($p.type // "") | tostring | test("status"))
          or (($p.data.status.state? // "") == "blocked")
          or (($p.data.state? // "") == "blocked")
        then "chk\t\($p.terminal)\t\(if $p.type == "status" then ($p.data.status.state? // $p.data.state? // "") else "" end)"
        else empty end
    else
      [.. | .terminals? | arrays] as $lists
      | (if ($lists | length) > 0 then "seen\t-" else empty end),
        ($lists[] | .[] | .address? | strings | "snap\t\(.)")
    end' <<<"$line" 2>/dev/null || true)
}

# The wake word's setting survives a restart; its listener is started again here.
if [[ -n "$open_root" && "$(wake_setting "$open_root")" == on ]]; then
  LOH_WORKSPACE="$open_root" "$LOH_ROOT/bin/loh" wake-word resume >/dev/null ||
    echo "loh: the wake word could not start listening again" >&2
fi

# A listener that died, or is stuck (wake_running), is started again: looked at
# every LOH_WATCH_WAKE_EVERY seconds (default 15) for as long as loh watch runs.
# A listener that cannot stay up (no microphone, no engine) loads the models
# each time to find out, so the wait doubles after each start, up to
# LOH_WATCH_WAKE_MAX seconds (default 600), and is the usual one again once a
# look finds the listener up. (`resume` returns before the listener knows.)
wake_guard() {
  # read's timeout is the wait: no process is left behind when this is ended.
  local never every="${LOH_WATCH_WAKE_EVERY:-15}" wait
  wait="$every"
  exec {never}<> <(:)
  while ! read -r -t "$wait" -u "$never" _; do
    if [[ "$(wake_state "$open_root")" != down ]]; then
      wait="$every"
    else
      LOH_WORKSPACE="$open_root" "$LOH_ROOT/bin/loh" wake-word resume || true
      wait="$(jq -n --argjson w "$wait" --argjson m "${LOH_WATCH_WAKE_MAX:-600}" '[$w * 2, $m] | min')"
    fi
  done
}
guard=""
if [[ -n "$open_root" ]]; then
  wake_guard </dev/null >/dev/null 2>&1 3>&- &
  guard=$!
  trap 'kill "$guard" 2>/dev/null || true' EXIT
fi

delay=1
n=0
while :; do
  started=$SECONDS
  while IFS= read -r line; do
    handle "$line"
  done < <(hc_json events --label "crew=$crew" || true)
  if ((restarts >= 0 && n >= restarts)); then
    [[ -z "$guard" ]] || kill "$guard" 2>/dev/null || true
    wait # for lookups still running
    exit 0
  fi
  n=$((n + 1))
  if ((SECONDS - started >= 60)); then
    delay=1
  fi
  echo "loh: hc events ended; restarting in ${delay}s" >&2
  sleep "$delay"
  delay=$((delay * 2))
  if ((delay > max_backoff)); then
    delay=$max_backoff
  fi
done
