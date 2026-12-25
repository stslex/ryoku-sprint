#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
ryoku plugin validate ./ryoku-sprint

data=${XDG_DATA_HOME:-"$HOME/.local/share"}
lib=$data/sprintctl
bin=$HOME/.local/bin
# With Home Manager, only refresh the user-owned Ryoku widget. Use the
# active generation's QML so that its protocol matches the running CLI.
package="$lib/current"
if [[ $(readlink "$bin/sprintctl" || true) == /nix/store/*-home-manager-files/* ]]; then
    executable=$(readlink -f "$bin/sprintctl")
    package=${executable%/bin/sprintctl}
else
    mkdir -p "$bin" "$lib"
    if [[ -e "$bin/sprintctl" || -L "$bin/sprintctl" ]]; then
        if [[ $(readlink "$bin/sprintctl" || true) != "$lib/current/bin/sprintctl" ]]; then
            echo "Уже существует другая установка sprintctl в $bin" >&2
            exit 1
        fi
    fi
    # The out-link retains the GTK closure across Nix GC.
    nix --extra-experimental-features 'nix-command flakes' build .#sprintctl --out-link "$lib/current" "$@"
    # Both links follow the active generation. Keep user-owned overrides intact.
    for entry in applications/sprintctl.desktop icons/hicolor/scalable/apps/sprintctl.svg; do
        link="$data/$entry"
        if [[ ! -e "$link" && ! -L "$link" ]]; then
            mkdir -p "${link%/*}"
            ln -s "$package/share/$entry" "$link"
        fi
    done
    ln -sfn "$lib/current/bin/sprintctl" "$bin/sprintctl"
fi
ryoku plugin validate "$package/share/ryoku/ryoku-sprint"
# The Ryoku CLI requires removing the previous receipt before reinstalling.
if ryoku plugin list --json | jq -e 'any(.[]; .id == "ryoku-sprint")' >/dev/null; then
    settings=${XDG_CONFIG_HOME:-"$HOME/.config"}/ryoku/plugins.json
    if [[ -f "$settings" ]] && jq -e 'any(.. | objects; .["ryoku-sprint"]?.settings.showAgents == false)' "$settings" >/dev/null; then
        "$bin/sprintctl" migrate-agents-off
    fi
    # Allow Orpheus to unload the old service before it sees the new receipt.
    # Back-to-back writes to plugins.json can be coalesced by the file watcher.
    old_watch=$(pgrep -o -u "$UID" -x -f "$bin/sprintctl watch( --legacy-agents-off)?" || true)
    ryoku plugin remove ryoku-sprint
    if [[ -n "$old_watch" ]]; then
        for ((i = 0; i < 40; ++i)); do
            kill -0 "$old_watch" 2>/dev/null || break
            sleep .1
        done
    fi
fi
PATH="$bin:$PATH" ryoku plugin add "$package/share/ryoku/ryoku-sprint" --bar --yes
printf '%s\n' 'Sprint установлен. Откройте виджет и нажмите «Настроить подключения».'
