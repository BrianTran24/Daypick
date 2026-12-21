#!/bin/zsh -f
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
unset DAYPICK_VERSION
cd "${0:A:h}"

sdk="$(xcrun --sdk macosx --show-sdk-version 2>/dev/null || true)"
if [[ -z "$sdk" ]] || (( ${sdk%%.*} < 26 )); then
  print -u2 "Install Xcode with the macOS 26 SDK or newer and select it first."
  exit 1
fi

mkdir -p dist/macos
zmodload zsh/system
: >> dist/macos/.package.lock
if ! zsystem flock -t 0 dist/macos/.package.lock 2>/dev/null; then
  print -u2 "Daypick is already being packaged. Wait for the current task to finish."
  exit 1
fi

trap 'print -u2 "Packaging failed. See the error above."' ZERR
version="$(plutil -extract CFBundleShortVersionString raw macos/Info.plist)"
build="$(plutil -extract CFBundleVersion raw macos/Info.plist)"
print "Packaging Daypick $version (build $build). Keep this Terminal window open."
if [[ -t 1 ]]; then export DAYPICK_REVEAL_PACKAGE=1; fi
if [[ -f "$HOME/.config/daypick-release/ed25519.key" ]]; then
  print "The update package will be signed and verified with the release key on this Mac."
  bash macos/release.sh "$version"
else
  print "Release key not found. Building a local installer only, without the in-app update signature."
  make package
fi
