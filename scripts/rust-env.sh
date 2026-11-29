# Shared setup for scripts running from the workspace root.
need() {
  command -v "$1" >/dev/null || { echo "error: '$1' not found. $2" >&2; exit 1; }
}

setup_rust() {
  if [[ -x "${CARGO_HOME:-$HOME/.cargo}/bin/rustup" ]]; then
    export PATH="${CARGO_HOME:-$HOME/.cargo}/bin:$PATH"
  fi
  need rustup "Install Rust from https://rustup.rs"
  RUST_TOOLCHAIN=$(sed -n 's/^channel = "\([^"]*\)".*/\1/p' rust-toolchain.toml)
  if ! RUSTC=$(rustup which --toolchain "$RUST_TOOLCHAIN" rustc) ||
     ! RUSTDOC=$(rustup which --toolchain "$RUST_TOOLCHAIN" rustdoc) ||
     ! RUST_CARGO=$(rustup which --toolchain "$RUST_TOOLCHAIN" cargo); then
    echo "error: Run rustup toolchain install $RUST_TOOLCHAIN --profile minimal" >&2
    exit 1
  fi
  export RUSTC RUSTDOC RUSTUP_TOOLCHAIN="$RUST_TOOLCHAIN"
  export PATH="$(dirname "$RUSTC"):$PATH"
  local version
  version=$("$RUSTC" -vV)
  RUST_HOST=$(sed -n 's/^host: //p' <<< "$version")
  echo "$version"
  "$RUST_CARGO" --version
}

setup_protoc() {
  PROTOC=${PROTOC_BINARY:-${PROTOC:-protoc}}
  need "$PROTOC" "Install protobuf (brew install protobuf on macOS)."
  # Cargo build scripts run from the crate directory, so use an absolute path.
  PROTOC=$(command -v "$PROTOC")
  [[ "$PROTOC" = /* ]] || PROTOC="$PWD/$PROTOC"
  export PROTOC
  if [[ -n "${PROTOC_BINARY:-}" ]]; then export PROTOC_BINARY="$PROTOC"; fi
}

check_apple_sdk() {
  xcrun --sdk "$1" --show-sdk-path >/dev/null || {
    echo "error: Xcode SDK '$1' unavailable. Select a full Xcode installation." >&2
    exit 1
  }
}
