# Helpers for the voice tests (voice, voices, listen, speak, read aloud). Load
# after test_helper. PATH for loh is rebuilt from symlinks and fakes in $BIN,
# so the real pw-record, pw-play, piper, whisper-ctranslate2 and wpctl can
# never be reached, and "the tool is missing" is just a removed fake.

VOICE_TOOLS="bash env true jq cat sed tr cut head tail dirname basename mkdir date printf grep wc mktemp rm mv sleep flock setsid timeout awk sort ls"

# voice_setup <cmd.sh>...: a plugin tree with those commands, a workspace in
# $WS, voice model files in $LOH_VOICES_DIR and the fakes in $BIN. The fakes
# log into $D.
voice_setup() {
  make_plugin_tree
  local c t p
  BIN="$BATS_TEST_TMPDIR/bin"
  D="$BATS_TEST_TMPDIR/fake"
  WS="$BATS_TEST_TMPDIR/ws"
  export D BIN WS LOH_WORKSPACE="$WS" LOH_VOICES_DIR="$BATS_TEST_TMPDIR/voices"
  export LOH_LISTEN_GRACE=0.3
  mkdir -p "$BIN" "$D" "$WS/.loh" "$LOH_VOICES_DIR"
  for c in "$@"; do cp "$REPO_ROOT/lib/loh/$c" "$PLUGIN_TREE/lib/loh/$c"; done
  printf 'name: demo\nrepos:\n  - name: api\n    path: ./api\n    branch: main\n    github: acme/api\n' >"$WS/.loh/workspace.md"
  export LARCENY_CONFIG_DIR="$BATS_TEST_TMPDIR/larceny"
  for t in $VOICE_TOOLS; do
    p="$(type -P "$t" || true)" # -P: the file, even for a builtin (true)
    [[ -z "$p" || "$p" != /* ]] || ln -sf "$p" "$BIN/$t"
  done
  for t in en_US-amy en_GB-jenny_dioco en_US-lessac en_US-kristin en_GB-cori \
    en_US-ryan en_GB-alan en_US-joe en_US-john en_GB-northern_english_male; do
    : >"$LOH_VOICES_DIR/$t-medium.onnx"
  done

  # wpctl: there is a default microphone unless $D/no-source exists.
  fake wpctl <<'SH'
[[ ! -e "$D/no-source" ]]
SH
  # pw-record: writes the file it is given, then records until it is ended.
  fake pw-record <<'SH'
printf '%s\n' "$*" >>"$D/record.log"
[[ ! -e "$D/record-fails" ]] || exit 1
printf 'audio\n' >"${@: -1}"
exec sleep 30
SH
  # whisper-ctranslate2: writes $D/transcript as <output_dir>/<audio name>.txt.
  fake whisper-ctranslate2 <<'SH'
printf '%s\n' "$*" >>"$D/whisper.log"
audio="${@: -1}" out=.
[[ -f "$audio" ]] || exit 9
while [[ $# -gt 0 ]]; do
  [[ "$1" != --output_dir ]] || out="$2"
  shift
done
echo "engine noise on stdout"
echo "engine noise on stderr" >&2
[[ ! -e "$D/whisper-fails" ]] || exit 1
name="$(basename "$audio")"
cat "$D/transcript" >"$out/${name%.*}.txt" 2>/dev/null || : >"$out/${name%.*}.txt"
SH
  # piper --output-raw: the "audio" it writes to stdout is the text it was given
  # on stdin.
  fake piper <<'SH'
model="" raw=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -m) model="$2"; shift ;;
    --output-raw) raw=1 ;;
  esac
  shift
done
[[ -n "$raw" ]] || exit 2
printf '%s\n' "$(basename "$model")" >>"$D/piper.log"
tr '\n' ' ' | sed 's/ *$//'
SH
  # pw-play: logs "start|<text>|<.loh/speaking>", waits while $D/hold exists,
  # then logs "end|<text>".
  fake pw-play <<'SH'
text="$(cat "${@: -1}")"
printf 'start|%s|%s\n' "$text" "$(cat "$WS/.loh/speaking" 2>/dev/null)" >>"$D/play.log"
while [[ -e "$D/hold" ]]; do sleep 0.05; done
printf 'end|%s\n' "$text" >>"$D/play.log"
SH
}

# drop_fake <name>: take a command off loh's PATH.
drop_fake() {
  local name="${1:?}"
  rm -f "${BIN:?}/$name"
}

# fake <name>: install a fake command in $BIN from the script on stdin. The
# old entry goes first, so a symlink to a real tool is never written through.
fake() {
  local name="${1:?}"
  drop_fake "$name"
  { echo '#!/usr/bin/env bash'; cat; } >"${BIN:?}/$name"
  chmod +x "${BIN:?}/$name"
}

# loh_v <args...>: run the plugin tree's loh with only $BIN on PATH.
loh_v() { env PATH="$BIN" "$LOH" "$@"; }

# wait_for <seconds> <command...>: poll until the command succeeds.
wait_for() {
  local end=$((SECONDS + $1 + 1))
  shift
  until "$@" 2>/dev/null; do
    ((SECONDS < end)) || return 1
    sleep 0.05
  done
}

# voice_teardown: end whatever a test left recording or speaking. Only the
# process groups loh itself wrote down in this test's workspace are ended.
voice_teardown() {
  local f pid
  for f in "${WS:?}/.loh/listen/rec.pid" "${WS:?}/.loh/speak/worker.pid"; do
    [[ -f "$f" ]] || continue
    pid="$(cat "$f")"
    [[ "$pid" =~ ^[0-9]+$ ]] && ((pid > 1)) && kill -KILL -- "-$pid" 2>/dev/null
  done
  return 0
}
