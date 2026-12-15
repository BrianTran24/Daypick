#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
DAYPICK_UNIVERSAL=1 bash macos/build.sh

out=dist/macos/installer
app="$out/Daypick.app"
work="$(mktemp -d "${TMPDIR:-/tmp}/daypick-package.XXXXXXXX")"
resources="$work/Resources"
version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
minimum="$(plutil -extract LSMinimumSystemVersion raw "$app/Contents/Info.plist")"
name="Daypick-$version-universal"
mkdir -p "$work/root" "$resources"
ditto "$app" "$work/root/Daypick.app"
pkgbuild --analyze --root "$work/root" "$work/components.plist"
plutil -replace 0.BundleIsRelocatable -bool NO "$work/components.plist"
plutil -replace 0.BundleOverwriteAction -string upgrade "$work/components.plist"
pkgbuild --root "$work/root" --component-plist "$work/components.plist" \
  --identifier app.daypick.desktop.pkg --install-location /Applications \
  --version "$version" "$work/Daypick.pkg"

cat > "$resources/Welcome.html" <<HTML
<!DOCTYPE html><html lang="zh-CN"><meta charset="UTF-8">
<style>body{font:14px -apple-system;line-height:1.6;color:CanvasText;color-scheme:light dark}h2{font-size:20px}</style>
<h2>安装 Daypick $version</h2>
<p>支持 macOS $minimum 及以上版本，适用于 Apple 芯片和 Intel Mac。</p>
<p>Daypick 会安装到当前用户的「应用程序」文件夹。安装完成后，按 ⌘ 空格，输入 Daypick 打开。</p>
<p>本地任务和备份可离线使用，无需安装 Node.js 或 Xcode。启用 GitHub 同步时，如果缺少系统 Git，应用会引导你安装 Apple 命令行工具。</p>
</html>
HTML

cat > "$work/Distribution.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
  <title>Daypick $version</title>
  <welcome file="Welcome.html" mime-type="text/html"/>
  <options customize="never" require-scripts="false" hostArchitectures="arm64,x86_64"/>
  <domains enable_anywhere="false" enable_currentUserHome="true" enable_localSystem="false"/>
  <volume-check><allowed-os-versions><os-version min="$minimum"/></allowed-os-versions></volume-check>
  <choices-outline><line choice="daypick"/></choices-outline>
  <choice id="daypick" visible="false"><pkg-ref id="app.daypick.desktop.pkg"/></choice>
  <pkg-ref id="app.daypick.desktop.pkg" version="$version" auth="none">#Daypick.pkg</pkg-ref>
  <pkg-ref id="app.daypick.desktop.pkg"><must-close><app id="app.daypick.desktop"/></must-close></pkg-ref>
</installer-gui-script>
XML
productbuild --distribution "$work/Distribution.xml" --package-path "$work" --resources "$resources" "$work/$name.pkg"

# Verify what will actually be installed, including the updater's second architecture.
pkgutil --expand-full "$work/$name.pkg" "$work/expanded"
payload="$work/expanded/Daypick.pkg/Payload/Daypick.app"
codesign --verify --deep --strict "$payload"
for executable in MacOS/Daypick Helpers/DaypickInstaller; do
  for arch in arm64 x86_64; do
    xcrun lipo -verify_arch "$arch" "$payload/Contents/$executable"
  done
  cmp "$app/Contents/$executable" "$payload/Contents/$executable"
done
cmp "$app/Contents/Resources/Domain.js" "$payload/Contents/Resources/Domain.js"
unzip -tq "$out/Daypick-macOS.zip"
mv "$work/$name.pkg" "$out/"
mv "$out/Daypick-macOS.zip" "$out/$name.zip"
(cd "$out" && shasum -a 256 "$name.pkg" "$name.zip" > "$name.sha256")
echo "Verified $out/$name.pkg and $out/$name.zip"
