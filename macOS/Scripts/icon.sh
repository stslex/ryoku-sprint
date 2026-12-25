#!/bin/bash
# Regenerate the reviewed icon assets on macOS after editing the shared SVG.
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
icon="$work/Sprint.icon"
mkdir -p "$icon/Assets" "$work/out" macOS/Resources
cp macOS/Scripts/icon.json "$icon/icon.json"

# Icon Composer supplies its own mask and edge lighting. Fill the canvas with
# the same artwork as the standalone SVG without applying the tile twice.
for variant in dark light; do
    filename=assets/sprint.svg
    if [[ $variant == light ]]; then filename=assets/sprint-light.svg; fi
    sed -e 's/viewBox="0 0 1024 1024"/viewBox="100 100 824 824"/' \
        -e 's|<path id="tile".*/>|<rect id="tile" x="100" y="100" width="824" height="824"/>|' \
        -e '/href="#tile" transform=/d' "$filename" > "$work/$variant.svg"
    sips -s format png "$work/$variant.svg" --out "$icon/Assets/$variant.png" >/dev/null
done

xcrun actool "$icon" --compile "$work/out" --app-icon Sprint --platform macosx \
    --minimum-deployment-target 26.0 --target-device mac --output-partial-info-plist "$work/info.plist" \
    --output-format human-readable-text --warnings --notices
assetutil --info "$work/out/Assets.car" | python3 -c '
import json, sys
assets = json.load(sys.stdin)
themes = {r.get("Appearance") for r in assets if r.get("AssetType") == "IconImageStack" and r["Name"] == "Sprint"}
layers = {r.get("Name") for r in assets if r.get("AssetType") == "Image"}
if not ({"NSAppearanceNameAqua", "NSAppearanceNameDarkAqua"} <= themes
        and {"Sprint_Assets/light", "Sprint_Assets/dark"} <= layers):
    sys.exit("Missing a Sprint icon appearance or source layer")
'
install -m 644 "$work/out/Sprint.icns" "$work/out/Assets.car" macOS/Resources/
shasum -a 256 macOS/Resources/Sprint.icns macOS/Resources/Assets.car
