#!/bin/bash
cd "$(dirname "$0")" || exit 1
echo "正在编译 Daypick（不会安装或启动）..."
if bash macos/build.sh --app-only "$PWD/dist/local-build"; then
  echo "编译成功：$PWD/dist/local-build/Daypick.app"
  open -R "$PWD/dist/local-build/Daypick.app"
else
  echo "编译失败，请??上方错误。"
  exit 1
fi
