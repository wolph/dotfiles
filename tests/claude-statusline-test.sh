#!/usr/bin/env bash
set -euo pipefail

# claude/statusline.sh prints the upstream (herdr) line unchanged and then,
# only when the session's task list holds tasks, one line of task counts
# that fits the terminal width.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$ROOT/claude/statusline.sh"
TMPDIR="$(mktemp -d)"
trap 'rm -rf "$TMPDIR"' EXIT
export LC_ALL=en_US.UTF-8

task() {
    # task <dir> <id> <status> <subject> [blockedBy-json]
    mkdir -p "$1"
    jq -n --arg id "$2" --arg st "$3" --arg subj "$4" --argjson bb "${5:-[]}" \
        '{id: $id, subject: $subj, description: "", status: $st, blocks: [], blockedBy: $bb}' \
        > "$1/$2.json"
}

T="$TMPDIR/tasks"
task "$T/repo-alpha" 1 in_progress "Wire statusline segment"
task "$T/repo-alpha" 2 pending     "Document the report"
task "$T/repo-alpha" 3 pending     "Release"                  '["1"]'
task "$T/repo-alpha" 4 completed   "Design"
task "$T/repo-alpha" 5 in_progress "Second active task"
long_subject="$(printf 'line one\nline two \033[31mred\033[0m %s' "$(printf 'x%.0s' $(seq 1 200))")"
task "$T/repo-long" 1 in_progress "$long_subject"
task "$T/session-abcdef12" 1 in_progress "Session scoped work"
mkdir -p "$T/repo-empty"
task "$T/repo-unblocked" 1 completed   "Done blocker"
task "$T/repo-unblocked" 2 pending     "Freed task"               '["1"]'
task "$T/repo-unblocked" 3 pending     "Still blocked"            '["2"]'

INPUT='{"session_id":"abcdef12-0000-0000-0000-000000000000","workspace":{"current_dir":"/nowhere"}}'
export CLAUDE_STATUSLINE_UPSTREAM='cat >/dev/null; echo UPSTREAM-LINE'
export CLAUDE_TASKS_DIR="$T"

failures=0
fail() { echo "FAIL $1"; failures=$((failures + 1)); }
strip_ansi() { sed $'s/\x1b\\[[0-9;]*m//g'; }

# run <list-id or ""> <COLUMNS>; output in $out, line count in $lines
run() {
    if [ -n "$1" ]; then
        out="$(printf '%s' "$INPUT" | CLAUDE_CODE_TASK_LIST_ID="$1" COLUMNS="$2" bash "$SCRIPT" 2>&1)" || true
    else
        out="$(printf '%s' "$INPUT" | env -u CLAUDE_CODE_TASK_LIST_ID COLUMNS="$2" bash "$SCRIPT" 2>&1)" || true
    fi
    lines="$(printf '%s\n' "$out" | wc -l | tr -d ' ')"
}

run repo-alpha 80
line1="$(sed -n 1p <<< "$out")"
line2="$(sed -n 2p <<< "$out" | strip_ansi)"
[ "$lines" = 2 ] && echo "ok populated list prints two lines" || fail "populated list: $lines lines: $out"
[ "$line1" = "UPSTREAM-LINE" ] && echo "ok upstream line comes first" || fail "upstream line: $line1"
expected='tasks 2 active ▸ 1 ready ▸ 1 blocked ▸ 1 done │ Wire statusline segment'
[[ "$line2" == "$expected"* ]] && echo "ok counts and first active subject" || fail "counts line: '$line2'"

run repo-long 60
line2="$(sed -n 2p <<< "$out" | strip_ansi)"
len="$(printf '%s' "$line2" | wc -m | tr -d ' ')"
[ "$lines" = 2 ] && echo "ok long subject stays on one line" || fail "long subject: $lines lines"
if printf '%s' "$line2" | LC_ALL=C grep -q $'\x1b'; then fail "escape byte survived: $line2"; else echo "ok control characters removed"; fi
[ "$len" -le 60 ] && echo "ok line fits COLUMNS ($len <= 60)" || fail "line too long: $len > 60"

run "" 80
[ "$lines" = 2 ] && [[ "$out" == *"tasks 1 active"* ]] && echo "ok session fallback directory" || fail "session fallback: $out"

rm -r "$T/session-abcdef12"
run "" 80
[ "$lines" = 1 ] && [ "$out" = "UPSTREAM-LINE" ] && echo "ok no session list prints upstream only" || fail "no session list: $out"

run repo-empty 80
[ "$lines" = 1 ] && [ "$out" = "UPSTREAM-LINE" ] && echo "ok empty directory prints upstream only" || fail "empty directory: $out"

run repo-unblocked 80
line2="$(sed -n 2p <<< "$out" | strip_ansi)"
[[ "$line2" == "tasks 0 active ▸ 1 ready ▸ 1 blocked ▸ 1 done"* ]] && echo "ok a completed blocker no longer blocks" || fail "completed blocker: '$line2'"

CLAUDE_STATUSLINE_UPSTREAM='cat >/dev/null; printf UPSTREAM-LINE' run repo-alpha 80
line1="$(sed -n 1p <<< "$out")"
[ "$lines" = 2 ] && [ "$line1" = "UPSTREAM-LINE" ] && echo "ok upstream without trailing newline still gets its own row" || fail "upstream without newline: $out"

# A host without the herdr binary gets nothing from the upstream command, and
# the fallback command then supplies the first line.
SILENT='cat >/dev/null; exit 127'
CLAUDE_STATUSLINE_UPSTREAM="$SILENT" CLAUDE_STATUSLINE_FALLBACK='cat >/dev/null; echo FALLBACK-LINE' run repo-alpha 80
line1="$(sed -n 1p <<< "$out")"
[ "$lines" = 2 ] && [ "$line1" = "FALLBACK-LINE" ] && echo "ok silent upstream falls back" || fail "silent upstream: $out"

