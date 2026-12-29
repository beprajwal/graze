#!/bin/sh
set -eu
cd "$(dirname "$0")"
mkdir -p .build
if [ "$(uname)" = Darwin ]; then export MACOSX_DEPLOYMENT_TARGET=15.0; fi
rev=d98aed3660ef1e9660ec6e359192bd2ab78bd78c
if [ ! -f .build/sql.so ]; then
  test -f .build/sql.tar.gz || curl -fsSL "https://codeload.github.com/derekstride/tree-sitter-sql/tar.gz/$rev" -o .build/sql.tar.gz
  echo "238024352a70c5e25c032871ed2b850553ee09cde74ebcfef0d776affe2765f3  .build/sql.tar.gz" | shasum -a 256 -c -
  tar -xf .build/sql.tar.gz -C .build
  dir=.build/tree-sitter-sql-$rev
  cc -O2 -shared -fPIC -I"$dir/src" "$dir/src/parser.c" "$dir/src/scanner.c" -o .build/sql.so
  cp "$dir/queries/highlights.scm" .build/highlights.scm
fi
export PATH="$PWD/.blood/bin:$PATH"
export BLOOD_CACHE_DIR="${BLOOD_CACHE_DIR:-${TMPDIR:-/tmp}/blood-cache-$(id -u)}"
cd native
blood build -o ../.build/Graze
