#!/usr/bin/env bash
# Run with Ryoku PluginKit installed. Never start the live watcher.
set -euo pipefail
cd "$(dirname "$0")/.."
unset SPRINT_LIVE SPRINT_INTERACTIVE
export QML_IMPORT_PATH="$HOME/.local/lib/qt6/qml${QML_IMPORT_PATH:+:$QML_IMPORT_PATH}"
export QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software
out=$(mktemp -d)
export XDG_RUNTIME_DIR="$out"
for scale in 1 1.25 1.5; do
    export SPRINT_SCALE="$scale" SPRINT_PREVIEW="$out/$scale"
    mkdir -p "$SPRINT_PREVIEW"
    log="$SPRINT_PREVIEW/preview.log"
    if ! timeout 18 qs --no-color -p "$PWD/Preview.qml" > "$log" 2>&1 ||
        grep -Eq 'ERROR|Error:|Binding loop|qml: (Lost|Notice|Save failed)' "$log" ||
        ! awk '/Sprint view/ {
            if (!n) {w=$6; h=$7}
            if ($5!=n || w!=$6 || h!=$7 || h>640 || h<1 || w<1) bad=1
            n++
        } END { exit (bad || n!=9) }' "$log"; then
        cat "$log" >&2
        exit 1
    fi
    for step in {0..8}; do test -s "$SPRINT_PREVIEW/$step.png"; done
    echo "Passed at scale $scale ($SPRINT_PREVIEW)"
done
