#!/usr/bin/env bats
# `loh wake-word` conversation mode (#225): after a message to an agent by name,
# what follows needs no name until a quiet window passes. The fakes are those of
# wake_word.bats (wake_word_helper.bash).

bats_require_minimum_version 1.5.0
load test_helper
load voice_helper
load wake_word_helper

setup() { wake_setup; }
teardown() { wake_teardown; }

# open_with <name>: audio lines for "say 1" sent by name, and its turn over.
open_with() {
  printf '%s\n' "say 1 1.5" "quiet 3.5" "wait say" "turn-end $1"
}

# talk <line>...: a conversation with Scofield, opened by "say 1" and its turn
# over, then the audio of these lines.
talk() {
  plan "$(open_with scofield)" "$@"
  listen_through
}

follow='say|--queue|scofield|🎙 How is #854|from='
conversation() { cat "$WS/.loh/conversation" 2>/dev/null || true; }
# note_conversation: a plan line that writes down who the conversation is with.
note_conversation() { printf 'sh cat "$WS/.loh/conversation" >>"$D/seen" 2>/dev/null || echo none >>"$D/seen"\n'; }

# ---- opening, following up ----

@test "a message by name opens a conversation, and what follows needs no name" {
  heard "Scofield, hello." "how is #854"
  talk "quiet 5" "$(note_conversation)" "say 2 1.5" "quiet 3.5"
  diff <(calls) <(printf '%s\n' 'chime|play' 'say|--queue|scofield|🎙 Hello.|from=' 'chime|play' "$follow")
  [ "$(cat "$D/seen")" = scofield ]
}

@test "a long follow-up gets its chime and its mark while it is still being spoken" {
  heard "Scofield, hello." "please look at" "the failing test"
  talk "say 2 3" "sh cat \"\$WS/.loh/listening\" >\"\$D/ear\"" ran "say 3 1" "quiet 3.5"
  [ "$(grep -c '^chime' "$D/ran")" -eq 2 ]
  [[ "$(cat "$D/ear")" =~ ^scofield\ [0-9]+$ ]]
  [ "$(sent | tail -n 1)" = 'say|--queue|scofield|🎙 Please look at the failing test|from=' ]
}

@test "each follow-up keeps the conversation going" {
  heard "Scofield, hello." "how is #854" "and the other one"
  talk "quiet 25" "say 2 1.5" "quiet 3.5" "sh sleep 0.3" "turn-end scofield" "quiet 25" "say 3 1.5" "quiet 3.5"
  [ "$(sent | wc -l)" -eq 3 ]
}

@test "a failed send opens no conversation" {
  : >"$D/say-fails"
  heard "Scofield, hello." "how is #854"
  plan "say 1 1.5" "quiet 3.5" "say 2 1.5" "quiet 3.5"
  listen_through
  [ "$(sent | wc -l)" -eq 1 ]
  [ -z "$(conversation)" ]
}

# ---- the window ----

@test "after 30 s of quiet the conversation is closed, and speech without a name is not sent" {
  heard "Scofield, hello." "how is #854"
  talk "quiet 31" "$(note_conversation)" "say 2 1.5" "quiet 3.5"
  diff <(calls) <(printf '%s\n' 'chime|play' 'say|--queue|scofield|🎙 Hello.|from=')
  [ "$(cat "$D/seen")" = none ]
}

@test "speech that starts inside the window is sent, though it ends after it" {
  heard "Scofield, hello." "how is" "#854"
  talk "quiet 25" "say 2 4" "say 3 4" "quiet 3.5"
  [ "$(sent | tail -n 1)" = "$follow" ]
}

@test "the window does not run while the agent works" {
  heard "Scofield, hello." "how is #854"
  plan "say 1 1.5" "quiet 3.5" "wait say" "quiet 90" "turn-end scofield" "quiet 20" "say 2 1.5" "quiet 3.5"
  listen_through
  [ "$(sent | tail -n 1)" = "$follow" ]
}

@test "a thinking mark too old to count no longer holds the conversation open" {
  export LOH_THINKING_MAX=0
  heard "Scofield, hello." "how is #854"
  plan "say 1 1.5" "quiet 3.5" "wait say" "sh sleep 1.2" "quiet 31" "say 2 1.5" "quiet 3.5"
  listen_through
  [ "$(sent | wc -l)" -eq 1 ]
}

