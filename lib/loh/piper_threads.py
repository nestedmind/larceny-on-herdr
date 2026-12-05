"""piper, held to a few threads: piper_threads.py <threads> <piper's arguments>.

`loh speak` runs piper through this, with piper's own Python. ONNX Runtime
starts a thread for every CPU and each one spins while it waits for work: a
600-character reply cost 43 CPU-seconds on 16 threads. With two threads it
cost 4, and its first audio came no later, so a voice no longer takes the
machine from everything else for the seconds it is being made.
"""

import os
import sys

threads = sys.argv.pop(1)
if not threads.isdigit() or int(threads) < 1:
    sys.exit("piper_threads.py: the thread count must be a whole number above zero, got: %s" % threads)
# The maths libraries read these when they are first imported.
os.environ["OMP_NUM_THREADS"] = threads
os.environ["OPENBLAS_NUM_THREADS"] = threads

import onnxruntime  # noqa: E402

_session = onnxruntime.InferenceSession


def session(*args, **kwargs):
    """An InferenceSession with the thread count set, whatever options piper gave.

    The options are InferenceSession's second argument, by position or as
    `sess_options`.
    """
    by_position = len(args) > 1
    options = (args[1] if by_position else kwargs.get("sess_options")) or onnxruntime.SessionOptions()
    options.intra_op_num_threads = int(threads)
    options.inter_op_num_threads = 1
    if by_position:
        args = (args[0], options) + args[2:]
    else:
        kwargs["sess_options"] = options
    return _session(*args, **kwargs)


onnxruntime.InferenceSession = session

from piper.__main__ import main  # noqa: E402

sys.exit(main())
