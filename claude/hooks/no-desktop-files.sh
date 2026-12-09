#!/bin/bash
# PreToolUse hook on Write (and Edit): deny creating a new file under ~/Desktop.
# The path is resolved through symlinks and ".." segments first. Existing files
# may still be written, and paths outside the Desktop are not checked.
INPUT=$(cat)
FILE=$(printf '%s' "$INPUT" | jq -r '.tool_input.file_path // empty')
[[ -z "$FILE" ]] && exit 0
case "$FILE" in
  \~) FILE=$HOME ;;
  \~/*) FILE=$HOME/${FILE#\~/} ;;
esac
if python3 -c '
import os, sys
desktop = os.path.realpath(os.path.join(os.environ["HOME"], "Desktop"))
target = os.path.realpath(sys.argv[1])
sys.exit(0 if target.startswith(desktop + os.sep) and not os.path.exists(target) else 1)
' "$FILE"; then
  jq -n '{
    hookSpecificOutput: {
      hookEventName: "PreToolUse",
      permissionDecision: "deny",
      permissionDecisionReason: "Blocked: do not create new files on the Desktop. Use the session scratchpad directory instead."
    }
  }'
fi
exit 0
