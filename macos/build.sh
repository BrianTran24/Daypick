#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export MACOSX_DEPLOYMENT_TARGET=14.0
out=dist/macos
app="$out/Daypick.app"
mkdir -p "$out"
work="$(mktemp -d "${TMPDIR:-/tmp}/daypick-build.XXXXXXXX")"
bundle="$work/Daypick.app/Contents"
resources="$bundle/Resources"
mkdir -p "$bundle/MacOS" "$resources"
node_modules/.bin/esbuild macos/Domain.js --bundle --format=iife --global-name=Domain --target=safari17 --outfile="$resources/Domain.js"
cp macos/Info.plist "$bundle/"
icons="$work/Daypick.iconset"
mkdir -p "$icons"
xcrun swift macos/Icon.swift "$icons"
iconutil -c icns "$icons" -o "$resources/Daypick.icns"
xcrun swiftc -parse-as-library -swift-version 5 -O -target "$(uname -m)-apple-macos14.0" macos/main.swift macos/Git.swift macos/Native/*.swift -o "$bundle/MacOS/Daypick"
codesign --force --sign - "$work/Daypick.app"
codesign --verify --strict "$work/Daypick.app"
if [[ -e "$app" ]]; then mv "$app" "$work/previous.app"; fi
mv "$work/Daypick.app" "$app"
ditto -c -k --keepParent "$app" "$out/Daypick-macOS.zip"
echo "Built $app"
