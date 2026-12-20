#!/usr/bin/python3 -I
"""Runs the benchmark tasks N times each and prints a markdown table. See docs/BENCHMARK.md.

  python3 -I scripts/benchmark/run.py eval --binary .build/debug/Glide --runs 3 --yes-spend
  python3 -I scripts/benchmark/run.py live --runs 3

eval: Glide's own --eval cases, off-screen, real model calls (costs money, never touches the desktop).
live: prints each task for you to say or type into Glide, then reads the new rows from ~/.glide/metrics.jsonl.
"""
import argparse
import json
import os
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import summarize  # noqa: E402

EVAL_TIMEOUT = 300


def now_marker():
    """The current second in the format Glide writes to each row's `at`, so the two compare as strings."""
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def rows_since(path, since, seen):
    """Rows that began at or after `since` and are not in `seen`, which they are added to.

    Picked by time, not by line number: Glide trims the file to its newest rows, which moves every line.
    """
    try:
        with open(path, encoding="utf-8") as f:
            lines = [line for line in f.read().splitlines() if line.strip()]
    except FileNotFoundError:
        return []
    rows = []
    for line in lines:
        if line in seen:
            continue
        row = json.loads(line)
        if row.get("at", "") >= since:
            seen.add(line)
            rows.append(row)
    return rows


def run_eval(task, binary, model):
    with tempfile.TemporaryDirectory() as tmp:
        metrics = os.path.join(tmp, "metrics.jsonl")
        env = dict(os.environ, GLIDE_METRICS_FILE=metrics)
        try:
            done = subprocess.run([binary, "--eval", model, task["eval_case"]], env=env, capture_output=True,
                                  text=True, timeout=EVAL_TIMEOUT)
        except subprocess.TimeoutExpired:
            return None
        rows = rows_since(metrics, "", set())
        if not rows:
            return None
        row = max(rows, key=lambda r: r["turns"])
        row["passed"] = any(line.startswith("PASS") for line in done.stdout.splitlines())
        return row


def run_live(task, path, seen):
    since = now_marker()
    print(f"\n[{task['id']}] Say or type to Glide:  {task['live']}")
    input("Press Return here when Glide has finished (or given up)... ")
    rows = [r for r in rows_since(path, since, seen) if r["lane"] in ("model", "fast")]
    if not rows:
        print("  no metrics row found, run skipped")
        return None
    row = max(rows, key=lambda r: r["turns"])
    answer = input("  Did it do the task? [y/N] ").strip().lower()
    row["passed"] = answer == "y"
    return row


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("mode", choices=["eval", "live"])
    parser.add_argument("--runs", type=int, default=3)
    parser.add_argument("--binary", default=".build/debug/Glide")
    parser.add_argument("--model", default="opus")
    parser.add_argument("--only", help="run only the task with this id")
    parser.add_argument("--out", default="benchmark-results.jsonl")
    parser.add_argument("--yes-spend", action="store_true", help="confirm that eval mode makes real model calls")
    args = parser.parse_args()
    if args.mode == "eval" and not args.yes_spend:
        sys.exit("eval mode makes real model calls and costs money: add --yes-spend")
    with open(os.path.join(HERE, "tasks.json"), encoding="utf-8") as f:
        tasks = [t for t in json.load(f) if not args.only or t["id"] == args.only]
    live_file = os.path.expanduser("~/.glide/metrics.jsonl")
    seen = set()
    rows_since(live_file, "", seen)
    results = []
    for task in tasks:
        for n in range(args.runs):
            print(f"{task['id']} run {n + 1}/{args.runs}", flush=True)
            row = run_eval(task, args.binary, args.model) if args.mode == "eval" else run_live(task, live_file, seen)
            if row:
                results.append(dict(row, task=task["id"]))
    with open(args.out, "w", encoding="utf-8") as out:
        out.write("".join(json.dumps(r) + "\n" for r in results))
    print("\n" + summarize.table(summarize.summarize(results)))


if __name__ == "__main__":
    main()