@test "the window counts from the end of the reply's read-aloud, and never runs while a voice plays" {
  heard "Scofield, hello." "how is #854"
  # As the player does it: speaking goes up, then the thinking mark goes.
  plan "say 1 1.5" "quiet 3.5" "wait say" "speaking scofield" "turn-end scofield" "quiet 90" "hush" \
    "quiet 25" "say 2 1.5" "quiet 3.5"
  listen_through
  [ "$(sent | tail -n 1)" = "$follow" ]
}

@test "what Matt says while the reply plays is not sent" {
  heard "Scofield, hello." "how is #854"
  talk "speaking scofield" "say 2 1.5" "quiet 3.5" "hush"
  diff <(calls) <(printf '%s\n' 'chime|play' 'say|--queue|scofield|🎙 Hello.|from=')
}

@test "a voice that cuts into a follow-up drops it, and Matt is told" {
  heard "Scofield, hello." "I was saying" "this when"
  talk "say 2 3" "speaking amy" "say 3 1" "quiet 2" "hush"
  [ "$(calls | tail -n 1)" = "speak|loh|didn't catch that" ]
  [ "$(sent | wc -l)" -eq 1 ]
}

# ---- names inside a conversation ----

@test "another name inside a conversation sends there and moves the conversation" {
  heard "Scofield, hello." "Amy, a word." "how is #854"
  talk "say 2 1.5" "quiet 3.5" "sh sleep 0.3" "turn-end amy" "$(note_conversation)" "say 3 1.5" "quiet 3.5"
  [ "$(sent | tail -n 2)" = "$(printf '%s\n' 'say|--queue|amy|🎙 A word.|from=' 'say|--queue|amy|🎙 How is #854|from=')" ]
  [ "$(cat "$D/seen")" = amy ]
}

@test "a send to another name that fails closes the conversation: nothing goes to the wrong agent" {
  heard "Scofield, hello." "Yoda, a word." "how is #854"
  talk "say 2 1.5" "quiet 3.5" "say 3 1.5" "quiet 3.5"
  [ "$(sent | wc -l)" -eq 1 ]
  [ -z "$(conversation)" ]
}

@test "name, stop and cancel work as before inside a conversation, which stays open" {
  heard "Scofield, hello." "Scofield, stop." "Cancel." "how is #854"
  talk "say 2 1.5" "quiet 3.5" "say 3 1.5" "quiet 3.5" "say 4 1.5" "quiet 3.5"
  [ "$(calls | grep -c '^speak|stop$')" -eq 1 ]
  [ "$(sent | wc -l)" -eq 2 ]
  [ "$(sent | tail -n 1)" = "$follow" ]
}

# ---- noise ----

# A short follow-up is said after a second of quiet: the fake microphone is ahead
# of the listener, and the first message's chime would else be silenced over it.

@test "a follow-up of one real word is sent" {
  local said
  for said in "Yes." "no" "Okay." "Merge." "Um, yes." "Her." "2"; do
    : >"$D/calls.log"
    heard "Scofield, hello." "$said"
    talk "quiet 1" "say 2 0.5" "quiet 3.5"
    diff <(calls) <(printf '%s\n' 'chime|play' 'say|--queue|scofield|🎙 Hello.|from=' 'chime|play' "say|--queue|scofield|🎙 ${said^}|from=") ||
      { echo "not sent: $said"; return 1; }
  done
}

