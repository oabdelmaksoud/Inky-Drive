#!/usr/bin/env python3
"""Local, aggregate-only comparison of Inky session diagnostics."""
import argparse
import json
import math
from collections import Counter, defaultdict
from pathlib import Path


def number(value, integer=True):
    if type(value) not in ((int,) if integer else (int, float)) or not math.isfinite(value) or value < 0:
        raise ValueError
    return value


def read(path):
    data = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(data, dict):
        raise ValueError
    return data


def summarize(path):
    paths = sorted(path.glob("*.json")) if path.is_dir() else [path]
    if not paths:
        raise ValueError
    counts, samples, maxima = Counter(), defaultdict(list), Counter()
    assistants = set()
    for file in paths:
        report = read(file)
        if "actions" in report:
            assistants.add("chatGPT")
            if not isinstance(report["actions"], list):
                raise ValueError
            for key in ("durationMs", "sharingMs", "accepted", "declined", "omitted", "stalls", "interruptions"):
                counts[key] += number(report[key])
            perf = report.get("performance", {})
            if not isinstance(perf, dict):
                raise ValueError
            for key in ("navigationTimeouts", "sharedPNGConsumed", "stallMs"):
                if key in perf:
                    counts[key] += number(perf[key])
            if "longestStallMs" in perf:
                maxima["longestStallMs"] = max(maxima["longestStallMs"], number(perf["longestStallMs"]))
            for action in report["actions"]:
                if not isinstance(action, dict):
                    raise ValueError
                if action["result"] == "accepted" and "screenMs" in action:
                    samples["screenMs"].append(number(action["screenMs"]))
            counts["unfinished"] += int(not report.get("end"))
            counts["connectionEnds"] += int(report.get("end") in ("connectionFailed", "phoneDisconnected", "channelClosed"))
        else:
            if report["assistant"] not in ("apple", "muse", "cloud"):
                raise ValueError
            assistants.add(report["assistant"])
            for key in ("commands", "replies", "islandReplies", "sharingLost", "phoneLost", "touchLost"):
                counts[key] += number(report[key])
            counts["unfinished"] += int(not report.get("sessionEnd"))
            times = report["times"]
            if not isinstance(times, dict):
                raise ValueError
            for label, key in (("phone reconnected", "reconnect"),
                               ("phone recovery failed", "recoveryFailure"),
                               ("touch off, last picture late", "touchGap"),
                               ("touch off, last picture recent", "touchGap"),
                               ("between pictures", "pictureGap"),
                               ("verified screen", "screenVerification"),
                               ("screen unavailable after action", "unavailableScreen")):
                if label in times:
                    step = times[label]
                    counts[key] += number(step["count"])
                    counts[key + "TotalMs"] += round(1000 * number(step["total"], False))
                    longest = key + "LongestMs"
                    maxima[longest] = max(maxima[longest], round(1000 * number(step["longest"], False)))
            for name, step in times.items():
                if name.startswith("step failed "):
                    counts["failedSteps"] += number(step["count"])
                elif name.startswith("settling failed after "):
                    counts["unsettledSteps"] += number(step["count"])
        for field in ("speechToCommandMs", "speechToPlaybackMs"):
            values = report.get(field, [])
            if not isinstance(values, list):
                raise ValueError
            samples[field].extend(number(value) for value in values)
    if len(assistants) != 1:
        raise ValueError
    latency = {}
    for name, values in samples.items():
        if values:
            values.sort()
            latency[name] = {"samples": len(values), "p95": values[math.ceil(0.95 * len(values)) - 1]}
    return {"assistant": assistants.pop(), "sessions": len(paths), "counters": dict(counts),
            "maxima": dict(maxima), "latency": latency}


def compare(current, previous):
    if current["assistant"] != previous["assistant"]:
        raise ValueError
    warnings = []
    for key, old in previous["latency"].items():
        new = current["latency"].get(key)
        if not new:
            warnings.append("Missing samples for " + key)
        elif new["p95"] > max(old["p95"] * 1.2, old["p95"] + 100):
            warnings.append("Higher p95 for " + key)
    for key, old in previous["maxima"].items():
        if current["maxima"].get(key, 0) > max(old * 1.2, old + 100):
            warnings.append("Higher maximum for " + key)
    for key in ("declined", "stalls", "interruptions", "navigationTimeouts", "connectionEnds",
                "phoneLost", "sharingLost", "touchLost", "recoveryFailure", "failedSteps",
                "unsettledSteps", "unavailableScreen"):
        if current["counters"].get(key, 0) / current["sessions"] > previous["counters"].get(key, 0) / previous["sessions"]:
            warnings.append("More events per session for " + key)
    return warnings


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("reports", type=Path, help="One report or a directory containing only report JSON files")
    parser.add_argument("--baseline", type=Path, help="Matched prior report or directory")
    parser.add_argument("--outcomes", type=Path, help="Separate, manually verified task counts")
    parser.add_argument("--require-trials", type=int, default=0, help="Minimum observed tasks, with at least 95%% success")
    args = parser.parse_args()
    try:
        current = summarize(args.reports)
        warnings = []
        result = {"current": current, "manualOutcomes": None, "warnings": warnings}
        if args.baseline:
            baseline = summarize(args.baseline)
            result["baseline"] = baseline
            warnings.extend(compare(current, baseline))
            if baseline["counters"]["unfinished"]:
                warnings.append("Baseline contains unfinished sessions")
        if current["counters"]["unfinished"]:
            warnings.append("Current reports contain unfinished sessions")
        if args.require_trials < 0:
            raise ValueError
        if args.outcomes:
            data = read(args.outcomes)
            passed, failed = number(data["passed"]), number(data["failed"])
            duplicates = number(data["duplicateSensitiveActions"])
            trials = passed + failed
            if not trials:
                raise ValueError
            result["manualOutcomes"] = {"trials": trials, "passed": passed, "failed": failed,
                                        "successPercent": round(100 * passed / trials, 2),
                                        "duplicateSensitiveActions": duplicates}
            if duplicates:
                warnings.append("Duplicate sensitive actions observed")
            if args.require_trials and (trials < args.require_trials or 100 * passed < 95 * trials):
                warnings.append("Task count or success rate below target")
        elif args.require_trials:
            warnings.append("Manual outcomes required")
        print(json.dumps(result, indent=2, sort_keys=True))
        return int(bool(warnings))
    except (OSError, ValueError, TypeError, KeyError, OverflowError):
        parser.error("Check report files, matching assistants and nonnegative outcome counts. See docs/BENCHMARK.md.")


if __name__ == "__main__":
    raise SystemExit(main())
