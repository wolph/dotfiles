from __future__ import annotations

import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO_ROOT: Path = Path(__file__).resolve().parents[1]
HOOK: Path = REPO_ROOT / "claude" / "hooks" / "no-desktop-files.sh"


class NoDesktopFilesTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp: tempfile.TemporaryDirectory[str] = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.home: Path = Path(self.tmp.name).resolve() / "home"
        self.desktop: Path = self.home / "Desktop"
        (self.desktop / "sub").mkdir(parents=True)
        (self.home / "work").mkdir()
        (self.desktop / "existing.txt").write_text("x")

    def run_hook(self, stdin: str) -> subprocess.CompletedProcess[str]:
        env: dict[str, str] = {**os.environ, "HOME": str(self.home)}
        return subprocess.run(
            ["bash", str(HOOK)],
            input=stdin,
            env=env,
            capture_output=True,
            text=True,
            check=False,
            timeout=10,
        )

    def check(self, path: str) -> str:
        """Return the permission decision, or "" when the hook is silent."""
        stdin: str = json.dumps({"tool_input": {"file_path": path}})
        result: subprocess.CompletedProcess[str] = self.run_hook(stdin)
        self.assertEqual(result.returncode, 0, result.stderr)
        if not result.stdout:
            return ""
        return str(json.loads(result.stdout)["hookSpecificOutput"]["permissionDecision"])

    def test_new_file_denied(self) -> None:
        self.assertEqual(self.check(str(self.desktop / "new.txt")), "deny")

    def test_reason_names_scratchpad(self) -> None:
        stdin: str = json.dumps({"tool_input": {"file_path": str(self.desktop / "n")}})
        reason: str = json.loads(self.run_hook(stdin).stdout)["hookSpecificOutput"][
            "permissionDecisionReason"
        ]
        self.assertIn("scratchpad", reason)

    def test_new_file_in_subdirectory_denied(self) -> None:
        self.assertEqual(self.check(str(self.desktop / "sub" / "new.txt")), "deny")

    def test_new_file_in_new_subdirectory_denied(self) -> None:
        self.assertEqual(self.check(str(self.desktop / "a" / "b" / "new.txt")), "deny")

    def test_existing_file_allowed(self) -> None:
        self.assertEqual(self.check(str(self.desktop / "existing.txt")), "")

    def test_outside_path_allowed(self) -> None:
        self.assertEqual(self.check(str(self.home / "work" / "new.txt")), "")

    def test_desktop_lookalike_allowed(self) -> None:
        self.assertEqual(self.check(str(self.home / "Desktop2" / "new.txt")), "")

    def test_unexpanded_tilde_denied(self) -> None:
        self.assertEqual(self.check("~/Desktop/new.txt"), "deny")

    def test_dotdot_ending_on_desktop_denied(self) -> None:
        path: str = f"{self.home}/work/../Desktop/new.txt"
        self.assertEqual(self.check(path), "deny")

    def test_dotdot_leaving_desktop_allowed(self) -> None:
        path: str = f"{self.desktop}/sub/../../work/new.txt"
        self.assertEqual(self.check(path), "")

    def test_symlink_into_desktop_denied(self) -> None:
        (self.home / "work" / "link").symlink_to(self.desktop)
        self.assertEqual(self.check(str(self.home / "work" / "link" / "new.txt")), "deny")

    def test_missing_file_path_allowed(self) -> None:
        result: subprocess.CompletedProcess[str] = self.run_hook("{}")
        self.assertEqual(result.returncode, 0)
        self.assertEqual(result.stdout, "")


if __name__ == "__main__":
    unittest.main()
