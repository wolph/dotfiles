#!/usr/bin/env bash
set -euo pipefail

# herdr/cswap-status.sh prints one line for herdr's tab_bar_right: the
# claude-swap account of the focused pane (or the active account) with its
# scoped (Fable), 5h and 7d usage. Fake cswap, herdr and ps binaries stand in
# for the real ones so every branch runs without network or a live server.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$ROOT/herdr/cswap-status.sh"
TMPDIR="$(mktemp -d)"
trap 'rm -rf "$TMPDIR"' EXIT
export LC_ALL=en_US.UTF-8
export TZ=UTC

BIN="$TMPDIR/bin"
mkdir -p "$BIN"

# cswap list --json prints $CSWAP_FIXTURE, or fails when it is unset.
cat > "$BIN/cswap" <<'EOF'
#!/bin/sh
[ "$1 $2" = "list --json" ] || { echo "unexpected args: $*" >&2; exit 2; }
[ -n "${CSWAP_FIXTURE:-}" ] || { echo "boom" >&2; exit 1; }
cat "$CSWAP_FIXTURE"
EOF

# herdr pane process-info --pane <id> prints $PROCESS_FIXTURE.
cat > "$BIN/herdr" <<'EOF'
#!/bin/sh
[ "$1 $2 $3" = "pane process-info --pane" ] || { echo "unexpected args: $*" >&2; exit 2; }
cat "$PROCESS_FIXTURE"
EOF

