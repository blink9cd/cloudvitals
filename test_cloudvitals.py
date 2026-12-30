"""Tests for `cloudvitals.py` (installer, bundler, and status CLI).

All tests run against fake `menubar_kit` / `signed_app` host seams in temporary
directories so nothing here touches the real home directory, `launchctl`, `swift`,
`codesign`, or `notarytool`.

Entry point assumptions: run directly via `python3 -m unittest test_cloudvitals`.
"""

from __future__ import annotations

import contextlib
import dataclasses
import io
import json
import plistlib
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

_HERE = Path(__file__).resolve().parent
_SUITE_DIR = _HERE / "tests"
_KIT_TESTS = _HERE / "menubar_kit" / "tests"
sys.path.insert(0, str(_HERE))
sys.path.insert(0, str(_SUITE_DIR))
sys.path.insert(0, str(_KIT_TESTS))

import cloudvitals  # noqa: E402 - subject under test (bootstraps shared libraries)
import _mk_fixtures as fx  # noqa: E402 - test fixtures after sys.path bootstrap
import app_icon  # noqa: E402 - on sys.path once cloudvitals is imported
import atomic_write  # noqa: E402 - as above
import launchd_agent  # noqa: E402 - on sys.path once _mk_fixtures is imported
import mk_agent  # noqa: E402 - as above
import mk_bundle  # noqa: E402 - as above
import sa_notarize  # noqa: E402 - as above
import scratch_layout  # noqa: E402 - as above


def load_tests(
    loader: unittest.TestLoader,
    standard_tests: unittest.TestSuite,
    pattern: str | None,
) -> unittest.TestSuite:
    """Run this module's own tests and every grouped suite under `tests/`."""
    del pattern
    standard_tests.addTests(
        loader.discover(str(_SUITE_DIR), top_level_dir=str(_SUITE_DIR))
    )
    return standard_tests


def _write_text(path: Path, text: str) -> None:
    """Write UTF-8 `text` atomically to `path`, creating parent directories."""
    path.parent.mkdir(parents=True, exist_ok=True)
    atomic_write.replace_bytes(path, text.encode("utf-8"))


def _make_host_kit(case: unittest.TestCase) -> fx.Kit:
    """Build an isolated fake host kit rooted at `cloudvitals.py`."""
    kit = fx.make_kit(case)
    layout = cloudvitals.load_layout()
    kit.layout = layout
    kit.paths = layout.paths(kit.home)
    script = kit.home / "repo" / "cloudvitals.py"
    _write_text(script, "#!/usr/bin/env python3\n")
    (script.parent / "app").mkdir(parents=True, exist_ok=True)
    kit.host = dataclasses.replace(kit.host, script=script, fstab=None)
    return kit


