#!/usr/bin/env python3
"""cloudvitals: installer, bundler, and status CLI for CloudVitals.

Modes: ``version``, ``bundle``, ``install``, ``uninstall``, ``status``, ``enable``,
and ``disable``.
Reuses ``menubar_kit`` and ``signed_app`` for SwiftPM release
builds, ``AppIcon.icns`` generation from ``icon/`` SVGs, code signing, notarization,
LaunchAgent installation, and status reporting.

Entry point assumptions: run as a script from any working directory, or imported for
``main`` and ``build_parser`` by the test suite.
"""

from __future__ import annotations

import argparse
import dataclasses
import sys
from collections.abc import Callable, Mapping, Sequence
from pathlib import Path
from types import MappingProxyType
from typing import Final, TextIO

_HERE: Final = Path(__file__).resolve().parent
_LIBRARIES: Final = (
    "stdio_utf8",
    "help_formatter",
    "atomic_write",
    "scratch_layout",
    "launchd_agent",
    "signed_app",
    "status_report",
    "menubar_kit",
)
_KIT: Final = "menubar_kit"
_ANCESTORS: Final = 1


def _find_kit_src(start: Path) -> Path:
    """Locate `menubar_kit/src` beside `start` at the repository root."""
    for base in list(start.parents)[:_ANCESTORS]:
        candidate = base / _KIT / "src"
        if (candidate / "mk_libs.py").is_file():
            return candidate
    raise ImportError(f"{start.name}: library {_KIT} not found")


def _bootstrap_libraries() -> None:
    """Place `src/`, `menubar_kit/src`, and all required shared libraries on `sys.path`."""
    origin = Path(__file__).resolve()
    local_src = origin.parent / "src"
    if (
        str(local_src) not in sys.path
    ):  # pragma: no branch - idempotent on repeated import
        sys.path.insert(0, str(local_src))
    kit_src = _find_kit_src(origin)
    if (
        str(kit_src) not in sys.path
    ):  # pragma: no branch - idempotent on repeated import
        sys.path.insert(0, str(kit_src))
    import mk_libs  # noqa: PLC0415 - importable only after kit_src is on sys.path

    mk_libs.install(origin, _LIBRARIES)


_bootstrap_libraries()

import signed_app  # noqa: E402, F401 - puts signed_app/src and libraries on sys.path
import app_host  # noqa: E402 - on sys.path after bootstrap
import app_icon  # noqa: E402 - as above
import app_install  # noqa: E402 - as above
import app_location  # noqa: E402 - as above
import cv_cli_bin  # noqa: E402 - from local src/ after bootstrap
import cv_settings  # noqa: E402 - from local src/ after bootstrap
import help_formatter  # noqa: E402 - as above
import launchd_agent  # noqa: E402 - as above
import mk_agent  # noqa: E402 - as above
import mk_bundle  # noqa: E402 - as above
import mk_layout  # noqa: E402 - as above
import mk_status  # noqa: E402 - as above
import mk_switch  # noqa: E402 - as above
import sa_notarize  # noqa: E402 - as above
import scratch_layout  # noqa: E402 - as above
import stdio_utf8  # noqa: E402 - as above

MODES: Final = (
    "version",
    "bundle",
    "install",
    "uninstall",
    "status",
    "enable",
    "disable",
)
FORMATS: Final = ("table", "json")
ENTRY_SCRIPT: Final = Path(__file__).resolve()
LAYOUT_FILE: Final = _HERE / "layout.json"
ENTITLEMENTS_FILE: Final = _HERE / "entitlements.plist"
LAYOUT_NAME_KEYS: Final = frozenset({"cli_executable"})
ICON_DIR: Final = _HERE / "icon"
LARGE_ICON: Final = ICON_DIR / "app-icon.svg"
SMALL_ICON: Final = ICON_DIR / "app-icon-small.svg"
INTERPRETER: Final = sys.executable
SETTINGS_FORMAT: Final = cv_settings.SETTINGS_FORMAT
build_settings = cv_settings.build_settings
check_settings = cv_settings.check_settings
PORTABLE_PYTHON_REL: Final = "libexec/venv/bin/python"
PORTABLE_SCRIPT_REL: Final = "libexec/cloudvitals/cloudvitals.py"
TOOL_NAME: Final = "cloudvitals tray"
OFF_ROW: Final = ("agent", "switched off")
STOPPED_NOTE: Final = (
    "CloudVitals is stopped until the next login or a re-run of install"
)
EXIT_FAILED: Final = 1
EXIT_CANNOT: Final = 2
_FAILURES: Final = (mk_bundle.BuildFailed, launchd_agent.LaunchdError, OSError)
_REFUSALS: Final = (mk_bundle.Refused, mk_layout.LayoutError)
EPILOG: Final = (
    "Prerequisites: Python 3.12 or later and macOS 14 or later. bundle and install "
    "require the Swift 6.0 toolchain (and Inkscape to render AppIcon.icns from icon/ "
    "SVGs when no pre-rendered AppIcon.icns sits beside them); signed builds and "
    "install also require codesign and a signing identity in "
    "~/.config/swift_gate/signing.toml outside every checkout. "
    "Run order: run --mode bundle --bundle-out <dir> (optional, to verify compilation "
    "and bundle assembly), then --mode install from the repository's primary checkout, "
    "never a linked worktree. "
    "Exit codes: 0 done or, for status, healthy/off; 1 build, sign, notarize, "
    "launchd, or filesystem failure, or, for status, needs attention; 2 usage error, "
    "refused, or, for status, cannot judge (including not installed); 75 status "
    "launchctl or codesign call timed out; for enable and disable, 0 switched and "
    "2 could not; version exits 0 when given no foreign options."
)


