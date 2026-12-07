# shellcheck shell=bash
# loh upload add <file>:   copy a photo or video into <workspace>/.loh/uploads/,
#                          make a video's frames and the office's pictures of it.
# loh upload info <upload>: the same description of a file already there.
# loh upload rm <upload>:  delete an upload, its frames and its pictures.
#
# The office's chat panel runs `add` when Matt attaches a file and `rm` when he
# takes one out again. `loh tell --attach` uses `add` and `info`.
#
# The copy is <workspace>/.loh/uploads/YYYY-MM-DD/HHMMSS-<name>; a video's four
# still frames are beside it (-f1.jpg to -f4.jpg: its start and each quarter),
# so an agent can see it without a player. The pictures the office draws are
# under herdr-app's folder (upload_pictures_dir in common.sh): <file>.tile.png
# (112 px square), .sq.png (184 px square) and .fit.png (within 480x360), made
# with magick, else ffmpeg; with neither, a photo is copied there as
# <file>.full.<ext>. `add` also deletes uploads older than 30 days.
#
# add and info print one line of JSON:
#   {"path":..,"name":..,"kind":"photo"|"video","secs":<whole seconds>|null,
#    "frames":[..],"ffmpeg":true|false}
# ffmpeg is false when ffmpeg or ffprobe is missing: a video then has no frames
# and no length.
#
# Photos (png, jpg, webp, gif) may be up to 20 MB, videos (mp4, mov, webm) up to
# 500 MB, going by the name and by the file's first bytes. A file add will not take is exit 3 and one "loh: ..." line the panel
# shows as it is; nothing is copied.
set -euo pipefail
# shellcheck source=common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

PHOTO_MAX=20000000
VIDEO_MAX=500000000

usage() {
  echo "Usage: loh upload add <file> | info <upload> | rm <upload>" >&2
  exit 2
}

# refuse <line>: this file is not attached.
refuse() {
  printf 'loh: %s\n' "$1" >&2
  exit 3
}

ffmpeg_bin="${LOH_FFMPEG:-ffmpeg}"
ffprobe_bin="${LOH_FFPROBE:-ffprobe}"
magick_bin="${LOH_MAGICK:-magick}"
have() { command -v "$1" >/dev/null 2>&1; }

# limited <cmd...>: a tool that hangs on a bad file must not hang the send.
limited() {
  if have timeout; then timeout 60 "$@"; else "$@"; fi
}

# ff <args...>: ffmpeg, reading files only (a video can name addresses to fetch).
ff() {
  limited "$ffmpeg_bin" -nostdin -v error -protocol_whitelist file "$@" >/dev/null 2>&1
}

kind_of() {
  [[ "$1" == *.* ]] || return 0
  case "$(printf '%s' "${1##*.}" | tr '[:upper:]' '[:lower:]')" in
    png | jpg | jpeg | webp | gif) echo photo ;;
    mp4 | mov | webm) echo video ;;
  esac
}

# content_is <file> <kind>: does it start like one of that kind's types? magick
# and ffmpeg go by the content, so the name alone would let anything reach them
# (an SVG called .png, a playlist called .mp4).
content_is() {
  local start
  start="$(head -c 12 -- "$1" | od -An -tx1 | tr -d ' \n')"
  case "$2:$start" in
    photo:89504e470d0a1a0a* | photo:ffd8ff* | photo:474946383[79]61* | photo:52494646????????57454250*) ;;
    # mp4 and mov are boxes, named after their 4-byte length; webm is EBML.
    video:????????66747970* | video:????????6d6f6f76* | video:????????6d646174* | video:????????77696465*) ;;
    video:????????66726565* | video:????????736b6970* | video:????????706e6f74* | video:1a45dfa3*) ;;
    *) return 1 ;;
  esac
}

# size_text <bytes>: "20.1 MB" or "1.4 GB", rounded up so it never reads as the limit.
size_text() {
  local unit=MB step=100000 t
  (($1 < 1000000000)) || { unit=GB step=100000000; }
  t=$((($1 + step - 1) / step))
  if ((t % 10)); then printf '%d.%d %s\n' $((t / 10)) $((t % 10)) "$unit"; else printf '%d %s\n' $((t / 10)) "$unit"; fi
}

