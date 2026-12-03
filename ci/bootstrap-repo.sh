#!/usr/bin/env bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Copyright (c) 2026 Async-IO.org
# ABOUTME: Self-healing bootstrap every Async-IO repository runs at Claude Code session start
# ABOUTME: Teaches git to auto-sync .asyncio, repairs a stale submodule, syncs .savoir, links shared skills
#
# Why this exists: git does NOT update a submodule when you pull the superproject
# unless submodule.recurse is set. So a pull that advances the .asyncio gitlink leaves
# .asyncio/ sitting at the old revision, and everything that resolves THROUGH it —
# core.hooksPath, validate.sh, and the .claude/skills symlinks pointing into
# .asyncio/skills — silently degrades. A skill whose symlink target no longer exists
# does not error; it simply disappears from the skill list, which is indistinguishable
# from never having existed. This script closes that gap in two ways: it sets the git
# config that makes future pulls self-heal, and it repairs the current checkout.
#
# It never exits non-zero. A session-start hook that fails tells the developer nothing
# actionable and turns every real problem into hook noise, so problems are reported as
# text and the exit status is always 0.

# A credential or passphrase prompt inside a session-start hook hangs the session with
# no visible cause. Refuse to prompt; a failed fetch is reported and survivable.
export GIT_TERMINAL_PROMPT=0

REPO_ROOT=$(git rev-parse --show-toplevel 2>/dev/null) || exit 0
cd "$REPO_ROOT" || exit 0

# The mount: this checkout's path inside the consumer, .asyncio unless the consumer
# chose another. Read from where this script sits, so nothing below names it.
# shellcheck source=ci/mount.sh
. "$(dirname "${BASH_SOURCE[0]}")/mount.sh"
MOUNT=$(build_config_mount "$REPO_ROOT")
# The directory the mount had before it moved to .asyncio. SwiftPM and other build
# tools write their output to a directory of that name, so it is recognised as a
# previous mount by what it holds, never by existing.
PREVIOUS_MOUNT=.build

FIXED=""
WARNED=""

fixed() { FIXED="${FIXED}   ${1}"$'\n'; }
warned() { WARNED="${WARNED}   ${1}"$'\n'; }

# ============================================================================
# 1. Durable git config — the fix that outlives this script
# ============================================================================
# These three settings are what actually stop the drift. Everything below only
# repairs the damage that accumulated before they were set.
#
#   submodule.recurse      pull/checkout/switch/merge/rebase/reset update .asyncio
#   fetch.recurseSubmodules  a moved gitlink fetches the commit it now points at
#   push.recurseSubmodules   refuse to push a gitlink whose .asyncio commit is not
#                            on the remote — the "I bumped .asyncio but forgot to
#                            push Async-IO/build-config" mistake, caught at push time.
#
# push.recurseSubmodules is set explicitly because submodule.recurse alone would
# make push behave as "on-demand" and silently push .asyncio for you; "check" is the
# guard without the surprise. Command-specific config wins over submodule.recurse.
ensure_config() {
    local key="$1" want="$2" have
    have=$(git config --local --get "$key" 2>/dev/null)
    [ "$have" = "$want" ] && return 0
    git config --local "$key" "$want" 2>/dev/null && fixed "git config $key=$want"
}

# Is the mount a submodule of THIS repo? A gitlink is mode 160000, read from the index
# so that a submodule just added (or just moved) is armed before its first commit.
gitlink() { git ls-files -s -- "$1" 2>/dev/null | awk '$1 == "160000" { print $2; exit }'; }
PINNED=$(gitlink "$MOUNT")

if [ -n "$PINNED" ]; then
    ensure_config core.hooksPath "$MOUNT/hooks"
    ensure_config submodule.recurse true
    ensure_config fetch.recurseSubmodules on-demand
    ensure_config push.recurseSubmodules check
fi

# ============================================================================
# 2. Repair a stale or missing submodule checkout
# ============================================================================
# `git submodule status --recursive` prefixes each line: '-' not initialized,
# '+' checked out at a commit other than the one the superproject records,
# 'U' merge conflict, ' ' in sync. Reading it recursively also covers the nested
# vendor/llm-registre, whose limitation-gates.sh validate.sh needs.
if [ -n "$PINNED" ]; then
    SYNC_ALL=0
    SAFE_PATHS=""

    while IFS= read -r line; do
        [ -z "$line" ] && continue
        flag=$(printf '%s' "$line" | cut -c1)
        path=$(printf '%s' "$line" | awk '{ print $2 }')
        [ -z "$path" ] && continue

        case "$flag" in
            -)
                # Never checked out: there is nothing local to lose. A nested
                # submodule under an uninitialized parent is not even listed yet,
                # so a full recursive update is the only way to reach it.
                SYNC_ALL=1
                ;;
            +)
                # Checked out at the wrong commit. Moving HEAD is only safe when
                # the developer has nothing invested in the current state.
                if [ -n "$(git -C "$path" status --porcelain 2>/dev/null)" ]; then
                    warned "$path has uncommitted changes — NOT touching it (stale vs $PINNED)"
                elif branch=$(git -C "$path" symbolic-ref -q --short HEAD 2>/dev/null); then
                    warned "$path is on branch '$branch' — NOT touching it; commit and push, then bump the gitlink"
                else
                    SAFE_PATHS="$SAFE_PATHS $path"
                fi
                ;;
            U)
                warned "$path has a merge conflict — resolve it before the hooks can be trusted"
                ;;
        esac
    done <<EOF
