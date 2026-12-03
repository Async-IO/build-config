#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Copyright (c) 2026 Async-IO.org
# ABOUTME: Tests the commit-msg format rules: conventional subject, subject length, blank line 2, line cap
# ABOUTME: Runs the hook on message files inside a throwaway repo with a human identity; no network

set -u

HOOK=$(cd "$(dirname "$0")" && pwd)/commit-msg
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0

ok()   { PASS=$((PASS+1)); echo "  ✅ $1"; }
bad()  { FAIL=$((FAIL+1)); echo "  ❌ $1"; }

unset GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL
unset GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$TMP/gitconfig"
printf '[user]\n\tname = Ada Human\n\temail = ada@example.com\n' > "$GIT_CONFIG_GLOBAL"
mkdir -p "$TMP/repo" && cd "$TMP/repo" && git init -q .

OUT=""; ST=0
judge() { # <message, printf format>
    # shellcheck disable=SC2059
    printf "$1" > "$TMP/msg"
    OUT=$(bash "$HOOK" "$TMP/msg" 2>&1); ST=$?
}
accepts() { # <desc> <message>
    judge "$2"
    if [ "$ST" = 0 ]; then ok "$1"; else bad "$1 (exit $ST): $OUT"; fi
}
refuses() { # <desc> <message> <fixed-string the refusal names>
    judge "$2"
    if [ "$ST" = 0 ]; then
        bad "$1 — accepted"
    elif printf '%s' "$OUT" | grep -qF -- "$3"; then
        ok "$1"
    else
        bad "$1 — refusal lacks '$3': $OUT"
    fi
}

SUBJECT_100="feat: $(printf 'x%.0s' $(seq 94))"
SUBJECT_101="feat: $(printf 'x%.0s' $(seq 95))"

echo "commit-msg: conventional subject"
accepts "a type and a description" 'feat: add a check\n'
accepts "a scope" 'fix(hooks): judge the right file\n'
accepts "several scopes joined by |" 'fix(module|context): judge both\n'
accepts "a breaking-change marker" 'feat(api)!: drop the v1 route\n'
for type in fix docs style refactor test chore perf ci build revert; do
    accepts "type $type" "$type: something\n"
done
refuses "no type" 'add a check\n' "conventional commit format"
refuses "an unknown type" 'feature: add a check\n' "conventional commit format"
refuses "no space after the colon" 'feat:add a check\n' "conventional commit format"
refuses "an empty description" 'feat: \n' "conventional commit format"
refuses "a capitalized type" 'Feat: add a check\n' "conventional commit format"

echo "commit-msg: subject length"
accepts "a 100-character subject" "$SUBJECT_100\n"
refuses "a 101-character subject" "$SUBJECT_101\n" "Line 1 is 101 chars. Maximum allowed: 100."

echo "commit-msg: blank line 2 and the 2-line cap"
accepts "a subject, a blank line and one line of detail" 'feat: add a check\n\nThe gate read nothing before.\n'
refuses "detail on line 2" 'feat: add a check\nThe gate read nothing before.\n' "Line 2 must be blank"
refuses "two lines of detail" 'feat: add a check\n\nOne.\nTwo.\n' "Found 3 non-blank lines. Maximum allowed: 2."
refuses "detail split by blank lines" 'feat: add a check\n\nOne.\n\nTwo.\n' "Found 3 non-blank lines"
accepts "trailing blank lines are not counted" 'feat: add a check\n\nOne.\n\n\n'
accepts "git's template comments are not counted" 'feat: add a check\n\nOne.\n# Please enter the commit message\n# Lines starting with # are ignored\n'
accepts "the diff below the scissors line is not counted" 'feat: add a check\n\nOne.\n# ------------------------ >8 ------------------------\n+line a\n+line b\n'

echo "commit-msg: the order of refusals"
refuses "attribution is named before the line cap" 'feat: add a check\n\nOne.\nCo-Authored-By: Claude <noreply@anthropic.com>\n' "AI attribution is not allowed"
refuses "attribution is named before the conventional format" 'add a check\n\nClaude-Session: x\n' "AI attribution is not allowed"

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
