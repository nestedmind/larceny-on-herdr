#!/usr/bin/env bats

bats_require_minimum_version 1.5.0
load test_helper
load upload_helper

setup() {
  upload_setup
}

# --- add: the copy -----------------------------------------------------------

@test "upload add copies a photo under .loh/uploads/<date>/HHMMSS-<name> and says what it made" {
  mk "$SRC/kitchen.jpg" JPEG
  add "$SRC/kitchen.jpg"
  [ "$status" -eq 0 ]
  path="$(jq -r .path <<<"$output")"
  [[ "$path" =~ ^"$WS"/\.loh/uploads/"$TODAY"/[0-9]{6}-kitchen\.jpg$ ]]
  cmp "$path" "$SRC/kitchen.jpg"
  [ -f "$SRC/kitchen.jpg" ]
  [ "$(jq -c '[.name,.kind,.secs,.frames,.ffmpeg]' <<<"$output")" = '["kitchen.jpg","photo",null,[],true]' ]
}

@test "upload add makes the tile, square and fitted copies under herdr-app's folder" {
  mk "$SRC/kitchen.jpg"
  add "$SRC/kitchen.jpg"
  path="$(jq -r .path <<<"$output")"
  base="$(thumbs_of "$path")"
  [ -f "$base.tile.png" ]
  [ -f "$base.sq.png" ]
  [ -f "$base.fit.png" ]
  [ ! -e "$base.full.jpg" ]
  grep -q -- '112x112' "$TOOLS_LOG"
  grep -q -- '184x184' "$TOOLS_LOG"
  grep -q -- '480x360>' "$TOOLS_LOG"
}

@test "upload add takes png, jpg, jpeg, webp, gif, mp4, mov and webm in any case" {
  for f in a.png b.JPG c.jpeg d.webp e.gif f.mp4 g.MOV h.webm; do
    mk "$SRC/$f"
    add "$SRC/$f"
    [ "$status" -eq 0 ]
  done
}

@test "upload add refuses a file that is not a photo or video, and copies nothing" {
  printf x >"$SRC/floorplan.pdf"
  add "$SRC/floorplan.pdf"
  [ "$status" -eq 3 ]
  [ "$stderr" = "loh: floorplan.pdf isn't a photo or video, so it wasn't attached." ]
  [ ! -e "$WS/.loh/uploads/$TODAY" ] || [ -z "$(ls "$WS/.loh/uploads/$TODAY")" ]
}

@test "upload add takes a photo of 20 MB and refuses one byte more" {
  mk "$SRC/ok.jpg"
  truncate -s 20000000 "$SRC/ok.jpg"
  add "$SRC/ok.jpg"
  [ "$status" -eq 0 ]
  truncate -s 20000001 "$SRC/big.jpg"
  add "$SRC/big.jpg"
  [ "$status" -eq 3 ]
  [ "$stderr" = "loh: big.jpg is 20.1 MB. A photo can be up to 20 MB, so it wasn't attached." ]
  [ -z "$(find "$WS/.loh/uploads" -name '*big.jpg')" ]
}

@test "upload add refuses a video over 500 MB" {
  truncate -s 1400000000 "$SRC/garden.mov"
  add "$SRC/garden.mov"
  [ "$status" -eq 3 ]
  [ "$stderr" = "loh: garden.mov is 1.4 GB. A video can be up to 500 MB, so it wasn't attached." ]
}

@test "upload add says why a file could not be saved, and leaves nothing behind" {
  mk "$SRC/kitchen.jpg"
  : >"$WS/.loh/uploads" # a file where the folder must be
  add "$SRC/kitchen.jpg"
  [ "$status" -eq 3 ]
  [[ "$stderr" == "loh: Couldn't save kitchen.jpg to .loh/uploads: "*". It wasn't attached." ]]
}

@test "upload add reports a source that is not there as not saved" {
  add "$SRC/gone.jpg"
  [ "$status" -eq 3 ]
  [ "$stderr" = "loh: Couldn't save gone.jpg to .loh/uploads: no such file. It wasn't attached." ]
}

@test "upload add keeps spaces, newlines and tool patterns out of the saved name" {
  f="$SRC/$(printf 'my photo\n100%% [1]*.jpg')"
  mk "$f"
  add "$f"
  [ "$status" -eq 0 ]
  path="$(jq -r .path <<<"$output")"
  [[ "${path##*/}" =~ ^[0-9]{6}-my-photo-100---1--\.jpg$ ]]
  [ -f "$path" ]
}

