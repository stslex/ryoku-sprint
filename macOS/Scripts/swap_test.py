"""Exercise LaunchServices and rollback with two disposable signed bundles.

The app and installer are real. Replace only the worker with a local fixture
that never opens the user's keychain, indexes, or network connections.
"""
import fcntl
import hashlib
import os
from pathlib import Path
import plistlib
import shutil
import signal
import subprocess as sp
import sys
import tempfile
import time

def wait_for(predicate, seconds):
    end = time.monotonic() + seconds
    while not predicate():
        if time.monotonic() > end:
            raise TimeoutError("Update handoff timed out")
        time.sleep(0.15)

def fixture(bundle, version, healthy):
    plist = bundle / "Contents/Info.plist"
    data = plistlib.loads(plist.read_bytes())
    data.update(CFBundleShortVersionString=version, CFBundleVersion=version, SprintUpdateKey="")
    plist.write_bytes(plistlib.dumps(data))
    binary = bundle / "Contents/MacOS/sprintctl"
    binary.unlink()
    binary.write_text("""#!/bin/sh
set -eu
cd "$(dirname "$0")/../../.."
echo "$PPID" >> ./started
echo '{"generation":1,"options":{"showAgents":false},"jira":{"rows":[]},"bitbucket":{"rows":[]},"feed":{"rows":[]}}'
""" + ("""while read -r line; do
    case "$line" in
      quit) exit 0 ;;
      *health*) echo '{"connections":{"id":0,"ok":true,"healthy":true}}' ;;
    esac
done
""" if healthy else "exit 1\n"))
    binary.chmod(0o755)
    sp.run(["codesign","-f","-s","-",binary],check=True)
    sp.run(["codesign","-f","-s","-",bundle],check=True)

def exercise(archive, failure):
    with tempfile.TemporaryDirectory() as temp:
        root = Path(temp).resolve()
        if str(root).startswith(("/private/var/", "/private/tmp/")):
            root = Path(str(root).removeprefix("/private"))
        app = root / "Sprint.app"
        sp.run(["ditto","-x","-k",archive,root], check=True)
        workspace = root / (".sprint-update-" + hashlib.sha256(str(app).encode()).hexdigest()[:24])
        transaction = workspace / "transaction"
        workspace.mkdir(mode=0o700)
        transaction.mkdir(mode=0o700)
        target = transaction / "Sprint.app"
        if not failure:
            installer = app / "Contents/MacOS/SprintInstaller"
            args = [installer,"recover",app,"0.0.0"]
            (transaction/"update.zip").write_bytes(b"partial")
            fd = os.open(workspace,os.O_RDONLY)
            try:
                fcntl.flock(fd,fcntl.LOCK_EX)
                assert sp.run(args,timeout=5).returncode == 1
                assert (transaction/"update.zip").is_file()
            finally:
                os.close(fd)
            sp.run(args,check=True,timeout=5)
            assert not transaction.exists()
            transaction.mkdir(mode=0o700)
            shutil.copytree(app, target)
            fixture(app,"1.0.1",True)
            fixture(target,"1.0.0",True)
            (transaction/"commit").touch()
            (transaction/"staged").write_text("1.0.1")
            (workspace/"rejected").write_text("1.0.1")
            assert sp.run(args,timeout=5).returncode == 2
            assert not transaction.exists()
            assert plistlib.loads((app/"Contents/Info.plist").read_bytes())["CFBundleShortVersionString"]=="1.0.0"
            transaction.mkdir(mode=0o700)
            print("Passed active lock, interrupted download and interrupted swap recovery",flush=True)
        shutil.copytree(app, target)
        fixture(app,"1.0.0",True)
        fixture(target,"1.0.1",not failure)
        (transaction/"staged").write_text("1.0.1")
        # A separate, short-lived process emulates the old UI at handoff.
        try:
            sp.run([sys.executable, "-c", """
import os,subprocess,sys,time
from pathlib import Path
app, tx = map(Path,sys.argv[1:])
process = subprocess.Popen([app/'Contents/MacOS/SprintInstaller','install',app,'1.0.1',str(os.getpid())])
for _ in range(150):
    if (tx/'waiting').exists():
        (tx/'commit').touch()
        sys.exit(0)
    if process.poll() is not None: break
    time.sleep(.1)
sys.exit(1)
""",app,transaction],check=True)
            wait_for(lambda: not transaction.exists(),115)
            wait_for(lambda: (root/"started").exists() and len((root/"started").read_text().splitlines()) >= (2 if failure else 1),15)
            current = plistlib.loads((app/"Contents/Info.plist").read_bytes())
            assert current["CFBundleShortVersionString"] == ("1.0.0" if failure else "1.0.1")
            assert (workspace/"rejected").exists() == failure
            print("Passed", "rollback" if failure else "restart",flush=True)
        finally:
            if (root/"started").is_file():
                for pid in (root/"started").read_text().splitlines():
                    if not pid.isdecimal(): continue
                    run = sp.run(["ps","-p",pid,"-o","comm="],capture_output=True,text=True)
                    if run.returncode == 0 and Path(run.stdout.strip()).resolve() == (app/"Contents/MacOS/Sprint").resolve():
                        os.kill(int(pid),signal.SIGTERM)

if __name__ == "__main__":
    for failure in (False,True):
        exercise(sys.argv[1],failure)
