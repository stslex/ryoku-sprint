#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
version=${1:-0.0.0}
[[ $version =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] || exit 2
[[ $(uname -sm) == 'Darwin arm64' ]] || { echo 'Build on Apple Silicon.' >&2; exit 1; }
export MACOSX_DEPLOYMENT_TARGET=26.0
export CARGO_TARGET_DIR="$PWD/target"
# rustc uses the last matching prefix. Keep the checkout mapping last,
# even when the checkout is inside HOME. Preserve spaces in paths.
sysroot=$(rustc --print sysroot)
printf -v CARGO_ENCODED_RUSTFLAGS '%s\x1f%s\x1f%s\x1f%s' \
    "--remap-path-prefix=$HOME=build" \
    "--remap-path-prefix=${CARGO_HOME:-$HOME/.cargo}=dependencies" \
    "--remap-path-prefix=$sysroot=toolchain" \
    "--remap-path-prefix=$PWD=."
export CARGO_ENCODED_RUSTFLAGS
# Preserve compiler metadata in host-side proc macros, strip the shipped binary.
cargo build --release --locked --bin sprintctl --config 'profile.release.build-override.strip="none"'
swift build --package-path macOS -c release -debug-info-format none -Xswiftc -file-prefix-map -Xswiftc "$PWD=."
out=macOS/dist
mkdir -p "$out"
stage=$(mktemp -d "$out/build.XXXXXX")
trap 'rm -rf "$stage"' EXIT
# The staging directory remains private. Archive modes must be identical
# under a restrictive developer umask and the standard CI umask.
umask 022
app="$stage/Sprint.app"
bin="$app/Contents/MacOS"
mkdir -p "$bin" "$app/Contents/Resources"
install -m 644 LICENSE "$app/Contents/Resources/LICENSE"
install -m 644 macOS/Resources/Sprint.icns macOS/Resources/Assets.car "$app/Contents/Resources/"
install -m 755 target/release/sprintctl "$bin/"
for name in Sprint SprintInstaller; do
    install -m 755 "macOS/.build/release/$name" "$bin/"
    strip -x "$bin/$name"
done
for name in SprintInstaller sprintctl; do
    codesign --force --sign - --identifier "io.github.stslex.RyokuSprint.$name" "$bin/$name"
done
python3 - "$app" "$version" <<'PY'
import os, sys, plistlib, base64
app, version = sys.argv[1:]
key = os.environ.get("SPRINT_UPDATE_KEY", "")
if key and len(base64.b64decode(key, validate=True)) != 32:
    raise ValueError("Invalid public key")
with open(app + "/Contents/Info.plist", "wb") as file:
    plistlib.dump(dict(CFBundleName="Sprint",CFBundleDisplayName="Sprint",
        CFBundleIconName="Sprint", CFBundleIconFile="Sprint.icns",
        CFBundleDevelopmentRegion="ru", CFBundleLocalizations=["ru","en"], CFBundleExecutable="Sprint",
        CFBundleIdentifier="io.github.stslex.RyokuSprint", CFBundlePackageType="APPL",
        CFBundleShortVersionString=version,CFBundleVersion=version,
        LSMinimumSystemVersion="26.0",LSUIElement=True, NSHighResolutionCapable=True,
        NSAppleEventsUsageDescription="Sprint открывает Terminal для выбранной вами сессии.",
        SprintUpdateKey=key), file)
PY
codesign --force --sign - "$app"
codesign --verify --deep --strict --verbose=2 "$app"
archive="$stage/Sprint-$version-arm64.zip"
# Fresh, regular files only. No Finder metadata, extra fields or archive comments.
python3 - "$stage" "$archive" <<'PY'
import pathlib, sys, zipfile
stage = pathlib.Path(sys.argv[1])
with zipfile.ZipFile(sys.argv[2], "w", compression=zipfile.ZIP_DEFLATED) as z:
    for file in sorted((stage / "Sprint.app").rglob("*")):
        if file.is_symlink(): raise ValueError("Unexpected symlink")
        if file.is_file():
            entry = zipfile.ZipInfo(str(file.relative_to(stage)))
            entry.external_attr = (file.stat().st_mode & 0xffff) << 16
            z.writestr(entry,file.read_bytes(),compress_type=zipfile.ZIP_DEFLATED)
PY
python3 -B macOS/Scripts/privacy.py "$archive" "$version" >&2
mv "$archive" "$out/"
echo "$out/Sprint-$version-arm64.zip"
