#!/bin/bash
cd "$(dirname "$0")" || exit 1
echo "Building Daypick (it will not be installed or launched)..."
if bash macos/build.sh --app-only "$PWD/dist/local-build"; then
  echo "Build succeeded: $PWD/dist/local-build/Daypick.app"
  open -R "$PWD/dist/local-build/Daypick.app"
else
  echo "Build failed. See the error above."
  exit 1
fi
