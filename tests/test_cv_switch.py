"""Tests for `--mode enable` and `--mode disable` in `cloudvitals.py`.

All tests run against isolated fake hosts so nothing touches the real launchd domain.

Entry point assumptions: discovered via `test_cloudvitals.py` or run directly with
`unittest` / `pytest`.
"""

from __future__ import annotations

import contextlib
import io
import sys
import unittest
from pathlib import Path
from unittest import mock

_ROOT = Path(__file__).resolve().parents[1]
if str(_ROOT) not in sys.path:  # pragma: no cover - already on sys.path via discovery
    sys.path.insert(0, str(_ROOT))

import cloudvitals  # noqa: E402 - subject under test
import launchd_agent  # noqa: E402 - on sys.path after cloudvitals bootstrap
import mk_switch  # noqa: E402 - as above
import test_cloudvitals  # noqa: E402 - shares _make_host_kit fixture


class SwitchOwnModeTest(unittest.TestCase):
    """`--mode enable` and `--mode disable` delegate to `mk_switch.switch_own`."""

    def test_enable_and_disable_call_mk_switch_switch_own(self) -> None:
        kit = test_cloudvitals._make_host_kit(self)
        with mock.patch.object(mk_switch, "switch_own", return_value=0) as switch_mock:
            code_on = cloudvitals.main(["--mode", "enable"], host=kit.host)
            code_off = cloudvitals.main(["--mode", "disable"], host=kit.host)
        self.assertEqual(code_on, 0)
        self.assertEqual(code_off, 0)
        self.assertEqual(switch_mock.call_count, 2)
        self.assertEqual(
            switch_mock.call_args_list[0].kwargs,
            {"tool": cloudvitals.TOOL_NAME, "on": True},
        )
        self.assertEqual(
            switch_mock.call_args_list[1].kwargs,
            {"tool": cloudvitals.TOOL_NAME, "on": False},
        )

    def test_enable_and_disable_report_unbuilt_when_layout_fails(self) -> None:
        kit = test_cloudvitals._make_host_kit(self)
        out_buf = io.StringIO()
        err_buf = io.StringIO()
        with (
            mock.patch.object(
                cloudvitals,
                "load_layout",
                side_effect=launchd_agent.LaunchdError("launchctl unavailable"),
            ),
            contextlib.redirect_stdout(out_buf),
            contextlib.redirect_stderr(err_buf),
        ):
            code = cloudvitals.main(["--mode", "disable"], host=kit.host)
        self.assertEqual(code, 2)
        self.assertIn("could not switch off", out_buf.getvalue())
        self.assertIn("ERROR: launchctl unavailable", err_buf.getvalue())

    def test_enable_and_disable_reject_foreign_options(self) -> None:
        for mode in ("enable", "disable"):
            for extra in (
                ["--format", "json"],
                ["--python", "/usr/bin/python3"],
                ["--cli-bin-dir", "/tmp/bin"],
                ["--bundle-out", "/tmp/out"],
            ):
                err = io.StringIO()
                with contextlib.redirect_stderr(err):
                    code = cloudvitals.main(["--mode", mode, *extra])
                self.assertEqual(code, 2, (mode, extra))
                self.assertIn("ERROR:", err.getvalue())


if __name__ == "__main__":  # pragma: no cover - direct test invocation
    unittest.main()
