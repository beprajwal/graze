#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
version=${GRAZE_VERSION:-$(./graze --version | cut -d ' ' -f 2)}
case "$version" in *[!0-9.]*) echo 'Invalid version' >&2; exit 1;; esac
if ! printf '%s' "$version" | grep -Eq '^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'; then
  echo "Expected a numeric release version (x.y.z). Set GRAZE_VERSION for a shallow checkout." >&2
  exit 1
fi
case "$(uname -s)-$(uname -m)" in
  Darwin-arm64)
    platform=macos-arm64
    checksum=79143d3b408f7034f90b7cf59af2276de09ef8a4c2f1a28e4c99581b249d3107
    ;;
  Linux-x86_64)
    platform=linux-x86_64
    checksum=b2f91117be5b5ea39edd7297156dc2a4a8df4add6c95a90809a8df19e7ab6f52
    ;;
  *) echo "Unsupported package architecture" >&2; exit 1;;
esac
mkdir -p .build/vendor .build/dist
stage=$(mktemp -d "$PWD/.build/stage.XXXXXX")
nv=nvim-$platform
archive=.build/vendor/$nv.tar.gz
test -f "$archive" || curl --retry 3 -fsSL "https://github.com/neovim/neovim/releases/download/v0.11.5/$nv.tar.gz" -o "$archive"
echo "$checksum  $archive" | shasum -a 256 -c -
tar -xzf "$archive" -C "$stage" "$nv/bin/nvim" "$nv/share/nvim/runtime/lua" "$nv/share/nvim/runtime/doc/uganda.txt"
folder=graze
if [ "$platform" = macos-arm64 ]; then
  folder=Graze.app
  app=$stage/$folder/Contents
  dir=$app/Resources
  mkdir -p "$app/MacOS" "$dir/.build" .build/Graze.iconset
  sed "s/@VERSION@/$version/g" scripts/Info.plist > "$app/Info.plist"
  plutil -lint "$app/Info.plist"
  cp .build/Graze "$app/MacOS/"
  ln -s ../../MacOS/Graze "$dir/.build/Graze"
  swift -module-cache-path "$PWD/.build/modules" scripts/icon.swift .build/Graze.iconset
  iconutil -c icns .build/Graze.iconset -o "$dir/Graze.icns"
else
  dir=$stage/$folder
  mkdir -p "$dir/.build"
  cp .build/Graze "$dir/.build/"
  strip "$dir/.build/Graze"
  patchelf --set-rpath '$ORIGIN' "$dir/.build/Graze"
fi
printf '%s\n' "$version" > "$dir/VERSION"
cp -R "$stage/$nv/bin" lib assets skills graze BLOOD-LICENSE.txt "$dir/"
# Only the API helpers used by the controller and Tree-sitter ship. No TUI
# plugins, language servers, help index, translations or unrelated parsers.
runtime=share/nvim/runtime
mkdir -p "$dir/$runtime/lua/vim"
cp "$stage/$nv/$runtime/doc/uganda.txt" "$dir/assets/VIM-LICENSE.txt"
for module in _init_packages _defaults _editor _options _system F func fs inspect iter keymap shared treesitter version; do
  cp "$stage/$nv/$runtime/lua/vim/$module.lua" "$dir/$runtime/lua/vim/"
done
cp -R "$stage/$nv/$runtime/lua/vim/treesitter" "$stage/$nv/$runtime/lua/vim/func" "$dir/$runtime/lua/vim/"
cp .build/highlights.scm .build/sql.so "$dir/.build/"
if [ "$platform" = macos-arm64 ]; then
  codesign -fs - "$dir/.build/sql.so"
  codesign -fs - "$dir/bin/nvim"
  codesign -fs - "$stage/$folder"
  codesign --verify --strict --deep "$stage/$folder"
else
  strip "$dir/.build/sql.so" "$dir/bin/nvim"
fi
export GRAZE_HOME=$stage/empty
test "$("$dir/graze" --version)" = "Graze $version"
"$dir/graze" list | python3 -c 'import json, sys; assert json.load(sys.stdin) == dict(connections=[], scripts=[], forwards=[])'
metal=yes
if [ "$platform" = macos-arm64 ] && [ "${GITHUB_ACTIONS:-}" = true ]; then
  metal=$(swift -e 'import Metal; print(MTLCreateSystemDefaultDevice() == nil ? "no" : "yes")')
fi
if [ "$metal" = no ]; then
  echo "::warning::No Metal device. Skipping only the macOS offscreen window."
else
  "$dir/graze" shot "$stage/blank.png"
  test -s "$stage/blank.png"
fi
if [ "${GITHUB_ACTIONS:-}" = true ]; then
  tests=$PWD/test
  (cd "$dir" && python3 "$tests/check.py")
fi
file="$PWD/.build/dist/graze-$version-$platform.tar.xz"
export COPYFILE_DISABLE=1
tar -C "$stage" -cf "$stage/app.tar" "$folder"
if [ "$platform" = linux-x86_64 ]; then
  xz --x86 --lzma2=preset=9e -c "$stage/app.tar" >"$file"
else
  xz -9 -c "$stage/app.tar" >"$file"
fi
ls -lh "$file"
test "$(wc -c <"$file")" -lt 5242880 || { echo "5 MiB archive budget exceeded" >&2; exit 1; }
shasum -a 256 "$file"
echo "Smoke-tested $dir"
