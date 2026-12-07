#!/usr/bin/env bats
# `loh loadtest`: the load scenario and its report (#232). The report is made
# from the files of a run's folder, so most tests write such a folder and read
# what `loh loadtest report` says of it. The last ones run the whole scenario,
# with the fakes of the wake-word tests for the microphone's engine.

bats_require_minimum_version 1.5.0
load test_helper
load voice_helper
load wake_word_helper

setup() {
  wake_setup
  cp "$REPO_ROOT/lib/loh/loadtest.sh" "$PLUGIN_TREE/lib/loh/loadtest.sh"
  cp -r "$REPO_ROOT/lib/loh/loadtest" "$PLUGIN_TREE/lib/loh/loadtest"
  mkdir -p "$PLUGIN_TREE/office"
  cp -r "$REPO_ROOT/office/crew-office" "$PLUGIN_TREE/office/crew-office"
  R="$BATS_TEST_TMPDIR/run"
  a_run
}
teardown() { wake_teardown; }

# pressure <some total, in microseconds>: a pressure file.
pressure() { printf 'some avg10=0.00 avg60=0.00 avg300=0.00 total=%s\nfull avg10=0.00 avg60=0.00 avg300=0.00 total=0\n' "$1"; }

# a_run: a run's folder in $R in which every target is met. It began at $T0, the
# 15:00:00 of its listener's log, and took 100 s.
a_run() {
  mkdir -p "$R/before" "$R/after"
  T0="$(date -d '2026-12-04 15:00:00' +%s)"
  printf '%s\n' suites=2 workers=8 talk=60 profile=balanced >"$R/meta"
  echo "$T0.000" >"$R/before/time"
  echo "$((T0 + 100)).000" >"$R/after/time"
  echo 3.10 >"$R/before/load"
  echo 14.20 >"$R/after/load"
  echo 2140 >"$R/before/mhz"
  echo 1420 >"$R/after/mhz"
  echo 79 >"$R/after/temp"
  local f
  for f in cpu memory app.cpu app.memory crew.cpu crew.memory; do pressure 5000000 >"$R/before/$f"; done
  pressure 45000000 >"$R/after/cpu"       # 40 s of 100: 40%
  pressure 36200000 >"$R/after/crew.cpu"  # 31.2%
  pressure 9100000 >"$R/after/app.cpu"    # 4.1%
  pressure 5300000 >"$R/after/memory"     # 0.3%
  pressure 5000000 >"$R/after/app.memory"
  pressure 5100000 >"$R/after/crew.memory"
  echo 500 >"$R/before/pswpin"
  echo 512 >"$R/after/pswpin"
  printf 'MemAvailable:   22334668 kB\nSwapTotal:       8388604 kB\nSwapFree:         104856 kB\n' >"$R/after/meminfo"
  # The probe: 20 runs, of 10 to 29 ms.
  local i
  for i in $(seq 10 29); do echo "1050 $i"; done >"$R/probe.log"
  cat >"$R/listener.log" <<'EOF'
2026-12-04 15:00:00 listening
2026-12-04 15:00:07 transcribed 2.0 s of audio (quick) in 0.21 s, lag 0.05 s
2026-12-04 15:00:10 transcribed 3.4 s of audio (final) in 0.72 s, lag 0.31 s
2026-12-04 15:00:10 sent to amy
2026-12-04 15:00:10 timing ms: speech start 0, chime 2300, speech end 3100, transcribed 3900, sent 4020
2026-12-04 15:00:10 conversation with amy
2026-12-04 15:01:20 transcribed 60.5 s of audio (final) in 4.10 s, lag 0.40 s
2026-12-04 15:01:20 sent to amy
2026-12-04 15:01:20 timing ms: speech start 0, chime 2300, speech end 60000, transcribed 64000, sent 64100
2026-12-04 15:01:31 conversation closed
EOF
  printf '%s\n' "message start $((T0 + 5)).000" "message end $((T0 + 8)).400" "talk start $((T0 + 20)).000" \
    "talk end $((T0 + 80)).000" "bye start $((T0 + 84)).000" "bye end $((T0 + 85)).100" >"$R/mic.log"
}

report() { LOH_WORKSPACE="$WS" run --separate-stderr env PATH="$BIN" "$LOH" loadtest report "$R"; }

