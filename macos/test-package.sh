#!/bin/bash
# Exercise collection and signing without building an app or accessing the release key.
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/daypick-assets.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/home" "$work/macos" "$work/out/Daypick.app/Contents" "$work/release files"
cp macos/{Info.plist,SignUpdate.swift,collect-package.sh} "$work/macos/"
cd "$work"
export HOME="$work/home" CFFIXED_USER_HOME="$work/home"
unset DAYPICK_REVEAL_PACKAGE
swift_home="$(xcrun swift -e 'import Foundation; print(FileManager.default.homeDirectoryForCurrentUser.path)')"
[[ "$swift_home" -ef "$HOME" ]] || { echo "The test home directory is not isolated" >&2; exit 1; }
key="$(xcrun swift macos/SignUpdate.swift init)"
plutil -replace DaypickUpdatePublicKey -string "$key" macos/Info.plist
plist=out/Daypick.app/Contents/Info.plist
cp macos/Info.plist "$plist"
plutil -replace CFBundleShortVersionString -string 1.2.3 "$plist"
plutil -replace CFBundleVersion -string 7 "$plist"
printf 'installer' > Daypick-1.2.3-universal.pkg
printf 'archive' > out/Daypick-macOS.zip
root="$PWD/release files"
collect() { /bin/zsh -f macos/collect-package.sh "$1" "$root" out; }
check_assets() {
  (
    cd "$1"
    name=Daypick-1.2.3-build7-universal
    test "$(find . -type f | wc -l)" -eq "$2"
    test -s "$name.pkg"
    test -s "$name.zip"
    test "$(wc -l < "$name.sha256")" -eq "$(($2 - 1))"
    shasum -a 256 -c "$name.sha256"
  )
}
collect local
check_assets "$root/local/v1.2.3/build7" 3
collect release
folder="$root/releases/v1.2.3"
check_assets "$folder/build7" 5
cmp out/Daypick-macOS.zip "$folder/build7/Daypick-macOS.zip"
cmp "$folder/build7/Daypick-1.2.3-build7-universal.zip" "$folder/build7/Daypick-macOS.zip"
test "$(wc -c < "$folder/build7/Daypick-macOS.zip.sig")" -eq 64
printf 'rebuilt' > out/Daypick-macOS.zip
collect release
check_assets "$folder/build7" 5
check_assets "$folder/build7-2" 5
cmp out/Daypick-macOS.zip "$folder/build7-2/Daypick-macOS.zip"
plutil -replace DaypickUpdatePublicKey -string mismatch macos/Info.plist
if collect release; then echo "Wrongly accepted a mismatched key" >&2; exit 1; fi
test ! -e "$folder/build7-3"
echo "Package folder, checksum manifest, repeat build and signing-failure protection passed"
