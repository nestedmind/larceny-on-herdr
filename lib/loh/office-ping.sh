# shellcheck shell=bash
# loh office-ping [--lights on|off [--seen <stamp>]] [--renders <counts>]: record
# that an office tab is open.
#
# The office runs this every 5 seconds while it is on screen. It writes the
# time, in seconds, to <workspace>/.loh/office-open. `loh watch` reads it
# (office_open in common.sh) and, while it is fresh, leaves the notice to the
# office's own toasts instead of sending a desktop notification. The folder it
# runs in only has to be inside the workspace. It also prints the lights choice
# of `loh office lights`, if one was made. --lights says what the office shows
# now (the button and L never reach loh otherwise): it is written, with the
# time, to <workspace>/.loh/office-lights-shown, which `loh office lights`
# prints while the office is open. --seen <stamp> (with --lights) is the stamp of
# the last lights command the office applied; it is stored beside the state, so
# the status can tell a state that already follows the pending command from one
# that predates it.
# --renders <counts> is the office's count of its own renders since it started
# (rendersArg in crew.js): it is written, with the time, to
# <workspace>/.loh/office-renders, which `loh loadtest` reads before and after a
# run.
set -euo pipefail
# shellcheck source=common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

shown=""
seen=""
renders=""
usage() {
  echo "Usage: loh office-ping [--lights on|off [--seen <stamp>]] [--renders <counts>]" >&2
  exit 2
}
if [[ $# -ge 2 && "$1" == "--lights" && "$2" =~ ^(on|off)$ ]]; then
  shown="$2"
  shift 2
  if [[ $# -ge 2 && "$1" == "--seen" && "$2" =~ ^[0-9]+$ ]]; then
    seen="$2"
    shift 2
  fi
fi
if [[ $# -ge 2 && "$1" == "--renders" ]]; then
  # "<since> <renders> <cut> <slow> <longest> [<ms>:<renders>,...]", all numbers.
  [[ "$2" =~ ^[0-9]+(\ [0-9]+){4}(\ ([0-9]+:[0-9]+(,[0-9]+:[0-9]+)*)?)?$ ]] || usage
  renders="$2"
  shift 2
fi
[[ $# -eq 0 ]] || usage
root="$(workspace_root)" || exit 1
[[ -d "$root/.loh" ]] || die "no .loh folder in $root"
tmp="$root/.loh/office-open.$$"
printf '%s\n' "$(date +%s)" >"$tmp"
mv -f "$tmp" "$root/.loh/office-open"
# The open office is what runs all day, so it is also what clears old uploads.
clean_uploads "$root"
if [[ -n "$shown" ]]; then
  printf '%s %s %s\n' "$shown" "$(date +%s)" "$seen" >"$tmp"
  mv -f "$tmp" "$root/.loh/office-lights-shown"
fi
if [[ -n "$renders" ]]; then
  printf '%s %s\n' "$(date +%s)" "${renders% }" >"$tmp"
  mv -f "$tmp" "$root/.loh/office-renders"
fi
# The office reads the lights choice `loh office lights` saved from this line
# ("lights <on|off> <stamp>"), so it needs no command of its own.
if [[ -f "$root/.loh/office-lights" ]]; then
  read -r state stamp <"$root/.loh/office-lights" || true
  [[ "$state" =~ ^(on|off)$ && "$stamp" =~ ^[0-9]+$ ]] && printf 'lights %s %s\n' "$state" "$stamp"
fi
# The chime setting, as "chime <on|off>": the office's Chime button shows it, so a
# change made with `loh chime` in a terminal shows within one ping.
printf 'chime %s\n' "$(chime_setting "$root")"
# The Read aloud switch, as "voice <on|off>", and, only while a voice plays,
# "speaking <name>" (the office draws the speaking mark and the Stop line).
printf 'voice %s\n' "$(voice_setting "$root")"
# The wake word's marks are read before the speaking mark, in the order they are
# handed on (the listener writes thinking before it drops listening, and the
# player writes speaking before it drops thinking), so a ping made during a hand
# over has one of the two, never neither.
listening="$(listening_name "$root")"
thinking="$(thinking_names "$root")"
speaking="$(speaking_name "$root")"
[[ -z "$speaking" ]] || printf 'speaking %s\n' "$speaking"
# The wake word, only while it is on: "wake-word on" while it listens,
# "wake-word down" when no listener runs (the office's Listening mark).
wake="$(wake_state "$root")"
[[ "$wake" == off ]] || printf 'wake-word %s\n' "$wake"
# The marks of a message said by wake word: "listening <name>" while it is
# heard, and "thinking <name>" for each agent that has one to answer.
[[ -z "$listening" ]] || printf 'listening %s\n' "$listening"
# How the message ended, for the ear's tint: "listening <name> sent|failed", for
# a few seconds. Never beside a plain listening line: one mark at a time.
if [[ -z "$listening" ]]; then
  outcome="$(listening_outcome "$root")"
  [[ -z "$outcome" ]] || printf 'listening %s\n' "$outcome"
fi
# "conversation <name>" while one is open: the office keeps the ear on them.
talk="$(conversation_name "$root")"
[[ -z "$talk" ]] || printf 'conversation %s\n' "$talk"
while IFS= read -r name; do
  [[ -z "$name" ]] || printf 'thinking %s\n' "$name"
done <<<"$thinking"
exit 0
