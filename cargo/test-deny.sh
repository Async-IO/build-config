#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Copyright (c) 2026 Async-IO.org
# ABOUTME: Loads cargo/deny.toml with cargo-deny on a throwaway crate, so a key cargo-deny drops fails here
# ABOUTME: Offline: bans, licenses and sources run; cargo-deny reads the whole file, [advisories] included

set -u

CARGO_DIR=$(cd "$(dirname "$0")" && pwd)
CONFIG="$CARGO_DIR/deny.toml"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0

ok()  { PASS=$((PASS+1)); echo "  ✅ $1"; }
bad() { FAIL=$((FAIL+1)); echo "  ❌ $1"; }

# A missing cargo-deny is a failure, never a skip: a test that cannot run proves nothing.
if ! cargo deny --version >/dev/null 2>&1; then
    echo "❌ cargo-deny is not installed (cargo install cargo-deny --locked)"
    exit 1
fi
echo "cargo/deny.toml on $(cargo deny --version)"

crate() { # <dir> <license, or empty for none> — a dependency-free crate, so nothing is fetched
    mkdir -p "$TMP/$1/src"
    printf '[package]\nname = "deny-probe"\nversion = "0.1.0"\nedition = "2024"\npublish = false\n' > "$TMP/$1/Cargo.toml"
    [ -z "$2" ] || printf 'license = "%s"\n' "$2" >> "$TMP/$1/Cargo.toml"
    echo 'pub fn probe() {}' > "$TMP/$1/src/lib.rs"
}
deny() { # <dir> <config> — sets OUT and RC
    OUT=$(cd "$TMP/$1" && cargo deny --color never --offline check --config "$2" bans licenses sources 2>&1); RC=$?
}

crate mit MIT
deny mit "$CONFIG"
if [ "$RC" = 0 ]; then ok "the shared config loads and passes an MIT crate"; else bad "the shared config did not load or pass (exit $RC): $OUT"; fi
case "$OUT" in *"failed to deserialize config"*) bad "cargo-deny could not read the config" ;; *) ok "no key is refused" ;; esac

crate gpl GPL-3.0-only
deny gpl "$CONFIG"
if [ "$RC" != 0 ] && printf '%s' "$OUT" | grep -q 'licenses FAILED'; then ok "a license outside the allow list is denied"; else bad "a GPL crate passed (exit $RC): $OUT"; fi

crate bare ""
deny bare "$CONFIG"
if [ "$RC" != 0 ] && printf '%s' "$OUT" | grep -q 'licenses FAILED'; then ok "a crate with no license is denied"; else bad "an unlicensed crate passed (exit $RC): $OUT"; fi

# The offline run above is a real load test only while cargo-deny reads [advisories]
# on a run that checks none: a severity where it expects a scope must fail it.
sed 's/^unmaintained = .*/unmaintained = "warn"/' "$CONFIG" > "$TMP/removed-key.toml"
deny mit "$TMP/removed-key.toml"
if [ "$RC" != 0 ] && printf '%s' "$OUT" | grep -q 'failed to deserialize config'; then ok "a key cargo-deny refuses fails the load"; else bad "a refused [advisories] value went unnoticed (exit $RC): $OUT"; fi

echo "$PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