@test "upload add gives two files of one name two copies, and two videos of one stem their own frames" {
  mk "$SRC/a.mp4" one
  mk "$SRC/a.mov" two
  add "$SRC/a.mp4"
  first="$(jq -r .path <<<"$output")" f1="$(jq -r '.frames[0]' <<<"$output")"
  add "$SRC/a.mov"
  second="$(jq -r .path <<<"$output")" g1="$(jq -r '.frames[0]' <<<"$output")"
  add "$SRC/a.mp4"
  third="$(jq -r .path <<<"$output")"
  [ "$first" != "$second" ]
  [ "$first" != "$third" ]
  [ "$f1" != "$g1" ]
  [ "$(tail -c 3 "$first")" = one ]
  [ "$(tail -c 3 "$second")" = two ]
}

# --- add: videos -------------------------------------------------------------

@test "upload add makes 4 frames evenly through a video, the first at its start" {
  mk "$SRC/walkthrough.mp4"
  FAKE_DURATION=42.7 add "$SRC/walkthrough.mp4"
  [ "$status" -eq 0 ]
  path="$(jq -r .path <<<"$output")"
  stem="${path%.mp4}"
  [ "$(jq -c '[.kind,.secs]' <<<"$output")" = '["video",42]' ]
  [ "$(jq -r '.frames | join(" ")' <<<"$output")" = "$stem-f1.jpg $stem-f2.jpg $stem-f3.jpg $stem-f4.jpg" ]
  for i in 1 2 3 4; do [ -f "$stem-f$i.jpg" ]; done
  [ "$(grep '^ffmpeg .*-f[1-4]\.jpg$' "$TOOLS_LOG" | grep -o -- '-ss [0-9.]*' | cut -d' ' -f2 | tr '\n' ' ')" = "0.000 10.675 21.350 32.025 " ]
  # The tile and the log pictures are the first frame's.
  [ -f "$(thumbs_of "$path").tile.png" ]
  grep -q "^magick $stem-f1.jpg\[0\] .*tile.png" "$TOOLS_LOG"
}

@test "upload add without ffmpeg saves the video with no frames and no length" {
  export LOH_FFMPEG=no-such-ffmpeg
  mk "$SRC/walkthrough.mp4"
  add "$SRC/walkthrough.mp4"
  [ "$status" -eq 0 ]
  path="$(jq -r .path <<<"$output")"
  [ -f "$path" ]
  [ "$(jq -c '[.secs,.frames,.ffmpeg]' <<<"$output")" = '[null,[],false]' ]
  [ ! -e "$(thumbs_of "$path").tile.png" ]
}

@test "upload add without ffmpeg still makes a photo's pictures" {
  export LOH_FFMPEG=no-such-ffmpeg
  mk "$SRC/kitchen.jpg"
  add "$SRC/kitchen.jpg"
  [ -f "$(thumbs_of "$(jq -r .path <<<"$output")").tile.png" ]
}

@test "upload add makes a photo's pictures with ffmpeg when magick is missing" {
  export LOH_MAGICK=no-such-magick
  mk "$SRC/kitchen.jpg"
  add "$SRC/kitchen.jpg"
  base="$(thumbs_of "$(jq -r .path <<<"$output")")"
  [ -f "$base.tile.png" ]
  [ -f "$base.sq.png" ]
  [ -f "$base.fit.png" ]
}

@test "upload add with neither tool hands the office the photo itself" {
  export LOH_MAGICK=no-such-magick LOH_FFMPEG=no-such-ffmpeg
  mk "$SRC/kitchen.jpg"
  add "$SRC/kitchen.jpg"
  [ "$status" -eq 0 ]
  base="$(thumbs_of "$(jq -r .path <<<"$output")")"
  cmp "$base.full.jpg" "$SRC/kitchen.jpg"
  [ ! -e "$base.tile.png" ]
}

@test "upload add keeps a video whose frames cannot be made" {
  mk "$SRC/broken.mp4"
  FAKE_FFMPEG_EXIT=1 add "$SRC/broken.mp4"
  [ "$status" -eq 0 ]
  [ "$(jq -c '[.frames,.ffmpeg]' <<<"$output")" = '[[],true]' ]
  [ -f "$(jq -r .path <<<"$output")" ]
}

# --- info, rm ----------------------------------------------------------------

