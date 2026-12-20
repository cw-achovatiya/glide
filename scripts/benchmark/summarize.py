#!/usr/bin/python3 -I
"""Prints a markdown table from metrics rows: python3 -I summarize.py results.jsonl"""
import json
import statistics
import sys

COLUMNS = ["task", "runs", "success", "first action s", "done s", "turns", "acts", "input tok", "cache-read tok", "output tok"]


def median(values):
    values = [v for v in values if v is not None]
    return statistics.median(values) if values else None


def summarize(rows):
    """rows: dicts with a `task` key plus the metrics fields. Returns one dict per task, plus an `all` row."""
    groups = {}
    for row in rows:
        groups.setdefault(row["task"], []).append(row)
    out = []
    for task, group in list(groups.items()) + [("all", list(rows))]:
        if not group:
            continue
        out.append({
            "task": task,
            "runs": len(group),
            "success": sum(r.get("passed", r["outcome"] == "finished") for r in group) / len(group),
            "first action s": median(r.get("firstActionSeconds") for r in group),
            "done s": median(r["doneSeconds"] for r in group),
            "turns": median(r["turns"] for r in group),
            "acts": median(r["acts"] for r in group),
            "input tok": median(r["input"] for r in group),
            "cache-read tok": median(r["cacheRead"] for r in group),
            "output tok": median(r["output"] for r in group),
        })
    return out


def cell(name, value):
    if value is None:
        return "-"
    if name == "success":
        return f"{round(value * 100)}%"
    if name == "task":
        return str(value)
    return f"{value:.1f}" if isinstance(value, float) and not float(value).is_integer() else str(int(value))


def table(summary):
    lines = ["| " + " | ".join(COLUMNS) + " |", "|" + "---|" * len(COLUMNS)]
    for row in summary:
        lines.append("| " + " | ".join(cell(c, row[c]) for c in COLUMNS) + " |")
    return "\n".join(lines)


def load(path):
    with open(path, encoding="utf-8") as f:
        return [json.loads(line) for line in f if line.strip()]


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: summarize.py results.jsonl")
    print(table(summarize(load(sys.argv[1]))))
