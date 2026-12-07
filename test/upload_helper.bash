# A workspace, a herdr-app home and stand-ins for ffmpeg, ffprobe and magick, for the tests of `loh upload`.
# CI has no ffmpeg, and the stand-ins record how they were asked ($TOOLS_LOG).

# upload_setup: sets WS, SRC (files to attach), HERDR_APP_HOME, TOOLS_LOG, TODAY and LOH, and runs from WS.
upload_setup() {
  REAL_PATH="$PATH"
  WS="$BATS_TEST_TMPDIR/ws" SRC="$BATS_TEST_TMPDIR/src"
  mkdir -p "$WS/.loh" "$SRC"
  : >"$WS/.loh/workspace.md"
  export HERDR_APP_HOME="$BATS_TEST_TMPDIR/app" TOOLS_LOG="$BATS_TEST_TMPDIR/tools.log"
  : >"$TOOLS_LOG"
  local bin="$BATS_TEST_TMPDIR/tools"
  mkdir -p "$bin"
  cat >"$bin/ffmpeg" <<'SH'
#!/usr/bin/env bash
printf 'ffmpeg %s\n' "$*" >>"$TOOLS_LOG"
[[ "${FAKE_FFMPEG_EXIT:-0}" == 0 ]] || exit "$FAKE_FFMPEG_EXIT"
printf 'PICTURE' >"${@: -1}"
SH
  cat >"$bin/ffprobe" <<'SH'
#!/usr/bin/env bash
printf 'ffprobe %s\n' "$*" >>"$TOOLS_LOG"
printf '%s\n' "${FAKE_DURATION:-8.0}"
SH
  cat >"$bin/magick" <<'SH'
#!/usr/bin/env bash
printf 'magick %s\n' "$*" >>"$TOOLS_LOG"
out="${@: -1}"
printf 'PICTURE' >"${out#png:}"
SH
  chmod +x "$bin"/*
  export PATH="$bin:$PATH"
  unset LOH_FFMPEG LOH_FFPROBE LOH_MAGICK LOH_WORKSPACE
  TODAY="$(date +%F)"
  LOH="$REPO_ROOT/bin/loh"
  cd "$WS" || return 1
}

add() {
  run --separate-stderr "$LOH" upload add "$1"
}

# thumbs_of <upload>: where the office's pictures of it are, without the ".tile.png".
thumbs_of() {
  local root="${1%/.loh/uploads/*}" rest="${1#*/.loh/uploads/}"
  printf '%s/crew-office-uploads/%s/%s\n' "$HERDR_APP_HOME" "$(printf '%s' "$root" | LC_ALL=C tr -cs 'A-Za-z0-9' '-')" "$rest"
}
