#!/bin/sh
# Compiles the programs with different versions and shapes of debug information.
#
#   build.sh OUTPUT_DIR
#
# Needs rustc with the wasm32-wasip1 target, and a clang and wasm-ld that support
# wasm32 (CLANG, to use another one than on PATH).
set -eu
programs=$(cd "$(dirname "$0")/programs" && pwd)
mkdir -p "$1"
cd "$1"
rust() { rustc --target wasm32-wasip1 "--remap-path-prefix=$programs=/src" "$programs/shapes.rs" "$@"; }
cxx() {
  output=$1
  shift
  # Not linked by clang, which might run wasm-opt on the result.
  "${CLANG:-clang}" --target=wasm32 -c -ffunction-sections "-ffile-prefix-map=$programs=/src" -fdebug-compilation-dir=/src "$programs/shapes.cc" -o "$output.o" "$@"
  wasm-ld --no-entry "$output.o" -o "$output"
  rm "$output.o"
}
rust -g -o rust-debug.wasm
rust -g -O -o rust-release.wasm
rust -C debuginfo=1 -O -o rust-lines.wasm
for version in 4 5; do
  cxx cxx-dwarf$version-debug.wasm -g -gdwarf-$version -O0
  cxx cxx-dwarf$version-release.wasm -g -gdwarf-$version -O2
  cxx cxx-dwarf$version-lines.wasm -gline-tables-only -gdwarf-$version -O2
done
