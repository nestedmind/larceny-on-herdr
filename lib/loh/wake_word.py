"""The listener of `loh wake-word` (see wake-word.sh, which starts it).

It reads the microphone (pw-record, raw 16 kHz mono, through a pipe), lets a
voice detector find speech, and transcribes the first two seconds of it. Only
speech that starts with a crew name is kept: it gets a chime, is recorded until
a pause, transcribed whole and sent to that agent. The audio is only ever in
memory, and nothing said is written to the log; each message sent gets a line
of when its stages were done, each transcription one of what it cost, and a
listener that falls behind the microphone says by how much (see Pace).

A message sent opens a conversation with that agent (see Conversation): until it
closes, speech without a name is kept too, and goes to that agent.

While an agent's voice plays (or `loh listen` records, and for TAIL after
either), nothing is sent; all that is acted on is what stops the voice: "stop",
"<name>, stop", or the name of the agent speaking.

The detector and the transcriber come from the engine, a Python file with a
class Engine (wake_engine.py; LOH_WAKE_ENGINE names another one, used by
tests):
  speech_prob(frame) -> 0..1, for one FRAME of 16-bit samples, in order
  transcribe(pcm, hotwords, final) -> text; final is for a message's last
    words, else it is a quick look for a name or a stop

It is two processes. This one reads the microphone, runs the detector and
decides what is done with what was said. Transcribing is done by a worker
(wake_worker.py, see Ears), because a Whisper call cannot be interrupted and a
process can be killed: each transcription has a deadline, and one that misses
it costs that message, not the listener. Three threads here: one drains the
microphone, one (the loop in main) takes the frames in order, and one writes
the heartbeat every second.
"""

import array
import collections
import fcntl
import importlib.util
import json
import os
import queue
import re
import subprocess
import sys
import threading
import time

RATE = 16000
FRAME_SAMPLES = 512
FRAME = FRAME_SAMPLES * 2  # bytes


def frames(seconds):
    return int(seconds * RATE / FRAME_SAMPLES + 0.5)


SPEECH_ON = 0.5  # the detector's score that starts speech
SPEECH_OFF = 0.35  # and the score under which a frame counts as a pause
PRE_ROLL = frames(0.5)  # kept from before speech starts, so the name is whole
HEAD = frames(2.0)  # how much speech is heard before the name is looked for
END_PAUSE = frames(3.0)  # a pause this long ends the message, unless Matt set another
PAUSE_MIN, PAUSE_MAX = 1, 6  # seconds Matt may set it to (`loh wake-word pause`)
SHORT = frames(2.2)  # speech no longer than this is a short message, and it
SHORT_PAUSE = frames(1.0)  # ends after this pause, if it reads as finished
LONG_DRAFT = frames(0.6)  # the pause in longer speech after which it is written
BEHIND = 0.3  # seconds: a frame this old has been followed by others unread
LATE = 1.0  # seconds behind the microphone from which the log says so,
LATE_EVERY = 5.0  # and how often it says it again while that lasts
QUICK_DEADLINE = 2.0  # seconds a quick look may take,
FINAL_DEADLINE = 4.0  # and a message's words: this, or 1.5 times their audio if that is more
START_DEADLINE = 60.0  # seconds the worker has to load its models
BACKLOG = 10.0  # seconds: with no message being heard, frames older than this are dropped
PATIENCE = 2  # after a transcription is abandoned the deadlines are this many times longer,
PATIENCE_MAX = 16.0  # each time again, up to this many seconds (a longer deadline stays as it is),
PATIENCE_FOR = 60.0  # and shorter by as much for every so many seconds without another
BEAT_MIC = 10.0  # seconds without a frame from the microphone that stop the heartbeat
NAMES_EVERY = 10.0  # seconds between two readings of the crew's names
MAX_SPEECH = frames(60)
# Seconds on one frame after which the listener ends itself. More than a
# message's longest wait: its words written ahead and then asked for again, each
# to its deadline (1.5 times the longest message and its closing pause), and a
# worker loaded for each.
STUCK = 2 * 1.5 * (60 + 4) + 2 * START_DEADLINE + 30
FOLLOW_UP = frames(6)  # after the name alone, how long the message may take
TAIL = frames(0.3)  # after a voice ends, its echo is still not Matt
CHIME = frames(0.8)  # the chime is heard for 0.4 s, from a moment after it is asked for
QUIET = frames(0.3)  # a pause this long means Matt is not mid-word
ECHO_PAUSE = frames(0.6)
ECHO_MAX = frames(1)  # a long voice is looked at in pieces of this length,
ECHO_KEEP = frames(0.5)  # each starting with the end of the one before
ECHO_LONG = frames(4)  # and longer, up to this, while a check takes longer
WINDOW = 30  # seconds of quiet that close a conversation, unless Matt set another
WINDOW_MAX = 120  # the longest he may set (`loh wake-word conversation`); 0 is off
THINKING_MAX = 900  # seconds a thinking mark counts, as thinking_names (common.sh)

MARK = "\U0001f399"  # the studio microphone that starts a spoken message

# Spellings the transcriber uses for the crew's names. Matt's own go in
# <workspace>/.loh/wake-names, "<name> <heard>...", where "a-b" is the two words
# "a b".
ALIASES = {
    "amy": ["amie", "aimee", "ami"],
    "maya": ["maia", "mya", "meyer", "myer"],
    "mahone": ["mahon"],
    "opemipo": ["ohmippo", "opemippo"],
    "sara": ["sarah"],
    "scofield": ["schofield"],
    "sheba": ["shiba", "sheeba"],
    "sucre": ["sukre", "sucrae", "sucray"],
    "whip": ["wip", "whipp"],
    "yoda": ["yodah"],
}
# Spellings that are also somebody's name or a word: like a spelling that is only
# close, they count only with a pause after them.
SOFT = {"meyer", "myer"}
# Everyday words one letter from a name: they are never taken for it.
NOT_NAMES = {"sure", "shea", "scare", "score", "sucks", "shaba", "she"}

CANCEL = {"cancel", "cancel that", "cancel it"}
STOP = {("stop",), ("stop", "stop")}
# A message of nothing but these, once "ok", filler and the partner's name are
# taken out, closes a conversation.
END = ("thanks", "thank you", "thats all", "that would be all", "thatll be all", "bye", "goodbye", "good bye")
ENDS = re.compile(r"(?:(?:%s)(?: |$))+" % "|".join(END))
OK = {"ok", "okay"}
# um, uh, er, hmm, mm, ah, oh, huh, mhm and uh-huh, however long they are drawn out
FILLER = re.compile(r"u+m+|u+h+|e+r+|h+m+|m+|a+h+|o+h+|h+u+h+|m+h+m+|u+h+u+h+")


