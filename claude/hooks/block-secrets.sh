#!/bin/bash
# PreToolUse hook on Edit|Write: deny edits to secret and key files by name.
INPUT=$(cat)
FILE=$(printf '%s' "$INPUT" | jq -r '.tool_input.file_path // empty')
# macOS file systems ignore case, so SERVER.PEM is the same kind of file.
BASENAME=$(printf '%s' "${FILE##*/}" | tr '[:upper:]' '[:lower:]')
PATTERN='^\.(env|pem|key)$|^\.env\.|^credentials|^secrets|\.(pem|key|p12|pfx)$|^id_(rsa|ed25519|ecdsa)$'
if [[ -n "$BASENAME" && "$BASENAME" =~ $PATTERN ]]; then
  jq -n '{
    hookSpecificOutput: {
      hookEventName: "PreToolUse",
      permissionDecision: "deny",
      permissionDecisionReason: "Blocked: editing secrets/env files requires explicit user approval. Ask the user first."
    }
  }'
fi
exit 0