# ps eww -p <pid> prints the command line followed by $PS_ENV.
cat > "$BIN/ps" <<'EOF'
#!/bin/sh
echo "  PID   TT  STAT      TIME COMMAND"
echo "$3 s001  S+     0:01.00 claude --resume x ${PS_ENV:-}"
EOF
chmod +x "$BIN"/*

export PATH="$BIN:$PATH"
export HERDR_BIN_PATH="$BIN/herdr"

account() {
    # account <number> <email> <active> <usage-json> [extra-json]
    local extra="${5:-}"
    [ -n "$extra" ] || extra='{}'
    jq -n --argjson n "$1" --arg e "$2" --argjson a "$3" --argjson u "$4" \
        --argjson x "$extra" \
        '{number: $n, email: $e, alias: null, active: $a, usageStatus: "ok",
          usage: $u, usageAgeSeconds: 30} + $x'
}

window() {
    # window <pct> <countdown> [willLastToReset] [projectedExhaustionAt]
    jq -n --argjson p "$1" --arg c "$2" --argjson w "${3:-true}" --arg x "${4:-}" \
        '{pct: $p, countdown: $c, willLastToReset: $w}
         + (if $x == "" then {} else {projectedExhaustionAt: $x} end)'
}

fixture() {
    # fixture <file> <account-json>...
    local file="$1"
    shift
    printf '%s\n' "$@" | jq -s '{schemaVersion: 1, accounts: .}' > "$file"
}

FABLE="$(window 71 '1d 13h')"
SEVEN="$(window 60 '1d 13h')"
ACTIVE="$(account 3 claude@wol.ph true \
    "$(jq -n --argjson s "$SEVEN" --argjson f "$FABLE" '{sevenDay: $s, scoped: [$f + {name: "Fable"}]}')")"
OTHER="$(account 1 spam@example.com false \
    "$(jq -n --argjson s "$(window 13 '4d 2h')" '{sevenDay: $s}')")"
BROKEN="$(account 4 eggs@example.com false null '{"usageStatus": "unavailable"}')"

F="$TMPDIR/accounts.json"
fixture "$F" "$OTHER" "$ACTIVE" "$BROKEN"
export CSWAP_FIXTURE="$F"

NO_CLAUDE="$TMPDIR/no-claude.json"
echo '{"result":{"process_info":{"foreground_processes":[{"argv0":"zsh","pid":10}]}}}' > "$NO_CLAUDE"
CLAUDE="$TMPDIR/claude.json"
echo '{"result":{"process_info":{"foreground_processes":[{"argv0":"node","pid":11},{"argv0":"claude","pid":12}]}}}' > "$CLAUDE"

failures=0
fail() { echo "FAIL $1"; failures=$((failures + 1)); }

# check <name> <expected> [env assignments...]
check() {
    local name="$1" expected="$2" out status=0
    shift 2
    out="$(env "$@" sh "$SCRIPT" 2>&1)" || status=$?
    if [ "$status" != 0 ]; then
        fail "$name: exit $status: $out"
    elif [ "$out" != "$expected" ]; then
        fail "$name: got '$out', want '$expected'"
    else
        echo "ok $name"
    fi
}

check "active account without a focused pane" \
    "#3 claude@wol.ph · Fable 71% · 7d 60% · reset 1d 13h" \
    -u HERDR_ACTIVE_PANE_ID

check "focused shell pane falls back to the active account" \
    "#3 claude@wol.ph · Fable 71% · 7d 60% · reset 1d 13h" \
    HERDR_ACTIVE_PANE_ID=w1:p1 PROCESS_FIXTURE="$NO_CLAUDE"

check "claude on the default login uses the active account" \
    "#3 claude@wol.ph · Fable 71% · 7d 60% · reset 1d 13h" \
    HERDR_ACTIVE_PANE_ID=w1:p1 PROCESS_FIXTURE="$CLAUDE" PS_ENV="HOME=/nowhere"

check "claude under cswap run shows that session's account" \
    "#1 spam@example.com · 7d 13% · reset 4d 2h" \
    HERDR_ACTIVE_PANE_ID=w1:p1 PROCESS_FIXTURE="$CLAUDE" \
    PS_ENV="HOME=/nowhere CLAUDE_CONFIG_DIR=/nowhere/.claude-swap-backup/sessions/1-spam_example.com TERM=x"

check "a CLAUDE_CONFIG_DIR outside cswap sessions is ignored" \
    "#3 claude@wol.ph · Fable 71% · 7d 60% · reset 1d 13h" \
    HERDR_ACTIVE_PANE_ID=w1:p1 PROCESS_FIXTURE="$CLAUDE" \
    PS_ENV="CLAUDE_CONFIG_DIR=/nowhere/custom-claude"

check "an account with no usage says so" \
    "#4 eggs@example.com · usage unavailable" \
    HERDR_ACTIVE_PANE_ID=w1:p1 PROCESS_FIXTURE="$CLAUDE" \
    PS_ENV="CLAUDE_CONFIG_DIR=/nowhere/sessions/4-eggs_example.com"

check "a session for an unknown account falls back to the active one" \
    "#3 claude@wol.ph · Fable 71% · 7d 60% · reset 1d 13h" \
    HERDR_ACTIVE_PANE_ID=w1:p1 PROCESS_FIXTURE="$CLAUDE" \
    PS_ENV="CLAUDE_CONFIG_DIR=/nowhere/sessions/9-gone_example.com"

EXPIRED="$TMPDIR/expired.json"
fixture "$EXPIRED" "$(jq '.usage = null | .usageStatus = "token_expired"' <<< "$ACTIVE")"
check "a usage sentinel is spelled out" \
    "#3 claude@wol.ph · token expired" \
    -u HERDR_ACTIVE_PANE_ID CSWAP_FIXTURE="$EXPIRED"

ALIASED="$TMPDIR/aliased.json"
fixture "$ALIASED" "$(jq '.alias = "work"' <<< "$ACTIVE")"
check "an alias replaces the email" \
    "#3 work · Fable 71% · 7d 60% · reset 1d 13h" \
    -u HERDR_ACTIVE_PANE_ID CSWAP_FIXTURE="$ALIASED"

BURNING="$TMPDIR/burning.json"
fixture "$BURNING" "$(jq '.usage.scoped[0] += {pct: 95, willLastToReset: false,
    projectedExhaustionAt: "2026-11-25T21:19:17Z"}' <<< "$ACTIVE")"
check "a window that runs out before its reset shows when" \
    "#3 claude@wol.ph · Fable 95% (out Wed 21:19) · 7d 60% · reset 1d 13h" \
    -u HERDR_ACTIVE_PANE_ID CSWAP_FIXTURE="$BURNING"

FIVE="$TMPDIR/five.json"
fixture "$FIVE" "$(jq --argjson f "$(window 40 '2h 5m')" '.usage.fiveHour = $f' <<< "$ACTIVE")"
check "a 5h window is shown before the 7d one" \
    "#3 claude@wol.ph · Fable 71% · 5h 40% · 7d 60% · reset 1d 13h" \
    -u HERDR_ACTIVE_PANE_ID CSWAP_FIXTURE="$FIVE"

STALE="$TMPDIR/stale.json"
fixture "$STALE" "$(jq '.usageAgeSeconds = 1500' <<< "$ACTIVE")"
check "old usage is marked stale" \
    "#3 claude@wol.ph · Fable 71% · 7d 60% · reset 1d 13h · stale 25m" \
    -u HERDR_ACTIVE_PANE_ID CSWAP_FIXTURE="$STALE"

NONE="$TMPDIR/none.json"
fixture "$NONE" "$OTHER"
check "no active account is reported" \
    "cswap: no active account" \
    -u HERDR_ACTIVE_PANE_ID CSWAP_FIXTURE="$NONE"

check "a failing cswap is reported instead of hidden" \
    "cswap: error (exit 1)" \
    -u HERDR_ACTIVE_PANE_ID -u CSWAP_FIXTURE

GARBAGE="$TMPDIR/garbage.json"
echo 'not json' > "$GARBAGE"
check "unreadable cswap output is reported" \
    "cswap: unreadable output" \
    -u HERDR_ACTIVE_PANE_ID CSWAP_FIXTURE="$GARBAGE"

NO_CSWAP="$TMPDIR/no-cswap"
mkdir -p "$NO_CSWAP" "$TMPDIR/home"
ln -s "$BIN/herdr" "$BIN/ps" "$NO_CSWAP/"
check "a machine without cswap prints nothing so herdr hides the entry" \
    "" \
    -u HERDR_ACTIVE_PANE_ID HOME="$TMPDIR/home" \
    PATH="$NO_CSWAP:$(dirname "$(command -v jq)"):/usr/bin:/bin"

if [ "$failures" -gt 0 ]; then
    echo "$failures failure(s)"
    exit 1
fi
echo "all passed"
