# Changelog

Notable changes to CloudVitals, newest first.

## 0.4.1 - 2026-12-29

### Fixed

- Scoped snapshot-drift active-sync suppression to the checked domain (`domainTransferProgress`
  for the target domain, and Google Drive's `operationQueueSize` only for Google Drive domains)
  and passed the resolved check target path to `DiagnosticsEngine.evaluate` while skipping
  `<FPFS>` placeholder mount paths.
- Hardened `LaunchAgentLoginController` settings loading with `O_NOFOLLOW`, `fstat` regular-file
  and 64 KiB size checks, and extracted validated `LauncherSettings` parsing (`format == 1`,
  leading `/`, no NUL bytes) into `CloudVitalsCore`.
- Verified `canceled_uploads` root is a non-symlink directory via `lstat` before resolving
  symlinks for Trash cleanup, threw `symlinkNotAllowed` on `ELOOP` in `LiveFileSystemScanner`,
  and read the built CLI binary through `atomic_write.read_bytes_nofollow` before installation.
- Added `FindingCode.uploadErrors` so tray summaries render upload errors as `"N errors"` /
  `"Errors"` instead of `"Untracked"`, surfaced `.failed` and `.attention` states ahead of
  `"Syncing"` in popover provider rows, validated persisted `refreshIntervalSeconds` against
  `[0, 30, 60, 300]`, and deduplicated provider-matching needles into `ProviderMatcher` in
  `CloudVitalsCore`.
- Updated `CLIHelpText`, `cloudvitals.py` epilog, `README.md`, `pyproject.toml` comments, and
  vendored export edits for standalone accuracy.

## 0.4.0 - 2026-12-29

### Added

- Dedicated **Settings** tab in the 4-tab Diagnostics window (`Health`, `Folder Monitor`,
  `Guided Repair`, and `Settings`), centralizing **Start at Login**, **Menu-Bar Icon**,
  background polling cadence, log window/limit controls, and Folder Monitor display limits.
- `enable` and `disable` modes on `cloudvitals.py` for toggling the LaunchAgent login
  override from the CLI or the app's **Start at Login** switch.
- Google Drive `DriveFS/canceled_uploads` inspection in `doctor` and **Health**, with
  **Reveal in Finder** and a confirmation-gated, reversible **Move to Trash...** action.
- Live **Folder Monitor** scan progress (files, folders, bytes scanned, current subfolder,
  and elapsed timer) with cooperative **Cancel Scan** support.
- Live **Guided Repair** execution progress inside the confirmation sheet (phase, completed
  vs. total counts, current item, and elapsed timer).
- Provider-aware filename linting that distinguishes active sync blockers from
  cross-platform compatibility notes, and skips internal files inside Apple media bundles
  (`.photoslibrary`, `.musiclibrary`, `.tvlibrary`, and `.fcpbundle`) on iCloud Drive.

### Changed

- Closing the Diagnostics window while the menu-bar icon is enabled now hides the Dock icon
  (`.accessory` activation policy) and restores it when the window reopens.
- **Menu-Bar Icon** toggle now lives in **Settings** and the tray popover's **Settings**
  disclosure group.

### Fixed

- Preserved persisted folder-scan acknowledgments across relaunch until the corresponding
  provider folder is re-scanned, and rendered acknowledged Health probes with a muted
  `Acknowledged` status instead of a false green `OK` card.
- Added symlink and root-containment checks before moving `canceled_uploads` files to Trash,
  surfaced recycle errors in **Health**, and queued follow-up `doctor` refreshes so
  post-repair and post-trash checks are never dropped.
- Invalidated cached **Folder Monitor** reports after successful `evict-uploaded` and
  `retrigger-untracked` repairs, hid **Free Up Space...** on iCloud Drive folders, showed
  true total counts on capped sample-path lists, and fixed tray titles and per-provider
  status lights for snapshot drift and high-CPU findings.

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
