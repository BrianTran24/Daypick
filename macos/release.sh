#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tag="${1:-}"
version="${tag#v}"
[[ "$version" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] || {
  echo '请指定正式版本，例如 npm run release:mac -- v0.3.0' >&2
  exit 1
}
DAYPICK_VERSION="$version" bash macos/build.sh
key="$(plutil -extract DaypickUpdatePublicKey raw macos/Info.plist)"
xcrun swift macos/SignUpdate.swift dist/macos/Daypick-macOS.zip "$key"
echo "请将 dist/macos 下的 Daypick-macOS.zip 和 Daypick-macOS.zip.sig 一同上传到 $tag 的 GitHub Release。"