@test "the report of a run in which every target is met says so, and exits 0" {
  report
  [ "$status" -eq 0 ] || { echo "$output"; echo "$stderr"; return 1; }
  diff <(printf '%s\n' "$output") - <<'EOF'
Load test: 2 suites of 8 workers, 60 s of background talk, 100 s in all
Power profile: balanced. Load average: 3.10 before, 14.20 after
CPU clock: 2140 MHz before the load, 1420 MHz at its end. Hottest sensor: 79 °C at its end

Office render (probe, 20 runs): median 19 ms, 99th 29 ms, longest 29 ms, cut off 0
  target: none cut off, 99th under 50 ms: met
Office render (open office): not measured (no open office reported its renders during the run)
Spoken message: sent 0.92 s after the end of speech
  target: within 1.5 s: met
Listener: at most 0.40 s behind, at most 4.10 s on one frame
  target: under 1 s behind, no more than 10 s on one frame: met
Closing word: the conversation closed 6 s after it
Other speech sent: 1 message
CPU pressure: 40.0% of the time on the machine, 31.2% for the crew, 4.1% for herdr-app
  target: herdr-app under 5%: met
Memory pressure: 0.3% of the time on the machine, 0.1% for the crew, 0.0% for herdr-app
  target: under 1% on the machine: met
Memory: 21.3 GiB available, 7.9 of 8.0 GiB of swap used, 12 pages swapped in

Targets missed: none
EOF
}

@test "a cut-off render in the probe misses the target, and the report exits 1" {
  echo "1060 interrupted" >>"$R/probe.log"
  report
  [ "$status" -eq 1 ]
  # The times are of the 20 renders that finished.
  [[ "$output" == *"Office render (probe, 21 runs): median 19 ms, 99th 29 ms, longest 29 ms, cut off 1"* ]]
  [[ "$output" == *$'none cut off, 99th under 50 ms: MISSED\n'* ]]
  [[ "$output" == *"Targets missed: office render (probe)" ]]
}

@test "a 99th render of 50 ms or more misses the target; a probe that failed is not a render" {
  echo "1060 50" >>"$R/probe.log"
  echo "1061 failed" >>"$R/probe.log"
  report
  [ "$status" -eq 1 ]
  [[ "$output" == *"Office render (probe, 21 runs): median 20 ms, 99th 50 ms, longest 50 ms, cut off 0, 1 run failed"* ]]
}

@test "with no probe the render is not measured, which counts as a target missed" {
  rm "$R/probe.log"
  report
  [ "$status" -eq 1 ]
  [[ "$output" == *"Office render (probe): not measured (herdr-app check did not run)"* ]]
  [[ "$output" == *"Targets missed: office render (probe, not measured)" ]]
}

@test "the open office's renders are those between its two counts" {
  echo "$((T0 - 1)) 5000 100 1 2 40 8:90,24:8,40:2" >"$R/before/office-renders"
  echo "$((T0 + 98)) 5000 160 1 5 61 8:120,24:10,30:24,40:2,61:3,100:1" >"$R/after/office-renders"
  report
  [ "$status" -eq 1 ]
  # 60 renders: 30 of 8 ms, 2 of 24, 24 of 30, 3 of 61 and one of 100 or more.
  [[ "$output" == *"Office render (open office, 60 renders): median 8 ms, 99th 100 ms or more, longest 100 ms or more, 3 slow, cut off 0"* ]] || { echo "$output"; return 1; }
  [[ "$output" == *"Targets missed: office render (open office)" ]]
}

@test "an open office that cut a render off misses the target" {
  echo "$((T0 - 1)) 5000 100 1 0 20 8:100" >"$R/before/office-renders"
  echo "$((T0 + 98)) 5000 110 3 0 20 8:110" >"$R/after/office-renders"
  report
  [ "$status" -eq 1 ]
  [[ "$output" == *"Office render (open office, 10 renders): median 8 ms, 99th 8 ms, longest 8 ms, 0 slow, cut off 2"* ]] || { echo "$output"; return 1; }
}

