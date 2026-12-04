"""Raw 16-bit mono audio on stdin, at argv[1] samples a second, to 16 kHz on
stdout (the listener's rate), by straight lines between samples. With argv[2],
no more than that many seconds of it."""

import array
import sys


def main():
    rate = int(sys.argv[1])
    data = sys.stdin.buffer.read()
    src = array.array("h", data[: len(data) // 2 * 2])
    n = int(len(src) * 16000 / rate)
    if len(sys.argv) > 2:
        n = min(n, int(float(sys.argv[2]) * 16000))
    out = array.array("h", bytes(2 * n))
    step, last = rate / 16000, len(src) - 1
    for i in range(n):
        x = i * step
        j = int(x)
        a = src[j]
        b = src[j + 1] if j < last else a
        out[i] = int(a + (b - a) * (x - j))
    sys.stdout.buffer.write(out.tobytes())


if __name__ == "__main__":
    main()
