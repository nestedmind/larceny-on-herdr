# The load plan: what was done, and what it gave

One laptop runs the crew, the office, the voices and Matt's own work. On 4 December 2026 test suites took the CPU from everything else: the office's render was cut off 30 times in 32, a spoken message was never sent, and the listener fell 107 s behind. The load plan (#231) is what was done about it. This page says what is in place, what the targets are, how to measure them, and where they stand.

## What is in place

| Piece | What it does | Where |
|---|---|---|
| Batch class | Coders and the reviewer, with every test and build they start, run in `loh_batch.slice`: 200% of CPU together, 100% for each coder, the whole 200% for the reviewer. | README, "Resource classes"; `class_argv` in `lib/loh/common.sh` |
| Voice class | piper and the listener's transcriber run in `loh_voice.slice`: 400% together. | the same |
| piper on two threads | ONNX Runtime starts a thread for each CPU; the wrapper holds it to two. | `lib/loh/piper_threads.py` |
| A listener that cannot be frozen | Transcribing is done by a worker the listener can end. Every transcription has a deadline. | `lib/loh/wake_word.py`, `lib/loh/wake_worker.py` |
| A heartbeat | A listener that is stuck or dead counts as down, and `loh watch` starts another. | `wake_running` in `lib/loh/common.sh` |
| The load test | `loh loadtest` loads the machine for about 100 s and reports against the targets. | [load-test.md](load-test.md) |

All the caps can be set from the environment (`LOH_BATCH_QUOTA`, `LOH_BATCH_SCOPE_QUOTA`, `LOH_BATCH_REVIEWER_QUOTA`, `LOH_VOICE_QUOTA`, `LOH_VOICE_THREADS`). `LOH_CLASSES=off` starts everything where it is.

## The targets

| What | Target |
|---|---|
| Office render beside a load, in the probe and in the open office | none cut off, 99th under 50 ms |
| Office render on an idle machine | 99th under 25 ms. Not measured here: `loh loadtest` only measures beside a load |
| Spoken message | sent within 1.5 s of the end of speech |
| Listener | under 1 s behind the microphone, no more than 10 s on one frame |
| CPU pressure | herdr-app under 5% of the time |
| Memory pressure | under 1% of the time on the machine |

## How to measure

```
loh loadtest                 # about 100 s; exit 0 when every target is met
loh loadtest --keep <dir>    # keep the run's logs
loh loadtest report <dir>    # the report of a kept run again
```

Run it from the workspace, with the office open if its own renders are to be counted. It needs `Xvfb` for the render probe, which is never run on the desktop. Its two suites are capped as a coder's work is, in scopes of their own, and together they take the whole of the batch class's allowance. Its transcriber and its voice run in the voice class, which they share with the live listener, and its probe runs beside herdr-app. So a run is felt by the whole machine for its 100 s, the live listener included. [load-test.md](load-test.md) has the scenario and every line of the report.

**A change to `lib/loh/wake_word.py`, `wake_engine.py`, `wake_worker.py`, `speak.sh`, `spawn.sh` or the office's render path (`office/crew-office/`) attaches a `loh loadtest` report to its PR, from before the change and after it.** One run each is the least; three each when the change is meant to move a figure, because the runs differ by more than most changes do. Do not run it while Matt is in a voice conversation.

## Where the targets stand

Four runs on the merged result (fa05b61) on 5 December 2026, balanced profile, mains, 64 °C, two suites of eight workers under the 200% cap. Run 4 used the probe on its own display.

| | Run 1 | Run 2 | Run 3 | Run 4 | Target | |
|---|---|---|---|---|---|---|
| Probe renders cut off | 0 of 38 | 0 of 36 | 0 of 36 | 0 of 36 | none | met |
| Probe, 99th | 44 ms | 52 ms | 36 ms | 38 ms | under 50 ms | met in 3 of 4 |
| Open office, cut off | 1 of 168 | 0 of 128 | 0 of 152 | 0 of 120 | none | met in 3 of 4 |
| Open office, 99th | 61 ms | 57 ms | 57 ms | 53 ms | under 50 ms | **missed** |
| Spoken message | 1.83 s | 1.70 s | 1.77 s | 1.80 s | 1.5 s | **missed** |
| Listener behind, at most | 15.7 s | 9.9 s | 6.9 s | 10.7 s | under 1 s | **missed** |
| Listener on one frame, at most | 16.5 s | 10.2 s | 10.6 s | 10.9 s | 10 s | **missed** |
| "bye" closed the conversation | still open at 15 s | after 7 s | after 7 s | after 8 s | none set | |
| CPU pressure for herdr-app | 0.4% | 0.3% | 0.4% | 0.3% | under 5% | met |
| Memory pressure | 0.0% | 0.0% | 0.0% | 0.0% | under 1% | met |

Before the plan, with no cap: 30 of 32 probe renders cut off, the message never sent, the listener 107 s behind.

Matt's live listener was on during these runs and shares the voice class's 400% with the scenario's transcriber and voice. It used about 10 s of CPU in 44 minutes, so its part in the figures is small, but they are not those of a machine with nothing else in the class.

### The caps: what was tried, and what stays

The final values are the ones already in place: the batch class at 200%, each coder's scope at 100%, the reviewer's at 200%, the voice class at 400%, piper on 2 threads.

| Batch cap | Runs | Probe cut off | Probe 99th | Open office 99th | Spoken message | Listener behind, at most |
|---|---|---|---|---|---|---|
| no suites at all (4 Dec) | 2 | 2, 1 of 37 | 37, 53 ms | not counted | 1.08, 1.18 s | 6.5, 6.6 s |
| 100% (5 Dec, this result) | 3 | 0, 0, 0 | 36, 36, 34 ms | 48, 49, 48 ms | 1.92, 2.02, 1.86 s | 6.4, 11.3, 6.7 s |
| 200% (5 Dec, this result) | 4 | 0, 0, 0, 0 | 44, 52, 36, 38 ms | 61, 57, 57, 53 ms | 1.83, 1.70, 1.77, 1.80 s | 15.7, 9.9, 6.9, 10.7 s |
| 200% (4 Dec, before T3 and T4) | 3 | 1, 2, 4 of 38 | 51, 40, 47 ms | not counted | 1.44, 1.39, 1.46 s | 11.1, 11.5, 11.1 s |
| 300% (4 Dec) | 3 | 3, 1, 3 | 44, 43, 44 ms | not counted | 1.92, 1.60, 1.50 s | 12.5, 11.9, 16.4 s |
| 400% (4 Dec) | 3 | 5, 1, 1 | 43, 52, 50 ms | not counted | 1.66, 1.74, 1.76 s | 16.7, 11.7, 11.7 s |

- **Raising the batch cap** makes the message slower and gains nothing else, as the 4 December rows show.
- **Halving it to 100%** was tried on this result, three runs. It brings the open office's 99th just under the target (48 to 49 ms, with one render cut off in one run) and the probe's 99th to 34 to 36 ms. It does not make the spoken message quicker (1.86 to 2.02 s) and does not fix the listener (6.4 to 11.3 s behind). It halves what every coder and the reviewer may use, for 5 to 10 ms at the edge of one target, so the cap stays at 200%. It is there for Matt to choose: `LOH_BATCH_QUOTA=100%`.
- **The voice cap** was not varied. The transcriber uses four threads, which is the 400%; a lower cap can only slow the transcriptions that two of the three misses consist of, and a higher one changes nothing for it.

### What is missed

Missed in every run at the caps in place:

- **The open office's 99th render, 53 to 61 ms.** The probe, which is the same office code with one picture for the floor and nobody walking, renders in 36 to 52 ms at the 99th beside the same load. Its median is 20 to 24 ms now (it was 50 ms on 4 December with no batch load at all, before #239), and it is the slowest renders in a hundred that are over. Most of that time is the office's own drawing; the batch cap moves it by 5 to 10 ms (the table above).
- **The spoken message, 1.7 to 1.8 s.** A short message ends after 1 s of quiet, and its words are written in that second. Writing 2 s of audio took 1.35 to 1.5 s in these runs, on four threads beside the voice and the suites, so the send comes after the 1.5 s. It was 1.1 s with no suites, and 1.4 s at this same cap on 4 December. I cannot say why it is 0.3 to 0.4 s slower now at the same cap: the transcription itself took about 1.0 to 1.1 s then. What changed between is T3 and T4 (the transcriber is a process of its own, in the voice class, beside a piper held to two threads) and the day's state of the machine, and these runs do not tell those apart. A lower batch cap does not bring it back.
- **The listener, 7 to 16 s behind.** All of it is one wait. The scenario has 60 s of unbroken talk; its words take 10 to 16 s to write, and the listener waits for them before it takes the next frame. A "stop" or "bye" said in or just after such a stretch waits that long. The listener can no longer be frozen by it, and it catches up within a second after, but it is not within 1 s of the microphone. Ordinary messages, which end in a pause, do not wait this way. It was 6.5 s behind with no suites at all, so no batch cap fixes it.

Missed in one run of four, so that "three runs out of three" does not hold for them either:

- **The probe's 99th, 52 ms in run 2** (36 to 44 ms in the others). With about 36 renders in a run the 99th is the slowest one, so this is one render of 146 that took 2 ms too long. On 4 December, with no suites at all, one run of two had 53 ms. It is at the edge of the target with or without batch work.
- **One open-office render cut off, in run 1** (of 568 in the four runs). With no suites at all, one or two probe renders of 37 were cut off on 4 December, so a single one is within what the machine does unloaded. The open office has not been counted on a quiet machine, so I have no baseline of its own for it.

### What Matt should decide

1. **The listener.** Either accept the wait after long unbroken talk, or have the decision logic rewritten so that a message's words are not waited for (later frames are heard while earlier words are written). That is a second rewrite of `Listener`, with every test that relies on decisions being made in order. A cheaper step that takes most of the wait away: stop writing all 60 s of speech nobody addressed to anyone. In a conversation, talk that goes on for a minute without a pause is cut and written whole; cutting it at 15 or 20 s should bound the wait at about 3 to 5 s, going by the 10 to 16 s that 60 s takes; that is an estimate, not a measurement.
2. **The open office's render.** #239 brought its median down and is closed. Its 99th beside a load is still 53 to 61 ms. If that is to be under 50 ms it needs an issue of its own, in the office's code; or the batch cap at 100% (`LOH_BATCH_QUOTA=100%`), which got it to 48 to 49 ms at the price of halving the coders and the reviewer.
3. **The spoken message.** 1.5 s was not reached beside two suites at any cap tried on this result. Either the target becomes 2 s under load, or the short message's words are written by the quicker model first, or someone finds the 0.3 to 0.4 s it has lost since 4 December (above).

## The earlier patches

| Patch | Fate | Why |
|---|---|---|
| The listener at `nice 10` | removed (#241) | `nice` orders only the processes within one cgroup. herdr-app, whose render it was meant to protect, is in another, and the transcriber now has a cgroup of its own, the voice class, whose cap does that job. |
| "Run your tests under `nice`", told to coders by hand | not needed | The same. It was never in the repo; the coder's whole scope is capped now (#240). |
| `renice` by hand on a busy afternoon | not needed | The same. It was never in the repo either. |
| Whisper on 4 threads | kept | It is what the voice class's 400% is sized for, and it leaves the other threads to the render. |
| The encoder's window fitted to the audio | kept | It makes a short look several times quicker and lighter than the full 30 s window. The deadlines assume it. |
| The office's ping every 0.8 s while a voice plays | kept | A ping takes about 30 ms, and the speaking mark has to come and go with a short reply. |
| The office's path and mark caches | kept | They are bounded (2000 paths, 32 mark backgrounds, cleared when full) and save the redraws that the render target is about. |

## Not done

- No run in the power-saver profile, and no reading of the open office on a quiet machine, so the idle render target (99th under 25 ms) is not measured. Matt left both out.
- The voice cap was not varied, and the batch cap was tried at 100% only, beside the 200% in place and the 300% and 400% of 4 December.
- T5 of the plan (#236, the conversation's rules) is on hold.
- A restart of the listener erases its log, and a listener that is ended writes no last line (#247).