# duration_of <video>: its length in seconds, or nothing.
duration_of() {
  local d
  d="$(limited "$ffprobe_bin" -v error -protocol_whitelist file -show_entries format=duration \
    -of default=noprint_wrappers=1:nokey=1 "$1" 2>/dev/null | head -n 1)" || return 0
  [[ "$d" =~ ^[0-9]+(\.[0-9]+)?$ ]] && printf '%s\n' "$d"
  return 0
}

# make_frames <video> <seconds or empty>: the four frames, or the first alone
# when the length is not known.
make_frames() {
  local stem="${1%.*}" i at out
  for i in 1 2 3 4; do
    [[ -n "$2" || "$i" == 1 ]] || break
    at="$(awk -v d="${2:-0}" -v i="$i" 'BEGIN { printf "%.3f", d * (i - 1) / 4 }')"
    out="$stem-f$i.jpg"
    ff -ss "$at" -i "$1" -frames:v 1 \
      -vf "scale=w='min(1568,iw)':h='min(1568,ih)':force_original_aspect_ratio=decrease" \
      -q:v 3 -update 1 -y "$out" || true
    [[ -s "$out" ]] || rm -f -- "$out"
  done
}

# picture <source> <out> <square side, or 0 for the fitted one>
picture() {
  if have "$magick_bin"; then
    local how=(-resize '480x360>')
    (($3 == 0)) || how=(-resize "${3}x${3}^" -gravity center -extent "${3}x${3}")
    limited "$magick_bin" "$1[0]" -auto-orient -filter Lanczos "${how[@]}" "png:$2" >/dev/null 2>&1
  elif have "$ffmpeg_bin"; then
    local vf="scale=w='min(480,iw)':h='min(360,ih)':force_original_aspect_ratio=decrease"
    (($3 == 0)) || vf="scale=$3:$3:force_original_aspect_ratio=increase,crop=$3:$3"
    ff -i "$1" -frames:v 1 -vf "$vf" -update 1 -y "$2"
  else
    return 1
  fi
}

# make_pictures <upload> <kind>: what the office draws. A video's are its first
# frame's; without one it has none, and the office draws a film tile.
make_pictures() {
  local from="$1" base day="${1%/*}"
  base="$(upload_pictures_dir "$root")/${day##*/}/${1##*/}"
  [[ "$2" == photo ]] || from="${1%.*}-f1.jpg"
  [[ -f "$from" ]] || return 0
  mkdir -p "${base%/*}" 2>/dev/null || return 0
  if picture "$from" "$base.tile.png" 112 && picture "$from" "$base.sq.png" 184 && picture "$from" "$base.fit.png" 0; then
    return 0
  fi
  rm -f -- "$base.tile.png" "$base.sq.png" "$base.fit.png" 2>/dev/null || true
  [[ "$2" != photo ]] || cp -- "$from" "$base.full.${1##*.}" 2>/dev/null || true
}

# describe <upload> <name> <kind>: the JSON line.
describe() {
  local secs=null ok=false frames=() i d
  if have "$ffmpeg_bin" && have "$ffprobe_bin"; then ok=true; fi
  if [[ "$3" == video ]]; then
    for i in 1 2 3 4; do
      [[ ! -f "${1%.*}-f$i.jpg" ]] || frames+=("${1%.*}-f$i.jpg")
    done
    if [[ "$ok" == true ]]; then
      d="$(duration_of "$1")"
      [[ -z "$d" ]] || secs="${d%.*}"
    fi
  fi
  jq -cn --arg path "$1" --arg name "$2" --arg kind "$3" --argjson secs "$secs" --argjson ffmpeg "$ok" \
    '{path: $path, name: $name, kind: $kind, secs: $secs, frames: $ARGS.positional, ffmpeg: $ffmpeg}' \
    --args "${frames[@]}"
}

