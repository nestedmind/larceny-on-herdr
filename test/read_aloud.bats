#!/usr/bin/env bats
# `loh watch` reading replies aloud: while `loh voice` is on, an agent's final
# message of a turn is spoken when that turn answered Matt. The session lines
# below are shaped like Claude Code's own (origin.kind, queued_command
# attachments, stop_reason, turn_duration).

bats_require_minimum_version 1.5.0
load test_helper
load voice_helper

setup() {
  voice_setup watch.sh transcript.sh voice.sh
  # `loh speak` is a recorder here; speak.bats covers the real one.
  cat >"$PLUGIN_TREE/lib/loh/speak.sh" <<'SH'
printf '%s|%s\n' "$1" "$2" >>"$D/spoken.log"
SH
  # hc: `events` replays $D/events.jsonl; `get <x>` answers $D/get-<x>.json.
  fake hc <<'SH'
case "$1" in
  events) cat "$D/events.jsonl" ;;
  get) cat "$D/get-$2.json" ;;
esac
SH
  fake notify-send <<<'true'
  # A pause in loh: runs $D/on-sleep once, as time passing would.
  fake sleep <<'SH'
[[ ! -f "$D/on-sleep" ]] || { bash "$D/on-sleep"; rm -f "$D/on-sleep"; }
SH
  export LOH_WATCH_RESTARTS=0 LOH_CLAUDE_PROJECTS="$BATS_TEST_TMPDIR/projects"
  SESSION="$LOH_CLAUDE_PROJECTS/-work-amy/s1.jsonl"
  mkdir -p "$(dirname "$SESSION")"
  echo '{"type":"agent-setting","agentSetting":"larceny:amy"}' >"$SESSION"
  : >"$D/events.jsonl"
  agent_is done
  echo on >"$WS/.loh/voice"
  N=0
}

# agent_is <state>: what `hc get` says about amy, by address and by name.
agent_is() {
  jq -nc --arg s "$1" '{address:"t11",name:"amy",state:"live",cwd:"/work/amy",
    argv:["claude","--agent","larceny:amy"],labels:{crew:"demo"},
    status:{app:"claude-code",state:$s}}' >"$D/get-t11.json"
  cp "$D/get-t11.json" "$D/get-amy.json"
}

# status_events <state>...: status events for amy, in order.
status_events() {
  local s
  for s in "$@"; do
    jq -nc --arg s "$s" '{jsonrpc:"2.0",method:"event",params:{type:"status",terminal:"t11",
      data:{status:{app:"claude-code",state:$s}}}}'
  done >>"$D/events.jsonl"
}

# line <jq program>: append one session line. $ts is now, $id is new.
line() {
  N=$((N + 1))
  jq -nc --arg id "u$N" --arg ts "${TS:-$(date -u +%Y-%m-%dT%H:%M:%S.000Z)}" "${@:2}" \
    "($1) + {uuid:\$id, timestamp:\$ts}" >>"$SESSION"
}
typed() { line '{type:"user",origin:{kind:"human"},message:{role:"user",content:$t}}' --arg t "$1"; }
from_agent() { typed "<pasted_content id=\"a1\">
<hc from=\"t74 scofield\">$1</hc>
</pasted_content id=\"a1\">"; }
discord() { line '{type:"user",isMeta:true,origin:{kind:"channel"},message:{role:"user",
  content:("<channel source=\"plugin:discord:discord\" user=\"matt\">\n" + $t + "\n</channel>")}}' --arg t "$1"; }
queued() { line '{type:"attachment",attachment:{type:"queued_command",origin:{kind:$k},prompt:$t}}' \
  --arg k "$1" --arg t "$2"; }
notification() { line '{type:"user",origin:{kind:"task-notification"},message:{role:"user",
  content:"<task-notification>\n<task-id>x</task-id>\n</task-notification>"}}'; }
