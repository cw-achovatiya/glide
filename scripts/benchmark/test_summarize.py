import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import summarize  # noqa: E402


def row(task, done, first=1.0, outcome="finished", turns=2, **extra):
    return dict(task=task, outcome=outcome, firstActionSeconds=first, doneSeconds=done, turns=turns, acts=1,
                input=10, cacheRead=100, cacheWrite=0, output=20, **extra)


class SummarizeTests(unittest.TestCase):
    def test_median_and_success_per_task(self):
        out = summarize.summarize([row("a", 3), row("a", 9), row("a", 5, outcome="failed"), row("b", 1)])
        a = next(r for r in out if r["task"] == "a")
        self.assertEqual(a["done s"], 5)
        self.assertAlmostEqual(a["success"], 2 / 3)
        self.assertEqual(out[-1]["task"], "all")
        self.assertEqual(out[-1]["runs"], 4)

    def test_missing_first_action_is_skipped_and_shown_as_dash(self):
        out = summarize.summarize([row("a", 3, first=None)])
        self.assertIsNone(out[0]["first action s"])
        self.assertIn("| - |", summarize.table(out))

    def test_passed_flag_beats_outcome(self):
        out = summarize.summarize([row("a", 3, passed=False), row("a", 4, passed=True)])
        self.assertEqual(out[0]["success"], 0.5)


if __name__ == "__main__":
    unittest.main()
