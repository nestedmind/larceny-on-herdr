#!/usr/bin/env bats
# Tests for `loh watch`. A scripted hc replays event lines and answers
# `hc get`; fake notify-send / osascript record what would be shown. The real
# notifiers are never called: PATH is rebuilt from symlinks in $BIN.

bats_require_minimum_version 1.5.0
load test_helper

# Needed by loh and watch.sh; everything else is deliberately absent.
TOOLS="bash env jq cat sed tr cut head tail dirname basename mkdir date printf grep wc mktemp rm"

setup() {
  make_plugin_tree
  cp "$REPO_ROOT/lib/loh/watch.sh" "$PLUGIN_TREE/lib/loh/watch.sh"
  cp "$REPO_ROOT/lib/loh/chime.sh" "$PLUGIN_TREE/lib/loh/chime.sh"
  BIN="$BATS_TEST_TMPDIR/bin"
  D="$BATS_TEST_TMPDIR/hc"
  mkdir -p "$BIN" "$D"
  local t p
  for t in $TOOLS; do
    p="$(command -v "$t" || true)"
    [[ -z "$p" || "$p" != /* ]] || ln -sf "$p" "$BIN/$t"
  done
  # hc: `events` replays $D/events.<run>.jsonl (run = how many times events was
  # started, 1-based; falls back to events.jsonl), exits $D/events.exit.
  # `get <addr>` answers $D/get-<addr>.<n>.json (n = call number for that
  # address) or else $D/get-<addr>.json.
  cat >"$BIN/hc" <<'SH'
#!/usr/bin/env bash
(
  IFS=$'\t'
  printf '%s\n' "$*" >>"$D/hc.log"
)
case "$1" in
  events)
    n=$(grep -c '^events' "$D/hc.log")
    f="$D/events.$n.jsonl"
    [[ -f "$f" ]] || f="$D/events.jsonl"
    [[ ! -f "$f" ]] || cat "$f"
    exit "$(cat "$D/events.exit" 2>/dev/null || echo 0)"
    ;;
  get)
    a="$2"
    k="${a//\//_}"
    n=$(grep -c "^get.$a\b" "$D/hc.log")
    f="$D/get-$k.$n.json"
    [[ -f "$f" ]] || f="$D/get-$k.json"
    cat "$f"
    ;;
  ls)
    # The live terminals: $D/ls.json, exit status $D/ls.exit.
    [[ ! -f "$D/ls.json" ]] || cat "$D/ls.json"
    exit "$(cat "$D/ls.exit" 2>/dev/null || echo 0)"
    ;;
esac
SH
  cat >"$BIN/notify-send" <<'SH'
#!/usr/bin/env bash
(
  IFS=$'\t'
  printf '%s\n' "$*" >>"$D/notify.log"
)
SH
  cat >"$BIN/sleep" <<'SH'
#!/usr/bin/env bash
echo "$1" >>"$D/sleeps"
SH
  chmod +x "$BIN/hc" "$BIN/notify-send" "$BIN/sleep"
  : >"$D/hc.log"
  export D BIN
  export LOH_WATCH_RESTARTS=0
  export LOH_WORKSPACE="$BATS_TEST_TMPDIR/ws"
  mkdir -p "$LOH_WORKSPACE/.loh"
}

# status_get <addr> <name> <state> [kind] [msg]: canned `hc get` answer.
status_get() {
  jq -nc --arg a "$1" --arg n "$2" --arg s "$3" --arg k "${4:-}" --arg m "${5:-}" \
    '{address:$a,name:$n,state:"live",labels:{crew:"w"},
      status:({app:"claude-code",state:$s} + (if $k!="" then {kind:$k} else {} end)
              + (if $m!="" then {msg:$m} else {} end))}' >"$D/get-$1.json"
}

# status_ev <addr> <state>: one status event line (shape modelled on hc schema;
# see the note in the PR about what was and was not observed live).
status_ev() {
  jq -nc --arg a "$1" --arg s "$2" --argjson q "$SEQ" \
    '{jsonrpc:"2.0",method:"event",params:{data:{status:{app:"claude-code",state:$s},status_ms:1794531657786,turn:2},seq:$q,terminal:$a,type:"status"}}'
  SEQ=$((SEQ + 1))
}
SEQ=300

# loh runs with PATH reduced to $BIN, so only the fakes and the tools in TOOLS
# exist for it (no real notify-send or osascript).
run_watch() {
  run --separate-stderr env PATH="$BIN" "$LOH" watch w
}

notified() { [[ -f "$D/notify.log" ]] && wc -l <"$D/notify.log" | tr -d ' ' || echo 0; }

@test "watch follows hc events for the crew label" {
  : >"$D/events.jsonl"
  run_watch
  [ "$status" -eq 0 ]
  grep -qxP 'events\t--label\tcrew=w\t--json' "$D/hc.log"
}

# manifest <dir> <line...>: write <dir>/.loh/workspace.md.
manifest() {
  local dir="$1"
  shift
  mkdir -p "$dir/.loh"
  printf '%s\n' "$@" >"$dir/.loh/workspace.md"
  # append a valid repos block unless the caller wrote one
  if ! printf '%s\n' "$@" | grep -q '^repos:'; then
    printf '%s\n' "repos:" "  - name: api" "    path: ./api" "    branch: main" "    github: acme/api" >>"$dir/.loh/workspace.md"
  fi
}

# run_default <dir>: run `loh watch` with no argument in workspace <dir>.
run_default() {
  LOH_WORKSPACE="$1" run --separate-stderr env PATH="$BIN" "$LOH" watch
}

@test "the crew label is the manifest's name:, not the folder name" {
  : >"$D/events.jsonl"
  manifest "$BATS_TEST_TMPDIR/some-folder" "name: larceny-crew"
  run_default "$BATS_TEST_TMPDIR/some-folder"
  [ "$status" -eq 0 ]
  grep -qxP 'events\t--label\tcrew=larceny-crew\t--json' "$D/hc.log"
}

@test "the manifest name has surrounding quotes and spaces stripped" {
  : >"$D/events.jsonl"
  manifest "$BATS_TEST_TMPDIR/q1" 'name:   "double-q"  '
  run_default "$BATS_TEST_TMPDIR/q1"
  grep -qxP 'events\t--label\tcrew=double-q\t--json' "$D/hc.log"
  : >"$D/hc.log"
  manifest "$BATS_TEST_TMPDIR/q2" "name: 'single-q'"
  run_default "$BATS_TEST_TMPDIR/q2"
  grep -qxP 'events\t--label\tcrew=single-q\t--json' "$D/hc.log"
}

@test "an explicit crew argument overrides the manifest name" {
  : >"$D/events.jsonl"
  manifest "$LOH_WORKSPACE" "name: from-manifest"
  run --separate-stderr env PATH="$BIN" "$LOH" watch other-crew
  [ "$status" -eq 0 ]
  grep -qxP 'events\t--label\tcrew=other-crew\t--json' "$D/hc.log"
}

@test "without a manifest or a crew argument it fails clearly and runs no hc" {
  rm -rf "$BATS_TEST_TMPDIR/bare"
  mkdir -p "$BATS_TEST_TMPDIR/bare"
  run_default "$BATS_TEST_TMPDIR/bare"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"workspace.md"* ]]
  [ ! -s "$D/hc.log" ]
}

@test "a manifest with no name: fails clearly" {
  manifest "$BATS_TEST_TMPDIR/noname" "pane_mode: auto"
  run_default "$BATS_TEST_TMPDIR/noname"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"name:"* ]]
  [ ! -s "$D/hc.log" ]
}

@test "a manifest name with odd characters is refused" {
  manifest "$BATS_TEST_TMPDIR/odd" "name: bad name;x"
  run_default "$BATS_TEST_TMPDIR/odd"
  [ "$status" -eq 1 ]
  [ ! -s "$D/hc.log" ]
}

@test "indented name: lines inside repos are not the crew name" {
  : >"$D/events.jsonl"
  manifest "$BATS_TEST_TMPDIR/nested" "name: top" "repos:" "  - name: other" "    path: ./o" "    branch: main" "    github: acme/o"
  run_default "$BATS_TEST_TMPDIR/nested"
  grep -qxP 'events\t--label\tcrew=top\t--json' "$D/hc.log"
}

@test "a blocked agent gets one notification titled '<Name> needs you'" {
  status_get t11 amy blocked permission "Bash: rm -rf build"
  status_ev t11 blocked >"$D/events.jsonl"
  run_watch
  [ "$status" -eq 0 ]
  [ "$(notified)" -eq 1 ]
  grep -q $'Amy needs you\tpermission: Bash: rm -rf build' "$D/notify.log"
}

@test "two blocked events in one block give one notification" {
  status_get t11 amy blocked permission "first"
  { status_ev t11 blocked; status_ev t11 blocked; } >"$D/events.jsonl"
  run_watch
  [ "$(notified)" -eq 1 ]
}

@test "a second block after the agent resumed notifies again" {
  printf '%s\n' \
    "$(jq -nc '{state:"live",name:"amy",labels:{},status:{state:"blocked",kind:"question",msg:"one"}}')" >"$D/get-t11.1.json"
  printf '%s\n' \
    "$(jq -nc '{state:"live",name:"amy",labels:{},status:{state:"working"}}')" >"$D/get-t11.2.json"
  printf '%s\n' \
    "$(jq -nc '{state:"live",name:"amy",labels:{},status:{state:"blocked",kind:"question",msg:"two"}}')" >"$D/get-t11.3.json"
  { status_ev t11 blocked; status_ev t11 working; status_ev t11 blocked; } >"$D/events.jsonl"
  run_watch
  [ "$(notified)" -eq 2 ]
  grep -q 'question: one' "$D/notify.log"
  grep -q 'question: two' "$D/notify.log"
}

@test "each agent is notified once per block" {
  status_get t11 amy blocked permission "a"
  status_get t12 sucre blocked question "b"
  { status_ev t11 blocked; status_ev t12 blocked; status_ev t11 blocked; } >"$D/events.jsonl"
  run_watch
  [ "$(notified)" -eq 2 ]
}

@test "non-blocked status events notify nothing" {
  status_get t11 amy working
  { status_ev t11 working; status_ev t11 done; status_ev t11 idle; } >"$D/events.jsonl"
  run_watch
  [ "$(notified)" -eq 0 ]
}

@test "recorded non-status events (created, labels, foreground, finished, removed) notify nothing" {
  cp "$REPO_ROOT/test/fixtures/events-real-nonstatus.jsonl" "$D/events.jsonl"
  run_watch
  [ "$status" -eq 0 ]
  [ "$(notified)" -eq 0 ]
  # only the one labels event costs an hc get; created/foreground/finished/removed do not
  [ "$(grep -c '^get' "$D/hc.log")" -eq 1 ]
}

@test "the body is cut to 120 characters" {
  long="$(printf 'x%.0s' $(seq 1 300))"
  status_get t11 amy blocked permission "$long"
  status_ev t11 blocked >"$D/events.jsonl"
  run_watch
  body="$(cut -f3 "$D/notify.log")"
  [ "${#body}" -eq 120 ]
  [[ "$body" == "permission: xxx"* ]]
}

@test "a block with no kind shows just the message; newlines become spaces" {
  status_get t11 amy blocked "" $'line one\nline two'
  status_ev t11 blocked >"$D/events.jsonl"
  run_watch
  [ "$(cut -f3 "$D/notify.log")" = "line one line two" ]
}

@test "a terminal that was blocked at startup (snapshot line) is notified" {
  status_get t15 scofield blocked question "which repo?"
  jq -nc '{channel:null,seq:1,terminals:[{address:"t15",name:"scofield",state:"live",labels:{crew:"w"},status:{state:"blocked",kind:"question"}}]}' >"$D/events.jsonl"
  run_watch
  [ "$(notified)" -eq 1 ]
  grep -q $'Scofield needs you\tquestion: which repo?' "$D/notify.log"
}

@test "an escalation note from the coordinator is notified once" {
  jq -nc '{name:"scofield",state:"live",labels:{note:"escalation:#18 needs a design call"},status:{state:"working"}}' >"$D/get-t15.json"
  lab='{"jsonrpc":"2.0","method":"event","params":{"data":{"labels":{"crew":"w","note":"escalation:#18 needs a design call"}},"seq":9,"terminal":"t15","type":"labels"}}'
  printf '%s\n%s\n' "$lab" "$lab" >"$D/events.jsonl"
  run_watch
  [ "$(notified)" -eq 1 ]
  grep -q $'Scofield escalates\t#18 needs a design call' "$D/notify.log"
}

@test "a label change that is not an escalation notifies nothing" {
  jq -nc '{name:"scofield",state:"live",labels:{note:"working on #18"},status:{state:"working"}}' >"$D/get-t15.json"
  printf '%s\n' '{"jsonrpc":"2.0","method":"event","params":{"data":{"labels":{"note":"working on #18"}},"seq":9,"terminal":"t15","type":"labels"}}' >"$D/events.jsonl"
  run_watch
  [ "$(notified)" -eq 0 ]
}

@test "an escalation note already present at startup is not re-announced" {
  jq -nc '{name:"scofield",state:"live",labels:{note:"escalation:old"},status:{state:"done"}}' >"$D/get-t15.json"
  jq -nc '{channel:null,seq:1,terminals:[{address:"t15",name:"scofield",state:"live",labels:{note:"escalation:old"},status:{state:"done"}}]}' >"$D/events.jsonl"
  run_watch
  [ "$(notified)" -eq 0 ]
}

@test "malformed event lines are skipped without stopping the watch" {
  status_get t11 amy blocked permission "x"
  { echo 'not json'; status_ev t11 blocked; } >"$D/events.jsonl"
  run_watch
  [ "$status" -eq 0 ]
  [ "$(notified)" -eq 1 ]
}

@test "the notification text is passed as arguments, not interpreted" {
  status_get t11 amy blocked permission '$(touch /tmp/pwned) "; rm -rf x'
  status_ev t11 blocked >"$D/events.jsonl"
  run_watch
  grep -qF '$(touch /tmp/pwned) "; rm -rf x' "$D/notify.log"
}

@test "without notify-send it uses osascript, passing text as argv" {
  rm "$BIN/notify-send"
  cat >"$BIN/osascript" <<'SH'
#!/usr/bin/env bash
(
  IFS=$'\t'
  printf '%s\n' "$*" >>"$D/osa.log"
)
SH
  chmod +x "$BIN/osascript"
  status_get t11 amy blocked permission 'say "hi"'
  status_ev t11 blocked >"$D/events.jsonl"
  run_watch
  [ "$(wc -l <"$D/osa.log" | tr -d ' ')" -eq 1 ]
  grep -qF 'permission: say "hi"' "$D/osa.log"
  grep -qF 'Amy needs you' "$D/osa.log"
}

@test "with neither notifier it prints to stdout" {
  rm "$BIN/notify-send"
  status_get t11 amy blocked permission "go on?"
  status_ev t11 blocked >"$D/events.jsonl"
  run_watch
  [ "$status" -eq 0 ]
  [ "$output" = $'\a''Amy needs you: permission: go on?' ]
}

@test "it restarts hc events after it exits, with a growing backoff" {
  status_get t11 amy blocked permission "x"
  status_ev t11 blocked >"$D/events.1.jsonl"
  : >"$D/events.2.jsonl"
  : >"$D/events.3.jsonl"
  LOH_WATCH_RESTARTS=2 run_watch
  [ "$status" -eq 0 ]
  [ "$(grep -c '^events' "$D/hc.log")" -eq 3 ]
  [ "$(cat "$D/sleeps")" = $'1\n2' ]
}

@test "the backoff stops growing at LOH_WATCH_BACKOFF_MAX" {
  : >"$D/events.jsonl"
  LOH_WATCH_RESTARTS=5 LOH_WATCH_BACKOFF_MAX=4 run_watch
  [ "$(cat "$D/sleeps")" = $'1\n2\n4\n4\n4' ]
}

@test "dedup state survives an hc events restart" {
  status_get t11 amy blocked permission "x"
  status_ev t11 blocked >"$D/events.1.jsonl"
  status_ev t11 blocked >"$D/events.2.jsonl"
  LOH_WATCH_RESTARTS=1 run_watch
  [ "$(notified)" -eq 1 ]
}

@test "a terminal address that looks like an option never reaches hc get" {
  for bad in "-h" "--json" "-x y"; do
    jq -nc --arg a "$bad" '{jsonrpc:"2.0",method:"event",params:{data:{status:{state:"blocked"}},seq:1,terminal:$a,type:"status"}}'
  done >"$D/events.jsonl"
  run_watch
  [ "$status" -eq 0 ]
  [ "$(notified)" -eq 0 ]
  ! grep -q '^get' "$D/hc.log"
}

@test "machine-qualified addresses like m1/t7 are still looked up" {
  jq -nc '{name:"amy",state:"live",labels:{},status:{state:"blocked",kind:"question",msg:"q"}}' >"$D/get-m1_t7.json"
  status_ev m1/t7 blocked >"$D/events.jsonl"
  run_watch
  [ "$(notified)" -eq 1 ]
  grep -qxP 'get\tm1/t7\t--json' "$D/hc.log"
}

# note_get <n> <note>: the nth `hc get t15` answer, with that note.
note_get() {
  jq -nc --arg n "$2" '{name:"scofield",state:"live",status:{state:"working"},labels:(if $n=="" then {} else {note:$n} end)}' >"$D/get-t15.$1.json"
}

labels_ev() {
  jq -nc --arg n "$1" --argjson q "$SEQ" '{jsonrpc:"2.0",method:"event",params:{data:{labels:(if $n=="" then {crew:"w"} else {crew:"w",note:$n} end)},seq:$q,terminal:"t15",type:"labels"}}'
  SEQ=$((SEQ + 1))
}

snapshot_line() {
  jq -nc '{channel:null,seq:1,terminals:[{address:"t15",name:"scofield",state:"live",labels:{crew:"w"},status:{state:"working"}}]}'
}

@test "an escalation raised while hc events was restarting is announced from the next snapshot" {
  snapshot_line >"$D/events.1.jsonl"
  snapshot_line >"$D/events.2.jsonl"
  note_get 1 ""
  note_get 2 "escalation:need Matt"
  LOH_WATCH_RESTARTS=1 run_watch
  [ "$status" -eq 0 ]
  [ "$(notified)" -eq 1 ]
  grep -q $'Scofield escalates\tneed Matt' "$D/notify.log"
}

@test "an empty first snapshot still counts as seen, so a later snapshot announces escalations" {
  jq -nc '{channel:null,seq:1,terminals:[]}' >"$D/events.1.jsonl"
  snapshot_line >"$D/events.2.jsonl"
  note_get 1 "escalation:need Matt"
  LOH_WATCH_RESTARTS=1 run_watch
  [ "$status" -eq 0 ]
  [ "$(notified)" -eq 1 ]
  grep -q $'Scofield escalates\tneed Matt' "$D/notify.log"
}

@test "only the very first snapshot suppresses an escalation already present" {
  snapshot_line >"$D/events.1.jsonl"
  snapshot_line >"$D/events.2.jsonl"
  jq -nc '{name:"scofield",state:"live",status:{state:"working"},labels:{note:"escalation:old"}}' >"$D/get-t15.json"
  LOH_WATCH_RESTARTS=1 run_watch
  [ "$(notified)" -eq 0 ]
}

@test "a note cleared and then raised again notifies twice" {
  note_get 1 "escalation:A"
  note_get 2 "resolved"
  note_get 3 "escalation:A"
  { labels_ev "escalation:A"; labels_ev "resolved"; labels_ev "escalation:A"; } >"$D/events.jsonl"
  run_watch
  [ "$(notified)" -eq 2 ]
}

@test "a note removed entirely (no note key) is forgotten too" {
  note_get 1 "escalation:A"
  note_get 2 ""
  note_get 3 "escalation:A"
  { labels_ev "escalation:A"; labels_ev ""; labels_ev "escalation:A"; } >"$D/events.jsonl"
  run_watch
  [ "$(notified)" -eq 2 ]
}

@test "a missed resync snapshot (terminals array at any depth) is handled as a fresh snapshot" {
  snapshot_line >"$D/events.jsonl"
  jq -nc '{jsonrpc:"2.0",method:"missed",params:{snapshot:{seq:50,terminals:[{address:"t15",name:"scofield",state:"live",labels:{note:"escalation:during the gap"},status:{state:"working"}}]}}}' >>"$D/events.jsonl"
  note_get 1 ""
  note_get 2 "escalation:during the gap"
  run_watch
  [ "$status" -eq 0 ]
  [ "$(notified)" -eq 1 ]
  grep -q 'during the gap' "$D/notify.log"
}

@test "a heartbeat line notifies nothing and costs no hc get" {
  printf '%s\n' '{"jsonrpc":"2.0","method":"heartbeat","params":{}}' >"$D/events.jsonl"
  run_watch
  [ "$(notified)" -eq 0 ]
  ! grep -q '^get' "$D/hc.log"
}

@test "watch is listed by loh help" {
  run "$LOH" help
  [[ "$output" == *"watch"* ]]
}

@test "an undelivered note from a queued say is notified once" {
  jq -nc '{name:"mahone",state:"live",labels:{note:"undelivered:amy: finished"},status:{state:"done"}}' >"$D/get-t15.json"
  lab='{"jsonrpc":"2.0","method":"event","params":{"data":{"labels":{"crew":"w","note":"undelivered:amy: finished"}},"seq":9,"terminal":"t15","type":"labels"}}'
  printf '%s\n%s\n' "$lab" "$lab" >"$D/events.jsonl"
  run_watch
  [ "$(notified)" -eq 1 ]
  grep -q $'Mahone\'s message was not delivered\tamy: finished' "$D/notify.log"
}

# open_office <seconds-ago>: the file `loh office-ping` writes, as of that many seconds ago.
open_office() {
  echo $(($(date +%s) - $1)) >"$LOH_WORKSPACE/.loh/office-open"
}

escalation_events() {
  jq -nc '{name:"scofield",state:"live",labels:{note:"escalation:#18 needs a design call"},status:{state:"working"}}' >"$D/get-t15.json"
  printf '%s\n' '{"jsonrpc":"2.0","method":"event","params":{"data":{"labels":{"crew":"w","note":"escalation:#18 needs a design call"}},"seq":9,"terminal":"t15","type":"labels"}}' >"$D/events.jsonl"
}

@test "while an office is open a block sends no desktop notification" {
  open_office 5
  status_get t11 amy blocked permission "Bash: rm -rf build"
  status_ev t11 blocked >"$D/events.jsonl"
  run_watch
  [ "$status" -eq 0 ]
  [ "$(notified)" -eq 0 ]
}

@test "while an office is open an escalation sends no desktop notification" {
  open_office 5
  escalation_events
  run_watch
  [ "$(notified)" -eq 0 ]
}

@test "while an office is open an undelivered message sends no desktop notification" {
  open_office 5
  jq -nc '{name:"sucre",state:"live",labels:{note:"undelivered:amy: finished"},status:{state:"working"}}' >"$D/get-t16.json"
  printf '%s\n' '{"jsonrpc":"2.0","method":"event","params":{"data":{"labels":{"crew":"w","note":"undelivered:amy: finished"}},"seq":9,"terminal":"t16","type":"labels"}}' >"$D/events.jsonl"
  run_watch
  [ "$(notified)" -eq 0 ]
}

@test "with no office file the desktop notification still comes" {
  status_get t11 amy blocked permission "Bash: rm -rf build"
  status_ev t11 blocked >"$D/events.jsonl"
  run_watch
  [ "$(notified)" -eq 1 ]
}

@test "an office that last pinged a minute ago counts as closed, and the desktop notification comes" {
  open_office 60
  escalation_events
  run_watch
  [ "$(notified)" -eq 1 ]
}

@test "an office file with no time in it counts as closed" {
  echo "yes" >"$LOH_WORKSPACE/.loh/office-open"
  escalation_events
  run_watch
  [ "$(notified)" -eq 1 ]
}

@test "the office is checked at each event: one that closed between two events stops the silence" {
  open_office 5
  status_get t11 amy blocked permission "first"
  status_get t12 sucre blocked question "second"
  { status_ev t11 blocked; status_ev t12 blocked; } >"$D/events.jsonl"
  # The fake hc answers t12 only after the office file has gone stale.
  cat >"$BIN/hc" <<'SH'
#!/usr/bin/env bash
case "$1" in
  events) cat "$D/events.jsonl" ;;
  get)
    [[ "$2" != t12 ]] || echo $(($(date +%s) - 120)) >"$LOH_WORKSPACE/.loh/office-open"
    cat "$D/get-$2.json" ;;
esac
SH
  run_watch
  [ "$(notified)" -eq 1 ]
  grep -q $'Sucre needs you' "$D/notify.log"
}

# ---- the chime ----------------------------------------------------------------
# A stub player records its arguments; no real sound is ever played. The player
# runs in the background, so played() waits briefly for its log.

stub_player() { # <name>
  cat >"$BIN/$1" <<'SH'
#!/usr/bin/env bash
(
  IFS=$'\t'
  printf '%s\n' "$*" >>"$D/play.log"
)
SH
  chmod +x "$BIN/$1"
}

# played <count>: wait up to 3 s for <count> lines in play.log, then settle a moment to catch extras.
played() {
  local i
  for i in $(seq 1 30); do
    [[ -f "$D/play.log" && "$(wc -l <"$D/play.log" | tr -d ' ')" -ge "$1" ]] && break
    sleep 0.1
  done
  sleep 0.3
  [[ -f "$D/play.log" ]] && wc -l <"$D/play.log" | tr -d ' ' || echo 0
}

blocked_one() {
  status_get t9 sheba blocked permission "Run rm?"
  status_ev t9 blocked >"$D/events.jsonl"
}

@test "a notification chimes once with canberra-gtk-play and the freedesktop sound id" {
  stub_player canberra-gtk-play
  blocked_one
  run_watch
  [ "$status" -eq 0 ]
  [ "$(notified)" -eq 1 ]
  [ "$(played 1)" -eq 1 ]
  [ "$(cat "$D/play.log")" = "-i	message-new-instant" ]
}

@test "without canberra-gtk-play it plays the sound file with pw-play, else paplay" {
  : >"$BATS_TEST_TMPDIR/pop.oga"
  stub_player pw-play
  stub_player paplay
  blocked_one
  LOH_CHIME_FILE="$BATS_TEST_TMPDIR/pop.oga" run_watch
  [ "$(played 1)" -eq 1 ]
  [ "$(cat "$D/play.log")" = "$BATS_TEST_TMPDIR/pop.oga" ]
  rm "$D/play.log" "$BIN/pw-play"
  LOH_CHIME_FILE="$BATS_TEST_TMPDIR/pop.oga" run_watch
  [ "$(played 1)" -eq 1 ]
  [ "$(cat "$D/play.log")" = "$BATS_TEST_TMPDIR/pop.oga" ]
}

@test "pw-play and paplay need the sound file to exist, and canberra does not" {
  stub_player pw-play
  blocked_one
  LOH_CHIME_FILE="$BATS_TEST_TMPDIR/missing.oga" run_watch
  [ "$status" -eq 0 ]
  [ "$(notified)" -eq 1 ]
  [ "$(played 0)" -eq 0 ]
}

@test "with no player installed the notification still shows and watch exits cleanly" {
  blocked_one
  run_watch
  [ "$status" -eq 0 ]
  [ "$(notified)" -eq 1 ]
  [ ! -e "$D/play.log" ]
}

@test "a player that fails or prints does not break the notification or the output" {
  cat >"$BIN/canberra-gtk-play" <<'SH'
#!/usr/bin/env bash
echo noise
echo err >&2
exit 3
SH
  chmod +x "$BIN/canberra-gtk-play"
  blocked_one
  run_watch
  [ "$status" -eq 0 ]
  [ "$(notified)" -eq 1 ]
  [[ "$output" != *noise* ]]
  [[ "$stderr" != *err* ]]
}

@test "loh chime off silences the next notification without restarting watch, and on restores it" {
  stub_player canberra-gtk-play
  # the second notice's chime decision is made after the first one's notify-send has flipped the file
  cat >"$BIN/notify-send" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$D/notify.log"
n=$(wc -l <"$D/notify.log")
case "$n" in
  1) echo off >"$LOH_WORKSPACE/.loh/chime" ;;
  2) echo on >"$LOH_WORKSPACE/.loh/chime" ;;
esac
SH
  chmod +x "$BIN/notify-send"
  for a in t1 t2 t3; do status_get $a sheba blocked permission "q $a"; done
  { status_ev t1 blocked; status_ev t2 blocked; status_ev t3 blocked; } >"$D/events.jsonl"
  run_watch
  [ "$(notified)" -eq 3 ]
  # notice 1 chimes (the file is still unset), notice 2 is silent (off), notice 3 chimes (on again)
  [ "$(played 2)" -eq 2 ]
}

@test "chime: off in workspace.md and LOH_CHIME=0 each silence it, and LOH_CHIME=1 wins over both" {
  stub_player canberra-gtk-play
  blocked_one
  manifest "$LOH_WORKSPACE" "name: w" "chime: off"
  run_watch
  [ "$(notified)" -eq 1 ]
  [ "$(played 0)" -eq 0 ]
  rm -f "$D/notify.log"
  LOH_CHIME=1 run_watch
  [ "$(played 1)" -eq 1 ]
  rm -f "$D/notify.log" "$D/play.log"
  manifest "$LOH_WORKSPACE" "name: w"
  LOH_CHIME=0 run_watch
  [ "$(notified)" -eq 1 ]
  [ "$(played 0)" -eq 0 ]
  echo off >"$LOH_WORKSPACE/.loh/chime"
  LOH_CHIME=1 run_watch
  [ "$(played 1)" -eq 1 ]
}

@test "a burst of notes announced at once gives one chime, though each is notified" {
  stub_player canberra-gtk-play
  for a in t1 t2 t3; do status_get $a sheba blocked permission "q $a"; done
  printf '{"terminals":[{"address":"t1"},{"address":"t2"},{"address":"t3"}]}\n' >"$D/events.jsonl"
  run_watch
  [ "$(notified)" -eq 3 ]
  [ "$(played 1)" -eq 1 ]
}

@test "separate events each chime" {
  stub_player canberra-gtk-play
  for a in t1 t2; do status_get $a sheba blocked permission "q $a"; done
  { status_ev t1 blocked; status_ev t2 blocked; } >"$D/events.jsonl"
  run_watch
  [ "$(notified)" -eq 2 ]
  [ "$(played 2)" -eq 2 ]
}

@test "while an office tab is open there is no desktop notice and no sound: the office plays the chime with its toasts" {
  stub_player canberra-gtk-play
  date +%s >"$LOH_WORKSPACE/.loh/office-open"
  blocked_one
  run_watch
  [ "$(notified)" -eq 0 ]
  [ "$(played 0)" -eq 0 ]
}

@test "loh chime play plays on Linux with no notify-send, and rings the bell with no player" {
  rm -f "$BIN/notify-send"
  stub_player canberra-gtk-play
  run env PATH="$BIN" "$LOH" chime play
  [ "$status" -eq 0 ]
  for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$D/play.log" ] && break; sleep 0.2; done
  [ "$(wc -l <"$D/play.log")" -eq 1 ]
  rm "$BIN/canberra-gtk-play"
  run env PATH="$BIN" "$LOH" chime play
  [ "$output" = $'\a' ]
}

@test "loh chime play plays the sound once, whatever the setting" {
  stub_player canberra-gtk-play
  echo off >"$LOH_WORKSPACE/.loh/chime"
  run env PATH="$BIN" "$LOH" chime play
  [ "$status" -eq 0 ]
  for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$D/play.log" ] && break; sleep 0.2; done
  [ "$(wc -l <"$D/play.log")" -eq 1 ]
}

@test "with the office open nothing chimes from here, with the chime on or off, for one block or a burst" {
  stub_player canberra-gtk-play
  date +%s >"$LOH_WORKSPACE/.loh/office-open"
  echo off >"$LOH_WORKSPACE/.loh/chime"
  blocked_one
  run_watch
  [ "$(played 0)" -eq 0 ]
  echo on >"$LOH_WORKSPACE/.loh/chime"
  for a in t1 t2 t3; do status_get $a sheba blocked permission "q $a"; done
  printf '{"terminals":[{"address":"t1"},{"address":"t2"},{"address":"t3"}]}\n' >"$D/events.jsonl"
  run_watch
  [ "$(notified)" -eq 0 ]
  [ "$(played 0)" -eq 0 ]
}

@test "on macOS the notification carries sound name Glass, unless the chime is off" {
  rm "$BIN/notify-send"
  cat >"$BIN/osascript" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$D/osa.log"
SH
  chmod +x "$BIN/osascript"
  blocked_one
  run_watch
  [ "$status" -eq 0 ]
  grep -q 'sound name "Glass"' "$D/osa.log"
  rm "$D/osa.log"
  echo off >"$LOH_WORKSPACE/.loh/chime"
  run_watch
  [ -s "$D/osa.log" ]
  ! grep -q 'sound name' "$D/osa.log"
}

@test "the stdout fallback prints a terminal bell with the line, unless the chime is off" {
  rm "$BIN/notify-send"
  blocked_one
  run_watch
  [ "$status" -eq 0 ]
  [ "$output" = $'\a''Sheba needs you: permission: Run rm?' ]
  echo off >"$LOH_WORKSPACE/.loh/chime"
  run_watch
  [ "$output" = 'Sheba needs you: permission: Run rm?' ]
}

@test "pw-play is preferred over paplay when both are installed" {
  : >"$BATS_TEST_TMPDIR/pop.oga"
  stub_player pw-play
  cat >"$BIN/paplay" <<'SH'
#!/usr/bin/env bash
echo paplay >>"$D/paplay.log"
SH
  chmod +x "$BIN/paplay"
  blocked_one
  LOH_CHIME_FILE="$BATS_TEST_TMPDIR/pop.oga" run_watch
  [ "$(played 1)" -eq 1 ]
  [ ! -e "$D/paplay.log" ]
}

@test "with the office open on macOS there is no afplay and no notification" {
  rm "$BIN/notify-send"
  cat >"$BIN/osascript" <<'SH'
#!/usr/bin/env bash
echo osa >>"$D/osa.log"
SH
  stub_player afplay
  chmod +x "$BIN/osascript"
  date +%s >"$LOH_WORKSPACE/.loh/office-open"
  blocked_one
  run_watch
  [ "$(played 0)" -eq 0 ]
  [ ! -e "$D/osa.log" ]
}

@test "with the office open and no notifier nothing is printed, no bell either" {
  rm "$BIN/notify-send"
  date +%s >"$LOH_WORKSPACE/.loh/office-open"
  blocked_one
  run_watch
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

# --- Finding the workspace ---------------------------------------------------
# A watcher that cannot find the workspace used to run and do nothing at each
# turn end. These tests start it from folders that are not in any workspace.

# from_outside <dir> <args...>: run `loh watch <args...>` with <dir> as the
# current folder and no LOH_WORKSPACE.
from_outside() {
  local dir="$1"
  shift
  mkdir -p "$dir"
  cd "$dir"
  run --separate-stderr env -u LOH_WORKSPACE PATH="$BIN" "$LOH" watch "$@"
}

# refused <folder>: the watch exited 1 at once, with one line on stderr that
# names the folder it looked in and says how to fix it, and started no loop.
refused() {
  [ "$status" -eq 1 ]
  [ "${#lines[@]}" -eq 0 ]
  [ "$(printf '%s\n' "$stderr" | wc -l | tr -d ' ')" -eq 1 ]
  [[ "$stderr" == *"$1"* ]]
  [[ "$stderr" == *"run it from the workspace"* ]]
  [[ "$stderr" == *"LOH_WORKSPACE"* ]]
  ! grep -q '^events' "$D/hc.log"
  [ ! -e "$D/sleeps" ]
}

# live_in <cwd>: one live terminal of crew w, running in <cwd>.
live_in() {
  jq -nc --arg c "$1" '{terminals:[{address:"t1",name:"scofield",cwd:$c,state:"live"}]}' >"$D/ls.json"
}

# office_is_open <root>: an office tab is open in that workspace, so a notice
# is a toast and no desktop notification. Seen only by a watch that found it.
office_is_open() {
  mkdir -p "$1/.loh"
  date +%s >"$1/.loh/office-open"
}

@test "started outside any workspace with a crew argument it refuses at once and starts no loop" {
  from_outside "$BATS_TEST_TMPDIR/elsewhere" w
  refused "$BATS_TEST_TMPDIR/elsewhere"
}

@test "started outside any workspace with no crew argument it refuses at once and starts no loop" {
  from_outside "$BATS_TEST_TMPDIR/elsewhere"
  refused "$BATS_TEST_TMPDIR/elsewhere"
}

@test "a LOH_WORKSPACE that is not a folder refuses, naming it" {
  run --separate-stderr env LOH_WORKSPACE="$BATS_TEST_TMPDIR/nope" PATH="$BIN" "$LOH" watch w
  refused "$BATS_TEST_TMPDIR/nope"
}

@test "started in the workspace it follows the crew, and uses that folder" {
  : >"$D/events.jsonl"
  blocked_one
  local ws="$BATS_TEST_TMPDIR/home-ws"
  manifest "$ws" "name: w"
  office_is_open "$ws"
  from_outside "$ws" w
  [ "$status" -eq 0 ]
  grep -qxP 'events\t--label\tcrew=w\t--json' "$D/hc.log"
  [ "$(notified)" -eq 0 ]
}

@test "started in a folder inside the workspace it uses the workspace" {
  blocked_one
  local ws="$BATS_TEST_TMPDIR/home-ws"
  manifest "$ws" "name: w"
  office_is_open "$ws"
  from_outside "$ws/api/src" w
  [ "$status" -eq 0 ]
  [ "$(notified)" -eq 0 ]
}

@test "started anywhere with LOH_WORKSPACE set it uses that folder" {
  blocked_one
  office_is_open "$LOH_WORKSPACE"
  mkdir -p "$BATS_TEST_TMPDIR/elsewhere"
  cd "$BATS_TEST_TMPDIR/elsewhere"
  run --separate-stderr env PATH="$BIN" "$LOH" watch w
  [ "$status" -eq 0 ]
  grep -qxP 'events\t--label\tcrew=w\t--json' "$D/hc.log"
  [ "$(notified)" -eq 0 ]
}

@test "outside the workspace, a crew with a live terminal in a known workspace uses that folder" {
  blocked_one
  local ws="$BATS_TEST_TMPDIR/crew-ws"
  manifest "$ws" "name: w"
  office_is_open "$ws"
  live_in "$ws/.worktrees/api-7"
  from_outside "$BATS_TEST_TMPDIR/elsewhere" w
  [ "$status" -eq 0 ]
  grep -qxP 'ls\t--label\tcrew=w\t--json' "$D/hc.log"
  grep -qxP 'events\t--label\tcrew=w\t--json' "$D/hc.log"
  [ "$(notified)" -eq 0 ]
}

@test "a live terminal in a workspace of another name does not count" {
  local ws="$BATS_TEST_TMPDIR/other-ws"
  manifest "$ws" "name: not-w"
  live_in "$ws"
  from_outside "$BATS_TEST_TMPDIR/elsewhere" w
  refused "$BATS_TEST_TMPDIR/elsewhere"
}

@test "a live terminal with no folder, or a relative one, does not count, and nothing loops" {
  printf '%s\n' '{"terminals":[{"address":"t1"},{"address":"t2","cwd":""},{"address":"t3","cwd":"rel/dir"}]}' >"$D/ls.json"
  from_outside "$BATS_TEST_TMPDIR/elsewhere" w
  refused "$BATS_TEST_TMPDIR/elsewhere"
}

@test "when hc cannot list the terminals it refuses the same way" {
  echo 1 >"$D/ls.exit"
  from_outside "$BATS_TEST_TMPDIR/elsewhere" w
  refused "$BATS_TEST_TMPDIR/elsewhere"
}

# A listener that died or is stuck is started again while loh watch runs (#235).
@test "while it runs, watch starts the wake word's listener again when it is on and down" {
  echo on >"$LOH_WORKSPACE/.loh/wake-word"
  printf 'printf "%%s\\n" "$*" >>"$D/wake.log"\n' >"$PLUGIN_TREE/lib/loh/wake-word.sh"
  # hc events that lasts a second.
  sed -i 's|^  events)$|  events)\n    read -r -t 1 _ <> <(:)|' "$BIN/hc"
  LOH_WATCH_WAKE_EVERY=0.2 LOH_WATCH_RESTARTS=0 run_watch
  [ "$status" -eq 0 ]
  # Once as it starts, and again by the guard.
  [ "$(grep -cx resume "$D/wake.log")" -ge 3 ]
}

@test "watch leaves a wake word that is off alone" {
  printf 'printf "%%s\\n" "$*" >>"$D/wake.log"\n' >"$PLUGIN_TREE/lib/loh/wake-word.sh"
  sed -i 's|^  events)$|  events)\n    read -r -t 1 _ <> <(:)|' "$BIN/hc"
  LOH_WATCH_WAKE_EVERY=0.2 LOH_WATCH_RESTARTS=0 run_watch
  [ "$status" -eq 0 ]
  [ ! -e "$D/wake.log" ]
}

@test "watch waits twice as long after each start of a listener that is down again at the next look" {
  echo on >"$LOH_WORKSPACE/.loh/wake-word"
  # resume returns 0 before the listener knows whether it can listen.
  printf 'printf "%%s\\n" "$*" >>"$D/wake.log"\n' >"$PLUGIN_TREE/lib/loh/wake-word.sh"
  sed -i 's|^  events)$|  events)\n    read -r -t 2 _ <> <(:)|' "$BIN/hc"
  LOH_WATCH_WAKE_EVERY=0.1 LOH_WATCH_RESTARTS=0 run_watch
  [ "$status" -eq 0 ]
  # As it starts, then after 0.1, 0.2, 0.4 and 0.8 s; at 0.1 s each it would be about 20.
  local n
  n="$(grep -cx resume "$D/wake.log")"
  ((n >= 4 && n <= 6)) || { echo "$n"; return 1; }
}