meta() { line '{type:"user",isMeta:true,message:{role:"user",content:$t}}
  + (if $k == "" then {} else {origin:{kind:$k}} end)' --arg t "$1" --arg k "${2:-}"; }
# say <message id> <stop_reason> <text>
say() { line '{type:"assistant",message:{id:$m,role:"assistant",stop_reason:$r,content:[{type:"text",text:$t}]}}' \
  --arg m "$1" --arg r "$2" --arg t "$3"; }
reply() { say "m$N" end_turn "$1"; }
tool_call() {
  line '{type:"assistant",message:{id:"mt",role:"assistant",stop_reason:"tool_use",content:[{type:"tool_use",id:"x",name:"Bash",input:{}}]}}'
  line '{type:"user",message:{role:"user",content:[{type:"tool_result",tool_use_id:"x",content:"ok"}]}}'
}
turn_end() { line '{type:"system",subtype:"turn_duration"}'; }

watch_once() {
  run --separate-stderr env PATH="$BIN" "$LOH" watch demo
  [ "$status" -eq 0 ]
}
spoken() { cat "$D/spoken.log" 2>/dev/null; }
turn_over() { status_events working done; watch_once; }

@test "a reply to Matt is read in that agent's voice: only the final message of the turn" {
  typed "Amy, is the PR fine?"
  say m1 tool_use "Let me look."
  tool_call
  say m2 end_turn "Yes, it is fine."
  turn_end
  turn_over
  [ "$(spoken)" = "amy|Yes, it is fine." ]
}

@test "a reply to another agent is not read" {
  from_agent "PR 3 ready for review"
  reply "Approved."
  turn_end
  turn_over
  [ -z "$(spoken)" ]
}

# as_agent <before>: an agent's long message, with <before> in front of its paste.
as_agent() { typed "$1<pasted_content id=\"a1\">
<hc from=\"t87 maya\">Maya: the example is ready.</hc>
</pasted_content id=\"a1\">"; }

# not_matts: whatever was just typed starts a turn whose reply is not read.
not_matts() {
  reply "Thanks, noted."
  turn_end
  turn_over
  [ -z "$(spoken)" ]
}

@test "an agent's message after an image marker is not Matt's" {
  as_agent $'[Image #2]\n\n'
  not_matts
}

@test "an agent's message after several image markers is not Matt's" {
  as_agent '[Image #2] [Image #3]  '
  not_matts
}

@test "a short agent message after an image marker, with no paste wrapper, is not Matt's" {
  typed '[Image #2]  <hc from="t87 maya">look</hc>'
  not_matts
}

@test "an agent's message after text placeholders is not Matt's" {
  as_agent $'[Pasted text #1] [Pasted text #2 +40 lines]\n[...Truncated text #3 +12 lines...] '
  not_matts
}

@test "an agent's message after an earlier pasted block is not Matt's" {
  as_agent $'[Image #2]\n<pasted_content id="a1">\nbuild log\n</pasted_content id="a1">\n\n'
  not_matts
}

@test "an agent's message with a picture, sent while the agent was working, is not Matt's" {
  from_agent "start"
  tool_call
  queued human $'[Image #4]\n\n<pasted_content id="a1">\n<hc from="t87 maya">and this</hc>\n</pasted_content id="a1">'
  not_matts
}

@test "an agent's message with a picture, in the shape of text and image blocks, is not Matt's" {
  line '{type:"user",origin:{kind:"human"},message:{role:"user",content:[
    {type:"text",text:"[Image #6]\n\n<pasted_content id=\"a1\">\n<hc from=\"t87 maya\">done</hc>\n</pasted_content id=\"a1\">\n"},
    {type:"image",source:{type:"base64",media_type:"image/png",data:"AA=="}}]}}'
  not_matts
}

@test "an agent's very long message after an image marker is not Matt's" {
  # written by file: too long for an argument
  head -c 3000000 /dev/zero | tr '\0' x >"$D/long"
  jq -nc --rawfile b "$D/long" --arg ts "$(date -u +%Y-%m-%dT%H:%M:%S.000Z)" '{type:"user",
    origin:{kind:"human"},uuid:"big",timestamp:$ts,message:{role:"user",content:
    ("[Image #2]\n<pasted_content id=\"a1\">\n<hc from=\"t87 maya\">" + $b + "</hc>\n</pasted_content id=\"a1\">")}}' >>"$SESSION"
  not_matts
}

@test "Matt's message with a picture is his" {
  typed '[Image #1] what is wrong in this picture?'
  reply "The legend is off."
  turn_over
  [ "$(spoken)" = "amy|The legend is off." ]
}

@test "Matt's pictures with no words are his" {
  typed '[Image #1] [Image #2]'
  reply "I see two pictures."
  turn_over
  [ "$(spoken)" = "amy|I see two pictures." ]
}

