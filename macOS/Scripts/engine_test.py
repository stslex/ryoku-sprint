"""Black-box test of the bundled engine on an unconfigured macOS account."""
import json
import os
from pathlib import Path
import selectors
import subprocess as sp
import sys
import tempfile
import time

def observe(proc):
    with selectors.DefaultSelector() as selector:
        selector.register(proc.stdout,selectors.EVENT_READ)
        if not selector.select(10):
            raise TimeoutError("Missing worker snapshot")
        line = proc.stdout.readline()
        if not line or b"synthetic-token" in line:
            raise RuntimeError("Unexpected response from worker")
        return json.loads(line)

def run(archive):
    # HOME isolates preferences but does not create a separate login keychain.
    result = sp.run(["/usr/bin/security","find-generic-password","-s","sprintctl","-a","connections-v1"],
                    stdout=sp.DEVNULL,stderr=sp.DEVNULL)
    if result.returncode != 44:
        raise SystemExit("Engine test needs a fresh account without stored connections")
    with tempfile.TemporaryDirectory(dir="/tmp",prefix="sprint-"+"x"*65) as temp:
        path = Path(temp)
        sp.run(["ditto","-x","-k",archive,path],check=True)
        worker = path/"Sprint.app/Contents/MacOS/sprintctl"
        env = dict(HOME=temp,PATH="/usr/bin:/bin:/usr/sbin:/sbin",TMPDIR=temp)
        keychain = sp.run(["/usr/bin/security","default-keychain","-d","user"],env=env,
                          capture_output=True).returncode == 0
        proc = sp.Popen([worker,"watch"],stdin=sp.PIPE,stdout=sp.PIPE,env=env,bufsize=0)
        try:
            def command(line):
                proc.stdin.write((line+"\n").encode())
                return observe(proc)
            start = observe(proc)
            assert not start["configured"], "Unexpected saved service"
            assert bool(start.get("error")) != keychain, "Unexpected keychain state"
            assert (path/"Library/Application Support/sprintctl/profiles/owner.lock").is_file()
            duplicate = sp.run([worker,"watch"],env=env,stdin=sp.DEVNULL,stdout=sp.DEVNULL,
                               stderr=sp.DEVNULL,timeout=10)
            assert duplicate.returncode != 0
            assert command('connections {"id":0,"op":"health"}')["connections"]["ok"] == keychain
            snapshot = command('connections {"id":3,"op":"snapshot"}')["connections"]
            assert snapshot["ok"] == keychain
            if keychain:
                assert set(snapshot["services"]) == {"jira", "bitbucket", "jenkins"}
                assert all(not service["configured"] for service in snapshot["services"].values())
            else:
                assert "services" not in snapshot
            assert command('connections {"id":1,"op":"list"}')["connections"]["ok"] == keychain
            invalid = command('connections {"id":2,"op":"save","service":"jira","address":"bad","token":"synthetic-token"}')
            assert not invalid["connections"]["ok"]
            if not keychain:
                assert "связку ключей" in invalid["connections"]["message"]
            assert command('patch {"showAgents":false,"approvalTarget":7}')["options"]["approvalTarget"] == 7
            assert command("hide-agents")["feed"]["rows"] == []
            assert command("setup") == {"setup":True}
            proc.stdin.write(b"quit\n")
            assert proc.wait(timeout=5) == 0
            print("Passed bundled watch, settings, single-instance lock, redaction and shutdown")
        finally:
            if proc.poll() is None:
                proc.kill()
                proc.wait()
        # Use the actual, unchanged app and worker together. The preferences
        # saved above disable agent polling in this isolated home.
        config = path/"Library/Application Support/sprintctl/ui.json"
        assert json.loads(config.read_bytes())["options"]["showAgents"] is False
        app = sp.Popen([worker.with_name("Sprint"),"--background","-SprintAutomaticUpdateChecks","NO"],
                       env=env,stdout=sp.DEVNULL,stderr=sp.DEVNULL)
        try:
            for attempt in range(100):
                if app.poll() is not None:
                    raise RuntimeError("Bundled app terminated")
                if sp.run(["/usr/bin/pgrep","-P",str(app.pid),"-x","sprintctl"],capture_output=True).returncode == 0:
                    break
                time.sleep(.1)
            else:
                raise TimeoutError("App did not launch bundled watch")
            time.sleep(1)
            # A second watch must still fail while the application owns it.
            duplicate = sp.run([worker,"watch"],env=env,stdin=sp.DEVNULL,stdout=sp.DEVNULL,
                               stderr=sp.DEVNULL,timeout=10)
            assert duplicate.returncode != 0 and app.poll() is None
            print("Passed bundled Sprint.app and real worker launch")
        finally:
            if app.poll() is None:
                app.terminate()
                app.wait(timeout=10)

if __name__ == "__main__":
    run(sys.argv[1])
