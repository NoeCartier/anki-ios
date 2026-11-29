#!/usr/bin/env bash
# Run the checks that don't need a Mac: the Rust bridge tests (full study,
# deck-options, browser and import/export flows through the C ABI) and the
# Swift code generator tests.
set -euo pipefail
cd "$(dirname "$0")/.."
bash scripts/test-gen-swift.sh
source scripts/rust-env.sh
setup_rust
setup_protoc
SUBMODULE_STATUS=$(git -C anki submodule status ftl/core-repo ftl/qt-repo)
if grep -q '^[-+U]' <<< "$SUBMODULE_STATUS"; then
  git -C anki submodule update --init --depth 1 ftl/core-repo ftl/qt-repo
fi
bash scripts/apply-anki-patches.sh
"$RUST_CARGO" test --locked -p anki_ios_bridge -p swift-codegen
