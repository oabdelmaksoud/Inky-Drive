# Benchmark Inky on iPhone

Use the [device verification procedure](VERIFICATION.md) to collect comparable runs. The Python tool summarizes recorded timings locally. It does not operate the phone or contact providers.

## Collect a matched set

1. Keep the device, OS, selected assistant, model, permissions, network and workload consistent between builds. Test each cloud model separately because the reports identify only the cloud route. Use harmless test data and check any provider charges before sharing.
2. Stop sharing after each run. Copy the appropriate JSON file from the development app’s data container to a private folder outside this checkout. Give each session a unique filename. ChatGPT writes `Library/Application Support/Glide/last-run.json` and archives previous runs as `session-*.json`. Muse, Apple and cloud write `Library/Application Support/Muse/last-voice.json`, replacing it on the next run.
3. Keep one copy per session and only session JSON in each directory. Use separate directories for baseline and candidate. No report uniquely identifies every run, so the script counts each file once.
4. Record each task’s observed final state separately. Count each request once, including failures, timeouts and retries. Mark it passed only if the expected result appeared without corrective instructions. A connection recovery is acceptable when the task still completes correctly.

For example, run 20 harmless scenarios five times each. Vary the starting app, idle period, scroll direction and Calculator digits. Include an interruption, screen sharing after a long pause and network transitions as separate matched runs. Verify that stopped tasks stay stopped. Use a sandbox or mock destination for sensitive-action checks. Never perform live purchases, send real messages or delete user data to exercise the benchmark.

## Compare sessions

With Python 3 and the standard library, run from the repository root.

```sh
python3 Scripts/test-inky-benchmark.py
python3 Scripts/inky-benchmark.py ~/inky-tests/candidate
python3 Scripts/inky-benchmark.py ~/inky-tests/candidate \
  --baseline ~/inky-tests/baseline \
  --outcomes ~/inky-tests/observed.json --require-trials 100
```

Each report argument accepts one file or a folder. The optional manual outcome file has this shape. The numbers are illustrative.

```json
{"passed": 96, "failed": 4, "duplicateSensitiveActions": 0}
```

Leave out `--outcomes` when no observer verified task completion. The result then shows `manualOutcomes` as null. The tool cannot validate that submitted counts match the selected sessions.

## Read the result

- The tool pools individual speech-to-command and speech-to-playback samples. For ChatGPT it also counts `screenMs` only on accepted actions with a recorded screen delay. Each p95 is the nearest-rank 95th percentile in milliseconds. Small samples can produce a p95 equal to the largest observation.
- ChatGPT action history and speech timings have bounded buffers. The `omitted` counter indicates older action records have rolled off. A missing latency field means no recorded samples.
- Muse timing buckets provide counts, totals and maxima. The script converts their seconds to milliseconds and combines both touch-loss categories. Gaps that last until a session ends are included. Missing optional counters may reflect an older build or no recorded event.
- Accepted actions, commands and Island delivery requests cannot establish task success or visible reply placement. Check the screen manually. Temperature, energy usage and memory consumption require separate device profiling.
- Regression warnings compare event counts per session. They flag increases in failed steps, stalls, losses and similar events, missing latency series, or p95 and maximum values rising by both more than 20% and more than 100 ms. These are screening thresholds for matched workloads. Review sample counts and repeat noisy runs.
- Exit code 0 means no configured warnings fired. Code 1 indicates a regression warning, an unfinished session, a reported duplicate sensitive action, or an unmet trial gate. The trial gate requires at least the specified number of observed tasks and at least 95% success. Code 2 indicates incompatible or invalid inputs.

Keep diagnostics, private task details and screen captures off GitHub. Share only reviewed aggregates.
