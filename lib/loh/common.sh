# shellcheck shell=bash
# Shared helpers for loh commands. Source this file; do not run it.
#
#   source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
#
# bin/loh runs each command as a separate `bash lib/loh/<cmd>.sh`, so shell
# options do not carry over: every command script sets its own
# `set -euo pipefail` before sourcing this file.

# die <message...>: print "loh: <message>" on stderr and exit 1.
die() {
  printf 'loh: %s\n' "$*" >&2
  exit 1
}

# need <cmd>: die unless <cmd> is on PATH.
need() {
  command -v "$1" >/dev/null 2>&1 || die "required command not found: $1"
}

# hc_json <args...>: run `hc <args...> --json` and print its output.
# Dies if hc is missing; otherwise returns hc's own exit status.
hc_json() {
  need hc
  hc "$@" --json
}

# workspace_root: print the workspace root, the folder that holds
# .loh/workspace.md. Walks up from $PWD. LOH_WORKSPACE, when set, overrides
# the walk and must name an existing directory.
workspace_root() {
  if [[ -n "${LOH_WORKSPACE:-}" ]]; then
    [[ -d "$LOH_WORKSPACE" ]] || die "LOH_WORKSPACE is not a directory: $LOH_WORKSPACE"
    printf '%s\n' "$LOH_WORKSPACE"
    return 0
  fi
  local dir="$PWD"
  while :; do
    if [[ -f "$dir/.loh/workspace.md" ]]; then
      printf '%s\n' "$dir"
      return 0
    fi
    [[ "$dir" == "/" ]] && break
    dir="$(dirname "$dir")"
  done
  die "no .loh/workspace.md found in $PWD or any parent (set LOH_WORKSPACE to override)"
}

# office_open <workspace root>: succeed while an office tab is open. The office
# pings `loh office-ping` every 5 s; the file it writes holds the time in
# seconds, and counts for LOH_OFFICE_FRESH seconds (default 15). A missing
# file, one with anything but digits in it, and a time in the future are all
# "closed", so a notification is never lost to a bad file.
office_open() {
  local f="$1/.loh/office-open" t now fresh="${LOH_OFFICE_FRESH:-15}"
  [[ "$fresh" =~ ^[0-9]+$ ]] || fresh=15
  [[ -f "$f" ]] || return 1
  t="$(head -n 1 "$f" 2>/dev/null)" || return 1
  [[ "$t" =~ ^[0-9]{1,12}$ ]] || return 1
  now="$(date +%s)"
  ((t <= now + 5 && now - t <= fresh))
}

# chime_setting <workspace root>: print on or off, the chime setting saved for
# the workspace: the first word of <root>/.loh/chime if it is on or off (what
# `loh chime` writes), else `chime:` in .loh/workspace.md, else on. A value that
# is neither on nor off is ignored.
chime_setting() {
  local root="$1" v="" line
  if [[ -n "$root" && -f "$root/.loh/chime" ]]; then
    read -r v _ <"$root/.loh/chime" || true
    [[ "$v" == on || "$v" == off ]] && { printf '%s\n' "$v"; return 0; }
  fi
  if [[ -n "$root" && -f "$root/.loh/workspace.md" ]]; then
    while IFS= read -r line || [[ -n "$line" ]]; do
      if [[ "$line" =~ ^chime:[[:space:]]*(.*)$ ]]; then
        v="$(_manifest_value "${BASH_REMATCH[1]}")"
        [[ "$v" == off ]] && { echo off; return 0; }
        break
      fi
    done <"$root/.loh/workspace.md"
  fi
  echo on
}

# chime_state <workspace root>: what `loh watch` does now: LOH_CHIME=0 or 1
# overrides everything, else chime_setting. Read at every notification.
chime_state() {
  case "${LOH_CHIME-}" in
    0) echo off ;;
    1) echo on ;;
    *) chime_setting "$1" ;;
  esac
}

# office_props <crew> <workspace root>: print the props the office mod opens
# with, as one line of JSON: the crew name, the workspace folder and this loh.
# `loh init` and `loh office` both open the tab with them.
office_props() {
  need jq
  jq -cn --arg crew "$1" --arg dir "$2" --arg loh "$LOH_ROOT/bin/loh" \
    '{crew: $crew, dir: $dir, loh: $loh}'
}

# office_open_cmd <workspace root> <props>: print the herdr-app command that
# opens the office tab, quoted so it pastes whole.
office_open_cmd() {
  printf 'herdr-app do tab.new --name office --mod crew-office --folder %q --props %q\n' "$1" "$2"
}

# office_app_do <herdr-app do args...>: run one `herdr-app do` command. Sets
# OFFICE_APP_OUT to its stdout alone, so a warning on stderr never reaches the
# JSON the caller parses. On failure sets OFFICE_ERR to the stdout (herdr-app's
# error JSON) or, when that is empty, to the stderr, and returns 1.
office_app_do() {
  local errf rc=0
  errf="$(mktemp)"
  OFFICE_APP_OUT="$(herdr-app "do" "$@" 2>"$errf")" || rc=$?
  if ((rc != 0)); then
    # shellcheck disable=SC2034
    OFFICE_ERR="${OFFICE_APP_OUT:-$(cat "$errf")}"
  fi
  rm -f "$errf"
  ((rc == 0))
}