def plain(word):
    return re.sub(r"[^a-z0-9]", "", word.lower())


def distance(a, b):
    row = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        prev, row[0] = row[0], i
        for j, y in enumerate(b, 1):
            prev, row[j] = row[j], min(row[j] + 1, row[j - 1] + 1, prev + (x != y))
    return row[-1]


def name_at(words, i, names):
    """The crew name that starts at words[i], as (name, words it took), or None.

    names maps a name to the other ways it may be heard. A name of up to four
    letters must be heard exactly so. A longer one may be one letter out (two
    from seven letters), with the same first letter. A name heard as two words
    ("Sco field") must join to it exactly, and have six letters or more, unless
    that pair is listed: "May a" is not Maya. A name that is only close, or
    spelled as in SOFT, must be followed by the pause the transcriber writes as
    punctuation, as when someone is called: "Malone was there" is not for
    Mahone.
    """
    best = None
    for took in (1, 2):
        if i + took > len(words):
            break
        part = words[i : i + took]
        # "Scofield's plan" is about him, not to him.
        if any(re.search(r"['’]s\W*$", w, re.I) for w in part):
            continue
        # A comma or a full stop between two words: they are not one name.
        if took == 2 and re.search(r"[^\w'’-]$", part[0]):
            continue
        heard = "".join(plain(w) for w in part)
        if not heard:
            continue
        for name, others in names.items():
            key = plain(name)
            listed = heard in others
            if took == 2:
                if listed or (heard == key and len(key) >= 6):
                    score = 0
                else:
                    continue
            elif heard == key or listed:
                score = 0
            elif len(key) >= 5 and heard not in NOT_NAMES and heard[0] == key[0] and len(heard) >= min(len(key), 6):
                score = distance(heard, key)
                if score > (2 if len(key) >= 7 else 1):
                    continue
            else:
                continue
            if (score or heard in SOFT) and not re.search(r"[,.:;!?]$", part[-1]):
                continue
            if best is None or score < best[0]:
                best = (score, name, took)
    return None if best is None else (best[1], best[2])


def addressed(text, names):
    """(name, message) when the text starts with a crew name, else None."""
    words = text.split()
    found = name_at(words, 0, names)
    if not found:
        return None
    name, took = found
    rest = " ".join(words[took:]).lstrip(" ,.:;!?-–—")
    return name, rest


def is_stop(message):
    return tuple(w for w in (plain(w) for w in message.split()) if w) in STOP


def phrase(text):
    """The text as its words alone, with no punctuation or capitals."""
    return " ".join(w for w in (plain(w) for w in text.split()) if w)


def is_end(message, partner, names):
    """One or more end phrases and nothing else but "ok", filler and the name of
    partner, the agent the conversation is with. names is as for name_at."""
    words = re.split(r"[\s\-–—]+", message.strip())
    own = {partner: names.get(partner, [])}
    left, i = [], 0
    while i < len(words):
        found = name_at(words, i, own)
        if found:
            i += found[1]
            continue
        word = plain(words[i])
        if word and word not in OK and not FILLER.fullmatch(word):
            left.append(word)
        i += 1
    return bool(ENDS.fullmatch(" ".join(left)))


def is_snippet(message):
    """No word but filler, or none at all: a noise, not something said to anyone."""
    return all(FILLER.fullmatch(w) for w in re.findall(r"\w+", message.lower()))


def only_stop(message):
    """Nothing but "stop", however often."""
    return set(phrase(message).split()) == {"stop"}


def words_of(text):
    """The words of a text that is read aloud, split at all that a voice does not
    say ("non-stop", "scofield-ns") and without a possessive's ending."""
    return [re.sub(r"['’]s$", "", w, flags=re.I) for w in re.findall(r"[A-Za-z0-9]+(?:['’][A-Za-z]+)?", text)]


def says_name(text, name, names):
    """True when that agent's name is anywhere in the text."""
    words = text.split()
    return any((name_at(words, i, names) or ("",))[0] == name for i in range(len(words)))


def reads_name(text, name, names):
    """True when a voice reading the text would say that name. It is taken
    broadly, as the transcriber may hear it with any punctuation."""
    words = words_of(text)
    return any(
        says_name(" ".join(words[i : i + took - 1] + [words[i + took - 1] + ","]), name, names)
        for took in (1, 2)
        for i in range(len(words) - took + 1)
    )


def reads_stop(text):
    return "stop" in (w.lower() for w in words_of(text))


def trails_off(text):
    """The text ends as the transcriber writes speech that is not finished."""
    return text.rstrip().endswith(("...", "…", ",", "-", "–", "—"))


def is_cancel(message):
    """Cancel said first, or as a sentence of its own at the end."""
    sentences = [s for s in re.split(r"[.!?]+", message) if phrase(s)]
    if not sentences:
        return False
    first = re.split(r"[,;:]", sentences[0])[0]
    return phrase(first) in CANCEL or phrase(sentences[-1]) in CANCEL


def says_stop(text, names):
    """True when "<name>, stop" ends a sentence anywhere in the text."""
    words = text.split()
    for i in range(len(words)):
        found = name_at(words, i, names)
        if not found:
            continue
        j = i + found[1]
        if j < len(words) and plain(words[j]) == "stop":
            if j + 1 == len(words) or re.search(r"[.!?,]$", words[j]):
                return True
    return False


def names_stop(text, names):
    """True when a name is followed by "stop" in any way. For the text being
    read: the microphone hears it, however the transcriber then punctuates it."""
    words = text.split()
    for i in range(len(words)):
        # With a comma put after it, as the transcriber might.
        for took in (1, 2):
            part = words[i : i + took]
            if len(part) < took:
                continue
            found = name_at(part[:-1] + [part[-1].rstrip(",.:;!?") + ","], 0, names)
            j = i + took
            if found and found[1] == took and j < len(words) and plain(words[j]) == "stop":
                return True
    return False


