"""Publish the signed build of a verified master commit in the Sprint repository."""
import json
import os
from pathlib import Path
import re
import subprocess
import sys
from privacy import PUBLIC, VERSION, digest, notes, require, scan, private_terms, Blocked

def gh(*args):
    result = subprocess.run(["gh", *args], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                            timeout=180, check=False)
    require(result.returncode == 0, "release API request")
    return result.stdout

def api(path):
    return json.loads(gh("api","repos/"+PUBLIC+"/"+path))

def release_list():
    releases = []
    for page in range(1,101):
        batch = api("releases?per_page=100&page=" + str(page))
        releases.extend(batch)
        if len(batch) < 100:
            return releases
    raise Blocked("release pagination")

def number(version):
    return tuple(map(int,version.split(".")))

def check_tag(tag, commit, *, create=False):
    ref = "refs/tags/" + tag
    matches = api("git/matching-refs/tags/" + tag)
    exact = [entry for entry in matches if entry["ref"] == ref]
    if not exact and create:
        gh("api","--method","POST","repos/"+PUBLIC+"/git/refs","-f","ref="+ref,"-f","sha="+commit)
        exact = [api("git/ref/tags/"+tag)]
    require(len(exact)==1 and exact[0]["object"]["sha"]==commit and exact[0]["object"]["type"]=="commit",
            "release tag")

def release_commit():
    commit = os.environ["GITHUB_SHA"]
    require(os.environ["GITHUB_REPOSITORY"] == PUBLIC and
            os.environ["GITHUB_EVENT_NAME"] == "push" and
            os.environ["GITHUB_REF"] == "refs/heads/master" and
            re.fullmatch("[a-f0-9]{40}", commit), "release context")
    # A queued build may finish after another push. Its tested commit must
    # still be on master, even if a newer commit is now the branch tip.
    repo = json.loads(gh("api", "repos/" + PUBLIC))
    require(repo["visibility"] == "public" and repo["full_name"] == PUBLIC and
            repo["default_branch"] == "master", "release repository")
    comparison = api("compare/" + commit + "...master?per_page=1")
    require(comparison["status"] in ("identical", "ahead") and
            comparison["merge_base_commit"]["sha"] == commit, "release ancestry")
    return commit

def local_payload(directory,version):
    require(VERSION.fullmatch(version),"version")
    name = f"Sprint-{version}-arm64.zip"
    payload = [name,"manifest.json","manifest.sig"]
    hashes = {f:"sha256:"+digest((directory/f).read_bytes()) for f in payload}
    require(sorted(p.name for p in directory.iterdir()) == sorted(payload), "payload inventory")
    info = (directory/"manifest.json").read_bytes()
    expected = dict(arch="arm64",minOS="26.0",name=name,version=version,
                    sha256=hashes[name].removeprefix("sha256:"))
    require(info == json.dumps(expected,sort_keys=True,separators=(",",":")).encode(), "signed fields")
    require((directory/"manifest.sig").stat().st_size==64, "signature length")
    return hashes

def check_publisher(entry, bot):
    require(entry["author"]["login"]==bot and
            all(a["uploader"]["login"]==bot and not a.get("label") for a in entry["assets"]), "publisher identity")

def publish(directory,version):
    hashes = local_payload(directory,version)
    require(digest(json.dumps(hashes,sort_keys=True).encode()) == os.environ["SPRINT_APPROVED"],"artifact integrity")
    commit = release_commit()
    bot = "github-actions[bot]"
    tag = "macos-v"+version
    title = "Sprint "+version
    body = notes(version)
    entries = release_list()
    existing = [e for e in entries if e["tag_name"] == tag]
    require(len(existing)<=1,"duplicate release")
    if not existing:
        gh("release","create",tag,"--repo",PUBLIC,"--target",commit,"--draft",
           "--title",title,"--notes",body,*[str(directory/name) for name in hashes])
        existing = [e for e in release_list() if e["tag_name"] == tag]
    require(len(existing)==1, "draft not found")
    entry = existing[0]
    check_publisher(entry, bot)
    require(entry["tag_name"]==tag and entry["name"]==title and entry["body"].strip()==body.strip()
            and entry["target_commitish"]==commit and not entry["prerelease"],"release metadata")
    actual = {a["name"]:a["digest"] for a in entry["assets"]}
    require(len(actual)==len(entry["assets"]) and actual.items() <= hashes.items(), "unexpected assets")
    if entry["draft"] and actual != hashes:
        missing = sorted(hashes.keys() - actual.keys())
        gh("release","upload",tag,"--repo",PUBLIC,*[str(directory/name) for name in missing])
        entry = api("releases/"+str(entry["id"]))
        require(entry["draft"] and entry["tag_name"]==tag and entry["name"]==title
                and entry["body"].strip()==body.strip() and entry["target_commitish"]==commit
                and not entry["prerelease"], "draft changed")
        check_publisher(entry, bot)
    require(len(entry["assets"])==len(hashes) and
            {a["name"]:a["digest"] for a in entry["assets"]}==hashes,"released files")
    check_tag(tag,commit,create=entry["draft"])
    if not entry["draft"]: return
    newer = any(not e["draft"] and not e["prerelease"] and e["tag_name"].startswith("macos-v")
                and VERSION.fullmatch(e["tag_name"][7:]) and number(e["tag_name"][7:]) > number(version)
                for e in entries)
    gh("release","edit",tag,"--repo",PUBLIC,"--draft=false","--latest="+("false" if newer else "true"))
    release = api("releases/tags/"+tag)
    check_publisher(release, bot)
    require(not release["draft"] and release["tag_name"] == tag and release["name"] == title and
            release["body"].strip() == body.strip() and not release["prerelease"] and
            api("git/ref/tags/"+tag)["object"]["sha"]==commit, "published release")
    require(len(release["assets"]) == len(hashes) and
            {a["name"]:a["digest"] for a in release["assets"]} == hashes, "published files")

if __name__ == "__main__":
    try:
        version = sys.argv[2]
        directory = Path(sys.argv[1])
        if sys.argv[3:] == ["--approve"]:
            hashes = local_payload(directory,version)
            terms = private_terms(True)
            scan("manifest", (directory/"manifest.json").read_bytes(), terms)
            scan("notes",notes(version).encode(),terms)
            require(hashes[f"Sprint-{version}-arm64.zip"] == "sha256:"+os.environ["SPRINT_ZIP_SHA"], "ZIP changed")
            print(digest(json.dumps(hashes,sort_keys=True).encode()))
        else:
            publish(directory,version)
    except Blocked as error:
        raise SystemExit("Publication blocked: "+str(error)) from None
    except Exception:
        raise SystemExit("Publication blocked: incomplete release verification") from None