@test "filler, stretched or not, and text with no words are not sent" {
  local said
  for said in "Um." "uh," "Er." "Hmm." "Hmmm." "mm" "Ah!" "Oh." "Huh?" "Uhh..." "Ummm" "Errr" "Mmmm" "Ahh" "Ohhh" "Huhh" "Um, uh, hmm." "Uh-huh." "Mhm." "Mm-hmm." "Mmhmm." "Uhhuh." "..." "?!" "♪"; do
    : >"$D/calls.log"
    : >"$D/transcribe.log"
    heard "Scofield, hello." "$said"
    talk "quiet 1" "say 2 0.5" "quiet 3.5"
    # The first message and the follow-up were each written out.
    [ "$(grep -c '|final$' "$D/transcribe.log")" -ge 2 ] || { echo "not heard: $said"; return 1; }
    [ "$(sent | wc -l)" -eq 1 ] || { echo "sent: $said"; return 1; }
    [ "$(calls | grep -c '^chime')" -eq 1 ] || { echo "chimed: $said"; return 1; }
    # No mark but how the first message ended.
    [[ "$(cat "$WS/.loh/listening" 2>/dev/null || echo "- sent")" == *" sent" ]]
  done
}

@test "a long one-word follow-up gets its chime while it is still being spoken, and filler that goes on does not" {
  heard "Scofield, hello." "merge" "" "um" "the build"
  talk "quiet 1" "say 2 3" ran "say 3 1" "quiet 3.5"
  [ "$(grep -c '^chime' "$D/ran")" -eq 2 ]
  : >"$D/calls.log"
  talk "quiet 1" "say 4 3" ran "say 5 1" "quiet 3.5"
  [ "$(grep -c '^chime' "$D/ran")" -eq 1 ]
  [ "$(sent | tail -n 1)" = 'say|--queue|scofield|🎙 Um the build|from=' ]
}

@test "filler is not sent, chimes not and does not end the conversation" {
  heard "Scofield, hello." "Hmm." "" "how is #854"
  talk "quiet 1" "say 2 0.5" "quiet 3.5" "say 3 0.5" "quiet 3.5" "say 4 1.5" "quiet 3.5"
  diff <(calls) <(printf '%s\n' 'chime|play' 'say|--queue|scofield|🎙 Hello.|from=' 'chime|play' "$follow")
}

@test "filler does not stretch the window" {
  heard "Scofield, hello." "Hmm." "how is #854"
  talk "quiet 15" "say 2 0.5" "quiet 15" "say 2 0.5" "quiet 3.5" "say 3 1.5" "quiet 3.5"
  [ "$(sent | wc -l)" -eq 1 ]
}

# ---- ending it ----

@test "thanks, thank you, that's all and bye close the conversation and are not sent" {
  local phrase
  for phrase in "Thanks." "Thank you." "That's all." "That’s all!" "Bye." "Scofield, thanks." "Scofield, bye."; do
    : >"$D/calls.log"
    rm -f "$D/seen"
    heard "Scofield, hello." "$phrase" "how is #854"
    talk "say 2 1.5" "quiet 3.5" "$(note_conversation)" "say 3 1.5" "quiet 3.5"
    [ "$(sent | wc -l)" -eq 1 ] || { echo "sent after $phrase"; return 1; }
    [ "$(cat "$D/seen")" = none ] || { echo "open after $phrase"; return 1; }
    [ ! -e "$WS/.loh/listening" ]
  done
}

@test "ok, fillers and the partner's name around closing phrases still close the conversation" {
  local phrase
  for phrase in "Ok, thanks, Scofield." "Thank you, that's all." "Okay, thanks Scofield!" "O.K., bye." "That would be all." "That'll be all." "That’ll be all, Scofield." "Bye bye." "Bye-bye!" "Goodbye." "Good-bye, Schofield." "Um, ok, thank you. Bye." "Mhm, thanks." "Scofield, thank you, that's all." "Scofield, ok, bye."; do
    : >"$D/calls.log"
    rm -f "$D/seen"
    heard "Scofield, hello." "$phrase" "how is #854"
    talk "say 2 1.5" "quiet 3.5" "$(note_conversation)" "say 3 1.5" "quiet 3.5"
    [ "$(sent | wc -l)" -eq 1 ] || { echo "sent after $phrase"; return 1; }
    [ "$(cat "$D/seen")" = none ] || { echo "open after $phrase"; return 1; }
    [ ! -e "$WS/.loh/listening" ]
  done
}

@test "closing words with anything else, or no closing phrase, are sent" {
  local said
  for said in "ok, thanks, Amy" "thank you, that's all I need to know" "that would be all the tests" "ok Scofield" "okay" "thanks, bye, and merge it"; do
    : >"$D/calls.log"
    heard "Scofield, hello." "$said"
    talk "say 2 1.5" "quiet 3.5"
    [ "$(sent | tail -n 1)" = "say|--queue|scofield|🎙 ${said^}|from=" ] || { echo "not sent: $said: $(sent)"; return 1; }
  done
}

