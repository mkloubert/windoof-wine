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

# verify-kosmickrisp.sh DIR
#
# Checks a KosmicKrisp build (DIR = OUT_DIR/kosmickrisp of
# build-kosmickrisp.sh) before it is released:
#   1. self-contained: every Mach-O file is x86_64 only, signed, and only
#      refers to @rpath/... or macOS system paths (no absolute rpath)
#   2. the files windoof needs are there, and the ICD file points to the
#      driver with a path relative to the JSON file
#   3. Vulkan probe (kkprobe.c): load the bundled loader, let it load the
#      driver through the ICD file, create an instance like Wine does (no
#      portability enumeration), find the device and check what Wine and
#      DXVK need: VK_KHR_surface, VK_EXT_metal_surface (or
#      VK_MVK_macos_surface), VK_KHR_swapchain, fillModeNonSolid,
#      geometryShader and depthClipEnable. This is the real load test: the driver links with
#      -undefined dynamic_lookup, so a missing symbol only shows up here.
#
# Needs a Mac with Apple Silicon, macOS 26+ and a Metal device in the
# session (a runner service without a GUI session may have none).
# Exits 0 only when every check passes.

set -eo pipefail

[ -n "$1" ] && [ -d "$1" ] || { echo "usage: $0 DIR (the kosmickrisp folder)" >&2; exit 1; }
DIR=$(realpath "$1")
HERE=$(cd "$(dirname "$0")" && pwd)
fail=0

echo "== 1. self-contained"
while IFS= read -r -d '' f; do
  case "$(file "$f")" in *Mach-O*) ;; *) continue ;; esac
  archs=$(lipo -archs "$f" 2> /dev/null || echo unknown)
  if [ "$archs" != "x86_64" ]; then
    echo "FAIL: ${f#"$DIR"/} has archs: $archs (must be x86_64 only)"
    fail=1
  fi
  # Only the indented lines are dependencies (see verify.sh).
  bad=$(otool -L "$f" | grep -E '^[[:space:]]' | awk '{print $1}' | grep -vE "^(@rpath|@loader_path|@executable_path)/|^/usr/lib/|^/System/" || true)
  if [ -n "$bad" ]; then
    echo "FAIL: ${f#"$DIR"/} uses: $bad"
    fail=1
  fi
  badrp=$(otool -l "$f" | grep -A2 LC_RPATH | awk '$1=="path"{print $2}' | grep -vE "^@" || true)
  if [ -n "$badrp" ]; then
    echo "FAIL: ${f#"$DIR"/} has absolute rpath: $badrp"
    fail=1
  fi
  codesign -v "$f" 2> /dev/null || { echo "FAIL: ${f#"$DIR"/} has no valid signature"; fail=1; }
done < <(find "$DIR" -type f -print0)
[ $fail -eq 0 ] && echo "ok"

echo "== 2. files"
LOADER="$DIR/lib/libvulkan.1.dylib"
DRIVER="$DIR/lib/libvulkan_kosmickrisp.dylib"
ICD="$DIR/share/vulkan/icd.d/kosmickrisp_icd.json"
for f in "$LOADER" "$DRIVER" "$ICD"; do
  if [ -f "$f" ]; then
    echo "ok: ${f#"$DIR"/}"
  else
    echo "FAIL: ${f#"$DIR"/} is missing"
    fail=1
  fi
done
if [ -f "$ICD" ]; then
  # A relative library_path is resolved against the folder of the JSON file.
  libpath=$(sed -n 's/.*"library_path"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$ICD" | head -1)
  case "$libpath" in
    "") echo "FAIL: the ICD file has no library_path"; fail=1 ;;
    /*) echo "FAIL: the ICD file has an absolute library_path: $libpath"; fail=1 ;;
    *)
      if [ -f "$(dirname "$ICD")/$libpath" ]; then
        echo "ok: library_path $libpath"
      else
        echo "FAIL: library_path $libpath does not point to a file"; fail=1
      fi ;;
  esac
fi

echo "== 3. Vulkan probe"
PT=$(mktemp -d)
if ! clang -arch x86_64 -std=c11 -Wall -o "$PT/kkprobe" "$HERE/kkprobe.c" > "$PT/cc.log" 2>&1; then
  echo "FAIL: could not build the Vulkan probe"; cat "$PT/cc.log"; fail=1
elif [ -f "$LOADER" ]; then
  # Only VK_DRIVER_FILES: no other VK_* variable from this shell may change
  # what the loader does (VK_ICD_FILENAMES, VK_ADD_DRIVER_FILES, VK_LOADER_*,
  # VK_INSTANCE_LAYERS, ...).
  VK_UNSET=()
  while IFS= read -r v; do
    VK_UNSET+=(-u "$v")
  done < <(env | sed -n 's/^\(VK_[A-Za-z0-9_]*\)=.*/\1/p')
  # run_probe [extra env]: from another working folder, so a relative
  # library_path must really be resolved against the JSON file.
  # perl alarm: stop after 5 minutes instead of hanging the build.
  # CHECK: the bundled loader honors VK_DRIVER_FILES and resolves the relative
  # library_path from /tmp; a runner service may see no Metal device (exit 2).
  run_probe() {
    (cd /tmp && env "${VK_UNSET[@]}" "$@" VK_DRIVER_FILES="$ICD" \
      perl -e 'alarm 300; exec @ARGV' "$PT/kkprobe" "$LOADER")
  }
  rc=0
  out=$(run_probe 2>&1) || rc=$?
  echo "$out"
  case $rc in
    0) echo "ok: KosmicKrisp loads and has the features and extensions DXVK needs" ;;
    1) echo "FAIL: KosmicKrisp is missing a feature or an extension DXVK needs (see above)"; fail=1 ;;
    2)
      echo "FAIL: no Vulkan device. Either there is no Metal device in this"
      echo "      session (for example a runner service without a GUI session),"
      echo "      or the loader could not load the driver (see the loader lines below)."
      echo "      Run this check by hand in a Terminal on the Mac:"
      echo "        arch -x86_64 /bin/bash scripts/verify-kosmickrisp.sh $DIR"
      echo "      Do not add the build to the windoof index before it passes."
      fail=1 ;;
    142) echo "FAIL: the Vulkan probe did not finish in 5 minutes"; fail=1 ;;
    *) echo "FAIL: the Vulkan probe failed (exit code $rc)"; fail=1 ;;
  esac
  if [ $rc -ne 0 ] && [ $rc -ne 142 ]; then
    # Run once more with the loader's own messages, so the reason shows up
    # (for example: the driver library could not be loaded, and why).
    echo "-- loader messages (VK_LOADER_DEBUG=error,warn,driver), last lines:"
    run_probe VK_LOADER_DEBUG=error,warn,driver > "$PT/loader.log" 2>&1 || true
    tail -n 40 "$PT/loader.log"
  fi
fi

if [ $fail -ne 0 ]; then
  echo "VERIFY FAILED"
  exit 1
fi
echo "VERIFY OK"