class ParserAndBootstrapTest(unittest.TestCase):
    """CLI parser defaults, epilog, layout loader, and bootstrap error path."""

    def test_help_shows_defaults_prerequisites_and_exit_codes(self) -> None:
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf), self.assertRaises(SystemExit) as ctx:
            cloudvitals.build_parser().parse_args(["--help"])
        self.assertEqual(ctx.exception.code, 0)
        text = " ".join(buf.getvalue().split())
        self.assertIn("Prerequisites:", text)
        self.assertIn("Exit codes:", text)
        self.assertIn("(default: table)", text)
        self.assertNotIn(
            "--mode {version,bundle,install,uninstall,status,enable,disable} what to do (default:",
            text,
        )

    def test_mode_is_required(self) -> None:
        with (
            contextlib.redirect_stderr(io.StringIO()),
            self.assertRaises(SystemExit) as ctx,
        ):
            cloudvitals.main([])
        self.assertEqual(ctx.exception.code, 2)

    def test_find_kit_src_raises_when_missing(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            deep = Path(tmp) / "a" / "b" / "c" / "d" / "e" / "script.py"
            deep.parent.mkdir(parents=True)
            with self.assertRaises(ImportError):
                cloudvitals._find_kit_src(deep)

    def test_load_layout_reads_cli_executable(self) -> None:
        layout = cloudvitals.load_layout()
        self.assertEqual(layout.app_name, "CloudVitals.app")
        self.assertEqual(layout.executable, "cloudvitals-menubar")
        self.assertEqual(layout.extras["cli_executable"], "cloudvitals")

    def test_version_mode_prints_layout_version(self) -> None:
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            code = cloudvitals.main(["--mode", "version"])
        self.assertEqual(code, 0)
        self.assertEqual(buf.getvalue().strip(), cloudvitals.load_layout().version)

        direct = io.StringIO()
        code = cloudvitals.main(["--mode", "version"], out=direct)
        self.assertEqual(code, 0)
        self.assertEqual(direct.getvalue().strip(), cloudvitals.load_layout().version)


class OptionPairingTest(unittest.TestCase):
    """Invalid flag pairings exit 2 with a single ERROR line."""

    def _run_invalid(self, argv: list[str]) -> tuple[int, str]:
        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            code = cloudvitals.main(argv)
        return code, err.getvalue()

    def test_bundle_requires_bundle_out(self) -> None:
        code, err = self._run_invalid(["--mode", "bundle"])
        self.assertEqual(code, 2)
        self.assertIn("--mode bundle needs --bundle-out", err)

    def test_bundle_options_rejected_outside_bundle_mode(self) -> None:
        for extra in (
            ["--bundle-out", "/tmp/out"],
            ["--no-sign"],
            ["--portable-formula", "cloudvitals"],
            ["--secure-timestamp"],
            ["--notarize-profile", "dev-profile"],
            ["--signing-config", "/tmp/signing.toml"],
        ):
            code, err = self._run_invalid(["--mode", "version", *extra])
            self.assertEqual(code, 2, extra)
            self.assertIn("--mode bundle only", err)

    def test_notarize_profile_requires_signing_and_secure_timestamp(self) -> None:
        for argv in (
            [
                "--mode",
                "bundle",
                "--bundle-out",
                "/tmp/out",
                "--notarize-profile",
                "dev",
            ],
            [
                "--mode",
                "bundle",
                "--bundle-out",
                "/tmp/out",
                "--no-sign",
                "--secure-timestamp",
                "--notarize-profile",
                "dev",
            ],
        ):
            code, err = self._run_invalid(argv)
            self.assertEqual(code, 2, argv)
            self.assertIn(
                "--notarize-profile requires signing and --secure-timestamp", err
            )

    def test_format_rejected_outside_status_mode(self) -> None:
        code, err = self._run_invalid(["--mode", "version", "--format", "json"])
        self.assertEqual(code, 2)
        self.assertIn("--format json is for --mode status only", err)

    def test_python_rejected_outside_install_mode(self) -> None:
        code, err = self._run_invalid(
            ["--mode", "version", "--python", "/usr/bin/python3"]
        )
        self.assertEqual(code, 2)
        self.assertIn("--python is for --mode install only", err)

    def test_nul_byte_in_option_is_rejected(self) -> None:
        code, err = self._run_invalid(
            ["--mode", "install", "--python", "/usr/bin/python3\x00bad"]
        )
        self.assertEqual(code, 2)
        self.assertIn("NUL", err)


class BundleModeTest(unittest.TestCase):
    """`--mode bundle` delegates to `mk_bundle`, `app_icon`, and `sa_notarize`."""

    def test_icon_resources_builds_icns_from_svgs(self) -> None:
        kit = _make_host_kit(self)
        scratch = kit.home / "scratch"
        scratch.mkdir()
        fake_icns = scratch / app_icon.ICNS_NAME
        with mock.patch.object(
            app_icon, "build_icns", return_value=fake_icns
        ) as build_mock:
            resources = cloudvitals.icon_resources(kit.host, scratch)
        self.assertEqual(resources, {app_icon.ICNS_NAME: fake_icns})
        build_mock.assert_called_once_with(
            cloudvitals.LARGE_ICON,
            scratch,
            run=kit.host.run,
            small_svg=cloudvitals.SMALL_ICON,
        )

    def test_bundle_options_local_vs_portable(self) -> None:
        self.assertTrue(cloudvitals.ENTITLEMENTS_FILE.is_file())
        entitlements_doc = plistlib.loads(cloudvitals.ENTITLEMENTS_FILE.read_bytes())
        self.assertIs(
            entitlements_doc.get("com.apple.security.automation.apple-events"), True
        )

        default_opts = cloudvitals.bundle_options()
        self.assertIs(default_opts, cloudvitals.DEFAULT_BUNDLE_OPTIONS)
        self.assertTrue(default_opts.hardened_runtime)
        self.assertEqual(default_opts.automation_prompt, cloudvitals.AUTOMATION_PROMPT)
        self.assertEqual(default_opts.entitlements, cloudvitals.ENTITLEMENTS_FILE)
        self.assertIn("restart-provider", cloudvitals.AUTOMATION_PROMPT)
        self.assertEqual(
            default_opts.plist_extra,
            {
                "CFBundleIconFile": app_icon.ICON_FILE_KEY,
                "LSUIElement": True,
            },
        )

        portable_opts = cloudvitals.bundle_options(
            portable_formula="cloudvitals", secure_timestamp=True
        )
        self.assertTrue(portable_opts.secure_timestamp)
        self.assertEqual(portable_opts.automation_prompt, cloudvitals.AUTOMATION_PROMPT)
        self.assertEqual(portable_opts.entitlements, cloudvitals.ENTITLEMENTS_FILE)
        self.assertIs(portable_opts.plist_extra["LSUIElement"], True)
        self.assertEqual(
            portable_opts.homebrew_runtime,
            {
                "formula": "cloudvitals",
                "python_rel": cloudvitals.PORTABLE_PYTHON_REL,
                "script_rel": cloudvitals.PORTABLE_SCRIPT_REL,
            },
        )

        ts_only = cloudvitals.bundle_options(secure_timestamp=True)
        self.assertTrue(ts_only.secure_timestamp)
        self.assertEqual(ts_only.automation_prompt, cloudvitals.AUTOMATION_PROMPT)
        self.assertEqual(ts_only.entitlements, cloudvitals.ENTITLEMENTS_FILE)
        self.assertIsNone(ts_only.homebrew_runtime)

    def test_bundle_default_signed_and_unsigned(self) -> None:
        kit = _make_host_kit(self)
        out_dir = kit.home / "dist"
        with mock.patch.object(mk_bundle, "run_build", return_value=0) as build_mock:
            code = cloudvitals.main(
                ["--mode", "bundle", "--bundle-out", str(out_dir)], host=kit.host
            )
        self.assertEqual(code, 0)
        self.assertTrue(build_mock.call_args.kwargs["sign"])

        with mock.patch.object(mk_bundle, "run_build", return_value=0) as build_mock:
            code = cloudvitals.main(
                ["--mode", "bundle", "--bundle-out", str(out_dir), "--no-sign"],
                host=kit.host,
            )
        self.assertEqual(code, 0)
        self.assertFalse(build_mock.call_args.kwargs["sign"])

    def test_bundle_with_notarize_profile(self) -> None:
        kit = _make_host_kit(self)
        out_dir = kit.home / "dist"
        fake_result = sa_notarize.NotarizeResult(
            zip_path=out_dir / "CloudVitals.app.zip",
            sha256="a" * 64,
            submission_id="sub-123",
        )
        with (
            mock.patch.object(mk_bundle, "run_build", return_value=0) as build_mock,
            mock.patch.object(
                sa_notarize, "notarize_bundle", return_value=fake_result
            ) as notarize_mock,
        ):
            code = cloudvitals.main(
                [
                    "--mode",
                    "bundle",
                    "--bundle-out",
                    str(out_dir),
                    "--portable-formula",
                    "cloudvitals",
                    "--secure-timestamp",
                    "--notarize-profile",
                    "release-profile",
                    "--signing-config",
                    "~/.config/swift_gate/release.toml",
                ],
                host=kit.host,
            )
        self.assertEqual(code, 0)
        self.assertEqual(
            build_mock.call_args.kwargs["signing_config"],
            "~/.config/swift_gate/release.toml",
        )
        notarize_mock.assert_called_once_with(
            kit.host,
            out_dir / "CloudVitals.app",
            keychain_profile="release-profile",
            out_zip=out_dir / "CloudVitals.app.zip",
        )
        self.assertIn("notarized", kit.out.getvalue())
        self.assertIn("a" * 64, kit.out.getvalue())

    def test_bundle_build_failure_exits_1(self) -> None:
        kit = _make_host_kit(self)
        with mock.patch.object(
            mk_bundle, "run_build", side_effect=mk_bundle.BuildFailed("swift failed")
        ):
            code = cloudvitals.main(
                ["--mode", "bundle", "--bundle-out", str(kit.home / "dist")],
                host=kit.host,
            )
        self.assertEqual(code, 1)
        self.assertIn("ERROR: swift failed", kit.err.getvalue())


class InstallAndUninstallTest(unittest.TestCase):
    """`--mode install` and `--mode uninstall` with mocked host seams."""

    def test_install_delegates_to_mk_agent_install_app(self) -> None:
        kit = _make_host_kit(self)
        fake_built = kit.home / "scratch" / "cloudvitals"
        order: list[str] = []

        def fake_build(*args: object, **kwargs: object) -> Path:
            del args, kwargs
            order.append("build_cli")
            return fake_built

        def fake_install_app(*args: object, **kwargs: object) -> int:
            del args, kwargs
            order.append("install_app")
            return 0

        with (
            mock.patch.object(
                cloudvitals.cv_cli_bin, "build_cli_binary", side_effect=fake_build
            ) as cli_build_mock,
            mock.patch.object(
                mk_agent, "install_app", side_effect=fake_install_app
            ) as install_mock,
            mock.patch.object(
                cloudvitals.cv_cli_bin, "install_cli_binary"
            ) as cli_install_mock,
        ):
            code = cloudvitals.main(
                ["--mode", "install", "--python", "/usr/bin/python3"],
                host=kit.host,
            )
        self.assertEqual(code, 0)
        self.assertEqual(order, ["build_cli", "install_app"])
        cli_build_mock.assert_called_once_with(
            kit.host, kit.layout, cloudvitals.package_dir(kit.host)
        )
        install_mock.assert_called_once()
        cli_install_mock.assert_called_once_with(
            kit.host,
            kit.layout,
            cloudvitals.package_dir(kit.host),
            kit.home / ".local" / "bin",
            built=fake_built,
        )
        plan = install_mock.call_args.args[3]
        self.assertIsInstance(plan, mk_agent.AppInstall)
        assert plan.settings is not None
        decoded = json.loads(plan.settings.decode("utf-8"))
        self.assertEqual(decoded["format"], cloudvitals.SETTINGS_FORMAT)
        self.assertEqual(decoded["python"], "/usr/bin/python3")
        self.assertEqual(decoded["cli_executable"], "cloudvitals")
        self.assertEqual(decoded["script"], str(kit.host.script.resolve()))

    def test_install_cli_build_failure_skips_install_app(self) -> None:
        kit = _make_host_kit(self)
        with (
            mock.patch.object(
                cloudvitals.cv_cli_bin,
                "build_cli_binary",
                side_effect=mk_bundle.BuildFailed("cli compile failed"),
            ),
            mock.patch.object(mk_agent, "install_app") as install_mock,
        ):
            code = cloudvitals.main(
                ["--mode", "install", "--python", "/usr/bin/python3"],
                host=kit.host,
            )
        self.assertEqual(code, 1)
        install_mock.assert_not_called()
        self.assertIn("ERROR: cli compile failed", kit.err.getvalue())

    def test_install_refuses_relative_python(self) -> None:
        kit = _make_host_kit(self)
        code = cloudvitals.main(
            ["--mode", "install", "--python", "relative/python3"],
            host=kit.host,
        )
        self.assertEqual(code, 2)
        self.assertIn("not an absolute path", kit.err.getvalue())

    def test_install_refuses_linked_worktree(self) -> None:
        kit = _make_host_kit(self)
        with mock.patch.object(
            cloudvitals.app_install,
            "refuse_linked_worktree",
            side_effect=mk_bundle.Refused("linked worktree"),
        ):
            code = cloudvitals.main(["--mode", "install"], host=kit.host)
        self.assertEqual(code, 2)
        self.assertIn("ERROR: linked worktree", kit.err.getvalue())

    def test_agent_environment_handles_none_and_fstab(self) -> None:
        kit = _make_host_kit(self)
        self.assertEqual(cloudvitals.agent_environment(kit.home, None), {})
        fstab = kit.home / "fstab"
        _write_text(fstab, "")
        with mock.patch.object(
            scratch_layout, "launchd_environment", return_value={"TMPDIR": "/tmp/x"}
        ) as env_mock:
            env = cloudvitals.agent_environment(kit.home, fstab)
        self.assertEqual(env, {"TMPDIR": "/tmp/x"})
        env_mock.assert_called_once_with(kit.home, fstab)

    def test_uninstall_delegates_to_mk_agent_uninstall_app(self) -> None:
        kit = _make_host_kit(self)
        with (
            mock.patch.object(mk_agent, "uninstall_app") as uninstall_mock,
            mock.patch.object(
                cloudvitals.cv_cli_bin, "remove_cli_binary"
            ) as remove_cli_mock,
        ):
            code = cloudvitals.main(["--mode", "uninstall"], host=kit.host)
        self.assertEqual(code, 0)
        uninstall_mock.assert_called_once()
        remove_cli_mock.assert_called_once_with(
            kit.host, kit.layout, kit.home / ".local" / "bin"
        )

    def test_main_honors_out_parameter_in_hosted_modes(self) -> None:
        kit = _make_host_kit(self)
        custom_out = io.StringIO()
        with mock.patch.object(
            cloudvitals.mk_status, "check_switch", return_value=(True, [], [])
        ):
            code = cloudvitals.main(
                ["--mode", "status", "--format", "json"],
                host=kit.host,
                out=custom_out,
            )
        self.assertEqual(code, 0)
        self.assertEqual(json.loads(custom_out.getvalue())["verdict"], "off")
        self.assertEqual(kit.out.getvalue(), "")

    def test_install_cli_binary_refuses_symlink_source(self) -> None:
        kit = _make_host_kit(self)
        target = kit.home / "real-cli"
        atomic_write.replace_bytes(target, b"#!/bin/sh\n", mode=0o755)
        link = kit.home / "link-cli"
        link.symlink_to(target)
        with self.assertRaises(atomic_write.ReadRefused):
            cloudvitals.cv_cli_bin.install_cli_binary(
                kit.host,
                kit.layout,
                cloudvitals.package_dir(kit.host),
                kit.home / "bin",
                built=link,
            )


class RealHostTest(unittest.TestCase):
    """`real_host` passes the entry script and system fstab."""

    @unittest.skipIf(sys.platform == "win32", "macOS host seam only")
    def test_real_host_uses_entry_script_and_system_fstab(self) -> None:
        with mock.patch.object(launchd_agent, "real_launchctl"):
            host = cloudvitals.real_host()
        self.assertEqual(host.script, cloudvitals.ENTRY_SCRIPT)
        self.assertEqual(host.fstab, scratch_layout.DEFAULT_FSTAB)


if __name__ == "__main__":
    unittest.main()
