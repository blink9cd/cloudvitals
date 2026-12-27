# Changelog

Notable changes to CloudVitals, newest first.

## 0.1.0 - 2026-12-27

### Added

- Standalone macOS 14+ FileProvider diagnostics CLI (`cloudvitals`) with named-option
  subcommands (`domains`, `doctor`, `status`, and `fix`) and `--json` output on every
  command.
- Native SwiftUI menu-bar app (`CloudVitals.app`) with a monochrome cloud and ECG template
  icon, live status dot, popover summary, Start-at-login toggle, and on-demand 3-tab
  diagnostic window (Health, Folder Monitor, and Guided Repair).
- Provider adapters for Google Drive for desktop, Microsoft OneDrive, Dropbox, and generic
  Apple FileProvider / iCloud Drive domains, including `fseventsd` vs. `fileproviderd`
  uptime desync checks, snapshot drift, stuck retries, CPU watchdog, and disabled extension
  detection.
- Read-only-by-default repair planning (`fix` previews unless `--yes` is passed) with
  post-condition verification and APFS `clonefile` copy-on-write staging for
  `retrigger-untracked`.
- Python 3.12+ bundler, installer, status checker, and uninstaller (`cloudvitals.py`) with
  atomic CLI binary installation (`--cli-bin-dir`), hardened runtime signing, and optional
  Developer ID notarization support.