# office_new_tab <workspace root> <props>: open the office tab and keep its id
# in <workspace root>/.loh/office-tab, which `loh office` reads to close the
# tab on the next reload. Sets OFFICE_NEW_TAB to the id, empty when herdr-app
# gave none (the saved file is then removed, so it never names a stale tab).
# When herdr-app has no space open (closing its last tab closes the space, and
# a scripted tab.new will not make one), it makes one with space.new first.
# Fails when a space or the tab could not be made, setting OFFICE_ERR to
# herdr-app's own error text (it writes its error JSON to stdout); the saved
# file is left as it was. `loh init` and `loh office` both open the tab here.
office_new_tab() {
  local ws="$1" props="$2" out status
  OFFICE_NEW_TAB=""
  # shellcheck disable=SC2034 # read by office.sh and init.sh
  OFFICE_ERR=""
  status="$(herdr-app status 2>/dev/null || true)"
  if jq -e 'type == "object" and has("space") and .space == null' <<<"$status" >/dev/null 2>&1; then
    office_app_do space.new || return 1
  fi
  office_app_do tab.new --name office --mod crew-office --folder "$ws" --props "$props" || return 1
  out="$OFFICE_APP_OUT"
  OFFICE_NEW_TAB="$(jq -r '.tab // empty' <<<"$out" 2>/dev/null || true)"
  if [[ -n "$OFFICE_NEW_TAB" ]]; then
    mkdir -p "$ws/.loh"
    printf '%s\n' "$OFFICE_NEW_TAB" >"$ws/.loh/office-tab"
  else
    rm -f "$ws/.loh/office-tab"
  fi
  return 0
}

# manifest_path: print the path of the workspace manifest,
# <root>/.loh/workspace.md. Every reader of the manifest goes through here.
# When the file is missing it still prints that path, so callers report it.
manifest_path() {
  local root
  root="$(workspace_root)" || exit 1
  printf '%s\n' "$root/.loh/workspace.md"
}

# ---------------------------------------------------------------------------
# Workspace manifest: .loh/workspace.md
#
#   name: demo                 workspace name (required); the crew= label
#   pane_mode: auto            Claude permission mode for crew panes
#   scofield_args: --flag v    extra arguments for scofield's claude command
#   amy_args: --flag v         extra arguments for amy's claude command
#                              (split on whitespace, never evaluated; optional)
#   chime: off                 no sound with `loh watch` notifications (on by
#                              default; .loh/chime and LOH_CHIME override it)
#   idle_minutes: 3            minutes a person sits at their desk after a turn
#                              ends before the office sends them to the kitchen
#                              or lounge (a whole number above zero; default 3)
#   repos:
#     - name: api              repo name (required)
#       path: ./api            relative to the workspace root (required)
#       branch: main           default branch (required)
#       github: owner/api      owner/repo for gh -R (required)
#
# pane_mode is one of default, acceptEdits, auto, plan, dontAsk. bypassPermissions
# is refused on purpose: crew panes must never skip every permission check.
#
# Any top-level key other than name, pane_mode, scofield_args, amy_args, idle_minutes, chime, repos and
# board is an
# error, so a typo such as `pane_mod:` cannot silently fall back to the default.
# scofield_args and amy_args may not hold --dangerously-skip-permissions,
# --allow-dangerously-skip-permissions, --permission-mode, --agent, --settings,
# --allowedTools, --allowed-tools, --permission-prompt-tool, --mcp-config or --add-dir
# (any of them, with a space or =): they would undo pane_mode, the agent's role or what it may do.
# board is accepted and ignored. `#` comment lines are ignored.
# ---------------------------------------------------------------------------

LOH_PANE_MODES=" default acceptEdits auto plan dontAsk "

