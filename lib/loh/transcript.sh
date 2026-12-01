# shellcheck shell=bash
# loh transcript --turn <name>: the last turn's final message, for `loh watch` to
# read aloud (see "The last turn" below). One JSON object:
#   {"id":..,"ts":..,"age":<seconds>,"text":..,"matt":bool,"mic":bool,"open":bool}
# with only "open" while no turn has a final message. "matt" says the turn took a
# message from Matt, "mic" that one of them was said by wake word (it starts with
# a studio microphone, see `loh wake-word`); "open" says the session goes on past
# that message. "spoken" is when the session last took a message said by wake
# word, in seconds, or 0: it comes with "open" alone too.
#
# loh transcript [--archived] <name> [--last N]: the chat of an agent, from its Claude Code
# session file, as one JSON array on stdout:
#   [{"role":"user"|"assistant","text":"...","ts":"<ISO time>","id":"<session line uuid>"}, ...]
# oldest first, newest last; N turns (default 40). The session's first user turn carries
# "launch":true when it is the launch prompt loh sent (a pasted block), even when it
# is older than the N turns shown.
#
# --archived reads a transcript that `loh release` (or `loh down`) archived: <name> is the
# folder name under <workspace>/.loh/transcripts/ (<coder>-<repo>-<ticket>, with -2, -3 when
# that was taken), the newest session file in it is used, and no terminal is asked. A missing
# archive is an error.
#
# Which file: Claude Code keeps sessions in
#   ${LOH_CLAUDE_PROJECTS:-~/.claude/projects}/<cwd, every non-alphanumeric
#   character replaced by "-">/<session>.jsonl
# The agent's cwd and argv come from `hc get`. Several agents can share a
# folder, so a session whose first lines name the agent's `--agent` value
# (`agentSetting`) is preferred; among the candidates the newest file wins.
# Without an --agent the newest file in the folder is used. With one and no
# match (the agent has not written a session yet), or no file at all, it prints [].
#
# Kept: user turns (typed text), assistant text, and messages other agents sent
# in (<hc from="tN name">...</hc>), unwrapped, as {"role":"agent","from":"name"}. A long message arrives
# with <pasted_content id="..."> around the <hc from> block: that wrapper goes too, as do
# picture and paste placeholders ([Image #2]) or whole pastes in front of it. A paste with no <hc from> inside is Matt's own turn; its wrapper is dropped too.
# Left out: thinking, tool calls and results, meta and sub-agent turns,
# <system-reminder> blocks, command echoes, <task-notification> blocks, compaction summaries and bare <hc>...</hc> notes.
# A Discord message (<channel source="discord" ...> or source="plugin:discord:discord", text inside) is Matt's turn with
# the text unwrapped and "via":"discord". A Discord message that starts a turn is a user line with isMeta and origin.kind "channel", kept
# the same way. A message Matt sent while the agent was working is not a user
# line: it is an attachment of type queued_command with origin.kind "human" (or "channel" when the prompt is a <channel> wrapper), kept as his user turn. Turns are kept whole,
# because the chat panel shows full replies. A half-written last line is skipped.
set -euo pipefail
# shellcheck source=common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

