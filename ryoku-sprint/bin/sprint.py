#!/usr/bin/env python3
"""Read only the fields needed by the Sprint panel. stdout is a single JSON object."""
import concurrent.futures
import json
import os
from pathlib import Path
import re
import signal
import ssl
import tempfile
import time
from urllib.error import HTTPError, URLError
from urllib.parse import quote, urlencode
from urllib.request import build_opener, HTTPRedirectHandler, HTTPSHandler, ProxyHandler, Request

JQL = "assignee = currentUser() AND sprint in openSprints() ORDER BY updated DESC"
KEY = re.compile(r"(?<![A-Z0-9])([A-Z][A-Z0-9_]*-\d+)(?![A-Z0-9])", re.I)


def keys(*values):
    return list(dict.fromkeys(match.upper() for value in values for match in KEY.findall(value or "")))


def group(status):
    name = status["name"].casefold()
    category = status["statusCategory"]["key"]
    if category == "done":
        return "done"
    if re.search(r"block|блокир|on hold", name):
        return "blocked"
    if re.search(r"review|ревью|ревʼю|проверке кода", name):
        return "review"
    return "todo" if category == "new" else "active"


def active_sprint(raw):
    # Jira DC versions return either objects or GreenHopper's legacy string.
    if isinstance(raw, str):
        raw = dict(re.findall(r"(?:\[|,)(\w+)=([^,\]]+)", raw))
    if isinstance(raw, dict) and str(raw.get("state")).upper() == "ACTIVE":
        return raw.get("name")


def issues(get, profile):
    base = profile["jira"]
    sprint = profile.get("sprintField")
    fields = ["summary", "status"] + ([sprint] if sprint else [])
    rows, names = {}, []
    offset = 0
    while True:
        page = get("/rest/api/2/search", jql=JQL, fields=",".join(fields), startAt=offset, maxResults=100)
        for issue in page["issues"]:
            f = issue["fields"]
            key = issue["key"]
            rows[key] = dict(id=key, title=f["summary"], status=f["status"]["name"],
                             group=group(f["status"]), url=base+"/browse/"+quote(key, safe=""))
            for entry in f.get(sprint) or []:
                name = active_sprint(entry)
                if name and name not in names:
                    names.append(name)
        offset += len(page["issues"])
        if offset >= page["total"]:
            break
        if not page["issues"]:
            raise ValueError("Incomplete Jira page")
    return dict(rows=list(rows.values()), names=names, url=base+"/issues/?"+urlencode({"jql": JQL}))


def pull_request(pr, base):
    reviewers = pr.get("reviewers") or []
    approved = sum(bool(r.get("approved") or r.get("status") == "APPROVED") for r in reviewers)
    changes = any(r.get("status") == "NEEDS_WORK" for r in reviewers)
    props = pr.get("properties") or {}
    merge = props.get("mergeResult") or {}
    conflict = merge.get("current", True) and merge.get("outcome") == "CONFLICTED"
    tasks = props.get("openTaskCount", 0)
    if conflict:
        label = "Конфликт"
    elif changes:
        label = "Нужны правки"
    elif pr.get("draft"):
        label = "Черновик"
    elif not reviewers:
        label = "Без ревьюеров"
    elif approved == len(reviewers):
        label = "Одобрен"
    else:
        label = "На ревью"
    branch = pr["fromRef"]["displayId"]
    repo = pr["toRef"]["repository"]
    project, slug = repo["project"]["key"], repo["slug"]
    path = "/projects/{}/repos/{}/pull-requests/{}/overview".format(
        quote(project, safe=""), quote(slug, safe=""), int(pr["id"]))
    return dict(id="#"+str(pr["id"]), title=pr["title"], status=label, url=base+path,
                attention=bool(conflict or changes or tasks), repo=slug, approved=approved,
                reviewers=len(reviewers), tasks=tasks, comments=props.get("commentCount", 0),
                branch=branch, target=pr["toRef"]["displayId"], keys=keys(branch, pr["title"]))


def pulls(get, profile):
    base = profile["bitbucket"]
    rows = {}
    start = 0
    while True:
        page = get("/rest/api/1.0/dashboard/pull-requests", role="AUTHOR", state="OPEN",
                   start=start, limit=100)
        for item in page["values"]:
            row = pull_request(item, base)
            rows[row["url"]] = row
        if page["isLastPage"]:
            break
        if page["nextPageStart"] <= start:
            raise ValueError("Invalid Bitbucket page")
        start = page["nextPageStart"]
    return dict(rows=sorted(rows.values(), key=lambda row: not row["attention"]),
                url=base+"/dashboard")


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


def client(source, profile):
    key = {"jira": "JIRA_PERSONAL_TOKEN", "bitbucket": "BITBUCKET_API_TOKEN"}[source]
    path = Path.home()/".config/mcp-atlassian"/(source+".env")
    value = next((line.split("=", 1)[1].strip().strip("\"'") for line in path.read_text().splitlines()
                  if line.startswith(key+"=")), "")
    if not value:
        raise ValueError("Missing credentials")
    ctx = ssl.create_default_context()
    if profile.get("ca"):
        ctx.load_verify_locations(cafile=profile["ca"])
    opener = build_opener(ProxyHandler({}), NoRedirect(), HTTPSHandler(context=ctx))

    def get(route, **params):
        req = Request(profile[source]+route+"?"+urlencode(params),
                      headers={"Authorization": "Bearer "+value, "Accept": "application/json"})
        with opener.open(req, timeout=10) as response:
            return json.load(response)
    return get


def refresh(source, profile, previous):
    if not isinstance(previous, dict) or previous.get("source") != profile[source]:
        previous = {}
    try:
        fetch = issues if source == "jira" else pulls
        result = fetch(client(source, profile), profile)
        return dict(result, source=profile[source], synced=int(time.time()), error="")
    except HTTPError as exc:
        if exc.code in (401, 403):
            previous = {}
        error = "HTTP "+str(exc.code)
    except FileNotFoundError:
        error = "Нет настроек доступа"
    except (OSError, URLError):
        error = "Нет связи"
    except (TypeError, ValueError, KeyError, AttributeError):
        error = "Проверьте доступ и формат ответа"
    return dict(previous, error=error)


def sync(profile):
    directory = Path(os.getenv("XDG_CACHE_HOME") or Path.home()/".cache")/"ryoku/plugins/ryoku-sprint"
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    cache = directory/"snapshot.json"
    try:
        old = json.loads(cache.read_text())
        if not isinstance(old, dict):
            old = {}
    except (OSError, ValueError):
        old = {}
    with concurrent.futures.ThreadPoolExecutor(2) as pool:
        jobs = {k: pool.submit(refresh, k, profile, old.get(k, {})) for k in ("jira", "bitbucket")}
        result = {k: job.result() for k, job in jobs.items()}
    with tempfile.NamedTemporaryFile("w", dir=directory, delete=False) as f:
        json.dump(result, f, ensure_ascii=False)
    os.replace(f.name, cache)
    return result


if __name__ == "__main__":
    signal.alarm(40)
    profile = json.loads(Path(__file__).with_name("profile.json").read_text())
    print(json.dumps(sync(profile), ensure_ascii=False))
