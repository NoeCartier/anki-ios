#!/usr/bin/env bash
# Exercise generation and installation without requiring Rust or SwiftProtobuf.
set -euo pipefail
cd "$(dirname "$0")/.."
sandbox=$(mktemp -d "${TMPDIR:-/tmp}/anki-gen-swift-test.XXXXXX")
trap 'rm -rf "$sandbox"' EXIT
repo="$sandbox/repo with spaces"
bin="$sandbox/bin"
mkdir -p "$repo"/{scripts,anki/proto/anki,AnkiKit/Sources/AnkiKit,out} "$bin"
cp scripts/{gen-swift,rust-env}.sh rust-toolchain.toml "$repo/scripts/"
mv "$repo/scripts/rust-toolchain.toml" "$repo/"
touch "$repo/anki/proto/anki/"{backend,sync}.proto
printf 'descriptor fixture\n' > "$repo/out/anki_descriptors.bin"
export TEST_BIN="$bin" REAL_MV
REAL_MV=$(command -v mv)
export CARGO_HOME="$sandbox/cargo" PROTOC=protoc DESCRIPTORS_BIN="$repo/out/anki_descriptors.bin"
unset PROTOC_BINARY

cat > "$bin/rustup" <<'TOOL'
#!/usr/bin/env bash
printf '%s/%s\n' "$TEST_BIN" "${!#}"
TOOL
cat > "$bin/rustc" <<'TOOL'
#!/usr/bin/env bash
echo 'host: test-host'
TOOL
cat > "$bin/cargo" <<'TOOL'
#!/usr/bin/env bash
set -eu
if [[ $1 == --version ]]; then
  echo 'cargo fixture'
elif [[ $TEST_MODE == cargo-error ]]; then
  exit 2
elif [[ $TEST_MODE == empty-api ]]; then
  : > "${!#}"
else
  echo 'new typed API' > "${!#}"
fi
TOOL
cat > "$bin/protoc" <<'TOOL'
#!/usr/bin/env bash
set -eu
full_path=true
for arg; do
  case $arg in
    --swift_out=*) output=${arg#*=} ;;
    --swift_opt=FileNaming=FullPath) echo "explicit FileNaming=FullPath" ;;
  esac
done

[[ $TEST_MODE != protoc-error ]] || exit 2
[[ $TEST_MODE != flat ]] || full_path=false
for arg; do
  case $arg in
    anki/proto/*.proto)
      name=${arg#anki/proto/}
      if ! $full_path; then name=${name##*/}; fi
      [[ $TEST_MODE != missing || $name != anki/sync.proto ]] || continue
      target="$output/${name%.proto}.pb.swift"
      mkdir -p "${target%/*}"
      if [[ $TEST_MODE == empty && $name == anki/sync.proto ]]; then
        : > "$target"
      else
        printf 'generated from %s\n' "$arg" > "$target"
      fi
      ;;
  esac
done
if [[ $TEST_MODE == extra ]]; then
  echo 'unexpected Swift output' > "$output/anki/extra.pb.swift"
fi
TOOL
cat > "$bin/mv" <<'TOOL'
#!/usr/bin/env bash
set -eu
if [[ $TEST_MODE == install-error &&
      ${2:-} == */.gen-swift.*/AnkiBackend+Generated.swift ]]; then
  exit 2
fi
exec "$REAL_MV" "$@"
TOOL
cat > "$bin/uname" <<'TOOL'
#!/usr/bin/env bash
# The fixture has no Xcode SDK, even when run on macOS.
echo Linux
TOOL
touch "$bin/rustdoc" "$bin/protoc-gen-swift"
chmod +x "$bin"/*
export PATH="$bin:$PATH"

sources="$repo/AnkiKit/Sources/AnkiKit"
proto="$sources/Proto"
api="$sources/Generated/AnkiBackend+Generated.swift"
mkdir -p "$proto/anki" "${api%/*}"
printf 'old nested output\n' > "$proto/anki/backend.pb.swift"
printf 'obsolete nested output\n' > "$proto/anki/obsolete.pb.swift"
printf 'obsolete flat output\n' > "$proto/obsolete.pb.swift"
printf 'keep non-generated files\n' > "$proto/anki/README"
printf 'old typed API\n' > "$api"
cp -R "$sources" "$sandbox/original"

run_generator() {
  TEST_MODE=$1 "$BASH" "$repo/scripts/gen-swift.sh" > "$sandbox/generator.log" 2>&1
}

run_failure() {
  if run_generator "$1"; then
    echo "Expected generator failure for $1." >&2
    exit 1
  fi
  diff -r "$sandbox/original" "$sources"
  if [[ -n $(find "$repo/AnkiKit" -name '.gen-swift.*' -print) ]]; then
    echo "Staging files were left behind for $1." >&2
    exit 1
  fi
  echo "PASS $1 leaves existing sources intact"
}

for mode in missing empty extra flat empty-api protoc-error cargo-error install-error; do
  run_failure "$mode"
done
if ! run_generator success; then
  cat "$sandbox/generator.log" >&2
  exit 1
fi
[[ $(sed -n '/^explicit FileNaming=FullPath$/p' "$sandbox/generator.log") == 'explicit FileNaming=FullPath' ]]
[[ $(cat "$proto/anki/backend.pb.swift") == 'generated from anki/proto/anki/backend.proto' ]]
[[ $(cat "$proto/anki/sync.pb.swift") == 'generated from anki/proto/anki/sync.proto' ]]
[[ $(cat "$api") == 'new typed API' ]]
[[ ! -e "$proto/obsolete.pb.swift" && ! -e "$proto/anki/obsolete.pb.swift" ]]
[[ $(cat "$proto/anki/README") == 'keep non-generated files' ]]
echo 'PASS nested FullPath output installs and obsolete files are removed'
