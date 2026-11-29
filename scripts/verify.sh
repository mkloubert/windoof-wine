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

# verify.sh PREFIX
#
# Checks a built runtime (PREFIX = STAGE_DIR/wine) before it is released:
#   1. self-contained: no Mach-O file refers to a Homebrew path
#   2. winemac.so exports the functions DXMT needs
#   3. smoke test: a new prefix can be created and `cmd /c ver` runs
#      (with all Homebrew library paths hidden from dyld)

set -eo pipefail

PREFIX=$(realpath "$1")
BREW=$(brew --prefix)
fail=0

echo "== 1. self-contained"
while IFS= read -r -d '' f; do
  file "$f" | grep -q "Mach-O" || continue
  bad=$(otool -L "$f" | tail -n +2 | awk '{print $1}' | grep -E "^($BREW|/usr/local|/opt/homebrew)/" || true)
  if [ -n "$bad" ]; then
    echo "FAIL: ${f#"$PREFIX"/} uses: $bad"
    fail=1
  fi
done < <(find "$PREFIX" -type f \( -perm -u+x -o -name '*.so' -o -name '*.dylib' \) -print0)
[ $fail -eq 0 ] && echo "ok"

echo "== 2. DXMT symbols in winemac.so"
MACDRV="$PREFIX/lib/wine/x86_64-unix/winemac.so"
for sym in macdrv_create_metal_device macdrv_release_metal_device macdrv_get_client_cocoa_view \
           macdrv_view_create_metal_view macdrv_view_get_metal_layer macdrv_view_release_metal_view; do
  if nm -gU "$MACDRV" | grep -q "_$sym\$"; then
    echo "ok: $sym"
  else
    echo "FAIL: $sym is not exported by winemac.so (DXMT will not work)"
    fail=1
  fi
done

echo "== 3. smoke test"
TP=$(mktemp -d)/prefix
export WINEPREFIX="$TP"
export WINEDEBUG=err+all,fixme-all
export WINEDLLOVERRIDES="mscoree,mshtml="
# Hide Homebrew: if the runtime still needed it, this would fail.
export DYLD_FALLBACK_LIBRARY_PATH=/usr/lib
if ! "$PREFIX/bin/wine" wineboot --init > "$TP.wineboot.log" 2>&1; then
  echo "FAIL: wineboot --init"; tail -n 40 "$TP.wineboot.log"; fail=1
fi
"$PREFIX/bin/wineserver" -w || true
out=$("$PREFIX/bin/wine" cmd /c ver 2>&1 || true)
echo "$out" | tail -n 5
if echo "$out" | grep -qi "windows"; then
  echo "ok: cmd /c ver"
else
  echo "FAIL: cmd /c ver"; fail=1
fi
"$PREFIX/bin/wineserver" -k || true

if [ $fail -ne 0 ]; then
  echo "VERIFY FAILED"
  exit 1
fi
echo "VERIFY OK"