@test "upload info describes an upload again without copying it" {
  mk "$SRC/walkthrough.mp4"
  FAKE_DURATION=42 add "$SRC/walkthrough.mp4"
  added="$output"
  FAKE_DURATION=42 run --separate-stderr "$LOH" upload info "$(jq -r .path <<<"$added")"
  [ "$status" -eq 0 ]
  [ "$(jq -cS 'del(.name)' <<<"$output")" = "$(jq -cS 'del(.name)' <<<"$added")" ]
  [ "$(find "$WS/.loh/uploads" -name '*.mp4' | wc -l)" -eq 1 ]
}

@test "upload rm deletes the copy, its frames and its pictures" {
  mk "$SRC/walkthrough.mp4"
  mk "$SRC/keep.jpg"
  add "$SRC/keep.jpg"
  keep="$(jq -r .path <<<"$output")"
  add "$SRC/walkthrough.mp4"
  path="$(jq -r .path <<<"$output")"
  run "$LOH" upload rm "$path"
  [ "$status" -eq 0 ]
  [ ! -e "$path" ]
  [ -z "$(find "$WS/.loh/uploads" "$HERDR_APP_HOME" -name '*walkthrough*')" ]
  [ -f "$keep" ]
  [ -f "$(thumbs_of "$keep").tile.png" ]
}

@test "upload rm and info refuse anything that is not an upload of this workspace" {
  mk "$SRC/mine.jpg"
  mkdir -p "$WS/.loh/uploads/$TODAY"
  ln -s "$SRC/mine.jpg" "$WS/.loh/uploads/$TODAY/link.jpg"
  printf x >"$WS/.loh/workspace.jpg"
  for bad in "$SRC/mine.jpg" "$WS/.loh/uploads/$TODAY/../../workspace.jpg" "$WS/.loh/uploads/$TODAY/link.jpg" "$WS/.loh/uploads/$TODAY" "$WS/.loh/uploads"; do
    for cmd in rm info; do
      run --separate-stderr "$LOH" upload "$cmd" "$bad"
      [ "$status" -ne 0 ]
    done
  done
  [ -f "$SRC/mine.jpg" ]
  [ -f "$WS/.loh/workspace.jpg" ]
}

@test "upload with no or an unknown subcommand is a usage error" {
  for args in "" "add" "add a b" "rm" "nope x"; do
    # shellcheck disable=SC2086
    run --separate-stderr "$LOH" upload $args
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"Usage: loh upload"* ]]
  done
}

# --- 30 days -----------------------------------------------------------------

old_uploads() {
  OLD="$(date -d '31 days ago' +%F)" EDGE="$(date -d '30 days ago' +%F)"
  for d in "$OLD" "$EDGE" 2001-01-01 notes; do
    mkdir -p "$WS/.loh/uploads/$d" "$(thumbs_of "$WS/.loh/uploads/$d/x.jpg" | xargs dirname)"
    : >"$WS/.loh/uploads/$d/x.jpg"
    : >"$(thumbs_of "$WS/.loh/uploads/$d/x.jpg").tile.png"
  done
}

old_gone() {
  [ ! -e "$WS/.loh/uploads/$OLD" ]
  [ ! -e "$WS/.loh/uploads/2001-01-01" ]
  [ ! -e "$(dirname "$(thumbs_of "$WS/.loh/uploads/$OLD/x.jpg")")" ]
  [ -f "$WS/.loh/uploads/$EDGE/x.jpg" ]
  [ -f "$WS/.loh/uploads/notes/x.jpg" ]
}

@test "upload add deletes the day folders older than 30 days, pictures included" {
  old_uploads
  mk "$SRC/kitchen.jpg"
  add "$SRC/kitchen.jpg"
  [ "$status" -eq 0 ]
  old_gone
}

@test "office-ping deletes the day folders older than 30 days" {
  old_uploads
  run "$LOH" office-ping
  [ "$status" -eq 0 ]
  old_gone
}

# --- the real tools ----------------------------------------------------------

@test "upload add makes real frames and pictures with ffmpeg and magick" {
  PATH="$REAL_PATH" # without the stand-ins
  command -v ffmpeg >/dev/null && command -v ffprobe >/dev/null && command -v magick >/dev/null || skip "ffmpeg, ffprobe or magick not installed"
  ffmpeg -nostdin -v error -f lavfi -i testsrc=size=640x360:rate=10:duration=2 -pix_fmt yuv420p "$SRC/clip.mp4"
  magick -size 1200x300 xc:orange "$SRC/wide.png"
  add "$SRC/clip.mp4"
  [ "$status" -eq 0 ]
  [ "$(jq -c '[.secs,(.frames|length)]' <<<"$output")" = '[2,4]' ]
  path="$(jq -r .path <<<"$output")"
  [ "$(magick identify -format '%wx%h' "$(thumbs_of "$path").tile.png")" = 112x112 ]
  add "$SRC/wide.png"
  path="$(jq -r .path <<<"$output")"
  [ "$(magick identify -format '%wx%h' "$(thumbs_of "$path").sq.png")" = 184x184 ]
  [ "$(magick identify -format '%wx%h' "$(thumbs_of "$path").fit.png")" = 480x120 ]
}