@test "Matt's picture and paste are his, also as the first message of a session" {
  typed $'[Image #1]\n\n<pasted_content id="a1">\nsome log\n</pasted_content id="a1">'
  reply "It is harmless."
  turn_over
  [ "$(spoken)" = "amy|It is harmless." ]
}

@test "Matt's words around an agent tag he quotes are his" {
  from_agent "start"
  reply "ok"
  turn_end
  typed $'[Image #1] why did this show up?\n<pasted_content id="a1">\n<hc from="t9 whip">PR ready</hc>\n</pasted_content id="a1">'
  reply "Whip sent it."
  turn_over
  [ "$(spoken)" = "amy|Whip sent it." ]
}

@test "Matt's words between two pasted blocks are his, even when the second is an agent's message" {
  from_agent "start"
  reply "ok"
  turn_end
  typed $'<pasted_content id="a1">\nlog\n</pasted_content id="a1">\ncompare with this\n<pasted_content id="a1">\n<hc from="t9 whip">PR ready</hc>\n</pasted_content id="a1">'
  reply "They differ."
  turn_over
  [ "$(spoken)" = "amy|They differ." ]
}

@test "a reply to Matt on Discord that quotes an agent tag is read" {
  discord '<hc from="t9 whip">what is this?</hc>'
  reply "An agent tag."
  turn_over
  [ "$(spoken)" = "amy|An agent tag." ]
}

@test "a reply to Matt on Discord is read" {
  discord "how is it going?"
  reply "Going well."
  turn_over
  [ "$(spoken)" = "amy|Going well." ]
}

@test "a message Matt sends while the agent works on another's makes the reply his" {
  from_agent "PR 3 ready"
  tool_call
  queued human "and tell me when it is done"
  reply "It is done."
  turn_over
  [ "$(spoken)" = "amy|It is done." ]
}

@test "an agent's message that arrives during Matt's turn does not take the reply from him" {
  typed "check the tests"
  tool_call
  queued human '<hc from="t9 whip">PR ready</hc>'
  reply "Tests pass."
  turn_over
  [ "$(spoken)" = "amy|Tests pass." ]
}

@test "the turn after Matt's, started by a background task, is not read" {
  typed "run it in the background"
  reply "Started."
  turn_end
  notification
  reply "The task finished."
  turn_end
  turn_over
  [ -z "$(spoken)" ]
}

@test "turns started by herdr, a peer session or an automatic resume are not read" {
  local kind
  for kind in peer auto-continuation; do
    typed "hello"
    reply "Hi."
    turn_end
    meta "carry on" "$kind"
    reply "Carried on."
    turn_end
  done
  typed '<hc>child t3 finished</hc>'
  reply "Noted."
  turn_end
  turn_over
  [ -z "$(spoken)" ]
}

@test "without turn_duration lines, the next turn is still told apart" {
  typed "hello"
  reply "Hi."
  from_agent "status?"
  reply "All fine."
  turn_over
  [ -z "$(spoken)" ]
}

@test "a turn the harness starts on its own after Matt's turn is not read" {
  typed "hello"
  reply "Hi."
  turn_end
  meta "Check the file"
  reply "Checked."
  turn_over
  [ -z "$(spoken)" ]
}

@test "hook feedback inside Matt's turn keeps the reply his" {
  typed "fix it"
  say m1 end_turn "Fixed."
  meta "Stop hook feedback: run the tests"
  tool_call
  say m2 end_turn "Fixed, and the tests pass."
  turn_over
  [ "$(spoken)" = "amy|Fixed, and the tests pass." ]
}

@test "an interrupted turn of Matt's does not pass to the next one" {
  typed "do a thing"
  tool_call
  line '{type:"user",message:{role:"user",content:[{type:"text",text:"[Request interrupted by user]"}]}}'
  from_agent "ping"
  reply "pong"
  turn_over
  [ -z "$(spoken)" ]
}

@test "the launch prompt is not a message from Matt" {
  typed '<pasted_content id="b2">
You are the reviewer.
</pasted_content id="b2">'
  reply "Ready."
  turn_over
  [ -z "$(spoken)" ]
}

@test "text Matt pastes later is his" {
  from_agent "start"
  reply "ok"
  turn_end
  typed '<pasted_content id="b3">
What does this log mean?
</pasted_content id="b3">'
  reply "It is harmless."
  turn_over
  [ "$(spoken)" = "amy|It is harmless." ]
}