class Crew:
    """The crew's names and the commands that act on them."""

    def __init__(self, loh, root, crew):
        self.loh, self.root, self.crew = loh, root, crew
        self.cached = None

    def run(self, args, **more):
        try:
            return subprocess.run(args, capture_output=True, text=True, timeout=30, **more)
        except (OSError, subprocess.TimeoutExpired):
            return subprocess.CompletedProcess(args, 1, "", "")

    def json(self, args):
        r = self.run(args)
        if r.returncode != 0:
            return None
        try:
            return json.loads(r.stdout)
        except ValueError:
            return None

    def names(self):
        """{name: [other spellings]}: the roster and the live crew, as last
        read. keep_names reads them again every 10 seconds, so an agent added
        later wakes too, and the frame loop never waits for the two commands
        that takes."""
        if self.cached is None:
            self.read_names()
        return self.cached

    def keep_names(self):
        every = float(os.environ.get("LOH_WAKE_NAMES_EVERY", NAMES_EVERY))

        def keep():
            while True:
                time.sleep(every)
                self.read_names()

        threading.Thread(target=keep, daemon=True).start()

    def read_names(self):
        found = []
        roster = self.json([self.loh, "crew", "--json"]) or {}
        for key in ("coordinator", "reviewer", "advisor", "teacher"):
            found.append(roster.get(key) or "")
        found += roster.get("coders") or []
        listing = self.json(["hc", "ls", "--label", "crew=" + self.crew, "--json"]) or {}
        for t in listing.get("terminals") or []:
            # loh-watch is a program, not somebody to talk to.
            if t.get("state", "live") == "live" and t.get("agent") != "loh":
                found.append(t.get("name") or "")
        names = {}
        for name in found:
            name = name.lower()
            if re.fullmatch(r"[a-z][a-z0-9-]*", name):
                names[name] = [plain(a) for a in ALIASES.get(name, [])]
        try:
            with open(os.path.join(self.root, ".loh", "wake-names")) as f:
                for line in f:
                    words = line.split()
                    if words and not words[0].startswith("#") and words[0].lower() in names:
                        names[words[0].lower()] += [plain(w) for w in words[1:]]
        except OSError:
            pass
        self.cached = names

    def hotwords(self):
        return ", ".join(n.capitalize() for n in self.names())

    def chime(self):
        self.run([self.loh, "chime", "play"])

    def say_aloud(self, text):
        # loh's own words, not an agent's: no speaking mark goes over anyone.
        self.run([self.loh, "speak", "loh", text])

    # The office's marks (`loh office-ping`): .loh/listening, "<name> <time>",
    # while a message is being heard, and .loh/thinking/<name>, <time>, from the
    # moment it is sent until the reply is read or the turn ends.
    def listening(self, name, outcome=""):
        """Mark who is being listened to; "" takes the mark down. An outcome
        ("sent" or "failed") is how it ended: the office tints the ear for a
        few seconds, and then the mark no longer counts."""
        path = os.path.join(self.root, ".loh", "listening")
        if name:
            self.write(path, ("%s %d %s\n" % (name, time.time(), outcome)).replace(" \n", "\n"))
        else:
            self.remove(path)

    def listening_ends(self):
        """The listener stops: a mark of a message still being heard goes, a
        recorded outcome stays (the office shows it only while a listener lives,
        and for a few seconds)."""
        try:
            with open(os.path.join(self.root, ".loh", "listening")) as f:
                if len(f.read().split()) >= 3:
                    return
        except OSError:
            return
        self.listening("")

    def thinking(self, name, on):
        path = os.path.join(self.root, ".loh", "thinking", name)
        if on:
            self.write(path, "%d\n" % time.time())
        else:
            self.remove(path)

    # .loh/conversation, "<name>", while a conversation is open: the office keeps
    # the ear on that agent, and whoever removes the file closes it (`loh card
    # matt=out`, `loh wake-word off`, a queued `loh say` that fails).
    def conversation(self, name):
        path = os.path.join(self.root, ".loh", "conversation")
        if name:
            self.write(path, name + "\n")
        else:
            self.remove(path)

    def conversation_with(self):
        return self.read(os.path.join(self.root, ".loh", "conversation"))

    def window(self):
        """The seconds of quiet that close a conversation, 0 for no conversations:
        <workspace>/.loh/wake-conversation, read as it is needed."""
        try:
            seconds = float(self.read(os.path.join(self.root, ".loh", "wake-conversation")))
        except ValueError:
            return WINDOW
        return seconds if 0 <= seconds <= WINDOW_MAX else WINDOW

    def is_thinking(self, name):
        """True while the agent has a spoken message to answer: from the send
        until its reply starts to be read, or its turn ends with nothing to
        read."""
        words = self.read(os.path.join(self.root, ".loh", "thinking", name)).split()
        try:
            limit = int(os.environ.get("LOH_THINKING_MAX", THINKING_MAX))
            return bool(words) and int(time.time()) - int(words[0]) <= limit
        except ValueError:
            return False

    @staticmethod
    def read(path):
        """The first line of a file, or "" when it cannot be read."""
        try:
            with open(path, errors="replace") as f:
                return f.readline().strip()
        except OSError:
            return ""

    @staticmethod
    def write(path, text):
        os.makedirs(os.path.dirname(path), exist_ok=True)
        tmp = os.path.join(os.path.dirname(path), ".mark.tmp")
        with open(tmp, "w") as f:
            f.write(text)
        os.replace(tmp, path)

    @staticmethod
    def remove(path):
        try:
            os.remove(path)
        except OSError:
            pass

    def stop_voice(self):
        log("stop")
        self.run([self.loh, "speak", "stop"])

    def missed(self, name):
        log("did not catch the message for " + name)
        self.listening(name, "failed")
        self.say_aloud("didn't catch that")

    def not_sent(self, name, why):
        self.listening(name, "failed")
        self.say_aloud(why)

    def deliver(self, name, message):
        """Send the message to the agent; False when it could not be."""
        who = name.capitalize()
        info = self.json(["hc", "get", name, "--json"])
        if not info or info.get("state") != "live":
            log(name + " is not running")
            self.not_sent(name, who + " isn't running")
            return False
        if (info.get("labels") or {}).get("with_matt") == "1":
            log(name + " is with Matt in another window")
            self.not_sent(name, who + " is with you in another window")
            return False
        message = message[:1].upper() + message[1:]
        # The mark goes up before the message can reach the agent, so the end of
        # a quick turn finds it.
        self.thinking(name, True)
        # --queue: a busy agent gets it when it is free. A failure that comes
        # later is spoken by loh say itself.
        r = self.run(
            [self.loh, "say", "--queue", name, MARK + " " + message],
            env=dict(os.environ, LOH_SAY_SPEAK_FAILURE="1"),
        )
        if r.returncode != 0:
            log("could not send to " + name)
            self.thinking(name, False)
            self.not_sent(name, who + " didn't get your message")
            return False
        log("sent to " + name)
        # Silent: the ear turns green for a moment, then the thinking mark.
        self.listening(name, "sent")
        return True


def log(text):
    print(time.strftime("%Y-%m-%d %H:%M:%S"), text, flush=True)


