"""Serialize, read, and validate CloudVitals `settings.json` (format 1).

Entry point assumptions: imported by `cloudvitals.py` after `atomic_write`,
`menubar_kit`, and `signed_app` are on `sys.path`.
"""

from __future__ import annotations

import json
from pathlib import Path
from typing import Final

import atomic_write
import mk_layout
import mk_status

#: Schema version written to and expected from `settings.json`.
SETTINGS_FORMAT: Final = 1
#: Maximum accepted byte size when reading `settings.json` without following symlinks.
_SETTINGS_MAX_BYTES: Final = 64 * 1024

Checked = tuple[list[mk_status.Row], list[mk_status.Reason]]


def build_settings(layout: mk_layout.Layout, python: str, entry_script: Path) -> bytes:
    """Serialize the format-1 `settings.json` payload as sorted UTF-8 JSON."""
    document: dict[str, object] = {
        "format": SETTINGS_FORMAT,
        "python": python,
        "script": str(entry_script),
        "cli_executable": layout.extras["cli_executable"],
    }
    return (json.dumps(document, indent=2, sort_keys=True) + "\n").encode("utf-8")


def _read_settings(settings_file: Path) -> dict[str, object] | None:
    """Read `settings_file`, returning None when absent, unreadable, or non-object."""
    try:
        raw = atomic_write.read_bytes_nofollow(
            settings_file, max_bytes=_SETTINGS_MAX_BYTES
        ).data
        document = json.loads(raw.decode("utf-8"))
    except (OSError, ValueError, RecursionError):
        return None
    return document if isinstance(document, dict) else None


def _attention(text: str) -> mk_status.Reason:
    """Build a needs-attention reason."""
    return mk_status.Reason(mk_status.NEEDS_ATTENTION, text)


def _is_valid_executable_name(value: object) -> bool:
    """Return True when `value` is a single safe executable filename."""
    if not isinstance(value, str) or not value or "\x00" in value:
        return False
    return "/" not in value and "\\" not in value and value not in (".", "..")


def check_settings(settings_file: Path) -> Checked:
    """Validate that `settings_file` is format 1 with valid `python`, `script`, and `cli_executable`."""
    document = _read_settings(settings_file)
    if document is None:
        return [("settings", "unreadable")], [
            _attention(
                f"the settings file is missing or unreadable: {settings_file}; re-run --mode install"
            )
        ]
    fmt = document.get("format")
    if type(fmt) is not int or fmt != SETTINGS_FORMAT:
        return [("settings", "unsupported format")], [
            _attention(
                f"the settings format is unsupported in {settings_file}; re-run --mode install"
            )
        ]
    rows: list[mk_status.Row] = [("settings", "readable")]
    reasons: list[mk_status.Reason] = []
    python = document.get("python")
    if (
        not isinstance(python, str)
        or "\x00" in python
        or not Path(python).is_absolute()
    ):
        rows.append(("python", "invalid"))
        reasons.append(
            _attention(
                "the settings name no absolute Python interpreter; re-run --mode install"
            )
        )
    elif not Path(python).is_file():
        rows.append(("python", "missing"))
        reasons.append(
            _attention(
                "the settings name no Python interpreter that exists; re-run --mode install"
            )
        )
    else:
        rows.append(("python", "present"))
    script = document.get("script")
    if (
        not isinstance(script, str)
        or "\x00" in script
        or not Path(script).is_absolute()
    ):
        rows.append(("script", "invalid"))
        reasons.append(
            _attention(
                "the settings name no absolute cloudvitals.py path; re-run --mode install"
            )
        )
    elif not Path(script).is_file():
        rows.append(("script", "missing"))
        reasons.append(
            _attention(
                "the settings name no cloudvitals.py that exists; re-run --mode install"
            )
        )
    else:
        rows.append(("script", "present"))
    cli_executable = document.get("cli_executable")
    if not _is_valid_executable_name(cli_executable):
        rows.append(("cli_executable", "invalid"))
        reasons.append(
            _attention(
                "the settings name no valid CLI executable; re-run --mode install"
            )
        )
    else:
        rows.append(("cli_executable", "present"))
    return rows, reasons
