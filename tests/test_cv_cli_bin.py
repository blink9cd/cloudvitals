"""Tests for `cv_cli_bin` and `--cli-bin-dir` integration in `cloudvitals.py`.

All tests run against isolated temporary directories and mocked `Host.run` seams so
nothing touches the real home directory, `swift`, or `launchctl`.

Entry point assumptions: run via `python3 -m unittest test_cloudvitals`.
"""

from __future__ import annotations

import contextlib
import dataclasses
import io
import json
import stat
import subprocess
import sys
import unittest
from collections.abc import Sequence
from pathlib import Path
from unittest import mock

_ROOT = Path(__file__).resolve().parents[1]
_KIT_TESTS = _ROOT / "menubar_kit" / "tests"
sys.path.insert(0, str(_ROOT))
sys.path.insert(0, str(_KIT_TESTS))

import cloudvitals  # noqa: E402 - bootstraps src/ and shared libraries
import _mk_fixtures as fx  # noqa: E402 - test fixtures after sys.path bootstrap
import atomic_write  # noqa: E402 - on sys.path after cloudvitals import
import cv_cli_bin  # noqa: E402 - subject under test
import mk_agent  # noqa: E402 - on sys.path after bootstrap
import mk_bundle  # noqa: E402 - as above
import mk_layout  # noqa: E402 - as above
import mk_status  # noqa: E402 - as above


def _write_text(path: Path, text: str) -> None:
    """Write UTF-8 `text` atomically to `path`, creating parent directories."""
    path.parent.mkdir(parents=True, exist_ok=True)
    atomic_write.replace_bytes(path, text.encode("utf-8"))


def _write_settings(path: Path, payload: object) -> None:
    """Write `payload` as UTF-8 JSON to `path`, creating parent directories."""
    _write_text(path, json.dumps(payload))


def _make_kit(case: unittest.TestCase) -> fx.Kit:
    """Build an isolated fake host kit rooted at a fake `cloudvitals.py`."""
    kit = fx.make_kit(case)
    layout = cloudvitals.load_layout()
    kit.layout = layout
    kit.paths = layout.paths(kit.home)
    script = kit.home / "repo" / "cloudvitals.py"
    script.parent.mkdir(parents=True, exist_ok=True)
    atomic_write.replace_text(script, "#!/usr/bin/env python3\n")
    (script.parent / "app").mkdir(parents=True, exist_ok=True)
    kit.host = dataclasses.replace(kit.host, script=script, fstab=None)
    return kit


def _ok(stdout: str = "", stderr: str = "") -> subprocess.CompletedProcess[str]:
    """Build a zero-exit `CompletedProcess`."""
    return subprocess.CompletedProcess(
        args=["swift"], returncode=0, stdout=stdout, stderr=stderr
    )


class CliBinResolutionTest(unittest.TestCase):
    """Default and explicit `--cli-bin-dir` resolution and validation."""

    def test_default_cli_bin_dir_uses_home_or_process_home(self) -> None:
        kit = _make_kit(self)
        self.assertEqual(
            cv_cli_bin.default_cli_bin_dir(kit.home), kit.home / ".local" / "bin"
        )
        self.assertEqual(
            cv_cli_bin.default_cli_bin_dir(), Path.home() / ".local" / "bin"
        )

    def test_resolve_cli_bin_dir_handles_none_tilde_absolute_and_relative(self) -> None:
        kit = _make_kit(self)
        self.assertEqual(
            cv_cli_bin.resolve_cli_bin_dir(None, kit.home),
            kit.home / ".local" / "bin",
        )
        self.assertEqual(
            cv_cli_bin.resolve_cli_bin_dir(Path("~"), kit.home),
            kit.home,
        )
        self.assertEqual(
            cv_cli_bin.resolve_cli_bin_dir(Path("~/custom/bin"), kit.home),
            kit.home / "custom" / "bin",
        )
        absolute = kit.home / "opt" / "bin"
        self.assertEqual(cv_cli_bin.resolve_cli_bin_dir(absolute, kit.home), absolute)
        with self.assertRaises(mk_bundle.Refused):
            cv_cli_bin.resolve_cli_bin_dir(Path("relative/bin"), kit.home)

    def test_cli_bin_dir_rejected_outside_install_uninstall_status(self) -> None:
        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            code = cloudvitals.main(["--mode", "version", "--cli-bin-dir", "/tmp/bin"])
        self.assertEqual(code, 2)
        self.assertIn(
            "--cli-bin-dir is for --mode install, uninstall, and status only",
            err.getvalue(),
        )


