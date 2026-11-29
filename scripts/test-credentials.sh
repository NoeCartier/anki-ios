#!/usr/bin/env bash
# Build the credential lifecycle tests on Linux without the iOS SDK or Rust bridge.
set -euo pipefail
cd "$(dirname "$0")/.."
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
tests=App/Tests/SyncCredentialStoreTests.swift

{
  echo 'import XCTest'
  echo 'XCTMain([testCase(['
  sed -nE 's/^    func (test[[:alnum:]_]+)\(\).*/    ("\1", SyncCredentialStoreTests.\1),/p' "$tests"
  echo '])])'
} > "$stage/main.swift"

"${SWIFTC:-swiftc}" -swift-version 5 -module-cache-path "$stage/module-cache" App/Sources/Support/SyncCredentialStore.swift \
  "$tests" "$stage/main.swift" -o "$stage/credential-tests"
"$stage/credential-tests"