class UsageError(Exception):
    """An option paired with the wrong mode or a missing required option."""


def load_layout() -> mk_layout.Layout:
    """Load and validate `layout.json`."""
    return mk_layout.load_layout(LAYOUT_FILE, name_keys=LAYOUT_NAME_KEYS)


def real_host() -> app_host.Host:  # pragma: only-on posix
    """Build this process's host with `ENTRY_SCRIPT` and the system fstab."""
    return app_host.real_host(ENTRY_SCRIPT, fstab=scratch_layout.DEFAULT_FSTAB)


def package_dir(host: app_host.Host) -> Path:
    """Return the Swift package folder (`app/`) beside the entry script."""
    return host.script.parent / "app"


def icon_resources(
    host: app_host.Host, scratch: Path
) -> Mapping[str, Path]:  # pragma: only-on posix
    """Build `AppIcon.icns` into `scratch` from the committed SVG drawings."""
    icns = app_icon.build_icns(LARGE_ICON, scratch, run=host.run, small_svg=SMALL_ICON)
    return {app_icon.ICNS_NAME: icns}


AUTOMATION_PROMPT: Final = (
    "CloudVitals asks the selected cloud storage provider app to quit cleanly "
    "during guided repair (restart-provider) before relaunching it."
)

DEFAULT_BUNDLE_OPTIONS: Final[mk_bundle.BundleOptions] = mk_bundle.BundleOptions(
    hardened_runtime=True,
    automation_prompt=AUTOMATION_PROMPT,
    entitlements=ENTITLEMENTS_FILE,
    plist_extra=MappingProxyType(
        {"CFBundleIconFile": app_icon.ICON_FILE_KEY, "LSUIElement": True}
    ),
    resources=icon_resources,
)


def bundle_options(
    *, portable_formula: str | None = None, secure_timestamp: bool = False
) -> mk_bundle.BundleOptions:
    """Return `BundleOptions` for local or portable notarizable builds."""
    if portable_formula is None and not secure_timestamp:
        return DEFAULT_BUNDLE_OPTIONS
    runtime = (
        None
        if portable_formula is None
        else {
            "formula": portable_formula,
            "python_rel": PORTABLE_PYTHON_REL,
            "script_rel": PORTABLE_SCRIPT_REL,
        }
    )
    return dataclasses.replace(
        DEFAULT_BUNDLE_OPTIONS,
        secure_timestamp=secure_timestamp,
        homebrew_runtime=runtime,
    )


def agent_environment(home: Path, fstab: Path | None) -> dict[str, str]:
    """Return extra LaunchAgent environment variables beside PATH."""
    return {} if fstab is None else scratch_layout.launchd_environment(home, fstab)


def build_parser() -> argparse.ArgumentParser:
    """Build the command-line parser; every argument is a named option."""
    parser = argparse.ArgumentParser(
        description=(
            "Bundle, install, inspect, and uninstall CloudVitals, the macOS "
            "FileProvider diagnostics and menu-bar monitor."
        ),
        epilog=EPILOG,
        formatter_class=help_formatter.UnsetHidingFormatter,
    )
    parser.add_argument("--mode", required=True, choices=MODES, help="what to do")
    parser.add_argument(
        "--format",
        choices=FORMATS,
        default="table",
        help="for --mode status: text lines or one JSON object",
    )
    parser.add_argument(
        "--bundle-out",
        type=Path,
        metavar="DIR",
        help="for --mode bundle: output directory for CloudVitals.app",
    )
    parser.add_argument(
        "--sign",
        action=argparse.BooleanOptionalAction,
        default=None,
        help="for --mode bundle: sign and verify (pass --no-sign to skip)",
    )
    parser.add_argument(
        "--portable-formula",
        metavar="FORMULA",
        help="for --mode bundle: emit homebrew-runtime.json for FORMULA",
    )
    parser.add_argument(
        "--secure-timestamp",
        action="store_true",
        default=None,
        help="for --mode bundle: sign with a secure timestamp (--timestamp)",
    )
    parser.add_argument(
        "--notarize-profile",
        metavar="PROFILE",
        help="for --mode bundle: notarize, staple, verify, and zip using PROFILE",
    )
    parser.add_argument(
        "--signing-config",
        metavar="FILE",
        help="for --mode bundle: signing config outside checkout; unset means ~/.config/swift_gate/signing.toml",
    )
    parser.add_argument(
        "--python",
        metavar="PATH",
        help="for --mode install: absolute Python path; if omitted, uses running interpreter",
    )
    parser.add_argument(
        "--cli-bin-dir",
        type=Path,
        metavar="DIR",
        help=(
            "for --mode install, uninstall, and status: directory for the "
            "cloudvitals CLI binary; if omitted, uses ~/.local/bin"
        ),
    )
    return parser


