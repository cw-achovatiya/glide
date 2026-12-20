# Benchmark

Glide records one metrics row per request, on this Mac only, with no words and no screen content. A small harness runs ten fixed, harmless tasks several times and prints medians. No numbers are published here: fill in the table below from your own runs.

## What is logged

`~/.glide/metrics.jsonl`, one JSON line per request. The newest 1000 rows are kept (the file is trimmed once it passes 512 KB). "Delete activity" in Settings removes it with the journal. Nothing is sent anywhere.

| Field | Definition |
|---|---|
| `lane` | `model` (selected model), `fast` (helper session on the fast model). `native` and `early` rows can be written with `MetricsBuilder.local` by the code that answers without a model; nothing calls it yet. |
| `outcome` | `finished`, `failed`, or `cancelled` (stopped by the user or the session was replaced). |
| `firstActionSeconds` | From the request being handed to the agent (end of speech, or typed submit; before the screenshot is taken) to the first `act` tool call arriving from the model. Empty when the task never acted. It is the model's decision time, not when the click landed. |
| `doneSeconds` | Same start, until the task ended. |
| `turns` | Distinct model replies in the task. |
| `acts` | `act` tool calls. |
| `input`, `cacheWrite`, `cacheRead`, `output` | Tokens summed over the task from the model's result events. |
| `inputPerTurn` | Prompt size (fresh plus cached input) of each turn, first 60 turns. A rising list shows context growth inside one task. |

Rows from earlier requests in the same session show growth across tasks: compare `inputPerTurn[0]` over consecutive rows.

## Run it

Both modes need a build with the metrics code (`swift build`, or `./build.sh`).

**eval mode** runs Glide's own `--eval` cases against an off-screen web page. It makes real model calls (costs money) and never touches your desktop:

```
python3 -I scripts/benchmark/run.py eval --binary .build/debug/Glide --runs 3 --yes-spend
```

Each task maps to an existing eval case in `scripts/benchmark/tasks.json` (`eval_case`). Each run gets its own metrics file through `GLIDE_METRICS_FILE`. Success is the eval's own PASS or FAIL check.

**live mode** drives the real app. It prints each task; you say or type it to Glide, press Return in the terminal when Glide is done, and answer whether it did the task. It reads new rows from `~/.glide/metrics.jsonl`. The tasks only open apps, read, scroll, type into a new note, or change the volume. Nothing sends, deletes or pays.

```
python3 -I scripts/benchmark/run.py live --runs 3
```

Options: `--only calc` runs one task, `--model sonnet` picks the eval model, `--out file.jsonl` keeps the raw rows. The last lines print the markdown table: medians of first action, done, turns, acts and tokens per task, success rate, and an `all` row.

Summariser alone: `python3 -I scripts/benchmark/summarize.py benchmark-results.jsonl`. Its test: `python3 -I scripts/benchmark/test_summarize.py`.

## Results (fill in from your own runs)

Date, Glide version, model, provider, runs per task:

| task | runs | success | first action s | done s | turns | acts | input tok | cache-read tok | output tok |
|---|---|---|---|---|---|---|---|---|---|
| calc | | | | | | | | | |
| dictionary | | | | | | | | | |
| website | | | | | | | | | |
| scroll | | | | | | | | | |
| notes-type | | | | | | | | | |
| volume | | | | | | | | | |
| minimise | | | | | | | | | |
| read-mail | | | | | | | | | |
| second-tab | | | | | | | | | |
| downloads | | | | | | | | | |
| all | | | | | | | | | |

Eval-mode numbers measure the web-page equivalents, not the desktop apps named in the live list, so keep the two tables apart.
