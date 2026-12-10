#!/bin/bash
# Pinned official DuckDB C library. Kept out of git; bundled in the signed app.
set -euo pipefail
cd "$(dirname "$0")/.."
DIR="$PWD/.build/duckdb/v1.5.5"
ZIP="$PWD/.build/duckdb/libduckdb-osx-universal.zip"
SHA=7b5b8915cc382d0708636fe6385c0cdad5a61c9ff8ba2638b3e2141640783155
if [ ! -f "$DIR/libduckdb.dylib" ] || [ ! -f "$DIR/duckdb.h" ]; then
  mkdir -p "$DIR"
  if [ ! -f "$ZIP" ] || [ "$(shasum -a 256 "$ZIP" | awk '{print $1}')" != "$SHA" ]; then
    curl -fLsS --retry 2 --max-time 120 \
      https://github.com/duckdb/duckdb/releases/download/v1.5.5/libduckdb-osx-universal.zip -o "$ZIP"
  fi
  [ "$(shasum -a 256 "$ZIP" | awk '{print $1}')" = "$SHA" ] || { echo 'DuckDB checksum mismatch' >&2; exit 1; }
  unzip -joq -o "$ZIP" libduckdb.dylib duckdb.h -d "$DIR"
fi
cp DuckDB/module.modulemap "$DIR/module.modulemap"
printf '%s\n' "$DIR"
