#!/usr/bin/env bash
# Build the Rust bridge and generate the Swift sources and Xcode project.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
source scripts/rust-env.sh

PROFILE=release
CARGO_PROFILE=release
RESUME=false
for arg in "$@"; do
  case "$arg" in
    --debug) PROFILE=debug; CARGO_PROFILE=dev ;;
    --resume) RESUME=true ;;
    -h|--help) echo "Usage: scripts/build-ios.sh [--debug] [--resume]"; exit 0 ;;
    *) echo "error: unknown option '$arg'" >&2; exit 2 ;;
  esac
done

[[ $(uname -s) == Darwin ]] || { echo "error: build-ios.sh requires macOS and Xcode." >&2; exit 1; }
setup_rust
setup_protoc
need protoc-gen-swift "brew install swift-protobuf"
need xcodebuild "Install Xcode"
need xcodegen "brew install xcodegen"
need python3 "Install Python 3"
check_apple_sdk macosx
XCF="$ROOT/AnkiKit/Frameworks/AnkiBridge.xcframework"
export DESCRIPTORS_BIN="$ROOT/out/anki_descriptors.bin"
export MACOSX_DEPLOYMENT_TARGET=14.0

if $RESUME; then
  if [[ ! -s "$XCF/Info.plist" || ! -s "$DESCRIPTORS_BIN" ]]; then
    echo "error: --resume requires an existing XCFramework and $DESCRIPTORS_BIN." >&2
    exit 1
  fi
  echo "*** Resuming Swift generation with the existing XCFramework"
else
  check_apple_sdk iphoneos
  check_apple_sdk iphonesimulator
  export IPHONEOS_DEPLOYMENT_TARGET=17.0

  TARGETS=(aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios aarch64-apple-darwin x86_64-apple-darwin)
  rustup target add --toolchain "$RUST_TOOLCHAIN" "${TARGETS[@]}"

  git submodule update --init anki
  git -C anki submodule update --init --depth 1 ftl/core-repo ftl/qt-repo

  bash scripts/apply-anki-patches.sh
  TARGET_DIR=${CARGO_TARGET_DIR:-${CARGO_BUILD_TARGET_DIR:-"$ROOT/target"}}
  for t in "${TARGETS[@]}"; do
    echo "*** Building Rust bridge ($PROFILE, $t)"
    "$RUST_CARGO" build --locked -p anki_ios_bridge --profile "$CARGO_PROFILE" \
      --target "$t" --target-dir "$TARGET_DIR"
  done

  lib() { echo "$TARGET_DIR/$1/$PROFILE/libanki_ios_bridge.a"; }

  # Cargo checks source inputs. Hash its resulting archives and packaging
  # inputs so a fresh Cargo build can reuse an already packaged framework.
  mkdir -p "$(dirname "$XCF")"
  STAGE=$(mktemp -d "$(dirname "$XCF")/.anki-bridge.XXXXXX")
  cleanup_framework_stage() {
    if [[ -e "$STAGE/previous" && ! -e "$XCF" ]]; then
      mv "$STAGE/previous" "$XCF" || {
        echo "error: previous XCFramework is at $STAGE/previous" >&2
        return 1
      }
    fi
    rm -rf "$STAGE"
  }
  trap cleanup_framework_stage EXIT
  {
    xcodebuild -version
    shasum -a 256 scripts/build-ios.sh patches/anki-ios-sync.patch \
      rslib-bridge/src/lib.rs rslib-bridge/include/AnkiBridge.h
    for t in "${TARGETS[@]}"; do shasum -a 256 "$(lib "$t")" || exit 1; done
  } > "$STAGE/inputs"

  if [[ -s "$XCF/Info.plist" ]] && cmp -s "$STAGE/inputs" "$XCF/.build-inputs"; then
    echo "*** Reusing AnkiBridge.xcframework"
  else
    mkdir -p "$STAGE"/{ios-sim,macos,headers}
    xcrun lipo -create "$(lib aarch64-apple-ios-sim)" "$(lib x86_64-apple-ios)" -output "$STAGE/ios-sim/libanki_ios_bridge.a"
    xcrun lipo -create "$(lib aarch64-apple-darwin)" "$(lib x86_64-apple-darwin)" -output "$STAGE/macos/libanki_ios_bridge.a"
    cp rslib-bridge/include/AnkiBridge.h "$STAGE/headers/"
    # SwiftPM links the archive from the XCFramework itself.
    cat > "$STAGE/headers/module.modulemap" <<'MAP'
module AnkiBridgeC {
    header "AnkiBridge.h"
    export *
}
MAP
    xcodebuild -create-xcframework \
      -library "$(lib aarch64-apple-ios)" -headers "$STAGE/headers" \
      -library "$STAGE/ios-sim/libanki_ios_bridge.a" -headers "$STAGE/headers" \
      -library "$STAGE/macos/libanki_ios_bridge.a" -headers "$STAGE/headers" \
      -output "$STAGE/AnkiBridge.xcframework"
    cp "$STAGE/inputs" "$STAGE/AnkiBridge.xcframework/.build-inputs"
    if [[ -e "$XCF" ]]; then mv "$XCF" "$STAGE/previous"; fi
    mv "$STAGE/AnkiBridge.xcframework" "$XCF"
  fi
fi

"$ROOT/scripts/gen-swift.sh"

echo "*** Generating Xcode project"
python3 "$ROOT/scripts/generate-ios-project.py"

echo "Done. Open App/AnkiIOS.xcodeproj or run (cd AnkiKit && swift test)."
