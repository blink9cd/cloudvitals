# CloudVitals

CloudVitals is a macOS 14+ diagnostics CLI (`cloudvitals`) and SwiftUI menu-bar tray plus
diagnostic window (`CloudVitals.app`) for Apple FileProvider and `~/Library/CloudStorage`
providers (including Google Drive for desktop, iCloud Drive, OneDrive, and Dropbox). It
detects `fseventsd`/`fileproviderd` desyncs, runaway CPU usage, and disabled FileProvider
extensions, monitors per-folder upload state with a local disk vs. cloud-only breakdown,
and executes verified, read-only-by-default repairs.

## Components

- **`app/`**: Swift 6.0 SwiftPM package producing:
  - `CloudVitalsCore`: pure, 100%-covered parsers, diagnostics rules engine, folder sync
    aggregator, repair planner/executor, and named-option CLI router.
  - `CloudVitalsLive`: macOS host seams (`Process`, `URLResourceKey`, `clonefile`, and
    provider adapters for Google Drive, OneDrive, and Dropbox).
  - `cloudvitals`: standalone CLI binary (`domains`, `doctor`, `status`, `lint`, `fix`).
  - `cloudvitals-menubar`: SwiftUI menu-bar tray and 4-tab diagnostic window packaged into
    `CloudVitals.app`.
- **`cloudvitals.py`**: installer, bundler, and status wrapper reusing
  `menubar_kit` and `signed_app`.
- **`icon/`**: Emerald Green squircle app icon (`app-icon.svg`) and 32x32 monochrome
  template menu-bar tray icon (`app-icon-small.svg`).
- **`samples/`**: anonymized FileProvider, process-table, and DriveFS samples for
  hand-verification.

## Prerequisites

- macOS 14.0 (Sonoma) or later.
- Swift 6.0 toolchain (`swift build`, `swift test`).
- Python 3.12 or later (for `cloudvitals.py`).
- Inkscape (only when rendering `AppIcon.icns` from `icon/*.svg` and no pre-rendered
  `AppIcon.icns` is present).
- For signed bundles and `--mode install`: `codesign` and a signing identity in
  `~/.config/swift_gate/signing.toml` outside every checkout.

## `cloudvitals` CLI Usage

Every argument is a named option (positional arguments are rejected with exit code `2`).

```bash
# List discovered FileProvider domains under ~/Library/CloudStorage
cloudvitals domains --json

# Run read-only diagnostic probes (process age, snapshot checks, dump, DriveFS logs)
cloudvitals doctor
cloudvitals doctor --path "$HOME/Library/CloudStorage/ExampleDrive" --json

# Inspect per-folder cloud upload status (or poll continuously with --watch)
cloudvitals status --path "$HOME/Library/CloudStorage/ExampleDrive/Archive"
cloudvitals status --path "$HOME/Library/CloudStorage/ExampleDrive/Archive" --watch --interval 10

# Scan a folder for sync-blocking filenames and paths (exits 0 if clean, 1 if blockers found)
cloudvitals lint --path "$HOME/Library/CloudStorage/ExampleDrive/Archive"
cloudvitals lint --path "$HOME/Library/CloudStorage/ExampleDrive/Archive" --json

# Preview a repair plan (read-only by default unless --yes is passed)
cloudvitals fix --action bounce-fileprovider
cloudvitals fix --action retrigger-untracked --path "$HOME/Library/CloudStorage/ExampleDrive/Archive"
cloudvitals fix --action evict-uploaded --path "$HOME/Library/CloudStorage/ExampleDrive/Archive"

# Execute a repair with post-condition verification
cloudvitals fix --action bounce-fileprovider --yes
cloudvitals fix --action evict-uploaded --path "$HOME/Library/CloudStorage/ExampleDrive/Archive" --yes
cloudvitals fix --action restart-provider --provider google-drive --yes
```

### `cloudvitals` Subcommands and Exit Codes

| Command | Required Options | Optional Flags | Behavior |
| --- | --- | --- | --- |
| `domains` | (none) | `--json` | Lists discovered FileProvider domains and active extension PIDs. |
| `doctor` | (none) | `--path DIR`, `--provider ID`, `--json` | Runs read-only diagnostics (stale FSEvents, snapshot drift, stuck retries, CPU watchdog, disabled extensions, recent `com.apple.FileProvider` unified log errors, Google Drive `DriveFS/canceled_uploads` leftovers, and provider sync logs). |
| `status` | `--path DIR` | `--watch`, `--interval N` (default `5`), `--json` | Aggregates uploaded, uploading, untracked, excluded, error, and sync-blocker counts plus local disk vs. cloud-only size breakdowns per subfolder (skipping internal files inside Apple media bundles on iCloud Drive). |
| `lint` | `--path DIR` | `--json` | Runs provider-aware scans for sync-blocking filenames and paths (illegal characters, trailing spaces or dots, path length limits, and stray `._*` AppleDouble files), separating active blockers from cross-platform compatibility notes. Exits `0` when clean and `1` when blockers are found. |
| `fix` | `--action NAME` (`--path` for `retrigger-untracked` and `evict-uploaded`; `--provider` for `restart-provider`) | `--dry-run`, `--yes`, `--keep-staging`, `--json` | Previews a repair plan by default; executes and verifies post-conditions only with `--yes`. |

