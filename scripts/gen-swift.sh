#!/usr/bin/env bash
# Generate Swift protobuf messages and the typed backend API independently.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/rust-env.sh

setup_rust
setup_protoc
need protoc-gen-swift "Install the SwiftProtobuf protoc plugin (brew install swift-protobuf on macOS)."
if [[ $(uname -s) == Darwin ]]; then check_apple_sdk macosx; fi

export LC_ALL=C
PROTOS=(anki/proto/anki/*.proto)
if [[ ! -f "${PROTOS[0]}" ]]; then
  echo "error: Anki .proto files missing. Run git submodule update --init anki." >&2
  exit 1
fi
PROTO_OUT=AnkiKit/Sources/AnkiKit/Proto
API_OUT=AnkiKit/Sources/AnkiKit/Generated/AnkiBackend+Generated.swift
# Stage on the same filesystem as the sources so installation uses renames.
STAGE=$(mktemp -d "$PWD/AnkiKit/.gen-swift.XXXXXX")
api_install_started=false
proto_install_started=false

cleanup() {
  local status=$?
  local restored=true
  trap '' HUP INT TERM
  if [[ "$status" -ne 0 ]]; then
    if $api_install_started; then
      if [[ -f "$STAGE/previous-api.swift" ]]; then
        mv -f "$STAGE/previous-api.swift" "$API_OUT" || restored=false
      else
        rm -f "$API_OUT" || restored=false
      fi
    fi
    if [[ -d "$STAGE/previous-proto" ]]; then
      if [[ -e "$PROTO_OUT" ]]; then
        mv "$PROTO_OUT" "$STAGE/uninstalled-proto" || restored=false
      fi
      if [[ ! -e "$PROTO_OUT" ]]; then
        mv "$STAGE/previous-proto" "$PROTO_OUT" || restored=false
      fi
    elif $proto_install_started && [[ ! -d "$STAGE/next-proto" ]]; then
      mv "$PROTO_OUT" "$STAGE/uninstalled-proto" || restored=false
    fi
  fi
  if $restored; then
    rm -rf "$STAGE"
  else
    echo "error: Swift source rollback failed. Recovery files are in $STAGE." >&2
  fi
  return "$status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

DESCRIPTORS=${DESCRIPTORS_BIN:-"$PWD/out/anki_descriptors.bin"}
if [[ ! -s "$DESCRIPTORS" ]]; then
  # Match prost-build's descriptor flags and Anki's sorted proto paths.
  # This also supports a clean checkout without a compiled bridge.
  DESCRIPTORS="$STAGE/anki_descriptors.bin"
  "$PROTOC" --descriptor_set_out="$DESCRIPTORS" --include_imports --include_source_info \
    -I anki/proto "${PROTOS[@]}"
fi

MESSAGES="$STAGE/messages"
mkdir "$MESSAGES"
echo "*** Generating Swift protobuf types"
"$PROTOC" --swift_out="$MESSAGES" --swift_opt=Visibility=Public --swift_opt=FileNaming=FullPath \
  -I anki/proto "${PROTOS[@]}"

echo "*** Generating typed backend API (dev, $RUST_HOST)"
"$RUST_CARGO" run --locked --profile dev -p swift-codegen \
  --target "$RUST_HOST" --target-dir "$PWD/target/swift-codegen" -- \
  "$DESCRIPTORS" "$STAGE/AnkiBackend+Generated.swift"

require_output() {
  if [[ ! -f "$1" || ! -s "$1" || -L "$1" ]]; then
    echo "error: Swift generation produced incomplete output: missing or empty $1." >&2
    exit 1
  fi
}

for proto in "${PROTOS[@]}"; do
  relative=${proto#anki/proto/}
  require_output "$MESSAGES/${relative%.proto}.pb.swift"
done
require_output "$STAGE/AnkiBackend+Generated.swift"
if [[ $(find "$MESSAGES" -name '*.pb.swift' -print | wc -l) -ne ${#PROTOS[@]} ]]; then
  echo "error: Swift generation produced unexpected protobuf files." >&2
  exit 1
fi

# Preserve non-generated files and keep unchanged sources' modification times.
if [[ -L "$PROTO_OUT" || -L "$PROTO_OUT/anki" || -L "$API_OUT" ||
      ( -e "$PROTO_OUT" && ! -d "$PROTO_OUT" ) ||
      ( -e "$PROTO_OUT/anki" && ! -d "$PROTO_OUT/anki" ) ||
      ( -e "$API_OUT" && ! -f "$API_OUT" ) ]]; then
  echo "error: Unexpected Swift source destination type." >&2
  exit 1
fi

NEXT_PROTO="$STAGE/next-proto"
mkdir "$NEXT_PROTO"
if [[ -d "$PROTO_OUT" ]]; then
  cp -pR "$PROTO_OUT/." "$NEXT_PROTO/"
fi
mkdir -p "$NEXT_PROTO/anki" "${API_OUT%/*}"
rm -f "$NEXT_PROTO"/*.pb.swift
for old in "$NEXT_PROTO/anki/"*.pb.swift; do
  if [[ ( -f "$old" || -L "$old" ) && ! -f "$MESSAGES/anki/${old##*/}" ]]; then
    rm -f "$old"
  fi
done
for generated in "$MESSAGES/anki/"*.pb.swift; do
  dest="$NEXT_PROTO/anki/${generated##*/}"
  if [[ -L "$dest" ]]; then
    rm -f "$dest"
  fi
  if [[ -e "$dest" && ! -f "$dest" ]]; then
    echo "error: Unexpected Swift source destination type: $dest." >&2
    exit 1
  fi
  if ! cmp -s "$generated" "$dest"; then
    mv -f "$generated" "$dest"
  fi
done

if ! cmp -s "$STAGE/AnkiBackend+Generated.swift" "$API_OUT" && [[ -f "$API_OUT" ]]; then
  cp -p "$API_OUT" "$STAGE/previous-api.swift"
fi
if [[ -d "$PROTO_OUT" ]]; then
  mv "$PROTO_OUT" "$STAGE/previous-proto"
fi
proto_install_started=true
mv "$NEXT_PROTO" "$PROTO_OUT"
if ! cmp -s "$STAGE/AnkiBackend+Generated.swift" "$API_OUT"; then
  api_install_started=true
  mv -f "$STAGE/AnkiBackend+Generated.swift" "$API_OUT"
fi
