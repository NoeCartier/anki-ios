#!/usr/bin/env bash
# Build everything the Xcode project needs (run on macOS with Xcode installed):
#   1. Anki's Rust core + C bridge for iOS device, iOS simulator and macOS
#   2. AnkiBridge.xcframework consumed by the AnkiKit Swift package
#   3. Swift protobuf message types and the typed backend API
#   4. App/AnkiIOS.xcodeproj (via XcodeGen)
#
# Prerequisites:  rustup, Xcode, and `brew install protobuf swift-protobuf xcodegen`
# Usage:          scripts/build-ios.sh [--debug]
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD

PROFILE=release
CARGO_FLAGS=(--release)
if [[ "${1:-}" == "--debug" ]]; then PROFILE=debug; CARGO_FLAGS=(); fi

need() { command -v "$1" >/dev/null || { echo "error: '$1' not found. $2" >&2; exit 1; }; }
need cargo "Install Rust from https://rustup.rs"
need protoc "brew install protobuf"
need protoc-gen-swift "brew install swift-protobuf"
need xcodebuild "Install Xcode"
need xcodegen "brew install xcodegen"

git submodule update --init anki
git -C anki submodule update --init --depth 1 ftl/core-repo ftl/qt-repo

export PROTOC=${PROTOC:-$(command -v protoc)}
export IPHONEOS_DEPLOYMENT_TARGET=17.0
export MACOSX_DEPLOYMENT_TARGET=14.0

TARGETS=(aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios aarch64-apple-darwin x86_64-apple-darwin)
rustup target add "${TARGETS[@]}"

echo "*** Building Rust bridge ($PROFILE)"
for t in "${TARGETS[@]}"; do
  cargo build -p anki_ios_bridge "${CARGO_FLAGS[@]}" --target "$t"
done

lib() { echo "target/$1/$PROFILE/libanki_ios_bridge.a"; }
OUT=out/xcframework
rm -rf "$OUT" && mkdir -p "$OUT"/{ios-sim,macos,headers}
lipo -create "$(lib aarch64-apple-ios-sim)" "$(lib x86_64-apple-ios)" -output "$OUT/ios-sim/libanki_ios_bridge.a"
lipo -create "$(lib aarch64-apple-darwin)" "$(lib x86_64-apple-darwin)" -output "$OUT/macos/libanki_ios_bridge.a"

cp rslib-bridge/include/AnkiBridge.h "$OUT/headers/"
# SwiftPM links the .a from the xcframework itself, so no `link` directive.
cat > "$OUT/headers/module.modulemap" <<'MAP'
module AnkiBridgeC {
    header "AnkiBridge.h"
    export *
}
MAP

XCF=AnkiKit/Frameworks/AnkiBridge.xcframework
rm -rf "$XCF"
xcodebuild -create-xcframework \
  -library "$(lib aarch64-apple-ios)" -headers "$OUT/headers" \
  -library "$OUT/ios-sim/libanki_ios_bridge.a" -headers "$OUT/headers" \
  -library "$OUT/macos/libanki_ios_bridge.a" -headers "$OUT/headers" \
  -output "$XCF"

"$ROOT/scripts/gen-swift.sh"

echo "*** Generating Xcode project"
(cd App && xcodegen generate)

echo
echo "Done. Open App/AnkiIOS.xcodeproj, or run the AnkiKit tests with:"
echo "  (cd AnkiKit && swift test)"
