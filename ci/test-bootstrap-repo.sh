#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Copyright (c) 2026 Async-IO.org
# ABOUTME: Tests bootstrap-repo.sh and the README's SessionStart one-liner: the mount, and every warning
# ABOUTME: Throwaway consumers of a throwaway build-config made from this checkout; no network

set -u

REPO_SRC=$(cd "$(dirname "$0")/.." && pwd)
TMP=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0

ok()   { PASS=$((PASS+1)); echo "  ✅ $1"; }
bad()  { FAIL=$((FAIL+1)); echo "  ❌ $1"; }
is()   { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected '$2', got '$3')"; fi; }
says() { if printf '%s' "$OUT" | grep -qF -- "$2"; then ok "$1"; else bad "$1 — output lacks '$2': $OUT"; fi; }
lacks(){ if printf '%s' "$OUT" | grep -qF -- "$2"; then bad "$1 — output has '$2': $OUT"; else ok "$1"; fi; }
must() { local out; out=$("$@" 2>&1) || { echo "setup failed: $*"; printf '%s\n' "$out" | tail -20; exit 1; }; }
run()  { local dir="$1"; shift; OUT=$(cd "$dir" && "$@" 2>&1 < /dev/null); ST=$?; }

# Hermetic git: no global or system config, one identity, local file submodules allowed.
unset GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL GIT_DIR GIT_WORK_TREE
unset GIT_AUTHOR_DATE GIT_COMMITTER_DATE GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$TMP/gitconfig" GIT_EDITOR=true GIT_TERMINAL_PROMPT=0
cat > "$GIT_CONFIG_GLOBAL" <<'CONF'
[init]
	defaultBranch = main
[commit]
	gpgsign = false
[user]
	name = Ada Human
	email = ada@example.com
[protocol "file"]
	allow = always
[advice]
	detachedHead = false
CONF

# A build-config holding this checkout's scripts, hooks and skills.
BUILD="$TMP/build-config"
mkdir -p "$BUILD"
cp -R "$REPO_SRC/skills" "$REPO_SRC/hooks" "$REPO_SRC/ci" "$BUILD/"
must git -C "$BUILD" init -q
must git -C "$BUILD" add -A
must git -C "$BUILD" commit -qm "build v1"

