"""Build, atomically install, remove, and inspect the `cloudvitals` CLI binary.

Shares `menubar_kit` and `signed_app` seams (`Host`, `Layout`, `scratch_path`,
`SWIFT_TIMEOUT_S`) and `atomic_write.replace_bytes` for atomic, 0755
installation into `<cli-bin-dir>`.

Entry point assumptions: imported by `cloudvitals.py` (or unit tests) after
`menubar_kit`, `signed_app`, and `atomic_write` are on `sys.path`.
"""

from __future__ import annotations

import os
import subprocess
from pathlib import Path
from typing import Final

import app_bundle
import app_host
import app_install
import atomic_write
import mk_bundle
import mk_layout
import mk_status

#: Executable permissions for the installed CLI binary (`rwxr-xr-x`).
CLI_BIN_MODE: Final = 0o755
#: Upper bound on the built CLI binary size accepted by `read_bytes_nofollow` (128 MiB).
CLI_BIN_MAX_BYTES: Final = 128 * 1024 * 1024
#: Default user-local bin directory relative to home (`~/.local/bin`).
_DEFAULT_BIN_PARTS: Final = (".local", "bin")
#: Bare tilde standing for the host's home directory.
_HOME_TILDE: Final = "~"
#: Leading home prefix expanded against the host's home directory.
_HOME_PREFIX: Final = "~/"

Checked = tuple[list[mk_status.Row], list[mk_status.Reason]]


def default_cli_bin_dir(home: Path | None = None) -> Path:
    """Return the default CLI bin directory (`~/.local/bin`) under `home`."""
    base = Path.home() if home is None else home
    return base.joinpath(*_DEFAULT_BIN_PARTS)


def resolve_cli_bin_dir(raw: Path | None, home: Path) -> Path:
    """Resolve `--cli-bin-dir` against `home`; refuse non-absolute paths."""
    if raw is None:
        return default_cli_bin_dir(home)
    text = str(raw)
    if text == _HOME_TILDE:
        return home
    if text.startswith(_HOME_PREFIX):
        return home / text.removeprefix(_HOME_PREFIX)
    if not raw.is_absolute():
        raise mk_bundle.Refused(
            f"the CLI bin directory {raw} is not an absolute path; pass an absolute path"
        )
    return raw


def cli_binary_path(cli_bin_dir: Path, layout: mk_layout.Layout) -> Path:
    """Return the installed CLI binary path inside `cli_bin_dir`."""
    return cli_bin_dir / layout.extras["cli_executable"]


def _run_swift(
    host: app_host.Host, argv: list[str]
) -> subprocess.CompletedProcess[str]:
    """Run one `swift` command from the entry script's folder under `SWIFT_TIMEOUT_S`."""
    try:
        return host.run(
            argv, cwd=host.script.parent, timeout=app_bundle.SWIFT_TIMEOUT_S
        )
    except subprocess.TimeoutExpired:
        raise mk_bundle.BuildFailed(
            f"{argv[0]} timed out after {app_bundle.SWIFT_TIMEOUT_S:g}s"
        ) from None
    except OSError as error:
        raise mk_bundle.BuildFailed(
            f"could not run {argv[0]} ({type(error).__name__})"
        ) from None


def build_cli_binary(
    host: app_host.Host, layout: mk_layout.Layout, package: Path
) -> Path:
    """Build the release `cloudvitals` CLI product into SwiftPM's scratch folder."""
    cli_name = layout.extras["cli_executable"]
    scratch = mk_bundle.scratch_path(host, layout, package)
    for folder in (scratch.parent.parent, scratch.parent, scratch):
        app_install.make_private(folder)
    common = [
        "swift",
        "build",
        "-c",
        "release",
        "--product",
        cli_name,
        "--package-path",
        str(package),
        "--scratch-path",
        str(scratch),
    ]
    done = _run_swift(host, common)
    if done.returncode != 0:
        raise mk_bundle.BuildFailed(
            f"swift build --product {cli_name} failed "
            f"(exit {done.returncode}): {app_bundle.last_line(done)}"
        )
    where = _run_swift(host, [*common, "--show-bin-path"])
    lines = where.stdout.strip().splitlines()
    if where.returncode != 0 or not lines:
        raise mk_bundle.BuildFailed(
            f"swift build --product {cli_name} --show-bin-path did not name the product folder"
        )
    built = Path(lines[-1].strip()) / cli_name
    if built.is_symlink() or not built.is_file():
        raise mk_bundle.BuildFailed(
            f"swift build left no {cli_name} binary in its product folder"
        )
    if not built.resolve().is_relative_to(scratch.resolve()):
        raise mk_bundle.BuildFailed(
            f"swift build product {cli_name} is outside the scratch folder"
        )
    return built


def install_cli_binary(
    host: app_host.Host,
    layout: mk_layout.Layout,
    package: Path,
    cli_bin_dir: Path,
    *,
    built: Path | None = None,
) -> Path:
    """Build (unless `built` is provided) and atomically install the CLI binary (mode 0755)."""
    source = build_cli_binary(host, layout, package) if built is None else built
    cli_bin_dir.mkdir(parents=True, exist_ok=True)
    dest = cli_binary_path(cli_bin_dir, layout)
    binary_bytes = atomic_write.read_bytes_nofollow(
        source, max_bytes=CLI_BIN_MAX_BYTES
    ).data
    atomic_write.replace_bytes(dest, binary_bytes, mode=CLI_BIN_MODE)
    print(
        f"installed {layout.extras['cli_executable']} CLI at {dest}",
        file=host.out,
    )
    return dest


def remove_cli_binary(
    host: app_host.Host, layout: mk_layout.Layout, cli_bin_dir: Path
) -> bool:
    """Remove the installed CLI binary from `cli_bin_dir` when present."""
    dest = cli_binary_path(cli_bin_dir, layout)
    try:
        dest.unlink()
    except FileNotFoundError:
        return False
    print(
        f"removed {layout.extras['cli_executable']} CLI at {dest}",
        file=host.out,
    )
    return True


def check_cli_binary(cli_bin_dir: Path, layout: mk_layout.Layout) -> Checked:
    """Check whether the CLI binary is installed and executable in `cli_bin_dir`."""
    dest = cli_binary_path(cli_bin_dir, layout)
    if not dest.is_symlink() and dest.is_file() and os.access(dest, os.X_OK):
        return [("cli", f"installed ({dest})")], []
    return [("cli", f"not installed ({dest})")], [
        mk_status.Reason(
            mk_status.NEEDS_ATTENTION,
            f"the CLI binary is missing or not executable: {dest}; re-run --mode install",
        )
    ]


def cli_status_row(cli_bin_dir: Path, layout: mk_layout.Layout) -> mk_status.Row:
    """Return only the status row for the CLI binary without adding attention reasons."""
    rows, _ = check_cli_binary(cli_bin_dir, layout)
    return rows[0]
