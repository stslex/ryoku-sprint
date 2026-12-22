#!/usr/bin/env python3
"""Read worker status and Git metadata. Do not fetch turns or render prompts."""
import json
import os
from pathlib import Path
import signal
import subprocess
import sys

from sprint import keys


def worktrees(roots, offline):
    result = {}
    for repo in roots:
        try:
            output = subprocess.run(["git", "-C", repo, "worktree", "list", "--porcelain", "-z"],
                                    capture_output=True, timeout=2, text=True, check=True)
        except (OSError, UnicodeError, subprocess.SubprocessError):
            if "Git" not in offline:
                offline.append("Git")
            continue
        for record in output.stdout.split("\0\0"):
            fields = dict(line.split(" ", 1) for line in record.split("\0") if " " in line)
            if "worktree" in fields and "prunable" not in fields and "prunable" not in record.split("\0"):
                result[Path(fields["worktree"])] = fields.get("branch", "").removeprefix("refs/heads/")
    return result


def route_rows(feed, trees):
    for worker in feed["workers"]:
        project = worker.get("project")
        matches = [branch for path, branch in trees.items() if path.name == project]
        task_keys = keys(worker.get("task"))
        if not matches and not task_keys:
            continue
        state = worker["state"]
        live = state not in ("done", "cancelled", "failed", "interrupted")
        # A checkout can move on after a job finishes. Never attach old runs to today's HEAD.
        branch = matches[0] if live and not task_keys and len(matches) == 1 else ""
        linked = task_keys or keys(branch)
        if not linked and not live:
            continue
        yield dict(identity=f"route-{worker['run']}-{worker['worker']}",
                   name=worker.get("name") or "Agent Routes", state=state, live=live,
                   keys=linked, branch=branch, inferred=bool(branch),
                   phase=worker.get("phase", ""), project=project or "")


def routes(trees):
    state = Path(os.getenv("XDG_STATE_HOME") or Path.home()/".local/state")
    command = state/"agent-routes/current/bin/agent-routes"
    raw = subprocess.check_output([str(command), "bar", "--details"], timeout=4, stderr=subprocess.DEVNULL)
    return list(route_rows(json.loads(raw), trees))


def codex_rows(threads, trees):
    for thread in threads:
        status = thread["status"]
        kind = status["type"]
        if kind == "notLoaded":
            continue
        cwd = Path(thread["cwd"])
        root = next((p for p in (cwd, *cwd.parents) if p in trees), None)
        if not root:
            continue
        saved = (thread.get("gitInfo") or {}).get("branch") or ""
        inferred = not keys(saved) and kind == "active"
        branch = trees[root] if inferred else saved
        if kind == "idle" and not keys(branch):
            continue
        flags = status.get("activeFlags") or []
        state = flags[0] if kind == "active" and flags else kind
        yield dict(identity="codex-"+thread["id"], name="Codex", state=state, live=kind == "active", keys=keys(branch),
                   branch=branch, inferred=inferred, phase=thread.get("agentRole") or "",
                   project=root.name)


def codex(trees):
    from websockets.sync.client import unix_connect
    home = Path(os.getenv("CODEX_HOME") or Path.home()/".codex")
    path = home/"app-server-control/app-server-control.sock"
    with unix_connect(str(path), uri="ws://localhost/rpc", open_timeout=2, close_timeout=1) as ws:
        def call(method, params, n):
            ws.send(json.dumps(dict(id=n, method=method, params=params)))
            while True:
                message = json.loads(ws.recv(timeout=3))
                if message.get("id") == n:
                    return message["result"]

        call("initialize", {"clientInfo": {"name": "sprint_widget", "version": "0.1.0"}}, 1)
        ws.send('{"method":"initialized"}')
        ids = call("thread/loaded/list", {}, 2)["data"]
        result = []
        for i in range(0, len(ids), 100):
            batch = call("thread/list", dict(
                includedThreadIds=ids[i:i+100], limit=100, useStateDbOnly=True,
                sourceKinds=["cli", "vscode", "appServer", "exec", "subAgent", "subAgentThreadSpawn",
                             "subAgentReview", "subAgentOther"]), i+3)
            result.extend(codex_rows(batch["data"], trees))
        return result


def grouped(rows):
    # Several loaded threads can have identical display metadata. Keep each active
    # worker independent, and fold identical idle sessions by branch and role.
    idle = {}
    for row in rows:
        if row["state"] != "idle":
            yield row
            continue
        key = (row["project"], row["branch"], row["phase"])
        if key in idle:
            idle[key]["count"] += 1
        else:
            idle[key] = dict(row, count=1, identity=json.dumps(key))
    yield from idle.values()


def read(profile):
    rows, offline = [], []
    trees = worktrees(profile["roots"], offline)
    for name, fetch in (("Codex", codex), ("Agent Routes", routes)):
        try:
            rows.extend(fetch(trees))
        except Exception:
            # Protocol or transport failure in one feed must not mark the other idle.
            offline.append(name)
    return dict(rows=sorted(grouped(rows), key=lambda row: not row["live"]), offline=offline)


if __name__ == "__main__":
    signal.alarm(15)
    profile = json.loads(Path(__file__).with_name("profile.json").read_text())
    # Reuse the optional websockets dependency of the local Atlassian installation.
    python = Path.home()/".mcp-venvs/atlassian/bin/python"
    if python.is_file() and not sys.flags.no_user_site:
        os.execv(python, [str(python), "-Bs", __file__])
    print(json.dumps(read(profile), ensure_ascii=False))
