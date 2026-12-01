# shellcheck shell=bash
# loh voice [on|off]: the office-wide Read aloud switch, or print it.
#
# While it is on, `loh watch` reads an agent's reply to a message from Matt
# aloud. The choice goes to <workspace>/.loh/voice ("on" or "off") and is read
# at every turn end, so a change takes effect at once. With no argument it
# prints the setting; it is off until it is switched on. `loh speak` itself
# works either way.
set -euo pipefail
# shellcheck source=common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

usage() {
  echo "Usage: loh voice [on|off]" >&2
  exit 2
}

[[ $# -le 1 ]] || usage
case "${1-}" in
  "")
    if [[ $# -eq 1 ]]; then usage; fi
    root="$(workspace_root)" || exit 1
    voice_setting "$root"
    ;;
  on | off)
    root="$(workspace_root)" || exit 1
    [[ -d "$root/.loh" ]] || die "no .loh folder in $root"
    tmp="$root/.loh/voice.tmp.$$"
    printf '%s\n' "$1" >"$tmp"
    mv -f "$tmp" "$root/.loh/voice"
    ;;
  *) usage ;;
esac
