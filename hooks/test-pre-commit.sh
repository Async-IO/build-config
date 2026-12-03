#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Copyright (c) 2026 Async-IO.org
# ABOUTME: Tests the pre-commit hook by making each guard fire: submodule rewinds, license and ABOUTME
# ABOUTME: headers, backup files and the repo-local extension; throwaway repos, no network, no fixtures

set -u

HOOK=$(cd "$(dirname "$0")" && pwd)/pre-commit
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0

ok()   { PASS=$((PASS+1)); echo "  ✅ $1"; }
bad()  { FAIL=$((FAIL+1)); echo "  ❌ $1"; }
check(){ # <desc> <expected-status> <actual-status>
    [ "$2" = "$3" ] && ok "$1" || bad "$1 (expected exit $2, got $3)"
}

G="git -c user.name=t -c user.email=t@t -c commit.gpgsign=false -c protocol.file.allow=always"

# --- a submodule with three commits: A -> B -> C -------------------------
mkdir -p "$TMP/sub" && cd "$TMP/sub" && $G init -q .
for n in A B C; do echo "$n" > f.txt; $G add f.txt; $G commit -qm "$n"; done
A=$($G rev-parse HEAD~2); B=$($G rev-parse HEAD~1); C=$($G rev-parse HEAD)

# --- a superproject pinning the submodule at B ---------------------------
mkdir -p "$TMP/super" && cd "$TMP/super" && $G init -q .
echo seed > seed.txt && $G add seed.txt && $G commit -qm seed
$G submodule add -q "$TMP/sub" sub 2>/dev/null
$G -C sub checkout -q "$B"
$G add sub && $G commit -qm "pin sub at B"
[ "$($G rev-parse HEAD:sub)" = "$B" ] || { echo "setup failed"; exit 1; }

stage_sub_at() { $G -C sub checkout -q "$1"; $G add sub; }
reset_index()  { $G reset -q; $G -C sub checkout -q "$B"; }

echo "pre-commit submodule guard"

# 1. rewind alongside other work — the real failure, must be refused
reset_index; stage_sub_at "$A"; echo x > other.txt; $G add other.txt
out=$(bash "$HOOK" 2>&1); st=$?
check "refuses a rewind staged with other work" 1 "$st"
printf '%s' "$out" | grep -q "move BACKWARDS 1 commit" \
    && ok "names the direction and the distance" \
    || bad "message did not say how far back: $out"
printf '%s' "$out" | grep -q "git restore --staged sub" \
    && ok "prints the repair command" || bad "no repair command"
rm -f other.txt

# 2. deliberate rollback — submodule alone is allowed
reset_index; stage_sub_at "$A"
out=$(bash "$HOOK" 2>&1); st=$?
check "allows a rollback staged by itself" 0 "$st"
printf '%s' "$out" | grep -q "submodule staged alone" \
    && ok "says why it was allowed" || bad "no explanation: $out"

# 3. a forward bump is never touched
reset_index; stage_sub_at "$C"; echo y > other.txt; $G add other.txt
check "allows a forward bump with other work" 0 "$(bash "$HOOK" >/dev/null 2>&1; echo $?)"
rm -f other.txt

# 4. two commits back is reported as two
reset_index; $G -C sub checkout -q "$C"; $G add sub; $G commit -qm "pin C"
$G -C sub checkout -q "$A"; $G add sub; echo z > other.txt; $G add other.txt
out=$(bash "$HOOK" 2>&1)
printf '%s' "$out" | grep -q "BACKWARDS 2 commit" \
    && ok "counts the dropped commits" || bad "wrong count: $out"
$G reset -q --hard HEAD~1 >/dev/null 2>&1; rm -f other.txt

# 5. an uninitialized submodule warns, but never blocks a commit
reset_index; stage_sub_at "$A"; echo w > other.txt; $G add other.txt
mv sub/.git "$TMP/sub-git-stash"
out=$(bash "$HOOK" 2>&1); st=$?
mv "$TMP/sub-git-stash" sub/.git
check "does not block when the submodule is not checked out" 0 "$st"
printf '%s' "$out" | grep -q "direction unverified" \
    && ok "says the direction could not be checked" || bad "passed in silence: $out"

