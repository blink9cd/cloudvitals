# CloudVitals

CloudVitals is a macOS diagnostics CLI (`cloudvitals`) and native SwiftUI menu-bar app
(`CloudVitals.app`) for Apple FileProvider and `~/Library/CloudStorage` sync providers.

## Why CloudVitals Exists

macOS cloud storage providers built on Apple's FileProvider framework (including Google
Drive for desktop, Microsoft OneDrive, Dropbox, and iCloud Drive) can silently stall when
`fseventsd` and `fileproviderd` drift out of sync, a provider extension is disabled or
wedged in a retry loop, or a background sync daemon enters a runaway CPU state. Standard
Finder badges hide which subfolders are actually uploaded, which files are untracked, and
how much space is materialized on local disk versus stored cloud-only.

CloudVitals surfaces those failure modes in seconds from the terminal or the menu bar, and
offers verified, read-only-by-default repairs when something gets stuck.

## Requirements

- **macOS 14 (Sonoma) or later**
- **Swift 6.0 toolchain** (Xcode 16+ or Swift 6.0 command-line tools)
- **Python 3.12 or later** (only for the installer and bundler `cloudvitals.py`)
- **Inkscape** (only for `--mode install` or `--mode bundle`, to render `icon/app-icon.svg` and
  `icon/app-icon-small.svg` into `AppIcon.icns`; override location via `INKSCAPE` if needed)
- **Code-signing config** (only for signed `--mode install` or signed `--mode bundle`): create
  `~/.config/swift_gate/signing.toml` outside any git checkout with:

```toml
identity = "Apple Development: Your Name (TEAMID)"
```

  To build an unsigned local bundle without `signing.toml`, pass `--no-sign` to `--mode bundle`.

## Features

### Standalone CLI (`cloudvitals`)

Every CLI argument is a named option (positional arguments are rejected with exit code
`2`), and every subcommand supports `--json` for scripting:

- `cloudvitals domains`: discovers FileProvider domains under `~/Library/CloudStorage` and
  active extension PIDs.
- `cloudvitals doctor`: runs read-only health probes, including `fseventsd` vs.
  `fileproviderd` uptime desync checks, snapshot drift, stuck retries, a CPU watchdog for
  runaway sync daemons, disabled FileProvider extension detection, and provider log
  inspection.
- `cloudvitals status --path <DIR>`: aggregates uploaded, uploading, untracked, excluded,
  and error file counts alongside a local disk vs. cloud-only size breakdown per
  subfolder, with optional continuous polling (`--watch --interval N`).
- `cloudvitals fix --action <NAME>`: previews a repair plan by default (dry run), and only
  executes and verifies post-conditions when `--yes` is explicitly passed.

### Menu-Bar Tray and 3-Tab Diagnostic Window (`CloudVitals.app`)

`CloudVitals.app` lives quietly in the macOS menu bar with a monochrome cloud and ECG
template icon plus a live status dot (`green` healthy, `blue` syncing, `amber` warning,
`red` error). Clicking the icon opens a concise popover showing overall health, active
problems, a Start-at-login toggle, and a button to launch the on-demand 3-tab diagnostic
window:

1. **Health**: live diagnostic findings (including CPU watchdog alerts and disabled
   extension detection), `fseventsd` vs. `fileproviderd` uptime comparison, and active
   transfer progress.
2. **Folder Monitor**: per-subfolder upload state, local disk vs. cloud-only footprint, and
   sample untracked or error file paths.
3. **Guided Repair**: dry-run plan preview requiring explicit user confirmation before
   running any repair action.

## Provider Coverage

CloudVitals works with any standard Apple FileProvider domain under
`~/Library/CloudStorage` and ships dedicated adapters for:

- **Google Drive for desktop**: DriveFS log inspection, stuck upload/retry detection, and
  extension health checks.
- **Microsoft OneDrive**: FileProvider domain diagnostics, extension status, CPU watchdog
  matching, and clean provider restarts (`restart-provider`).
- **Dropbox**: FileProvider domain diagnostics, extension status, CPU watchdog matching,
  and clean provider restarts (`restart-provider`).
- **Apple FileProvider (generic and iCloud Drive)**: `fileproviderctl` diagnostics,
  `fseventsd`/`fileproviderd` uptime checks, disabled extension detection, CPU watchdog,
  and `URLResourceKey` cloud/materialization status.

## Safety Guarantees

- **Read-only by default**: `domains`, `doctor`, and `status` never mutate user files or
  system services; `fix` defaults to a dry-run preview unless `--yes` is supplied (and the
  GUI requires explicit confirmation in a preview sheet).
- **Atomic installations and updates**: the CLI binary and app settings are staged in the
  destination directory and swapped into place atomically via `os.replace`, and app bundle
  upgrades swap atomically on APFS.
- **Copy-on-write staging for untracked file retriggers**: `retrigger-untracked` uses APFS
  `clonefile` staging and verifies post-conditions before cleanup.
- **Zero telemetry and zero credential access**: CloudVitals runs strictly offline on the
  local machine and never reads OAuth tokens, Keychain secrets, or cloud credentials.

## Installation

### Local Install from Source (App + CLI)

From a repository checkout that stays in place (never a linked git worktree):

```bash
# Install CloudVitals.app, LaunchAgent, settings.json (0600), and ~/.local/bin/cloudvitals
python3 cloudvitals.py --mode install

# Or install the CLI binary into a custom directory on your PATH
python3 cloudvitals.py --mode install --cli-bin-dir "$HOME/.local/bin"

# Verify LaunchAgent, app signature, settings, and CLI installation
python3 cloudvitals.py --mode status

# Uninstall the LaunchAgent and remove the installed CLI binary
python3 cloudvitals.py --mode uninstall
```

Ensure `~/.local/bin` (or your chosen `--cli-bin-dir`) is on your `PATH`:

```bash
export PATH="$HOME/.local/bin:$PATH"
```

### Build Only the CLI with SwiftPM

```bash
swift build -c release --package-path app --product cloudvitals
```

The release binary is written to `app/.build/release/cloudvitals` (invoke it directly by path or
copy it onto your `PATH`).

### Homebrew (Planned)

Portable, Developer ID signed and notarized builds are already supported by
`python3 cloudvitals.py --mode bundle --portable-formula cloudvitals --secure-timestamp --notarize-profile <PROFILE>`.
Once a public tap is published, installation will support both the CLI formula and the
menu-bar app cask:

```bash
# Planned Homebrew install commands (tap not yet published)
brew install <tap>/cloudvitals
brew install --cask <tap>/cloudvitals
```

## Quick Start

```bash
# List discovered FileProvider domains
cloudvitals domains --json

# Run read-only diagnostics across providers
cloudvitals doctor

# Inspect a synced folder's upload status and local vs. cloud-only breakdown
cloudvitals status --path "$HOME/Library/CloudStorage/ExampleDrive/Projects"

# Preview a repair plan without making changes
cloudvitals fix --action bounce-fileprovider
```

For full CLI flags, exit codes, and bundler details, see
[cloudvitals.md](cloudvitals.md).