@test "a closing message that is still being spoken gets no chime" {
  heard "Scofield, hello." "ok thanks Scofield" "ok thanks Scofield"
  talk "quiet 1" "say 2 3" "quiet 3.5"
  [ "$(calls | grep -c '^chime')" -eq 1 ]
  [ "$(sent | wc -l)" -eq 1 ]
}

@test "an end phrase inside a longer message is sent" {
  heard "Scofield, hello." "thanks, now merge it"
  talk "say 2 1.5" "quiet 3.5"
  [ "$(sent | tail -n 1)" = 'say|--queue|scofield|🎙 Thanks, now merge it|from=' ]
}

@test "thanks said to another agent by name is sent to that agent" {
  heard "Scofield, hello." "Amy, thanks."
  talk "say 2 1.5" "quiet 3.5"
  [ "$(sent | tail -n 1)" = 'say|--queue|amy|🎙 Thanks.|from=' ]
}

@test "with no conversation open, thanks by name is sent as before" {
  utterance "Amy, thanks."
  [ "$(sent)" = 'say|--queue|amy|🎙 Thanks.|from=' ]
}

@test "loh card matt=out closes the conversation" {
  fake hc <<'SH'
case "$1" in
  ls) cat "$D/ls.json" ;;
  get) cat "$D/get-$2.json" ;;
esac
SH
  cp "$REPO_ROOT/lib/loh/card.sh" "$PLUGIN_TREE/lib/loh/"
  heard "Scofield, hello." "how is #854"
  talk "sh HC_TERMINAL_ID=t9 \"\$LOH\" card matt=out" "say 2 1.5" "quiet 3.5"
  [ "$(sent | wc -l)" -eq 1 ]
}

@test "loh wake-word off closes the conversation" {
  heard "Scofield, hello." "how is #854"
  talk "sh \"\$LOH\" wake-word off" "say 2 1.5" "quiet 3.5"
  [ "$(sent | wc -l)" -eq 1 ]
  [ -z "$(conversation)" ]
}

@test "a conversation closed while a follow-up is being spoken drops it" {
  heard "Scofield, hello." "please look at" "the failing test"
  talk "say 2 3" "sh rm \"\$WS/.loh/conversation\"" "say 3 1" "quiet 3.5"
  [ "$(sent | wc -l)" -eq 1 ]
  [ ! -e "$WS/.loh/listening" ]
}

@test "a listener that ends or starts leaves no conversation behind" {
  echo amy >"$WS/.loh/conversation"
  heard "how is #854"
  plan "say 1 1.5" "quiet 3.5"
  listen_through
  [ -z "$(calls)" ]
  heard "Amy, hello."
  plan "say 1 1.5" "quiet 3.5"
  listen_through
  [ -z "$(conversation)" ]
}

# ---- the setting ----

@test "conversation takes 0 to 120 seconds and refuses the rest with exit 2; status shows it" {
  run --separate-stderr loh_v wake-word status
  [ "${lines[2]}" = "conversation 30 s" ]
  loh_v wake-word conversation 120
  loh_v wake-word conversation 0
  loh_v wake-word conversation 45.5
  run --separate-stderr loh_v wake-word status
  [ "${lines[2]}" = "conversation 45.5 s" ]
  for v in 121 120.5 -1 abc ""; do
    run --separate-stderr loh_v wake-word conversation "$v"
    [ "$status" -eq 2 ]
  done
  run --separate-stderr loh_v wake-word conversation
  [ "$status" -eq 2 ]
  run --separate-stderr loh_v wake-word status
  [ "${lines[2]}" = "conversation 45.5 s" ]
}

@test "the set window is the one that counts" {
  loh_v wake-word conversation 60
  heard "Scofield, hello." "how is #854"
  talk "quiet 50" "say 2 1.5" "quiet 3.5"
  [ "$(sent | wc -l)" -eq 2 ]
  : >"$D/calls.log"
  loh_v wake-word conversation 10
  talk "quiet 12" "say 2 1.5" "quiet 3.5"
  [ "$(sent | wc -l)" -eq 1 ]
}

