"""The transcriber of the wake word's listener: wake_worker.py <engine file>.

wake_word.py starts it, and ends it when a transcription takes too long: a
Whisper call cannot be interrupted, but a process can be killed. It holds the
engine's models and answers one request at a time over its pipes:

  in   a line of JSON, {"bytes": n, "hotwords": "...", "final": true|false},
       then n bytes of 16-bit audio
  out  a line of JSON: {"ready": true} once the models are loaded, or
       {"ready": false, "error": "..."}; then for each request {"text": "..."}
       or {"error": "..."}

Whatever the engine prints goes to the listener's log, never into the pipe.
It ends when the listener does, however that ends.
"""

import ctypes
import importlib.util
import json
import os
import signal
import sys


def die_with_parent():
    """A listener that is killed has no chance to end its worker: the kernel
    does (Linux: PR_SET_PDEATHSIG). Elsewhere the worker ends when its current
    request does, at the end of its input."""
    try:
        ctypes.CDLL(None, use_errno=True).prctl(1, signal.SIGKILL)
    except (OSError, AttributeError):
        return
    # The listener may have gone before that was asked for: it says who it is.
    listener = os.environ.get("LOH_WAKE_LISTENER", "")
    if listener.isdigit() and os.getppid() != int(listener):
        os._exit(0)


def main():
    die_with_parent()
    pipe = os.fdopen(os.dup(1), "wb")
    os.dup2(2, 1)
    sys.stdout = sys.stderr

    def tell(reply):
        pipe.write((json.dumps(reply) + "\n").encode())
        pipe.flush()

    try:
        spec = importlib.util.spec_from_file_location("wake_engine", sys.argv[1])
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        engine = module.Engine()
        # An engine that loads its models only when asked is asked now, so the
        # first message does not wait for them.
        if hasattr(engine, "load"):
            engine.load()
    except Exception as e:  # any failure to load it reads the same to Matt
        tell({"ready": False, "error": repr(e)})
        return 1
    tell({"ready": True})
    asked = sys.stdin.buffer
    while True:
        line = asked.readline()
        if not line:
            return 0  # the listener is gone
        head = json.loads(line)
        pcm = asked.read(head["bytes"])
        try:
            reply = {"text": engine.transcribe(pcm, head.get("hotwords", ""), bool(head.get("final"))).strip()}
        except Exception as e:  # the engine, after an upgrade or on bad input
            reply = {"error": repr(e)}
        tell(reply)


if __name__ == "__main__":
    sys.exit(main())
