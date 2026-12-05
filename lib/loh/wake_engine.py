"""The wake word's ears: the Silero voice detector, as shipped with
whisper-ctranslate2 (faster-whisper), and Whisper: base.en for the quick looks
for a name or a stop, small.en for a message's words. On the CPU, with no
network. wake_word.py says what an engine has to do. It runs on the Python that
whisper-ctranslate2 is installed in; wake-word.sh finds it.

The listener makes one for the detector alone and its worker (wake_worker.py)
one for Whisper, so the models are loaded only by `load`, which the worker
calls: the listener's copy never holds them."""

import numpy as np
from faster_whisper import WhisperModel
from faster_whisper.vad import get_vad_model

RATE = 16000
CONTEXT = 64  # the samples before a frame that the detector looks at again
# The encoder's window, in mel frames of 10 ms.
WINDOW_MIN = 1000  # shorter than this and the words begin to repeat
# A message's words get more: at 10 s small.en misheard more of the crew's names
# than over the full window (41 of 48 spoken by piper voices against 45), at
# 15 s fewer (43). The quick looks caught as many at 10 s as over the full one.
WINDOW_MIN_FINAL = 1500
WINDOW_SPARE = 500  # quiet left after the audio
WINDOW_FULL = 3000  # the 30 s that Whisper is built for


def window(seconds, final):
    """The frames of the encoder's window that this much audio needs."""
    needed = -int(-seconds * 100 // 1) + WINDOW_SPARE
    least = WINDOW_MIN_FINAL if final else WINDOW_MIN
    return min(WINDOW_FULL, max(least, needed + needed % 2))


class Fitted(WhisperModel):
    """Whisper whose encoder is given only as much of its window as the audio
    needs. It otherwise pads everything to 30 s and takes as long over 2 s of
    speech as over 30: on 4 threads of a laptop in its balanced profile, small.en
    takes about 1.6 s over the full window and about 0.7 s over 15 s of it."""

    frames = WINDOW_FULL

    def encode(self, features):
        return super().encode(features[..., : self.frames])


def model(name):
    """A Whisper model that is already on this machine: nothing is downloaded."""
    # No more threads than this: the office's render has to fit in beside them.
    return Fitted(name, device="cpu", compute_type="int8", cpu_threads=4, local_files_only=True)


# A message's words are tried again, less strictly, when the first try reads as
# noise or repeats itself. faster-whisper would try six times; each try can take
# as long as the first, and the listener gives a message's words a deadline.
FINAL_TEMPERATURES = (0.0, 0.4)


class Engine:
    def __init__(self):
        self.model = self.quick = None
        # faster-whisper's own wrapper takes a whole recording at once, so its
        # session (one thread) is run here frame by frame, keeping the state.
        self.vad = get_vad_model().session
        self.h = np.zeros((1, 1, 128), dtype="float32")
        self.c = np.zeros((1, 1, 128), dtype="float32")
        self.context = np.zeros(CONTEXT, dtype="float32")

    def load(self):
        """Load Whisper, once. small.en is the model of `loh listen`."""
        if self.model is not None:
            return
        self.model = model("small.en")
        try:
            self.quick = model("base.en")
        except Exception as e:  # not downloaded: slower, and it still listens
            print("base.en did not load, so small.en does the quick checks too: " + repr(e), flush=True)
            self.quick = self.model

    @staticmethod
    def samples(pcm):
        return np.frombuffer(pcm, dtype=np.int16).astype(np.float32) / 32768.0

    def speech_prob(self, frame):
        audio = self.samples(frame)
        both = np.concatenate([self.context, audio])[None, :]
        out, self.h, self.c = self.vad.run(None, {"input": both, "h": self.h, "c": self.c})
        self.context = audio[-CONTEXT:]
        return float(out.reshape(-1)[0])

    def transcribe(self, pcm, hotwords="", final=False):
        # The voice filter keeps noise from being heard as words (or, with the
        # names as hints, as a name). A whole message gets the better model, the
        # wider search and, when unsure, more tries; a quick look gets one try,
        # as more can take several times as long.
        self.load()
        whisper = self.model if final else self.quick
        # By the audio as it came: the voice filter only ever shortens it.
        whisper.frames = window(len(pcm) / 2 / RATE, final)
        segments, _ = whisper.transcribe(
            self.samples(pcm),
            language="en",
            beam_size=5 if final else 1,
            hotwords=hotwords or None,
            vad_filter=True,
            without_timestamps=True,
            condition_on_previous_text=False,
            temperature=FINAL_TEMPERATURES if final else 0.0,
        )
        return " ".join(s.text.strip() for s in segments)
