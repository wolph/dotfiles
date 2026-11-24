#!/bin/sh
# cswap-status.sh: the usage of every claude-swap account on one line, for
# herdr's tab bar.
#
# herdr runs this from [ui] tab_bar_right in herdr/config.toml every
# interval_seconds and shows the last line of output at the right edge of the
# tab bar, so the budgets stay visible whichever space or tab is open:
#
#   spam*: 2%/17%, eggs: 1%/2%, ham: 100%/75%
#
# Each account shows its Fable window, then its 7d window, and the active
# account carries a star. The name is the cswap alias (`cswap alias 1 spam`),
# else the part of the email before the @. An account without scoped windows
# shows "-" for Fable. A question mark marks usage that may be out of date:
# older than STALE_AFTER_S, or the last good reading after a failed fetch.
# Setup-token accounts are left out because cswap can never read their usage.
#
# herdr strips colour codes from command entries and blanks the entry when the
# command fails, so every failure prints a "cswap: ..." line and exits 0. The
# one exception is a machine without cswap, because this config is shared
# through the dotfiles: there the script prints nothing and herdr hides the
# entry.
#
# `cswap list --json` serves cached usage and refetches only entries older
# than cswap's own serve TTL, so polling it every 30 seconds stays inside its
# rate-limit budget.

set -u

# herdr runs entries through `/bin/sh -lc`, whose PATH can lack Homebrew and
# ~/.local/bin. Appending keeps a caller's own PATH in front.
PATH="$PATH:$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin"
export PATH

STALE_AFTER_S=600

# Read `cswap list --json` on stdin and print the status line.
format_status() {
    jq -r --argjson stale "$STALE_AFTER_S" '
        def pct: "\(.pct | round)%";
        def fable: ([.scoped[]? | select(.name == "Fable")] + [.scoped[]?])[0];
        def windows: "\(fable | if . == null then "-" else pct end)/\(.sevenDay | if . == null then "-" else pct end)";
        def name: (.alias // (.email | split("@")[0])) + (if .active == true then "*" else "" end);
        def reading:
            if .usageStatus == "ok" and .usage != null then
                (.usage | windows) + (if (.usageAgeSeconds // 0) > $stale then "?" else "" end)
            elif .lastGoodUsage != null then (.lastGoodUsage | windows) + "?"
            else "?" end;

        [(.accounts // [])[] | select(.usageError != "setup-token") | "\(name): \(reading)"]
        | if length == 0 then "cswap: no accounts" else join(", ") end'
}

main() {
    command -v cswap >/dev/null 2>&1 || return 0
    command -v jq >/dev/null 2>&1 || { echo "cswap: jq not found"; return 0; }
    json=$(cswap list --json 2>/dev/null)
    status=$?
    if [ "$status" -ne 0 ]; then
        echo "cswap: error (exit $status)"
        return 0
    fi
    if ! line=$(printf '%s\n' "$json" | format_status 2>/dev/null) || [ -z "$line" ]; then
        echo "cswap: unreadable output"
        return 0
    fi
    echo "$line"
}

main