@test "with 0 there is no conversation: speech without a name is not sent, and thanks by name is" {
  loh_v wake-word conversation 0
  heard "Scofield, hello." "how is #854" "Scofield, thanks."
  talk "say 2 1.5" "quiet 3.5" "$(note_conversation)" "say 3 1.5" "quiet 3.5"
  diff <(calls) <(printf '%s\n' 'chime|play' 'say|--queue|scofield|🎙 Hello.|from=' 'chime|play' 'say|--queue|scofield|🎙 Thanks.|from=')
  [ "$(cat "$D/seen")" = none ]
}

@test "setting 0 closes a conversation that is open" {
  heard "Scofield, hello." "how is #854"
  talk "sh \"\$LOH\" wake-word conversation 0" "say 2 1.5" "quiet 3.5"
  [ "$(sent | wc -l)" -eq 1 ]
}

# ---- the office's ear ----

@test "office-ping says who the conversation is with, only while a listener lives" {
  cp "$REPO_ROOT/lib/loh/office-ping.sh" "$PLUGIN_TREE/lib/loh/"
  mkdir -p "$WS/.loh/wake"
  echo on >"$WS/.loh/wake-word"
  echo amy >"$WS/.loh/conversation"
  run loh_v office-ping
  [[ "$output" != *"conversation amy"* ]]
  exec 9>"$WS/.loh/wake/worker.lock"
  flock 9
  run loh_v office-ping
  grep -qx 'conversation amy' <<<"$output"
  rm "$WS/.loh/conversation"
  run loh_v office-ping
  [[ "$output" != *conversation\ * ]]
  exec 9>&-
}

# ---- the speaking agent's name alone stops its voice ----

# during <voice> <heard> [<the text being read>]: <heard> is said while
# <voice>'s reply plays.
during() {
  : >"$D/calls.log"
  heard "$2"
  plan "speaking $1 ${3:-}" "say 1 1.5" "quiet 2" "hush"
  listen_through
}

@test "the speaking agent's name alone stops its voice: at the start, doubled, in the middle, with or without stop" {
  local said
  for said in "Scofield." "Scofield, Scofield." "scofield" "Scofield, that will do." "All right Scofield I have it." "Scofield, stop."; do
    during scofield "$said"
    [ "$(calls)" = 'speak|stop' ] || { echo "$said: $(calls)"; return 1; }
  done
}

@test "the name is heard while a long reply is still playing" {
  heard "blah blah" "Scofield" "more blah"
  plan "speaking scofield The tests all pass." "say 1 2" "say 2 1" "say 3 3" ran "quiet 2" "hush"
  listen_through
  grep -qx 'speak|stop' "$D/ran"
}

@test "another agent's name during a voice does not stop it" {
  local said
  for said in "Amy." "Amy, Amy." "I will ask Amy about that."; do
    during scofield "$said"
    [ -z "$(calls)" ] || { echo "$said: $(calls)"; return 1; }
  done
}

@test "the agent's own name read in its reply does not stop it" {
  local read
  for read in "Scofield here, the tests pass." "This is Scofield's report." "Ask scofield-ns about it." "I am Schofield and done."; do
    during scofield "Scofield, here." "$read"
    [ -z "$(calls)" ] || { echo "$read: $(calls)"; return 1; }
  done
}

@test "name, stop still stops a reply that says the agent's own name" {
  during scofield "Scofield, stop." "Scofield here, the tests pass."
  [ "$(calls)" = 'speak|stop' ]
}

@test "after an interrupt, what Matt says next needs no name and goes to that agent" {
  heard "Scofield." "how is #854"
  plan "speaking scofield The tests pass." "say 1 1" "quiet 1" "wait stop" "hush" "quiet 25" "say 2 1.5" "quiet 3.5"
  listen_through
  diff <(calls) <(printf '%s\n' 'speak|stop' 'chime|play' "$follow")
}

