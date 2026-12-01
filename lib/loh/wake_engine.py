"""The wake word's ears: the Silero voice detector and Whisper small.en, both as
shipped with whisper-ctranslate2 (faster-whisper), on the CPU, with no network.
wake_word.py says what an engine has to do. It runs on the Python that
whisper-ctranslate2 is installed in; wake-word.sh finds it."""

import numpy as np
from faster_whisper import WhisperModel
from faster_whisper.vad import get_vad_model

CONTEXT = 64  # the samples before a frame that the detector looks at again


class Engine:
    def __init__(self):
        # The same model as `loh listen`, loaded once and kept.
        self.model = WhisperModel(
            "small.en", device="cpu", compute_type="int8", cpu_threads=4, local_files_only=True
        )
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
        # names as hints, as a name). A whole message gets the wider search.
        segments, _ = self.model.transcribe(
            self.samples(pcm),
            language="en",
            beam_size=5 if final else 1,
            hotwords=hotwords or None,
            vad_filter=True,
            without_timestamps=True,
            condition_on_previous_text=False,
        )
        return " ".join(s.text.strip() for s in segments)
