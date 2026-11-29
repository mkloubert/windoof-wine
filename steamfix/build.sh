#!/usr/bin/env bash
# WinDoof
# Copyright (C) 2026  Marcel Joachim Kloubert
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU Affero General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU Affero General Public License for more details.
#
# You should have received a copy of the GNU Affero General Public License
# along with this program.  If not, see <http://www.gnu.org/licenses/>.

# build.sh [OUT] [PROXY_SOURCE]
#
# Builds the Steam webhelper fix with mingw-w64 (64-bit only):
#
#   OUT/steam-webhelper/x86_64-windows/winmm.dll   the proxy
#   OUT/steam-webhelper/LICENSE                    AGPL-3.0-or-later
#   OUT/steam-webhelper/README.md                  steamfix/README.md
#   OUT/test/cmdline.exe                           test program (run-tests.sh)
#
# OUT is steamfix/build if it is not given. PROXY_SOURCE is winmm-proxy.c;
# the workflow passes test/stub-proxy.c once to check that the tests fail
# without the fix. Set CC to use another compiler.

set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
OUT=${1:-$HERE/build}
SRC=${2:-$HERE/winmm-proxy.c}
CC=${CC:-x86_64-w64-mingw32-gcc}

[ -f "$SRC" ] || { echo "error: no such file: $SRC" >&2; exit 1; }
command -v "$CC" >/dev/null 2>&1 || { echo "error: $CC not found (install mingw-w64)" >&2; exit 1; }
"$CC" --version | head -1

# Small and reproducible: no debug info, no time stamp, static libgcc.
FLAGS=(-O2 -s -static-libgcc -Wl,--no-insert-timestamp -Wall -Wextra)

PKG="$OUT/steam-webhelper"
rm -rf "$PKG" "$OUT/test"
mkdir -p "$PKG/x86_64-windows" "$OUT/test"

"$CC" "${FLAGS[@]}" -shared -o "$PKG/x86_64-windows/winmm.dll" "$SRC" "$HERE/winmm.def"
"$CC" "${FLAGS[@]}" -o "$OUT/test/cmdline.exe" "$HERE/test/cmdline.c" -lwinmm

cp "$HERE/../LICENSE" "$PKG/LICENSE"
cp "$HERE/README.md" "$PKG/README.md"

if command -v sha256sum >/dev/null 2>&1; then
  sha256sum "$PKG/x86_64-windows/winmm.dll" "$OUT/test/cmdline.exe"
else
  shasum -a 256 "$PKG/x86_64-windows/winmm.dll" "$OUT/test/cmdline.exe"
fi
