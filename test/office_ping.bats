#!/usr/bin/env bats
# `loh office-ping` and the open-office check `loh watch` uses (office_open in common.sh).

bats_require_minimum_version 1.5.0
load test_helper

setup() {
  make_plugin_tree
  cp "$REPO_ROOT/lib/loh/office-ping.sh" "$PLUGIN_TREE/lib/loh/office-ping.sh"
  WS="$BATS_TEST_TMPDIR/ws"
  mkdir -p "$WS/.loh" "$WS/api/deep"
  printf 'name: demo\nrepos:\n  - name: api\n    path: ./api\n    branch: main\n    github: acme/api\n' >"$WS/.loh/workspace.md"
}

@test "office-ping writes the time in seconds to .loh/office-open of the workspace" {
  before=$(date +%s)
  LOH_WORKSPACE="$WS" run "$LOH" office-ping
  [ "$status" -eq 0 ]
  t="$(cat "$WS/.loh/office-open")"
  [[ "$t" =~ ^[0-9]+$ ]]
  [ "$t" -ge "$before" ]
  [ "$t" -le "$(date +%s)" ]
}

@test "office-ping finds the workspace from a folder below it" {
  cd "$WS/api/deep"
  run "$LOH" office-ping
  [ "$status" -eq 0 ]
  [ -s "$WS/.loh/office-open" ]
}

@test "office-ping outside a workspace fails and writes nothing" {
  cd "$BATS_TEST_TMPDIR"
  run --separate-stderr "$LOH" office-ping
  [ "$status" -ne 0 ]
  [[ "$stderr" == *"no .loh/workspace.md"* ]]
}

@test "office-ping takes no argument" {
  LOH_WORKSPACE="$WS" run --separate-stderr "$LOH" office-ping now
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"Usage: loh office-ping"* ]]
}

office_open_in() {
  LOH_WORKSPACE="$WS" bash -c 'source "$1/lib/loh/common.sh"; office_open "$2"' _ "$PLUGIN_TREE" "$WS"
}

@test "office_open: a ping from 14 s ago is open, one from 16 s ago is closed" {
  echo $(($(date +%s) - 14)) >"$WS/.loh/office-open"
  run office_open_in
  [ "$status" -eq 0 ]
  echo $(($(date +%s) - 16)) >"$WS/.loh/office-open"
  run office_open_in
  [ "$status" -eq 1 ]
}

@test "office_open: LOH_OFFICE_FRESH changes the window" {
  echo $(($(date +%s) - 31)) >"$WS/.loh/office-open"
  LOH_OFFICE_FRESH=60 run office_open_in
  [ "$status" -eq 0 ]
}

@test "office_open: no file, an empty file and text are all closed" {
  run office_open_in
  [ "$status" -eq 1 ]
  : >"$WS/.loh/office-open"
  run office_open_in
  [ "$status" -eq 1 ]
  echo "1e9" >"$WS/.loh/office-open"
  run office_open_in
  [ "$status" -eq 1 ]
}

@test "office_open: a time far in the future is closed" {
  echo $(($(date +%s) + 3600)) >"$WS/.loh/office-open"
  run office_open_in
  [ "$status" -eq 1 ]
}

@test "office-ping reports the chime setting as a chime line, on by default" {
  LOH_WORKSPACE="$WS" run "$LOH" office-ping
  [ "$status" -eq 0 ]
  [ "$output" = $'chime on\nvoice off' ]
  echo off >"$WS/.loh/chime"
  LOH_WORKSPACE="$WS" run "$LOH" office-ping
  [ "$output" = $'chime off\nvoice off' ]
}

@test "office-ping says nothing of a wake word that is off, and on or down when it is on" {
  LOH_WORKSPACE="$WS" run "$LOH" office-ping
  [[ "$output" != *wake-word* ]]
  echo on >"$WS/.loh/wake-word"
  LOH_WORKSPACE="$WS" run "$LOH" office-ping
  [ "${lines[-1]}" = "wake-word down" ]
  mkdir -p "$WS/.loh/wake"
  exec 9>"$WS/.loh/wake/worker.lock"
  flock 9
  LOH_WORKSPACE="$WS" run "$LOH" office-ping 9>&-
  [ "${lines[-1]}" = "wake-word on" ]
  exec 9>&-
}

@test "office-ping prints the chime line beside the lights line" {
  echo "off 123" >"$WS/.loh/office-lights"
  echo off >"$WS/.loh/chime"
  LOH_WORKSPACE="$WS" run "$LOH" office-ping
  [ "$output" = $'lights off 123\nchime off\nvoice off' ]
}

# The office's count of its own renders (#232), kept for `loh loadtest`.
@test "office-ping --renders keeps the office's render counts, with the time they came" {
  before=$(date +%s)
  LOH_WORKSPACE="$WS" run "$LOH" office-ping --lights on --seen 5 --renders "1700000000000 12 1 2 61 8:9,24:1,61:2"
  [ "$status" -eq 0 ]
  read -r at rest <"$WS/.loh/office-renders"
  [ "$at" -ge "$before" ]
  [ "$rest" = "1700000000000 12 1 2 61 8:9,24:1,61:2" ]
  LOH_WORKSPACE="$WS" run "$LOH" office-ping --renders "1700000000000 0 0 0 0 "
  [ "$status" -eq 0 ]
  read -r at rest <"$WS/.loh/office-renders"
  [ "$rest" = "1700000000000 0 0 0 0" ]
}

@test "office-ping refuses render counts that are not counts, and keeps the ones it had" {
  echo "1 2 3 4 5 6" >"$WS/.loh/office-renders"
  for bad in "x" "1 2 3" "1 2 3 4 5 8:1;rm" $'1 2 3 4 5 8:1\n9 9 9 9 9 9:9'; do
    LOH_WORKSPACE="$WS" run --separate-stderr "$LOH" office-ping --renders "$bad"
    [ "$status" -eq 2 ] || { echo "took [$bad]"; return 1; }
  done
  [ "$(cat "$WS/.loh/office-renders")" = "1 2 3 4 5 6" ]
}