def _check_pairing(args: argparse.Namespace) -> None:
    """Refuse options containing NUL bytes or paired with the wrong mode."""
    for value in vars(args).values():
        if isinstance(value, (str, Path)) and "\x00" in str(value):
            raise UsageError("CLI options must not contain NUL bytes")
    if args.mode == "bundle" and args.bundle_out is None:
        raise UsageError("--mode bundle needs --bundle-out")
    bundle_opts = (
        args.bundle_out,
        args.sign,
        args.portable_formula,
        args.secure_timestamp,
        args.notarize_profile,
        args.signing_config,
    )
    if args.mode != "bundle" and any(v is not None for v in bundle_opts):
        raise UsageError(
            "--bundle-out, --sign/--no-sign, --portable-formula, --secure-timestamp, "
            "--notarize-profile, and --signing-config are for --mode bundle only"
        )
    if (
        args.mode == "bundle"
        and args.notarize_profile is not None
        and (args.sign is False or not bool(args.secure_timestamp))
    ):
        raise UsageError("--notarize-profile requires signing and --secure-timestamp")
    if args.mode != "status" and args.format != "table":
        raise UsageError(f"--format {args.format} is for --mode status only")
    if args.mode != "install" and args.python is not None:
        raise UsageError("--python is for --mode install only")
    if (
        args.mode not in ("install", "uninstall", "status")
        and args.cli_bin_dir is not None
    ):
        raise UsageError(
            "--cli-bin-dir is for --mode install, uninstall, and status only"
        )


def gather_status(
    host: app_host.Host,
    layout: mk_layout.Layout,
    cli_bin_dir: Path | None = None,
) -> mk_status.StatusReport:
    """Run all CloudVitals tray and CLI health checks and return the combined report."""
    bin_dir = cv_cli_bin.resolve_cli_bin_dir(cli_bin_dir, host.home)
    label = layout.launchd_label
    is_off, rows, reasons = mk_status.check_switch(host, label)
    if is_off:
        return mk_status.off_report(TOOL_NAME, (OFF_ROW,))
    paths = layout.paths(host.home)
    if not paths.launch_agent_plist.exists():
        cannot = mk_status.Reason(
            mk_status.CANNOT_JUDGE, "the app agent is not installed"
        )
        cli_row = cv_cli_bin.cli_status_row(bin_dir, layout)
        return mk_status.StatusReport(
            TOOL_NAME, (*rows, ("agent", "not installed"), cli_row), (*reasons, cannot)
        )
    legacy = (
        (
            paths.legacy_bundle,
            layout.bundle_id,
            app_location.agent_plists(paths.launch_agents_dir),
        )
        if paths.legacy_bundle != paths.app_bundle
        else None
    )
    for found_rows, found_reasons in (
        mk_status.check_agent(host, label, switch=tuple(reasons)),
        mk_status.check_app(host, paths.app_bundle, legacy=legacy),
        check_settings(paths.settings_file),
        cv_cli_bin.check_cli_binary(bin_dir, layout),
    ):
        rows += found_rows
        reasons += found_reasons
    return mk_status.StatusReport(TOOL_NAME, tuple(rows), tuple(reasons))


def _run_bundle(
    args: argparse.Namespace, host: app_host.Host, layout: mk_layout.Layout
) -> int:
    """Run `--mode bundle` through `mk_bundle` and optionally `sa_notarize`."""
    do_sign = True if args.sign is None else bool(args.sign)
    if args.notarize_profile is not None:
        mk_bundle.validate_notarize_profile(args.notarize_profile)
    options = bundle_options(
        portable_formula=args.portable_formula,
        secure_timestamp=bool(args.secure_timestamp),
    )
    code = mk_bundle.run_build(
        host,
        layout,
        package_dir(host),
        args.bundle_out,
        sign=do_sign,
        options=options,
        signing_config=args.signing_config,
    )
    if args.notarize_profile is not None:
        bundle = args.bundle_out / layout.app_name
        result = sa_notarize.notarize_bundle(
            host,
            bundle,
            keychain_profile=args.notarize_profile,
            out_zip=args.bundle_out / f"{layout.app_name}.zip",
        )
        print(f"notarized {result.zip_path} (sha256 {result.sha256})", file=host.out)
    return code