CLAUDE_STATUSLINE_FALLBACK='cat >/dev/null; echo FALLBACK-LINE' run repo-alpha 80
[[ "$out" != *FALLBACK-LINE* ]] && echo "ok working upstream skips the fallback" || fail "fallback ran next to upstream: $out"

# The default upstream is the herdr plugin binary. Upstream renamed it from
# herdr-agent-quota to herdr-agent-usage, so either name is accepted, and a
# machine that still has the old binary keeps using it.
B="$TMPDIR/herdr"
mkdir -p "$B"
fake_bin() {
    cat > "$B/$1" <<EOF
#!/bin/sh
cat >/dev/null
echo "$1 \$1 \$HERDR_PLUGIN_STATE_DIR"
EOF
    chmod +x "$B/$1"
}
STATE="$HOME/.local/state/herdr/plugins/herdr-agent-quota"

CLAUDE_STATUSLINE_UPSTREAM='' CLAUDE_STATUSLINE_HERDR_DIR="$B" CLAUDE_STATUSLINE_FALLBACK='cat >/dev/null; echo FALLBACK-LINE' run repo-alpha 80
line1="$(sed -n 1p <<< "$out")"
[ "$line1" = "FALLBACK-LINE" ] && echo "ok no herdr binary falls back" || fail "no herdr binary: $out"

fake_bin herdr-agent-usage
CLAUDE_STATUSLINE_UPSTREAM='' CLAUDE_STATUSLINE_HERDR_DIR="$B" run repo-alpha 80
line1="$(sed -n 1p <<< "$out")"
[ "$line1" = "herdr-agent-usage claude-statusline $STATE" ] && echo "ok renamed herdr binary is found" || fail "renamed herdr binary: $out"

fake_bin herdr-agent-quota
CLAUDE_STATUSLINE_UPSTREAM='' CLAUDE_STATUSLINE_HERDR_DIR="$B" run repo-alpha 80
line1="$(sed -n 1p <<< "$out")"
[ "$line1" = "herdr-agent-quota claude-statusline $STATE" ] && echo "ok old herdr binary keeps priority" || fail "old herdr binary: $out"

# Every status line tick makes the plugin start a detached watcher that polls
# herdr. On a host without the herdr CLI that watcher has nothing to poll, so
# the status line command switches the nudge off there.
cat > "$B/herdr-agent-quota" <<'EOF'
#!/bin/sh
cat >/dev/null
echo "nudge ${HERDR_AGENT_QUOTA_NO_WATCH_NUDGE:-on}"
EOF
path_without_herdr() {
    local dir out="" IFS=:
    for dir in $PATH; do
        [ -x "$dir/herdr" ] || out="${out:+$out:}$dir"
    done
    printf '%s' "$out"
}
CLI="$TMPDIR/cli"
mkdir -p "$CLI"
printf '#!/bin/sh\n' > "$CLI/herdr"
chmod +x "$CLI/herdr"

PATH="$(path_without_herdr)" CLAUDE_STATUSLINE_UPSTREAM='' CLAUDE_STATUSLINE_HERDR_DIR="$B" run repo-alpha 80
line1="$(sed -n 1p <<< "$out")"
[ "$line1" = "nudge 1" ] && echo "ok no herdr CLI switches the watcher nudge off" || fail "nudge without herdr CLI: $out"

PATH="$CLI:$PATH" CLAUDE_STATUSLINE_UPSTREAM='' CLAUDE_STATUSLINE_HERDR_DIR="$B" run repo-alpha 80
line1="$(sed -n 1p <<< "$out")"
[ "$line1" = "nudge on" ] && echo "ok a herdr CLI keeps the watcher nudge" || fail "nudge with herdr CLI: $out"

# The default fallback is the node status line that install.sh links into
# ~/.claude. Without usage-cache.json and refresh-quota.js there is no quota
# source, so that line drops its Quota segment and starts no refresh.
if command -v node >/dev/null 2>&1; then
    H="$TMPDIR/home"
    mkdir -p "$H/.claude"
    ln -s "$ROOT/claude/statusline.js" "$H/.claude/statusline.js"

    HOME="$H" CLAUDE_STATUSLINE_UPSTREAM="$SILENT" run repo-alpha 80
    line1="$(sed -n 1p <<< "$out" | strip_ansi)"
    [ "$lines" = 2 ] && [[ "$line1" == *"Ctx:"* ]] && echo "ok default fallback is statusline.js" || fail "default fallback: $out"
    [[ "$line1" != *"Quota:"* ]] && echo "ok no quota source drops the Quota segment" || fail "dead Quota segment: $line1"
    [ ! -e "$H/.claude/.refresh-lock" ] && echo "ok no refresh without refresh-quota.js" || fail "refresh lock written without a refresh script"

    jq -n --argjson now "$(($(date +%s) * 1000))" \
        '{last_refresh_ms: $now, five_hour: {utilization: 42}}' > "$H/.claude/usage-cache.json"
    HOME="$H" CLAUDE_STATUSLINE_UPSTREAM="$SILENT" run repo-alpha 80
    line1="$(sed -n 1p <<< "$out" | strip_ansi)"
    [[ "$line1" == *"Quota:"*"42%"* ]] && echo "ok a usage cache keeps the Quota segment" || fail "quota with cache: $line1"
else
    echo "skip statusline.js checks: node is not installed"
fi

if [ "$failures" -ne 0 ]; then
    echo "$failures check(s) failed"
    exit 1
fi
echo "all checks passed"
