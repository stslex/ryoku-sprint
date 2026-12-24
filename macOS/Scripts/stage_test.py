"""Exercise the actual helper against the packaged binaries without swapping a user's app."""
import hashlib
import pathlib
import plistlib
import shutil
import subprocess
import sys
import tempfile
import zipfile

archive = pathlib.Path(sys.argv[1]).resolve()
version = archive.name.removeprefix("Sprint-").removesuffix("-arm64.zip")
with tempfile.TemporaryDirectory() as temp:
    root = pathlib.Path(temp).resolve()
    # Match Foundation's standardizedFileURL spelling for /tmp and /var.
    if str(root).startswith(("/private/var/", "/private/tmp/")):
        root = pathlib.Path(str(root).removeprefix("/private"))
    app = root / "Sprint.app"
    installer = app / "Contents/MacOS/SprintInstaller"
    installer.parent.mkdir(parents=True)
    with zipfile.ZipFile(archive) as source:
        installer.write_bytes(source.read("Sprint.app/Contents/MacOS/SprintInstaller"))
    installer.chmod(0o755)
    (app / "Contents/Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier":"io.github.stslex.RyokuSprint",
        "CFBundleShortVersionString":"0.0.0"
    }))
    key = hashlib.sha256(str(app).encode()).hexdigest()[:24]
    workspace = root / (".sprint-update-" + key)
    transaction = workspace / "transaction"
    workspace.mkdir(mode=0o700)
    transaction.mkdir(mode=0o700)
    shutil.copyfile(archive, transaction / "update.zip")
    digest = hashlib.sha256(archive.read_bytes()).hexdigest()
    subprocess.run([installer, "stage", app, version, digest, "26.0"],check=True,timeout=60)
    staged = transaction/"Sprint.app"
    subprocess.run(["codesign", "--verify", "--deep", "--strict", staged],check=True)
    if (transaction / "staged").read_text() != version:
        raise SystemExit("Incorrect staged version")
    print("Verified staged application",version)
