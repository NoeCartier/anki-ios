#!/usr/bin/env bash
# Regenerate Swift sources from Anki's .proto files:
#  - AnkiKit/Sources/AnkiKit/Proto/*.pb.swift   (protoc-gen-swift: message types)
#  - AnkiKit/Sources/AnkiKit/Generated/AnkiBackend+Generated.swift
#      (tools/swift-codegen: one typed method per backend RPC)
# Requires out/anki_descriptors.bin, which any cargo build of the bridge writes.
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ ! -f out/anki_descriptors.bin ]]; then
  echo "*** Building bridge once to produce the descriptor set"
  cargo build -p anki_ios_bridge
fi

echo "*** Generating Swift protobuf types"
PROTO_OUT=AnkiKit/Sources/AnkiKit/Proto
rm -rf "$PROTO_OUT" && mkdir -p "$PROTO_OUT"
protoc --swift_out="$PROTO_OUT" --swift_opt=Visibility=Public \
  -I anki/proto anki/proto/anki/*.proto

echo "*** Generating typed backend API"
cargo run -q -p swift-codegen -- out/anki_descriptors.bin \
  AnkiKit/Sources/AnkiKit/Generated/AnkiBackend+Generated.swift
