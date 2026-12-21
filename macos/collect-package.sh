#!/bin/zsh -f
# Run inside package.sh's private build directory on the destination volume.
set -euo pipefail
mode="$1"
root="$2"
out="$3"
plist="$out/Daypick.app/Contents/Info.plist"
version="$(plutil -extract CFBundleShortVersionString raw "$plist")"
build="$(plutil -extract CFBundleVersion raw "$plist")"
if ! [[ "$version" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' && "$build" =~ '^[0-9]+(\.[0-9]+){0,2}$' ]]; then
  print -u2 "Invalid version or build number."
  exit 1
fi
name="Daypick-$version-build$build-universal"
archive=Daypick-macOS.zip
mkdir assets
cp "Daypick-$version-universal.pkg" "assets/$name.pkg"
cp "$out/$archive" "assets/$name.zip"
files=("$name.pkg" "$name.zip")
case "$mode" in
  release)
    folder=releases
    cp "assets/$name.zip" "assets/$archive"
    key="$(plutil -extract DaypickUpdatePublicKey raw macos/Info.plist)"
    xcrun swift macos/SignUpdate.swift "assets/$archive" "$key"
    cmp "assets/$name.zip" "assets/$archive"
    files+=("$archive" "$archive.sig")
    ;;
  local) folder=local ;;
  *) exit 1 ;;
esac
(
  cd assets
  shasum -a 256 "${files[@]}" > "$name.sha256"
  shasum -a 256 -c "$name.sha256"
)

# Publish the whole verified set at once. Preserve even repeated builds of the same version.
zmodload zsh/system
: >> "$root/.collect.lock"
zsystem flock "$root/.collect.lock"
parent="$root/$folder/v$version"
mkdir -p "$parent"
dest="$parent/build$build"
index=1
while [[ -e "$dest" || -L "$dest" ]]; do
  (( ++index ))
  dest="$parent/build$build-$index"
done
mv assets "$dest"
if [[ "$mode" == release ]]; then
  print "Release package verified. Upload all 5 files in the folder below to GitHub Release v$version."
else
  print "Local package complete: 3 files."
fi
print -r -- "$dest"
if [[ "${DAYPICK_REVEAL_PACKAGE:-0}" == 1 ]]; then
  open "$dest" || print -u2 "Open the folder above in Finder."
fi
