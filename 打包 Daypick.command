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

mkdir -p dist/macos
zmodload zsh/system
: >> dist/macos/.package.lock
if ! zsystem flock -t 0 dist/macos/.package.lock 2>/dev/null; then
  print -u2 "Daypick 正在打包，请等待当前任务完成。"
  exit 1
fi

trap 'print -u2 "打包失败，请查看上方错误信息。"' ZERR
version="$(plutil -extract CFBundleShortVersionString raw macos/Info.plist)"
build="$(plutil -extract CFBundleVersion raw macos/Info.plist)"
print "正在打包 Daypick $version（构建 $build），请保留终端窗口。"
if [[ -t 1 ]]; then export DAYPICK_REVEAL_PACKAGE=1; fi
if [[ -f "$HOME/.config/daypick-release/ed25519.key" ]]; then
  print "将使用本机发布密钥签名并验证更新包。"
  bash macos/release.sh "$version"
else
  print "未找到发布密钥，仅生成本地安装包，不含应用内更新签名。"
  make package
fi
