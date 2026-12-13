#!/usr/bin/env bash
# Claude Code status line: the herdr quota/context line first, then one line
# of task counts for this session's task list when that list holds tasks.
#
# Input: Claude Code's status line JSON on stdin. The task list directory is
# ~/.claude/tasks/session-<first 8 of session_id>, or
# ~/.claude/tasks/$CLAUDE_CODE_TASK_LIST_ID when something exported it.
#
# A host without the herdr binary gets no output from the upstream command.
# The fallback command then supplies the first line: the node status line
# that install.sh links to ~/.claude/statusline.js.
#
# Overrides, for tests: CLAUDE_STATUSLINE_UPSTREAM and
# CLAUDE_STATUSLINE_FALLBACK (each a command, run with bash -c and the JSON
# on its stdin), CLAUDE_STATUSLINE_HERDR_DIR (the directory that holds the
# herdr binary) and CLAUDE_TASKS_DIR.
#
# A later `herdr-agent-quota configure claude` run overwrites
# statusLine.command in ~/.claude/settings.json with its own binary and backs
# this path up as the "original". The fix is to point statusLine.command
# back at ~/.claude/statusline.sh. The upstream command below is the single
# place to change when herdr changes its invocation.
set -u

HERDR_DIR="${CLAUDE_STATUSLINE_HERDR_DIR:-$HOME/workspace/herdr-agent-quota/target/release}"
HERDR_STATE_DIR="$HOME/.local/state/herdr/plugins/herdr-agent-quota"

# Print the herdr status line command, or nothing on a host without the
# binary. Upstream renamed the binary from herdr-agent-quota to
# herdr-agent-usage, so a newer checkout builds the second name. A machine
# that still has the first name keeps using it.
#
# Every run of the binary starts a detached watcher that polls herdr when
# none is running. A host without the herdr CLI has nothing to poll, so the
# command switches that nudge off there.
herdr_command() {
    local name nudge=""
    command -v herdr >/dev/null 2>&1 || nudge="HERDR_AGENT_QUOTA_NO_WATCH_NUDGE=1 "
    for name in herdr-agent-quota herdr-agent-usage; do
        if [ -x "$HERDR_DIR/$name" ]; then
            printf '%sHERDR_PLUGIN_STATE_DIR=%q %q claude-statusline' \
                "$nudge" "$HERDR_STATE_DIR" "$HERDR_DIR/$name"
            return
        fi
    done
}

UPSTREAM="${CLAUDE_STATUSLINE_UPSTREAM:-$(herdr_command)}"
FALLBACK="${CLAUDE_STATUSLINE_FALLBACK:-node \"\$HOME/.claude/statusline.js\"}"
TASKS_DIR="${CLAUDE_TASKS_DIR:-$HOME/.claude/tasks}"
COLS="${COLUMNS:-80}"

GRAY=$'\033[38;5;241m'
YELLOW=$'\033[38;5;214m'
RESET=$'\033[0m'

input="$(cat)"

# Print what a status line command writes when it gets the JSON on its stdin.
# A command that fails or does not exist prints nothing.
status_line() {
    printf '%s' "$input" | bash -c "$1" 2>/dev/null || true
}

# Capture rather than stream: herdr prints its line without a trailing
# newline, and the task line below must land on its own row.
upstream_out="$(status_line "$UPSTREAM")"
[ -n "$upstream_out" ] || upstream_out="$(status_line "$FALLBACK")"
[ -n "$upstream_out" ] && printf '%s\n' "$upstream_out"

list_id="${CLAUDE_CODE_TASK_LIST_ID:-}"
if [ -z "$list_id" ]; then
    sid="$(printf '%s' "$input" | jq -r '.session_id // empty' 2>/dev/null || true)"
    [ -n "$sid" ] && list_id="session-${sid:0:8}"
fi
[ -n "$list_id" ] || exit 0

dir="$TASKS_DIR/$list_id"
shopt -s nullglob
files=("$dir"/*.json)
[ "${#files[@]}" -gt 0 ] || exit 0

summary="$(jq -rs '
    [ .[] | select(type == "object") ] | sort_by(.id | tonumber? // 0) as $t
    | ([$t[] | select(.status == "in_progress")] | length) as $active
    | ([$t[] | select(.status == "completed") | .id]) as $done
    | ([$t[] | select(.status == "pending" and ([(.blockedBy // [])[] | select(. as $b | ($done | index($b)) == null)] | length) == 0)] | length) as $ready
    | ([$t[] | select(.status == "pending" and ([(.blockedBy // [])[] | select(. as $b | ($done | index($b)) == null)] | length) > 0)] | length) as $blocked
    | ([$t[] | select(.status == "completed")] | length) as $done
    | (first($t[] | select(.status == "in_progress") | .subject // "") // "") as $subject
    | [$active, $ready, $blocked, $done, ($subject | gsub("[[:cntrl:]]"; ""))]
    | @tsv' "${files[@]}" 2>/dev/null)" || exit 0
[ -n "$summary" ] || exit 0

IFS=$'\t' read -r active ready blocked done subject <<< "$summary"
subject="$(printf '%s' "$subject" | tr -d '\000-\037\177')"

plain="tasks $active active ▸ $ready ready ▸ $blocked blocked ▸ $done done"
sep="${GRAY}▸${RESET}"
line="tasks $active active $sep $ready ready $sep $blocked blocked $sep $done done"

if [ -n "$subject" ]; then
    avail=$(( COLS - ${#plain} - 3 ))
    if [ "$avail" -ge 8 ]; then
        line="${line} ${GRAY}│${RESET} ${YELLOW}${subject:0:avail}${RESET}"
    fi
fi
printf '%s\n' "$line"
