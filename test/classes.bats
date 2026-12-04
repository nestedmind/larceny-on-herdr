#!/usr/bin/env bats
# The resource classes (#233): class_argv and in_class in common.sh, which start
# a command in a systemd user scope of the batch or the voice class, and
# `loh status --classes`. systemctl and systemd-run are fakes that write down
# how they were called.

bats_require_minimum_version 1.5.0
load test_helper

setup() {
  # shellcheck source=../lib/loh/common.sh
  source "$REPO_ROOT/lib/loh/common.sh"
  BIN="$BATS_TEST_TMPDIR/bin"
  D="$BATS_TEST_TMPDIR/fake"
  mkdir -p "$BIN" "$D" "$BATS_TEST_TMPDIR/run"
  export D LOH_CLASSES=on XDG_RUNTIME_DIR="$BATS_TEST_TMPDIR/run"
  unset LOH_BATCH_QUOTA LOH_BATCH_SCOPE_QUOTA LOH_BATCH_REVIEWER_QUOTA LOH_VOICE_QUOTA
  fake systemctl <<'SH'
printf '%s\n' "$*" >>"$D/systemctl.log"
[[ ! -e "$D/no-manager" ]] || { echo "Failed to connect to bus: No medium found" >&2; exit 1; }
case "$*" in
  *" show loh_batch.slice "*) printf 'CPUWeight=20\nCPUQuotaPerSecUSec=2s\n' ;;
  *" show loh_voice.slice "*) printf 'CPUWeight=[not set]\nCPUQuotaPerSecUSec=4s\n' ;;
  *" list-units "*loh-batch-*) printf 'loh-batch-sucre-1-2.scope loaded active running x\nloh-batch-amy-3-4.scope loaded active running x\n' ;;
esac
SH
  # systemd-run --scope runs the command itself, in place.
  fake systemd-run <<'SH'
printf '%s\n' "$*" >>"$D/systemd-run.log"
while [[ $# -gt 0 && "$1" != -- ]]; do shift; done
shift
exec "$@"
SH
  PATH="$BIN:$PATH"
}

fake() {
  { echo '#!/usr/bin/env bash'; cat; } >"$BIN/$1"
  chmod +x "$BIN/$1"
}

# without <tool>...: a PATH with the usual tools and none of those.
without() {
  local t dir="$BATS_TEST_TMPDIR/bare"
  mkdir -p "$dir"
  for t in bash env date cat rm mkdir mktemp; do ln -sf "$(type -P "$t")" "$dir/$t"; done
  for t in systemctl systemd-run; do
    [[ " $* " == *" $t "* ]] || ln -sf "$BIN/$t" "$dir/$t"
  done
  PATH="$dir"
}

@test "class_argv gives the words that start a command in a scope of the batch class, and caps the class" {
  class_argv batch sucre
  [ "${#CLASS_ARGV[@]}" -eq 9 ]
  [ "${CLASS_ARGV[*]:0:5}" = "systemd-run --user --scope --quiet --slice=loh_batch.slice" ]
  [[ "${CLASS_ARGV[5]}" =~ ^--unit=loh-batch-sucre-[0-9]+-[0-9]+$ ]]
  # Each scope has half the class's cap, so one wide suite cannot spend it all.
  [ "${CLASS_ARGV[*]:6}" = "-p CPUQuota=100% --" ]
  [ "$(cat "$D/systemctl.log")" = "--user set-property --runtime loh_batch.slice CPUWeight=20 CPUQuota=200%" ]
}

@test "a scope's cap is half the class's, or LOH_BATCH_SCOPE_QUOTA" {
  LOH_BATCH_QUOTA=350% class_argv batch sucre
  [ "${CLASS_ARGV[7]}" = "CPUQuota=175%" ]
  LOH_BATCH_QUOTA=400% LOH_BATCH_SCOPE_QUOTA=120% class_argv batch sucre
  [ "${CLASS_ARGV[7]}" = "CPUQuota=120%" ]
  LOH_BATCH_SCOPE_QUOTA=lots run --separate-stderr class_argv batch sucre
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"LOH_BATCH_SCOPE_QUOTA must be a percentage like 100%, got: lots"* ]]
}

# The reviewer's helpers run whole suites and it is one scope, so it may use the class's whole cap.
@test "a scope asked for as whole has the class's cap, or LOH_BATCH_REVIEWER_QUOTA" {
  class_argv batch amy whole
  [ "${CLASS_ARGV[7]}" = "CPUQuota=200%" ]
  LOH_BATCH_QUOTA=350% class_argv batch amy whole
  [ "${CLASS_ARGV[7]}" = "CPUQuota=350%" ]
  LOH_BATCH_REVIEWER_QUOTA=150% class_argv batch amy whole
  [ "${CLASS_ARGV[7]}" = "CPUQuota=150%" ]
  LOH_BATCH_REVIEWER_QUOTA=all run --separate-stderr class_argv batch amy whole
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"LOH_BATCH_REVIEWER_QUOTA must be a percentage like 200%, got: all"* ]]
  run --separate-stderr class_argv batch amy most
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"a scope's share is half or whole, got: most"* ]]
}

