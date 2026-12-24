# Sprint for macOS

Sprint runs in the menu bar on Apple Silicon with macOS 26 or later. Click the indicator to open the panel or follow the current notification. Right-click to toggle the panel at any time. Switching apps dismisses the panel. The gear opens a separate settings window. Counters and polling continue while Sprint is running. A full-size window with detailed views is planned for a later version.

<a id="install"></a>
## Install a release

1. Open [GitHub Releases](https://github.com/stslex/ryoku-sprint/releases) and choose a stable release tagged `macos-v…`. Select the file named `Sprint-<version>-arm64.zip`. GitHub's automatic source archives contain the project code.
2. Before opening the first download, compare the SHA-256 digest with a trusted copy obtained independently. Run `shasum -a 256` on the ZIP. Sprint uses ad hoc signatures and has no Apple notarization.
3. Extract Sprint.app into an empty location, then move it to a writable application directory such as `~/Applications`. If macOS blocks launch, verify the download before considering an exception for Sprint in Privacy & Security. Leave system protections enabled.
4. Launch Sprint and find its menu bar indicator. In Settings → Updates you can check for updates manually or turn automatic checks off. Downloading and restarting require confirmation.

## Build and run

Use Xcode with the macOS 26 SDK or later, Swift 6.2+, Rust 1.89+ with Cargo, and Python 3.9+. Run commands from the repository root. Set `RUSTUP_TOOLCHAIN` for the build if you have multiple Rust toolchains.

A local build has update checks disabled unless you export `SPRINT_UPDATE_KEY`. To opt in, use the base64-encoded public Ed25519 key from a trusted copy of Sprint.app. For example, if you installed Sprint under your home directory, run the following first.

```sh
set -e
SPRINT_UPDATE_KEY=$(plutil -extract SprintUpdateKey raw "$HOME/Applications/Sprint.app/Contents/Info.plist")
test -n "$SPRINT_UPDATE_KEY"
export SPRINT_UPDATE_KEY
```

```sh
set -e
macOS/Scripts/build.sh 0.8.0
archive=macOS/dist/Sprint-0.8.0-arm64.zip
python3 -B macOS/Scripts/privacy.py "$archive" 0.8.0
destination=$(mktemp -d macOS/dist/preview.XXXXXX)
ditto -x -k "$archive" "$destination"
codesign --verify --deep --strict "$destination/Sprint.app"
open "$destination/Sprint.app"
```

Always extract into an empty directory to avoid mixing builds. To install the app permanently, follow the steps above.

## Data and controls

- See [panel controls and settings](../README.md#controls) for features shared with Linux. The Mac also has an Updates page.
- When launched from Finder, Sprint adds common Homebrew and user CLI directories to `PATH`. Terminal runs session resume commands. macOS may ask for permission to automate Terminal. Codex and OpenCode links require their desktop clients. Sprint looks for the Agent Routes CLI in the installed application or on `PATH`.
- Sprint reads session databases locally. For an inactive SQLite database in WAL mode with no log or shared memory files, it may retry a read-only query after checking that the database has stayed unchanged. A running client alone gives no evidence that an agent is working.
- Keychain stores the connection profile as `sprintctl / connections-v1`. If access fails, open Connections, unlock Keychain and refresh. A new ad hoc build may prompt again. Verify the destination before importing MCP settings. Jenkins MCP requires separate consent to run the command and a job URL from `getJobs` to verify the server. If verification fails, the Bitbucket status remains available. A direct Jenkins connection accepts a username and token.
- Settings, tab selection and session marks live in `~/Library/Application Support/sprintctl/ui.json`. Desktop notifications are disabled by default. Enabling them can expose titles and statuses in Notification Center.
- The native application owns one `sprintctl watch` process. Connection requests use `connections` followed by one line of JSON. The `id` and `op` fields identify the request and operation. Supported operations are `list`, `find`, `select`, `import`, `discard`, `save`, `verify`, `remove`, `forget` and `health`. An import selection is valid once, for the chosen address, for 90 seconds. The `setup.sock` socket can only request the settings window. Never log the engine streams.

## Verification

Run the following checks after building the archive.

```sh
cargo test --locked
cargo clippy --locked --all-targets -- -D warnings
swift build --package-path macOS
swift test --package-path macOS
python3 -B macOS/Scripts/test_privacy.py
python3 -B macOS/Scripts/engine_test.py "$archive"
python3 -B macOS/Scripts/stage_test.py "$archive"
python3 -B macOS/Scripts/swap_test.py "$archive"
```

Application tests require an active macOS session. Use a fresh account for `engine_test.py`. It refuses to run with an existing Sprint connection profile because a temporary home shares the login keychain. It starts the app and bundled engine with agent tracking disabled. The staging test verifies extraction and signatures on the original package. The swap test uses two temporary copies with a test engine to check locking, interrupted downloads and replacements, restart and rollback when the engine stops after its first snapshot.

Before the first public release, test on macOS 26 and 27. Cover Finder launch, denying and restoring Keychain access, test connections, imports, notifications, links and session resume for each installed client. Compare results with Linux using the same data. In a private test environment, check two signed releases on a clean Mac without GitHub CLI, rollback, persistence of session marks and three consecutive pushes.

## Configure publishing

The app, source code and releases share [stslex/ryoku-sprint](https://github.com/stslex/ryoku-sprint). Only the publish job receives a short-lived repository token with `contents: write`. The signing job receives the private update key through its own environment.

1. Keep the repository variable `SPRINT_PUBLIC_RELEASES=false` during setup. Restrict the `sprint-sign` and `sprint-release` environments to pushes from the `master` branch. Protect the workflow and release scripts from unreviewed changes.
2. For a **new channel only**, generate a dedicated Ed25519 pair on a trusted Mac. An existing channel must keep its current key so installed copies can verify releases. Never print the private key in a terminal, chat or CI log. If a key file is required, use a new protected directory outside the checkout and disable overwriting.

   ```sh
   (umask 077 && set -C && swift /path/to/macOS/Scripts/sign.swift --generate-keypair > sprint.keys)
   ```

   Back up the signing key in a secure store. Set `SPRINT_UPDATE_KEY` as a repository variable and `SPRINT_SIGNING_KEY` as a secret in `sprint-sign`. Only the public key belongs in Sprint.app.
3. In `sprint-sign`, set the secret `SPRINT_PRIVATE_TERMS` to a nonempty JSON array of strings, each at least three characters long. Include private domains, company and project names, personal names and spelling variants. Keep these out of the source tree. Review the first package manually and inspect the exceptions in [privacy.py](../macOS/Scripts/privacy.py). Generic checks cannot identify arbitrary names or encodings.
4. Verify the release settings and tests before switching `SPRINT_PUBLIC_RELEASES` to `true`. Only pushes to `master` in the public upstream repository can publish. To pause publication, switch it back to `false` and inspect in-flight runs.

### Check the channel without publishing

Maintainers can inspect the publication switch, the signing secret names and the release list using GitHub CLI. These commands leave the repository unchanged. Secret names alone cannot verify the stored key values.

```sh
set -e
repo=stslex/ryoku-sprint
gh variable get SPRINT_PUBLIC_RELEASES --repo "$repo"
gh secret list --repo "$repo" --env sprint-sign --json name --jq '.[].name'
gh release list --repo "$repo"
```

## Release and update behavior

The [macOS workflow](../.github/workflows/macos.yml) derives `0.8.N` from its run number. Each eligible push to `master` must pass Linux and macOS checks before signing. Pull requests, other branches and manual runs can only build and test. Publication jobs queue separately. An older build finishing late leaves the newer release marked as latest.

The build remaps local compiler paths and scans the archive before moving it into `macOS/dist`. The signing job checks ZIP bytes, file inventory, paths, metadata, executable strings, license and fixed release text against the private terms. It signs the exact bytes of `manifest.json`, which records version, ZIP filename, architecture, minimum OS and SHA-256. Only the ZIP, manifest and binary `manifest.sig` are uploaded. The publisher checks all three draft asset hashes. Each `macos-v0.8.N` tag points to the tested commit. The publisher verifies that the commit is still on `master`, checks the draft owner and uploaders, and verifies the released assets again.

If an upload fails, rerun the publication job with the same artifacts. It can add missing files to the matching draft. A mismatch in existing files, tags or metadata blocks publication. Investigate it in private CI and leave published versions intact.

Sprint checks stable releases at launch, every six hours and on demand. It selects the newest compatible signed version. The ZIP downloads only after confirmation. The installer checks the digest, version, architecture, bundle identifier and signatures. It waits for the previous engine and app to exit, then swaps the applications. A successful restart requires a valid snapshot, an accessible profile and a separate response from the live engine. On failure it restores the prior copy and skips the failed version. After an interruption, leave the hidden `.sprint-update-…` directory beside the app until the next launch. It may contain the backup.
