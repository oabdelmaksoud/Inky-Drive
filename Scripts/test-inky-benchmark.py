import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


class BenchmarkTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.glide = dict(actions=[dict(result="accepted", screenMs=580), dict(result="processed", screenMs=5500)],
                          durationMs=8000, sharingMs=7100, declined=0, accepted=1, omitted=0, stalls=1,
                          interruptions=0, performance=dict(longestStallMs=550, stallMs=550),
                          speechToCommandMs=list(range(1, 21)), end="stopped")
        self.muse = dict(assistant="muse", commands=3, replies=1, islandReplies=1, sharingLost=0, phoneLost=0,
                         touchLost=2, sessionEnd="userStop", times={
                             "touch off, last picture recent": dict(count=1, total=0.3, longest=0.3),
                             "touch off, last picture late": dict(count=1, total=0.82, longest=0.82),
                             "step failed tap": dict(count=1, total=1, longest=1),
                             "private label": dict(count=1, total=0, longest=0)})

    def save(self, name, value):
        path = self.root / name
        path.write_text(json.dumps(value))
        return path

    def check(self, *args, code=0):
        result = subprocess.run([sys.executable, Path(__file__).with_name("inky-benchmark.py"), *args],
                                text=True, capture_output=True)
        self.assertEqual(result.returncode, code, result.stdout + result.stderr)
        self.assertNotIn("private label", result.stdout + result.stderr)
        if result.stdout:
            return json.loads(result.stdout)

    def test_glide_scopes_screen_delay_and_keeps_outcomes_unknown(self):
        summary = self.check(self.save("last-run.json", self.glide))
        self.assertIsNone(summary["manualOutcomes"])
        self.assertEqual(summary["current"]["latency"]["screenMs"], {"p95": 580, "samples": 1})
        self.assertEqual(summary["current"]["latency"]["speechToCommandMs"]["p95"], 19)

    def test_muse_merges_seconds_without_inventing_percentiles(self):
        self.save("one.json", self.muse)
        self.save("two.json", self.muse)
        current = self.check(self.root)["current"]
        self.assertEqual(current["maxima"]["touchGapLongestMs"], 820)
        self.assertEqual(current["counters"]["touchGapTotalMs"], 2240)
        self.assertEqual(current["counters"]["failedSteps"], 2)
        self.assertEqual(current["latency"], {})

    def test_regressions(self):
        old = self.save("old.json", self.glide)
        new = self.save("new.json", dict(self.glide, speechToCommandMs=[250], stalls=2))
        result = self.check(new, "--baseline", old, code=1)
        self.assertEqual(len(result["warnings"]), 2)

    def test_manual_gate(self):
        current = self.save("run.json", self.muse)
        args = (current, "--require-trials", "100")
        self.check(*args, code=1)
        for passed, failed, duplicates, code in [(95, 5, 0, 0), (94, 6, 0, 1), (99, 0, 0, 1), (100, 0, 1, 1)]:
            outcomes = self.save("observed.json", dict(passed=passed, failed=failed, duplicateSensitiveActions=duplicates))
            self.check(*args, "--outcomes", outcomes, code=code)

    def test_reject_mixed_malformed_or_unfinished_reports(self):
        self.check(self.root, code=2)
        self.save("glide.json", self.glide)
        muse = self.save("muse.json", self.muse)
        self.check(self.root, code=2)
        self.check(self.save("bad.json", dict(self.glide, stalls=True)), code=2)
        self.check(self.save("bad.json", dict(self.glide, end=None)), code=1)
        self.check(muse, "--baseline", self.root / "glide.json", code=2)


if __name__ == "__main__":
    unittest.main()