# _manifest_value <raw>: trim and strip one pair of surrounding quotes.
_manifest_value() {
  local v="$1"
  v="${v#"${v%%[![:space:]]*}"}"
  v="${v%"${v##*[![:space:]]}"}"
  if [[ "$v" =~ ^\"(.*)\"$ || "$v" =~ ^\'(.*)\'$ ]]; then
    v="${BASH_REMATCH[1]}"
  fi
  printf '%s' "$v"
}

# manifest_load: parse the manifest into globals. Dies on a missing or
# malformed manifest. manifest_load_file <file> parses that file instead of the
# workspace's own (loh init checks a new manifest this way before it moves it
# into place).
#   WS_ROOT WS_NAME WS_PANE_MODE WS_IDLE_MINUTES WS_CHIME WS_SCOFIELD_ARGS WS_AMY_ARGS
#   (the two args values are raw strings; empty when the key is absent)
#   REPO_NAMES[] REPO_PATHS[] REPO_BRANCHES[] REPO_GITHUBS[]
# shellcheck disable=SC2034 # WS_*_ARGS are read by up.sh, which sources this file
manifest_load() {
  local file
  file="$(manifest_path)" || exit 1
  manifest_load_file "$file"
}

manifest_load_file() {
  WS_ROOT="$(workspace_root)" || exit 1
  local file="$1"
  [[ -f "$file" ]] || die "manifest not found: $file"
  WS_NAME=""
  WS_PANE_MODE="auto"
  WS_IDLE_MINUTES="3"
  WS_CHIME=""
  WS_SCOFIELD_ARGS=""
  WS_AMY_ARGS=""
  REPO_NAMES=()
  REPO_PATHS=()
  REPO_BRANCHES=()
  REPO_GITHUBS=()

  local line key val n=0 in_repos="" cur=-1
  while IFS= read -r line || [[ -n "$line" ]]; do
    n=$((n + 1))
    line="${line%$'\r'}"
    [[ "$line" =~ ^[[:space:]]*(#.*)?$ ]] && continue
    if [[ "$line" =~ ^repos:[[:space:]]*$ ]]; then
      in_repos=1
    elif [[ "$line" =~ ^([A-Za-z_][A-Za-z0-9_]*):[[:space:]]*(.*)$ ]]; then
      in_repos=""
      key="${BASH_REMATCH[1]}"
      val="$(_manifest_value "${BASH_REMATCH[2]}")"
      case "$key" in
        name) WS_NAME="$val" ;;
        pane_mode) WS_PANE_MODE="$val" ;;
        idle_minutes) WS_IDLE_MINUTES="$val" ;;
        chime) WS_CHIME="$val" ;;
        scofield_args) WS_SCOFIELD_ARGS="$val" ;;
        amy_args) WS_AMY_ARGS="$val" ;;
        board) ;;
        *) die "$file: line $n: unknown key '$key' (allowed: name, pane_mode, scofield_args, amy_args, idle_minutes, chime, repos, board)" ;;
      esac
    elif [[ -n "$in_repos" && "$line" =~ ^[[:space:]]+-[[:space:]]+([A-Za-z_][A-Za-z0-9_]*):[[:space:]]*(.*)$ ]]; then
      cur=$((cur + 1))
      REPO_NAMES[cur]="" REPO_PATHS[cur]="" REPO_BRANCHES[cur]="" REPO_GITHUBS[cur]=""
      key="${BASH_REMATCH[1]}"
      val="$(_manifest_value "${BASH_REMATCH[2]}")"
      _manifest_repo_field "$cur" "$key" "$val"
    elif [[ -n "$in_repos" && $cur -ge 0 && "$line" =~ ^[[:space:]]+([A-Za-z_][A-Za-z0-9_]*):[[:space:]]*(.*)$ ]]; then
      key="${BASH_REMATCH[1]}"
      val="$(_manifest_value "${BASH_REMATCH[2]}")"
      _manifest_repo_field "$cur" "$key" "$val"
    else
      die "$file: line $n: cannot parse: $line"
    fi
  done <"$file"

  [[ -n "$WS_NAME" ]] || die "$file: missing required key 'name:'"
  [[ "$WS_NAME" =~ ^[A-Za-z0-9._-]+$ ]] || die "$file: name '$WS_NAME' may only hold letters, digits, '.', '_' and '-'"
  local akey aval aword awords
  for akey in scofield_args amy_args; do
    aval="$([[ $akey == scofield_args ]] && printf '%s' "$WS_SCOFIELD_ARGS" || printf '%s' "$WS_AMY_ARGS")"
    read -r -a awords <<<"$aval" # split as up.sh does: whitespace only, no globbing
    for aword in ${awords[@]+"${awords[@]}"}; do
      case "$aword" in
        --dangerously-skip-permissions | --allow-dangerously-skip-permissions | --permission-mode | --permission-mode=* | --agent | --agent=* | --settings | --settings=* | --allowedTools | --allowedTools=* | --allowed-tools | --allowed-tools=* | --permission-prompt-tool | --permission-prompt-tool=* | --mcp-config | --mcp-config=* | --add-dir | --add-dir=*)
          die "$file: $akey may not contain '$aword': permissions, the agent and settings come from loh, not from the manifest" ;;
      esac
    done
  done
  [[ "$LOH_PANE_MODES" == *" $WS_PANE_MODE "* ]] || die "$file: pane_mode '$WS_PANE_MODE' is not one of:${LOH_PANE_MODES}"
  [[ "$WS_IDLE_MINUTES" =~ ^[1-9][0-9]*$ ]] || die "$file: idle_minutes '$WS_IDLE_MINUTES' must be a whole number of minutes above zero"
  [[ -z "$WS_CHIME" || "$WS_CHIME" == on || "$WS_CHIME" == off ]] || die "$file: chime '$WS_CHIME' must be on or off"
  [[ ${#REPO_NAMES[@]} -gt 0 ]] || die "$file: no repos listed under 'repos:'"
  local i j
  for i in "${!REPO_NAMES[@]}"; do
    [[ -n "${REPO_NAMES[i]}" ]] || die "$file: repo entry $((i + 1)) has no name"
    [[ -n "${REPO_PATHS[i]}" ]] || die "$file: repo '${REPO_NAMES[i]}' is missing 'path'"
    [[ -n "${REPO_BRANCHES[i]}" ]] || die "$file: repo '${REPO_NAMES[i]}' is missing 'branch'"
    [[ -n "${REPO_GITHUBS[i]}" ]] || die "$file: repo '${REPO_NAMES[i]}' is missing 'github'"
    for ((j = 0; j < i; j++)); do
      [[ "${REPO_NAMES[j]}" != "${REPO_NAMES[i]}" ]] || die "$file: duplicate repo name '${REPO_NAMES[i]}'"
    done
  done
}

# _manifest_repo_field <index> <key> <value>
_manifest_repo_field() {
  case "$2" in
    name) REPO_NAMES[$1]="$3" ;;
    path) REPO_PATHS[$1]="$3" ;;
    branch) REPO_BRANCHES[$1]="$3" ;;
    github) REPO_GITHUBS[$1]="$3" ;;
  esac
}

# repo_lookup <name>: set REPO_I to the repo's index; die if it is unknown.
repo_lookup() {
  local i
  for i in "${!REPO_NAMES[@]}"; do
    if [[ "${REPO_NAMES[i]}" == "$1" ]]; then
      # shellcheck disable=SC2034 # read by the commands that source this file
      REPO_I="$i"
      return 0
    fi
  done
  die "unknown repo '$1' (manifest lists: ${REPO_NAMES[*]})"
}