class BuildAndInstallCliBinaryTest(unittest.TestCase):
    """Building, validating, and atomically installing the `cloudvitals` CLI binary."""

    def test_install_cli_binary_builds_and_installs_atomically_0755(self) -> None:
        kit = _make_kit(self)
        package = cloudvitals.package_dir(kit.host)
        scratch = mk_bundle.scratch_path(kit.host, kit.layout, package)
        product_dir = scratch / "release"
        product_dir.mkdir(parents=True, exist_ok=True)
        built = product_dir / "cloudvitals"
        atomic_write.replace_bytes(built, b"#!/bin/sh\necho ok\n", mode=0o755)

        seen_argvs: list[list[str]] = []

        def fake_run(
            argv: Sequence[str], *, cwd: Path, timeout: float
        ) -> subprocess.CompletedProcess[str]:
            seen_argvs.append(list(argv))
            if "--show-bin-path" in argv:
                return _ok(stdout=f"{product_dir}\n")
            return _ok()

        host = dataclasses.replace(kit.host, run=fake_run)
        bin_dir = kit.home / "custom-bin"
        dest = cv_cli_bin.install_cli_binary(host, kit.layout, package, bin_dir)

        self.assertEqual(dest, bin_dir / "cloudvitals")
        self.assertEqual(dest.read_bytes(), b"#!/bin/sh\necho ok\n")
        if sys.platform != "win32":
            self.assertEqual(stat.S_IMODE(dest.stat().st_mode), 0o755)
            for folder in (scratch.parent.parent, scratch.parent, scratch):
                self.assertEqual(stat.S_IMODE(folder.stat().st_mode), 0o700)
        self.assertEqual(len(seen_argvs), 2)
        self.assertIn("--product", seen_argvs[0])
        self.assertIn("cloudvitals", seen_argvs[0])
        self.assertIn(f"installed cloudvitals CLI at {dest}", kit.out.getvalue())

        bin_dir_prebuilt = kit.home / "prebuilt-bin"
        dest2 = cv_cli_bin.install_cli_binary(
            host, kit.layout, package, bin_dir_prebuilt, built=built
        )
        self.assertEqual(dest2, bin_dir_prebuilt / "cloudvitals")
        self.assertEqual(len(seen_argvs), 2)

    def test_build_cli_binary_handles_timeout_and_oserror(self) -> None:
        kit = _make_kit(self)
        package = cloudvitals.package_dir(kit.host)

        def timeout_run(
            argv: Sequence[str], *, cwd: Path, timeout: float
        ) -> subprocess.CompletedProcess[str]:
            raise subprocess.TimeoutExpired(argv, timeout)

        with self.assertRaisesRegex(mk_bundle.BuildFailed, "timed out"):
            cv_cli_bin.build_cli_binary(
                dataclasses.replace(kit.host, run=timeout_run), kit.layout, package
            )

        def os_error_run(
            argv: Sequence[str], *, cwd: Path, timeout: float
        ) -> subprocess.CompletedProcess[str]:
            raise FileNotFoundError("swift")

        with self.assertRaisesRegex(mk_bundle.BuildFailed, "could not run swift"):
            cv_cli_bin.build_cli_binary(
                dataclasses.replace(kit.host, run=os_error_run), kit.layout, package
            )

    def test_build_cli_binary_handles_build_and_bin_path_failures(self) -> None:
        kit = _make_kit(self)
        package = cloudvitals.package_dir(kit.host)

        def failed_build(
            argv: Sequence[str], *, cwd: Path, timeout: float
        ) -> subprocess.CompletedProcess[str]:
            return subprocess.CompletedProcess(
                args=argv, returncode=1, stdout="", stderr="compile error\n"
            )

        with self.assertRaisesRegex(mk_bundle.BuildFailed, "compile error"):
            cv_cli_bin.build_cli_binary(
                dataclasses.replace(kit.host, run=failed_build), kit.layout, package
            )

        def empty_bin_path(
            argv: Sequence[str], *, cwd: Path, timeout: float
        ) -> subprocess.CompletedProcess[str]:
            if "--show-bin-path" in argv:
                return _ok(stdout="\n")
            return _ok()

        with self.assertRaisesRegex(mk_bundle.BuildFailed, "did not name"):
            cv_cli_bin.build_cli_binary(
                dataclasses.replace(kit.host, run=empty_bin_path), kit.layout, package
            )

    def test_build_cli_binary_rejects_missing_or_outside_product(self) -> None:
        kit = _make_kit(self)
        package = cloudvitals.package_dir(kit.host)
        scratch = mk_bundle.scratch_path(kit.host, kit.layout, package)
        empty_dir = scratch / "empty-release"
        empty_dir.mkdir(parents=True, exist_ok=True)

        def missing_product(
            argv: Sequence[str], *, cwd: Path, timeout: float
        ) -> subprocess.CompletedProcess[str]:
            return _ok(stdout=f"{empty_dir}\n") if "--show-bin-path" in argv else _ok()

        with self.assertRaisesRegex(mk_bundle.BuildFailed, "left no cloudvitals"):
            cv_cli_bin.build_cli_binary(
                dataclasses.replace(kit.host, run=missing_product), kit.layout, package
            )

        outside = kit.home / "outside"
        outside.mkdir(parents=True, exist_ok=True)
        atomic_write.replace_bytes(outside / "cloudvitals", b"bin", mode=0o755)

        def outside_product(
            argv: Sequence[str], *, cwd: Path, timeout: float
        ) -> subprocess.CompletedProcess[str]:
            return _ok(stdout=f"{outside}\n") if "--show-bin-path" in argv else _ok()

        with self.assertRaisesRegex(mk_bundle.BuildFailed, "outside the scratch"):
            cv_cli_bin.build_cli_binary(
                dataclasses.replace(kit.host, run=outside_product), kit.layout, package
            )


