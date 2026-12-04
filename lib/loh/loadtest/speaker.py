"""The speakers of `loh loadtest`, in place of pw-play: takes raw 16-bit mono
audio on stdin at the speed it would be played (argv[1] samples a second) and
makes no sound."""

import sys
import time


def main():
    rate = int(sys.argv[1])
    began, taken = time.monotonic(), 0
    while True:
        chunk = sys.stdin.buffer.read(4096)
        if not chunk:
            return
        taken += len(chunk)
        time.sleep(max(0.0, began + taken / 2 / rate - time.monotonic()))


if __name__ == "__main__":
    main()
