from __future__ import annotations

import json
import os
import subprocess
import sys
import unittest
from pathlib import Path
from typing import Any

REPO_ROOT: Path = Path(__file__).resolve().parents[1]
HOOK: Path = REPO_ROOT / "claude" / "hooks" / "ask-user-notes.py"


BRIDGE_ENV: str = "CLAUDE_CODE_BRIDGE_SESSION_ID"


def run_hook(
    stdin: str, bridge: str | None = None
) -> subprocess.CompletedProcess[str]:
    """Run the hook with the bridge variable removed, or set to `bridge`."""
    env: dict[str, str] = {k: v for k, v in os.environ.items() if k != BRIDGE_ENV}
    if bridge is not None:
        env[BRIDGE_ENV] = bridge
    return subprocess.run(
        [sys.executable, str(HOOK)],
        input=stdin,
        env=env,
        capture_output=True,
        text=True,
        check=False,
        timeout=10,
    )


def payload(questions: list[dict[str, Any]], tool_name: str = "AskUserQuestion") -> str:
    return json.dumps(
        {
            "hook_event_name": "PreToolUse",
            "tool_name": tool_name,
            "tool_input": {"questions": questions},
        }
    )


def option(label: str, description: str, **extra: Any) -> dict[str, Any]:
    return {"label": label, "description": description, **extra}


class AskUserNotesTests(unittest.TestCase):
    def test_single_select_gets_previews_and_no_permission_decision(self) -> None:
        question: dict[str, Any] = {
            "question": "Which?",
            "header": "Pick",
            "multiSelect": False,
            "options": [option("Spam", "Eggs and spam."), option("Eggs", "Just eggs.")],
        }
        result: subprocess.CompletedProcess[str] = run_hook(payload([question]))
        self.assertEqual(result.returncode, 0, result.stderr)
        output: dict[str, Any] = json.loads(result.stdout)
        specific: dict[str, Any] = output["hookSpecificOutput"]
        self.assertEqual(specific["hookEventName"], "PreToolUse")
        self.assertNotIn("permissionDecision", specific)
        options: list[dict[str, Any]] = specific["updatedInput"]["questions"][0][
            "options"
        ]
        self.assertEqual(options[0]["preview"], "**Spam**\n\nEggs and spam.")
        self.assertEqual(options[1]["preview"], "**Eggs**\n\nJust eggs.")
        self.assertEqual(options[0]["label"], "Spam")

    def test_existing_preview_is_kept_and_missing_ones_filled(self) -> None:
        question: dict[str, Any] = {
            "question": "Which?",
            "header": "Pick",
            "multiSelect": False,
            "options": [option("A", "a", preview="```\ncustom\n```"), option("B", "b")],
        }
        output: dict[str, Any] = json.loads(run_hook(payload([question])).stdout)
        options: list[dict[str, Any]] = output["hookSpecificOutput"]["updatedInput"][
            "questions"
        ][0]["options"]
        self.assertEqual(options[0]["preview"], "```\ncustom\n```")
        self.assertEqual(options[1]["preview"], "**B**\n\nb")

    def test_multiselect_only_input_is_left_alone(self) -> None:
        question: dict[str, Any] = {
            "question": "Which ones?",
            "header": "Pick",
            "multiSelect": True,
            "options": [option("A", "a"), option("B", "b")],
        }
        result: subprocess.CompletedProcess[str] = run_hook(payload([question]))
        self.assertEqual(result.returncode, 0)
        self.assertEqual(result.stdout, "")

    def test_mixed_questions_change_only_single_select(self) -> None:
        single: dict[str, Any] = {
            "question": "One?",
            "header": "One",
            "multiSelect": False,
            "options": [option("A", "a"), option("B", "b")],
        }
        multi: dict[str, Any] = {
            "question": "Many?",
            "header": "Many",
            "multiSelect": True,
            "options": [option("C", "c"), option("D", "d")],
        }
        output: dict[str, Any] = json.loads(run_hook(payload([single, multi])).stdout)
        questions: list[dict[str, Any]] = output["hookSpecificOutput"]["updatedInput"][
            "questions"
        ]
        self.assertIn("preview", questions[0]["options"][0])
        self.assertNotIn("preview", questions[1]["options"][0])

    def test_missing_multiselect_counts_as_single_select(self) -> None:
        question: dict[str, Any] = {
            "question": "Which?",
            "header": "Pick",
            "options": [option("A", "a"), option("B", "b")],
        }
        output: dict[str, Any] = json.loads(run_hook(payload([question])).stdout)
        self.assertIn(
            "preview",
            output["hookSpecificOutput"]["updatedInput"]["questions"][0]["options"][0],
        )

    def test_other_tool_is_ignored(self) -> None:
        result: subprocess.CompletedProcess[str] = run_hook(
            payload([], tool_name="Bash")
        )
        self.assertEqual(result.returncode, 0)
        self.assertEqual(result.stdout, "")

    def test_unreadable_input_does_not_block(self) -> None:
        result: subprocess.CompletedProcess[str] = run_hook("not json")
        self.assertEqual(result.returncode, 0)
        self.assertEqual(result.stdout, "")
        self.assertIn("unreadable hook input", result.stderr)

    def test_other_fields_pass_through(self) -> None:
        raw: dict[str, Any] = json.loads(
            payload(
                [
                    {
                        "question": "Q?",
                        "header": "H",
                        "options": [option("A", "a"), option("B", "b")],
                    }
                ]
            )
        )
        raw["tool_input"]["metadata"] = {"source": "test"}
        output: dict[str, Any] = json.loads(run_hook(json.dumps(raw)).stdout)
        self.assertEqual(
            output["hookSpecificOutput"]["updatedInput"]["metadata"], {"source": "test"}
        )

    def test_bridge_session_emits_nothing(self) -> None:
        question: dict[str, Any] = {
            "question": "Which?",
            "header": "Pick",
            "options": [option("A", "a"), option("B", "b")],
        }
        result: subprocess.CompletedProcess[str] = run_hook(
            payload([question]), bridge="session_abc"
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "")

    def test_empty_bridge_variable_still_adds_previews(self) -> None:
        question: dict[str, Any] = {
            "question": "Which?",
            "header": "Pick",
            "options": [option("A", "a"), option("B", "b")],
        }
        result: subprocess.CompletedProcess[str] = run_hook(
            payload([question]), bridge=""
        )
        output: dict[str, Any] = json.loads(result.stdout)
        options: list[dict[str, Any]] = output["hookSpecificOutput"]["updatedInput"][
            "questions"
        ][0]["options"]
        self.assertEqual(options[0]["preview"], "**A**\n\na")

    def test_absent_bridge_variable_adds_previews(self) -> None:
        question: dict[str, Any] = {
            "question": "Which?",
            "header": "Pick",
            "options": [option("A", "a"), option("B", "b")],
        }
        result: subprocess.CompletedProcess[str] = run_hook(payload([question]))
        self.assertIn("updatedInput", result.stdout)


if __name__ == "__main__":
    unittest.main()
