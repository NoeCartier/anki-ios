#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Keep local backend changes reproducible without changing the upstream gitlink.
patch="$PWD/patches/anki-ios-sync.patch"
if ! git -C anki apply --reverse --check "$patch" 2>/dev/null; then
  git -C anki apply "$patch"
fi
