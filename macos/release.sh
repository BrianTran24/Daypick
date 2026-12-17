#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tag="${1:-}"
version="${tag#v}"
[[ "$version" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] || {
  echo '请指定正式版本，例如 bash macos/release.sh v0.3.0' >&2
  exit 1
}
DAYPICK_VERSION="$version" bash macos/package.sh release
