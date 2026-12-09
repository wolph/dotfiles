#!/usr/bin/env bash
# bin/git-publish-gate: the stub that git hooks in the global config call.
# It hands the three known events to the checker with arguments and stdin
# untouched, takes python3 from PATH before the fixed locations, blocks when
# the checker is missing, and lets an unknown event pass in silence.
#
# The checker itself lives in a private repository, so a stand-in that prints
# what it received takes its place here.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STUB="$ROOT/bin/git-publish-gate"
TMPDIR="$(mktemp -d)"
trap 'rm -rf "$TMPDIR"' EXIT

failures=0

fail() {
    echo "FAIL $1"
    failures=$((failures + 1))
}

# check <name> <expected-exit> <cmd...>: output lands in $TMPDIR/out and err.
# Stdin is empty unless CHECK_STDIN names a file.
check() {
    local name="$1" want="$2" code=0
    shift 2
    "$@" <"${CHECK_STDIN:-/dev/null}" >"$TMPDIR/out" 2>"$TMPDIR/err" || code=$?
    if [ "$code" != "$want" ]; then
        fail "$name: exit $code, wanted $want (stderr: $(cat "$TMPDIR/err"))"
        return
    fi
    echo "ok $name"
}

# expect <name> <file> <needle>
expect() {
    if grep -qF -- "$3" "$TMPDIR/$2"; then
        echo "ok $1"
    else
        fail "$1: $2 lacks '$3': $(cat "$TMPDIR/$2")"
    fi
}

# expect_empty <name> <file>
expect_empty() {
    if [ -s "$TMPDIR/$2" ]; then
        fail "$1: $2 is not empty: $(cat "$TMPDIR/$2")"
    else
        echo "ok $1"
    fi
}

cat > "$TMPDIR/checker.py" <<'PY'
import sys

print("arguments=" + "|".join(sys.argv[1:]))
print("stdin=" + sys.stdin.read().replace("\n", "|"))
sys.exit(7 if sys.argv[1] == "pre-commit" else 0)
PY

# A stand-in python3 that proves which interpreter the stub picked.
mkdir -p "$TMPDIR/fake-bin"
cat > "$TMPDIR/fake-bin/python3" <<'FAKE'
#!/bin/sh
echo "fake python3: $*"
FAKE
chmod +x "$TMPDIR/fake-bin/python3"

export PUBLISH_GATE_CHECKER="$TMPDIR/checker.py"

check "commit-msg reaches the checker" 0 "$STUB" commit-msg "a file"
expect "arguments arrive untouched" out "arguments=commit-msg|a file"

printf '%s\n' "refs/heads/a 1 refs/heads/a 2" "refs/heads/b 3 refs/heads/b 4" > "$TMPDIR/refs"
CHECK_STDIN="$TMPDIR/refs" check "pre-push passes stdin through" 0 "$STUB" pre-push origin "an url"
expect "pre-push arguments" out "arguments=pre-push|origin|an url"
expect "pre-push stdin" out "stdin=refs/heads/a 1 refs/heads/a 2|refs/heads/b 3 refs/heads/b 4|"

check "the exit status of the checker is the result" 7 "$STUB" pre-commit

for event in post-commit some-later-event; do
    check "unknown event $event passes" 0 env PUBLISH_GATE_CHECKER="$TMPDIR/gone.py" "$STUB" "$event" argument
    expect_empty "unknown event $event prints nothing" out
    expect_empty "unknown event $event prints no error" err
done
check "no event at all passes" 0 env PUBLISH_GATE_CHECKER="$TMPDIR/gone.py" "$STUB"
expect_empty "no event at all prints no error" err

for event in commit-msg pre-commit pre-push; do
    check "$event without the checker blocks" 1 env PUBLISH_GATE_CHECKER="$TMPDIR/gone.py" "$STUB" "$event"
    expect "$event names the missing checker" err "no checker at $TMPDIR/gone.py"
    expect "$event says how to install it" err "Clone the private ai repository to ~/workspace/ai"
    if grep -q -- "no-verify\|enabled" "$TMPDIR/err"; then
        fail "$event prints a way around the gate: $(cat "$TMPDIR/err")"
    fi
done

scratch_home="$TMPDIR/scratch-home"
check "default checker path is under HOME" 1 env -u PUBLISH_GATE_CHECKER HOME="$scratch_home" "$STUB" pre-push
expect "default checker path" err "no checker at $scratch_home/workspace/ai/hooks/git-publish-gate.py"

