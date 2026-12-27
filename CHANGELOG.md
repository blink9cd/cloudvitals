# Changelog

Notable changes to CloudVitals, newest first.

## 0.3.0 - 2026-12-27

### Added

- Clickable subfolder drill-down in **Folder Monitor** with an **Up** navigation button and
  per-subfolder **Reveal in Finder** actions.
- **Largest Files On Disk** breakdown (`LocalFileEntry` / `largestLocalFiles` in
  `FolderSyncReport`) sorted by local allocated bytes, with upload status badges, **Reveal
  in Finder** buttons, and a **Free Up Space...** shortcut to **Guided Repair -> Evict
  Uploaded Files**.
- Structured **Sync-Blocking Filenames** cards with category pills (`Illegal Character`,
  `Trailing Space/Dot`, `Path Too Long`, `AppleDouble`), plain-English **How to fix**
  guidance, and **Reveal in Finder** buttons on every row, plus **Reveal in Finder** on
  sample untracked and errored paths.

### Fixed

- Added trailing ScrollView gutter padding across **Health**, **Folder Monitor**, **Guided
  Repair**, and the repair confirmation sheet so macOS overlay scrollbars no longer cover
  right-aligned badges, sizes, or buttons.

## 0.2.0 - 2026-12-27

### Added

- Sync-blocking filename and path linter (`cloudvitals lint --path <DIR>`) detecting
  illegal characters, trailing spaces or dots, overly long UTF-16 paths or UTF-8
  components, and stray AppleDouble `._*` files.
- Safe eviction of verified-uploaded local files (`cloudvitals fix --action evict-uploaded`
  and **Evict Uploaded Files** in Guided Repair) with active-upload, upload-error, and
  sync-exclusion guards plus post-evict verification.
- Recent `com.apple.FileProvider` unified log error inspection in `doctor` and grouped,
  deduplicated log error rows in the Health tab.
- Normal macOS Dock app mode (`LSUIElement = false`) with an optional **Menu-Bar Icon**
  toggle, `--window` launch flag, and single-window reopen behavior.
- Provider picker in Guided Repair (**Restart Provider**), direct remediation and
  acknowledgment actions on Health probe cards, macOS Settings-style grouped sections,
  per-domain transfer progress (uploads and downloads), offline domain detection, and
  degraded-probe warnings.
- Hardened-runtime `com.apple.security.automation.apple-events` entitlement and
  `NSAppleEventsUsageDescription` prompt for clean provider restarts.

### Changed

- Hardened `retrigger-untracked` to stage and APFS-clone only specific untracked files
  (skipping symlinks, verifying same-volume `st_dev`, sampling exact affected paths, and
  rolling back moved items on partial failure).
- Scoped `fileproviderd` and provider process checks to the current UID, added `LocalizedError`
  descriptions across repair/filesystem/process errors, and reduced false-positive snapshot
  drift and expired retry warnings.

## 0.1.0 - 2026-12-27

### Added

- Initial standalone macOS 14+ FileProvider diagnostics CLI (`cloudvitals`) with named-option
  subcommands (`domains`, `doctor`, `status`, and `fix`) and `--json` output.
- Native SwiftUI menu-bar monitor (`CloudVitals.app`) and 3-tab Diagnostics window.
- Provider adapters for Google Drive for desktop, Microsoft OneDrive, Dropbox, and generic
  Apple FileProvider / iCloud Drive domains.
- Python 3.12+ bundler, installer, status checker, and uninstaller (`cloudvitals.py`) with
  atomic CLI binary installation, hardened runtime signing, and notarization support.
