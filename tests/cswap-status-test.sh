#!/usr/bin/env bash
set -euo pipefail

# herdr/cswap-status.sh prints one line for herdr's tab_bar_right with the
# Fable and 7d usage of every claude-swap account, the active one starred.
# A fake cswap stands in for the real one so every branch runs without
# network access.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$ROOT/herdr/cswap-status.sh"
TMPDIR="$(mktemp -d)"
trap 'rm -rf "$TMPDIR"' EXIT
export LC_ALL=en_US.UTF-8

BIN="$TMPDIR/bin"
mkdir -p "$BIN"

# cswap list --json prints $CSWAP_FIXTURE, or fails when it is unset.
cat > "$BIN/cswap" <<'EOF'
#!/bin/sh
[ "$1 $2" = "list --json" ] || { echo "unexpected args: $*" >&2; exit 2; }
[ -n "${CSWAP_FIXTURE:-}" ] || { echo "boom" >&2; exit 1; }
cat "$CSWAP_FIXTURE"
EOF
chmod +x "$BIN/cswap"
export PATH="$BIN:$PATH"

usage() {
    # usage <seven-day-pct> [scoped-json-array]
    jq -n --argjson s "$1" --argjson sc "${2:-[]}" \
        '{sevenDay: {pct: $s, countdown: "1d 2h"}}
         + (if $sc == [] then {} else {scoped: $sc} end)'
}

account() {
    # account <number> <alias-or-empty> <active> <usage-json> [extra-json]
    local extra="${5:-}"
    [ -n "$extra" ] || extra='{}'
    jq -n --argjson n "$1" --arg al "$2" --argjson a "$3" --argjson u "$4" \
        --argjson x "$extra" \
        '{number: $n, email: "user\($n)@example.com", active: $a,
          usageStatus: "ok", usage: $u, usageAgeSeconds: 30}
         + (if $al == "" then {} else {alias: $al} end) + $x'
}

fixture() {
    # fixture <file> <account-json>...
    local file="$1"
    shift
    printf '%s\n' "$@" | jq -s '{schemaVersion: 1, accounts: .}' > "$file"
}

fable() { echo "[{\"name\": \"Fable\", \"pct\": $1}]"; }

SPAM="$(account 1 spam true "$(usage 17 "$(fable 2)")")"
EGGS="$(account 2 eggs false "$(usage 2 "$(fable 1)")")"
HAM="$(account 3 ham false "$(usage 75 "$(fable 100)")")"
SETUP_TOKEN="$(account 4 '' false null '{"usageStatus": "unavailable", "usageError": "setup-token"}')"

failures=0
fail() { echo "FAIL $1"; failures=$((failures + 1)); }

# check <name> <expected> <accounts...>: runs the script on those accounts
check() {
    local name="$1" expected="$2" file="$TMPDIR/fixture.json" out status=0
    shift 2
    fixture "$file" "$@"
    out="$(CSWAP_FIXTURE="$file" sh "$SCRIPT" 2>&1)" || status=$?
    compare "$name" "$expected" "$out" "$status"
}

compare() {
    if [ "$4" != 0 ]; then
        fail "$1: exit $4: $3"
    elif [ "$3" != "$2" ]; then
        fail "$1: got '$3', want '$2'"
    else
        echo "ok $1"
    fi
}

check "every account with Fable before 7d, the active one starred" \
    "spam*: 2%/17%, eggs: 1%/2%, ham: 100%/75%" \
    "$SPAM" "$EGGS" "$HAM" "$SETUP_TOKEN"

check "an account without an alias uses its email before the @" \
    "spam*: 2%/17%, user2: 1%/2%" \
    "$SPAM" "$(jq 'del(.alias)' <<< "$EGGS")"

check "percentages are rounded" \
    "spam*: 3%/72%" \
    "$(jq '.usage.sevenDay.pct = 71.6 | .usage.scoped[0].pct = 2.5' <<< "$SPAM")"

check "the Fable window is picked among several scoped windows" \
    "spam*: 3%/17%" \
    "$(jq '.usage.scoped = [{name: "Opus", pct: 50}, {name: "Fable", pct: 3}]' <<< "$SPAM")"

check "an account without scoped windows shows a dash for Fable" \
    "spam*: -/17%" \
    "$(jq 'del(.usage.scoped)' <<< "$SPAM")"

check "usage older than ten minutes is marked uncertain" \
    "spam*: 2%/17%?" \
    "$(jq '.usageAgeSeconds = 900' <<< "$SPAM")"

check "a failed fetch falls back to the last good usage, marked uncertain" \
    "spam*: 5%/9%?" \
    "$(jq --argjson g "$(usage 9 "$(fable 5)")" \
        '.usage = null | .usageStatus = "unavailable" | .lastGoodUsage = $g' <<< "$SPAM")"

check "a failed fetch without earlier usage shows a question mark" \
    "spam*: ?, eggs: 1%/2%" \
    "$(jq '.usage = null | .usageStatus = "token_expired"' <<< "$SPAM")" "$EGGS"

check "no readable accounts is reported" \
    "cswap: no accounts" \
    "$SETUP_TOKEN"

out="$(env -u CSWAP_FIXTURE sh "$SCRIPT" 2>&1)" && status=0 || status=$?
compare "a failing cswap is reported instead of hidden" "cswap: error (exit 1)" "$out" "$status"

echo 'not json' > "$TMPDIR/garbage.json"
out="$(CSWAP_FIXTURE="$TMPDIR/garbage.json" sh "$SCRIPT" 2>&1)" && status=0 || status=$?
compare "unreadable cswap output is reported" "cswap: unreadable output" "$out" "$status"

NO_CSWAP="$TMPDIR/no-cswap"
mkdir -p "$NO_CSWAP" "$TMPDIR/home"
out="$(HOME="$TMPDIR/home" PATH="$NO_CSWAP:$(dirname "$(command -v jq)"):/usr/bin:/bin" \
    sh "$SCRIPT" 2>&1)" && status=0 || status=$?
compare "a machine without cswap prints nothing so herdr hides the entry" "" "$out" "$status"

if [ "$failures" -gt 0 ]; then
    echo "$failures failure(s)"
    exit 1
fi
echo "all passed"