@test "an office that was reloaded during the run, or did not report in it, is not measured" {
  echo "$((T0 - 1)) 5000 100 1 0 20 8:100" >"$R/before/office-renders"
  echo "$((T0 + 98)) 6000 10 0 0 20 8:10" >"$R/after/office-renders"
  report
  [ "$status" -eq 0 ]
  [[ "$output" == *"Office render (open office): not measured"* ]]
  echo "$((T0 - 1)) 5000 100 1 0 20 8:100" >"$R/after/office-renders"
  report
  [[ "$output" == *"Office render (open office): not measured"* ]]
}

@test "a message sent late, and one never sent, miss the target" {
  sed -i 's/speech end 3100, transcribed 3900, sent 4020/speech end 3100, transcribed 4500, sent 4700/' "$R/listener.log"
  report
  [ "$status" -eq 1 ]
  [[ "$output" == *"Spoken message: sent 1.60 s after the end of speech"* ]]
  [[ "$output" == *"Targets missed: spoken message" ]]
  sed -i '/sent to amy/d; /timing ms/d' "$R/listener.log"
  report
  [ "$status" -eq 1 ]
  [[ "$output" == *"Spoken message: not sent"* ]]
  [[ "$output" == *"Other speech sent: none"* ]]
}

@test "a listener that fell behind misses the target, by its worst line" {
  cat >>"$R/listener.log" <<'EOF'
2026-12-04 15:01:22 behind: lag 6.2 s, 190 frames waiting, 5.9 s on one frame
2026-12-04 15:01:27 behind: lag 11.2 s, 340 frames waiting, 10.9 s on one frame
2026-12-04 15:01:40 caught up: behind for 19.0 s, lag at most 14.5 s
EOF
  report
  [ "$status" -eq 1 ]
  [[ "$output" == *"Listener: at most 14.50 s behind, at most 10.90 s on one frame"* ]] || { echo "$output"; return 1; }
  [[ "$output" == *"Targets missed: listener" ]]
}

@test "a listener that never closed the conversation says so" {
  sed -i '/conversation closed/d' "$R/listener.log"
  report
  [[ "$output" == *"Closing word: the conversation was still open 15 s after it"* ]] || { echo "$output"; return 1; }
}

@test "pressure over the targets misses them" {
  pressure 12000000 >"$R/after/app.cpu" # 7%
  pressure 7000000 >"$R/after/memory"   # 2%
  report
  [ "$status" -eq 1 ]
  [[ "$output" == *"Targets missed: cpu pressure, memory pressure" ]]
}

@test "pressure that could not be read is not measured" {
  rm "$R/before/app.cpu" "$R/after/app.cpu"
  report
  [ "$status" -eq 1 ]
  [[ "$output" == *"CPU pressure: 40.0% of the time on the machine, 31.2% for the crew, herdr-app not measured"* ]] || { echo "$output"; return 1; }
  [[ "$output" == *"Targets missed: cpu pressure (not measured)" ]]
}

@test "report of a folder that is not a run's is refused" {
  LOH_WORKSPACE="$WS" run --separate-stderr env PATH="$BIN" "$LOH" loadtest report "$BATS_TEST_TMPDIR"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"not a load test's folder"* ]]
  LOH_WORKSPACE="$WS" run --separate-stderr env PATH="$BIN" "$LOH" loadtest nonsense
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"Usage: loh loadtest"* ]]
}

# The whole scenario, short: the fake engine of the wake-word tests hears line
# <k> of $D/transcripts in audio whose samples are all <k>.
scenario_audio() {
  A="$BATS_TEST_TMPDIR/audio"
  mkdir -p "$A"
  python3 - "$A" <<'PY'
import array, sys
for name, value, seconds in (("message", 1, 1.5), ("talk", 2, 4), ("bye", 3, 1.2)):
    with open("%s/%s.raw" % (sys.argv[1], name), "wb") as f:
        f.write(array.array("h", [value] * int(seconds * 16000)).tobytes())
PY
  heard "Amy, is the build green?" "and then we went to the market and it rained." "Thanks, bye."
  for t in cp chmod; do ln -sf "$(type -P "$t")" "$BIN/$t"; done
  export LOH_LOADTEST_AUDIO="$A" LOH_LOADTEST_SETTLE=0.5 LOH_LOADTEST_AFTER=6
}