consumer() { # <name> [mount] — a repo with one commit, and build-config added at <mount> when given
    local app="$TMP/$1"
    mkdir -p "$app"
    must git -C "$app" init -q
    echo hello > "$app/app.txt"
    must git -C "$app" add -A
    must git -C "$app" commit -qm "chore: seed"
    [ $# -lt 2 ] || must git -C "$app" submodule add -q "$BUILD" "$2"
}
# The SessionStart command exactly as the README publishes it.
ONE_LINER=$(sed -n 's/^ *"command": "\(.*\)"$/\1/p' "$REPO_SRC/README.md")

echo "bootstrap-repo.sh: the default mount"
consumer app .asyncio
APP="$TMP/app"
run "$APP" bash .asyncio/ci/bootstrap-repo.sh
is "exits 0" 0 "$ST"
is "a submodule added but not yet committed arms the hooks" ".asyncio/hooks" "$(git -C "$APP" config core.hooksPath)"
is "shared skills link into the mount" "../../.asyncio/skills/create-worktree" "$(readlink "$APP/.claude/skills/create-worktree")"
lacks "and nothing needs attention" "needs attention"
must git -C "$APP" add -A
must git -C "$APP" commit -qm "chore: add build-config"
run "$APP" bash .asyncio/ci/bootstrap-repo.sh
says "a second run reports the mount in sync" "✅ .asyncio in sync, hooks armed, skills resolve"

echo "bootstrap-repo.sh: a mount of another name"
consumer other tools/shared
OTHER="$TMP/other"
run "$OTHER" bash tools/shared/ci/bootstrap-repo.sh
is "core.hooksPath follows the mount" "tools/shared/hooks" "$(git -C "$OTHER" config core.hooksPath)"
is "and so do the skill links" "../../tools/shared/skills/create-worktree" "$(readlink "$OTHER/.claude/skills/create-worktree")"
lacks "with no warning" "needs attention"
must git -C "$OTHER" add -A
must git -C "$OTHER" -c core.hooksPath="$TMP/none" commit -qm "chore: add build-config"
run "$OTHER" bash tools/shared/ci/bootstrap-repo.sh
says "the report names that mount" "✅ tools/shared in sync"
echo x >> "$OTHER/app.txt"
run "$OTHER" git commit -qam "not conventional"
is "the hooks run from that mount: a bad subject is refused" 1 "$ST"

echo "bootstrap-repo.sh: core.hooksPath that runs no hook"
consumer plain
PLAIN="$TMP/plain"
must git -C "$PLAIN" config core.hooksPath .githooks
run "$PLAIN" bash "$BUILD/ci/bootstrap-repo.sh"
is "exits 0" 0 "$ST"
says "a directory that does not exist is announced" "NO GIT HOOK RUNS: core.hooksPath=.githooks names a directory that does not exist"
says "with the command that arms the hooks" "git config core.hooksPath .asyncio/hooks"
mkdir "$PLAIN/.githooks"
run "$PLAIN" bash "$BUILD/ci/bootstrap-repo.sh"
says "a directory with no hooks is announced" "git hooks MISSING from core.hooksPath=.githooks: pre-commit commit-msg pre-push"
is "still exiting 0" 0 "$ST"
# A consumer whose config was left on a previous layout is repaired, not just warned.
must git -C "$APP" config core.hooksPath .githooks
run "$APP" bash .asyncio/ci/bootstrap-repo.sh
is "a consumer's stale core.hooksPath is reset to the mount" ".asyncio/hooks" "$(git -C "$APP" config core.hooksPath)"
lacks "so no warning remains" "NO GIT HOOK RUNS"

echo "bootstrap-repo.sh: what a previous mount left behind"
# The previous mount's directory, still holding a build-config checkout nothing tracks.
cp -R "$BUILD" "$APP/.build"
run "$APP" bash .asyncio/ci/bootstrap-repo.sh
is "exits 0" 0 "$ST"
says "a build-config checkout left at the previous mount is announced" "PREVIOUS MOUNT: .build still holds a build-config checkout"
says "with the command that removes it" "rm -rf .build"
# Build output in a directory of that name is not a mount.
rm -rf "$APP/.build" && mkdir -p "$APP/.build/debug" "$APP/.build/checkouts" && echo '{}' > "$APP/.build/workspace-state.json"
run "$APP" bash .asyncio/ci/bootstrap-repo.sh
lacks "SwiftPM build output in that directory is not reported" "PREVIOUS MOUNT"
lacks "and nothing else is" "needs attention"
rm -rf "$APP/.build"
mkdir "$APP/.registre" && echo stale > "$APP/.registre/limitation-gates.sh"
run "$APP" bash .asyncio/ci/bootstrap-repo.sh
says "a leftover .registre directory is announced" "LEFTOVER: .registre/ is not a submodule of this repo any more"
is "still exiting 0" 0 "$ST"
rm -rf "$APP/.registre"
must git -C "$APP" submodule add -q "$BUILD" .registre
run "$APP" bash .asyncio/ci/bootstrap-repo.sh
lacks "a .registre the repo tracks as a submodule is not" "LEFTOVER"
# A consumer that has not moved yet: the scripts work from the previous mount, and say so.
consumer old .build
OLD="$TMP/old"
run "$OLD" bash .build/ci/bootstrap-repo.sh
is "a consumer still on the previous mount is armed there" ".build/hooks" "$(git -C "$OLD" config core.hooksPath)"
says "and told to move" "PREVIOUS MOUNT: build-config is mounted at .build"
is "exiting 0" 0 "$ST"

echo "bootstrap-repo.sh: a submodule that cannot be checked out"
must git -C "$APP" reset -q --hard
must git clone -q "$APP" "$TMP/broken"
BROKEN="$TMP/broken"
must git -C "$BROKEN" config -f .gitmodules submodule..asyncio.url "$TMP/nowhere"
run "$BROKEN" bash "$BUILD/ci/bootstrap-repo.sh"
is "exits 0" 0 "$ST"
says "the failure is announced" "SUBMODULE NOT CHECKED OUT: git could not check out .asyncio"
says "with git's reason" "git said:"
says "and the missing hooks" "NO GIT HOOK RUNS: core.hooksPath=.asyncio/hooks names a directory that does not exist"

echo "SessionStart one-liner (read from README.md)"
case "$ONE_LINER" in
    *"bootstrap-repo.sh"*) ok "the README publishes one command" ;;
    *) bad "no SessionStart command found in README.md: '$ONE_LINER'" ;;
esac
must git clone -q "$APP" "$TMP/fresh"
run "$TMP/fresh" bash -c "$ONE_LINER"
is "in a fresh clone it exits 0" 0 "$ST"
is "checks the mount out and arms the hooks" ".asyncio/hooks" "$(git -C "$TMP/fresh" config core.hooksPath)"
if [ -x "$TMP/fresh/.asyncio/hooks/pre-push" ]; then ok "the hooks are there"; else bad "no hooks after the one-liner: $OUT"; fi
lacks "without a warning" "⚠️"
run "$TMP/fresh" bash -c "$ONE_LINER"
says "a second run reports the mount in sync" "✅ .asyncio in sync"
# The mount cannot be cloned: the script that would warn is inside it, so the one-liner must.
run "$BROKEN" bash -c "$ONE_LINER"
is "when the mount cannot be checked out it still exits 0" 0 "$ST"
says "and says no hook runs" ".asyncio (Async-IO/build-config) is NOT checked out: NO git hook runs"
says "with git's reason" "nowhere"
says "and the command to run" "git submodule update --init --recursive .asyncio"
# A checkout whose .build is build output, as every SwiftPM consumer's is.
must git clone -q "$APP" "$TMP/swift"
mkdir -p "$TMP/swift/.build/debug" && echo binary > "$TMP/swift/.build/debug/app"
run "$TMP/swift" bash -c "$ONE_LINER"
if [ -x "$TMP/swift/.asyncio/hooks/pre-push" ]; then ok "build output in .build does not stop the checkout"; else bad "no hooks beside a SwiftPM .build: $OUT"; fi
if [ -f "$TMP/swift/.build/debug/app" ]; then ok "and the build output is untouched"; else bad "the build output is gone"; fi
lacks "with no warning" "⚠️"

echo "$PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