# repo_dir <index>: print the repo's absolute path.
repo_dir() {
  local p="${REPO_PATHS[$1]}"
  if [[ "$p" == /* ]]; then
    printf '%s\n' "$p"
  else
    printf '%s\n' "$WS_ROOT/${p#./}"
  fi
}

# config_values <file> <key>: print the value of each `key: value` line of a
# larceny config, one per line.
config_values() {
  local line
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" =~ ^$2:[[:space:]]*(.*)$ ]]; then
      _manifest_value "${BASH_REMATCH[1]}"
      printf '\n'
    fi
  done <"$1"
}

# ---------------------------------------------------------------------------
# Agent helpers (hc terminals addressed by name)
# ---------------------------------------------------------------------------

# agent_state <name>: print live, finished or none.
agent_state() {
  local out st
  out="$(hc_json get "$1" 2>/dev/null)" || {
    echo none
    return 0
  }
  st="$(jq -r '.state // "none"' <<<"$out" 2>/dev/null)" || st=none
  case "$st" in
    live | finished) echo "$st" ;;
    *) echo none ;;
  esac
}

# wait_idle <name> <timeout-seconds>: poll `hc get` until status.state is
# "idle". Returns 0 once idle, 1 on timeout, 2 if the terminal finished first.
# LOH_POLL (default 1) is the pause between polls in seconds.
wait_idle() {
  local name="$1" timeout="$2" deadline out st fin
  deadline=$((SECONDS + timeout))
  while :; do
    out="$(hc_json get "$name" 2>/dev/null)" || out=""
    st="$(jq -r '.status.state // ""' <<<"$out" 2>/dev/null)" || st=""
    [[ "$st" == "idle" ]] && return 0
    fin="$(jq -r '.state // ""' <<<"$out" 2>/dev/null)" || fin=""
    [[ "$fin" == "finished" ]] && return 2
    ((SECONDS >= deadline)) && return 1
    sleep "${LOH_POLL:-1}"
  done
}

# agent_crew <name>: print the terminal's crew label ("" if none).
agent_crew() {
  hc_json get "$1" 2>/dev/null | jq -r '(.labels // {})
    | if type == "array"
      then (map(select(type == "string" and test("="))
                | capture("^(?<k>[^=]+)=(?<v>.*)$") | {(.k): .v}) | add // {})
      else . end
    | .crew // ""' 2>/dev/null || true
}

# start_and_prompt <name> <prompt> <hc run args...>: run the terminal, wait
# for idle, then send the prompt. If the agent never reaches idle, the prompt
# is not sent (a startup dialog would eat it) and this dies with guidance.
start_and_prompt() {
  local name="$1" prompt="$2" timeout="${LOH_START_TIMEOUT:-60}" rc=0
  shift 2
  need hc
  hc run "$@" >/dev/null
  wait_idle "$name" "$timeout" || rc=$?
  case "$rc" in
    0) ;;
    2) die "$name exited before it was ready (check the agent name and flags), so no prompt was sent. Inspect it with: hc read $name" ;;
    *) die "$name did not reach idle within ${timeout}s, so no prompt was sent. Inspect it with: hc read $name" ;;
  esac
  hc send "$name" "$prompt"
}

# ---------------------------------------------------------------------------
# Resource classes: who may have how much of the CPU
# ---------------------------------------------------------------------------
#
# Work with a deadline (herdr-app's render, the desktop, the agents Matt types
# to, the listener) is left where it starts. The rest is started in a systemd
# user scope, inside one slice per class, and the kernel holds the class to
# its rule whatever runs in it:
#
#   batch  loh_batch.slice  coders, the reviewer and all they start (tests,
#                           builds, review helpers), one scope each. Capped
#                           at LOH_BATCH_QUOTA (200%: two threads' worth), each
#                           scope at LOH_BATCH_SCOPE_QUOTA (half the class's),
#                           but the reviewer's at LOH_BATCH_REVIEWER_QUOTA (the
#                           whole of it: its helpers run whole suites, and it
#                           is one scope), and at a fifth of the usual weight
#                           when CPUs are short.
#   voice  loh_voice.slice  what makes voices (piper) and what transcribes
#                           them (the listener's worker; the listener itself
#                           only reads the microphone and decides, and is
#                           left where it starts). Capped at LOH_VOICE_QUOTA
#                           (400%), at the usual weight.
#
# The cap is what keeps the rest of the machine free, and it is low because a
# laptop slows every core as more of them work: docs/load-test.md has the
# renders measured at 400%, 300% and 200%. A scope has a cap of its own because
# the class's is spent by whoever asks first: one suite of eight workers used
# all of it early in each 100 ms, and a narrow test run beside it took four
# times as long. The weight is on the
# slice, not on its scopes, because a weight only counts against a cgroup's
# siblings: the slices sit beside app.slice, where herdr-app is, and the
# scopes of one class share its part evenly. `nice` cannot do this: it orders
# only the processes of one cgroup.
#
# LOH_CLASSES=off starts everything where it is, as do a machine without
# systemd-run and a session without a systemd user manager; those two say so
# once a session.

# _class_off <why>: say once a session that the classes are off.
_class_off() {
  local mark="${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}/loh-classes-off"
  [[ ! -e "$mark" ]] || return 0
  : >"$mark" 2>/dev/null || true
  printf 'loh: resource classes are off (%s): coders, reviewers and voices run with no CPU cap\n' "$1" >&2
}

# class_rules <class> [half|whole]: set CLASS_SLICE, CLASS_RULES (systemd
# properties of the slice) and CLASS_SCOPE_RULES (of a scope in it) for that
# class, or die. A batch scope has half the class's cap, or with `whole` (the
# reviewer) all of it.
class_rules() {
  local quota each share="${2:-half}"
  [[ "$share" == half || "$share" == whole ]] || die "a scope's share is half or whole, got: $share"
  CLASS_SCOPE_RULES=()
  case "$1" in
    batch)
      quota="${LOH_BATCH_QUOTA:-200%}"
      [[ "$quota" =~ ^[1-9][0-9]*%$ ]] || die "LOH_BATCH_QUOTA must be a percentage like 200%, got: $quota"
      if [[ "$share" == whole ]]; then
        each="${LOH_BATCH_REVIEWER_QUOTA:-$quota}"
        [[ "$each" =~ ^[1-9][0-9]*%$ ]] || die "LOH_BATCH_REVIEWER_QUOTA must be a percentage like 200%, got: $each"
      else
        each="${LOH_BATCH_SCOPE_QUOTA:-$((${quota%\%} / 2))%}"
        [[ "$each" =~ ^[1-9][0-9]*%$ ]] || die "LOH_BATCH_SCOPE_QUOTA must be a percentage like 100%, got: $each"
      fi
      CLASS_RULES=(CPUWeight=20 "CPUQuota=$quota")
      CLASS_SCOPE_RULES=("CPUQuota=$each")
      ;;
    voice)
      quota="${LOH_VOICE_QUOTA:-400%}"
      [[ "$quota" =~ ^[1-9][0-9]*%$ ]] || die "LOH_VOICE_QUOTA must be a percentage like 400%, got: $quota"
      CLASS_RULES=("CPUQuota=$quota")
      ;;
    *) die "no such class: $1" ;;
  esac
  CLASS_SLICE="loh_$1.slice"
}

# class_why_off: print why the classes cannot be used, or nothing when they can.
class_why_off() {
  if [[ "${LOH_CLASSES:-on}" == off ]]; then
    echo "LOH_CLASSES=off"
  elif ! command -v systemd-run >/dev/null 2>&1 || ! command -v systemctl >/dev/null 2>&1; then
    echo "systemd-run is not installed"
  fi
}

# class_argv <class> <name> [half|whole]: set CLASS_ARGV to the words that, put
# before a command, start it in a new scope of that class named for <name>,
# with that share of the class's cap (class_rules); empty when
# the classes are off, so the command then runs as it is. The class's rule is
# set on its slice each time (it takes a few milliseconds), which is also how
# a session with no user manager is found.
class_argv() {
  local class="$1" name="$2" why rule
  CLASS_ARGV=()
  class_rules "$class" "${3:-half}"
  [[ "$name" =~ ^[A-Za-z0-9_.-]+$ ]] || die "a scope cannot be named: $name"
  why="$(class_why_off)"
  if [[ -n "$why" ]]; then
    [[ "$why" == LOH_CLASSES=off ]] || _class_off "$why"
    return 0
  fi
  if ! systemctl --user set-property --runtime "$CLASS_SLICE" "${CLASS_RULES[@]}" >/dev/null 2>&1; then
    _class_off "systemd's user manager cannot be reached"
    return 0
  fi
  rm -f "${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}/loh-classes-off"
  # A name of its own each time: a scope lives for as long as anything started
  # in it does, so an earlier one of the same agent may still be there.
  CLASS_ARGV=(systemd-run --user --scope --quiet "--slice=$CLASS_SLICE"
    "--unit=loh-$class-$name-$(date +%s)-$$")
  for rule in ${CLASS_SCOPE_RULES[@]+"${CLASS_SCOPE_RULES[@]}"}; do
    CLASS_ARGV+=(-p "$rule")
  done
  CLASS_ARGV+=(--)
}

# in_class <class> <name> -- <command...>: run the command in that class.
in_class() {
  local class="$1" name="$2"
  [[ "${3:-}" == -- ]] || die "in_class: usage: in_class <class> <name> -- <command...>"
  shift 3
  class_argv "$class" "$name"
  "${CLASS_ARGV[@]}" "$@"
}

# ---------------------------------------------------------------------------
# Crew names: larceny's docs/crew-resolution.md
# ---------------------------------------------------------------------------

# _crew_key <key>: print the key's resolved value and return 0, or return 1
# when no repo sets it. Repos are tried in manifest order. A repo's own
# .larceny/config.md wins; else, when that file says `crew: global`, the
# global file (LARCENY_CONFIG_DIR or ~/.config/larceny/global-config.md).
# Both files are read on every call. Needs manifest_load first.
_crew_key() {
  local key="$1" i cfg v mode
  local global="${LARCENY_CONFIG_DIR:-$HOME/.config/larceny}/global-config.md"
  for i in "${!REPO_NAMES[@]}"; do
    cfg="$(repo_dir "$i")/.larceny/config.md"
    [[ -r "$cfg" ]] || continue
    v="$(config_values "$cfg" "$key" | head -n 1)"
    if [[ -n "$v" ]]; then
      printf '%s' "$v"
      return 0
    fi
    mode="$(config_values "$cfg" crew | head -n 1)"
    if [[ "$mode" == global* && -r "$global" ]]; then
      v="$(config_values "$global" "$key" | head -n 1)"
      if [[ -n "$v" ]]; then
        printf '%s' "$v"
        return 0
      fi
    fi
  done
  return 1
}

# crew_load: resolve the crew into globals. Needs manifest_load first.
#   CREW_COORDINATOR CREW_REVIEWER CREW_ADVISOR CREW_TEACHER CREW_PERSON
#   CREW_CODERS[] (the coders in roster order, without the coordinator)
# Shipped names when nothing sets a key; CREW_PERSON is empty then.
# shellcheck disable=SC2034 # read by the commands that source this file
crew_load() {
  local v roster name first=1
  CREW_COORDINATOR="Scofield"
  CREW_CODERS=(Sucre Mahone Sheba Whip)
  CREW_REVIEWER="Amy"
  CREW_ADVISOR="Yoda"
  CREW_TEACHER="Sara"
  CREW_PERSON=""
  if v="$(_crew_key coders)" && [[ "$v" != default ]]; then
    CREW_CODERS=()
    IFS=',' read -r -a roster <<<"$v"
    for name in "${roster[@]}"; do
      name="$(_manifest_value "$name")"
      [[ -n "$name" ]] || continue
      if [[ -n "$first" ]]; then
        CREW_COORDINATOR="$name"
        first=""
      else
        CREW_CODERS+=("$name")
      fi
    done
  fi
  if v="$(_crew_key reviewer)" && [[ "$v" != default ]]; then CREW_REVIEWER="$v"; fi
  if v="$(_crew_key advisor)" && [[ "$v" != default ]]; then CREW_ADVISOR="$v"; fi
  if v="$(_crew_key teacher)" && [[ "$v" != default ]]; then CREW_TEACHER="$v"; fi
  if v="$(_crew_key person)"; then CREW_PERSON="$v"; fi
  return 0
}

# agent_name <name>: the herdr terminal name for a crew name (lower case).
# Dies when the result is not a plain name hc can take.
agent_name() {
  local n="${1,,}"
  [[ "$n" =~ ^[a-z0-9][a-z0-9._-]*$ ]] || die "crew name '$1' cannot be a terminal name (letters, digits, '.', '_' and '-' only)"
  printf '%s' "$n"
}

# Uploads: the photos and videos Matt attaches in the office (`loh upload`),
# kept in <root>/.loh/uploads/<YYYY-MM-DD>/ for UPLOAD_KEEP_DAYS days.
UPLOAD_KEEP_DAYS=30

# upload_pictures_dir <workspace root>: where the office's small pictures of the
# uploads are. herdr's image() loads only from inside herdr-app's folder, so they
# cannot sit beside the uploads. The office derives the same path from an
# upload's own (picturesOf in chat.js).
upload_pictures_dir() {
  printf '%s/crew-office-uploads/%s\n' "${HERDR_APP_HOME:-$HOME/.config/herdr-app}" \
    "$(printf '%s' "$1" | LC_ALL=C tr -cs 'A-Za-z0-9' '-')"
}

# clean_uploads <workspace root>: delete the day folders older than
# UPLOAD_KEEP_DAYS days, and their pictures. Only folders named as a date go.
clean_uploads() {
  local up="$1/.loh/uploads" cutoff dir day pictures
  [[ -d "$up" ]] || return 0
  cutoff="$(date -d "$UPLOAD_KEEP_DAYS days ago" +%F 2>/dev/null || date -v-"$UPLOAD_KEEP_DAYS"d +%F)" || return 0
  pictures="$(upload_pictures_dir "$1")"
  for dir in "$up"/*/ "$pictures"/*/; do
    dir="${dir%/}"
    day="${dir##*/}"
    [[ "$day" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ && "$day" < "$cutoff" && -d "$dir" && ! -L "$dir" ]] || continue
    rm -rf -- "$dir" 2>/dev/null || true
  done
}

# claude_session_dir <cwd>: print the folder where Claude Code keeps the
# sessions of an agent that runs in <cwd>: every non-alphanumeric character of
# the cwd becomes "-", under ${LOH_CLAUDE_PROJECTS:-~/.claude/projects}.
claude_session_dir() {
  printf '%s/%s\n' "${LOH_CLAUDE_PROJECTS:-$HOME/.claude/projects}" \
    "$(printf '%s' "$1" | sed 's/[^A-Za-z0-9]/-/g')"
}

# end_terminal <name>: `hc kill` the terminal, then wait until `hc get` shows
# it is no longer live, so Claude Code's last write to the session file has
# landed before anything copies it. Waits LOH_KILL_WAIT seconds (default 20),
# looking every LOH_KILL_POLL seconds (default 0.2). A terminal that cannot be
# looked up any more counts as finished. On a timeout it says so on stderr and
# returns 0: the caller archives what is there.
end_terminal() {
  local name="$1" wait="${LOH_KILL_WAIT:-20}" poll="${LOH_KILL_POLL:-0.2}"
  local deadline state
  hc kill "$name" >/dev/null
  deadline=$((SECONDS + wait))
  while :; do
    state="$(hc_json get "$name" 2>/dev/null | jq -r '.state // ""' 2>/dev/null)" || state=""
    [[ "$state" != "live" ]] && return 0
    if ((SECONDS >= deadline)); then
      echo "loh: $name did not finish within ${wait}s of the kill; archiving what is written so far" >&2
      return 0
    fi
    sleep "$poll"
  done
}

# _tree_listing <dir>: one "path size" line per file under <dir>, sorted.
_tree_listing() {
  (
    cd "$1" || exit 1
    find . -type f | LC_ALL=C sort | while IFS= read -r f; do
      printf '%s %s\n' "$f" "$(wc -c <"$f" | tr -d ' ')"
    done
  )
}

# archive_transcript <name> <cwd> <task>: copy a coder's whole session folder
# to <workspace>/.loh/transcripts/<name>-<repo>-<ticket>/ (-2, -3 ... when the
# name is taken), check the copy has the same files and sizes, and only then
# remove the source. The source is removed only when the coder's cwd is inside
# <workspace>/.worktrees/ (no ".." in it), so the folders of the coordinator,
# the reviewer or the main repo are never touched. Needs manifest_load.
# Returns 0 when there was nothing to copy or the archive is made, 1 when the
# copy failed (the source is then left alone).
archive_transcript() {
  local name="$1" cwd="$2" task="$3"
  local wt="$WS_ROOT/.worktrees/" src label dest base n=2 safe=""
  if [[ -z "$cwd" ]]; then
    echo "no folder recorded for $name; no transcript to archive"
    return 0
  fi
  src="$(claude_session_dir "$cwd")"
  if [[ ! -d "$src" ]]; then
    echo "no transcript folder for $name; nothing to archive"
    return 0
  fi
  [[ "$cwd" == "$wt"?* && "$cwd" != *..* ]] && safe=1
  label="$name"
  if [[ "$task" == *"#"* ]]; then
    label="$name-${task%%#*}-${task#*#}"
  fi
  label="$(printf '%s' "$label" | sed 's/[^A-Za-z0-9._-]/-/g')"
  base="$WS_ROOT/.loh/transcripts/$label"
  dest="$base"
  if ! mkdir -p "$WS_ROOT/.loh/transcripts" 2>/dev/null; then
    echo "loh: cannot make $WS_ROOT/.loh/transcripts; the source is left at $src" >&2
    return 1
  fi
  until mkdir "$dest" 2>/dev/null; do
    dest="$base-$n"
    n=$((n + 1))
    if ((n > 1000)); then
      echo "loh: cannot find a free archive name under $base; the source is left at $src" >&2
      return 1
    fi
  done
  if ! cp -a "$src/." "$dest/" 2>/dev/null ||
    [[ "$(_tree_listing "$src")" != "$(_tree_listing "$dest")" ]]; then
    rm -rf "$dest"
    echo "loh: copying $src failed or did not verify; the source is left at $src" >&2
    return 1
  fi
  if [[ -n "$safe" ]]; then
    rm -rf "$src"
  else
    echo "loh: $name ran outside $wt; the source is left at $src"
  fi
  echo "archived $name's transcript to $dest"
}

# chime_play: the Linux sound, in the background with output discarded, so a
# missing player or sound never delays or breaks a notice: canberra-gtk-play with
# the freedesktop "message-new-instant" sound, else pw-play, else paplay with that
# sound's file (LOH_CHIME_FILE changes the path; used by tests).
chime_play() {
  local file="${LOH_CHIME_FILE:-/usr/share/sounds/freedesktop/stereo/message-new-instant.oga}"
  if command -v canberra-gtk-play >/dev/null 2>&1; then
    (canberra-gtk-play -i message-new-instant </dev/null >/dev/null 2>&1 &)
  elif [[ -f "$file" ]] && command -v pw-play >/dev/null 2>&1; then
    (pw-play "$file" </dev/null >/dev/null 2>&1 &)
  elif [[ -f "$file" ]] && command -v paplay >/dev/null 2>&1; then
    (paplay "$file" </dev/null >/dev/null 2>&1 &)
  fi
  return 0
}

# chime_alone: the sound with no desktop notice (an office toast is shown instead):
# chime_play on Linux, afplay with the Glass sound on macOS, else a bell on stdout.
chime_alone() {
  if command -v osascript >/dev/null 2>&1; then
    (afplay /System/Library/Sounds/Glass.aiff </dev/null >/dev/null 2>&1 &)
  elif command -v canberra-gtk-play >/dev/null 2>&1 || command -v pw-play >/dev/null 2>&1 || command -v paplay >/dev/null 2>&1; then
    chime_play
  else
    printf '\a'
  fi
  return 0
}

# ---------------------------------------------------------------------------
# Voice: Read aloud, each agent's voice and who is speaking
# ---------------------------------------------------------------------------

# The confirmed voices, "<name> <she|he> <voice>". A voice is written without
# its "-medium" quality suffix; voice_model adds it back.
LOH_VOICE_DEFAULTS="opemipo she en_US-amy
amy she en_GB-jenny_dioco
sara she en_US-lessac
sheba she en_US-kristin
maya she en_GB-cori
scofield he en_US-ryan
yoda he en_GB-alan
sucre he en_US-joe
mahone he en_US-john
whip he en_GB-northern_english_male"

# For a name with no line and no default: he, and the first male voice.
LOH_VOICE_FALLBACK="he en_US-ryan"

# voices_dir: the folder with piper's voice models.
voices_dir() { printf '%s\n' "${LOH_VOICES_DIR:-$HOME/.local/share/voice/voices}"; }

# voice_short <voice>: the voice as loh writes it, without "-medium".
voice_short() { printf '%s\n' "${1%-medium}"; }

# voice_model <voice>: the path of the voice's model file. A voice with no
# quality suffix is a "-medium" one.
voice_model() {
  local v="$1"
  [[ "$v" =~ -(x_low|low|medium|high)$ ]] || v="$v-medium"
  printf '%s/%s.onnx\n' "$(voices_dir)" "$v"
}

# _voice_line <name> <lines>: print "<she|he> <voice>" of the first well-formed
# line for <name>, or fail.
_voice_line() {
  local n g v rest
  while read -r n g v rest || [[ -n "$n" ]]; do
    if [[ "$n" == "$1" && "$g" =~ ^(she|he)$ && "$v" =~ ^[A-Za-z0-9_-]+$ && -z "$rest" ]]; then
      printf '%s %s\n' "$g" "$(voice_short "$v")"
      return 0
    fi
  done <<<"$2"
  return 1
}

# voice_of <workspace root> <lower-case name>: print "<she|he> <voice>": the
# line in .loh/voices, else the default for that name, else the fallback.
voice_of() {
  local saved=""
  [[ ! -f "$1/.loh/voices" ]] || saved="$(cat "$1/.loh/voices")"
  _voice_line "$2" "$saved" || _voice_line "$2" "$LOH_VOICE_DEFAULTS" || printf '%s\n' "$LOH_VOICE_FALLBACK"
}

# voice_setting <workspace root>: print on or off, the Read aloud switch
# (<root>/.loh/voice, written by `loh voice`). Off unless the file says on.
voice_setting() {
  local v=""
  if [[ -f "$1/.loh/voice" ]]; then
    read -r v _ <"$1/.loh/voice" || true
  fi
  [[ "$v" == on ]] && { echo on; return 0; }
  echo off
}

# wake_setting <workspace root>: print on or off, the wake word's switch
# (<root>/.loh/wake-word, written by `loh wake-word`). Off unless it says on.
wake_setting() {
  local v=""
  if [[ -f "$1/.loh/wake-word" ]]; then
    read -r v _ <"$1/.loh/wake-word" || true
  fi
  [[ "$v" == on ]] && { echo on; return 0; }
  echo off
}

# wake_alive <workspace root>: true while a listener process of the wake word
# lives (it holds .loh/wake/worker.lock), listening or not.
wake_alive() {
  local lock="$1/.loh/wake/worker.lock"
  [[ -f "$lock" ]] && command -v flock >/dev/null 2>&1 && ! flock -n "$lock" true
}

# wake_running <workspace root>: true while the wake word's listener lives and
# is not stuck. Once it listens it writes .loh/wake/heartbeat ("<time> <lag>")
# every second; one older than LOH_WAKE_BEAT_MAX seconds (default 10) means a
# listener that is frozen, or whose microphone gives nothing. A listener that
# is still starting has no heartbeat yet, and counts.
wake_running() {
  local beat="$1/.loh/wake/heartbeat" at=""
  wake_alive "$1" || return 1
  [[ -f "$beat" ]] || return 0
  read -r at _ <"$beat" 2>/dev/null || true
  [[ "$at" =~ ^[0-9]+$ ]] || return 0
  (($(date +%s) - at <= ${LOH_WAKE_BEAT_MAX:-10}))
}

# wake_state <workspace root>: print off, on (the switch is on and a listener
# runs) or down (on, with no listener).
wake_state() {
  if [[ "$(wake_setting "$1")" != on ]]; then
    echo off
  elif wake_running "$1"; then
    echo on
  else
    echo down
  fi
}

# The office's marks for a message said by wake word: listening, then thinking,
# then (speaking_name below) speaking.

# listening_name <workspace root>: print who the wake word is hearing a message
# for, or nothing. .loh/listening ("<name> <time>") counts only while a listener
# lives, and for LOH_LISTENING_MAX seconds (default 120, longer than any
# message), so a dead or stuck listener cannot leave the mark up.
listening_name() {
  local name="" since="" outcome="" max="${LOH_LISTENING_MAX:-120}"
  [[ -f "$1/.loh/listening" ]] && wake_running "$1" || return 0
  read -r name since outcome _ <"$1/.loh/listening" 2>/dev/null || true
  [[ "$name" =~ ^[a-z0-9][a-z0-9._-]*$ && "$since" =~ ^[0-9]{1,12}$ ]] || return 0
  [[ -z "$outcome" ]] || return 0 # sent or failed: listening_outcome has it
  (($(date +%s) - since <= max)) || return 0
  printf '%s\n' "$name"
}

# listening_outcome <workspace root>: how the last message ended, as "<name>
# sent" or "<name> failed", or nothing. .loh/listening ("<name> <time> sent|failed")
# counts only while a listener lives, and for LOH_OUTCOME_MAX seconds (default 3:
# the office tints the ear for 1 s or 2 s from when it sees it, and pings every
# 2 s), so a stale outcome never stays up.
listening_outcome() {
  local name="" since="" outcome="" max="${LOH_OUTCOME_MAX:-3}"
  [[ -f "$1/.loh/listening" ]] && wake_running "$1" || return 0
  read -r name since outcome _ <"$1/.loh/listening" 2>/dev/null || true
  [[ "$name" =~ ^[a-z0-9][a-z0-9._-]*$ && "$since" =~ ^[0-9]{1,12}$ ]] || return 0
  [[ "$outcome" == sent || "$outcome" == failed ]] || return 0
  (($(date +%s) - since <= max)) || return 0
  printf '%s %s\n' "$name" "$outcome"
}

# conversation_name <workspace root>: print who the wake word's open
# conversation is with, or nothing. .loh/conversation ("<name>") counts only
# while a listener lives.
conversation_name() {
  local name=""
  [[ -f "$1/.loh/conversation" ]] && wake_running "$1" || return 0
  read -r name _ <"$1/.loh/conversation" 2>/dev/null || true
  [[ "$name" =~ ^[a-z0-9][a-z0-9._-]*$ ]] || return 0
  printf '%s\n' "$name"
}

# conversation_end <workspace root> [<name>]: close the wake word's conversation,
# or only one with <name>.
conversation_end() {
  [[ -z "${2:-}" || "$(cat "$1/.loh/conversation" 2>/dev/null)" == "$2" ]] || return 0
  rm -f "$1/.loh/conversation"
}

# thinking_names <workspace root>: print each agent that has a spoken message to
# answer, one a line. .loh/thinking/<name> holds the time it was sent (and
# "reading" once its reply is queued to be read). It is removed when the reply
# starts being read, or the turn ends; after LOH_THINKING_MAX seconds (default
# 900) it no longer counts, whatever became of it.
thinking_names() {
  local f since now max="${LOH_THINKING_MAX:-900}"
  now="$(date +%s)"
  for f in "$1"/.loh/thinking/*; do
    [[ -f "$f" && "${f##*/}" =~ ^[a-z0-9][a-z0-9._-]*$ ]] || continue
    since=""
    read -r since _ <"$f" 2>/dev/null || true
    [[ "$since" =~ ^[0-9]{1,12}$ ]] || continue
    ((now - since <= max)) || continue
    printf '%s\n' "${f##*/}"
  done
}

