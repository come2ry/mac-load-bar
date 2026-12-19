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
        waiting, done, _ = metrics.releases("org/demo", "trunk", {}, now)
        self.assertEqual((waiting, done), (3, [(now-60, 7)]))
        self.assertIn("v2...trunk", api.call_args.args[0])

    @patch("metrics.api")
    def test_successful_workflow_and_no_release(self, api):
        api.return_value = {"workflow_runs": []}
        self.assertEqual(metrics.releases("org/repo", "main", {"type":"workflow","workflow":"prod.yml"}, 10), (-1, [], 0))
        self.assertIn("branch=main", api.call_args.args[0])

class Profiles(unittest.TestCase):
    @patch("metrics.api")
    def test_workflow_guards(self, api):
        revision = "b"*40
        run = dict(status="completed",conclusion="success",display_title="prod "+revision, head_sha="a"*40, id=1, updated_at="2026-01-01T00:00:00Z")
        opts = dict(type="workflow", workflow="d.yml", title=r"^prod (?P<sha>[a-f0-9]{40})$", job="^deploy$")
        api.side_effect = [{"workflow_runs":[dict(run,display_title="test"), run]}, {"jobs":[dict(name="deploy",conclusion="skipped")]}]
        self.assertEqual(metrics.releases("o/r","main",opts,0)[0],-1)
        api.side_effect = [{"workflow_runs":[run]}, {"jobs":[dict(name="deploy",conclusion="success")]},{"ahead_by":4}]
        self.assertEqual(metrics.releases("o/r","main",opts,0)[0],4)
        self.assertIn(revision+"...main", api.call_args.args[0])

    def test_duplicate_names(self):
        with self.assertRaises(ValueError):
            metrics.validate([{"repo":"a/b"},{"repo":"a/b"}])

    def test_isolate_failure(self):
        with tempfile.TemporaryDirectory() as d:
            cache=Path(d)/"out.json"
            settings=[{"repo":"a/b"},{"repo":"a/c"}]
            with patch("metrics.measure",side_effect=[{"time":1},{"time":2}]):
                metrics.update(settings,cache)
            with patch("metrics.measure",side_effect=[ValueError(),{"time":3}]):
                rows=metrics.update(settings,cache)
            self.assertEqual([r["data"]["time"] for r in rows],[1,3])
            self.assertEqual([r["failed"] for r in rows],[True,False])

    @patch("metrics.api")
    def test_active_job_not_release(self, api):
        api.side_effect = [{"workflow_runs":[dict(status="in_progress",display_title="prod",id=7)]},
                           {"jobs":[dict(name="deploy",id=8,status="in_progress",conclusion=None)]}]
        links = {}
        self.assertEqual(metrics.releases("o/r","main",dict(type="workflow",workflow="x.yml",job="deploy"),0,links),(-1,[],0))
        self.assertEqual(links["job"],"https://github.com/o/r/actions/runs/7/job/8")

    @patch("metrics.api")
    def test_deployment_requires_success(self, api):
        api.side_effect = [[dict(id=11,sha="a"*40)], [dict(state="failure")]]
        links = {}
        self.assertEqual(metrics.releases("o/r","main",dict(type="deployment",environment="prod"),0,links),(-1,[],0))
        self.assertEqual(links["state"],"リリース失敗")

    def test_rolling_intervals_and_incomplete_history(self):
        now = 3000000
        events = [(now - x, n) for x, n in [(0,1),(3600,2),(86400,3),(604800,4),(2592000,9)]]
        self.assertEqual(metrics.periods(events, now), [1,3,6,10])
        self.assertEqual(metrics.periods(events, now, now-86400), [1,3,None,None])
