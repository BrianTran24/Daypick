#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
temp="$(mktemp -d "${TMPDIR:-/tmp}/daypick-tests.XXXXXX")"
git init --bare --quiet "$temp/remote.git"
xcrun swiftc -swift-version 5 -D DAYPICK_TEST macos/Core/*.swift macos/Native/Vault.swift macos/Git.swift tests/GitTests.swift -o "$temp/test"
"$temp/test" "$temp"
git --git-dir="$temp/remote.git" show daypick-sync:daypick.enc >"$temp/remote.enc"
cmp "$temp/B.enc" "$temp/remote.enc"
git --git-dir="$temp/remote.git" log --all --format="%an <%ae> · %s" --name-only