class Speech:
    """One stretch of speech, from its first sound to the pause after it."""

    def __init__(self, before, end_pause=END_PAUSE, at=0.0):
        self.end_pause = end_pause  # the pause that ends this one
        # For the log's line of times: when it started and was last heard, as
        # the microphone gave it, and when it got its chime and its words.
        self.started = self.heard = at
        self.chimed = self.written = None
        self.audio = [f for f, _, _ in before]
        self.echo = any(g for _, g, _ in before)
        self.texts = {t for _, _, t in before if t}  # what was being read
        self.length = 0  # frames since speech started
        self.pause = 0
        self.draft = None  # all of it as final words, written during this pause
        self.name = None  # set once the chime has been given
        self.named = False  # a crew name was heard at its start
        self.talk = None  # who the conversation open as it started was with
        self.speaker = ""  # whose voice played last while this was said
        self.looked = False
        self.drop = False  # nothing more of it is kept or looked at
        self.ahead = None  # the draft being written, until its words are back
        self.again = False  # the look for a name was abandoned: it is looked at again at its end
        self.lost = False  # its last transcription was abandoned

    def pcm(self):
        return b"".join(self.audio)

    def spoken(self):
        """Frames from the start of the speech to the last that was not quiet."""
        return self.length - self.pause

    def forget(self):
        self.drop = True
        self.audio = []


class Conversation:
    """After a message to an agent by name, the next ones need no name, until a
    window of quiet passes. The window does not run while the agent has the
    message to answer, or while a voice plays."""

    def __init__(self, crew):
        self.crew = crew
        self.name = None  # who it is with
        self.left = 0  # frames of the window

    def open(self, name):
        window = self.crew.window()
        if not window:
            self.close()
            return
        if name != self.name:
            log("conversation with " + name)
        self.name, self.left = name, frames(window)
        self.crew.conversation(name)

    def close(self):
        if self.name:
            log("conversation closed")
        self.name = None
        self.crew.conversation("")

    def partner(self):
        """Who the open conversation is with, or None."""
        if self.name and (self.crew.conversation_with() != self.name or not self.crew.window()):
            self.close()
        return self.name

    def tick(self, voice, idle):
        """One frame of the microphone. voice says one was playing, and idle
        that nothing of Matt's is being heard or waited for: only then is it
        closed, so what he started inside the window still counts."""
        name = self.partner()
        if not name:
            return
        if voice or self.crew.is_thinking(name):
            self.left = frames(self.crew.window())
            return
        self.left -= 1
        if self.left <= 0 and idle:
            self.close()


class EngineError(Exception):
    """The worker could not load the engine, or the engine failed on a request."""


class Asked:
    """One transcription asked of the worker."""

    def __init__(self, pcm, hotwords, final, lag):
        self.pcm, self.hotwords, self.final = pcm, hotwords, final
        self.lag = lag  # how late the listener came to it
        self.seconds = len(pcm) / 2 / RATE
        self.asked = time.monotonic()
        self.sent = self.finished = None  # when the worker got it and answered
        self.text = ""
        self.done = False  # answered, or abandoned
        self.lost = False  # abandoned: there are no words

    def deadline(self, patience=1):
        """Seconds the worker has for it. patience (Ears.patience) lengthens a
        short deadline; a long one is long enough."""
        if not self.final:
            base = float(os.environ.get("LOH_WAKE_QUICK_DEADLINE", QUICK_DEADLINE))
        else:
            base = max(float(os.environ.get("LOH_WAKE_FINAL_DEADLINE", FINAL_DEADLINE)), 1.5 * self.seconds)
        most = float(os.environ.get("LOH_WAKE_PATIENCE_MAX", PATIENCE_MAX))
        return max(base, min(base * patience, most))


