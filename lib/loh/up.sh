# shellcheck shell=bash
# loh up: start the workspace's standing agents, the coordinator and the
# reviewer (scofield and amy unless the crew config names others, see loh
# crew), unless they are already live. Usage: loh up
set -euo pipefail
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

if [[ $# -gt 0 ]]; then
  echo "Usage: loh up" >&2
  exit 2
fi

need hc
need jq
manifest_load
crew_load
COORD="$(agent_name "$CREW_COORDINATOR")"
REVIEWER="$(agent_name "$CREW_REVIEWER")"

# repo_summary: one line per repo for the founding prompts.
repo_summary() {
  local i
  for i in "${!REPO_NAMES[@]}"; do
    printf -- '- %s: %s (default branch %s, GitHub %s)\n' \
      "${REPO_NAMES[i]}" "$(repo_dir "$i")" "${REPO_BRANCHES[i]}" "${REPO_GITHUBS[i]}"
  done
}

# founding_prompt <role-skill> <role-line>
founding_prompt() {
  cat <<EOF
You are running in a herdr terminal for the workspace "$WS_NAME" (root $WS_ROOT). $2

Before anything else, load these with the Skill tool: $1 and larceny-on-herdr:herdr-runtime. The herdr-runtime skill overrides how you start, address and wait on other agents: follow it over larceny's subagent instructions.

The workspace's repos:
$(repo_summary)

The crew's terminals: coordinator $COORD, reviewer $REVIEWER.

Each repo keeps its own .larceny/config.md. Address other agents by name with \`loh say <name> "<text>"\`.
EOF
}

# standing_live <name>: return 0 (and say so) if <name> is live for this
# crew. Die if it is live for another crew: hc names are unique among live
# terminals, so a second one cannot be started. A finished terminal holding
# the name is removed; return 1 when the name is free to start.
standing_live() {
  local name="$1" crew
  case "$(agent_state "$name")" in
    live)
      crew="$(agent_crew "$name")"
      [[ "$crew" == "$WS_NAME" ]] ||
        die "$name is live for crew '${crew:-none}', not '$WS_NAME'; run loh down --all there first"
      echo "$name already live"
      return 0
      ;;
    finished) hc rm "$name" >/dev/null ;;
  esac
  return 1
}

# start_standing <name> <role> <agent> <skill> <role-line> <extra-args>
# <extra-args> is the manifest's raw string for this agent. It is split on
# whitespace with no quote handling, glob expansion or evaluation, and added
# after the fixed claude arguments. The reviewer runs test suites through its
# review helpers, so it is batch work (class_argv), with the class's whole cap
# for its one scope; the coordinator is typed to and stays where it starts.
start_standing() {
  local name="$1" role="$2" agent="$3" skill="$4" line="$5" raw="$6"
  local -a extra=()
  read -r -a extra <<<"$raw"
  ! standing_live "$name" || return 0
  CLASS_ARGV=()
  [[ "$role" != reviewer ]] || class_argv batch "$name" whole
  start_and_prompt "$name" "$(founding_prompt "$skill" "$line")" \
    --bg --no-parent --name "$name" --cwd "$WS_ROOT" \
    --label "crew=$WS_NAME" --label "role=$role" \
    -- ${CLASS_ARGV[@]+"${CLASS_ARGV[@]}"} claude --agent "$agent" --permission-mode "$WS_PANE_MODE" ${extra[@]+"${extra[@]}"}
  echo "started $name"
}

start_standing "$COORD" coordinator larceny:coordinator larceny:coordinator \
  "You are the coordinator: you write and dispatch tickets with \`loh spawn <coder> <repo> <ticket>\` and track the crew." \
  "$WS_SCOFIELD_ARGS"
start_standing "$REVIEWER" reviewer larceny:reviewer larceny:adversarial-review \
  "You are the reviewer: coders message you by name when a PR is ready, and you review it against its ticket." \
  "$WS_AMY_ARGS"

# The wake word's setting survives a restart: its listener is started again.
# `resume` does nothing while the setting is off.
if [[ -f "$LOH_ROOT/lib/loh/wake-word.sh" ]]; then
  bash "$LOH_ROOT/lib/loh/wake-word.sh" resume ||
    echo "loh: the wake word could not start listening again" >&2
fi

# loh watch (desktop notifications) runs as its own terminal. It is started
# only when this install has the command, and it is not a Claude session, so
# there is no idle wait and no prompt.
if [[ -f "$LOH_ROOT/lib/loh/watch.sh" ]]; then
  if ! standing_live loh-watch; then
    hc run --bg --no-parent --name loh-watch --cwd "$WS_ROOT" \
      --label "crew=$WS_NAME" --label "role=watch" \
      -- "$LOH_ROOT/bin/loh" watch "$WS_NAME" >/dev/null
    echo "started loh-watch"
  fi
fi
