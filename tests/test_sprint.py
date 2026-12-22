import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch
from urllib.error import HTTPError, URLError

sys.path.insert(0, str(Path(__file__).resolve().parents[1]/"ryoku-sprint/bin"))
import agents
import sprint

PROFILE = {"jira": "https://jira.example.org", "bitbucket": "https://git.example.org",
           "sprintField": "customfield_10"}


def issue(key, name, category):
    return {"key": key, "fields": {"summary": "Example", "status": {
        "name": name, "statusCategory": {"key": category}},
        "customfield_10": ["Sprint[state=CLOSED,name=Old]", "Sprint[state=ACTIVE,name=Week 4]"]}}


def pr(number=7):
    return {"id": number, "title": "ABC-12 / ABC-13", "fromRef": {"displayId": "fix/abc-12-x"},
            "toRef": {"displayId": "main", "repository": {"project": {"key": "M"}, "slug": "client"}},
            "reviewers": [{"approved": True}, {"status": "NEEDS_WORK"}],
            "properties": {"openTaskCount": 2}}


class Sprint(unittest.TestCase):
    def test_sprint_pages(self):
        get = Mock(side_effect=[
            dict(total=3, issues=[issue("ABC-1", "Review", "indeterminate"), issue("ABC-2", "Closed", "done")]),
            dict(total=3, issues=[issue("ABC-3", "Backlog", "new")])])
        data = sprint.issues(get, PROFILE)
        self.assertEqual(["review", "done", "todo"], [r["group"] for r in data["rows"]])
        self.assertEqual(["Week 4"], data["names"])
        self.assertEqual(2, get.call_args.kwargs["startAt"])
        self.assertIn("currentUser()", get.call_args.kwargs["jql"])
        self.assertIn("openSprints()", get.call_args.kwargs["jql"])
        self.assertEqual("abc", sprint.active_sprint({"state": "active", "name": "abc"}))

    def test_groups_and_priority(self):
        for label, category, expected in [("Blocked", "indeterminate", "blocked"),
                                          ("Development", "indeterminate", "active"),
                                          ("На ревью", "new", "review"),
                                          ("Review", "done", "done")]:
            self.assertEqual(expected, sprint.group(issue("K-1", label, category)["fields"]["status"]))

    def test_pr_pages_author_status_keys_and_links(self):
        get = Mock(side_effect=[dict(values=[pr()], isLastPage=False, nextPageStart=42),
                                dict(values=[pr(8)], isLastPage=True)])
        rows = sprint.pulls(get, PROFILE)["rows"]
        self.assertEqual(2, len(rows))
        self.assertEqual("AUTHOR", get.call_args.kwargs["role"])
        self.assertEqual("OPEN", get.call_args.kwargs["state"])
        self.assertEqual(42, get.call_args.kwargs["start"])
        self.assertEqual("Нужны правки", rows[0]["status"])
        self.assertEqual(1, rows[0]["approved"])
        self.assertEqual(["ABC-12", "ABC-13"], rows[0]["keys"])
        self.assertTrue(rows[0]["url"].endswith("/projects/M/repos/client/pull-requests/7/overview"))

    def test_draft_and_conflict_do_not_mean_approved(self):
        item = pr()
        item["reviewers"] = [{"approved": True}]
        item["draft"] = True
        self.assertEqual("Черновик", sprint.pull_request(item, "base")["status"])
        item["properties"]["mergeResult"] = {"outcome": "CONFLICTED", "current": True}
        self.assertEqual("Конфликт", sprint.pull_request(item, "base")["status"])

    def test_empty_or_invalid_page_cannot_loop(self):
        with self.assertRaises(ValueError):
            sprint.issues(Mock(return_value=dict(total=1, issues=[])), PROFILE)
        with self.assertRaises(ValueError):
            sprint.pulls(Mock(return_value=dict(values=[], nextPageStart=0, isLastPage=False)), PROFILE)

    def test_private_cache_and_independent_failure(self):
        with tempfile.TemporaryDirectory() as cache, patch.dict(os.environ, XDG_CACHE_HOME=cache):
            def get(source, profile):
                if source == "jira":
                    return Mock(return_value=dict(total=1, issues=[issue("ABC-1", "Review", "new")]))
                return Mock(return_value=dict(isLastPage=True, values=[pr()]))
            with patch.object(sprint, "client", get):
                first = sprint.sync(PROFILE)
            with patch.object(sprint, "client", side_effect=URLError("private details")):
                later = sprint.sync(PROFILE)
                other = sprint.refresh("jira", dict(PROFILE, jira="https://another.example.org"), first["jira"])
            self.assertEqual(first["jira"]["rows"], later["jira"]["rows"])
            self.assertNotIn("rows", other)
            self.assertNotIn("private details", json.dumps(later))
            self.assertEqual(0o600, next(Path(cache).rglob("snapshot.json")).stat().st_mode & 0o777)
            for code in (401, 403):
                with patch.object(sprint, "client", side_effect=HTTPError("", code, "", {}, None)):
                    self.assertNotIn("rows", sprint.refresh("jira", PROFILE, first["jira"]))


class Workers(unittest.TestCase):
    trees = {Path("/work/project"): "dev/EX-123-feature"}

    def test_current_branch_only_for_live_workers(self):
        worker = {"project": "project", "run": "abc", "worker": 1, "state": "running", "task": ""}
        feed = {"workers": [worker, dict(worker, state="done"), dict(worker, task="EX-33"),
                            dict(worker, state="failed", task="EX-10")]}
        rows = list(agents.route_rows(feed, self.trees))
        self.assertEqual([["EX-123"], ["EX-33"], ["EX-10"]], [a["keys"] for a in rows])
        self.assertTrue(rows[0]["inferred"])
        self.assertFalse(rows[-1]["live"])

    def test_codex_waiting_and_grouped_idle(self):
        t = dict(id="1", cwd="/work/project/android", status={"type": "active", "activeFlags": ["waitingOnApproval"]},
                 gitInfo={"branch": "dev/EX-355"}, preview="never publish this")
        idle = dict(t, status={"type": "idle"})
        rows = list(agents.grouped(agents.codex_rows(
            [t, dict(t, cwd="/personal"), idle, dict(idle, id="2")], self.trees)))
        self.assertEqual(2, len(rows))
        self.assertEqual(["EX-355"], rows[0]["keys"])
        self.assertEqual("waitingOnApproval", rows[0]["state"])
        self.assertEqual(2, rows[1]["count"])
        self.assertNotIn("never publish", json.dumps(rows))

    def test_timeout_does_not_hide_other_worktrees(self):
        offline = []
        ok = Mock(stdout="worktree /work/project\0branch refs/heads/dev/EX-123-feature\0\0")
        with patch("subprocess.run", side_effect=[subprocess.TimeoutExpired("git", 2), ok]):
            self.assertEqual(self.trees, agents.worktrees(["bad", "good"], offline))
        self.assertEqual(["Git"], offline)


if __name__ == "__main__":
    unittest.main()
