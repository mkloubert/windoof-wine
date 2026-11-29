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
#   1. self-contained: Mach-O files only refer to @rpath/... or macOS system paths
#   2. winemac.so exports what DXMT needs (macdrv_functions or the single functions)
#   3. smoke test: a new prefix can be created and `cmd /c ver` runs
#      (with all Homebrew library paths hidden from dyld)
#   4. GStreamer: winegstreamer was built, and the bundled GStreamer finds its
#      own plugins (MP4 demuxer, H.264/AAC decoders) without any env variables

set -eo pipefail

PREFIX=$(realpath "$1")
fail=0

echo "== 1. self-contained"
while IFS= read -r -d '' f; do
  file "$f" | grep -q "Mach-O" || continue
  # Allowed: @rpath/@loader_path/@executable_path and macOS system paths.
  # Only the indented lines are dependencies (fat files have one header line
  # per architecture, which contains the file path itself).
  bad=$(otool -L "$f" | grep -E '^[[:space:]]' | awk '{print $1}' | grep -vE "^(@rpath|@loader_path|@executable_path)/|^/usr/lib/|^/System/" || true)
  if [ -n "$bad" ]; then
    echo "FAIL: ${f#"$PREFIX"/} uses: $bad"
    fail=1
  fi
  # rpaths must be relative too (no build paths left).
  badrp=$(otool -l "$f" | grep -A2 LC_RPATH | awk '$1=="path"{print $2}' | grep -vE "^@" || true)
  if [ -n "$badrp" ]; then
    echo "FAIL: ${f#"$PREFIX"/} has absolute rpath: $badrp"
    fail=1
  fi
done < <(find "$PREFIX" -type f \( -perm -u+x -o -name '*.so' -o -name '*.dylib' \) -print0)
[ $fail -eq 0 ] && echo "ok"

echo "== 2. DXMT symbols in winemac.so"
# DXMT (src/winemetal/unix/winemetal_unix.c) first looks up the table
# "macdrv_functions" (CrossOver exports it), else the single functions.
MACDRV="$PREFIX/lib/wine/x86_64-unix/winemac.so"
exports=$(nm -gU "$MACDRV" | awk '{print $NF}')
if echo "$exports" | grep -qx "_macdrv_functions"; then
  echo "ok: macdrv_functions"
else
  for sym in get_win_data release_win_data macdrv_view_create_metal_view \
             macdrv_view_get_metal_layer macdrv_view_release_metal_view; do
    if echo "$exports" | grep -qx "_$sym"; then
      echo "ok: $sym"
    else
      echo "FAIL: winemac.so exports neither macdrv_functions nor $sym (DXMT will not work)"
      fail=1
    fi
  done
fi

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
# The bundled libraries must really load (fonts and encryption).
for msg in "cannot find the FreeType" "Can't init FreeType" "failed to load libgnutls"; do
  if grep -q "$msg" "$TP.wineboot.log"; then
    echo "FAIL: wine says: $msg"; fail=1
  fi
done
"$PREFIX/bin/wineserver" -w || true
out=$("$PREFIX/bin/wine" cmd /c ver 2>&1 || true)
echo "$out" | tail -n 5
if echo "$out" | grep -qi "windows"; then
  echo "ok: cmd /c ver"
else
  echo "FAIL: cmd /c ver"; fail=1
fi
"$PREFIX/bin/wineserver" -k || true

echo "== 4. GStreamer"
if [ -f "$PREFIX/lib/wine/x86_64-unix/winegstreamer.so" ]; then
  echo "ok: winegstreamer.so"
else
  echo "FAIL: winegstreamer.so is missing (Wine was built without GStreamer)"; fail=1
fi
INSPECT="$PREFIX/libexec/gstreamer-1.0/gst-inspect-1.0"
GREG=$(mktemp -d)/registry.bin
for el in decodebin qtdemux avdec_h264 avdec_aac videoconvert audioconvert; do
  info=$(env -u GST_PLUGIN_PATH -u GST_PLUGIN_SYSTEM_PATH -u GST_PLUGIN_SYSTEM_PATH_1_0 \
    GST_REGISTRY="$GREG" "$INSPECT" "$el" 2>&1 || true)
  file=$(echo "$info" | awk '/^  Filename/{print $2; exit}')
  case "$file" in
    "$PREFIX"/lib/gstreamer-1.0/*) echo "ok: $el (${file##*/})" ;;
    *) echo "FAIL: GStreamer element $el not found in the runtime"; echo "$info" | tail -n 5; fail=1 ;;
  esac
done

if [ $fail -ne 0 ]; then
  echo "VERIFY FAILED"
  exit 1
fi
echo "VERIFY OK"
