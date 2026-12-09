from __future__ import annotations

import json
import subprocess
import unittest
from pathlib import Path

REPO_ROOT: Path = Path(__file__).resolve().parents[1]
HOOK: Path = REPO_ROOT / "claude" / "hooks" / "block-secrets.sh"

DENIED: list[str] = [
    "/p/.env",
    "/p/.pem",
    "/p/.key",
    "/p/.env.local",
    "/p/credentials.json",
    "/p/secrets.yml",
    "/p/server.pem",
    "/p/tls.key",
    "/p/cert.p12",
    "/p/cert.pfx",
    "/p/.ssh/id_rsa",
    "/p/.ssh/id_ed25519",
    "/p/.ssh/id_ecdsa",
    "/p/SERVER.PEM",
    "/p/.ssh/ID_RSA",
]
ALLOWED: list[str] = [
    "/p/.ssh/id_ed25519.pub",
    "/p/.ssh/id_rsa.pub",
    "/p/keyboard.py",
    "/p/monkey.txt",
    "/p/envelope.md",
    "/p/server.pem.md",
    "/p/notes.txt",
    "/p/my secret notes/notes.txt",
    "/p/my folder/readme.md",
    "/p/mysecret.txt",
]


def run_hook(stdin: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ["bash", str(HOOK)],
        input=stdin,
        capture_output=True,
        text=True,
        check=False,
        timeout=10,
    )


def for_path(path: str) -> str:
    return json.dumps({"tool_name": "Write", "tool_input": {"file_path": path}})


class BlockSecretsTests(unittest.TestCase):
    def test_denied_names(self) -> None:
        for path in DENIED:
            with self.subTest(path=path):
                result: subprocess.CompletedProcess[str] = run_hook(for_path(path))
                self.assertEqual(result.returncode, 0, result.stderr)
                decision: str = json.loads(result.stdout)["hookSpecificOutput"][
                    "permissionDecision"
                ]
                self.assertEqual(decision, "deny")

    def test_allowed_names(self) -> None:
        for path in ALLOWED:
            with self.subTest(path=path):
                result: subprocess.CompletedProcess[str] = run_hook(for_path(path))
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout, "")

    def test_missing_file_path(self) -> None:
        for stdin in ('{"tool_input": {}}', "{}"):
            with self.subTest(stdin=stdin):
                result: subprocess.CompletedProcess[str] = run_hook(stdin)
                self.assertEqual(result.returncode, 0)
                self.assertEqual(result.stdout, "")


if __name__ == "__main__":
    unittest.main()
