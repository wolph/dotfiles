#!/usr/bin/env python3
"""PreToolUse hook for AskUserQuestion: make the notes field available.

Claude Code only offers "press n to add notes" in the side-by-side layout,
which it uses when at least one option of a question carries a `preview`.
This hook gives every option of a single-select question that lacks a
preview one built from its label and description, and returns the result
as `updatedInput`. It sets no permissionDecision, so the dialog still asks.

multiSelect questions are left alone: Claude Code rejects previews there, so
they cannot get a notes field.

In a session mirrored to another device (CLAUDE_CODE_BRIDGE_SESSION_ID set to
a non-empty value) Claude Code refuses any question that carries previews, so
the hook emits nothing there.
"""

from __future__ import annotations

import json
import os
import sys
from typing import Any

TOOL_NAME: str = "AskUserQuestion"
BRIDGE_ENV: str = "CLAUDE_CODE_BRIDGE_SESSION_ID"


def is_bridge_session() -> bool:
    """Mirrored sessions reject previews, so the hook must stay out of them."""
    return bool(os.environ.get(BRIDGE_ENV))


def build_preview(option: dict[str, Any]) -> str:
    label: str = str(option.get("label", "")).strip()
    description: str = str(option.get("description", "")).strip()
    parts: list[str] = [
        part for part in (f"**{label}**" if label else "", description) if part
    ]
    return "\n\n".join(parts)


def add_previews(question: dict[str, Any]) -> bool:
    """Fill missing previews in place. Return True when anything changed."""
    if question.get("multiSelect") is True:
        return False
    options: Any = question.get("options")
    if not isinstance(options, list):
        return False
    changed: bool = False
    for option in options:
        if not isinstance(option, dict) or option.get("preview"):
            continue
        preview: str = build_preview(option)
        if preview:
            option["preview"] = preview
            changed = True
    return changed


def rewrite(payload: dict[str, Any]) -> dict[str, Any] | None:
    """Return the hook output, or None when the input needs no change."""
    if payload.get("tool_name") != TOOL_NAME:
        return None
    tool_input: Any = payload.get("tool_input")
    if not isinstance(tool_input, dict):
        return None
    questions: Any = tool_input.get("questions")
    if not isinstance(questions, list):
        return None
    changed: bool = False
    for question in questions:
        if isinstance(question, dict) and add_previews(question):
            changed = True
    if not changed:
        return None
    return {
        "hookSpecificOutput": {
            "hookEventName": "PreToolUse",
            "updatedInput": tool_input,
        }
    }


def main() -> int:
    if is_bridge_session():
        return 0
    try:
        payload: Any = json.load(sys.stdin)
    except json.JSONDecodeError as error:
        # Never block the question over a hook problem, but say what went wrong.
        print(f"ask-user-notes: unreadable hook input: {error}", file=sys.stderr)
        return 0
    if not isinstance(payload, dict):
        print("ask-user-notes: hook input is not a JSON object", file=sys.stderr)
        return 0
    output: dict[str, Any] | None = rewrite(payload)
    if output is not None:
        json.dump(output, sys.stdout)
    return 0


if __name__ == "__main__":
    sys.exit(main())
