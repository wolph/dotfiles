#!/bin/sh
# PreToolUse hook on Bash: hands the command to the publish gate.
#
# The checks themselves live outside this repository, in hooks/bash-gate.py
# of the private ai repository. This stub only finds them and runs them.
#
# For a command the gate governs (a commit, a push, a tag, gh writing to
# GitHub, pytest piped into tail or head) the stub fails closed: missing
# checks, a missing python3 or a crash of the checks all end in a denial.
# Every other command passes untouched, so a machine without the checks stays
# usable for everything that cannot publish.

input=$(cat)

# Cheap exit for the bulk of the commands. Starting python costs more than
# everything else here together.
case "$input" in
    *git* | *hub* | *gh* | *pytest* | *GIT_* | *PUBLISH_GATE* | *BASH_GATE*) ;;
    *) exit 0 ;;
esac

deny() {
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"%s"}}\n' "$1"
    exit 0
}

# A rough test on the raw payload, only used when the real checks cannot run.
governed() {
    printf '%s' "$input" | grep -Eq \
        -e '(git|hub)[^|;&]*[^[:alnum:]_](commit|push|tag|merge)([^[:alnum:]_-]|$)' \
        -e '(^|[^[:alnum:]_]|\\[ntr])gh([[:space:]]|\\[tn])[^|;&]*(pr|issue|release|api|repo|gist)([^[:alnum:]_-]|$)' \
        -e 'pytest[^;]*\|[[:space:]]*(tail|head)'
}

checker="${BASH_GATE_CHECKER:-$HOME/workspace/ai/hooks/bash-gate.py}"

# The first python 3.9+ that runs. On Windows only `python` exists, and the
# `python3` there may be the store's placeholder, so every candidate is run.
python=""
for candidate in python3 /opt/homebrew/bin/python3 /usr/bin/python3 python; do
    if "$candidate" -c 'import sys; sys.exit(sys.version_info < (3, 9))' > /dev/null 2>&1; then
        python=$candidate
        break
    fi
done

if [ ! -f "$checker" ] || [ -z "$python" ]; then
    if governed; then
        deny "The publish gate is not installed on this machine: its checks (hooks/bash-gate.py of the private ai repository, expected in ~/workspace/ai) or python3 are missing. Commits, pushes and gh commands that write to GitHub stay blocked until they are there. Tell the user."
    fi
    exit 0
fi

output=$(printf '%s' "$input" | "$python" "$checker")
status=$?

if [ "$status" -ne 0 ]; then
    if governed; then
        deny "The publish gate crashed with exit status $status, so this command is blocked. Tell the user."
    fi
    exit 0
fi

if [ -n "$output" ]; then
    printf '%s\n' "$output"
fi
exit 0
