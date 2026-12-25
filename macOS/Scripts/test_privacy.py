import io
import json
import plistlib
import tempfile
from pathlib import Path
import publish
import unittest
import zipfile
import privacy
from unittest.mock import patch

class PrivacyTests(unittest.TestCase):
    def test_denies_leaks_without_echo(self):
        for example in ["https://build.example.org/path", "runner.example.test", "https://github.com/stslex/ryoku-sprint/pull/42",
                        "person@example.org", "10.10.2.10", "/Users/sample/Workspace",
                        "ghp_" + "Z" * 36, "token=" + "a" * 24, "Test Person", "Тестовое Имя",
                        "example.local/bin", "https://internal.example.org", "/home/user/test",
                        "~/sample-projects/check-out/src/config.rs", "build/ryoku-sprint/src/main.rs",
                        "~/.cargo/registry/src/example", "~/my-checkout/src/main.rs",
                        "https://github.com/stslex/ryoku-sprint/unapproved"]:
            for encoding in ["utf-8","utf-16le","utf-16be"]:
                with self.subTest(example=example,encoding=encoding):
                    with self.assertRaises(privacy.Blocked) as exc:
                        privacy.scan("binary",example.encode(encoding),[b"test person","тестовое имя".encode()])
                    self.assertNotIn(example,str(exc.exception))

    def test_local_directory_literals_cannot_hide_hostnames(self):
        for prefix, suffix in ((b"codex-cli", b"state"), (b"parentTitle", b"state"),
                               (b"jenkins", b"bin-mcp"), (b"client", b"share")):
            path = b".local/" + suffix
            privacy.scan("MacOS/sprintctl", prefix + b"./" + path, [])
            with self.assertRaisesRegex(privacy.Blocked, "host"):
                privacy.scan("MacOS/sprintctl", prefix + path, [])

    def test_allowed_url_is_exact(self):
        prefix = b"https://github.com/stslex/ryoku-sprint/releases/download/"
        privacy.scan("MacOS/Sprint", prefix+b"\0", [])
        for value in (prefix+b"private\0", prefix+b"?data=hidden\0"):
            with self.assertRaises(privacy.Blocked):
                privacy.scan("MacOS/Sprint", value, [])

    def test_release_requires_private_input(self):
        with patch.dict("os.environ",{},clear=True):
            with self.assertRaises(privacy.Blocked):
                privacy.private_terms(True)

    def test_inventory(self):
        data = io.BytesIO()
        with zipfile.ZipFile(data,"w") as archive:
            archive.writestr("Sprint.app/Contents/Resources/debug.log","unexpected")
        with self.assertRaisesRegex(privacy.Blocked,"inventory"):
            privacy.archive_check(data.getvalue(),"1.0.0",[],False)

    def test_archive_requires_exact_icon_resources(self):
        root = Path(__file__).resolve().parents[2]
        resources = {name: (root / "macOS" / name).read_bytes()
                     for name in ("Resources/Sprint.icns", "Resources/Assets.car")}
        license_data = (root / "LICENSE").read_bytes()
        icon = resources["Resources/Sprint.icns"]
        self.assertEqual(icon[:4], b"icns")
        self.assertEqual(int.from_bytes(icon[4:8], "big"), len(icon))
        self.assertTrue(resources["Resources/Assets.car"].startswith(b"BOMStore"))

        def bundle(assets=resources, icon_file="Sprint.icns", icon_name="Sprint", executable=None):
            info = dict(CFBundleName="Sprint", CFBundleDisplayName="Sprint",
                        CFBundleDevelopmentRegion="ru", CFBundleLocalizations=["ru", "en"],
                        CFBundleExecutable="Sprint", CFBundleIdentifier="io.github.stslex.RyokuSprint",
                        CFBundlePackageType="APPL", CFBundleShortVersionString="1.0.0", CFBundleVersion="1.0.0",
                        LSMinimumSystemVersion="26.0", LSUIElement=True, NSHighResolutionCapable=True,
                        NSAppleEventsUsageDescription="Sprint открывает Terminal для выбранной вами сессии.",
                        SprintUpdateKey="")
            if icon_file is not None:
                info["CFBundleIconFile"] = icon_file
            if icon_name is not None:
                info["CFBundleIconName"] = icon_name
            entries = [(privacy.ROOT + name, 0o100755, b"\xcf\xfa\xed\xfe\x0c\x00\x00\x01")
                       for name in privacy.BIN]
            entries.extend([(privacy.ROOT + "Info.plist", 0o100644, plistlib.dumps(info)),
                            (privacy.ROOT + "_CodeSignature/CodeResources", 0o100644, b"fixture"),
                            (privacy.ROOT + "Resources/LICENSE", 0o100644, license_data)])
            for name, content in assets.items():
                entries.append((privacy.ROOT + name, 0o100755 if name == executable else 0o100644, content))
            return privacy.canonical_zip(entries)

        def reject(reason, **changes):
            with self.assertRaisesRegex(privacy.Blocked, reason):
                privacy.archive_check(bundle(**changes), "1.0.0", [], False)

        raw = bundle()
        self.assertEqual(privacy.archive_check(raw, "1.0.0", [], False), privacy.digest(raw))
        reject("inventory", assets={}, icon_name=None, icon_file=None)
        reject("inventory", assets={**resources, "Resources/Other.icns": icon})
        for changes in (dict(icon_file=None), dict(icon_file="Sprint"), dict(icon_file="Resources/Sprint.icns"),
                        dict(icon_name=None), dict(icon_name="Sprint.icns"), dict(icon_name="Other")):
            with self.subTest(**changes):
                reject("application metadata", **changes)
        for name, content in resources.items():
            with self.subTest(resource=name):
                reject("inventory", assets={k: v for k, v in resources.items() if k != name})
                reject(": metadata", executable=name)
                marker = b"synthetic private marker"
                modified = {**resources, name: content + marker}
                reject(": icon hash", assets=modified)
                # A pinned digest must not exempt either resource from the private deny list.
                with patch.dict(privacy.ICON_HASHES, {name: privacy.digest(modified[name])}):
                    with self.assertRaisesRegex(privacy.Blocked, name + ": private term"):
                        privacy.archive_check(bundle(assets=modified), "1.0.0", [marker], False)

    def test_fixed_notes(self):
        with self.assertRaises(privacy.Blocked):
            privacy.notes("0.1.1\nPrivate")
        privacy.scan("notes",privacy.notes("0.1.1").encode(),[])

    def test_local_header_metadata(self):
        import struct
        name = "Sprint.app/Contents/Info.plist"
        fixture = [(name,0o100644,b"fixture")]
        raw = bytearray(privacy.canonical_zip(fixture))
        marker = b"internal.example"
        offset = 30 + len(name)
        raw[offset:offset] = marker
        struct.pack_into("<H",raw,28,len(marker))
        struct.pack_into("<I",raw,len(raw)-6,raw.index(b"PK\x01\x02"))
        with zipfile.ZipFile(io.BytesIO(raw)) as archive:
            self.assertEqual(archive.getinfo(name).extra,b"")
            self.assertEqual(archive.read(name),b"fixture")
        self.assertNotEqual(privacy.canonical_zip(fixture),raw)

    source = {"GITHUB_SHA": "a" * 40, "GITHUB_REPOSITORY": "stslex/ryoku-sprint",
              "GITHUB_EVENT_NAME": "push", "GITHUB_REF": "refs/heads/master"}

    def test_public_master_ancestry(self):
        commit = self.source["GITHUB_SHA"]
        repo = dict(full_name=self.source["GITHUB_REPOSITORY"], visibility="public", default_branch="master")
        comparison = dict(status="ahead", merge_base_commit=dict(sha=commit))
        with patch.dict("os.environ", self.source), patch.object(publish, "gh") as gh, \
                patch.object(publish, "api", return_value=comparison) as api:
            gh.return_value = json.dumps(repo)
            for status in ("ahead", "identical"):
                comparison["status"] = status
                self.assertEqual(publish.release_commit(), commit)
            api.assert_called_with("compare/" + commit + "...master?per_page=1")
            for status in ("behind", "diverged"):
                comparison["status"] = status
                with self.assertRaises(privacy.Blocked): publish.release_commit()
            comparison["status"] = "ahead"
            comparison["merge_base_commit"]["sha"] = "b" * 40
            with self.assertRaises(privacy.Blocked): publish.release_commit()
            comparison["merge_base_commit"]["sha"] = commit
            for change in (dict(visibility="private"), dict(full_name="another/project"),
                           dict(default_branch="other")):
                gh.return_value = json.dumps(dict(repo, **change))
                with self.assertRaises(privacy.Blocked): publish.release_commit()

    def test_reject_other_contexts_before_network(self):
        for change in (dict(GITHUB_REF="refs/heads/feature"), dict(GITHUB_REPOSITORY="another/project"),
                       dict(GITHUB_EVENT_NAME="pull_request"), dict(GITHUB_EVENT_NAME="workflow_dispatch"),
                       dict(GITHUB_SHA="master")):
            with patch.dict("os.environ", dict(self.source, **change)), patch.object(publish, "gh") as gh:
                with self.assertRaises(privacy.Blocked): publish.release_commit()
                gh.assert_not_called()

    def test_first_release_targets_tested_commit(self):
        version = "0.8.1"
        tag = "macos-v" + version
        commit = self.source["GITHUB_SHA"]
        bot = {"login": "github-actions[bot]"}
        repo = {"visibility": "public", "full_name": privacy.PUBLIC, "default_branch": "master"}
        with tempfile.TemporaryDirectory() as temp:
            folder = Path(temp)
            name = "Sprint-0.8.1-arm64.zip"
            (folder / name).write_bytes(b"fixture")
            fields = dict(arch="arm64", minOS="26.0", name=name, version=version,
                          sha256=privacy.digest(b"fixture"))
            (folder / "manifest.json").write_text(json.dumps(fields, sort_keys=True, separators=(",", ":")))
            (folder / "manifest.sig").write_bytes(bytes(64))
            hashes = publish.local_payload(folder, version)
            approval = privacy.digest(json.dumps(hashes, sort_keys=True).encode())
            draft = dict(id=1, name="Sprint " + version, tag_name=tag, target_commitish=commit,
                         draft=True, prerelease=False, body=privacy.notes(version), author=bot,
                         assets=[dict(name=k, digest=v, uploader=bot) for k, v in hashes.items()])
            ref = dict(ref="refs/tags/" + tag, object=dict(type="commit", sha=commit))
            responses = {
                "compare/" + commit + "...master?per_page=1": dict(status="identical", merge_base_commit=dict(sha=commit)),
                "git/matching-refs/tags/" + tag: [],
                "git/ref/tags/" + tag: ref,
                "releases/tags/" + tag: dict(draft, draft=False),
            }
            with patch.dict("os.environ", dict(self.source, SPRINT_APPROVED=approval)), \
                    patch.object(publish, "gh", return_value=json.dumps(repo)) as gh, \
                    patch.object(publish, "api", side_effect=responses.__getitem__), \
                    patch.object(publish, "release_list", side_effect=[[], [draft]]):
                publish.publish(folder, version)
            self.assertEqual(len(gh.call_args_list), 4)
            inspect, create, make_tag, promote = [c.args for c in gh.call_args_list]
            self.assertEqual(inspect, ("api", "repos/" + privacy.PUBLIC))
            self.assertEqual(create[:8], ("release", "create", tag, "--repo", privacy.PUBLIC,
                                          "--target", commit, "--draft"))
            self.assertEqual({Path(p).name for p in create[-3:]}, set(hashes))
            self.assertEqual(make_tag, ("api", "--method", "POST", "repos/" + privacy.PUBLIC + "/git/refs",
                                        "-f", "ref=refs/tags/" + tag, "-f", "sha=" + commit))
            self.assertEqual(promote, ("release", "edit", tag, "--repo", privacy.PUBLIC,
                                       "--draft=false", "--latest=true"))

    def test_release_order_and_tamper(self):
        commit = self.source["GITHUB_SHA"]
        publisher = dict(login="github-actions[bot]")
        ref = dict(ref="refs/tags/macos-v0.8.12",object=dict(type="commit",sha=commit))
        version = "0.8.12"
        def metadata(path):
            if path.startswith("git/matching-refs/"): return [ref]
            if path.startswith("git/ref/"): return ref
            if path == "releases/42": return complete
            if path.startswith("releases/tags/"): return dict(complete,draft=False)
            self.fail("unexpected request")

        with tempfile.TemporaryDirectory() as temp:
            folder = Path(temp)
            name = "Sprint-0.8.12-arm64.zip"
            archive = folder / name
            archive.write_bytes(b"fixture")
            fields = dict(arch="arm64",minOS="26.0",name=name,version=version,
                          sha256=privacy.digest(archive.read_bytes()))
            (folder/"manifest.json").write_text(json.dumps(fields,sort_keys=True,separators=(",",":")))
            (folder/"manifest.sig").write_bytes(bytes(64))
            hashes = publish.local_payload(folder,version)
            expected = privacy.digest(json.dumps(hashes,sort_keys=True).encode())
            entry = dict(id=42,name="Sprint "+version,tag_name="macos-v"+version,body=privacy.notes(version),
                         target_commitish=commit,draft=True,prerelease=False,
                         author=publisher,assets=[dict(name=k,digest=v,uploader=publisher) for k,v in hashes.items()])
            newer = dict(tag_name="macos-v0.8.13",draft=False,prerelease=False)
            with patch.dict("os.environ",{"SPRINT_APPROVED":expected}), \
                patch.object(publish,"release_commit",return_value=commit), \
                patch.object(publish,"gh") as gh, patch.object(publish,"api",side_effect=metadata), \
                patch.object(publish,"release_list",return_value=[newer,entry]):
                entry["target_commitish"] = "b"*40
                with self.assertRaises(privacy.Blocked): publish.publish(folder,version)
                gh.assert_not_called()
                entry["target_commitish"] = commit
                ref["object"]["sha"] = "b"*40
                with self.assertRaises(privacy.Blocked): publish.publish(folder,version)
                gh.assert_not_called()
                ref["object"]["sha"] = commit
                complete = dict(entry)
                entry["assets"] = entry["assets"][:1]
                entry["author"] = dict(login="someone-else")
                with self.assertRaises(privacy.Blocked): publish.publish(folder,version)
                gh.assert_not_called()
                entry["author"] = publisher
                entry["assets"] = [dict(complete["assets"][0],uploader=dict(login="someone-else"))]
                with self.assertRaises(privacy.Blocked): publish.publish(folder,version)
                gh.assert_not_called()
                entry["assets"] = complete["assets"][:1]
                publish.publish(folder,version)
                self.assertEqual(gh.call_args_list[0].args[:2],("release","upload"))
                self.assertIn("--latest=false",gh.call_args.args)
                entry["assets"] = complete["assets"]
                entry["draft"] = False
                gh.reset_mock()
                publish.publish(folder,version)
                gh.assert_not_called()
                archive.write_bytes(b"swapped")
                with self.assertRaises(privacy.Blocked): publish.publish(folder,version)
                gh.assert_not_called()

if __name__ == "__main__":
    unittest.main()
