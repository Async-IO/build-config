#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Copyright (c) 2026 Async-IO.org
# ABOUTME: Install or update Async-IO/build-config in an Async-IO repository
# ABOUTME: Sets up submodule, hooks, and symlinks

set -e

REPO_ROOT=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
# The mount: where this script's own checkout sits when it runs from inside the
# repository, the default directory when it installs one.
# shellcheck source=ci/mount.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/ci/mount.sh"
MOUNT=$(build_config_mount "$REPO_ROOT")
BUILD_DIR="$REPO_ROOT/$MOUNT"
cd "$REPO_ROOT"

if [ -f "$BUILD_DIR/ci/bootstrap-repo.sh" ]; then
    echo "📦 Updating Async-IO/build-config..."
    git submodule update --remote "$MOUNT"
else
    echo "📦 Installing Async-IO/build-config..."
    git submodule add https://github.com/Async-IO/build-config "$MOUNT"
fi

# Hooks path, submodule auto-sync config, and shared skills all live in the
# bootstrap so there is one implementation of them, not two that drift.
bash "$BUILD_DIR/ci/bootstrap-repo.sh"

# Symlink configs
for cfg in clippy.toml rustfmt.toml; do
    if [ ! -L "$REPO_ROOT/$cfg" ]; then
        ln -sf "$MOUNT/cargo/$cfg" "$REPO_ROOT/$cfg"
        echo "✅ Symlinked $cfg → $MOUNT/cargo/$cfg"
    fi
done

# Check Cargo.toml lints
if [ -f "$REPO_ROOT/Cargo.toml" ]; then
    echo ""
    echo "📋 Run: $MOUNT/ci/lint-check.sh"
    echo "   to verify your [lints] match the baseline."
fi

echo ""
echo "✅ Async-IO/build-config installed at $MOUNT/"
echo "   Run: $MOUNT/validation/validate.sh to validate your project"
