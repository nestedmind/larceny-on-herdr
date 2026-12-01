# shellcheck shell=bash
# loh voices [--installed | <name> <she|he> <voice>]: each agent's gender and
# voice.
#
# With no argument it prints one line per agent, "<name> <she|he> <voice>": the
# crew of `loh crew`, then maya and opemipo, then any other name that was set.
# An agent with no line of its own shows its default; a name with no default
# (a renamed crew member) shows he and the first male voice.
#
# --installed prints "<she|he> <voice>" for each voice model in the voices
# folder (LOH_VOICES_DIR, default ~/.local/share/voice/voices). A model file
# does not say a gender: it is known for the default voices, and any other
# voice is listed as both.
#
# With three arguments it saves that agent's line in <workspace>/.loh/voices,
# one plain line per agent. The voice is taken with or without "-medium", must
# be installed, and is written without it.
set -euo pipefail
# shellcheck source=common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

usage() {
  echo "Usage: loh voices [<name> <she|he> <voice>] | loh voices --installed" >&2
  exit 2
}

# installed: the voice models, as loh writes them.
installed() {
  local f
  for f in "$(voices_dir)"/*.onnx; do
    [[ -e "$f" ]] || continue
    f="${f##*/}"
    voice_short "${f%.onnx}"
  done
}

case $# in
  0)
    need jq
    manifest_load
    crew_load
    names=()
    for n in "$CREW_COORDINATOR" "$CREW_REVIEWER" "$CREW_ADVISOR" "$CREW_TEACHER" \
      ${CREW_CODERS[@]+"${CREW_CODERS[@]}"} maya opemipo; do
      names+=("$(agent_name "$n")")
    done
    if [[ -f "$WS_ROOT/.loh/voices" ]]; then
      while read -r n _ || [[ -n "$n" ]]; do
        [[ "$n" =~ ^[a-z0-9][a-z0-9._-]*$ ]] && names+=("$n")
      done <"$WS_ROOT/.loh/voices"
    fi
    seen=" "
    for n in "${names[@]}"; do
      [[ "$seen" != *" $n "* ]] || continue
      seen+="$n "
      printf '%s %s\n' "$n" "$(voice_of "$WS_ROOT" "$n")"
    done
    ;;
  1)
    [[ "$1" == --installed ]] || usage
    while IFS= read -r v; do
      genders="$(awk -v v="$v" '$3 == v { print $2 }' <<<"$LOH_VOICE_DEFAULTS" | head -n 1)"
      for g in ${genders:-she he}; do
        printf '%s %s\n' "$g" "$v"
      done
    done < <(installed)
    ;;
  3)
    name="${1,,}"
    gender="$2"
    [[ "$name" =~ ^[a-z0-9][a-z0-9._-]*$ && "$gender" =~ ^(she|he)$ ]] || usage
    voice="$3"
    [[ "$voice" =~ ^[A-Za-z0-9_-]+$ && -f "$(voice_model "$voice")" ]] ||
      die "unknown voice: $voice (loh voices --installed lists them)"
    voice="$(voice_short "$voice")"
    root="$(workspace_root)" || exit 1
    [[ -d "$root/.loh" ]] || die "no .loh folder in $root"
    need flock
    # Two quick changes from the office must not lose one another's line.
    exec 8>"$root/.loh/voices.lock"
    flock 8
    tmp="$root/.loh/voices.tmp.$$"
    {
      [[ ! -f "$root/.loh/voices" ]] || awk -v n="$name" '$1 != n' "$root/.loh/voices"
      printf '%s %s %s\n' "$name" "$gender" "$voice"
    } >"$tmp"
    mv -f "$tmp" "$root/.loh/voices"
    ;;
  *) usage ;;
esac
