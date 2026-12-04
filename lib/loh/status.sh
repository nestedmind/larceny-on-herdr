# shellcheck shell=bash
# loh status [--json]: one line per crew agent.
# loh status --repos: the manifest's repos as a JSON array (name, path, branch,
# github), in manifest order. The office mod reads the repo rooms from this, so
# the manifest is still parsed in one place (manifest_load).
# loh status --settings: the manifest's office settings as a JSON object
# ({"idle_minutes": 3}); the office reads the idle time from here.
#
# loh status --merged <pr> <github>: the same label flip for the one agent whose pr
# label is <pr> and whose task repo is <github>, as merged, with no gh call.
# `loh gh <persona> pr merge` runs it after a successful merge.
#
# loh status --prs: ask GitHub whether the pull request of each crew agent that
# has a `pr` label is still open. A merged or closed one has its `pr` label
# cleared (hc label <agent> pr=), so the agent stops waiting on review. This
# catches a merge or close done by someone else: the coder's own `gh pr merge`
# or `gh pr close` is caught by hooks/status-card.sh. Prints a JSON array of the
# labels it cleared ({name, pr, state}). One `gh pr view` per agent with a pr
# label, none for the rest; a failed call keeps the label. The office runs it
# every few minutes, never per render.
#
# Lists this workspace's terminals with `hc ls --label crew=<name>`, then reads
# each one with `hc get` for its labels (role, task, step, pr, round,
# with_matt) and its herdr state (and kind when blocked).
set -euo pipefail
# shellcheck source=lib/loh/lock.sh
source "$(dirname "${BASH_SOURCE[0]}")/lock.sh"

usage() { echo "Usage: loh status [--json | --repos | --settings | --classes | --prs | --merged <pr> <github>]" >&2; }

json=""
repos=""
settings=""
classes=""
prs=""
only_pr=""
only_github=""
case "${1:-}" in
  "") ;;
  --repos)
    repos=1
    shift
    ;;
  --settings)
    settings=1
    shift
    ;;
  --classes)
    classes=1
    shift
    ;;
  --prs)
    prs=1
    shift
    ;;
  --merged)
    # loh status --merged <pr> <github>: `loh gh` calls this after a merge it made, so
    # the label flip below does not wait for the next --prs. No gh call: the merge
    # just succeeded.
    [[ $# -eq 3 && "$2" =~ ^[0-9]+$ ]] || {
      usage
      exit 2
    }
    prs=1
    only_pr="$2"
    only_github="$3"
    shift 3
    ;;
  --json)
    json=1
    shift
    ;;
  *)
    usage
    exit 2
    ;;