# 6. a linked worktree: git hands the hook the worktree's GIT_DIR and index, which
#    `git -C sub` kept, so every pointer read as missing and nothing was checked
reset_index
$G worktree add -q "$TMP/wt" 2>/dev/null
cd "$TMP/wt" && $G submodule update -q --init 2>/dev/null
WT_GIT_DIR=$($G rev-parse --absolute-git-dir)
$G -C sub checkout -q "$A"; $G add sub; echo v > other.txt; $G add other.txt
out=$(GIT_DIR="$WT_GIT_DIR" GIT_INDEX_FILE="$WT_GIT_DIR/index" bash "$HOOK" 2>&1); st=$?
check "refuses a rewind in a linked worktree" 1 "$st"
printf '%s' "$out" | grep -q "direction unverified" \
    && bad "the worktree's GIT_DIR hid the submodule: $out" \
    || ok "reads the submodule's own objects from a worktree"
cd "$TMP/super" || exit 1

# --- source headers, backup files and the repo-local extension -------------
mkdir -p "$TMP/plain" && cd "$TMP/plain" && $G init -q .
echo seed > seed.txt && $G add seed.txt && $G commit -qm seed

LICENSE_BLOCK='/*
 * Copyright 2026 Async-IO.org
 *
 * Licensed under the Apache License, Version 2.0 (the "License"); you may not
 * use this file except in compliance with the License. You may obtain a copy of
 * the License at
 *
 * http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS, WITHOUT
 * WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. See the
 * License for the specific language governing permissions and limitations under
 * the License.
 */'
good_source() { # <path>
    mkdir -p "$(dirname "$1")"
    printf '%s\n// ABOUTME: What this file does.\n// ABOUTME: Why it exists.\nlet x = 1\n' "$LICENSE_BLOCK" > "$1"
}
fresh() { $G reset -q; $G clean -qfdx; }
run_hook() { OUT=$(bash "$HOOK" 2>&1); ST=$?; }

echo "pre-commit source headers"

fresh; good_source Sources/App/Main.swift; good_source runner/src/lib.rs; $G add -A
run_hook; check "accepts Swift and Rust files with the license block and ABOUTME" 0 "$ST"

fresh; printf '// SPDX-License-Identifier: MIT\n// ABOUTME: a\n// ABOUTME: b\nfn main() {}\n' > main.rs; $G add main.rs
run_hook; check "refuses a Rust file without the Async-IO license block" 1 "$ST"
printf '%s' "$OUT" | grep -q "Missing the Async-IO Apache 2.0 license block" && printf '%s' "$OUT" | grep -q "main.rs" \
    && ok "names the file and the block it lacks" || bad "license refusal unclear: $OUT"

fresh; printf '/*\n * Copyright 2026 Someone Else\n */\n// ABOUTME: a\n// ABOUTME: b\n' > Other.swift; $G add Other.swift
run_hook; check "refuses a license block naming another holder" 1 "$ST"

fresh; printf '%s\nimport Foundation\n' "$LICENSE_BLOCK" > NoAbout.swift; $G add NoAbout.swift
run_hook; check "refuses a Swift file without ABOUTME lines" 1 "$ST"
printf '%s' "$OUT" | grep -q "Missing the two ABOUTME lines" && printf '%s' "$OUT" | grep -q "NoAbout.swift" \
    && ok "names the file missing ABOUTME" || bad "ABOUTME refusal unclear: $OUT"

fresh; printf '%s\n// ABOUTME: only one line.\nfn main() {}\n' "$LICENSE_BLOCK" > one.rs; $G add one.rs
run_hook; check "refuses a single ABOUTME line" 1 "$ST"

fresh; printf '%s\n\n// ABOUTME: a\n// ABOUTME: b\n' "$LICENSE_BLOCK" > gap.rs; $G add gap.rs
run_hook; check "refuses ABOUTME lines not right after the block" 1 "$ST"

