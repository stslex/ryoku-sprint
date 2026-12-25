"""Fail closed before transferring any release material. Do not log matched text."""
import argparse
import base64
import hashlib
import io
import json
import os
import pathlib
import plistlib
import re
import stat
import zipfile

ROOT = "Sprint.app/Contents/"
BIN = {"MacOS/Sprint", "MacOS/sprintctl", "MacOS/SprintInstaller"}
# The signing job checks out only macOS/Scripts. Pin both reviewed icon resources here.
ICON_HASHES = {
    "Resources/Sprint.icns": "0b814d63a7952a248858af295758cab0b3e71f8e2387bf40ac3d84ddda91e00f",
    "Resources/Assets.car": "a69019f0fa6ef85642a41344078c27a85904a53abb452151541d93f8a4e92e94",
}
FILES = BIN | {"Info.plist", "_CodeSignature/CodeResources", "Resources/LICENSE"} | set(ICON_HASHES)
PUBLIC = "stslex/ryoku-sprint"
VERSION = re.compile(r"(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)", re.ASCII)
LICENSE_HASH = "ce59e483b2550afe4efb12e5449a973afdf9e2d7ed714d1e7a6221ee6a7167ae"

# The deny list catches project-specific names, including non-Latin names,
# without keeping actual examples in source, logs, artifacts or the public repo.
PATTERNS = {
    "local path": rb"~/(?:[a-z0-9._-]+/)|/(?:Users|home|private/var/folders|Volumes|private/tmp|var/folders|builds|runner/work|VSProjects|StudioProjects|AndroidStudioProjects|Desktop|Documents)/|[A-Z]:\\Users\\",
    "credential": rb"(?:gh[pousr]_|github_pat_|xox[baprs]-|sk-[a-z]*-?)[a-z0-9_-]{16,}|AKIA[A-Z0-9]{16}|-----BEGIN [A-Z ]*PRIVATE KEY|eyJ[a-z0-9_-]{10,}\.eyJ|(?:password|api[-_]?key|token|secret)[\"']?\s*[:=]\s*[\"']?[a-z0-9_+./=-]{8,}|(?:basic|bearer)\s+[a-z0-9_+./=-]{14,}",
    "email": rb"[a-z0-9_.+-]+@[a-z0-9.-]+\.[a-z]{2,}",
    "network address": rb"(?<![\d.])(?:\d{1,3}\.){3}\d{1,3}(?![\d.])",
    "source reference": rb"ryoku[-_]sprint|git@|/actions/runs/|/pull/\d+",
    "host": rb"(?<![a-z0-9_.-])(?:[a-z0-9][a-z0-9-]*\.)+(?:local|lan|internal|corp|intranet|priv|test|invalid|dev|ru|io|com|net|org|biz|cloud|app|team|work)\b",
    "link": rb"(?:https?|ssh|ftp|wss?|file)://[a-z0-9_/\[\]-]",
}
CHECKS = {k: re.compile(v, re.I) for k,v in PATTERNS.items()}

class Blocked(ValueError):
    pass

def require(test, category):
    if not test:
        raise Blocked(category)

def digest(raw):
    return hashlib.sha256(raw).hexdigest()

def private_terms(required):
    raw = os.getenv("SPRINT_PRIVATE_TERMS", "[]")
    terms = json.loads(raw)
    require(isinstance(terms,list) and all(isinstance(s,str) and len(s.strip()) >= 3 for s in terms), "deny list")
    require(terms or not required, "missing private deny list")
    return [s.strip().casefold().encode() for s in terms]

def scan(label, raw, terms):
    for encoded in [raw, raw.replace(b"\0",b"")]:
        lower = encoded.decode("utf-8","ignore").casefold().encode()
        require(not any(term in lower for term in terms), label + ": private term")
    if terms:
        # A Mach-O constant need not start at an even file offset.
        for codec in ("utf-16le", "utf-16be"):
            for offset in (0, 1):
                lower = raw[offset:].decode(codec, "ignore").casefold().encode()
                require(not any(term in lower for term in terms), label + ": private term")
    # UTF-16 ASCII literals, including little-endian and big-endian strings.
    normal = re.sub(rb"(?:[\x20-\x7e]\x00){5,}|(?:\x00[\x20-\x7e]){5,}",lambda m:m[0].replace(b"\0",b""),raw)
    for data in {normal,raw}:
        # Only the two exact Swift URL constants belong in a release.
        if label == "MacOS/Sprint":
            for url in (
                b"https://api.github.com/repos/stslex/ryoku-sprint/releases?per_page=100&page=",
                b"https://github.com/stslex/ryoku-sprint/releases/download/",
            ):
                data = data.replace(url+b"\0", b" ")
        for literal in (
            b"http://www.apple.com/DTDs/PropertyList-1.0.dtd",
            b"objects.githubusercontent.com", b"release-assets.githubusercontent.com",
            b"index.crates.io-",
            b"ws://localhost/rpc", b"file:///called `Result::unwrap()`", b"Sprint.app",
            b"Agent Routes.app/Contents/Resources/engine/agent-routes",
            # Rust concatenates independent static strings in __const.
            b"https://expired session", b"https://deliveryfailed to write whole buffer",
            b"io.github.stslex.RyokuSprint",
        ):
            data = data.replace(literal,b" ")
        for category, pattern in CHECKS.items():
            require(not pattern.search(data),label + ": " + category)

