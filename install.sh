#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
ryoku plugin validate ./ryoku-sprint

lib=${XDG_DATA_HOME:-"$HOME/.local/share"}/sprintctl
bin=$HOME/.local/bin
mkdir -p "$bin" "$lib"
if [[ -e "$bin/sprintctl" || -L "$bin/sprintctl" ]]; then
    if [[ $(readlink "$bin/sprintctl" || true) != "$lib/current/bin/sprintctl" ]]; then
        echo "Уже существует другая установка sprintctl в $bin" >&2
        exit 1
    fi
fi
# The out-link retains the complete WebKit/GTK closure across Nix GC.
nix-build ./default.nix --out-link "$lib/current" "$@"
ln -sfn "$lib/current/bin/sprintctl" "$bin/sprintctl"
# The Ryoku CLI requires removing the previous receipt before reinstalling.
if ryoku plugin list --json | jq -e 'any(.[]; .id == "ryoku-sprint")' >/dev/null; then
    ryoku plugin remove ryoku-sprint
fi
PATH="$bin:$PATH" ryoku plugin add "$PWD/ryoku-sprint" --bar --yes
printf '%s\n' 'Sprint установлен. Откройте виджет и нажмите «Настроить подключения».'