def _run_install(
    host: app_host.Host,
    layout: mk_layout.Layout,
    python: str,
    cli_bin_dir: Path | None,
) -> int:
    """Install CloudVitals.app, settings.json, the LaunchAgent, and the CLI binary."""
    app_install.refuse_linked_worktree(host)
    if not Path(python).is_absolute():
        raise mk_bundle.Refused(
            f"the interpreter {python} is not an absolute path; run install with one"
        )
    bin_dir = cv_cli_bin.resolve_cli_bin_dir(cli_bin_dir, host.home)
    pkg = package_dir(host)
    built_cli = cv_cli_bin.build_cli_binary(host, layout, pkg)
    plan = mk_agent.AppInstall(
        settings=build_settings(layout, python, host.script.resolve()),
        environment=agent_environment(host.home, host.fstab),
        stopped_note=STOPPED_NOTE,
        bundle=DEFAULT_BUNDLE_OPTIONS,
    )
    code = mk_agent.install_app(host, layout, pkg, plan)
    if code == 0:
        cv_cli_bin.install_cli_binary(host, layout, pkg, bin_dir, built=built_cli)
    return code


def _run_status(
    host: app_host.Host, layout: mk_layout.Layout, form: str, cli_bin_dir: Path | None
) -> int:
    """Print the tray and CLI health report in `form` and return its exit code."""
    report = gather_status(host, layout, cli_bin_dir)
    lines = (
        (mk_status.report_json(report),)
        if form == "json"
        else mk_status.format_lines(report)
    )
    for line in lines:
        print(line, file=host.out)
    return report.exit_code


def _run_switch(source: Callable[[], app_host.Host], *, on: bool) -> int:
    """Switch the app's own LaunchAgent on or off; 0 switched, 2 could not."""
    try:
        host = source()
        layout = load_layout()
    except (ValueError, launchd_agent.LaunchdError, OSError) as error:
        return mk_switch.report_unbuilt(tool=TOOL_NAME, on=on, error=error)
    return mk_switch.switch_own(host, layout, tool=TOOL_NAME, on=on)


def _run_hosted(args: argparse.Namespace, host: app_host.Host) -> int:
    """Dispatch modes that read or mutate the host through `host`."""
    layout = load_layout()
    if args.mode == "bundle":
        return _run_bundle(args, host, layout)
    if args.mode == "install":
        python = INTERPRETER if args.python is None else str(args.python)
        return _run_install(host, layout, python, args.cli_bin_dir)
    if args.mode == "uninstall":
        bin_dir = cv_cli_bin.resolve_cli_bin_dir(args.cli_bin_dir, host.home)
        mk_agent.uninstall_app(host, layout)
        cv_cli_bin.remove_cli_binary(host, layout, bin_dir)
        return 0
    return _run_status(host, layout, args.format, args.cli_bin_dir)


def _report(
    error: Exception,
    built: list[app_host.Host],
    given: app_host.Host | None,
    code: int,
) -> int:
    """Print `error` as one `ERROR:` line on stderr and return `code`."""
    owner = built[0] if built else given
    print(f"ERROR: {error}", file=owner.err if owner is not None else sys.stderr)
    return code


def main(
    argv: Sequence[str] | None = None,
    *,
    host: app_host.Host | None = None,
    out: TextIO | None = None,
) -> int:
    """Run one CLI mode and return its exit code; `host` replaces the real host."""
    stdio_utf8.force_utf8_streams(sys.stdout, sys.stderr)
    args = build_parser().parse_args(argv)
    built: list[app_host.Host] = []

    def source() -> app_host.Host:
        resolved = (
            host if host is not None else real_host()
        )  # pragma: no branch - tests pass host
        if out is not None:
            resolved = dataclasses.replace(resolved, out=out)
        built.append(resolved)
        return built[-1]

    try:
        _check_pairing(args)
        if args.mode == "version":
            print(load_layout().version, file=sys.stdout if out is None else out)
            return 0
        if args.mode in ("enable", "disable"):
            return _run_switch(source, on=args.mode == "enable")
        return _run_hosted(args, source())
    except (UsageError, *_REFUSALS) as error:
        return _report(error, built, host, EXIT_CANNOT)
    except _FAILURES as error:
        return _report(error, built, host, EXIT_FAILED)


if __name__ == "__main__":  # pragma: no cover - CLI entry point; main() is tested
    sys.exit(main(sys.argv[1:]))
