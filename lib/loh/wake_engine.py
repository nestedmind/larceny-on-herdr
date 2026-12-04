"""The wake word's ears: the Silero voice detector, as shipped with
whisper-ctranslate2 (faster-whisper), and Whisper: base.en for the quick looks
for a name or a stop, small.en for a message's words. On the CPU, with no
network. wake_word.py says what an engine has to do. It runs on the Python that
whisper-ctranslate2 is installed in; wake-word.sh finds it."""

import numpy as np
from faster_whisper import WhisperModel
from faster_whisper.vad import get_vad_model

CONTEXT = 64  # the samples before a frame that the detector looks at again


def model(name):
    """A Whisper model that is already on this machine: nothing is downloaded."""
    # No more threads than this: the office's render has to fit in beside them.
    return WhisperModel(name, device="cpu", compute_type="int8", cpu_threads=4, local_files_only=True)


class Engine:
    def __init__(self):
        # Loaded once and kept. small.en is the model of `loh listen`.
        self.model = model("small.en")
        try:
            self.quick = model("base.en")
        except Exception as e:  # not downloaded: slower, and it still listens
            print("base.en did not load, so small.en does the quick checks too: " + repr(e), flush=True)
            self.quick = self.model
        # faster-whisper's own wrapper takes a whole recording at once, so its
        # session (one thread) is run here frame by frame, keeping the state.
        self.vad = get_vad_model().session
        self.h = np.zeros((1, 1, 128), dtype="float32")
        self.c = np.zeros((1, 1, 128), dtype="float32")
        self.context = np.zeros(CONTEXT, dtype="float32")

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
        segments, _ = (self.model if final else self.quick).transcribe(
            self.samples(pcm),
            language="en",
            beam_size=5 if final else 1,
            hotwords=hotwords or None,
            vad_filter=True,
            without_timestamps=True,
            condition_on_previous_text=False,
            **({} if final else {"temperature": 0.0}),
        )
        return " ".join(s.text.strip() for s in segments)