def canonical_zip(entries):
    # Rebuild from approved names, modes and contents only. This also covers
    # local-header extras, timestamps, hidden gaps and trailing deflate bytes.
    output = io.BytesIO()
    with zipfile.ZipFile(output,"w") as archive:
        for name, mode, content in sorted(entries):
            entry = zipfile.ZipInfo(name)
            entry.external_attr = mode << 16
            archive.writestr(entry,content,compress_type=zipfile.ZIP_DEFLATED)
    return output.getvalue()

def archive_check(raw, version, terms, release):
    require(VERSION.fullmatch(version), "version")
    require(raw.startswith(b"PK\x03\x04") and raw[-22:-18] == b"PK\x05\x06", "ZIP framing")
    with zipfile.ZipFile(io.BytesIO(raw)) as archive:
        entries = archive.infolist()
        require(not archive.comment and len(entries)==len(FILES) and
                set(archive.namelist()) == {ROOT+n for n in FILES}, "ZIP inventory")
        checked = []
        for entry in entries:
            name = entry.filename[len(ROOT):]
            mode = entry.external_attr >> 16
            require(not entry.extra and not entry.comment and stat.S_ISREG(mode)
                    and (mode & 0o7777) == (0o755 if name in BIN else 0o644)
                    and entry.file_size < 80 * 1024**2, name + ": metadata")
            content = archive.read(entry)
            checked.append((entry.filename,mode,content))
            if name in BIN:
                require(content.startswith(b"\xcf\xfa\xed\xfe\x0c\x00\x00\x01"), name + ": architecture")
            if name == "Resources/LICENSE":
                require(digest(content)==LICENSE_HASH, "license")
            if name in ICON_HASHES:
                require(digest(content)==ICON_HASHES[name], name + ": icon hash")
            if name == "Info.plist":
                info = plistlib.loads(content)
                key = info.get("SprintUpdateKey","")
                require(not release or key and key == os.getenv("SPRINT_UPDATE_KEY"), "update key")
                require(not key or len(base64.b64decode(key,validate=True))==32,"key format")
                require(info == dict(CFBundleName="Sprint",CFBundleDisplayName="Sprint",
                    CFBundleDevelopmentRegion="ru",CFBundleLocalizations=["ru","en"],CFBundleExecutable="Sprint",
                    CFBundleIdentifier="io.github.stslex.RyokuSprint",CFBundlePackageType="APPL",
                    CFBundleIconFile="Sprint.icns",CFBundleIconName="Sprint",
                    CFBundleShortVersionString=version,CFBundleVersion=version,
                    LSMinimumSystemVersion="26.0",LSUIElement=True, NSHighResolutionCapable=True,
                    NSAppleEventsUsageDescription="Sprint открывает Terminal для выбранной вами сессии.",
                    SprintUpdateKey=key), "application metadata")
            scan(name, content, terms)
        require(canonical_zip(checked) == raw, "noncanonical ZIP metadata")
    return digest(raw)

def notes(version):
    require(VERSION.fullmatch(version),"version")
    return f"Sprint {version} · macOS 26+ · Apple Silicon\n\nAd hoc signed. Not notarized by Apple.\n"

if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("archive",type=pathlib.Path)
    parser.add_argument("version")
    parser.add_argument("--release", action="store_true")
    parser.add_argument("--notes",type=pathlib.Path)
    args = parser.parse_args()
    try:
        version = args.version
        terms = private_terms(args.release)
        require(args.archive.name == "Sprint-" + version + "-arm64.zip","asset name")
        checked = archive_check(args.archive.read_bytes(), version, terms, args.release)
        text = notes(version)
        scan("release notes",text.encode(), terms)
        if args.notes:
            args.notes.write_text(text, encoding="utf-8")
        print(checked)
    except Blocked as error:
        raise SystemExit("Publication blocked: " + str(error)) from None
    except Exception:
        raise SystemExit("Publication blocked: incomplete audit") from None