fresh; printf '// swift-tools-version:6.0\nimport PackageDescription\n' > Package.swift; $G add Package.swift
run_hook; check "exempts Package.swift" 0 "$ST"

fresh; printf 'print("no header")\n' > tool.py; printf 'echo hi\n' > run.sh; $G add tool.py run.sh
run_hook; check "leaves other file types alone" 0 "$ST"

fresh; good_source Kept.swift; $G add Kept.swift; $G commit -qm "kept"
$G rm -q Kept.swift
run_hook; check "a deleted source file is not judged" 0 "$ST"
$G reset -q --hard HEAD

echo "pre-commit backup files"
for name in notes.bak merge.orig scratch.tmp .file.swp old_config.toml config_old.toml list.old.txt; do
    fresh; echo x > "$name"; $G add -f "$name"
    run_hook; check "refuses $name" 1 "$ST"
done
printf '%s' "$OUT" | grep -q "looks like a backup" && ok "says why" || bad "backup refusal unclear: $OUT"
fresh; echo x > folder.txt; $G add folder.txt
run_hook; check "a name that only contains 'old' is fine" 0 "$ST"

echo "pre-commit repo-local extension"
fresh; echo x > a.txt; $G add a.txt
run_hook; check "no scripts/ci/pre-commit-local.sh: nothing extra runs" 0 "$ST"
printf '%s' "$OUT" | grep -q "pre-commit-local.sh" && bad "mentions a local hook that is absent: $OUT" || ok "and says nothing about it"

mkdir -p scripts/ci
printf '#!/bin/bash\npwd > "%s/local-ran"\ngit diff --cached --name-only > "%s/local-saw"\n' "$TMP" "$TMP" > scripts/ci/pre-commit-local.sh
$G add scripts/ci/pre-commit-local.sh
mkdir -p sub/dir && cd sub/dir || exit 1
run_hook
cd "$TMP/plain" || exit 1
check "a passing local hook lets the commit through" 0 "$ST"
printf '%s' "$OUT" | grep -q "Running scripts/ci/pre-commit-local.sh" && ok "and announces it" || bad "no announcement: $OUT"
[ "$(cat "$TMP/local-ran" 2>/dev/null)" = "$(pwd -P)" ] || [ "$(cat "$TMP/local-ran" 2>/dev/null)" = "$(pwd)" ] \
    && ok "it runs from the repository root" || bad "it ran in $(cat "$TMP/local-ran" 2>/dev/null)"
grep -qx a.txt "$TMP/local-saw" 2>/dev/null && ok "it sees the staged index" || bad "staged files not visible to it"

printf '#!/bin/bash\necho "swift build failed"\nexit 3\n' > scripts/ci/pre-commit-local.sh
run_hook; check "a failing local hook refuses the commit" 1 "$ST"
printf '%s' "$OUT" | grep -q "pre-commit-local.sh failed (exit 3)" && printf '%s' "$OUT" | grep -q "swift build failed" \
    && ok "with its exit status and its own output" || bad "failure unclear: $OUT"

printf '#!/bin/bash\nexit 0\n' > scripts/ci/pre-commit-local.sh
chmod 000 scripts/ci/pre-commit-local.sh
if [ -r scripts/ci/pre-commit-local.sh ]; then
    ok "unreadable local hook: skipped, this user reads any file"
else
    run_hook; check "an unreadable local hook refuses the commit" 1 "$ST"
fi
chmod 644 scripts/ci/pre-commit-local.sh

printf '#!/bin/bash\nexit 0\n' > scripts/ci/pre-commit-local.sh
printf '/*\n * Copyright 2026 Nobody\n */\n' > bad.rs; $G add bad.rs scripts/ci/pre-commit-local.sh
rm -f "$TMP/local-ran"
run_hook; check "the header checks still refuse when a local hook exists" 1 "$ST"
[ ! -e "$TMP/local-ran" ] && ok "and the local hook does not run after a refusal" || bad "local hook ran after a refusal"

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