check "python3 on PATH comes first" 0 env PATH="$TMPDIR/fake-bin:$PATH" "$STUB" commit-msg message
expect "the PATH python3 ran the checker" out "fake python3: $TMPDIR/checker.py commit-msg message"

# No python3 on PATH: the fixed locations take over when one of them exists.
mkdir -p "$TMPDIR/empty-bin"
if [ -x /opt/homebrew/bin/python3 ] || [ -x /usr/bin/python3 ]; then
    check "fixed location without python3 on PATH" 0 env PATH="$TMPDIR/empty-bin" "$STUB" commit-msg message
    expect "the fallback python3 ran the checker" out "arguments=commit-msg|message"
else
    check "no python3 anywhere blocks" 1 env PATH="$TMPDIR/empty-bin" "$STUB" commit-msg message
    expect "no python anywhere says so" err "no python 3.9 or newer"
fi

# Through git itself: a ~/ path in hook.<name>.command expands with HOME, the
# event and the message file arrive, and the status of the checker decides.
# Hooks in the config need git 2.54.
git_version="$(git version | sed 's/^git version \([0-9]*\)\.\([0-9]*\).*/\1 \2/')"
read -r git_major git_minor <<< "$git_version"
if [ "$git_major" -gt 2 ] || { [ "$git_major" -eq 2 ] && [ "$git_minor" -ge 54 ]; }; then
    mkdir -p "$scratch_home/bin"
    ln -s "$STUB" "$scratch_home/bin/git-publish-gate"
    cat > "$TMPDIR/gitconfig" <<'CONFIG'
[user]
	name = Spam Eggs
	email = spam@example.invalid
[init]
	defaultBranch = master
[commit]
	gpgsign = false
[hook "publish-gate-commit-msg"]
	event = commit-msg
	command = ~/bin/git-publish-gate commit-msg
[hook "publish-gate-pre-commit"]
	event = pre-commit
	command = ~/bin/git-publish-gate pre-commit
[hook "publish-gate-pre-push"]
	event = pre-push
	command = ~/bin/git-publish-gate pre-push
CONFIG
    cat > "$TMPDIR/recorder.py" <<'PY'
import os
import sys

with open(os.environ["RECORD"], "a") as handle:
    handle.write("|".join(sys.argv[1:]) + "<" + sys.stdin.read().replace("\n", "|") + ">\n")
sys.exit(1 if os.path.exists(os.environ["RECORD"] + ".block") else 0)
PY
    sandbox_git() {
        env -i PATH="$PATH" HOME="$scratch_home" GIT_CONFIG_GLOBAL="$TMPDIR/gitconfig" GIT_CONFIG_NOSYSTEM=1 \
            PUBLISH_GATE_CHECKER="$TMPDIR/recorder.py" RECORD="$TMPDIR/record" git "$@"
    }
    sandbox_git init -q "$TMPDIR/work"
    sandbox_git init -q --bare "$TMPDIR/remote.git"
    echo spam > "$TMPDIR/work/spam"
    sandbox_git -C "$TMPDIR/work" add spam
    check "git commit runs the hooks from the config" 0 sandbox_git -C "$TMPDIR/work" commit -q -m spam
    cp "$TMPDIR/record" "$TMPDIR/out"
    expect "pre-commit arrives through ~/bin" out "pre-commit<"
    expect "commit-msg arrives with the message file" out "commit-msg|.git/COMMIT_EDITMSG<"
    : > "$TMPDIR/record"
    check "git push runs the hook from the config" 0 sandbox_git -C "$TMPDIR/work" push -q "$TMPDIR/remote.git" master
    cp "$TMPDIR/record" "$TMPDIR/out"
    expect "pre-push arrives with remote and url" out "pre-push|$TMPDIR/remote.git|$TMPDIR/remote.git<refs/heads/master "
    expect "pre-push ref line ends on the remote side" out " refs/heads/master 0000000000000000000000000000000000000000|>"

    touch "$TMPDIR/record.block"
    echo eggs > "$TMPDIR/work/eggs"
    sandbox_git -C "$TMPDIR/work" add eggs
    check "a failing checker blocks the commit" 1 sandbox_git -C "$TMPDIR/work" commit -q -m eggs
    check "and it blocks the push" 1 sandbox_git -C "$TMPDIR/work" push -q "$TMPDIR/remote.git" master:other
else
    echo "skip git round trip: git $git_major.$git_minor has no hooks in the config"
fi

if [ "$failures" -ne 0 ]; then
    echo "$failures case(s) failed"
    exit 1
fi
echo "all cases passed"