@test "the scenario sends the message, reads a reply aloud, plays the talk and the closing word, and reports" {
  scenario_audio
  LOH_WORKSPACE="$WS" run --separate-stderr env PATH="$BIN" "$LOH" loadtest --suites 1 --workers 1 --talk 4 --keep "$R.kept"
  [ -f "$R.kept/listener.log" ] || { echo "$output"; echo "$stderr"; return 1; }
  grep -q 'sent to amy' "$R.kept/listener.log"
  grep -q 'conversation closed' "$R.kept/listener.log"
  [[ "$output" == *"Load test: 1 suite of 1 worker, 4 s of background talk, "* ]] || { echo "$output"; return 1; }
  [[ "$output" == *"Spoken message: sent "*" s after the end of speech"* ]]
  [[ "$output" == *"Closing word: the conversation closed "* ]]
  [[ "$output" == *"Office render (probe): not measured (herdr-app check did not run)"* ]]
  # The reply was handed to `loh speak`, as an agent's is.
  grep -q '^speak|amy|' "$D/calls.log"
  # Nothing of it reached the workspace it was run from, and nothing is left running.
  [ ! -e "$WS/.loh/wake" ] && [ ! -e "$WS/.loh/conversation" ]
  ! pgrep -f "$R.kept" >/dev/null
}