@test "the voice class is capped and keeps the usual weight, and its scopes have no cap of their own" {
  class_argv voice piper
  [ "${#CLASS_ARGV[@]}" -eq 7 ]
  [ "${CLASS_ARGV[4]}" = "--slice=loh_voice.slice" ]
  [[ "${CLASS_ARGV[5]}" =~ ^--unit=loh-voice-piper-[0-9]+-[0-9]+$ ]]
  [ "$(cat "$D/systemctl.log")" = "--user set-property --runtime loh_voice.slice CPUQuota=400%" ]
}

@test "LOH_BATCH_QUOTA and LOH_VOICE_QUOTA set the caps" {
  LOH_BATCH_QUOTA=350% class_argv batch sucre
  LOH_VOICE_QUOTA=200% class_argv voice piper
  diff "$D/systemctl.log" - <<'EOF2'
--user set-property --runtime loh_batch.slice CPUWeight=20 CPUQuota=350%
--user set-property --runtime loh_voice.slice CPUQuota=200%
EOF2
}

@test "a cap that is not a percentage, an unknown class and a bad name are refused" {
  LOH_BATCH_QUOTA=half run --separate-stderr class_argv batch sucre
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"LOH_BATCH_QUOTA must be a percentage like 200%, got: half"* ]]
  run --separate-stderr class_argv fast sucre
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"no such class: fast"* ]]
  run --separate-stderr class_argv batch "a b"
  [ "$status" -eq 1 ]
  [ ! -e "$D/systemctl.log" ]
}

@test "in_class runs the command in the scope and gives its exit status" {
  run in_class batch sucre -- bash -c 'echo "ran $1"; exit 7' x here
  [ "$status" -eq 7 ]
  [ "$output" = "ran here" ]
  [[ "$(cat "$D/systemd-run.log")" =~ ^--user\ --scope\ --quiet\ --slice=loh_batch.slice\ --unit=loh-batch-sucre-[0-9]+-[0-9]+\ -p\ CPUQuota=100%\ --\ bash\ -c ]]
}

@test "with no systemd-run the command runs as it is, with one warning a session" {
  without systemd-run
  run --separate-stderr in_class batch sucre -- bash -c 'echo ran'
  [ "$status" -eq 0 ]
  [ "$output" = "ran" ]
  [[ "$stderr" == "loh: resource classes are off (systemd-run is not installed): coders, reviewers and voices run with no CPU cap" ]]
  run --separate-stderr in_class voice piper -- bash -c 'echo again'
  [ "$output" = "again" ]
  [ -z "$stderr" ]
  [ ! -e "$D/systemd-run.log" ]
}

@test "with no user manager the command runs as it is, with one warning a session" {
  : >"$D/no-manager"
  run --separate-stderr in_class batch sucre -- bash -c 'echo ran'
  [ "$status" -eq 0 ]
  [ "$output" = "ran" ]
  [[ "$stderr" == "loh: resource classes are off (systemd's user manager cannot be reached): coders, reviewers and voices run with no CPU cap" ]]
  run --separate-stderr in_class batch sucre -- bash -c 'echo again'
  [ -z "$stderr" ]
  [ ! -e "$D/systemd-run.log" ]
}

@test "classes that work again are warned of anew the next time they fail" {
  : >"$D/no-manager"
  run --separate-stderr in_class batch sucre -- true
  rm "$D/no-manager"
  run --separate-stderr in_class batch sucre -- true
  [ -z "$stderr" ]
  : >"$D/no-manager"
  run --separate-stderr in_class batch sucre -- true
  [[ "$stderr" == *"resource classes are off"* ]]
}

@test "LOH_CLASSES=off runs the command as it is and says nothing" {
  export LOH_CLASSES=off
  run --separate-stderr in_class batch sucre -- bash -c 'echo ran'
  [ "$output" = "ran" ]
  [ -z "$stderr" ]
  [ ! -e "$D/systemctl.log" ] && [ ! -e "$D/systemd-run.log" ]
}

@test "status --classes says the classes are in force, with what systemd reports for each" {
  LOH_WORKSPACE="$BATS_TEST_TMPDIR" run "$REPO_ROOT/bin/loh" status --classes
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  diff <(printf '%s\n' "$output") - <<'EOF2'
classes on
batch loh_batch.slice weight 20 cap 200% each scope 100% reviewer 200% scopes 2
voice loh_voice.slice weight default cap 400% scopes 0
EOF2
}

@test "status --classes says why they are off" {
  : >"$D/no-manager"
  LOH_WORKSPACE="$BATS_TEST_TMPDIR" run --separate-stderr "$REPO_ROOT/bin/loh" status --classes
  [ "$status" -eq 0 ]
  [ "$output" = "classes off (systemd's user manager cannot be reached)" ]
  rm "$D/no-manager"
  LOH_CLASSES=off LOH_WORKSPACE="$BATS_TEST_TMPDIR" run "$REPO_ROOT/bin/loh" status --classes
  [ "$output" = "classes off (LOH_CLASSES=off)" ]
}
