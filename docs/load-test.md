# The load test

`loh loadtest` loads the machine the way a busy afternoon does and reports what that did to the work that has deadlines. Run it before and after a change to the listener, the voice, how coders are started or the office's render, and attach both reports to the pull request.

## What it runs

It takes about two minutes. From the workspace folder:

```
loh loadtest
```

1. A listener of its own, in a scratch workspace. Its microphone is a stand-in that plays piper voices, its speakers make no sound, and its one agent, amy, is a stand-in that takes whatever is sent. No real agent hears anything, and the workspace you run it from is only read.
2. Two stand-ins for test suites, of eight processes each, that only use the CPU. `--suites` and `--workers` change that.
3. A probe of the office's render every 2 seconds: `herdr-app check` on a copy of the office with a crew of 11 and a chat of 40 turns open, in a scope beside herdr-app's own. It gives the milliseconds one render took in herdr's engine, or says that herdr cut the render off.
4. "Amy, is the build green?" into the microphone.
5. A reply, read aloud by `loh speak`.
6. A minute of other people talking while that conversation is open (`--talk <seconds>`).
7. "Thanks, bye."

## The report

Each line that has a target says `met` or `MISSED` under it. The command exits 1 when a target was missed or could not be measured.

| Line | Where it comes from | Target |
|---|---|---|
| Office render (probe) | the probe's runs | none cut off, 99th under 50 ms |
| Office render (open office) | the open office's count of its own renders, which it hands to `loh office-ping --renders`; `not measured` when no office was open | the same |
| Spoken message | the listener's `timing ms` line: from the end of speech to the send | within 1.5 s |
| Listener | its `transcribed`, `behind` and `caught up` lines | under 1 s behind the microphone, no more than 10 s on one frame |
| Closing word, Other speech sent | the listener's log | none yet |
| CPU pressure | the share of the time something waited for a CPU: the machine, the cgroup the suites ran in, and herdr-app's | herdr-app under 5% |
| Memory pressure | the same for memory | under 1% on the machine |
| Memory, CPU clock | `/proc/meminfo`, `pswpin` in `/proc/vmstat`, the mean of the cores' clocks and the hottest sensor | none |

The message is a short one, which the listener ends after 1 s of quiet, so 1.5 s leaves it half a second. A message of more than about 2 s of speech waits for the whole pause that ends a message (3 s unless `loh wake-word pause` changed it), so for those the target cannot be 1.5 s from the end of speech.

`--keep <folder>` keeps the run's logs and counts (no audio), and `loh loadtest report <folder>` prints its report again.

## Baseline, 4 December 2026

Commit 131a57e with this test added, on the 16-thread laptop, balanced profile, on mains power. Two runs gave the same result; this is the second.

```
Load test: 2 suites of 8 workers, 60 s of background talk, 116 s in all
Power profile: balanced. Load average: 4.72 before, 22.96 after
CPU clock: 2327 MHz before the load, 1364 MHz at its end. Hottest sensor: 77 °C at its end

Office render (probe, 34 runs): median 0 ms, 99th 0 ms, longest 0 ms, cut off 34
  target: none cut off, 99th under 50 ms: MISSED
Office render (open office): not measured (no open office reported its renders during the run)
Spoken message: not sent
Listener: at most 106.70 s behind, at most 106.70 s on one frame
  target: under 1 s behind, no more than 10 s on one frame: MISSED
Closing word: the conversation was still open 15 s after it
Other speech sent: none
CPU pressure: 43.2% of the time on the machine, 35.1% for the crew, 15.3% for herdr-app
  target: herdr-app under 5%: MISSED
Memory pressure: 0.0% of the time on the machine, 0.0% for the crew, 0.0% for herdr-app
  target: under 1% on the machine: met
Memory: 15.3 GiB available, 2.3 of 8.0 GiB of swap used, 98 pages swapped in

Targets missed: office render (probe), spoken message, listener, cpu pressure
```

What it shows:

- **Render.** Every render of the probe was cut off. With no load the same probe took 13 to 17 ms.
- **Listener.** It was held on one frame from the moment the message was said until the run ended, 107 s later, and transcribed nothing. This is the afternoon's stall: a listener that uses the CPU and logs nothing. The message was never sent and the closing word was never heard. Without the suites the same message was transcribed in 0.7 s and sent 1.1 s after the end of speech, and 20 s of other people's talk was transcribed in 2.8 s, which put the listener 2.1 s behind.
- **Clock speed.** The cores slow down as more of them work, in this profile and at this temperature (77 to 79 °C):

| Busy processes | Clock of the cores | Probe render, 5 runs |
|---|---|---|
| 0 | 2.3 to 3.7 GHz | 13 to 17 ms |
| 4 | 1.3 to 2.0 GHz | 29, 31 and 39 ms; 2 cut off |
| 8 | 1.2 to 1.6 GHz | all cut off |
| 16 | 0.8 to 1.6 GHz | all cut off |

So the render is put over its limit by slower cores more than by waiting for one: herdr-app waited for a CPU 15% of the time in the run above.