usage() {
  echo "Usage: loh transcript [--archived] <name> [--last N] | loh transcript --turn <name>" >&2
  exit 2
}
archived=""
turn=""
if [[ "${1:-}" == "--turn" ]]; then
  turn=1
  shift
  [[ $# -eq 1 ]] || usage
elif [[ "${1:-}" == "--archived" ]]; then
  archived=1
  shift
fi
[[ $# -eq 1 || $# -eq 3 ]] || usage
name="$1"
last=40
if [[ $# -eq 3 ]]; then
  [[ "$2" == "--last" ]] || usage
  last="$3"
fi
if [[ -n "$archived" ]]; then
  # a folder name: starts with a letter or digit, so "." and ".." are out; no "/"
  if [[ ! "$name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
    echo "loh: invalid archive name: $name" >&2
    exit 2
  fi
elif [[ ! "$name" =~ ^[a-z][a-z0-9-]*$ ]]; then
  echo "loh: invalid target name: $name" >&2
  exit 2
fi
if [[ ! "$last" =~ ^[1-9][0-9]*$ ]]; then
  echo "loh: --last must be a positive integer, got: $last" >&2
  exit 2
fi
need jq

agent=""
if [[ -n "$archived" ]]; then
  dir="$(workspace_root)/.loh/transcripts/$name"
  [[ -d "$dir" ]] || die "no archived transcript named $name"
else
  need hc
  info="$(hc_json get "$name")" || die "cannot look up $name"
  cwd="$(jq -r '.cwd // ""' <<<"$info")"
  agent="$(jq -r '(.argv // []) as $a | ([range(0; $a | length - 1) | select($a[.] == "--agent") | $a[. + 1]] | first) // ""' <<<"$info")"
  [[ -n "$cwd" ]] || {
    [[ -z "$turn" ]] || { echo '{"open":false}'; exit 0; }
    echo "[]"
    exit 0
  }
  dir="$(claude_session_dir "$cwd")"
fi
file=""
if [[ -d "$dir" ]]; then
  # newest first; names are uuids, so plain ls -t is safe
  # shellcheck disable=SC2012
  files="$(ls -t "$dir"/*.jsonl 2>/dev/null || true)"
  if [[ -n "$agent" ]]; then
    while IFS= read -r f; do
      [[ -n "$f" ]] || continue
      # Read the lines into a variable first: `head | grep -q` makes head die of SIGPIPE
      # when grep stops at its match, and pipefail then turns that into "no match".
      first="$(head -n 20 "$f")"
      if grep -qF "\"agentSetting\":\"$agent\"" <<<"$first"; then
        file="$f"
        break
      fi
    done <<<"$files"
  fi
  # No --agent to tell sessions apart: the newest file. With one and no match the
  # agent has no session yet, and another agent's file must not stand in for it.
  if [[ -z "$file" && -z "$agent" ]]; then
    file="$(printf '%s\n' "$files" | head -n 1)"
  fi
fi
if [[ -z "$file" ]]; then
  [[ -z "$turn" ]] || { echo '{"open":false}'; exit 0; }
  echo "[]"
  exit 0
fi

# Which messages are another agent's, for both readings below. agent_message is
# the text from the first <hc from=...> tag on, when all that is before it is what
# Claude Code can put there: whitespace, the placeholders for pictures and pasted
# or cut text, paste wrappers and whole earlier pasted blocks. With anything else
# before the tag it is null: those are Matt's words, quoting an agent.
# shellcheck disable=SC2016
agent_defs='
  def agent_message:
    "<hc from=\"" as $tag
    | split($tag) as $p
    | if ($p | length) > 1
         and ($p[0]
           | gsub("<pasted_content id=\"[^\"]*\">[\\s\\S]*?</pasted_content id=\"[^\"]*\">"; "")
           | gsub("<pasted_content id=\"[^\"]*\">|\\[(Image|Pasted text) #[0-9]+( \\+[0-9]+ lines)?\\]|\\[\\.\\.\\.Truncated text #[0-9]+ \\+[0-9]+ lines\\.\\.\\.\\]|\\s"; "")) == ""
      then $tag + ($p[1:] | join($tag))
      else null end;'

# The last turn. A turn's messages come in as user lines or, while the agent
# works, as queued_command attachments. It is Matt's if any of them is his: typed
# (in the terminal or the office panel) or from Discord, and not one the chat
# above shows as an agent's, as the launch prompt, or not at all. A turn is over
# at its turn_duration line or an interrupt. Without those, a final message ends
# it once another message comes in; harness lines with no origin (hook feedback)
# are part of the turn they are in. The final message is the text of the last
# assistant message that ended a turn.
# Only the last LOH_TURN_BYTES of the file (default 20 MB) are parsed, because
# sessions grow to hundreds of MB. In a file cut that way the first message seen
# is not the session's first, so it is never taken for the launch prompt; a
# turn longer than the cut counts as Matt's only if a message of his is in it.
if [[ -n "$turn" ]]; then
  bytes="${LOH_TURN_BYTES:-20000000}"
  [[ "$bytes" =~ ^[1-9][0-9]*$ ]] || die "LOH_TURN_BYTES must be a positive integer, got: $bytes"
  cut=false
  (($(wc -c <"$file") <= bytes)) || cut=true
  # shellcheck disable=SC2016
  tail -c "$bytes" "$file" | jq -cnR --argjson cut "$cut" "$agent_defs"'
    def textof: if type == "string" then . elif type == "array" then ([.[] | select(.type == "text") | .text] | join("\n")) else "" end;
    def clean: gsub("(?s)<system-reminder>.*?</system-reminder>"; "") | gsub("^\\s+|\\s+$"; "");
    # A reply keeps the indent of its first line: it may be code, which `loh speak` skips.
    def reply: gsub("(?s)<system-reminder>.*?</system-reminder>"; "") | sub("^(\\s*\\n)+"; "") | sub("\\s+$"; "");
    def new_turn: .matt = false | .mic = false | .over = false | .answered = false;
    def epoch: (sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601)? // 0;
    # Said by wake word: loh starts such a message with a studio microphone.
    def spoken: sub("^<pasted_content id=\"[^\"]*\">\\s*"; "") | startswith("🎙");
    reduce (inputs | fromjson? | select(type == "object" and (.isSidechain | not))) as $l
      ({matt: false, mic: false, spoken: 0, over: false, answered: false, seen: $cut, ans: null, open: false};
       if $l.type == "system" and $l.subtype == "turn_duration" then .over = true
       elif $l.type == "user" or ($l.type == "attachment" and $l.attachment.type == "queued_command") then
         (if $l.type == "attachment" then $l.attachment.prompt else $l.message.content end) as $c
         | (if $l.type == "attachment" then ($l.attachment.origin.kind // $l.origin.kind) else $l.origin.kind end) as $k
         | ($c | textof | clean) as $t
         | if $l.isCompactSummary or $l.isVisibleInTranscriptOnly
              or (($c | type) == "array" and any($c[]; .type == "tool_result")) then .
           elif ($t | startswith("[Request interrupted by user")) then .over = true | .open = false
           elif ($l.isMeta and $k == null) or $t == "" then .
           else
             (if .over or .answered then new_turn else . end)
             | .open = true
             | if ($t | test("^<(local-)?command-|^<hc>|^<task-notification>")) then .
               else
                 ($t | test("^<channel source=\"(plugin:discord:)?discord\"[^>]*>")) as $discord
                 | ($t | test("^<pasted_content id=\"[^\"]*\">")) as $pasted
                 | (($t | agent_message) != null) as $agent
                 | (if $discord then true
                    elif ($k == null or $k == "human") and ($l.isMeta | not)
                    then ($agent or ($pasted and (.seen | not))) | not
                    else false end) as $his
                 | .matt = (.matt or $his)
                 | .mic = (.mic or ($his and ($t | spoken)))
                 | if $his and ($t | spoken) then .spoken = (($l.timestamp // "") | epoch) else . end
                 | .seen = true
               end
           end
       elif $l.type == "assistant" then
         (if .over then new_turn else . end)
         | $l.message as $m
         | ($m.content | textof | reply) as $t
         | if (($m.stop_reason // "") | IN("end_turn", "stop_sequence", "max_tokens"))
              and ($l.isApiErrorMessage | not) and $t != "" then
             (if .answered and .ans.mid == $m.id then .ans.text += "\n" + $t
              else .ans = {id: ($l.uuid // ""), mid: $m.id, ts: ($l.timestamp // ""), text: $t, matt: .matt, mic: .mic} end)
             | .answered = true | .open = false
           elif ($m.content | type) == "array" and any($m.content[]; .type == "tool_use") then .open = true
           else . end
       else . end)
    | (if .ans == null then {} else
         (.ans | del(.mid)) + {age: (now - (.ans.ts | epoch) | floor)}
       end) + {open: .open, spoken: .spoken}'
  exit 0
fi

# shellcheck disable=SC2016
filter='
  fromjson?
  | select(
      ((.type == "user" or .type == "assistant") and (.isSidechain | not)
          and ((.isCompactSummary or .isVisibleInTranscriptOnly) | not)
          and ((.isMeta | not)
               or (.type == "user" and .origin.kind == "channel"
                   and (.message.content | type == "string" and test("^\\s*<channel ")))))
      or (.type == "attachment" and .attachment.type == "queued_command"
          and ((.attachment.origin.kind // .origin.kind) as $k
               | $k == "human" or ($k == "channel" and (.attachment.prompt | type == "string" and test("^\\s*<channel "))))))
  | (if .type == "attachment" then (.attachment.prompt // "") else .message.content end) as $c
  | { role: (if .type == "attachment" then "user" else .type end), ts: (.timestamp // ""), id: (.uuid // ""),
      text: (if ($c | type) == "string" then $c
             elif ($c | type) == "array" then ([$c[] | select(.type == "text") | .text] | join("\n"))
             else "" end) }
  | .text |= (gsub("(?s)<system-reminder>.*?</system-reminder>"; "") | gsub("^\\s+|\\s+$"; ""))
  | select(.text != "" and (.text | test("^<(local-)?command-|^<hc>|^<task-notification>") | not))
  | if (.text | test("^<channel source=\"(plugin:discord:)?discord\"[^>]*>")) then
      .via = "discord"
      | .text |= (sub("^<channel [^>]*>\\s*"; "") | sub("\\s*</channel>\\s*$"; ""))
    else . end
  | (.text | agent_message) as $a
  | if $a != null then .text = ($a | sub("\\s*</pasted_content id=\"[^\"]*\">$"; "")) else . end
  | if (.text | test("^<pasted_content id=\"[^\"]*\">[\\s\\S]*</pasted_content id=\"[^\"]*\">$")) then
      .pasted = true
      | .text |= (sub("^<pasted_content id=\"[^\"]*\">\\s*"; "") | sub("\\s*</pasted_content id=\"[^\"]*\">$"; ""))
    else . end
  | if (.text | test("^<hc from=\"")) then
      .role = "agent"
      | .from = (.text | capture("^<hc from=\"(?:\\S+ )?(?<n>[^\"]+)\"").n)
      | .text |= (sub("^<hc from=\"[^\"]*\">\\s*"; "") | sub("\\s*</hc>\\s*$"; ""))
    else . end'
# The session's first user turn is flagged "launch":true when it was a paste (the filter above sets "pasted"
# and strips the wrapper), unless an agent turn comes before it. It is set here, where the whole session is
# visible, before the last N turns are cut; "pasted" is not part of the output.
# shellcheck disable=SC2016
mark='(map(.role != "assistant") | index(true)) as $i
  | if $i != null and .[$i].role != "user" then null else $i end as $i
  | if $i != null and .[$i].pasted then .[$i].launch = true else . end
  | .[] | del(.pasted)'
jq -cR "$agent_defs$filter" "$file" | jq -cs "$mark" | tail -n "$last" | jq -s .