$(git submodule status --recursive 2>/dev/null)
EOF

    if [ "$SYNC_ALL" = "1" ]; then
        if SYNC_ERR=$(git submodule update --init --recursive --quiet 2>&1); then
            fixed "checked out $MOUNT (and nested submodules) at the pinned revision"
        else
            warned "SUBMODULE NOT CHECKED OUT: git could not check out $MOUNT or a submodule inside it"
            warned "  git said: $(printf '%s\n' "$SYNC_ERR" | grep -v '^$' | tail -1)"
            warned "  run: git submodule update --init --recursive"
        fi
    elif [ -n "$SAFE_PATHS" ]; then
        # Word-splitting the collected paths is intentional.
        # shellcheck disable=SC2086
        if SYNC_ERR=$(git submodule update --init --recursive --quiet -- $SAFE_PATHS 2>&1); then
            fixed "synced$SAFE_PATHS to the revision this repo pins"
        else
            warned "SUBMODULE NOT CHECKED OUT: git could not sync$SAFE_PATHS"
            warned "  git said: $(printf '%s\n' "$SYNC_ERR" | grep -v '^$' | tail -1)"
            warned "  run: git submodule update --init --recursive"
        fi
    fi
fi

# ============================================================================
# 2b. Private agent knowledge (.savoir/), for the repos that opted in
# ============================================================================
# A repo whose .gitignore lists .savoir/ keeps its rules, skills and subagents in
# the private Async-IO/savoir, cloned there. Synced before the skills step below,
# because that step reads .claude/skills, which in those repos points into it.
SAVOIR_OUT=""
if [ -f "$BUILD_CONFIG_DIR/ci/savoir.sh" ]; then
    SAVOIR_OUT=$(bash "$BUILD_CONFIG_DIR/ci/savoir.sh" sync 2>&1)
    case "$SAVOIR_OUT" in
        *"AGENT KNOWLEDGE ABSENT"*) warned "${SAVOIR_OUT//$'\n'/$'\n'   }" ;;
        *"cloned"*) fixed "${SAVOIR_OUT}" ;;
        "⚠️"* | "✏️"*) warned "${SAVOIR_OUT}" ;;
    esac
fi

