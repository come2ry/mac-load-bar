import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
import metrics


class Counts(unittest.TestCase):
    def test_hour_boundaries(self):
        self.assertEqual(metrics.bins([(9100, 6), (9101, 1)], 12700)[-2:], [6, 1])

    @patch("metrics.api")
    def test_default_branch_and_tags(self, api):
        api.side_effect = [[dict(draft=True), dict(draft=False, prerelease=False, tag_name="v2",
                            published_at="2026-01-01T00:00:00Z"),
                            dict(draft=False, prerelease=False, tag_name="v1",
                            published_at="2025-12-31T00:00:00Z")],
                           {"ahead_by": 7}, {"ahead_by": 3}]
        now = metrics.stamp("2026-01-01T00:01:00Z")
        waiting, done, _ = metrics.releases("org/demo", "trunk", "", now)
        self.assertEqual((waiting, done), (3, [(now-60, 7)]))
        self.assertIn("v2...trunk", api.call_args.args[0])

    @patch("metrics.api")
    def test_successful_workflow_and_no_release(self, api):
        api.return_value = {"workflow_runs": []}
        self.assertEqual(metrics.releases("org/repo", "main", "prod.yml", 10), (-1, [], 0))
        self.assertIn("status=success", api.call_args.args[0])

    @patch("metrics.api", return_value={"default_branch":"main"})
    @patch("metrics.pull_requests", return_value=(2, []))
    @patch("metrics.releases", return_value=(5, [], 10))
    def test_no_data_mixing(self, *_):
        with tempfile.TemporaryDirectory() as d:
            file = Path(d)/"cache.json"
            metrics.collect("org/a", "", file)
            metrics.collect("org/b", "", file)
            self.assertEqual(len(json.loads(file.read_text())["samples"]), 1)