# thinking_done <workspace root> <name>: take that agent's thinking mark down.
thinking_done() { rm -f "$1/.loh/thinking/$2"; }

# thinking_read <workspace root> <name>: take the mark down if its reply was on
# its way to be read ("reading"): it is being read now, or never will be. The
# mark of a message still waiting for its reply stays.
thinking_read() {
  local since="" reading=""
  [[ -f "$1/.loh/thinking/$2" ]] || return 0
  read -r since reading _ <"$1/.loh/thinking/$2" 2>/dev/null || true
  [[ "$reading" != reading ]] || thinking_done "$1" "$2"
}

# speaking_name <workspace root>: print the agent whose voice is playing, or
# nothing. .loh/speaking only counts while the player (`loh speak`'s worker)
# holds its lock, so a file left by a player that died is ignored. The look
# takes the queue lock first, so it never gets in the way of a player that is
# starting.
speaking_name() {
  local f="$1/.loh/speaking" dir="$1/.loh/speak" name=""
  [[ -s "$f" && -d "$dir" ]] || return 0
  if command -v flock >/dev/null 2>&1; then
    # The inner flock succeeds only when no player holds its lock.
    ! flock "$dir/lock" flock -n "$dir/worker.lock" true || return 0
  fi
  read -r name _ <"$f" 2>/dev/null || true
  [[ "$name" =~ ^[a-z0-9][a-z0-9._-]*$ ]] || return 0
  printf '%s\n' "$name"
}
