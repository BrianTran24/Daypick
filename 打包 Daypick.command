#!/bin/zsh -f
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
unset DAYPICK_VERSION
cd "${0:A:h}"

sdk="$(xcrun --sdk macosx --show-sdk-version 2>/dev/null || true)"
if [[ -z "$sdk" ]] || (( ${sdk%%.*} < 26 )); then
  print -u2 "请先安装并选用包含 macOS 26 或更新 SDK 的 Xcode。"
  exit 1
fi

out="$PWD/dist/macos/local"
mkdir -p "$out"
# A second double-click must not start a competing build.
zmodload zsh/system
: >> "$out/.package.lock"
if ! zsystem flock -t 0 "$out/.package.lock" 2>/dev/null; then
  print -u2 "Daypick 正在打包，请等待当前任务完成。"
  exit 1
fi

# Build a snapshot of the working files, separate from signed release assets.
work="$(mktemp -d "$out/.build.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT
trap 'print -u2 "打包失败，请查看上方错误信息。"' ZERR
cp -R macos Makefile "$work/"
version="$(plutil -extract CFBundleShortVersionString raw "$work/macos/Info.plist")"
build="$(plutil -extract CFBundleVersion raw "$work/macos/Info.plist")"
name="Daypick-$version-build$build-universal"
print "正在打包 Daypick $version（构建 $build）…"
print "正在编译 Apple 芯片和 Intel 版本，请保留终端窗口。"
(
  trap - ZERR
  cd "$work"
  mkdir tmp
  export TMPDIR="$work/tmp"
  make package
  cd dist/macos/installer
  for ext in pkg zip; do
    mv "Daypick-$version-universal.$ext" "$name.$ext"
  done
  shasum -a 256 "$name.pkg" "$name.zip" > "$name.sha256"
  shasum -a 256 -c "$name.sha256"
  mv "$name.zip" "$name.sha256" "$name.pkg" "$out/"
)

print "打包完成  $out/$name.pkg"
if [[ -t 1 ]]; then
  open -R "$out/$name.pkg" || print -u2 "请在访达中打开上面的路径。"
fi
