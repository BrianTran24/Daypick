#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
target="$HOME/Applications/Daypick.app"
mkdir -p "$HOME/Applications"
stage="$(mktemp -d "$HOME/Applications/.daypick-install.XXXXXXXX")"
candidate="$stage/Daypick.app"
trap 'rm -rf -- "$stage"' EXIT

if [[ $# == 0 ]]; then
  bash macos/build.sh --app-only "$stage"
else
  ditto "$1" "$candidate"
fi
bash macos/verify-native.sh "$candidate"
for app in "$candidate" "$target"; do
  if [[ -L "$app" ]] || { [[ -e "$app" ]] && [[ "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" != app.daypick.desktop ]]; }; then
    echo "Unable to confirm the Daypick app path $app" >&2
    exit 1
  fi
done

# Swap whole bundles on the same volume. A running process can keep using its original executable.
swap_apps() {
  xcrun swift -e 'import Darwin
    let args = CommandLine.arguments
    if renamex_np(args[1], args[2], UInt32(RENAME_SWAP)) != 0 { perror("Daypick"); exit(1) }' "$candidate" "$target"
}
if [[ ! -e "$target" ]]; then
  mv "$candidate" "$target"
elif ! diff -qr "$candidate" "$target" >/dev/null; then
  swap_apps
fi
if ! bash macos/verify-native.sh "$target"; then
  if [[ -e "$candidate" ]]; then
    trap - EXIT
    swap_apps || { echo "The original app was kept at $stage" >&2; exit 1; }
  fi
  exit 1
fi
echo "Installation confirmed: $target"