# ============================================================================
# 3. Hook integrity
# ============================================================================
# core.hooksPath is the RELATIVE path .asyncio/hooks, which git resolves against
# each working tree's own root. A fresh worktree starts with an empty .asyncio/, so
# git finds no hooks directory and runs NO hooks at all — commit-msg, pre-commit
# and pre-push alike. That is indistinguishable from every hook passing, which is
# how an unvalidated push looks clean.
#
# The check reads the directory core.hooksPath names, whatever set it and whether or
# not this commit pins a submodule: a checkout whose core.hooksPath still names a
# directory an earlier layout had (.githooks, the previous mount) is in the same
# state, and looks just as clean.
HOOKS_PATH=$(git config --get core.hooksPath 2>/dev/null)
if [ -n "$HOOKS_PATH" ]; then
    case "$HOOKS_PATH" in
        /*) HOOKS_DIR="$HOOKS_PATH" ;;
        "~"/*) HOOKS_DIR="$HOME/${HOOKS_PATH#"~"/}" ;;
        *) HOOKS_DIR="$REPO_ROOT/$HOOKS_PATH" ;;
    esac
    if [ ! -d "$HOOKS_DIR" ]; then
        warned "NO GIT HOOK RUNS: core.hooksPath=$HOOKS_PATH names a directory that does not exist — this checkout commits and pushes UNVALIDATED"
        warned "  run: git config core.hooksPath $MOUNT/hooks && git submodule update --init --recursive $MOUNT"
    else
        MISSING_HOOKS=""
        for hook in pre-commit commit-msg pre-push; do
            [ -x "$HOOKS_DIR/$hook" ] || MISSING_HOOKS="$MISSING_HOOKS $hook"
        done
        [ -n "$MISSING_HOOKS" ] &&
            warned "git hooks MISSING from core.hooksPath=$HOOKS_PATH:$MISSING_HOOKS — this checkout commits and pushes UNVALIDATED"
    fi
elif [ -n "$PINNED" ]; then
    warned "NO GIT HOOK RUNS: core.hooksPath is not set — run: git config core.hooksPath $MOUNT/hooks"
fi

# ============================================================================
# 3b. What a previous mount left behind
# ============================================================================
# The mount moved from .build to .asyncio, and the register gates moved from a
# .registre submodule into this checkout's vendor/. git removes neither directory
# when a pull records the move: the old checkouts stay, untracked, and a script or
# a habit that still reads them reads a revision nothing updates.
if [ "$MOUNT" = "$PREVIOUS_MOUNT" ]; then
    warned "PREVIOUS MOUNT: build-config is mounted at $PREVIOUS_MOUNT, the directory SwiftPM and other build tools write to — move it to $BUILD_CONFIG_DEFAULT_MOUNT (build-config README, 'moving it from $PREVIOUS_MOUNT')"
elif [ -f "$REPO_ROOT/$PREVIOUS_MOUNT/ci/bootstrap-repo.sh" ]; then
    if [ -n "$(gitlink "$PREVIOUS_MOUNT")" ]; then
        warned "PREVIOUS MOUNT: this repo still tracks a build-config checkout at $PREVIOUS_MOUNT beside $MOUNT — finish the move (build-config README, 'moving it from $PREVIOUS_MOUNT')"
    else
        warned "PREVIOUS MOUNT: $PREVIOUS_MOUNT still holds a build-config checkout that nothing updates; this repo reads $MOUNT — remove it: rm -rf $PREVIOUS_MOUNT \"\$(git rev-parse --git-dir)/modules/$PREVIOUS_MOUNT\""
    fi
fi
if [ -d "$REPO_ROOT/.registre" ] && [ -z "$(gitlink .registre)" ]; then
    warned "LEFTOVER: .registre/ is not a submodule of this repo any more (the register gates are in $MOUNT/vendor/llm-registre) — remove it: rm -rf .registre \"\$(git rev-parse --git-dir)/modules/.registre\""
fi

# ============================================================================
# 4. Shared skills: link what .asyncio offers, report what dangles
# ============================================================================
# Skills shipped in .asyncio/skills are shared across every consumer repo, but each
# repo still has to expose them under .claude/skills. Linking is idempotent and
# only ever creates a name that is absent — a real directory of the same name is
# a repo-local skill and always wins. A directory without a SKILL.md is not a
# skill (skills/lib holds the shell library the worktree skills source through
# their own resolved path), so it is never linked.
SKILL_DIR="$REPO_ROOT/.claude/skills"
if [ -L "$SKILL_DIR" ] && [ ! -e "$SKILL_DIR" ]; then
    # A repo that keeps its skills in .savoir/ links the whole directory there; with
    # the clone absent there is nothing to link into, and 2b already said why.
    warned ".claude/skills -> $(readlink "$SKILL_DIR") resolves to nothing — no skills this session"
elif [ -L "$SKILL_DIR" ]; then
    # Delegated to the .savoir/ clone, which tracks its own links to these shared
    # skills: a link written through this one would land inside that clone, dirty
    # it, and stop every later refresh.
    :
elif [ -n "$(ls -A "$REPO_ROOT/$MOUNT/skills" 2>/dev/null)" ]; then
    # A repo consuming .asyncio is a Claude Code repo, so when it has no skills
    # directory yet the shared skills are precisely what should create it.
    # Requiring the directory to pre-exist would silently withhold every shared
    # skill from exactly the repos that have none of their own.
    mkdir -p "$SKILL_DIR"
    for shared in "$REPO_ROOT/$MOUNT"/skills/*/; do
        [ -f "$shared/SKILL.md" ] || continue
        name=$(basename "$shared")
        target="$SKILL_DIR/$name"
        # -e follows symlinks, -L catches a dangling one: together they mean
        # "nothing occupies this name", which is the only case safe to create.
        if [ ! -e "$target" ] && [ ! -L "$target" ]; then
            ln -s "../../$MOUNT/skills/$name" "$target" 2>/dev/null &&
                fixed "linked shared skill '$name' (commit the symlink to share it)"
        fi
    done
fi

# A symlink whose target vanished is the failure this whole script exists to make
# visible: Claude Code lists no error, the skill is simply gone.
for dir in "$SKILL_DIR" "$REPO_ROOT/.claude/agents"; do
    [ -d "$dir" ] || continue
    for entry in "$dir"/*; do
        [ -L "$entry" ] || continue
        [ -e "$entry" ] && continue
        warned "DEAD symlink $(basename "$dir")/$(basename "$entry") -> $(readlink "$entry")"
    done
done

# ============================================================================
# 5. Report
# ============================================================================
if [ -n "$WARNED" ]; then
    printf '⚠️  bootstrap needs attention:\n%s' "$WARNED"
fi
if [ -n "$FIXED" ]; then
    printf '🔧 bootstrap repaired:\n%s' "$FIXED"
fi
if [ -z "$WARNED" ] && [ -z "$FIXED" ]; then
    echo "✅ $MOUNT in sync, hooks armed, skills resolve"
fi
# The version of the private knowledge this session reads, when the repo uses it.
# An absence was already reported above, with the warnings.
case "$SAVOIR_OUT" in
    *"AGENT KNOWLEDGE ABSENT"*) ;;
    "✅ private agent knowledge: "*) echo "$SAVOIR_OUT" ;;
esac

exit 0
