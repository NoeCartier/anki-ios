#!/usr/bin/env bash
# Run the checks that don't need a Mac: the Rust bridge tests (full study,
# deck-options, browser and import/export flows through the C ABI) and the
# Swift code generator tests.
set -euo pipefail
cd "$(dirname "$0")/.."
git -C anki submodule update --init --depth 1 ftl/core-repo ftl/qt-repo
cargo test -p anki_ios_bridge -p swift-codegen
