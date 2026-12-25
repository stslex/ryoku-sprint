#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
if [[ -n "${CI+x}" || -n "${GITHUB_ACTIONS+x}" ]]; then
    echo "Sprint Preview is local only." >&2
    exit 1
fi

export SPRINT_MOCKS=1
args=(--package-path macOS --configuration debug --scratch-path macOS/.build/preview)
swift build "${args[@]}" --product SprintPreview
bin=$(swift build "${args[@]}" --show-bin-path)
app="macOS/dist/Sprint Preview.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 644 macOS/Resources/Sprint.icns macOS/Resources/Assets.car "$app/Contents/Resources/"
install -m 755 "$bin/SprintPreview" "$app/Contents/MacOS/SprintPreview"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
    <key>CFBundleLocalizations</key><array><string>ru</string><string>en</string></array>
    <key>CFBundleIconName</key><string>Sprint</string>
    <key>CFBundleIconFile</key><string>Sprint.icns</string>
    <key>CFBundleName</key><string>Sprint Preview</string>
    <key>CFBundleDisplayName</key><string>Sprint Preview</string>
    <key>CFBundleExecutable</key><string>SprintPreview</string>
    <key>CFBundleIdentifier</key><string>io.github.stslex.RyokuSprint.Preview</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.0.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>26.0</string>
</dict></plist>
PLIST
codesign --force --sign - "$app"
codesign --verify --strict "$app"
# The preview is rebuilt in place. Let Launch Services notice changes to its icon.
touch "$app"
if [[ "${1:-}" != --build-only ]]; then open "$app"; fi