class UninstallStatusAndMainIntegrationTest(unittest.TestCase):
    """CLI binary lifecycle through `cloudvitals.main` for install, uninstall, and status."""

    def test_install_skips_cli_when_install_app_returns_nonzero(self) -> None:
        kit = _make_kit(self)
        with (
            mock.patch.object(
                cv_cli_bin,
                "build_cli_binary",
                return_value=kit.home / "scratch" / "cloudvitals",
            ),
            mock.patch.object(mk_agent, "install_app", return_value=1),
            mock.patch.object(cv_cli_bin, "install_cli_binary") as cli_mock,
        ):
            code = cloudvitals.main(
                ["--mode", "install", "--python", "/usr/bin/python3"], host=kit.host
            )
        self.assertEqual(code, 1)
        cli_mock.assert_not_called()

    def test_check_cli_binary_rejects_symlink(self) -> None:
        kit = _make_kit(self)
        target = kit.home / "real-bin" / "cloudvitals"
        target.parent.mkdir(parents=True, exist_ok=True)
        atomic_write.replace_bytes(target, b"#!/bin/sh\n", mode=0o755)
        bin_dir = kit.home / "link-bin"
        bin_dir.mkdir()
        (bin_dir / "cloudvitals").symlink_to(target)
        rows, reasons = cv_cli_bin.check_cli_binary(bin_dir, kit.layout)
        self.assertEqual(rows, [("cli", f"not installed ({bin_dir / 'cloudvitals'})")])
        self.assertEqual(len(reasons), 1)

    def test_uninstall_removes_cli_binary_when_present_and_ignores_when_absent(
        self,
    ) -> None:
        kit = _make_kit(self)
        bin_dir = kit.home / "bin"
        bin_dir.mkdir()
        cli_path = bin_dir / "cloudvitals"
        atomic_write.replace_bytes(cli_path, b"bin", mode=0o755)

        with mock.patch.object(mk_agent, "uninstall_app"):
            code = cloudvitals.main(
                ["--mode", "uninstall", "--cli-bin-dir", str(bin_dir)], host=kit.host
            )
        self.assertEqual(code, 0)
        self.assertFalse(cli_path.exists())
        self.assertIn(f"removed cloudvitals CLI at {cli_path}", kit.out.getvalue())

        # Second uninstall with CLI already absent succeeds cleanly.
        with mock.patch.object(mk_agent, "uninstall_app"):
            code = cloudvitals.main(
                ["--mode", "uninstall", "--cli-bin-dir", str(bin_dir)], host=kit.host
            )
        self.assertEqual(code, 0)

    def test_status_reports_missing_cli_binary_as_needs_attention(self) -> None:
        kit = _make_kit(self)
        kit.paths.launch_agent_plist.parent.mkdir(parents=True, exist_ok=True)
        atomic_write.replace_text(kit.paths.launch_agent_plist, "<plist/>")
        kit.paths.settings_file.parent.mkdir(parents=True, exist_ok=True)
        atomic_write.replace_text(
            kit.paths.settings_file,
            json.dumps(
                {
                    "format": cloudvitals.SETTINGS_FORMAT,
                    "python": "/usr/bin/python3",
                    "script": str(kit.host.script),
                    "cli_executable": "cloudvitals",
                }
            ),
        )
        bin_dir = kit.home / "empty-bin"
        with (
            mock.patch.object(mk_status, "check_switch", return_value=(False, [], [])),
            mock.patch.object(
                mk_status, "check_agent", return_value=([("agent", "running")], [])
            ),
            mock.patch.object(
                mk_status, "check_app", return_value=([("app", "signed")], [])
            ),
        ):
            code = cloudvitals.main(
                ["--mode", "status", "--cli-bin-dir", str(bin_dir), "--format", "json"],
                host=kit.host,
            )
        self.assertEqual(code, 1)
        doc = json.loads(kit.out.getvalue())
        self.assertEqual(doc["verdict"], "needs attention")
        self.assertIn("not installed", str(doc))


