"""The microphone of `loh loadtest`, in place of pw-record: raw 16 kHz mono
audio on stdout at the speed of a microphone. It is silent until
<folder>/next names a recording (<folder>/<name>.raw), which it then plays once.
<folder>/log gets "<name> start <time>" and "<name> end <time>", in seconds
since 1970."""

import os
import sys
import time

CHUNK = 512 * 2  # bytes: 32 ms
SECONDS = 512 / 16000


def main():
    folder = sys.argv[1]
    out = sys.stdout.buffer
    began, sent, playing = time.monotonic(), 0, None

    def note(name, what):
        with open(os.path.join(folder, "log"), "a") as f:
            f.write("%s %s %.3f\n" % (name, what, time.time()))

    while True:
        if playing is None:
            try:
                with open(os.path.join(folder, "next")) as f:
                    name = f.read().strip()
                os.remove(os.path.join(folder, "next"))
                with open(os.path.join(folder, name + ".raw"), "rb") as f:
                    playing = [name, f.read(), 0]
                note(name, "start")
            except OSError:
                playing = None
        chunk = bytes(CHUNK)
        if playing is not None:
            name, audio, at = playing
            chunk = audio[at : at + CHUNK].ljust(CHUNK, b"\0")
            playing[2] = at + CHUNK
            if playing[2] >= len(audio):
                note(name, "end")
                playing = None
        try:
            out.write(chunk)
            out.flush()
        except BrokenPipeError:
            return
        # By the clock, not by a sleep per chunk: a microphone does not run slow
        # on a busy machine.
        sent += 1
        time.sleep(max(0.0, began + sent * SECONDS - time.monotonic()))


if __name__ == "__main__":
    main()