@test "name, stop said to the speaking agent leaves it the conversation too" {
  heard "Scofield, stop." "how is #854"
  plan "speaking scofield" "say 1 1" "quiet 1" "wait stop" "hush" "quiet 2" "say 2 1.5" "quiet 3.5"
  listen_through
  [ "$(sent)" = "$follow" ]
}

@test "an interrupt moves the conversation to the agent interrupted, and starts its window again" {
  heard "Amy, hello." "Scofield." "how is #854"
  plan "say 1 1.5" "quiet 3.5" "wait say" "turn-end amy" "quiet 25" "speaking scofield" "say 2 1" "quiet 1" \
    "wait stop" "hush" "quiet 25" "say 3 1.5" "quiet 3.5"
  listen_through
  [ "$(sent | tail -n 1)" = "$follow" ]
}

@test "with conversation 0 the name still stops the voice, and nothing follows without a name" {
  loh_v wake-word conversation 0
  heard "Scofield." "how is #854"
  plan "speaking scofield" "say 1 1" "quiet 1" "wait stop" "hush" "quiet 2" "say 2 1.5" "quiet 3.5"
  listen_through
  [ "$(calls)" = 'speak|stop' ]
}

@test "a name Matt said before the voice began does not stop it" {
  heard "Scofield," "I was saying" "this when"
  plan "say 1 1" "say 2 2.5" "speaking scofield" "say 3 1.5" "quiet 2" "hush"
  listen_through
  diff <(calls) <(printf '%s\n' 'chime|play' "speak|loh|didn't catch that")
}

@test "speech that begins just after a voice has ended stops nothing" {
  heard "Scofield, hello."
  plan "speaking scofield" "quiet 1" "hush" "say 1 1" "quiet 2"
  listen_through
  [ -z "$(calls)" ]
}

# ---- a bare "stop" stops whatever voice plays ----

@test "stop, with no name, stops the voice that plays: alone, doubled, or in the middle" {
  local said
  for said in "Stop." "stop stop" "Hey, it's okay, stop." "Please stop now."; do
    during scofield "$said" "The tests all pass."
    [ "$(calls)" = 'speak|stop' ] || { echo "$said: $(calls)"; return 1; }
  done
  during loh "Stop." "didn't catch that"
  [ "$(calls)" = 'speak|stop' ]
}

@test "a stop that the reply itself says does not count" {
  local read
  for read in "We stop here." "It ran non-stop." "Stop."; do
    during scofield "stop" "$read"
    [ -z "$(calls)" ] || { echo "$read: $(calls)"; return 1; }
  done
}

@test "after a bare stop, the conversation is with the agent that was stopped" {
  heard "Amy, hello." "Stop." "how is #854"
  plan "say 1 1.5" "quiet 3.5" "wait say" "turn-end amy" "speaking scofield The tests pass." "say 2 1" "quiet 1" \
    "wait stop" "hush" "quiet 25" "say 3 1.5" "quiet 3.5"
  listen_through
  [ "$(sent | tail -n 1)" = "$follow" ]
}

@test "stopping loh's own voice leaves the conversation where it was" {
  heard "Scofield, hello." "Stop." "how is #854"
  talk "speaking loh didn't catch that" "say 2 1" "quiet 1" "wait stop" "hush" "quiet 2" "say 3 1.5" "quiet 3.5"
  [ "$(sent | tail -n 1)" = "$follow" ]
}

@test "with no voice playing, a bare stop is not sent anywhere, in a conversation or out of one" {
  heard "Scofield, hello." "Stop." "Stop stop." "Stop, stop, stop." "how is #854"
  talk "say 2 1" "quiet 3.5" "say 3 1.5" "quiet 3.5" "say 4 2.5" "quiet 3.5" "say 5 1.5" "quiet 3.5"
  diff <(calls) <(printf '%s\n' 'chime|play' 'say|--queue|scofield|🎙 Hello.|from=' 'chime|play' "$follow")
  : >"$D/calls.log"
  utterance "Stop."
  [ -z "$(calls)" ]
}

@test "the office mic's recording is not a voice: a stop said into it stops nothing" {
  heard "please stop the build"
  plan "office-mic" "say 1 1.5" "quiet 2"
  listen_through
  [ -z "$(calls)" ]
}