class StatusModeTest(unittest.TestCase):
    """`--mode status` covers off, not installed, healthy, and degraded settings."""

    def test_status_switched_off_returns_0(self) -> None:
        kit = _make_kit(self)
        with mock.patch.object(mk_status, "check_switch", return_value=(True, [], [])):
            code = cloudvitals.main(
                ["--mode", "status", "--format", "json"], host=kit.host
            )
        self.assertEqual(code, 0)
        doc = json.loads(kit.out.getvalue())
        self.assertEqual(doc["verdict"], "off")

    def test_status_not_installed_returns_2(self) -> None:
        kit = _make_kit(self)
        with mock.patch.object(mk_status, "check_switch", return_value=(False, [], [])):
            code = cloudvitals.main(["--mode", "status"], host=kit.host)
        self.assertEqual(code, 2)
        self.assertIn("not installed", kit.out.getvalue())

    def test_status_healthy_installed_returns_0(self) -> None:
        kit = _make_kit(self)
        fake_py = kit.home / "bin" / "python3"
        _write_text(fake_py, "")
        _write_text(kit.paths.launch_agent_plist, "<plist/>")
        _write_settings(
            kit.paths.settings_file,
            {
                "format": cloudvitals.SETTINGS_FORMAT,
                "python": str(fake_py),
                "script": str(kit.host.script),
                "cli_executable": "cloudvitals",
            },
        )
        cli_bin = kit.home / ".local" / "bin" / "cloudvitals"
        cli_bin.parent.mkdir(parents=True, exist_ok=True)
        atomic_write.replace_bytes(cli_bin, b"#!/bin/sh\n", mode=0o755)
        with (
            mock.patch.object(mk_status, "check_switch", return_value=(False, [], [])),
            mock.patch.object(
                mk_status, "check_agent", return_value=([("agent", "running")], [])
            ),
            mock.patch.object(
                mk_status, "check_app", return_value=([("app", "signed")], [])
            ),
        ):
            code = cloudvitals.main(["--mode", "status"], host=kit.host)
        self.assertEqual(code, 0)
        self.assertIn("healthy", kit.out.getvalue())
        self.assertIn("installed", kit.out.getvalue())

    def test_check_settings_variants(self) -> None:
        kit = _make_kit(self)
        settings_file = kit.paths.settings_file

        rows, reasons = cloudvitals.check_settings(settings_file)
        self.assertEqual(rows, [("settings", "unreadable")])
        self.assertEqual(len(reasons), 1)

        _write_settings(settings_file, ["not", "an", "object"])
        rows, reasons = cloudvitals.check_settings(settings_file)
        self.assertEqual(rows, [("settings", "unreadable")])
        self.assertEqual(len(reasons), 1)

        _write_settings(settings_file, {"format": 99})
        rows, reasons = cloudvitals.check_settings(settings_file)
        self.assertEqual(rows, [("settings", "unsupported format")])
        self.assertEqual(len(reasons), 1)

        _write_settings(
            settings_file,
            {
                "format": cloudvitals.SETTINGS_FORMAT,
                "python": "relative/py",
                "script": str(kit.home / "does-not-exist.py"),
                "cli_executable": "../bad",
            },
        )
        rows, reasons = cloudvitals.check_settings(settings_file)
        self.assertIn(("python", "invalid"), rows)
        self.assertIn(("script", "missing"), rows)
        self.assertIn(("cli_executable", "invalid"), rows)
        self.assertEqual(len(reasons), 3)

        for bad_script in (f"{kit.host.script}\x00bad", "relative/cloudvitals.py"):
            _write_settings(
                settings_file,
                {
                    "format": cloudvitals.SETTINGS_FORMAT,
                    "python": str(kit.home / "missing-python3"),
                    "script": bad_script,
                    "cli_executable": "",
                },
            )
            rows, reasons = cloudvitals.check_settings(settings_file)
            self.assertIn(("python", "missing"), rows)
            self.assertIn(("script", "invalid"), rows)
            self.assertIn(("cli_executable", "invalid"), rows)
            self.assertEqual(len(reasons), 3)

        fake_py = kit.home / "bin" / "python3"
        _write_text(fake_py, "")
        _write_settings(
            settings_file,
            {
                "format": cloudvitals.SETTINGS_FORMAT,
                "python": str(fake_py),
                "script": str(kit.host.script),
                "cli_executable": "cloudvitals",
            },
        )
        rows, reasons = cloudvitals.check_settings(settings_file)
        self.assertIn(("python", "present"), rows)
        self.assertIn(("script", "present"), rows)
        self.assertIn(("cli_executable", "present"), rows)
        self.assertEqual(reasons, [])

    def test_status_without_legacy_bundle_difference(self) -> None:
        kit = _make_kit(self)
        fake_py = kit.home / "bin" / "python3"
        _write_text(fake_py, "")
        _write_text(kit.paths.launch_agent_plist, "<plist/>")
        _write_settings(
            kit.paths.settings_file,
            {
                "format": cloudvitals.SETTINGS_FORMAT,
                "python": str(fake_py),
                "script": str(kit.host.script),
                "cli_executable": "cloudvitals",
            },
        )
        no_app_dir_layout = mk_layout.Layout(
            version="0.1.0",
            bundle_id="local.cloudvitals.menubar",
            launchd_label="local.cloudvitals.menubar",
            display_name="CloudVitals",
            app_name="CloudVitals.app",
            executable="cloudvitals-menubar",
            data_dir="Library/Application Support/cloudvitals",
            settings_file="Library/Application Support/cloudvitals/settings.json",
            signing_config=".config/swift_gate/signing.toml",
            launch_agents_dir="Library/LaunchAgents",
            extras={"cli_executable": "cloudvitals"},
            app_dir=None,
        )
        cli_bin = kit.home / ".local" / "bin" / "cloudvitals"
        cli_bin.parent.mkdir(parents=True, exist_ok=True)
        atomic_write.replace_bytes(cli_bin, b"#!/bin/sh\n", mode=0o755)
        with (
            mock.patch.object(
                cloudvitals, "load_layout", return_value=no_app_dir_layout
            ),
            mock.patch.object(mk_status, "check_switch", return_value=(False, [], [])),
            mock.patch.object(mk_status, "check_agent", return_value=([], [])),
            mock.patch.object(
                mk_status, "check_app", return_value=([], [])
            ) as app_mock,
        ):
            code = cloudvitals.main(["--mode", "status"], host=kit.host)
        self.assertEqual(code, 0)
        self.assertIsNone(app_mock.call_args.kwargs["legacy"])


if __name__ == "__main__":
    unittest.main()