class Ears:
    """The worker process that transcribes, and the one request it has.

    The worker does one transcription at a time. A request that misses its
    deadline (Asked.deadline, counted from when the worker got it) is abandoned:
    the worker is killed, a new one is started, and the request has no words.
    A request asked for while a worker loads waits for it first, so it can
    take the load's time and its own deadline.

    A machine too busy for the deadlines must not have its worker killed again
    and again: every load costs about 3 s of CPU, and a look that is always
    abandoned never hears a "stop". So each abandoned transcription doubles
    the deadlines that follow (patience), up to PATIENCE_MAX seconds, and they
    come back down one step for every PATIENCE_FOR seconds without another.
    At the most, then, a worker is killed every PATIENCE_MAX seconds, and a look
    that takes less than that is heard, late, as it was before there were
    deadlines.

    Only the frame loop's thread calls this; a thread per worker reads its
    answers into a queue.
    """

    def __init__(self, argv):
        self.argv = argv  # the worker's command; a --unit= word gets a number of its own
        self.answers = queue.Queue()
        self.worker = None
        self.life = 0  # which worker this is: answers of an earlier one are not taken
        self.ready = False
        self.started = 0.0
        self.flying = None  # the request the worker has
        self.next = None  # the one that waits for it to be free
        self.fails = 0  # workers in a row that stopped before they were ready
        self.patience = 1  # how many times longer the deadlines are (see above)
        self.abandoned = None  # when a transcription was last abandoned,
        self.count = 0  # and how many have been
        self.spared = []  # [from, to] times: audio of then is not dropped as backlog (lose)

    def start(self):
        self.life += 1
        self.ready, self.started = False, time.monotonic()
        argv = [a + "-%d" % self.life if a.startswith("--unit=") else a for a in self.argv]
        self.worker = subprocess.Popen(
            argv,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            env=dict(os.environ, LOH_WAKE_LISTENER=str(os.getpid())),  # see wake_worker.py
        )
        threading.Thread(target=self.read, args=(self.worker, self.life), daemon=True).start()

    def read(self, worker, life):
        for line in worker.stdout:
            try:
                self.answers.put((life, json.loads(line), time.monotonic()))
            except ValueError:
                pass
        self.answers.put((life, None, time.monotonic()))

    def stop(self):
        if self.worker and self.worker.poll() is None:
            self.worker.kill()

    def busy(self):
        return not self.ready or self.flying is not None or self.next is not None

    def ask(self, pcm, hotwords, final, lag, spare=False):
        """Ask for a transcription. spare is for words written ahead, which may
        never be needed: they are only asked for when the worker is free, and
        None is returned when it is not."""
        if spare and self.busy():
            return None
        self.next = Asked(pcm, hotwords, final, lag)
        self.send()
        return self.next or self.flying

    def send(self):
        if self.flying is None and self.next is not None and self.ready:
            self.flying, self.next = self.next, None
            head = {"bytes": len(self.flying.pcm), "hotwords": self.flying.hotwords, "final": self.flying.final}
            data = (json.dumps(head) + "\n").encode() + self.flying.pcm
            # On a thread: a worker that has stopped reading must not hold the
            # frame loop. Killing it ends the write.
            threading.Thread(target=self.write, args=(self.worker, data), daemon=True).start()
            self.flying.sent = time.monotonic()

    @staticmethod
    def write(worker, data):
        try:
            worker.stdin.write(data)
            worker.stdin.flush()
        except (OSError, ValueError):
            pass  # it is gone: its reader says so

    def due(self):
        """When what is being waited for has taken too long."""
        if not self.ready:
            return self.started + float(os.environ.get("LOH_WAKE_START_DEADLINE", START_DEADLINE))
        if self.flying is not None:
            return self.flying.sent + self.flying.deadline(self.patient())
        return None

    def patient(self):
        """How many times longer the deadlines are now."""
        every = float(os.environ.get("LOH_WAKE_PATIENCE_FOR", PATIENCE_FOR))
        while self.patience > 1 and time.monotonic() - self.abandoned >= every:
            self.patience //= PATIENCE
            self.abandoned += every
        return self.patience

    def take(self, wait_for=None):
        """Take the worker's answers. With wait_for, a request, until that one
        is done: answered or abandoned."""
        while True:
            self.send()
            due, now = self.due(), time.monotonic()
            if due is not None and now >= due:
                self.abandon()
                continue
            waiting = wait_for is not None and not wait_for.done
            try:
                if waiting:
                    life, answer, at = self.answers.get(timeout=min(due - now, 1.0))
                else:
                    life, answer, at = self.answers.get_nowait()
            except queue.Empty:
                if waiting:
                    continue
                return
            if life == self.life:
                self.answer(answer, at)

    def wait_ready(self):
        while not self.ready:
            due = self.due()
            try:
                life, answer, at = self.answers.get(timeout=max(0.0, due - time.monotonic()))
            except queue.Empty:
                raise EngineError("the transcriber did not start in time")
            if life == self.life:
                if answer is None:
                    raise EngineError("the transcriber stopped as it started")
                self.answer(answer, at)

    def answer(self, answer, at):
        """Take one answer of the worker, read off its pipe at `at`."""
        a = self.flying
        if answer is None:  # the worker is gone
            self.fails = 0 if self.ready else self.fails + 1
            if self.fails >= 3:
                raise EngineError("the transcriber keeps stopping as it starts")
            log("the transcriber stopped; starting another")
            self.lose(a)
            self.start()
        elif "ready" in answer:
            if not answer["ready"]:
                raise EngineError(answer.get("error", "the engine did not load"))
            self.ready, self.fails = True, 0
            if self.life > 1:
                log("the transcriber is ready again, after %.1f s" % (at - self.started))
            if self.spared and self.spared[-1][1] is None:
                self.spared[-1][1] = at
        elif "error" in answer:
            raise EngineError(answer["error"])
        elif a is not None:
            a.text, a.finished, a.done = answer.get("text", ""), time.monotonic(), True
            self.flying = None
            # What it cost, and how late the listener came to it (a wait for a
            # worker to load is part of that): never the words.
            log(
                "transcribed %.1f s of audio (%s) in %.2f s, lag %.2f s"
                % (a.seconds, "final" if a.final else "quick", a.finished - a.sent, a.lag + a.sent - a.asked)
            )

    def lose(self, a):
        """The worker is gone, and what it had has no words. The time that
        took, and a new worker's load, is not Matt's doing: what he said from
        then until the new worker is ready is not dropped as backlog (kept).
        What comes after that is, as before. There is one such stretch for
        each worker lost, kept until the listener has heard past it (passed)."""
        since = time.monotonic()
        if a is not None:
            a.lost = a.done = True
            self.flying = None
            # From the frame the listener had in hand when it asked: one that
            # was behind has audio waiting from before the worker got it.
            since = min(a.sent, a.asked - a.lag)
        if self.spared and self.spared[-1][1] is None:
            # A worker that died as it loaded: the stretch goes on.
            self.spared[-1][0] = min(since, self.spared[-1][0])
        else:
            self.spared.append([since, None])

    def kept(self, at):
        """True for audio of time `at` that is not to be dropped as backlog."""
        return any(at >= since and (until is None or at <= until) for since, until in self.spared)

    def passed(self, at):
        """The listener has come to the audio of time `at`: the stretches that
        ended before it are done with."""
        self.spared = [w for w in self.spared if w[1] is None or w[1] >= at]

    def abandon(self):
        """The deadline passed: end the worker and start another."""
        a = self.flying
        if a is None:
            raise EngineError("the transcriber did not start in time")
        now = time.monotonic()
        # No longer than makes the shortest deadline PATIENCE_MAX: more would
        # only take longer to come back down.
        quick = float(os.environ.get("LOH_WAKE_QUICK_DEADLINE", QUICK_DEADLINE))
        most = float(os.environ.get("LOH_WAKE_PATIENCE_MAX", PATIENCE_MAX))
        if quick * self.patient() < most:
            self.patience *= PATIENCE
        self.abandoned, self.count = now, self.count + 1
        log(
            "transcription abandoned after %.1f s (%.1f s of audio): number %d, the deadlines are %d times longer for now"
            % (now - a.sent, a.seconds, self.count, self.patience)
        )
        self.lose(a)
        self.stop()
        self.start()


class Pace:
    """How far the listener is behind the microphone, for the log. The loop that
    takes the frames says which one it has in hand; look, called from another
    thread, can then tell a listener that is held on one frame, when the loop
    itself can say nothing."""

    def __init__(self, waiting):
        self.waiting = waiting  # how many frames have come and are not yet taken
        self.hand = None  # (when it came, when it was taken) of the frame in hand
        self.since = None  # when it fell behind
        self.worst = 0.0
        self.said = None  # when the log last said so

    def take(self, came):
        self.hand = (came, time.monotonic())

    def done(self):
        self.hand = None

    def look(self):
        """Say in the log when it is behind, or has caught up. Returns (lag,
        seconds on the frame in hand)."""
        now, hand, waiting = time.monotonic(), self.hand, self.waiting()
        if hand is None and waiting:
            return 0.0, 0.0  # between two frames
        lag, held = (now - hand[0], now - hand[1]) if hand else (0.0, 0.0)
        if lag >= LATE:
            if self.since is None:
                self.since = now
            self.worst = max(self.worst, lag)
            if self.said is None or now - self.said >= LATE_EVERY:
                self.said = now
                log("behind: lag %.1f s, %d frames waiting, %.1f s on one frame" % (lag, waiting, held))
        elif self.since is not None:
            log("caught up: behind for %.1f s, lag at most %.1f s" % (now - self.since, self.worst))
            self.since, self.worst, self.said = None, 0.0, None
        return lag, held


