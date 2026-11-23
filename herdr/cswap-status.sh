#!/bin/sh
# cswap-status.sh: one line of claude-swap status for herdr's tab bar.
#
# herdr runs this from [ui] tab_bar_right in herdr/config.toml every
# interval_seconds and shows the last line of output at the right edge of the
# tab bar, so the budget stays visible whichever space or tab is open:
#
#   #3 claude@wol.ph · Fable 71% · 7d 60% · reset 1d 13h
#
# The account is the one `cswap run` gave the focused pane, read from the
# CLAUDE_CONFIG_DIR of its claude process, else cswap's active account.
# Scoped windows (Fable) come first, then 5h and 7d. A window that will not
# last to its reset at the current pace says when it runs out, as in
# "Fable 95% (out Wed 22:19)". The countdown is that of the first scoped
# window, else of the 7d window.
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

# Print the account number of the cswap session that the focused pane's
# claude runs in, or nothing when it runs on the default login.
focused_session_account() {
    [ -n "${HERDR_ACTIVE_PANE_ID:-}" ] || return 0
    pids=$("${HERDR_BIN_PATH:-herdr}" pane process-info --pane "$HERDR_ACTIVE_PANE_ID" 2>/dev/null \
        | jq -r '.result.process_info.foreground_processes[]?
                 | select(.argv0 == "claude" or ((.argv[0] // "") | endswith("/claude")))
                 | .pid' 2>/dev/null) || return 0
    for pid in $pids; do
        # A path with spaces would split here. cswap's session paths have none.
        dir=$(ps eww -p "$pid" 2>/dev/null | tr ' ' '\n' | sed -n 's/^CLAUDE_CONFIG_DIR=//p' | head -n 1)
        dir=${dir%/}
        case "$dir" in
            */sessions/[0-9]*-*) ;;
            *) continue ;;
        esac
        number=${dir##*/}
        number=${number%%-*}
        case "$number" in
            '' | *[!0-9]*) continue ;;
        esac
        echo "$number"
        return 0
    done
}

# Read `cswap list --json` on stdin and print the status line for the account
# numbered $1, or for the active account when $1 is empty or unknown.
format_status() {
    jq -r --arg session "$1" --argjson stale "$STALE_AFTER_S" '
        def clock:
            try (sub("\\.[0-9]+"; "") | sub("\\+00:00$"; "Z")
                 | fromdateiso8601 | localtime | strftime("%a %H:%M"))
            catch null;
        def runs_out:
            if .willLastToReset == false
            then " (out \((.projectedExhaustionAt // "" | clock) // "before reset"))"
            else "" end;
        def window($label): "\($label) \(.pct | round)%\(runs_out)";
        def age: if . < 7200 then "\(. / 60 | floor)m" else "\(. / 3600 | floor)h" end;
        def name: "#\(.number) \(.alias // .email)";

        (.accounts // []) as $all
        | (($all | map(select($session != "" and (.number | tostring) == $session)) | first)
           // ($all | map(select(.active == true)) | first)) as $a
        | if $a == null then "cswap: no active account"
          elif $a.usageStatus != "ok" or $a.usage == null then
            "\($a | name) · " + (if ($a.usageStatus // "unavailable") == "unavailable"
                                 then "usage unavailable"
                                 else $a.usageStatus | gsub("_"; " ") end)
          else
            $a.usage as $u
            | ($u.scoped // []) as $scoped
            | [$a | name]
              + [$scoped[] | window(.name)]
              + [$u.fiveHour | select(. != null) | window("5h")]
              + [$u.sevenDay | select(. != null) | window("7d")]
              + [($scoped[0] // $u.sevenDay) | select(. != null) | .countdown
                 | select(. != null) | "reset \(.)"]
              + [$a.usageAgeSeconds | select(. != null and . > $stale) | "stale \(age)"]
            | join(" · ")
          end'
}

main() {
    command -v cswap >/dev/null 2>&1 || return 0
    command -v jq >/dev/null 2>&1 || { echo "cswap: jq not found"; return 0; }
    session=$(focused_session_account)
    json=$(cswap list --json 2>/dev/null)
    status=$?
    if [ "$status" -ne 0 ]; then
        echo "cswap: error (exit $status)"
        return 0
    fi
    if ! line=$(printf '%s\n' "$json" | format_status "$session" 2>/dev/null) || [ -z "$line" ]; then
        echo "cswap: unreadable output"
        return 0
    fi
    echo "$line"
}

main