add() {
  local src="$1" name kind size max word day dir stamp safe ext stem base n err dest d=""
  name="$(printf '%s' "${src##*/}" | LC_ALL=C tr '\000-\037\177' ' ')"
  kind="$(kind_of "${src##*/}")"
  [[ -n "$kind" ]] || refuse "$name isn't a photo or video, so it wasn't attached."
  unsaved() { refuse "Couldn't save $name to .loh/uploads: $1. It wasn't attached."; }
  [[ -f "$src" ]] || unsaved "no such file"
  size="$(stat -Lc %s -- "$src" 2>/dev/null || stat -Lf %z -- "$src" 2>/dev/null)" || unsaved "it cannot be read"
  max=$PHOTO_MAX word="photo"
  [[ "$kind" == photo ]] || { max=$VIDEO_MAX word="video"; }
  ((size <= max)) || refuse "$name is $(size_text "$size"). A $word can be up to $(size_text "$max"), so it wasn't attached."
  err="$( (head -c 1 -- "$src" >/dev/null) 2>&1)" || unsaved "${err##*: }"
  content_is "$src" "$kind" || refuse "$name isn't a photo or video, so it wasn't attached."

  clean_uploads "$root"
  day="$(date +%F)" stamp="$(date +%H%M%S)"
  dir="$root/.loh/uploads/$day"
  err="$(mkdir -p -- "$dir" 2>&1)" || unsaved "${err##*: }"
  # No spaces or control characters (the message lists paths), and nothing
  # ffmpeg or magick would read as a pattern.
  # shellcheck disable=SC1003
  safe="$(printf '%s' "${src##*/}" | LC_ALL=C tr '\000-\040\177%[]*?"\047\\' '-')"
  # U+2028 and U+2029 end a line to the office's reading of the message.
  safe="${safe//$'\xe2\x80\xa8'/-}"
  safe="${safe//$'\xe2\x80\xa9'/-}"
  ext="${safe##*.}" stem="${safe%.*}"
  # By bytes: a file name holds 255, and the pictures add to this one. iconv
  # drops the character the cut leaves half of.
  stem="$(printf '%s' "$stem" | head -c 60 | iconv -c -f UTF-8 -t UTF-8 2>/dev/null)" || true
  [[ -n "$stem" ]] || stem="file"
  base="$stamp-$stem" n=1
  while :; do
    # Frames and pictures go by the stem, so the stem has to be free, not only the name.
    if ! compgen -G "$dir/$base.*" >/dev/null && ! compgen -G "$dir/$base-f[1-4].jpg" >/dev/null; then
      dest="$dir/$base.$ext"
      if err="$( (set -o noclobber && : >"$dest") 2>&1)"; then break; fi
      [[ -e "$dest" ]] || unsaved "${err##*: }"
    fi
    n=$((n + 1))
    base="$stamp-$stem-$n"
  done
  # A copy cut short (a full disk, a killed caller) is not left behind.
  trap 'rm -f -- "$dest"' EXIT
  trap 'exit 1' INT TERM
  err="$(cp -- "$src" "$dest" 2>&1)" || unsaved "${err##*: }"
  trap - EXIT INT TERM

  if [[ "$kind" == video ]] && have "$ffmpeg_bin" && have "$ffprobe_bin"; then
    d="$(duration_of "$dest")"
    make_frames "$dest" "$d"
  fi
  make_pictures "$dest" "$kind"
  describe "$dest" "$name" "$kind"
}

# upload_path <path>: the upload it names, spelled from the workspace root, or
# die: only a plain file in a day folder of this workspace's uploads counts.
upload_path() {
  local file="${1##*/}" parent real up day
  [[ -f "$1" && ! -L "$1" ]] || die "not an upload: $1"
  parent="$(cd -P -- "$(dirname -- "$1")" && pwd)" || die "not an upload: $1"
  up="$(cd -P -- "$root/.loh/uploads" 2>/dev/null && pwd)" || die "not an upload: $1"
  day="${parent##*/}" real="${parent%/*}"
  [[ "$real" == "$up" && "$day" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || die "not an upload: $1"
  printf '%s/.loh/uploads/%s/%s\n' "$root" "$day" "$file"
}

[[ $# -eq 2 && "$1" =~ ^(add|info|rm)$ ]] || usage
need jq
root="$(workspace_root)"
[[ -d "$root/.loh" ]] || die "no .loh folder in $root"

case "$1" in
  add)
    add "$2"
    ;;
  info)
    path="$(upload_path "$2")"
    kind="$(kind_of "${path##*/}")"
    [[ -n "$kind" ]] || die "not a photo or video: $2"
    name="${path##*/}"
    describe "$path" "${name#[0-9][0-9][0-9][0-9][0-9][0-9]-}" "$kind"
    ;;
  rm)
    path="$(upload_path "$2")"
    day="${path%/*}"
    base="$(upload_pictures_dir "$root")/${day##*/}/${path##*/}"
    [[ "$(kind_of "${path##*/}")" != video ]] || rm -f -- "${path%.*}"-f[1-4].jpg
    rm -f -- "$path" "$base.tile.png" "$base.sq.png" "$base.fit.png" "$base.full.${path##*.}"
    ;;
esac