@test "only the end of a long session is parsed, and a paste there is not taken for the launch prompt" {
  from_agent "start"
  reply "$(printf 'x%.0s' $(seq 1 3000))"
  turn_end
  typed '<pasted_content id="b4">
And this one?
</pasted_content id="b4">'
  reply "Fine too."
  LOH_TURN_BYTES=1500 turn_over
  [ "$(spoken)" = "amy|Fine too." ]
}

@test "a final message in two text blocks is read whole" {
  typed "hello"
  say m9 end_turn "One."
  say m9 end_turn "Two."
  turn_over
  [ "$(cat "$D/spoken.log")" = $'amy|One.\nTwo.' ]
}

@test "nothing is read while loh voice is off" {
  echo off >"$WS/.loh/voice"
  typed "hello"
  reply "Hi."
  turn_over
  [ -z "$(spoken)" ]
}

@test "done turning into idle, when Matt looks, reads the reply once" {
  typed "hello"
  reply "Hi."
  status_events working done idle idle
  watch_once
  [ "$(spoken)" = "amy|Hi." ]
}

@test "a reply already read is not read again by a turn that wrote nothing new" {
  typed "hello"
  reply "Hi."
  status_events working done working done
  watch_once
  [ "$(spoken)" = "amy|Hi." ]
}

@test "a turn that ends is read even when the next one has already started" {
  typed "hello"
  reply "Hi."
  agent_is working
  turn_over
  [ "$(spoken)" = "amy|Hi." ]
}

@test "an old reply is not read" {
  TS=2026-01-01T00:00:00.000Z
  typed "hello"
  reply "Hi."
  turn_over
  [ -z "$(spoken)" ]
}

@test "what was already finished when the watch started is not read" {
  typed "hello"
  reply "Hi."
  jq -nc '{terminals:[{address:"t11",name:"amy"}]}' >"$D/events.jsonl"
  status_events idle
  watch_once
  [ -z "$(spoken)" ]
}

@test "only a turn end reads: not a label change, a block or a working state" {
  typed "hello"
  reply "Hi."
  echo '{"jsonrpc":"2.0","method":"event","params":{"type":"labels","terminal":"t11","data":{"labels":{}}}}' >"$D/events.jsonl"
  status_events working blocked working
  watch_once
  [ -z "$(spoken)" ]
}

@test "a reply that is not yet in the session file when the turn ends is waited for" {
  from_agent "earlier"
  reply "Earlier answer."
  turn_end
  typed "hello"
  tool_call
  N=90
  local late="$BATS_TEST_TMPDIR/late.jsonl" real="$SESSION"
  SESSION="$late" reply "Late answer."
  SESSION="$real"
  printf 'cat %q >>%q\n' "$late" "$real" >"$D/on-sleep"
  turn_over
  [ "$(spoken)" = "amy|Late answer." ]
}

@test "a reply that opens with indented code reaches loh speak with its indent" {
  typed "how?"
  reply $'\n\n    git push --force origin main\n\nDone.\n'
  turn_over
  [ "$(cat "$D/spoken.log")" = $'amy|    git push --force origin main\n\nDone.' ]
}

@test "looking for a late reply does not hold back another agent's notice" {
  # amy's session stays open, so the lookup keeps trying; whip is blocked.
  fake sleep <<'SH'
"$REAL_SLEEP" 0.4
echo looked-again >>"$D/order.log"
SH
  REAL_SLEEP="$(type -P sleep)"
  export REAL_SLEEP
  fake notify-send <<'SH'
echo notified >>"$D/order.log"
SH
  jq -nc '{address:"t12",name:"whip",state:"live",labels:{crew:"demo"},
    status:{app:"claude-code",state:"blocked",kind:"question",msg:"which?"}}' >"$D/get-t12.json"
  typed "hello"
  tool_call
  status_events working done
  jq -nc '{jsonrpc:"2.0",method:"event",params:{type:"status",terminal:"t12",
    data:{status:{state:"blocked"}}}}' >>"$D/events.jsonl"
  watch_once
  [ "$(grep -c looked-again "$D/order.log")" -eq 5 ]
  [ "$(head -n 1 "$D/order.log")" = notified ]
}

# While a background task runs, herdr keeps saying "working" after the turn has
# ended (msg "1 shell still running") and never "done". What does change is the
# step label, which loh's Stop hook sets to idle.

