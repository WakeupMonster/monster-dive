#!/bin/bash
# Builds MonsterDive.exe on a Mac (rustup with the x86_64-pc-windows-gnu target, brew install mingw-w64).
# On Windows: cargo build --release -p monster-dive
set -euo pipefail
cd "$(dirname "$0")"
T="$HOME/Library/Caches/monster-dive-win"
if [ -d "$T/rustup" ]; then
  export RUSTUP_HOME="$T/rustup" CARGO_HOME="$T/cargo" PATH="$T/cargo/bin:$PATH"
fi
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$T/target}"
cargo test -q -p dive-core
cargo build --release --target x86_64-pc-windows-gnu -p monster-dive
OUT=../build/windows/MonsterDive
rm -rf ../build/windows && mkdir -p "$OUT"
cp "$CARGO_TARGET_DIR/x86_64-pc-windows-gnu/release/MonsterDive.exe" START-HERE.txt "$OUT/"
cp ../LICENSE "$OUT/LICENSE.txt"
cp vendor/LICENSE-BUADive "$OUT/LICENSE-BUADive.txt"
(cd ../build/windows && zip -qr MonsterDive-Windows.zip MonsterDive)
ls -la ../build/windows/MonsterDive-Windows.zip
