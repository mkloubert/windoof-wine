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

# fetch-gstreamer.sh OUT_DIR
#
# Gets GStreamer for Wine's winegstreamer (Media Foundation, video playback)
# from the official macOS packages of gstreamer.freedesktop.org. The packages
# are only unpacked (pkgutil --expand-full), never installed.
#
# Result:
#   OUT_DIR/lib/*.dylib                 GStreamer, GLib, FFmpeg, ... (x86_64)
#   OUT_DIR/lib/gstreamer-1.0/*.dylib   plugins (x86_64)
#   OUT_DIR/libexec/gstreamer-1.0/      gst-plugin-scanner
#   OUT_DIR/bin/gst-inspect-1.0         only for verify.sh
#   OUT_DIR/include, OUT_DIR/lib/glib-2.0/include   headers for the build
#
# Only LGPL parts are used (no *-gpl* or *-restricted* packages).

set -eo pipefail

OUT=$1
mkdir -p "$OUT"
OUT=$(realpath "$OUT")
WORK=$(mktemp -d)

GST_VERSION="1.28.9"
GST_BASE="https://gstreamer.freedesktop.org/data/pkg/osx/$GST_VERSION"
GST_RUNTIME_SHA256="05d27c8e9b4374bbcf1788cf1604bb4b1a4bdcbdc13bc37b67d3a225c8aa86a6"
GST_DEVEL_SHA256="54e27ccc9af096f7f12cff32b6111b7f1b867d968cb8888e80719ad46a97c777"

# Parts of the runtime package we need (subpackage name prefixes):
#   base-system: GLib, libffi, zlib, ...      core: GStreamer libraries
#   playback: decodebin                        codecs: qtdemux (isomp4), ...
#   libav: FFmpeg decoders (H.264, AAC, ...)   system: applemedia (VideoToolbox)
#   effects: deinterlace (winegstreamer needs it for every video)
#   base-crypto: OpenSSL (used by the HLS/DASH plugins)
RUNTIME_PARTS="base-system-1.0 base-crypto gstreamer-1.0-core gstreamer-1.0-playback gstreamer-1.0-codecs-$GST_VERSION gstreamer-1.0-libav gstreamer-1.0-system gstreamer-1.0-effects"

fetch() { # name sha256 dest
  echo "== download $1"
  curl -fL --retry 3 -o "$3" "$GST_BASE/$1"
  echo "$2  $3" | shasum -a 256 -c -
}

fetch "gstreamer-1.0-$GST_VERSION-universal.pkg" "$GST_RUNTIME_SHA256" "$WORK/runtime.pkg"
fetch "gstreamer-1.0-devel-$GST_VERSION-universal.pkg" "$GST_DEVEL_SHA256" "$WORK/devel.pkg"

echo "== unpack"
pkgutil --expand-full "$WORK/runtime.pkg" "$WORK/runtime"
pkgutil --expand-full "$WORK/devel.pkg" "$WORK/devel"
rm -f "$WORK/runtime.pkg" "$WORK/devel.pkg"

# Copy the payload of the needed runtime parts. -R -P keeps symlinks
# (libfoo.dylib -> libfoo.0.dylib), which the linker needs.
for part in $RUNTIME_PARTS; do
  found=0
  for d in "$WORK"/runtime/"$part"*.pkg; do
    [ -d "$d/Payload" ] || continue
    case "$d" in *-gpl*|*-restricted*) continue ;; esac
    echo "runtime part: ${d##*/}"
    (cd "$d/Payload" && find . -path ./bin -prune -o -print | cpio -pdm "$OUT" 2>/dev/null)
    found=1
  done
  [ "$found" = 1 ] || { echo "error: no runtime part $part in the package" >&2; exit 1; }
done

# gst-inspect-1.0 (for verify.sh only, not shipped).
mkdir -p "$OUT/bin"
for d in "$WORK"/runtime/gstreamer-1.0-core*.pkg; do
  [ -f "$d/Payload/bin/gst-inspect-1.0" ] && cp "$d/Payload/bin/gst-inspect-1.0" "$OUT/bin/"
done

# Headers and pkg-config files from every devel part (no libraries needed).
for d in "$WORK"/devel/*.pkg; do
  [ -d "$d/Payload" ] || continue
  for sub in include lib/glib-2.0/include lib/pkgconfig; do
    [ -d "$d/Payload/$sub" ] || continue
    mkdir -p "$OUT/$sub"
    cp -R "$d/Payload/$sub/." "$OUT/$sub/"
  done
done
for h in gstreamer-1.0/gst/gst.h glib-2.0/glib.h; do
  [ -f "$OUT/include/$h" ] || { echo "error: header $h not found in the devel package" >&2; exit 1; }
done
[ -f "$OUT/lib/glib-2.0/include/glibconfig.h" ] || { echo "error: glibconfig.h not found" >&2; exit 1; }
rm -rf "$WORK"

# Keep only x86_64 code (the runtime is x86_64; this also halves the size).
find "$OUT/lib" "$OUT/libexec" "$OUT/bin" -type f -print0 |
  while IFS= read -r -d '' f; do
    file "$f" | grep -q "Mach-O" || continue
    archs=$(lipo -archs "$f" 2>/dev/null || true)
    case " $archs " in
      *" x86_64 "*) ;;
      *) echo "error: $f has no x86_64 code ($archs)" >&2; exit 1 ;;
    esac
    if [ "$(echo "$archs" | wc -w | tr -d ' ')" -gt 1 ]; then
      lipo -thin x86_64 "$f" -output "$f.thin" && mv "$f.thin" "$f"
    fi
  done
# Drop libraries and plugins that link to a library we did not take (for
# example WebRTC parts that need libnice from the "net" package). Repeat
# until nothing changes, because a dropped library can break others.
while :; do
  dropped=0
  for f in "$OUT"/lib/*.dylib "$OUT"/lib/gstreamer-1.0/*.dylib; do
    [ -f "$f" ] && [ ! -L "$f" ] || continue
    self=${f##*/}
    while read -r ref; do
      case "$ref" in @rpath/*|/Library/Frameworks/GStreamer.framework/*) ;; *) continue ;; esac
      leaf=${ref##*/}
      [ "$leaf" = "$self" ] && continue
      if [ ! -e "$OUT/lib/$leaf" ]; then
        echo "dropped: $self (needs $leaf)"
        rm -f "$f"
        dropped=1
        break
      fi
    done < <(otool -L "$f" | grep -E '^[[:space:]]' | awk '{print $1}')
  done
  [ "$dropped" = 1 ] || break
done
# Remove symlinks that point to dropped files.
find "$OUT/lib" -type l ! -exec test -e {} \; -delete

# Static libraries and libtool files are not needed.
find "$OUT/lib" \( -name '*.a' -o -name '*.la' \) -delete

echo "gstreamer done: $(find "$OUT/lib" -maxdepth 1 -name '*.dylib' -type f | wc -l | tr -d ' ') libraries, $(find "$OUT/lib/gstreamer-1.0" -name '*.dylib' | wc -l | tr -d ' ') plugins"