# background_status: the status event of a turn that ended with a shell running.
background_status() {
  jq -nc '{jsonrpc:"2.0",method:"event",params:{type:"status",terminal:"t11",
    data:{status:{app:"claude-code",state:"working",msg:"1 shell still running"}}}}' >>"$D/events.jsonl"
}

# step_events <step>...: label events for amy. As hc sends them, each carries all labels.
step_events() {
  local s
  for s in "$@"; do
    jq -nc --arg s "$s" '{jsonrpc:"2.0",method:"event",params:{type:"labels",terminal:"t11",
      data:{labels:{crew:"demo",step:$s}}}}'
  done >>"$D/events.jsonl"
}

# step_is <step>: the step label `hc get` shows for amy.
step_is() {
  local f
  for f in "$D/get-t11.json" "$D/get-amy.json"; do
    jq -c --arg s "$1" '.labels.step = $s' "$f" >"$f.new"
    mv "$f.new" "$f"
  done
}

snapshot_event() { jq -nc '{terminals:[{address:"t11",name:"amy"}]}' >"$D/events.jsonl"; }

@test "a reply to Matt is read while a background task keeps the agent working" {
  typed "run the tests in the background"
  reply "Started, I will tell you."
  turn_end
  agent_is working
  step_is idle
  status_events working
  step_events "reading the prompt" "running a command"
  background_status
  step_events idle
  watch_once
  [ "$(spoken)" = "amy|Started, I will tell you." ]
}

@test "a reply to another agent is not read while a background task runs" {
  from_agent "run the tests"
  reply "Started."
  turn_end
  agent_is working
  step_events "reading the prompt"
  background_status
  step_events idle
  watch_once
  [ -z "$(spoken)" ]
}

@test "later labels and the done after the background task do not read the reply again" {
  typed "hello"
  reply "Hi."
  turn_end
  step_events "reading the prompt" idle idle
  step_events "reading the prompt" idle
  status_events working done idle
  watch_once
  [ "$(spoken)" = "amy|Hi." ]
}

@test "a step label that was idle when the watch started is not a turn ending" {
  typed "hello"
  reply "Hi."
  agent_is working
  step_is idle
  snapshot_event
  step_events idle
  watch_once
  [ -z "$(spoken)" ]
}

@test "the next turn after a watch that started on an idle step is read" {
  typed "hello"
  reply "Hi."
  agent_is working
  step_is idle
  snapshot_event
  step_events "reading the prompt" idle
  watch_once
  [ "$(spoken)" = "amy|Hi." ]
}

@test "an old reply is not read when the step turns idle" {
  TS=2026-01-01T00:00:00.000Z
  typed "hello"
  reply "Hi."
  step_events "reading the prompt" idle
  watch_once
  [ -z "$(spoken)" ]
}

@test "a step label other than idle does not read" {
  typed "hello"
  reply "Hi."
  step_events "reading the prompt" "running tests" "editing idle"
  watch_once
  [ -z "$(spoken)" ]
}

# ---- messages Matt said by wake word (#201) ----

MIC='🎙'

# turn_info: what `loh transcript --turn amy` says.
turn_info() { env PATH="$BIN" "$LOH" transcript --turn amy | jq -c '{matt, mic}'; }

@test "a spoken message counts as Matt's, and is known as spoken" {
  typed "$MIC Is the build green?"
  reply "Yes."
  [ "$(turn_info)" = '{"matt":true,"mic":true}' ]
}

@test "a long spoken message, sent while the agent was working, is Matt's too" {
  from_agent "work"
  tool_call
  queued human "<pasted_content id=\"p1\">
$MIC And when it is done, tell me what changed.
</pasted_content id=\"p1\">"
  reply "I will."
  [ "$(turn_info)" = '{"matt":true,"mic":true}' ]
}

@test "typed and agent messages are not spoken ones, even when they quote the mark" {
  typed "what does the $MIC mean?"
  reply "It marks a spoken message."
  [ "$(turn_info)" = '{"matt":true,"mic":false}' ]
  from_agent "$MIC heard"
  reply "ok"
  [ "$(turn_info)" = '{"matt":false,"mic":false}' ]
}

@test "the chat shows a spoken message as Matt's turn, with its mark" {
  typed "$MIC Is the build green?"
  [ "$(env PATH="$BIN" "$LOH" transcript amy | jq -r '.[-1] | .role + "|" + .text')" = "user|$MIC Is the build green?" ]
}

