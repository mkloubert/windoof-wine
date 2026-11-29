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
#      own plugins (MP4 demuxer, H.264/AAC decoders, deinterlace, ...) without
#      any env variables, and no library they link to is missing
#   5. SDL2: winebus.so (game controllers) loads our bundled SDL2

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
# Not gst-inspect-1.0: on macOS it waits for an NSApplication main loop,
# which never starts without a GUI session (for example a runner service).
# A tiny program does what winegstreamer does: gst_init() + find elements.
# winegstreamer uses all of these (wg_parser.c, wg_transform.c).
GST_ELEMENTS="decodebin qtdemux avdec_h264 avdec_aac videoconvert videoscale audioconvert audioresample deinterlace"
GT=$(mktemp -d)
cat > "$GT/gstcheck.c" <<'EOF_C'
#include <stdio.h>
typedef struct gobj gobj;
void gst_init(int *argc, char ***argv);
gobj *gst_element_factory_find(const char *name);
gobj *gst_plugin_feature_get_plugin(gobj *feature);
const char *gst_plugin_get_filename(gobj *plugin);
int main(int argc, char **argv) {
  int bad = 0;
  gst_init(NULL, NULL);
  for (int i = 1; i < argc; i++) {
    gobj *f = gst_element_factory_find(argv[i]);
    gobj *p = f ? gst_plugin_feature_get_plugin(f) : NULL;
    const char *fn = p ? gst_plugin_get_filename(p) : NULL;
    printf("%s %s\n", argv[i], fn ? fn : "-");
    if (!fn) bad = 1;
  }
  return bad;
}
EOF_C
if ! clang -arch x86_64 -o "$GT/gstcheck" "$GT/gstcheck.c" \
    -L"$PREFIX/lib" -lgstreamer-1.0 -Wl,-rpath,"$PREFIX/lib" > "$GT/cc.log" 2>&1; then
  echo "FAIL: could not build the GStreamer check"; cat "$GT/cc.log"; fail=1
else
  # No GST_* variables: the runtime must find its plugins by itself.
  # perl alarm: stop after 10 minutes instead of hanging the build.
  out=$(env -u GST_PLUGIN_PATH -u GST_PLUGIN_SYSTEM_PATH -u GST_PLUGIN_SYSTEM_PATH_1_0 \
    GST_REGISTRY="$GT/registry.bin" GST_DEBUG=1 \
    perl -e 'alarm 600; exec @ARGV' "$GT/gstcheck" \
    $GST_ELEMENTS 2>&1 || true)
  for el in $GST_ELEMENTS; do
    file=$(echo "$out" | awk -v e="$el" '$1 == e {print $2; exit}')
    case "$file" in
      "$PREFIX"/lib/gstreamer-1.0/*) echo "ok: $el (${file##*/})" ;;
      *) echo "FAIL: GStreamer element $el not found in the runtime"; fail=1 ;;
    esac
  done
  [ $fail -eq 0 ] || echo "$out" | tail -n 20
fi

# Every library a GStreamer file links to must be in wine/lib.
missing=""
for f in "$PREFIX"/lib/gstreamer-1.0/*.dylib "$PREFIX"/lib/lib*.dylib; do
  [ -L "$f" ] && continue
  while read -r ref; do
    case "$ref" in
      "@rpath/${f##*/}") ;;  # the file's own install name
      @rpath/*) [ -e "$PREFIX/lib/${ref#@rpath/}" ] || missing="$missing ${f##*/}->${ref#@rpath/}" ;;
    esac
  done < <(otool -L "$f" | grep -E '^[[:space:]]' | awk '{print $1}')
done
if [ -n "$missing" ]; then
  echo "FAIL: missing libraries:$missing"; fail=1
else
  echo "ok: all GStreamer libraries are there"
fi

echo "== 5. SDL2 (game controllers)"
# winebus.so loads SDL2 at run time with dlopen(); the name must point to
# our bundled copy (@rpath/...), and that file must exist.
WINEBUS="$PREFIX/lib/wine/x86_64-unix/winebus.so"
sdl=$(strings "$WINEBUS" 2>/dev/null | grep -E 'libSDL2[^ ]*\.dylib' | head -1)
case "$sdl" in
  @rpath/*)
    if [ -e "$PREFIX/lib/${sdl#@rpath/}" ]; then
      echo "ok: winebus uses $sdl"
    else
      echo "FAIL: winebus wants $sdl, but it is not in wine/lib"; fail=1
    fi ;;
  "") echo "FAIL: winebus.so was built without SDL2"; fail=1 ;;
  *) echo "FAIL: winebus loads SDL2 from $sdl (not bundled)"; fail=1 ;;
esac

if [ $fail -ne 0 ]; then
  echo "VERIFY FAILED"
  exit 1
fi
echo "VERIFY OK"
