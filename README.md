<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/sprint.svg">
  <img align="right" src="assets/sprint-light.svg" width="104" alt="">
</picture>

# Sprint

[![Sprint macOS](https://github.com/stslex/ryoku-sprint/actions/workflows/macos.yml/badge.svg)](https://github.com/stslex/ryoku-sprint/actions/workflows/macos.yml)
[![Build Sprint on Linux](https://github.com/stslex/ryoku-sprint/actions/workflows/flake.yml/badge.svg)](https://github.com/stslex/ryoku-sprint/actions/workflows/flake.yml)

Sprint brings Jira issues, Bitbucket pull requests, build results and local coding agents into one panel on **macOS** and **Linux**. Open it to see which builds failed and which agents need a reply. Agent tracking works without any service accounts.

[Install on macOS](docs/MACOS.md#install) · [Install on Linux](#install) · [Screenshots](#screenshots) · [Connect services](#connect) · [Panel controls](#controls) · [Agents](#agents) · [Development](#ci) · [Troubleshooting](#help)

<p align="center">
  <picture>
    <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/panel-still.webp">
    <img src="docs/media/panel.webp" width="520" alt="Sprint on macOS, following a failed build from TASK-3322 to its pull request, then checking a running Codex session">
  </picture>
</p>

<p align="center">
  <a href="https://github.com/stslex/ryoku-sprint/raw/refs/heads/master/docs/media/Sprint.mp4">Download the macOS demo in full resolution</a> · MP4 · 1040 × 1292 · 10 seconds
</p>

The build for `TASK-3322` failed and an agent needs a reply. Sprint links both to the same Jira issue and counts it once under **Needs attention**. The demo and screenshots use fictional data.

## Get started

| Platform | Install | Open Sprint |
| --- | --- | --- |
| macOS 26+ · Apple Silicon | Download the arm64 ZIP from [Releases](https://github.com/stslex/ryoku-sprint/releases). [Verify the first download](docs/MACOS.md#install) before opening it. | Open Sprint to show **Settings**. Click the menu bar counters to open the panel. In **Overview**, choose **Island** to see counters around the camera cutout. |
| Linux · Ryoku Orpheus or QS Bar | [Install with Nix or Home Manager](#install). | Click the Sprint widget in the top bar. |

## Screenshots

On macOS, expand a **pull request** to see its approval count, open review tasks and the latest build. Expand an **agent** to see what it’s working on, how much context it has used and which Jira issue it belongs to.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/media/review-dark.webp">
    <img src="docs/media/review-light.webp" width="394" alt="PR 124 with one of two approvals, a failed build, two open review tasks and a link to TASK-3322">
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/media/session-dark.webp">
    <img src="docs/media/session-light.webp" width="394" alt="Codex working on TASK-3308 with its current step, token count, elapsed time and context usage">
  </picture>
</p>

Hover over the **Island** to check quota, active sessions and unread events. Click to open the full panel.

<p align="center">
  <img src="docs/media/island-expanded.webp" width="520" alt="Expanded Island showing 72% Codex quota remaining, two active sessions and three events including a failed build">
</p>

[Choose your counters and language](#controls) · [Agent settings](#agents) · [Try Sprint Preview without accounts](docs/MACOS.md#preview)

<details>
<summary>Watch the island expand and return to the menu bar · 5 seconds</summary>

<p align="center">
  <img src="docs/media/island.webp" width="520" alt="The island expands on hover to show quota, sessions and notifications, opens the panel and closes again">
</p>

</details>

<a id="connect"></a>
## Connect a service

Open the gear, choose **Connections** and click **Connect** beside Jira, Bitbucket or Jenkins. Each connection is optional.

1. Choose **Search MCP** on macOS or **Найти в MCP** on Linux. Pick the entry by client, name and address. If it has no address, enter the HTTPS base URL including the application's path.
2. Check the destination and username. For manual setup, enter the address and API token yourself. Jenkins requires a username. Jira and Bitbucket use Basic authentication with a username and Bearer authentication without one.
3. On macOS, choose **Test and save** and confirm. On Linux, confirm the connection in the form. Sprint checks API access before saving the selected connection to the system keyring. Cancelling or failing verification preserves the previous connection.
4. Use **Test all** on macOS or **Проверить все** on Linux to check saved connections.

### MCP discovery

A search checks the current user's Codex, Claude Code, Gemini CLI, Antigravity, OpenCode and Claude Desktop configurations. Sprint reads `env` and `environment` inside `mcp_servers`, `mcpServers` and `mcp`.

- Token fields use a `JIRA_`, `BITBUCKET_` or `JENKINS_` prefix followed by `PERSONAL_TOKEN`, `PERSONAL_ACCESS_TOKEN`, `API_TOKEN` or `TOKEN`.
- References to service environment variables, including `env_vars`, store only the variable name. The variable must be available to Sprint. Importing a Jenkins token also requires `USERNAME`, `USER` or `EMAIL`.
- The selected record's `URL`, `BASE_URL` or `SERVER_URL` takes precedence over an old address on the form. Sprint shows the destination before sending credentials.

If a server name mentions the service or Atlassian, discovery can list explicit references to a file in the user's home directory through `envFile`, `env_file` or `--env-file`. Use an absolute path or a path starting with `~/`. Sprint reads the selected environment file only after you choose its row. Discovery never runs MCP commands or reuses the MCP server's own Authorization header.

### Local Jenkins MCP

For an MCP server named `jenkins` or `jenkins-…`, configure an absolute path to `~/.local/bin/<name>-mcp` without arguments or environment overrides. Use a trusted executable owned by your account. Group and other users must have no write permission.

Choose the local Jenkins MCP entry in the search results, enter the controller address and confirm that Sprint may start the client. A bare domain uses HTTPS. Sprint stores the alias and controller address in the keyring. The launcher handles authentication.

Sprint uses stdio to call `getStatus` and `getBuild`. On macOS, it also requests the URL of one accessible job using `getJobs` to check the controller before sending a build identifier. Sprint checks the URL and build number returned by Jenkins against the Bitbucket link. It retains Bitbucket's status if Jenkins is unreachable or the details disagree.

## Privacy and storage

- Rust stores server addresses, usernames and API tokens in the system keyring under `sprintctl / connections-v1`. Linux uses Secret Service and macOS uses Keychain. If storage is unavailable, saving fails. Sprint never falls back to a credentials file.
- The CLI sends HTTPS GET requests with curl. It passes URLs and headers over standard input and disables redirects.
- Older web sessions require a new API token. **Forget connections** (**Forget all** on macOS) deletes the keyring entry and legacy local site profiles. Revoke tokens at the service itself.
- The current model lives in memory. An unavailable service may show its last successful sync time. If an API returns a sign-in page, Sprint hides that service's rows. **Do not log the watch stream.** It contains private data and links. Links marked with arrows open through `xdg-open` on Linux or the default macOS browser, which has its own sessions and history.

<a id="install"></a>
## Install on Ryoku with Nix

Install Nix with nixpkgs, jq and a working Secret Service. Use a `topbarGlyph` host such as QS Bar or an Orpheus build with Sprint support. Configure placement under **Orpheus → Layout**. The panel command is `ryoku-shell ipc call orpheus sprint`.

<details>
<summary>View Linux settings from the previous release, before the icon update</summary>

![Sprint settings in Ryoku with the dark theme](docs/settings.png)

</details>

Clone the repository and run the installer from its root.

```sh
git clone https://github.com/stslex/ryoku-sprint.git
cd ryoku-sprint
./install.sh
```

### Declarative installation

Add the public source to your system flake.

```nix
inputs.ryoku-sprint = {
  url = "github:stslex/ryoku-sprint/master";
  inputs.nixpkgs.follows = "nixpkgs";
};
```

Add the module to the Home Manager configuration that receives `inputs`.

```nix
imports = [ inputs.ryoku-sprint.homeManagerModules.default ];
```

Run `nix flake update ryoku-sprint` to update only this input. Check the build and activate the intended generation using the host's normal procedure. Run `./install.sh` from the Sprint clone to refresh the plugin in Ryoku. Commit the updated `flake.lock` in the system repository. The system stays on that revision until you update the input again.

### Installed files and removal

The installer runs `nix build .#sprintctl`. To verify without installing, run `nix flake check`. To open settings, run `nix run . -- setup`. The flake exposes `default` and `sprintctl` packages, `devShells.default` and `homeManagerModules.default`. The module installs the CLI, desktop launcher and Sprint icon. After activation, running `./install.sh` preserves Home Manager's links and updates Ryoku's copy of the widget from `share/ryoku/ryoku-sprint`.

A standalone build uses `Cargo.lock`, GTK 3 and WebKitGTK 4.1. The link at `~/.local/bin/sprintctl` points to a build retained by `$XDG_DATA_HOME/sprintctl/current`. Ryoku installs the interface, manifest, preview and documentation with `ryoku plugin add`. Bump the manifest version for plugin changes. When migrating from 0.1, remove the old `~/.cache/ryoku/plugins/ryoku-sprint/snapshot.json`.

For a standalone installation, rerun `./install.sh` to update the plugin, launcher and icon. The launcher and GTK window use the `sprintctl` icon in the hicolor theme. Existing custom launcher and icon files are preserved.

To remove the plugin, first use **Forget connections** if desired, then run `ryoku plugin remove ryoku-sprint`. Other clients can continue to use the CLI. To remove the standalone installation as well, remove only the links created by the installer. Data paths below are relative to `$XDG_DATA_HOME`, which defaults to `~/.local/share`.

- `~/.local/bin/sprintctl`
- `applications/sprintctl.desktop`
- `icons/hicolor/scalable/apps/sprintctl.svg`
- `sprintctl/current`

## How Sprint collects data

- **Jira** uses `assignee = currentUser() AND sprint in openSprints()`. Sprint checks each issue's assignee, discovers the sprint field and uses the Done category for completion. It recognizes reviews and blockers from status names. Enable completed issues in the filters to see them.
- **Bitbucket** returns your open pull requests, including those outside the sprint. Sprint shows approvals, conflicts, open tasks and requests for changes. For the latest commit, checks from the configured Jenkins take priority. Among the latest attempts for each check, failures come first, then running builds. Sprint can query numbered Jenkins build URLs for details. It omits the CI indicator if the commit has no build status.
- **Local agents** refresh when the panel opens and every 30 seconds. Sprint needs no project folder list. It links issues using keys in session titles and branches. When a running session has no issue key in its recorded branch, Git may supply the current branch in the session's own directory. Inferred links are marked and may change.

<a id="controls"></a>
## Controls and settings

The Sprint icon in the panel header doubles as a progress indicator. [Watch the ring fill](docs/media/progress.webp) as two issues move to **Done**. At `3/5`, three of the five segments are blue. Hiding completed work changes the **Issues** tab count and leaves the ring at `3/5`. Without an active sprint, the header shows the eight-segment logo.

| Action | Result |
| --- | --- |
| Click the bar counters | Open the panel or follow the current notification |
| Right-click the bar counters | Toggle the panel even during a notification |
| Sliders in the header | Filter the current tab. On macOS, drag the grips to reorder sections. |
| Bell | Review completed sessions and event history. Clearing history leaves sessions intact. |
| Gear | Open settings |
| Circular arrow in the footer | Refresh services and agents |
| Click a row with a chevron or press Enter | Expand or collapse its details and links |
| Chevron or Space | Inspect a row without opening another app |
| Right-click a row or press Menu on Linux | Show available actions |
| Left and right arrows, up and down arrows | Navigate tabs and rows |
| Esc | Dismiss the menu, filters, history, details or panel |

On macOS, **Settings → Overview** lets you choose [Menu bar or Island](docs/MACOS.md#indicator) and the interface language (System, Русский or English). Drag tabs in **Settings → Appearance** and counters in **Settings → Menu bar** to change their order. Buttons have accessible names. Settings take effect immediately. **Reset section** affects only the current page and can be undone.

Sprint appears in the Dock and ⌘Tab while Settings is open. Close Settings with the red button, ⌘W or ⌘Q to keep the indicator and background sync running. Use **Quit Sprint** in the panel to exit completely.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/media/overview-dark.webp">
    <img src="docs/media/overview-light.webp" width="800" alt="Overview in Sprint for macOS with 3 of 5 issues done, previews of Menu bar and Island, language selection and service status">
  </picture>
</p>

<details>
<summary>Watch the settings walkthrough · 10 seconds</summary>

<p align="center">
  <img src="docs/media/settings.webp" width="800" alt="Refreshing the sprint, switching to Island, setting a fixed approval target and showing more sessions in the Agents preview">
</p>

</details>

| Section | Options |
| --- | --- |
| Overview | Preview the bar, check services, set the refresh interval and jump to agents |
| Menu bar (Status bar on Linux) | Choose compact counters, labels or a single attention count. Labels disappear first when space runs out. |
| Appearance | Adjust row density, priority, tab restoration and animation |
| Issues | Nest, combine or separate subtasks. Filter queued, active, blocked, in-review and completed issues. |
| Pull requests | Show drafts, set approval rules and open notifications or connections |
| Agents | Control polling, nested sessions, sessions without Jira keys, statuses, sources, fields and usage limits |
| Notifications | Select bar, desktop and history channels for each event and set the indicator duration |
| Connections | Discover MCP configurations, enter details, test one or all services, replace or remove connections |
| Updates (macOS) | [Check for a release](docs/MACOS.md#update-sprint), review the version and confirm installation |

Choose each **bar counter** independently. Issues can show remaining, in-progress or in-review work. Pull requests can show all open requests, requests needing attention, running builds or failed builds. Agents can show active sessions, sessions needing attention or all primary sessions. The attention total counts a failed build and an agent asking for input on the same issue once.

### Issues and pull requests

Expand a subtask to inspect its status and links. Use the Jira action or a pull request link to open the corresponding site. Chat and build links also require a separate click.

By default, **Pull requests → Approval** requires every assigned reviewer to approve. Choose **Fixed target** on macOS or **Fixed count** on Linux to set a threshold from 1 to 50. A threshold of two needs two approvals even with ten reviewers. The details retain the actual reviewer count. Approval covers review only. Bitbucket reports comment totals and open review tasks separately. The task count does not measure unresolved discussion threads. Failed builds, requested changes and conflicts remain visible. Bitbucket merge rules are unchanged.

**Approval threshold reached** fires when a new vote brings the total to the threshold. It appears in the bar and history by default. The initial poll, setting changes and additional votes above the threshold produce no such event. Configure **Review changed** separately.

Filters change the visible list. Progress covers the whole sprint using the selected grouping. Subtasks appear below their parent by default. Combined mode hides them until you expand the parent. Separate mode counts each issue individually. Your subtasks remain visible if their parent is filtered out or assigned to someone else. Draft pull requests are hidden by default.

Enable tab restoration to remember the last tab between visits. Switching tabs preserves the scroll position and expanded row.

<a id="agents"></a>
### Agents and local archive

The tab badge counts all visible primary sessions. The active count includes primary sessions that are working or waiting for a reply. Sprint skips Codex maintenance checks and combines duplicate Antigravity conversations by ID.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/media/agents-dark.webp">
    <img src="docs/media/agents-light.webp" width="800" alt="Agent settings with a session preview, usage limits and controls for which sessions appear in the panel">
  </picture>
</p>

Enable **Nested sessions** to show child sessions as a separate group. **Orchestration workers** controls MCP subagents and stays off if you previously hid Agent Routes. Sprint uses parent IDs and local metadata from `agent-routes bar --details`. Filter each worker by its own client. Details include the route and a link to the orchestration when available. Workers do not affect counters or trigger notifications. Running clients with no session data appear under **Processes without a session**.

**Ready for review** and the bell open the same queue, including when event history is empty. Select a result to inspect it, then open the conversation or mark it locally. Long groups of reviewed, archived and inactive sessions with unknown status collapse automatically. Click a group heading to expand it without changing filters.

**Archive · N** archives the visible primary sessions ready for review. Choose **Undo** immediately or show the archive later and restore individual sessions. The original conversations stay in their clients.

Use **Agents** to hide sources, fields, research without an issue key, completed work and nested sessions. Turn off **Names** to hide session titles and linked issue titles in the agent list. Expand a row for details and local actions. Read and archive marks use the session ID and last update time. A new turn brings the session back. Sprint stores settings, the selected tab and marks in a private `ui.json` file, usually `~/.config/sprintctl/ui.json` on Linux. It excludes chat titles, links, project paths, issues and passwords.

### Usage limits

Under **Agents → Limits**, enable Codex, Antigravity or both. The panel shows the remaining percentage and reset time for each available window. Sprint polls selected clients every five minutes while agent tracking is enabled. [Codex](https://developers.openai.com/codex/app-server/) uses the local app-server's `account/rateLimits/read`. [Antigravity CLI](https://antigravity.google/docs/cli/commands/usage/) uses `agy usage --json`. A client may contact its provider. Windows depend on the active account. A dash means no fresh data is available. Sprint discards full responses and credentials.

### Notifications

Events include build success or failure, review changes, reaching the approval threshold, requests for a reply and agent completion. Under **Notifications**, select the bar, desktop and history channels independently. The bar keeps its width when the bell appears. History retains up to 40 events in memory. Desktop notifications are off by default. If enabled, the OS may retain them in its notification history.

The first poll establishes a baseline. Later polls detect transitions, so a short run between polls can go unnoticed. Successful CI alone does not establish release readiness.

### Session sources

Sprint reads local indexes and status signals. Most clients expose names, project metadata and timestamps through read-only SQLite access. Sprint does not request message history or provider keys. Schemas vary by client version. Missing signals leave activity unknown.

| Source | Details and navigation |
| --- | --- |
| Codex Desktop and CLI | Thread index, parent links, read marks and shared app-server status. Open Desktop via `codex://threads/…`. |
| Antigravity and agy | Conversation indexes, nesting, phase and step count. The CLI uses `agy --conversation` with the owner ID. On niri, Sprint focuses the Hub window with a matching title, falls back to another Hub window or launches Hub. Exact conversation selection depends on Hub. |
| Hermes | Local sessions and profiles, model, tokens and completion. Use `hermes --resume` with the selected profile. |
| Z.ai | ZCode task index or OpenCode provider. Open ZCode or the matching OpenCode session. |
| OpenCode | Standard and stable indexes, model, parent and tokens. Open via `opencode://session/…`. |
| Claude Code | Session descriptors with titles and status when available. Resume with `claude --resume`. |
| Copilot CLI | Sessions with at least one recorded turn, including untitled sessions. Sprint skips empty processes and background entries without turns and avoids reading message text. Resume with `copilot --resume`. |
| Gemini CLI, Aider, Goose, Cursor Agent | Process detection by name only, where supported. Sprint skips command lines and environment variables. |

CLI navigation uses kitty on Linux and Terminal on macOS. Resume commands run only on request, without a prompt or an automatic task. Deep links depend on registered OS handlers. Each index contributes its latest 50–100 sessions. Some indexes, including OpenCode and Copilot, may lack live status. Arrows mark Routes workers and child sessions with a known parent. Cross-client links require a shared identifier.

## Reusing the engine

`src/lib.rs` exports service adapters, profile handling, agent discovery and model assembly. `src/main.rs` runs the event loop and commands. `src/import.rs` handles MCP connection selection. The engine collects data independently of Ryoku.

On Linux, Nix builds the React and TypeScript files in `ui/` and embeds them through `SPRINT_UI`. Wry displays a local page with external navigation disabled. GTK handles manual input and connection selection in `src/connections.rs`. React receives no connection addresses or tokens. See the [Ryoku design guide](skills/ryoku-product-design/SKILL.md).

On macOS, AppKit and SwiftUI provide the panel and settings. `Sprint.app` launches its bundled `sprintctl watch`. See [macOS builds, installation and updates](docs/MACOS.md).

```sh
nix develop --command cargo build --release --locked
./target/release/sprintctl setup
./target/release/sprintctl watch
```

Run one `watch` process per user. Keep stdin and stdout open and read continuously. Each initial or updated snapshot is a single JSON line that replaces the previous model. Handle macOS `connections` replies and `setup` signals separately.

Snapshots include `configured`, `refreshing`, `generation`, `done`, `remaining`, `live`, `jira`, `bitbucket`, `jenkins` and `feed`. Issue and subtask links appear in `issueLinks`. References in `prs`, `issues` and `workers` index the current snapshot's `rows` arrays. A source may include an `error` and a Unix timestamp in `synced`. Keep addresses and passwords out of command-line arguments. Send one command per line.

| Command | Effect |
| --- | --- |
| `refresh` | Refresh connected services. Ryoku defaults to every three minutes. |
| `tab N` | Save tab 0, 1 or 2. |
| `open ID` | Open a local session by identity from the latest feed. |
| `read ID`, `unread ID`, `archived ID`, `restore ID` | Update a local session mark. |
| `patch JSON` | Apply and save the supplied settings. |
| `archive ready`, `undo archive` | Archive ready sessions or undo the last bulk action. |
| `setup` | Open connection settings or focus the existing form. |
| `agents` | Refresh local agent status. |
| `hide-agents` | Clear agent status. Stop polling to keep it disabled. |
| `quit` or EOF | Exit the process. |

On Linux, `sprintctl setup` requests the form over the local socket or opens it directly. `sprintctl agents` prints filtered JSON. `sessionCount` counts visible primary sessions and `live` counts active ones.

<a id="ci"></a>
## Development and CI

The [macOS workflow](.github/workflows/macos.yml) builds the app and checks the packaged engine and updater. On `master` it also calls [Build Sprint](.github/workflows/flake.yml) for x86_64 Linux. Eligible pushes to `master` can [publish a macOS release](docs/MACOS.md#release-and-update-behavior) after both builds pass.

### macOS

From a checkout with Xcode 26 or later, start a local debug build with sample data. It runs separately from Sprint and keeps its settings in memory.

```sh
macOS/Scripts/preview.command
```

See [preview scenarios](docs/MACOS.md#preview), [recording the guide](docs/MACOS.md#record-the-guide) and [production builds and tests](docs/MACOS.md#build-and-run). The reusable controls, colors and motion live in [RyokuDesign](RyokuDesign/README.md), a Swift package with its own gallery. CI excludes the preview targets.

### App icon

The Ice icon has [graphite](assets/sprint.svg) and [light](assets/sprint-light.svg) variants. Linux installs the graphite SVG as `sprintctl`. macOS includes both appearances in the app icon catalog. After changing either SVG, [regenerate and verify the macOS resources](docs/MACOS.md#app-icon).

### Linux

CI checks the pinned flake, builds `sprintctl`, runs Rust tests and compares the packaged widget's version and files with the source tree. Run the visual checks locally with Ryoku PluginKit installed.

```sh
nix develop --command bash -c 'cargo test --locked && cargo clippy --locked --all-targets -- -D warnings'
ryoku plugin validate ./ryoku-sprint
bash tests/preview.sh
```

The preview test renders nine images with fictional data at each scale (100%, 125% and 150%). It checks panel dimensions, pull request selection and indicator width during a notification.

<a id="help"></a>
## Troubleshooting

| Symptom | Check |
| --- | --- |
| A dash in the bar | The service may be disconnected or waiting for its first response. Open Connections and run the test. |
| macOS asks for Keychain access after an update | The bundled `sprintctl` reads the saved profile at startup. If you declined access, open **Settings → Connections** and click **Refresh** to try again. |
| A Jira issue is missing | Check the assignee, open sprint, status filter and subtask grouping. |
| No build status | Check the latest pull request commit for a build status and verify Jenkins access. |
| A chat fails to open | Expand the row and check the source's navigation options. CLI clients need kitty on Linux or Terminal on macOS. |
| A notification is missing | Check the selected channels, status changes between polls and whether the session is primary. |
| Linux still shows the old version | Check the system lock revision, active Home Manager generation and installed Ryoku plugin. |
| Nix cannot fetch the flake | Verify GitHub connectivity and update the pinned input with `nix flake update ryoku-sprint`. |

Use the fictional data in `Preview.qml` for bug reports. Keep raw `watch` output, real screenshots, keyring contents and MCP configurations private.
