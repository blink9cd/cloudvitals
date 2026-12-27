# CloudVitals Hand-Verification Samples

This directory holds anonymized sample inputs matching the macOS command and log formats
parsed by `CloudVitalsCore`, plus quick commands to verify `cloudvitals` and
`cloudvitals.py` by hand.

## Sample Files

| File | Source Format | Scenario Demonstrated |
| --- | --- | --- |
| `sample_check.txt` | `fileproviderctl check -P -v` | Snapshot drift (`disk <-> FSSnapshot failed on 142/2793 files`) with `is_on_disk_but_not_in_FS_Snapshot` and `is_untracked_but_should_be` invariants. |
| `sample_ps.txt` | `ps -eo pid,etime,comm` | Stale FSEvents stream: `fseventsd` (`00:14:22`) is younger than `fileproviderd` (`03-22:05:47`). |
| `sample_drive_fs.txt` | Google Drive `drive_fs.txt` | Two `Sync engine activity state:` blocks with transient `ZE`/`ZW` error and warning lines. |

The three `.txt` files mirror the golden parser fixtures exercised by
`swift test --package-path app --filter ParsersTests`.

## Hand-Verification Commands

Build the Swift binaries and run read-only checks against the local machine:

```bash
swift build --package-path app

# Verify self-documenting help and named-option validation
app/.build/debug/cloudvitals --help
app/.build/debug/cloudvitals domains --json
app/.build/debug/cloudvitals doctor --json

# Inspect a local directory (read-only; exits 1 because samples/ is outside CloudStorage)
app/.build/debug/cloudvitals status --path samples

# Preview a repair plan without mutating the host (dry-run by default)
app/.build/debug/cloudvitals fix --action bounce-fileprovider --json

# Verify the Python wrapper help and version
python3 cloudvitals.py --help
python3 cloudvitals.py --mode version
```
