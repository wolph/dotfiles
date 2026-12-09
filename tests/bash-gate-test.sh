#!/usr/bin/env bash
set -euo pipefail

# claude/hooks/bash-gate.sh is the stub that Claude Code runs before every
# Bash command. It has to pass ordinary commands untouched, hand governed
# commands to the checks, and deny a governed command when the checks are
# missing or crash.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STUB="$ROOT/claude/hooks/bash-gate.sh"
TMPDIR="$(mktemp -d)"
trap 'rm -rf "$TMPDIR"' EXIT

# Stand-ins for the private checks: one that denies everything it is asked
# about, one that allows everything and one that crashes.
cat > "$TMPDIR/deny.py" <<'FAKE'
import sys
sys.stdin.read()
print('{"hookSpecificOutput":{"permissionDecision":"deny","permissionDecisionReason":"from the checks"}}')
FAKE
cat > "$TMPDIR/allow.py" <<'FAKE'
import sys
sys.stdin.read()
FAKE
cat > "$TMPDIR/crash.py" <<'FAKE'
import sys
sys.stdin.read()
raise SystemExit(3)
FAKE

payload() {
    python3 -c 'import json, sys; print(json.dumps({"tool_name": "Bash", "cwd": "/", "tool_input": {"command": sys.argv[1]}}))' "$1"
}

failures=0

# run_case <name> <checker> <command> <expected: pass|deny|checks>
run_case() {
    local name="$1" checker="$2" command="$3" expected="$4" output verdict
    output="$(payload "$command" | BASH_GATE_CHECKER="$checker" sh "$STUB")" || {
        echo "FAIL: $name (the stub exited non-zero)"
        failures=$((failures + 1))
        return
    }
    case "$output" in
        "") verdict=pass ;;
        *"from the checks"*) verdict=checks ;;
        *'"permissionDecision":"deny"'*) verdict=deny ;;
        *) verdict="unexpected: $output" ;;
    esac
    if [ "$verdict" != "$expected" ]; then
        echo "FAIL: $name (expected $expected, got $verdict)"
        failures=$((failures + 1))
        return
    fi
    if [ -n "$output" ] && ! printf '%s' "$output" | python3 -c 'import json, sys; json.load(sys.stdin)'; then
        echo "FAIL: $name (the output is not JSON)"
        failures=$((failures + 1))
    fi
}

MISSING="$TMPDIR/absent.py"

run_case "ordinary command never reaches the checks" "$TMPDIR/deny.py"  "ls -la"                         pass
run_case "governed command reaches the checks"       "$TMPDIR/deny.py"  "git commit -m spam"             checks
run_case "allowed by the checks"                     "$TMPDIR/allow.py" "git commit -m spam"             pass
run_case "gh command reaches the checks"             "$TMPDIR/deny.py"  "gh pr create --title eggs"      checks
run_case "pytest pipe reaches the checks"            "$TMPDIR/deny.py"  "pytest -q | tail -5"            checks

run_case "missing checks: commit is denied"          "$MISSING" "git commit -m spam"                     deny
run_case "missing checks: commit after cd"           "$MISSING" "cd repo && git commit -am spam"         deny
run_case "missing checks: push is denied"            "$MISSING" "git push origin master"                 deny
run_case "missing checks: tag is denied"             "$MISSING" "git tag -a v1.0 -m spam"                deny
run_case "missing checks: gh pr is denied"           "$MISSING" "gh pr merge 12 --squash"                deny
run_case "missing checks: gh with a tab is denied"   "$MISSING" "$(printf 'gh\tpr merge 12')"           deny
run_case "missing checks: gh after a newline is denied" "$MISSING" "$(printf 'echo spam\ngh pr merge 7')"     deny
run_case "missing checks: gh api is denied"          "$MISSING" "gh api repos/spam/eggs/issues/1"        deny
run_case "missing checks: pytest pipe is denied"     "$MISSING" "uv run pytest -q 2>&1 | tail -3"        deny
run_case "missing checks: status passes"             "$MISSING" "git status --short"                     pass
run_case "missing checks: log passes"                "$MISSING" "git log --oneline -5"                   pass
run_case "missing checks: fetch --tags passes"       "$MISSING" "git fetch --tags"                       pass
run_case "missing checks: log --merges passes"       "$MISSING" "git log --merges"                       pass
run_case "missing checks: merge-fix branch passes"   "$MISSING" "git checkout merge-fix"                 pass
run_case "missing checks: grep in .github passes"    "$MISSING" "cat .github/workflows/ci.yml | grep push" pass
run_case "missing checks: pytest to a log passes"    "$MISSING" "pytest -q > pytest.log 2>&1"            pass
run_case "missing checks: gh auth status passes"     "$MISSING" "gh auth status"                         pass

run_case "crashing checks: commit is denied"         "$TMPDIR/crash.py" "git commit -m spam"             deny
run_case "crashing checks: status passes"            "$TMPDIR/crash.py" "git status"                     pass

if [ "$failures" -ne 0 ]; then
    echo "$failures case(s) failed"
    exit 1
fi
echo "all cases passed"
