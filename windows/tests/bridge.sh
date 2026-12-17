#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/daypick-interop.XXXXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
export HOME="$scratch" CFFIXED_USER_HOME="$scratch" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
fixtures=()
if [[ -f tests/LegacySyncFixtures.swift ]]; then fixtures+=(tests/LegacySyncFixtures.swift); fi
xcrun swiftc -swift-version 5 -D DAYPICK_TEST macos/Core/*.swift macos/WorkspaceStorage.swift macos/Git.swift \
  macos/Updates/Version.swift macos/Updates/GitHubUpdate.swift macos/Native/{Store,RepositorySync,StorySync,RepositoryPeople,InvitationInbox,Vault}.swift \
  ${fixtures[@]+"${fixtures[@]}"} windows/tests/MacBridge.swift -o "$scratch/bridge"
DAYPICK_TEST_BRIDGE="$scratch/bridge" node --test windows/tests/sync.test.cjs windows/tests/ui.test.cjs