class Listener:
    def __init__(self, engine, ears, crew, captured=lambda: 0):
        self.engine, self.ears, self.crew = engine, ears, crew
        self.captured = captured  # how many frames the microphone has given
        self.at = None  # when the frame in hand came
        self.before = collections.deque(maxlen=PRE_ROLL)
        self.speech = None
        # [name, frames left, started, chimed] after the name alone
        self.waiting = None
        self.talk = Conversation(crew)
        self.tail = 0
        self.check_took = 0.0  # seconds the last look into a voice took
        self.chime = None  # (first, end) of the frames the chime sounds in
        self.deaf = False

    def end_pause(self):
        """The pause that ends a message, read when speech starts, so a change
        of <workspace>/.loh/wake-pause applies from the next message."""
        try:
            with open(os.path.join(self.crew.root, ".loh", "wake-pause")) as f:
                seconds = float(f.readline().strip())
        except (OSError, ValueError, AttributeError):
            return END_PAUSE
        if not PAUSE_MIN <= seconds <= PAUSE_MAX:
            return END_PAUSE
        return frames(seconds)

    def hush_chime(self, index, frame):
        """The chime comes back through the microphone, with no voice marked as
        playing. While Matt waits for it, its frames are made silent. While he
        is still speaking they are left alone, or his words would be cut."""
        if not self.chime or index < self.chime[0]:
            return frame
        if index >= self.chime[1]:
            self.chime = None
            return frame
        if self.deaf is None:  # decided at the chime's first frame
            self.deaf = self.speech is None or self.speech.pause >= QUIET
        return bytes(len(frame)) if self.deaf else frame

    def feed(self, frame, voice_on, text="", index=0, speaker="", at=None):
        """Take one frame, the index'th from the microphone. voice_on says a
        voice was playing as it arrived (or `loh listen` recording), text what it
        was reading and speaker whose it was, and at when it arrived."""
        self.at = at = time.monotonic() if at is None else at
        frame = self.hush_chime(index, frame)
        if voice_on:
            self.tail = TAIL
            guarded = True
        else:
            guarded = self.tail > 0
            self.tail = max(0, self.tail - 1)
        score = self.engine.speech_prob(frame)
        self.talk.tick(guarded, self.speech is None and self.waiting is None)
        s = self.speech
        if s is None:
            if score >= SPEECH_ON:
                s = self.speech = Speech(self.before, self.end_pause(), at)
                s.talk = None if guarded else self.talk.partner()
                self.before.clear()
            else:
                self.before.append((frame, guarded, text))
                if self.waiting and not guarded:
                    self.waiting[1] -= 1
                    if self.waiting[1] <= 0:
                        self.give_up()
                return
        s.length += 1
        s.pause = 0 if score >= SPEECH_OFF else s.pause + 1
        if not s.pause:
            s.heard = at
            s.draft = s.ahead = None  # there is more of it than was written
        if guarded and not s.echo:
            s.echo = True
            s.drop = False
            s.draft = None
            # What Matt said before the voice began cannot be meant to stop it.
            s.audio = s.audio[-PRE_ROLL:]
        if speaker:
            s.speaker = speaker
        if not s.drop:
            s.audio.append(frame)
        if text:
            s.texts.add(text)
        if s.echo:
            self.hear_echo(s)
        else:
            self.write_ahead(s, at)
            self.hear(s, self.over(s))

    def idle(self):
        """True when nothing of Matt's is being heard or waited for."""
        return self.speech is None and self.waiting is None

    def lag(self):
        return time.monotonic() - self.at if self.at else 0.0

    def over(self, s):
        """True when the message has ended: after Matt's pause, or sooner for a
        short one that has been written and reads as finished: something more
        than a name or a filler, that does not trail off."""
        if s.pause >= s.end_pause or s.length >= MAX_SPEECH:
            return True
        if s.spoken() > SHORT or s.pause < SHORT_PAUSE:
            return False
        self.draft(s, True)  # from here its words decide, so they are waited for
        if s.draft is None:
            return False
        found = addressed(s.draft, self.crew.names())
        return not (is_snippet(found[1] if found else s.draft) or trails_off(s.draft))

    def write_ahead(self, s, at):
        """Write the final words while the pause that may end the message is
        still running, so they are there when it does. If Matt goes on, they are
        dropped. at is when the frame arrived: a listener that is behind has
        frames waiting that may show the pause to be over already."""
        due = QUIET if s.spoken() <= SHORT else LONG_DRAFT
        if not s.drop and s.pause == due and time.monotonic() - at <= BEHIND:
            # Asked for, not waited for: the frames go on while it is written.
            s.ahead = self.ears.ask(s.pcm(), self.crew.hotwords(), True, self.lag(), spare=True)
        self.draft(s, False)

    def draft(self, s, wait):
        """Take the words written ahead, if they are back; with wait, when they are."""
        if s.ahead is None:
            return
        self.ears.take(s.ahead if wait else None)
        if s.ahead.done:
            if not s.ahead.lost:
                # Its words are here, whatever became of an earlier look.
                s.draft, s.written, s.lost = s.ahead.text, s.ahead.finished, False
            s.ahead = None

    def hear(self, s, ended):
        if not s.drop:
            # In a pause too short to have been written, the look waits for it.
            head = s.length >= HEAD and not 0 < s.pause < QUIET and not s.again
            if self.waiting is None and not s.looked and (ended or head):
                self.look_for_name(s, ended)
            elif ended:
                self.finish(s, self.words(s, True))
        if ended:
            self.speech = None

    def words(self, s, final):
        """What was said: the words written ahead, if any, else transcribed now."""
        self.draft(s, True)
        return self.transcribe(s, final) if s.draft is None else s.draft

    def look_for_name(self, s, ended):
        s.looked = True
        names = self.crew.names()
        text = self.words(s, ended)
        if s.lost:
            # Its words never came, so nobody knows who it was for. Once more
            # when it has ended; after that it is not heard, and the log says so.
            if ended:
                log("did not catch what was said: its words never came")
                s.forget()
            else:
                s.looked, s.again = False, True
            return
        found = addressed(text, names)
        if found:
            s.named = True
            self.hail(s, found[0])
        elif not (s.talk and s.talk == self.talk.partner()):
            s.forget()
            return
        elif not (ended or is_snippet(text) or only_stop(text) or is_end(text, s.talk, names) or is_cancel(text)):
            self.hail(s, s.talk)  # no name needed: a message is on its way
        if ended:
            self.finish(s, text)

    def hail(self, s, name):
        """Show and sound that this is being listened to, for that agent."""
        self.crew.listening(name)
        s.chimed = time.monotonic()
        first = self.captured()
        self.crew.chime()
        self.chime, self.deaf = (first, first + CHIME), None
        s.name = name

    def transcribe(self, s, final):
        """The words of the speech so far, waited for. "" when the transcription
        was abandoned (Ears): s.lost then says the message was not caught."""
        asked = self.ears.ask(s.pcm(), self.crew.hotwords(), final, self.lag())
        self.ears.take(asked)
        s.lost = asked.lost
        if not asked.lost:
            s.written = asked.finished
        return asked.text

    @staticmethod
    def log_times(s, sent):
        """One line of when each stage of a message was done, in ms from the
        start of its speech. Never what was said."""

        def ms(t):
            return "-" if t is None else "%d" % round((t - s.started) * 1000)

        log(
            "timing ms: speech start 0, chime %s, speech end %s, transcribed %s, %s %s"
            % (ms(s.chimed), ms(s.heard), ms(s.written), "sent" if sent else "not sent", ms(time.monotonic()))
        )

    def finish(self, s, text):
        """The whole of a message is in: act on it."""
        if s.lost:  # its words never came: not caught, whoever it was for
            name = self.waiting[0] if self.waiting else s.name
            self.waiting = None
            if name:
                self.crew.missed(name)
            return
        found = addressed(text, self.crew.names())
        partner = self.talk.partner()
        follow = False  # it needed no name: it is the conversation's
        if self.waiting:
            if not re.search(r"\w", text):
                return  # a cough or a knock: the wait goes on
            # What follows the name needs no name; with one, it goes there.
            # The message began with the name: its times start there.
            name, _, s.started, s.chimed = self.waiting
            self.waiting = None
            if found and found[1]:
                name, message = found
            else:
                message = text
        elif found:
            name, message = found
        elif s.named or not s.talk:
            self.crew.missed(s.name)
            return
        elif s.talk != partner:  # closed while this was being said
            if s.name:
                self.crew.listening("")
            return
        else:
            name, message, follow = partner, text, True
        if partner and (follow or name == partner) and is_end(message, partner, self.crew.names()):
            self.crew.listening("")
            self.talk.close()
        elif follow and (is_snippet(message) or only_stop(message)) and not is_cancel(message):
            if s.name:
                self.crew.listening("")
        elif is_stop(message):
            self.crew.listening("")
            self.crew.stop_voice()
        elif is_cancel(message):
            self.crew.listening("")
            log("cancelled")
        elif not re.search(r"\w", message):
            self.waiting = [name, FOLLOW_UP, s.started, s.chimed]
            self.crew.listening(name)  # the wait starts: the mark's clock too
        else:
            if follow and not s.name:
                self.hail(s, name)
            sent = self.crew.deliver(name, message)
            self.log_times(s, sent)
            if sent:
                self.talk.open(name)
            else:
                # Matt must not go on talking to somebody he did not mean.
                self.talk.close()

    def give_up(self):
        if self.waiting:
            name = self.waiting[0]
            self.waiting = None
            self.crew.missed(name)

    def hear_echo(self, s):
        """A voice is in this: it is never sent. Only what stops the voice counts
        (see interrupts)."""
        name = self.waiting[0] if self.waiting else s.name
        if name:
            # A message was on its way. Said after the voice, so it queues.
            self.waiting, s.name = None, None
            self.crew.missed(name)
        ended = s.pause >= ECHO_PAUSE
        # A piece holds at least as much new audio as the last check took, or a
        # long voice would leave the listener further behind with every one.
        new = max(ECHO_MAX - ECHO_KEEP, frames(self.check_took))
        if not s.drop and (ended or len(s.audio) >= min(ECHO_KEEP + new, ECHO_LONG)):
            names = self.crew.names()
            asked = time.monotonic()
            heard = self.transcribe(s, False)
            self.check_took = time.monotonic() - asked
            if s.lost:
                # Not heard: what it holds is looked at again with the next piece.
                s.audio = s.audio[-ECHO_LONG:]
            elif self.interrupts(s, heard, names):
                self.crew.stop_voice()
                # Matt may go on at once, to whoever he cut off.
                if s.speaker in names:
                    self.talk.open(s.speaker)
                s.forget()
            else:
                s.audio = s.audio[-ECHO_KEEP:]
        if ended:
            self.speech = None

    def interrupts(self, s, heard, names):
        """True when what was heard stops the voice: "<name>, stop" and, while a
        voice plays, "stop" or the name of the agent speaking. The speakers reach
        the microphone, so what the voice itself reads does not count: a reply
        must not stop itself."""
        if says_stop(heard, names) and not any(names_stop(t, names) for t in s.texts):
            return True
        if not s.speaker:
            return False
        if "stop" in phrase(heard).split() and not any(reads_stop(t) for t in s.texts):
            return True
        return (
            s.speaker in names
            and says_name(heard, s.speaker, names)
            and not any(reads_name(t, s.speaker, names) for t in s.texts)
        )

    def end(self):
        """The microphone closed: finish what was being said."""
        s = self.speech
        while self.speech is s and s is not None:
            if s.echo:
                s.pause = ECHO_PAUSE
                self.hear_echo(s)
            else:
                self.hear(s, True)
        self.give_up()


