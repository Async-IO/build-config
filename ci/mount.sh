#!/usr/bin/env bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Copyright (c) 2026 Async-IO.org
# ABOUTME: Where this build-config checkout sits: its own directory, and its path inside the consumer
# ABOUTME: Sourced, never executed; no script names the mount directory, each one asks here
#
# A consumer mounts Async-IO/build-config as a git submodule, at .asyncio by default.
# Nothing in this repository depends on that name: a script finds the checkout from
# its own location and the consumer from git, and reads the path between the two
# here. The caller sources this file through its own resolved location (a hook
# through its directory, a skill after following its .claude/skills link), so this
# file's directory is always the real ci/ of the checkout.

# The directory a consumer mounts build-config at unless it chose another. Used
# where no checkout can be asked: installing one, and naming one that is absent.
BUILD_CONFIG_DEFAULT_MOUNT=.asyncio

# This checkout's root, as a physical path.
BUILD_CONFIG_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# The checkout's path relative to a consumer's root ($1, default: the repository
# the caller stands in). A checkout outside that root (a test driving these scripts
# from a clone of build-config, a CI job) answers the default mount.
build_config_mount() {
    local root
    root=${1:-$(git rev-parse --show-toplevel 2>/dev/null)}
    root=$(cd "${root:-.}" 2>/dev/null && pwd -P)
    case "$BUILD_CONFIG_DIR" in
        "$root"/*) printf '%s\n' "${BUILD_CONFIG_DIR#"$root"/}" ;;
        *) printf '%s\n' "$BUILD_CONFIG_DEFAULT_MOUNT" ;;
    esac
}

# The mount as an extended regex matching exactly that path.
build_config_mount_regex() {
    build_config_mount "$@" | sed 's/[][\.*^$+?(){}|/]/\\&/g'
}
