import json
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import run  # noqa: E402


def write(path, rows):
    with open(path, "w", encoding="utf-8") as f:
        f.write("".join(json.dumps(r) + "\n" for r in rows))


class RowsSinceTests(unittest.TestCase):
    def test_a_trim_between_runs_neither_skips_nor_repeats_rows(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = os.path.join(tmp, "metrics.jsonl")
            old = [dict(at="2026-12-20T09:00:00Z", lane="model", n=i) for i in range(1000)]
            write(path, old)
            seen = set()
            run.rows_since(path, "", seen)
            first = dict(at="2026-12-20T10:00:00Z", lane="model", n="first")
            # Glide appended one row and trimmed the file back to its newest 1000.
            write(path, old[1:] + [first])
            self.assertEqual(run.rows_since(path, "2026-12-20T10:00:00Z", seen), [first])
            second = dict(at="2026-12-20T10:00:00Z", lane="model", n="second")
            write(path, old[2:] + [first, second])
            self.assertEqual(run.rows_since(path, "2026-12-20T10:00:00Z", seen), [second])

    def test_rows_from_before_the_run_are_left_out(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = os.path.join(tmp, "metrics.jsonl")
            write(path, [dict(at="2026-12-20T09:59:59Z", lane="model"), dict(at="2026-12-20T10:00:01Z", lane="fast")])
            rows = run.rows_since(path, "2026-12-20T10:00:00Z", set())
            self.assertEqual([r["lane"] for r in rows], ["fast"])
            self.assertEqual(run.rows_since(os.path.join(tmp, "missing.jsonl"), "", set()), [])


if __name__ == "__main__":
    unittest.main()