| Exit Code | Meaning |
| --- | --- |
| `0` | Healthy / command succeeded. |
| `1` | Diagnostic findings detected or repair/runtime failure. |
| `2` | Usage error (missing/unknown option or positional argument) or unmet prerequisite. |

## `CloudVitals.app` Dock App, Optional Menu-Bar Icon, and Diagnostic Window

`CloudVitals.app` runs as a macOS app with a 4-tab diagnostic window and an optional
menu-bar tray icon (toggle **Menu-Bar Icon** in the **Settings** tab or the tray popover's
**Settings** group, or pass `--window` on launch). When the menu-bar icon is enabled,
closing the Diagnostics window hides the Dock icon until you reopen the window. The
menu-bar icon renders the monochrome cloud + ECG template icon with a live status dot
(`green` healthy, `blue` syncing, `amber` warning,
`red` error), and clicking it opens a concise popover built on `menubar_kit/swift`
with overall health, active problems, a **Settings** disclosure group (**Start at Login**
and **Menu-Bar Icon** toggles), and a button to open the 4-tab diagnostic window:

1. **Health**: live findings (including CPU watchdog alerts, disabled extension detection,
   recent `com.apple.FileProvider` unified log errors, Google Drive `canceled_uploads`
   leftovers with reversible **Move to Trash...**, and provider log diagnostics),
   `fseventsd` vs. `fileproviderd` uptime comparison, and transfer progress.
2. **Folder Monitor**: live scan progress with cooperative **Cancel Scan**, per-subfolder
   upload breakdown with drill-down, local disk vs. cloud-only footprint, largest local
   files, provider-aware sync-blocking filename alerts, and sample untracked or error paths.
3. **Guided Repair**: dry-run preview sheet requiring explicit confirmation with live
   execution progress before and during any repair action, including **Evict Uploaded
   Files** for verified-uploaded files.
4. **Settings**: **Start at Login** (`enable`/`disable` LaunchAgent override or
   `SMAppService`), **Menu-Bar Icon** visibility, background refresh interval, log lookback
   window and limit, and Folder Monitor display limits.

## Installer CLI (`cloudvitals.py`)

Run `cloudvitals.py` from the repository root with Python 3.12 or later:

```bash
# Print layout.json version
python3 cloudvitals.py --mode version

# Build and assemble CloudVitals.app into a target directory (signed by default)
python3 cloudvitals.py --mode bundle --bundle-out /tmp/cloudvitals-dist --no-sign

# Build a portable notarized Cask archive
python3 cloudvitals.py \
  --mode bundle \
  --bundle-out /tmp/cloudvitals-release \
  --portable-formula cloudvitals \
  --secure-timestamp \
  --notarize-profile release-profile

# Install CloudVitals.app, settings.json (0600), LaunchAgent, and cloudvitals CLI (~/.local/bin)
python3 cloudvitals.py --mode install
python3 cloudvitals.py --mode install --cli-bin-dir "$HOME/.local/bin"

# Check LaunchAgent, app signature, settings, and CLI binary health
python3 cloudvitals.py --mode status --format table
python3 cloudvitals.py --mode status --format json

# Unload and remove the LaunchAgent plist and installed CLI binary (keeps CloudVitals.app and settings)
python3 cloudvitals.py --mode uninstall
```

### `cloudvitals.py` Options

| Option | Modes | Default | Meaning |
| --- | --- | --- | --- |
| `--mode` | All (required) | (required) | `version`, `bundle`, `install`, `uninstall`, `status`, `enable`, or `disable`. |
| `--format` | `status` | `table` | Output format: `table` or `json`. |
| `--bundle-out` | `bundle` (required) | (unset) | Output directory for the assembled `CloudVitals.app` bundle. |
| `--sign` / `--no-sign` | `bundle` | signed | Sign and verify the bundle (`--no-sign` skips signing). |
| `--portable-formula` | `bundle` | (unset) | Emit `homebrew-runtime.json` resolving the named Homebrew formula at runtime. |
| `--secure-timestamp` | `bundle` | off | Sign with a Developer ID secure timestamp (`--timestamp`). |
| `--notarize-profile` | `bundle` | (unset) | Notarize, staple, verify, and zip using the named Keychain profile (requires signing and `--secure-timestamp`). |
| `--signing-config` | `bundle` | `~/.config/swift_gate/signing.toml` | Path to signing config outside every checkout. |
| `--python` | `install` | running interpreter | Absolute Python path recorded in `settings.json`. |
| `--cli-bin-dir` | `install`, `uninstall`, `status` | `~/.local/bin` | Directory where the `cloudvitals` CLI binary is installed (mode `0755`), removed, or checked. |

### `cloudvitals.py` Exit Codes

| Exit Code | Meaning |
| --- | --- |
| `0` | Done, (`enable`/`disable`) switched, or (`status`) healthy / intentionally switched off. |
| `1` | Build, signing, notarization, launchd, or filesystem failure, or (`status`) needs attention. |
| `2` | Usage error, refusal (for example, linked worktree or relative `--python`), (`enable`/`disable`) could not switch, or (`status`) cannot judge (including not installed). |
| `75` | (`status`) `launchctl` or `codesign` timed out while judging health. |
