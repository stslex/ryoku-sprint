# Sprint

Click the Sprint indicator to open the panel. The header has quick filters, notification history and settings. Click an issue, subtask, pull request or session to inspect it. Use the action inside the expanded row to open the chat, issue or build. The bell shows results ready for review alongside recent events.

## Install and connect

Install the CLI and the plugin together with the parent project's `install.sh`. The plugin runs `~/.local/bin/sprintctl watch` and reads its JSON output. QML keeps the current dashboard in memory. The CLI saves display preferences and local session markers in `sprintctl/ui.json` under the user's configuration directory.

Open **Settings → Connections** and choose a service. Search the local MCP configuration, select an entry and verify its destination. You can also enter a username and API token manually. Display settings take effect immediately. Sprint asks for confirmation before checking a connection and saves it to the system keyring only after verification. For an environment variable reference, it stores the variable name.

## Access and capabilities

- The CLI uses curl to make HTTPS GET requests to the configured Jira, Bitbucket Server or Data Center, and Jenkins services. For Jenkins MCP, confirming the selection allows the CLI to start the chosen local client and call `getStatus` and `getBuild` over standard input and output. The client handles authentication.
- When agent tracking is enabled, the CLI reads local session indexes with SQLite, Claude Code metadata, Codex state and `agent-routes bar --details`. It checks Git branches with `git` and process names with `ps`. Agent Routes identifies delegated work. Counters exclude nested sessions.
- The archive button acts on all visible results ready for review. You can undo the operation. Read and archive markers belong to Sprint.
- On niri, Sprint can focus Antigravity Hub with `niri msg`. Opening a chat launches its client or runs the client's resume command in kitty.
- Set an approval threshold in the pull request settings. You can opt into desktop notifications via `notify-send` for reaching the threshold and other events.
- Optional quota checks use the local Codex server and `agy usage --json`. A client may contact its provider. You can disable agent polling entirely.

Sprint runs without privileged commands. See the project README for per-client capabilities and limits.
