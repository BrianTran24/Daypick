#!/bin/bash
set -euo pipefail
app="${1:?Missing app bundle}"
codesign --verify --deep --strict "$app"
scripts="$(find "$app/Contents" \( -iname '*.js' -o -iname '*.mjs' -o -iname '*.cjs' -o -iname 'node_modules' \) -print)"
if [[ -n "$scripts" ]]; then
  echo "Unexpected scripts in app bundle: $scripts" >&2
  exit 1
fi
for file in MacOS/Daypick Helpers/DaypickInstaller; do
  linked="$(xcrun otool -L "$app/Contents/$file")"
  if grep -E 'JavaScriptCore\.framework|libnode[.]|libv8[.]' <<< "$linked"; then
    echo "Unexpected script runtime in $file" >&2
    exit 1
  fi
done
