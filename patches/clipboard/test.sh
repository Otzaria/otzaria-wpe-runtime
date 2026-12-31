#!/usr/bin/env bash
set -euo pipefail

here=$(cd -- "$(dirname -- "$0")" && pwd)
output=$(mktemp -d)
trap 'rm -rf -- "$output"' EXIT
compiler=("${CXX:-c++}" -std=c++17 -Wall -Wextra -Werror)
pkg_flags=$(pkg-config --cflags --libs wpe-webkit-2.0 wpe-platform-headless-2.0 wpe-1.0)
read -r -a flags <<< "$pkg_flags"

# A backend without a pasteboard selects libwpe's in-memory implementation.
"${compiler[@]}" -shared -fPIC -x c++ /dev/null -o "$output/libbackend.so"
# libwpe and WPEPlatform define the same key names, so each has its own source.
"${compiler[@]}" "$here/clipboard-test.cpp" "$here/pasteboard.cpp" -o "$output/test" "${flags[@]}" -ldl
LIBGL_ALWAYS_SOFTWARE=1 timeout 60s "$output/test" "$output/libbackend.so"