def held(path):
    """True while another process holds the lock on path."""
    try:
        with open(path, "rb") as f:
            try:
                fcntl.flock(f, fcntl.LOCK_SH | fcntl.LOCK_NB)
            except BlockingIOError:
                return True
    except OSError:
        return False
    return False


def office_mic(dir):
    """True while `loh listen` records. rec.pid is there from a start until the
    text is fetched, which may be never, so the recorder's lock is looked at.
    `loh listen` holds its own `lock` while it looks at that one and takes it,
    so it is held here too: the probe never makes `loh listen start` answer
    busy. While `loh listen` has it, it is starting or stopping."""
    if not os.path.exists(os.path.join(dir, "rec.pid")):
        return False
    try:
        with open(os.path.join(dir, "lock"), "a") as theirs:
            try:
                fcntl.flock(theirs, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                return True
            return held(os.path.join(dir, "rec.lock"))
    except OSError:
        return False


def reading(root):
    """The text of the voice that is playing (speak.sh keeps it), or ""."""
    try:
        with open(os.path.join(root, ".loh", "speak", "current.txt"), errors="replace") as f:
            return f.read()
    except OSError:
        return ""


def speaker(root):
    """The name whose voice is playing, or "". .loh/speaking only counts while
    the player holds its lock, so one left by a dead player is not taken for a
    voice. The queue lock is taken first, as speaking_name (common.sh) does, so a
    player that is starting is not in the way."""
    loh = os.path.join(root, ".loh")
    try:
        with open(os.path.join(loh, "speaking")) as f:
            name = f.readline().strip()
        if not name:
            return ""
        with open(os.path.join(loh, "speak", "lock"), "a") as queue_lock:
            fcntl.flock(queue_lock, fcntl.LOCK_EX)
            return name if held(os.path.join(loh, "speak", "worker.lock")) else ""
    except OSError:
        return ""


def voices(root):
    """(playing, speaker): playing is true while a voice plays, or `loh listen`
    records, which has no speaker."""
    name = speaker(root)
    return bool(name) or office_mic(os.path.join(root, ".loh", "listen")), name


def load_engine(path):
    spec = importlib.util.spec_from_file_location("wake_engine", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module.Engine()


def fail(dir, word, why):
    log(word + ": " + why)
    with open(os.path.join(dir, "why"), "w") as f:
        f.write(word + "\n")
    sys.exit(1)


def worker_argv(engine):
    """The worker's command: this Python on wake_worker.py, after the words of
    LOH_WAKE_WORKER_IN (one a line; wake-word.sh gives those that start it in
    the voice class)."""
    here = os.path.dirname(os.path.abspath(__file__))
    before = [w for w in os.environ.get("LOH_WAKE_WORKER_IN", "").split("\n") if w]
    return before + [sys.executable, "-I", "-B", os.path.join(here, "wake_worker.py"), engine]


def main():
    root = os.environ["LOH_WORKSPACE"]
    dir = os.path.join(root, ".loh", "wake")
    crew = Crew(os.environ["LOH_BIN"], root, os.environ["LOH_WAKE_CREW"])
    here = os.path.dirname(os.path.abspath(__file__))
    path = os.environ.get("LOH_WAKE_ENGINE") or os.path.join(here, "wake_engine.py")
    ears = Ears(worker_argv(path))
    try:
        engine = load_engine(path)  # for the detector: the worker loads the models
        ears.start()
        ears.wait_ready()
    except Exception as e:  # any failure to load it reads the same to Matt
        ears.stop()
        fail(dir, "no-engine", repr(e))
    try:
        mic = subprocess.Popen(
            ["pw-record", "--raw", "--rate", str(RATE), "--channels", "1", "--format", "s16", "-"],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
        )
    except OSError as e:
        ears.stop()
        fail(dir, "no-mic", repr(e))

    # The microphone is drained on its own thread, so a slow transcription never
    # backs it up, and each frame is marked with what was playing as it came.
    heard = queue.Queue()
    captured = [0]
    last = [time.monotonic()]  # when the microphone last gave a frame

    def drain():
        while True:
            frame = mic.stdout.read(FRAME)
            if len(frame) < FRAME:
                heard.put(None)
                return
            at = last[0] = time.monotonic()
            playing, name = voices(root)
            heard.put((frame, playing, reading(root) if playing else "", captured[0], name, at))
            captured[0] += 1

    threading.Thread(target=drain, daemon=True).start()
    pace = Pace(heard.qsize)
    beat = os.path.join(dir, "heartbeat")

    def leave():
        """What a listener that stops, however it stops, takes with it."""
        mic.kill()
        ears.stop()
        crew.listening_ends()
        crew.conversation("")
        for name in ("ready", "heartbeat"):
            Crew.remove(os.path.join(dir, name))

    def watch():
        # Every second: say in the log how far behind it is, and write the
        # heartbeat, "<time> <lag>", that tells loh this listener is alive
        # (wake_running in common.sh). It stops when the microphone gives
        # nothing, and a loop held on one frame for longer than any deadline
        # allows ends the listener, so that it is started again.
        while True:
            time.sleep(1)
            lag, held = pace.look()
            if held >= STUCK:
                log("stuck on one frame for %.0f s: stopping, to be started again" % held)
                leave()
                os._exit(1)
            if time.monotonic() - last[0] < BEAT_MIC:
                Crew.write(beat, "%d %.1f\n" % (time.time(), lag))

    try:
        first = heard.get(timeout=10)
    except queue.Empty:
        first = None
    try:
        if first is None:
            fail(dir, "no-mic", "pw-record gave no audio")
        crew.listening("")  # a listener that died may have left its mark
        crew.conversation("")
        crew.names()
        crew.keep_names()
        listener = Listener(engine, ears, crew, lambda: captured[0])
        backlog = float(os.environ.get("LOH_WAKE_BACKLOG", BACKLOG))
        try:
            # The first frame goes through the detector before "ready": one that
            # loads but cannot run must not read as listening.
            listener.feed(*first)
            with open(os.path.join(dir, "ready"), "w") as f:
                f.write("ready\n")
            log("listening")
            threading.Thread(target=watch, daemon=True).start()
            # With no message being heard, what is far behind is not worth
            # hearing late: it is dropped, so the listener is at the microphone
            # again at once. Not what came while a worker was held on what it
            # never answered and while another loaded (Ears.lose): what Matt
            # said meanwhile is heard. Whatever is dropped is in the log: one
            # line for a spell of it, one every few seconds of a long one, and
            # the last when the listener stops, however it stops.
            dropped = behind = since = latest = 0

            def say_dropped():
                nonlocal dropped
                if dropped:
                    log("dropped %.1f s of audio: %.1f s behind with no message being heard"
                        % (dropped * FRAME_SAMPLES / RATE, behind))
                dropped = 0

            def following():
                """The next frame, or None when the microphone has closed. What
                was dropped is said after a second without a frame."""
                if dropped:
                    try:
                        return heard.get(timeout=1)
                    except queue.Empty:
                        say_dropped()
                return heard.get()

            try:
                item = heard.get()
                while item is not None:
                    ears.take()  # what the worker said meanwhile: that it is ready, or gone
                    ears.passed(item[5])
                    now = time.monotonic()
                    if listener.idle() and now - item[5] > backlog and not ears.kept(item[5]):
                        if not dropped:
                            behind, since = now - item[5], now
                        dropped, latest = dropped + 1, now
                    else:
                        pace.take(item[5])
                        listener.feed(*item)
                        pace.done()
                    if dropped and (now - latest >= 1 or now - since >= LATE_EVERY):
                        say_dropped()
                    item = following()
            finally:
                say_dropped()
            listener.end()
            pace.look()  # a listener that was behind says it has caught up
        except Exception as e:  # the engine, after an upgrade or on bad input
            fail(dir, "no-engine", repr(e))
        log("the microphone closed")
    finally:
        leave()


if __name__ == "__main__":
    main()
