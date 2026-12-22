#!/usr/bin/env python3
"""Build a private, host-specific Ryoku package. Never read or copy credentials."""
import argparse
import json
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import tomllib
from urllib.parse import urlsplit

SOURCE = Path(__file__).resolve().parent / "ryoku-sprint"


def profile(args):
    with args.config.open("rb") as f:
        servers = tomllib.load(f)["mcp_servers"]
    jira = servers["jira"]
    flags = jira["args"]
    base = flags[flags.index("--jira-url") + 1].rstrip("/")
    bb = servers["bitbucket"]["env"]["BITBUCKET_API_BASE_PATH"].rstrip("/").removesuffix("/rest")
    for url in (base, bb):
        parts = urlsplit(url)
        if parts.scheme != "https" or not parts.hostname or parts.username is not None or parts.query or parts.fragment:
            raise ValueError("Expected HTTPS base URLs without credentials, query or fragment")
    if args.sprint_field and not re.fullmatch(r"customfield_\d+", args.sprint_field):
        raise ValueError("Expected a Jira custom field ID")
    return dict(jira=base, bitbucket=bb, ca=jira.get("env", {}).get("REQUESTS_CA_BUNDLE"),
                sprintField=args.sprint_field, roots=[str(p.resolve()) for p in args.repo])


def package(target, settings):
    shutil.copytree(SOURCE, target, ignore=shutil.ignore_patterns("__pycache__", "*.pyc"))
    manifest = target / "manifest.json"
    data = json.loads(manifest.read_text())
    data["capabilities"]["network"] = sorted({urlsplit(settings[k]).hostname for k in ("jira", "bitbucket")})
    data["files"].append("bin/profile.json")
    manifest.write_text(json.dumps(data, indent=2) + "\n")
    (target / "bin/profile.json").write_text(json.dumps(settings) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--config", type=Path, default=Path.home()/".codex/config.toml")
    parser.add_argument("--repo", type=Path, action="append", default=[], help="Work checkout, repeatable")
    parser.add_argument("--sprint-field", help="Optional ID of the Jira Sprint field")
    parser.add_argument("--check", action="store_true", help="Only validate the local package")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as temp:
        target = Path(temp)/SOURCE.name
        package(target, profile(args))
        subprocess.run(["ryoku", "plugin", "validate", str(target)], check=True)
        if not args.check:
            subprocess.run(["ryoku", "plugin", "add", str(target), "--bar", "--yes"], check=True)


if __name__ == "__main__":
    main()
