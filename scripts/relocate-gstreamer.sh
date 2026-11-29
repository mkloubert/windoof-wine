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

# relocate-gstreamer.sh GST_DIR PREFIX
#
# Copies the GStreamer files from GST_DIR (see fetch-gstreamer.sh) into the
# Wine runtime PREFIX and makes them relocatable:
#   GST_DIR/lib/*.dylib                -> PREFIX/lib                (rpath @loader_path)
#   GST_DIR/lib/gstreamer-1.0/*.dylib  -> PREFIX/lib/gstreamer-1.0  (rpath @loader_path/..)
#   gst-plugin-scanner, gst-inspect-1.0 -> PREFIX/libexec/gstreamer-1.0 (rpath @loader_path/../../lib)
# GStreamer finds its plugins relative to libgstreamer-1.0 (lib/gstreamer-1.0),
# so no environment variables are needed.

set -eo pipefail

GST=$(realpath "$1")
PREFIX=$2
mkdir -p "$PREFIX/lib/gstreamer-1.0" "$PREFIX/libexec/gstreamer-1.0"
PREFIX=$(realpath "$PREFIX")

# Never overwrite a library that relocate-libs.sh already put there
# (for example freetype from our own build).
# MANIFEST lists every file in lib/ that came from GStreamer, so that
# repack-gstreamer.sh can remove exactly these files later.
MANIFEST="$PREFIX/share/windoof/gstreamer-libs.txt"
mkdir -p "${MANIFEST%/*}"
: > "$MANIFEST"
for f in "$GST"/lib/*.dylib; do
  [ -e "$f" ] || [ -L "$f" ] || continue
  name=${f##*/}
  [ -e "$PREFIX/lib/$name" ] || [ -L "$PREFIX/lib/$name" ] && continue
  cp -P "$f" "$PREFIX/lib/$name"
  echo "$name" >> "$MANIFEST"
done
cp -P "$GST"/lib/gstreamer-1.0/*.dylib "$PREFIX/lib/gstreamer-1.0/"
cp "$GST/libexec/gstreamer-1.0/gst-plugin-scanner" "$PREFIX/libexec/gstreamer-1.0/"
# gst-inspect-1.0 is small and helps to check the plugins (verify.sh uses it).
cp "$GST/bin/gst-inspect-1.0" "$PREFIX/libexec/gstreamer-1.0/"

# fix FILE RPATH
fix() {
  local f=$1 rpath=$2 name ref old
  chmod u+w "$f"
  name=${f##*/}
  case "$name" in *.dylib) install_name_tool -id "@rpath/$name" "$f" ;; esac
  # Every non-system reference -> @rpath/<leaf name>.
  while read -r ref; do
    case "$ref" in
      /usr/lib/*|/System/*) ;;
      "@rpath/${ref##*/}") ;;
      *) install_name_tool -change "$ref" "@rpath/${ref##*/}" "$f" ;;
    esac
  done < <(otool -L "$f" | grep -E '^[[:space:]]' | awk '{print $1}')
  # Replace all rpaths with ours.
  while read -r old; do
    install_name_tool -delete_rpath "$old" "$f" 2>/dev/null || true
  done < <(otool -l "$f" | awk '/cmd LC_RPATH/{r=1} r&&/ path /{print $2; r=0}')
  install_name_tool -add_rpath "$rpath" "$f"
  codesign -f -s - "$f" 2>/dev/null
}

n=0
for f in "$GST"/lib/*.dylib; do
  [ -L "$f" ] && continue
  name=${f##*/}
  t="$PREFIX/lib/$name"
  [ -L "$t" ] && continue
  # A library from relocate-libs.sh stays as it is.
  cmp -s "$f" "$t" || continue
  fix "$t" "@loader_path"
  n=$((n + 1))
done
for f in "$PREFIX"/lib/gstreamer-1.0/*.dylib; do
  [ -L "$f" ] && continue
  fix "$f" "@loader_path/.."
  n=$((n + 1))
done
for f in "$PREFIX"/libexec/gstreamer-1.0/*; do
  [ -f "$f" ] && fix "$f" "@loader_path/../../lib" && n=$((n + 1))
done
echo "gstreamer relocated: $n files"