@test "upload add refuses a file whose whole name is a type, with the same line" {
  printf x >"$SRC/png"
  add "$SRC/png"
  [ "$status" -eq 3 ]
  [ "$stderr" = "loh: png isn't a photo or video, so it wasn't attached." ]
}

@test "upload add stopped part way leaves no half copy behind" {
  mk "$SRC/kitchen.jpg"
  # A copy that is told to stop while it runs, as a caller that gives up would tell it.
  cat >"$BATS_TEST_TMPDIR/tools/cp" <<'SH'
#!/usr/bin/env bash
printf 'half' >"${@: -1}"
# The script itself: the highest process above this one that runs upload.sh.
p=$PPID
while up="$(ps -o ppid= -p "$p" | tr -d ' ')" && tr '\0' ' ' <"/proc/$up/cmdline" | grep -q '^bash .*/upload\.sh add'; do p="$up"; done
kill -TERM "$p"
SH
  chmod +x "$BATS_TEST_TMPDIR/tools/cp"
  add "$SRC/kitchen.jpg"
  [ "$status" -ne 0 ]
  [ -z "$(find "$WS/.loh/uploads" -type f)" ]
  [ ! -s "$TOOLS_LOG" ]
}

@test "upload add refuses a file whose content is not what its name says, and copies nothing" {
  printf '<svg xmlns="http://www.w3.org/2000/svg"/>' >"$SRC/doc.png"
  printf '#EXTM3U\n' >"$SRC/list.mp4"
  mk "$SRC/still.mp4"
  mv "$SRC/still.mp4" "$SRC/clip.jpg" # a video named as a photo
  for f in doc.png list.mp4 clip.jpg; do
    add "$SRC/$f"
    [ "$status" -eq 3 ]
    [ "$stderr" = "loh: $f isn't a photo or video, so it wasn't attached." ]
  done
  [ -z "$(find "$WS/.loh/uploads" -type f 2>/dev/null)" ]
}

@test "upload add takes a photo whose name says another kind of photo" {
  mk "$SRC/shot.jpg"
  mv "$SRC/shot.jpg" "$SRC/shot.png"
  add "$SRC/shot.png"
  [ "$status" -eq 0 ]
}

@test "upload add cuts a long name by bytes, so that its pictures still have room" {
  face=$'\xf0\x9f\x98\x80' long=""
  for _ in $(seq 60); do long+="$face"; done
  mk "$SRC/$long.jpg"
  add "$SRC/$long.jpg"
  [ "$status" -eq 0 ]
  path="$(jq -r .path <<<"$output")"
  [ "$(printf '%s' "${path##*/}" | wc -c)" -le 80 ]
  printf '%s' "${path##*/}" | iconv -f UTF-8 -t UTF-8 >/dev/null # no half a character
  [ -f "$(thumbs_of "$path").tile.png" ]
}

@test "upload add keeps a photo whose pictures cannot be made or cleared away" {
  mk "$SRC/kitchen.jpg"
  printf '#!/usr/bin/env bash\nexit 1\n' >"$BATS_TEST_TMPDIR/tools/magick"
  printf '#!/usr/bin/env bash\n[[ "$*" != *.tile.png* ]] || exit 1\nexec /bin/rm "$@"\n' >"$BATS_TEST_TMPDIR/tools/rm"
  chmod +x "$BATS_TEST_TMPDIR/tools/rm"
  add "$SRC/kitchen.jpg"
  [ "$status" -eq 0 ]
  [ -f "$(jq -r .path <<<"$output")" ]
}

@test "upload add keeps the line and paragraph separators out of the saved name" {
  f="$SRC/a"$'\xe2\x80\xa8'"b"$'\xe2\x80\xa9'"c.jpg"
  mk "$f"
  add "$f"
  [ "$status" -eq 0 ]
  [[ "$(jq -r .path <<<"$output")" == *-a-b-c.jpg ]]
}
