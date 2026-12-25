# Sprint for macOS

Sprint puts your Jira issues, pull requests, builds and local agent sessions in one panel on **Apple Silicon with macOS 26 or later**. You can use the agent list without connecting any services.

[Install Sprint](#install) · [Choose an indicator](#indicator) · [Use the panel](#reading-and-editing-the-panel) · [Try sample data](#preview) · [Build from source](#build-and-run) · [Publish releases](#configure-publishing)

<a id="install"></a>
## Install a release

1. Open [GitHub Releases](https://github.com/stslex/ryoku-sprint/releases). Choose a stable release tagged `macos-v…` and download **`Sprint-<version>-arm64.zip`** from its assets. The automatic source archives contain the code.
2. Before opening the ZIP, run `shasum -a 256` followed by its path. Compare the result with a trusted digest obtained independently. **Sprint is ad hoc signed and has no Apple notarization.** The app's update verifier runs only after installation.
3. Extract the ZIP into an empty folder. Move `Sprint.app` to a writable location such as `~/Applications` so the updater can put a backup beside it. If macOS blocks launch, verify the download before considering an exception for Sprint in **Privacy & Security**. Leave system protections enabled.
4. Open `Sprint.app` in Finder. **Settings** opens on **Overview**. Reopening Sprint or clicking the gear in the panel brings back your last section while Sprint is running. Login and update launches stay in the background.

While Settings is open or minimized, Sprint appears in the Dock and ⌘Tab. The red close button, ⌘W and ⌘Q close Settings and remove Sprint from the Dock and ⌘Tab. The menu bar or Island and background sync stay active. To exit completely, choose **Quit Sprint** in the app menu or panel footer.

Click outside the panel or switch apps to dismiss it.

### Connect a service

In **Settings → Connections**, click **Connect…** beside Jira, Bitbucket or Jenkins.

- **Import from MCP** — Click **Search MCP**. If a record lacks an address, enter the HTTPS base URL including the service path before selecting it. Check **Destination**, choose **Test and save** and confirm. A local Jenkins MCP command needs separate consent through **Start and test**.
- **Enter manually** — Enter the HTTPS server address and API token. Jira and Bitbucket use Basic authentication with a username and Bearer authentication without one. Jenkins requires a username. Click **Test and save**.

Sprint verifies the new connection before replacing the previous one. **Test all** checks saved connections. See [MCP discovery](../README.md#mcp-discovery) for supported clients and configuration fields.

At startup the bundled `sprintctl` reads your profile from Keychain once. After an update or reinstall, macOS may ask for access again even if you previously chose **Always Allow**. Opening **Connections** shows the profile already loaded by the engine. If access was denied, edits stay disabled. Unlock Keychain if needed and click **Refresh** in **Connections** to retry. The panel's refresh button only syncs data with services while the engine is running.

### Update Sprint

Open **Settings → Updates** and click **Check for updates**. By default Sprint checks GitHub at launch and every six hours. Turn off **Check automatically every 6 hours** for manual checks only.

When an update is available, close any connection editor, click **Install** for the displayed version and confirm **Install and restart**. Sprint downloads the ZIP only after confirmation.

If interrupted, leave the hidden `.sprint-update-…` directory beside the app and reopen Sprint. That directory may contain the backup. See [how rollback works](#release-and-update-behavior).

<a id="indicator"></a>
## Indicator and language

In **Settings → Overview** (**Настройки → Обзор**), choose where to open Sprint.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="media/overview-dark.webp">
  <img src="media/overview-light.webp" width="800" alt="Sprint Overview with side-by-side previews of Menu bar and Island and a language selector">
</picture>

*Overview shows both indicators with the current counters. The screenshots in this guide use fictional data.*

**Menu bar** is the default. The monochrome Sprint mark identifies the Issues counter. Its number follows **What to count**, independently of the progress ring in the panel. Left-click the counters to open the panel. While a notification is active, left-click follows it instead. Right-click always toggles the panel. In **Settings → Menu bar**, choose **Compact**, **With labels** or **Attention only**. Drag the counter grips to reorder them. **What to count** changes the meaning of each counter. Sprint drops labels if the strip gets too wide.

**Island** puts a black strip at the top center of the primary display. On displays with a camera cutout, the counters sit on either side of the camera. Hover for details, click to open the panel and click outside to return. The island overlays the menu bar. If it covers other controls, choose fewer counters.

<details>
<summary>Watch the island show details, open the panel and return</summary>

<img src="media/island.webp" width="520" alt="Hovering over the island reveals details. Clicking expands the panel, which closes back into the island.">

</details>

Select **Island** to reveal **On the island** in Overview. Keep at least one counter selected. These choices apply to both island sizes and are independent of **Settings → Menu bar**.

| Counter | What it shows |
| --- | --- |
| Quota | The lowest remaining percentage across enabled quota windows. A dash means tracking is off or no current value is available. |
| Sessions | Live top-level sessions, including those waiting for input. Hovering can reveal the session title. |
| Notifications | Unread history events and active indicator notifications. Each event counts once. |
| Issues | Remaining issues after grouping and filtering. |
| Pull requests | Open pull requests after filtering drafts. |
| To review | Work that needs attention. A failed build and a waiting agent linked to the same visible issue count once. |

**Language** defaults to **System**. Sprint uses the first supported language in the macOS preference list and falls back to English. Choose **Русский** or **English** to switch immediately. Issue titles, project names and other service content keep their original wording.

## Reading and editing the panel

| To do this | Use this control |
| --- | --- |
| Inspect an issue, PR or session | Click a row with a chevron. With the list focused, use ↑ or ↓ and press Return or Space. Right-click an expandable row for actions. |
| Move between tabs | Click a tab or press ← or →. Each tab keeps its scroll position and expanded row. |
| Hide a group temporarily | Click its heading. Click again to reopen it. |
| Filter or reorder sections | Click the sliders (**Edit menu**). Toggle rows, drag a grip, or focus a grip and press ↑ or ↓. Switch tabs to continue editing. Click **Done** to finish. |
| Reset the panel editor | The circular arrow in the header resets the current tab's filters and section order. The priority setting is shared by Issues and PR. |
| Refresh now | Click **Refresh** in the footer. The regular service interval is **Overview → Refresh interval**, from 1 to 30 minutes. |
| Review finished sessions and events | Click the bell. **Archive · N** archives ready sessions locally. **Undo** appears briefly in the footer. **Clear history** leaves sessions and build status intact. |

**Reading the ring.** The panel and Overview show the same fraction inside the Sprint mark. For example, `3/5` means three of your five assigned issues in open sprints are complete. Sprint calculates the total after subtask grouping and before visibility filters. Each completed issue fills one segment clockwise from the upper right. For sprints larger than 20 issues, the ring fills 20 segments proportionally while the numbers remain exact. Hover for a comparison with the filtered **Issues** count. Without an active sprint, the eight-segment logo appears without a count. [Watch the ring advance from 1/5 to 3/5](media/progress.webp).

A gray pause icon means an issue is on hold. A linked build failure takes precedence.

**PR** shows approvals against the configured target. Expand a row to distinguish open review tasks from comments. Bitbucket's API data here provides no count of unresolved discussions. **Agents** can still link to a Jira issue hidden by the Issues filter.

## Settings previews

Changes apply immediately. Where available, **Reset section** restores the current page's defaults. Click **Undo reset** to bring back its previous values.

**Appearance** previews the current panel data. Try **Standard** and **Compact**, switch preview tabs or drag the grips under **Tab order**. Selecting a preview tab leaves the main panel on its own tab. Turn off **Interface animations** to reduce movement. Sprint also respects the macOS Reduce Motion setting.

The **Preview** rows on the following pages use fictional data. Changing a setting affects Sprint, but interacting with the example makes no service request and sends no notification.

| Page | Try this |
| --- | --- |
| Issues | Compare **Under parent**, **Merge into parent** and **Separate**. Toggle a status to see which rows remain. |
| Pull requests | Switch from **All reviewers** to **Fixed target** and adjust **Required approvals**. Turn on **Show drafts** to add a draft. |
| Agents | Toggle **Track agents**. Expand **Statuses**, **Sources** or **Details** to control which sessions and fields appear. Turn off **Names** to hide session titles, including on island hover. |
| Notifications | Change a delivery checkbox to preview that event. Set delivery to the current indicator, **System** and **History** independently. Duration applies only to the indicator. |

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="media/agents-dark.webp">
  <img src="media/agents-light.webp" width="800" alt="Agents settings with a session preview, remaining quota options and session filters">
</picture>

*In Agents, enable Codex or Antigravity under Remaining quota to see usage in the panel and on the island.*

<details>
<summary>Watch indicator selection, approval targets and agent activity</summary>

<img src="media/settings.webp" width="800" alt="Selecting Island, setting a fixed approval target and showing more sessions in the Agents preview">

</details>

## Data and controls

- **Connections.** Keychain stores the profile under `sprintctl / connections-v1`. A new ad hoc build may prompt for access again. **Forget all** removes saved connections and legacy site profiles. Revoke tokens at the service itself. For Jenkins MCP, Sprint checks a job URL from `getJobs` before querying builds. If verification fails, the Bitbucket status remains available.
- **Local settings.** Engine options, tab selection and session marks live in `~/Library/Application Support/sprintctl/ui.json`. Language, indicator mode, island counters and automatic update checks use the app's macOS preferences.
- **Agents.** Tracking is on by default. Sprint reads local session indexes when the panel opens and about every 30 seconds. A running client alone cannot establish that a session is active. Activity fields depend on the client and your visibility settings. Sprint checks enabled quotas about every five minutes. The clients may contact their providers.
- **Opening sessions.** Sprint adds common Homebrew and user CLI directories to the engine's `PATH`. Terminal runs CLI resume commands on request. macOS may ask permission to automate Terminal. Codex and OpenCode links require their desktop clients. Sprint looks for the Agent Routes CLI in its installed application or on `PATH`. See [session sources](../README.md#session-sources).
- **Notifications.** Desktop delivery is off by default. Enabling **System** can expose titles and statuses in Notification Center. Sprint keeps up to 40 history events in memory. Viewing history acknowledges matching temporary notifications. Indicator-only notifications expire on their own.

Sprint reads SQLite indexes in read-only mode. On an inactive database in WAL mode with no log, journal or shared memory files, it may retry a query and accept the result only if the database stayed unchanged. See [controls and settings](../README.md#controls) for features shared with Linux.

<a id="preview"></a>
## Local UI preview

Use **Sprint Preview** to explore the interface without accounts. From a checkout on a Mac with Xcode 26 or later, double-click [preview.command](../macOS/Scripts/preview.command) or run this command from the repository root.

```sh
macOS/Scripts/preview.command
```

The script builds and opens `macOS/dist/Sprint Preview.app`. Quit an earlier preview before rebuilding. Pass `--build-only` to skip launch. With the preview closed, `open "macOS/dist/Sprint Preview.app" --args --agents` opens Agents settings directly. Use `--overview` for Overview.

The pinned window shares state with the **Demo** menu bar item. Use the play button to replay the opening animation or click the actual indicator to try desktop materials, dismissal and focus. The sun or moon switches themes. The arrows switch between 456 × 594 and 320 × 280 pt. The circular arrow resets the sample scene.

1. **Workday** starts with one completed issue out of five. Expand `TASK-3322`, then check **PR** for approvals. In **Agents**, expand the running Codex session to watch activity change every three seconds. Click **Refresh** twice to see the progress ring move from `1/5` to `3/5`.
2. **Long list** exercises scrolling and long titles. Try **Empty**, **Loading**, **Network error** and **No connections** for the other states.
3. **Events** adds notifications and ready sessions. Choose **Island** in Overview, then hover, open the panel and click the bell. Check the unread count, archive ready sessions, undo the action and clear history.
4. In **Settings → Agents**, click beside **Track agents** and then on the switch. Expand **Statuses**, **Sources** and **Details** near the bottom. Check that the opened section scrolls into view and a second click closes it.

Use fictional input only. Preview data, language, indicator choices, filters, read marks and connections stay in memory. The app simulates discovery, sign-in and updates. It never launches the Rust engine, reads real chats, opens external links or posts desktop notifications. Use the production checks below for engine behavior.

The [SwiftPM manifest](../macOS/Package.swift) selects preview targets only with `SPRINT_MOCKS=1` and both `CI` and `GITHUB_ACTIONS` unset. Mock sources also require a debug build. Normal debug and release builds exclude the entire `Mocks` folder.

### Preview tests

Run preview tests separately. Set `SPRINT_PREVIEW_DIR` in a graphical session to include interaction tests and capture the test windows in light and dark themes. Omit the variable to skip the graphical checks.

```sh
SPRINT_MOCKS=1 SPRINT_PREVIEW_DIR="$PWD/captures/preview" \
  swift test --package-path macOS --scratch-path macOS/.build/preview
```

The island test normally uses an offscreen display fixture. Add `SPRINT_CHECK_SCREEN_EDGE=1` to the command to briefly show the test island and panel at the top edge of the primary display. Captures still include only test windows.

See [RyokuDesign](../RyokuDesign/README.md) for the controls, motion settings and standalone gallery.

### Record the guide

Use a Mac with a 2× Retina display and a graphical login. Turn off Reduce Motion for the full transitions. Install the WebP command-line tools once with `brew install webp`, then run this from the repository root.

```sh
python3 -B macOS/Scripts/documentation_media.py
```

The [script](../macOS/Scripts/documentation_media.py) runs a [preview test](../macOS/Tests/PreviewTests/DocumentationTests.swift) with English sample data. ScreenCaptureKit records only the test process's own window. The desktop backdrop and camera cutout are fixtures. The recordings exclude the cursor, microphone and system audio.

The script captures native 2× frames at up to 60 fps. It saves ten lossless WebP screenshots, four animated WebP files and a [silent H.264 demo](media/Sprint.mp4) in [docs/media](media/). The [MP4 exporter](../macOS/Scripts/documentation_movie.swift) reads the original frames and their timestamps. The temporary PNGs are removed after export.

Before committing, open the [README gallery](../README.md#screenshots) in light and dark mode. Check text and transitions in the [panel](media/panel.webp), [progress ring](media/progress.webp), [island](media/island.webp) and [settings](media/settings.webp).

## Build and run

Use Apple Silicon, Xcode with the macOS 26 SDK or later, Swift 6.2+, Rust 1.89+ with Cargo and Python 3.9+. Run commands from the repository root. Set `RUSTUP_TOOLCHAIN` if you have multiple Rust toolchains. Keep `SPRINT_MOCKS` unset for a production build.

A local build skips update checks unless you supply `SPRINT_UPDATE_KEY`. To opt in, extract the base64-encoded public Ed25519 key from a trusted copy of Sprint.app before building. Adjust the path if necessary.

```sh
set -e
SPRINT_UPDATE_KEY=$(plutil -extract SprintUpdateKey raw "$HOME/Applications/Sprint.app/Contents/Info.plist")
test -n "$SPRINT_UPDATE_KEY"
export SPRINT_UPDATE_KEY
```

Quit any running production copy first. A local production build uses the same Keychain profile and settings as an installed release. The sample version is newer than the installer test fixture (`0.0.0`). The [build script](../macOS/Scripts/build.sh) bundles the app, installer and Rust engine, signs them ad hoc and audits the ZIP.

```sh
set -e
version=0.0.1
macOS/Scripts/build.sh "$version"
archive="macOS/dist/Sprint-$version-arm64.zip"
destination=$(mktemp -d macOS/dist/local.XXXXXX)
ditto -x -k "$archive" "$destination"
codesign --verify --deep --strict "$destination/Sprint.app"
open "$destination/Sprint.app"
```

Always extract into an empty directory to avoid mixing builds. To keep this copy, move it to a writable app directory after quitting.

### App icon

Sprint and Sprint Preview bundle the same [asset catalog](../macOS/Resources/Assets.car) and [fallback icon](../macOS/Resources/Sprint.icns). In both appearances of Ice, eight identical segments form the logo. The first is blue, centered at 45° above the horizontal. Each spans 34° with an 11° gap. Keep the two SVGs in sync with [SprintRing on macOS](../macOS/Sources/Sprint/SprintIdentity.swift), [the Ryoku ring](../ryoku-sprint/content/SprintRing.qml) and [the Linux settings mark](../ui/Settings.tsx). Normal builds copy both resources unchanged.

After editing the [graphite](../assets/sprint.svg) or [light](../assets/sprint-light.svg) artwork, run the following command using Xcode with Icon Composer support.

```sh
macOS/Scripts/icon.sh
```

The script uses the full artwork inside the [Icon Composer layers](../macOS/Scripts/icon.json), leaving the outer mask to macOS. It checks both appearances and prints the SHA-256 digests. Review the rendered icons, then update both resource digests in [privacy.py](../macOS/Scripts/privacy.py). Run the [verification checks](#verification) on a fresh package. Commit the source artwork, compiled resources and reviewed digests together.

### Engine transport

The Swift app owns one bundled `sprintctl watch` process. The engine takes a per-user lock in `~/Library/Application Support/sprintctl/profiles`. The `setup.sock` datagram socket accepts only a `setup` request to open Connections. The app and engine exchange commands and data over inherited pipes. **Never log either stream.** Requests can contain credentials and snapshots can contain private titles, addresses and links.

Send one UTF-8 command per line on stdin. Read stdout continuously, buffering bytes through each newline before decoding JSON. A read may split a Unicode character or contain several records.

| Record | Handling |
| --- | --- |
| Dashboard snapshot | Replace the previous model. Resolve row references within this snapshot. A new `generation` resets profile-specific UI state. |
| `{"setup":true}` | Open Connections. |
| `{"connections":{…}}` | Match the numeric `id` to a pending request and check `ok`. ID 0 is used for the updater's health probe. |

The [shared commands](../README.md#reusing-the-engine) include `refresh`, `agents`, `patch` and `quit`. For macOS connection requests, send `connections`, a space and a single JSON object, such as `connections {"id":1,"op":"snapshot"}`. Use `snapshot` for the in-memory service summary and `list` for an explicit Keychain reload. The `health` probe checks the current state without reading credentials. Other operations include `find`, `select`, `import`, `discard`, `save`, `verify`, `remove` and `forget`. Successful saves and imports include the new service summary.

An import selection is single-use, bound to the service, candidate and exact destination, and expires after 90 seconds. See [Engine.swift](../macOS/Sources/Sprint/Engine.swift) and [native.rs](../src/native.rs).

## Verification

Use `archive` and `version` from the build commands above. App launch and restart tests need an active graphical session.

```sh
cargo test --locked
cargo clippy --locked --all-targets -- -D warnings
swift build --package-path macOS
swift test --package-path macOS
python3 -B macOS/Scripts/test_privacy.py
python3 -B macOS/Scripts/privacy.py "$archive" "$version"
python3 -B macOS/Scripts/stage_test.py "$archive"
python3 -B macOS/Scripts/swap_test.py "$archive"
```

The stage test verifies extraction and signatures on the original package. The swap test uses two disposable copies and a test engine. It covers locking, interrupted downloads and replacements, restart, recovery after a simulated Keychain denial and rollback when the engine exits after its first snapshot.

**Run the bundled engine test only in a fresh macOS account.** A temporary home still shares the login Keychain. The script refuses to run with an existing Sprint profile. It checks connection transport and the single-instance lock, then launches the real app and worker with agent tracking disabled.

```sh
python3 -B macOS/Scripts/engine_test.py "$archive"
```

For release testing, cover macOS 26 and 27, Finder launch, denying and restoring Keychain access, connection tests, imports, notifications and session resume for each installed client. Compare results with Linux using the same data. In a private test environment, check two signed releases on a clean Mac without GitHub CLI, rollback, persistence of session marks and three consecutive pushes.

## Configure publishing

The app, source and releases share [stslex/ryoku-sprint](https://github.com/stslex/ryoku-sprint). Only the publish job receives a short-lived repository token with `contents: write`. The signing job receives the private update key through its own environment.

1. Keep the repository variable `SPRINT_PUBLIC_RELEASES=false` during setup. Restrict the `sprint-sign` and `sprint-release` environments to pushes from `master`. Protect the workflow and release scripts from unreviewed changes.
2. **For a new channel only**, generate a dedicated Ed25519 pair on a trusted Mac. An existing channel must keep its current key so installed copies can verify releases. Never print the private key in a terminal, chat or CI log. If a key file is required, use a new protected directory outside the checkout and disable overwriting.

   ```sh
   (umask 077 && set -C && swift /path/to/macOS/Scripts/sign.swift --generate-keypair > sprint.keys)
   ```

   Back up the signing key in a secure store. Set `SPRINT_UPDATE_KEY` as a repository variable and `SPRINT_SIGNING_KEY` as a secret in `sprint-sign`. Only the public key belongs in Sprint.app.
3. In `sprint-sign`, set the secret `SPRINT_PRIVATE_TERMS` to a nonempty JSON array of strings, each at least three characters long. Include private domains, company and project names, personal names and spelling variants. Keep these out of the source tree. Review the first package manually and inspect the exceptions in [privacy.py](../macOS/Scripts/privacy.py). Generic checks cannot identify arbitrary names or encodings.
4. Verify the release settings and tests before switching `SPRINT_PUBLIC_RELEASES` to `true`. Only pushes to `master` in the public upstream repository can publish. To pause publication, switch it back to `false` and inspect in-flight runs.

### Check the channel without publishing

Maintainers can inspect the publication switch, signing secret names and release list using GitHub CLI. These commands leave the repository unchanged. Secret names alone cannot verify the stored key values.

```sh
set -e
repo=stslex/ryoku-sprint
gh variable get SPRINT_PUBLIC_RELEASES --repo "$repo"
gh secret list --repo "$repo" --env sprint-sign --json name --jq '.[].name'
gh release list --repo "$repo"
```

## Release and update behavior

The [macOS workflow](../.github/workflows/macos.yml) derives `0.8.N` from its run number. Every branch push, pull request and manual run builds and checks the macOS package. Pull requests, manual runs and pushes to `master` also call the [Linux workflow](../.github/workflows/flake.yml). Other branches trigger Linux checks separately. Only an eligible push to `master` that passes both jobs can proceed to signing.

1. **Build.** The build remaps compiler paths and scans the archive before moving it into `macOS/dist`. CI runs the Rust and Swift tests, privacy checks and packaged engine, stage and swap tests. The local preview suite and Clippy are separate checks.
2. **Sign.** The signing job audits ZIP bytes, file inventory, paths, metadata, executable strings, license, icon and fixed release text against the private terms. It signs the exact bytes of `manifest.json`, which records version, ZIP filename, architecture, minimum OS and SHA-256. It binds the approved hashes of the ZIP, manifest and binary `manifest.sig` to the job.
3. **Publish.** Publication jobs queue separately. The [publisher](../macOS/Scripts/publish.py) verifies the tested commit is still on `master`, checks the draft owner, uploaders and all three asset hashes, and points `macos-v0.8.N` at that commit. It verifies the published assets again. A late older build leaves the newer release marked as latest.

If an upload fails, rerun the publication job with the same artifacts. CI retains artifacts for three days. A matching draft can receive missing files. A mismatch in existing files, tags or metadata blocks publication. Investigate privately and leave published versions intact.

**On the Mac**, Sprint selects the newest compatible stable release with a valid signed manifest. After confirmation, the installer checks the downloaded ZIP's digest, version, architecture, bundle identifier and signatures. The app shuts down its engine and exits before the installer swaps bundles.

The installer allows 90 seconds for a valid dashboard, an accessible profile and a separate health response from the live engine. If Keychain access was denied, **Connections → Refresh** can restore access and complete the check within that window. If the new app exits early or misses the deadline, the installer attempts to restore the previous copy. Sprint skips the rejected version and waits for a newer release.