@test "Read aloud's switch holds for spoken messages too: off, nothing is read" {
  echo off >"$WS/.loh/voice"
  echo on >"$WS/.loh/wake-word"
  typed "$MIC Is the build green?"
  reply "Yes."
  turn_over
  [ -z "$(spoken)" ]
}

# ---- the thinking mark of a spoken message ----

# thinking [<seconds ago>]: the mark `loh wake-word` puts up as it sends.
thinking() {
  mkdir -p "$WS/.loh/thinking"
  echo $(($(date +%s) - ${1:-1})) >"$WS/.loh/thinking/amy"
}
mark() { cat "$WS/.loh/thinking/amy" 2>/dev/null || echo gone; }

@test "a reply that is queued to be read keeps the thinking mark, for the player to take down" {
  thinking
  typed "$MIC Is the build green?"
  reply "Yes."
  turn_end
  turn_over
  [ "$(spoken)" = "amy|Yes." ]
  [[ "$(mark)" =~ ^[0-9]+\ reading$ ]]
}

@test "the second turn-end signal of one reply leaves the mark the player has" {
  thinking
  typed "$MIC Is the build green?"
  reply "Yes."
  turn_end
  step_events "reading the prompt" idle
  status_events working done
  watch_once
  [ "$(spoken)" = "amy|Yes." ]
  [[ "$(mark)" == *reading ]]
}

@test "with Read aloud off the thinking mark goes when the turn ends" {
  echo off >"$WS/.loh/voice"
  thinking
  typed "$MIC Is the build green?"
  reply "Yes."
  turn_end
  turn_over
  [ "$(mark)" = gone ]
}

@test "a turn that ends with nothing to read takes the thinking mark down" {
  typed "earlier"
  reply "Earlier."
  turn_end
  watch_once
  status_events working done
  watch_once
  thinking
  typed "$MIC Do it."
  tool_call
  line '{type:"user",message:{role:"user",content:[{type:"text",text:"[Request interrupted by user]"}]}}'
  : >"$D/events.jsonl"
  turn_over
  [ "$(mark)" = gone ]
}

@test "the end of a turn that never took the spoken message leaves the mark: the message is still queued" {
  TS="$(date -u -d '1 minute ago' +%Y-%m-%dT%H:%M:%S.000Z)" typed "$MIC An older question."
  TS="$(date -u -d '1 minute ago' +%Y-%m-%dT%H:%M:%S.000Z)" reply "Older answer."
  turn_end
  thinking
  from_agent "status?"
  reply "Fine."
  turn_end
  turn_over
  [[ "$(mark)" =~ ^[0-9]+$ ]]
}

@test "a turn still going leaves the thinking mark" {
  thinking
  typed "$MIC Do it."
  tool_call
  agent_is working
  LOH_TURN_TRIES=2 turn_over
  [[ "$(mark)" =~ ^[0-9]+$ ]]
}

@test "the agent's terminal ending takes the thinking mark down" {
  local how
  for how in finished removed; do
    thinking
    jq -nc '{terminals:[{address:"t11",name:"amy"}]}' >"$D/events.jsonl"
    jq -nc --arg t "$how" '{jsonrpc:"2.0",method:"event",params:{type:$t,terminal:"t11"}}' >>"$D/events.jsonl"
    watch_once
    [ "$(mark)" = gone ]
  done
}

@test "a loh speak that fails takes the thinking mark down" {
  echo 'exit 1' >"$PLUGIN_TREE/lib/loh/speak.sh"
  thinking
  typed "$MIC Is it?"
  reply "Yes."
  turn_end
  turn_over
  [ "$(mark)" = gone ]
}

@test "watch starts the wake word's listener again when it is on, and only then" {
  echo 'printf "%s\n" "$*" >>"$D/wake.log"' >"$PLUGIN_TREE/lib/loh/wake-word.sh"
  watch_once
  [ ! -e "$D/wake.log" ]
  echo on >"$WS/.loh/wake-word"
  watch_once
  [ "$(cat "$D/wake.log")" = resume ]
}

@test "a loh speak that fails does not end the watch" {
  echo 'exit 1' >"$PLUGIN_TREE/lib/loh/speak.sh"
  typed "hello"
  reply "Hi."
  status_events working done
  jq -nc '{jsonrpc:"2.0",method:"event",params:{type:"status",terminal:"t11",data:{status:{state:"blocked"}}}}' >>"$D/events.jsonl"
  watch_once
}