# The suites are batch work, as a coder's tests are (#233): each is started in a
# scope of the batch class, and ends by itself if the run is killed outright.
@test "the scenario starts each suite in the batch class, with a time limit of its own" {
  scenario_audio
  printf '#!/usr/bin/env bash\nexit 0\n' >"$BIN/systemctl"
  cat >"$BIN/systemd-run" <<SH
#!/usr/bin/env bash
printf '%s\\n' "\$*" >>"$D/systemd-run.log"
while [[ \$# -gt 0 && "\$1" != -- ]]; do shift; done
shift
exec "\$@"
SH
  chmod +x "$BIN/systemctl" "$BIN/systemd-run"
  for t in timeout date; do [ -e "$BIN/$t" ] || ln -s "$(type -P "$t")" "$BIN/$t"; done
  LOH_CLASSES=on XDG_RUNTIME_DIR="$BATS_TEST_TMPDIR" LOH_BATCH_QUOTA=250% LOH_WORKSPACE="$WS" \
    run --separate-stderr env PATH="$BIN" "$LOH" loadtest --suites 2 --workers 1 --talk 4
  [[ "$output" == *"Batch work: capped at 250%, each scope at 125%"* ]] || { echo "$output"; echo "$stderr"; return 1; }
  grep -qE -- '^--user --scope --quiet --slice=loh_batch\.slice --unit=loh-batch-loadtest-suite0-[0-9]+-[0-9]+ -p CPUQuota=125% -- timeout 304 bash -c ' "$D/systemd-run.log"
  grep -qE -- '--unit=loh-batch-loadtest-suite1-[0-9]+-[0-9]+ -p CPUQuota=125% -- timeout 304 bash -c ' "$D/systemd-run.log"
}

@test "the report says whether batch work was capped" {
  report
  [[ "$output" != *"Batch work"* ]]
  echo "batch=200%, each scope at 100%" >>"$R/meta"
  report
  [[ "$output" == *$'\nBatch work: capped at 200%, each scope at 100%\n'* ]] || { echo "$output"; return 1; }
  sed -i 's/^batch=.*/batch=off/' "$R/meta"
  report
  [[ "$output" == *$'\nBatch work: no cap (the resource classes are off)\n'* ]]
}

@test "the scenario's own folder is removed unless it is kept" {
  scenario_audio
  mkdir "$BATS_TEST_TMPDIR/tmp"
  LOH_WORKSPACE="$WS" TMPDIR="$BATS_TEST_TMPDIR/tmp" run --separate-stderr env PATH="$BIN" "$LOH" loadtest --suites 0 --talk 1
  [ -d "$BATS_TEST_TMPDIR/tmp" ]
  [ -z "$(ls "$BATS_TEST_TMPDIR/tmp")" ]
}

@test "a run with no clock speed says nothing of it" {
  rm "$R/before/mhz"
  report
  [ "$status" -eq 0 ]
  [[ "$output" != *"CPU clock"* ]]
}

@test "a probe whose every render was cut off has no times to give" {
  printf '%s\n' "1050 interrupted" "1052 interrupted" >"$R/probe.log"
  report
  [ "$status" -eq 1 ]
  [[ "$output" == *$'Office render (probe, 2 runs): none finished, cut off 2\n'* ]] || { echo "$output"; return 1; }
}

# The probe never shows on the desktop (#248): it runs on a display of its own.
fake_app() {
  fake herdr-app <<'SH'
printf 'wayland=%s display=%s\n' "${WAYLAND_DISPLAY-unset}" "${DISPLAY-unset}" >>"$D/app.log"
echo "PROBE render=12 panel=1"
exit 1
SH
}

@test "the probe runs on an X display of its own, never on the desktop's" {
  scenario_audio
  fake_app
  fake Xvfb <<'SH'
printf '%s\n' "$*" >>"$D/xvfb.log"
echo 97 >&3
exec 3>&-
echo $$ >"$D/xvfb.pid"
while :; do read -r -t 1 _ <> <(:) || true; done
SH
  WAYLAND_DISPLAY=wayland-0 DISPLAY=:0 LOH_WORKSPACE="$WS" run --separate-stderr env PATH="$BIN" "$LOH" loadtest --suites 1 --workers 1 --talk 4
  [[ "$output" == *"Office render (probe, "*" runs): median 12 ms"* ]] || { echo "$output"; echo "$stderr"; return 1; }
  [ -s "$D/app.log" ]
  ! grep -qv '^wayland=unset display=:97$' "$D/app.log" || { cat "$D/app.log"; return 1; }
  grep -q -- '-displayfd 3' "$D/xvfb.log"
  # The display ends with the run.
  ! kill -0 "$(cat "$D/xvfb.pid")" 2>/dev/null
}

@test "without Xvfb the probe is not run at all, and the report says why" {
  scenario_audio
  fake_app
  WAYLAND_DISPLAY=wayland-0 DISPLAY=:0 LOH_WORKSPACE="$WS" run --separate-stderr env PATH="$BIN" "$LOH" loadtest --suites 1 --workers 1 --talk 4
  [ ! -e "$D/app.log" ]
  [[ "$output" == *"Office render (probe): not measured (Xvfb is not installed, and the probe is never run on the desktop)"* ]] || { echo "$output"; return 1; }
  [[ "$output" == *"office render (probe, not measured)"* ]]
}

@test "an Xvfb that does not start means no probe, and the report says so" {
  scenario_audio
  fake_app
  fake Xvfb <<'SH'
exit 1
SH
  LOH_WORKSPACE="$WS" run --separate-stderr env PATH="$BIN" "$LOH" loadtest --suites 1 --workers 1 --talk 4
  [ ! -e "$D/app.log" ]
  [[ "$output" == *"Office render (probe): not measured (Xvfb did not start, and the probe is never run on the desktop)"* ]] || { echo "$output"; return 1; }
}

@test "loadtest: the stand-ins for herdr, the probe's and the parity check's, have everything the office takes from herdr" {
  command -v node >/dev/null || skip "node not installed"
  run node -e '
const fs = require("fs");
const [office, probe, parity] = process.argv.slice(1);
const names = (re, text) => [...text.matchAll(re)].flatMap((m) => m[1].split(",").map((n) => n.trim().split(" ")[0])).filter(Boolean);
const wanted = new Set(fs.readdirSync(office).filter((f) => f.endsWith(".js")).flatMap((f) => names(/import \{([^}]*)\} from "herdr"/g, fs.readFileSync(`${office}/${f}`, "utf8"))));
const stubs = { probe: fs.readFileSync(probe, "utf8"), parity: fs.readFileSync(parity, "utf8").match(/const HERDR = `([\s\S]*?)`;/)[1] };
for (const [name, src] of Object.entries(stubs)) {
  const has = new Set([...names(/export \{([^}]*)\} from "herdr"/g, src), ...[...src.matchAll(/export (?:const|(?:async )?function) (\w+)/g)].map((m) => m[1])]);
  const missing = [...wanted].filter((n) => !has.has(n));
  if (missing.length) console.log(`${name}: ${missing.join(" ")}`);
}' "$REPO_ROOT/office/crew-office" "$REPO_ROOT/lib/loh/loadtest/probe/fake-herdr.js" "$REPO_ROOT/test/office-parity/office.mjs"
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
}
