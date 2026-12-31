#!/usr/bin/env bash
set -euo pipefail

here=$(cd -- "$(dirname -- "$0")" && pwd)
output=$(mktemp -d)
trap 'rm -rf -- "$output"' EXIT
pkg_flags=$(pkg-config --cflags --libs wpe-webkit-2.0 wpe-platform-headless-2.0)
read -r -a flags <<< "$pkg_flags"
"${CXX:-c++}" -std=c++17 -Wall -Wextra -Werror "$here/context-menu-test.cpp" -o "$output/test" "${flags[@]}"
LIBGL_ALWAYS_SOFTWARE=1 timeout 30s "$output/test"