esac
if [[ $# -gt 0 ]]; then
  usage
  exit 2
fi

# class_line <class>: "<class> <slice> weight <n|default> cap <percent|none>
# [each scope <percent> reviewer <percent>] scopes <live scopes>". The weight
# and the cap are as systemd has them now; a scope's cap is what the next one
# will be given.
class_line() {
  local weight="" quota="" key value cap=none scopes each=""
  class_rules "$1"
  while IFS='=' read -r key value; do
    case "$key" in
      CPUWeight) weight="$value" ;;
      CPUQuotaPerSecUSec) quota="$value" ;;
    esac
  done < <(systemctl --user show "$CLASS_SLICE" -p CPUWeight -p CPUQuotaPerSecUSec 2>/dev/null)
  [[ "$weight" =~ ^[0-9]+$ ]] || weight=default
  # CPU seconds a second of the clock: "8s" is 800%, "500ms" is 50%.
  if [[ "$quota" =~ ^([0-9]+)s$ ]]; then
    cap="$((BASH_REMATCH[1] * 100))%"
  elif [[ "$quota" =~ ^([0-9]+)ms$ ]]; then
    cap="$((BASH_REMATCH[1] / 10))%"
  elif [[ "$quota" =~ ^([0-9]+)\.([0-9])[0-9]*s$ ]]; then
    cap="$((BASH_REMATCH[1] * 100 + BASH_REMATCH[2] * 10))%"
  fi
  scopes="$(systemctl --user list-units --type=scope --state=active --no-legend --plain "loh-$1-*" 2>/dev/null | grep -c . || true)"
  if [[ ${#CLASS_SCOPE_RULES[@]} -gt 0 ]]; then
    each=" each scope ${CLASS_SCOPE_RULES[0]#CPUQuota=}"
    class_rules "$1" whole
    each+=" reviewer ${CLASS_SCOPE_RULES[0]#CPUQuota=}"
  fi
  printf '%s %s weight %s cap %s%s scopes %s\n' "$1" "$CLASS_SLICE" "$weight" "$cap" "$each" "$scopes"
}

# --classes: whether the resource classes (class_argv in common.sh) are in
# force. Their rules are set first, as every start of a coder sets them, and
# then read back from systemd.
if [[ -n "$classes" ]]; then
  why="$(class_why_off)"
  if [[ -z "$why" ]]; then
    for class in batch voice; do
      class_rules "$class"
      systemctl --user set-property --runtime "$CLASS_SLICE" "${CLASS_RULES[@]}" >/dev/null 2>&1 ||
        why="systemd's user manager cannot be reached"
    done
  fi
  if [[ -n "$why" ]]; then
    echo "classes off ($why)"
    exit 0
  fi
  echo "classes on"
  class_line batch
  class_line voice
  exit 0
fi

need jq

if [[ -n "$settings" ]]; then
  manifest_load
  jq -cn --argjson idle "$WS_IDLE_MINUTES" '{idle_minutes: $idle}'
  exit 0
fi

if [[ -n "$repos" ]]; then
  manifest_load
  for i in "${!REPO_NAMES[@]}"; do
    jq -cn --arg name "${REPO_NAMES[i]}" --arg path "${REPO_PATHS[i]}" \
      --arg branch "${REPO_BRANCHES[i]}" --arg github "${REPO_GITHUBS[i]}" \
      '{name: $name, path: $path, branch: $branch, github: $github}'
  done | jq -s '.'
  exit 0
fi

if [[ -n "$prs" ]]; then
  manifest_load
  crew="$WS_NAME"
  listing="$(hc_json ls --label "crew=$crew")" || die "hc ls failed"
  tmo=()
  if command -v timeout >/dev/null 2>&1; then tmo=(timeout 10); fi
  cleared=()
  while IFS= read -r addr; do
    [[ -n "$addr" ]] || continue
    info="$(hc_json get "$addr")" || continue
    IFS=$'\t' read -r name pr task < <(jq -r '[.name, (.labels.pr // ""), (.labels.task // "")] | @tsv' <<<"$info")
    [[ -n "$pr" && "$task" == *"#"* ]] || continue
    github=""
    for i in "${!REPO_NAMES[@]}"; do
      [[ "${REPO_NAMES[i]}" == "${task%%#*}" ]] && github="${REPO_GITHUBS[i]}"
    done
    [[ -n "$github" ]] || continue
    if [[ -n "$only_pr" ]]; then
      [[ "$pr" == "$only_pr" && "$github" == "$only_github" ]] || continue
      state=MERGED
    else
      state="$("${tmo[@]}" gh pr view "$pr" -R "$github" --json state --jq .state 2>/dev/null)" || continue
    fi
    case "$state" in
      MERGED | CLOSED)
        hc label "$addr" "pr=" "prdone=1" "prstate=${state,,}" >/dev/null 2>&1 || continue
        cleared+=("$(jq -cn --arg n "$name" --arg p "$pr" --arg s "$state" '{name: $n, pr: $p, state: $s}')")
        ;;
    esac
  done < <(jq -r '.terminals[]?.address' <<<"$listing")
  if ((${#cleared[@]} == 0)); then echo '[]'; else printf '%s\n' "${cleared[@]}" | jq -sc '.'; fi
  exit 0
fi

crew="$(crew_name)"
listing="$(hc_json ls --label "crew=$crew")" || die "hc ls failed"

rows=()
while IFS= read -r addr; do
  [[ -n "$addr" ]] || continue
  info="$(hc_json get "$addr")" || continue
  rows+=("$(jq -c '{
      name: .name,
      address: .address,
      role: (.labels.role // null),
      task: (.labels.task // null),
      state: (.status.state // "unknown"),
      kind: (.status.kind // null),
      step: (.labels.step // null),
      pr: (.labels.pr // null),
      round: (.labels.round // null),
      with_matt: ((.labels.with_matt // "") == "1")
    }' <<<"$info")")
done < <(jq -r '.terminals[]?.address' <<<"$listing")

if ((${#rows[@]} == 0)); then
  agents='[]'
else
  agents="$(printf '%s\n' "${rows[@]}" | jq -s 'sort_by(.name)')"
fi

if [[ -n "$json" ]]; then
  jq '.' <<<"$agents"
  exit 0
fi

if [[ "$agents" == '[]' ]]; then
  echo "no crew agents are running for $crew"
  exit 0
fi

jq -r '.[] | [
    .name,
    (.role // "-"),
    (.task // "-"),
    (if .kind then "\(.state) (\(.kind))" else .state end),
    (.step // "-"),
    (if .pr then "PR #\(.pr)" else "-" end),
    (if .round then "round \(.round)" else "-" end),
    (if .with_matt then "with Matt" else "" end)
  ] | @tsv' <<<"$agents" |
  while IFS=$'\t' read -r name role task state step pr round matt; do
    line="$(printf '%-10s %-9s %-9s %-20s %-24s %-7s %-8s %s' \
      "$name" "$role" "$task" "$state" "$step" "$pr" "$round" "$matt")"
    printf '%s\n' "${line%"${line##*[![:space:]]}"}"
  done
