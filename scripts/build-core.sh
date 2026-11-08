#!/usr/bin/env bash
# Builds core/, the static library behind the app, plus the `sawt` CLI.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

for tool in cargo cmake; do
  if ! command -v "$tool" >/dev/null; then
    echo "error: building the speech engine needs $tool" >&2
    exit 1
  fi
done

# Keep the builder's home folder (and so their user name) out of the binary:
# Rust records source paths for panic messages, and ggml for failed asserts.
# Encoded, because RUSTFLAGS splits at spaces and these paths may contain one.
export CARGO_ENCODED_RUSTFLAGS="--remap-path-prefix=$HOME=~"$'\x1f'"--remap-path-prefix=$ROOT=sawt"
for flags in CFLAGS CXXFLAGS OBJCFLAGS OBJCXXFLAGS; do
  export "$flags=${!flags:-} -ffile-prefix-map=$HOME=~"
done
export MACOSX_DEPLOYMENT_TARGET=14.0

LIB="$ROOT/core/target/release/libsawt_core.a"
before="$(stat -f %m "$LIB" 2>/dev/null || echo none)"
cargo build --release --locked --manifest-path "$ROOT/core/Cargo.toml"

# SwiftPM does not track the library as an input, so it would keep linking
# the old one. Removing what links it makes the next swift build relink.
if [[ "$(stat -f %m "$LIB")" != "$before" ]]; then
  rm -rf "$ROOT"/.build/*/Sawt
fi
