#!/usr/bin/env bats

bats_require_minimum_version 1.5.0
load test_helper
load upload_helper

# loh tell <to> <text> --attach <file>...: the files are copied (loh upload) and
# listed under the text. hc is scripted: its state from $HC_STATE, and every
# delivered text, whole, in $SENT.

setup() {
  upload_setup
  local bin="$BATS_TEST_TMPDIR/hcbin"
  mkdir -p "$bin"
  cat >"$bin/hc" <<'SH'
#!/usr/bin/env bash
case "$1" in
  get) printf '{"state":"live","status":{"state":"%s"}}\n' "$HC_STATE" ;;
  send) printf '%s' "${@: -1}" >"$SENT" ;;
esac
SH
  chmod +x "$bin/hc"
  export PATH="$bin:$PATH" HC_STATE=idle SENT="$BATS_TEST_TMPDIR/sent"
}

uploads() { find "$WS/.loh/uploads" -type f 2>/dev/null | wc -l; }

# up <name>: the path of the one upload ending in <name>.
up() { find "$WS/.loh/uploads" -type f -name "*-$1"; }

@test "tell --attach copies the files and lists them under the text, as the agent reads them" {
  printf x >"$SRC/kitchen.jpg"
  printf x >"$SRC/hall.PNG"
  printf x >"$SRC/walkthrough.mp4"
  FAKE_DURATION=42.3 run --separate-stderr "$LOH" tell sara "Here are the kitchen and the hall, and a walk-through." \
    --attach "$SRC/kitchen.jpg" "$SRC/hall.PNG" "$SRC/walkthrough.mp4"
  [ "$status" -eq 0 ]
  v="$(up walkthrough.mp4)"
  s="${v%.mp4}"
  [ "$(cat "$SENT")" = "Here are the kitchen and the hall, and a walk-through.

Attached (3):
$(up kitchen.jpg) (photo)
$(up hall.PNG) (photo)
$v (video, 0:42)
  frames: $s-f1.jpg $s-f2.jpg $s-f3.jpg $s-f4.jpg" ]
}

@test "tell --attach with an empty text sends the list alone" {
  printf x >"$SRC/kitchen.jpg"
  run "$LOH" tell sara "" --attach "$SRC/kitchen.jpg"
  [ "$status" -eq 0 ]
  [ "$(cat "$SENT")" = "Attached (1):
$(up kitchen.jpg) (photo)" ]
}

@test "tell --attach writes a length over a minute as m:ss" {
  printf x >"$SRC/long.mov"
  FAKE_DURATION=725.9 run "$LOH" tell sara look --attach "$SRC/long.mov"
  grep -qF "$(up long.mov) (video, 12:05)" "$SENT"
}

@test "tell --attach without ffmpeg sends a video's path alone" {
  export LOH_FFMPEG=no-such-ffmpeg
  printf x >"$SRC/walkthrough.mp4"
  run "$LOH" tell sara look --attach "$SRC/walkthrough.mp4"
  [ "$status" -eq 0 ]
  [ "$(cat "$SENT")" = "look

Attached (1):
$(up walkthrough.mp4)" ]
}

@test "tell --attach sends an upload that is already there without copying it again" {
  printf x >"$SRC/walkthrough.mp4"
  copy="$(FAKE_DURATION=8 "$LOH" upload add "$SRC/walkthrough.mp4" | jq -r .path)"
  n="$(uploads)"
  FAKE_DURATION=8 run "$LOH" tell sara look --attach "$copy"
  [ "$status" -eq 0 ]
  [ "$(uploads)" -eq "$n" ]
  grep -qxF "$copy (video, 0:08)" "$SENT"
  grep -qF "  frames: ${copy%.mp4}-f1.jpg" "$SENT"
}

@test "tell --attach takes a path relative to the folder it runs in" {
  printf x >"$SRC/kitchen.jpg"
  cd "$SRC"
  LOH_WORKSPACE="$WS" run "$LOH" tell sara look --attach kitchen.jpg
  [ "$status" -eq 0 ]
  grep -qxF "$(up kitchen.jpg) (photo)" "$SENT"
}

@test "tell --attach sends nothing when one file cannot be attached, and says which" {
  printf x >"$SRC/kitchen.jpg"
  printf x >"$SRC/floorplan.pdf"
  run --separate-stderr "$LOH" tell sara look --attach "$SRC/kitchen.jpg" "$SRC/floorplan.pdf"
  [ "$status" -eq 1 ]
  [ "$stderr" = "loh: floorplan.pdf isn't a photo or video, so it wasn't attached." ]
  [ ! -e "$SENT" ]
}

@test "tell --attach takes 10 files and refuses 11, before copying any" {
  files=()
  for i in $(seq 11); do
    printf x >"$SRC/p$i.jpg"
    files+=("$SRC/p$i.jpg")
  done
  run --separate-stderr "$LOH" tell sara look --attach "${files[@]}"
  [ "$status" -eq 1 ]
  [ "$stderr" = "loh: A message can carry 10 files." ]
  [ ! -e "$SENT" ]
  [ "$(uploads)" -eq 0 ]
  run "$LOH" tell sara look --attach "${files[@]:0:10}"
  [ "$status" -eq 0 ]
  grep -qxF "Attached (10):" "$SENT"
}

@test "tell --attach to a blocked agent copies nothing" {
  export HC_STATE=blocked
  printf x >"$SRC/kitchen.jpg"
  run --separate-stderr "$LOH" tell sara look --attach "$SRC/kitchen.jpg"
  [ "$status" -eq 9 ]
  [ ! -e "$SENT" ]
  [ "$(uploads)" -eq 0 ]
}

@test "tell still delivers a text that is the word --attach" {
  run "$LOH" tell sara --attach
  [ "$status" -eq 0 ]
  [ "$(cat "$SENT")" = "--attach" ]
}

@test "tell joins the words before --attach into the text" {
  printf x >"$SRC/kitchen.jpg"
  run "$LOH" tell sara the new kitchen --attach "$SRC/kitchen.jpg"
  [ "$(head -n 1 "$SENT")" = "the new kitchen" ]
}

@test "the panel writes the pending message exactly as loh tell sends it" {
  command -v node >/dev/null || skip "node not installed"
  printf x >"$SRC/kitchen.jpg"
  printf x >"$SRC/walkthrough.mp4"
  a="$(FAKE_DURATION=42 "$LOH" upload add "$SRC/kitchen.jpg")"
  b="$(FAKE_DURATION=42 "$LOH" upload add "$SRC/walkthrough.mp4")"
  FAKE_DURATION=42 "$LOH" tell sara "$(printf 'two lines\nof text')" --attach "$(jq -r .path <<<"$a")" "$(jq -r .path <<<"$b")"
  cp "$REPO_ROOT/office/crew-office/chat.js" "$BATS_TEST_TMPDIR/chat.mjs"
  node --input-type=module -e "import * as chat from '$BATS_TEST_TMPDIR/chat.mjs';
    process.stdout.write(chat.attachedText(process.argv[1], [JSON.parse(process.argv[2]), JSON.parse(process.argv[3])]))" \
    "$(printf 'two lines\nof text')" "$a" "$b" >"$BATS_TEST_TMPDIR/js"
  cmp "$SENT" "$BATS_TEST_TMPDIR/js"
  # And it reads it back.
  run node --input-type=module -e "import * as chat from '$BATS_TEST_TMPDIR/chat.mjs';
    const r = chat.parseAttached(process.argv[1]); console.log(r.files.length, JSON.stringify(r.text))" "$(cat "$SENT")"
  [ "$output" = '2 "two lines\nof text"' ]
}
