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

# repack-gstreamer.sh OLD_ARCHIVE STAGE_DIR
#
# Takes a released runtime (windoof-wine-*.tar.xz), replaces its GStreamer
# with what fetch-gstreamer.sh selects now, and writes the result to
# STAGE_DIR/wine.
# Wine itself is not built again, so this takes minutes instead of hours.
# Use it only when Wine and its configure options did not change.
#
# Then run verify.sh STAGE_DIR/wine and pack STAGE_DIR/wine as usual.

set -eo pipefail

OLD=$(realpath "$1")
STAGE=$2
HERE=$(cd "$(dirname "$0")" && pwd)
[ "$(uname -m)" = "x86_64" ] || { echo "error: run this under x86_64 (arch -x86_64)" >&2; exit 1; }
if [ -e "$STAGE/wine" ]; then
  echo "error: $STAGE/wine already exists, use an empty directory" >&2
  exit 1
fi
mkdir -p "$STAGE"
STAGE=$(realpath "$STAGE")

echo "== unpack $(basename "$OLD")"
tar -xJf "$OLD" -C "$STAGE"
[ -x "$STAGE/wine/bin/wine" ] || { echo "error: no wine/bin/wine in $OLD" >&2; exit 1; }

WORK=$(mktemp -d)
"$HERE/fetch-gstreamer.sh" "$WORK/gst"

# Remove the old GStreamer first, so that new versions really replace it.
P="$STAGE/wine"
rm -rf "$P/lib/gstreamer-1.0" "$P/libexec/gstreamer-1.0"
MANIFEST="$P/share/windoof/gstreamer-libs.txt"
removed=0
if [ -f "$MANIFEST" ]; then
  while read -r name; do
    case "$name" in ""|*/*) continue ;; esac
    rm -f "$P/lib/$name" && removed=$((removed + 1))
  done < "$MANIFEST"
else
  # Older archives have no manifest: remove every library that the new
  # GStreamer brings too, except the ones from build-deps.sh.
  for f in "$WORK"/gst/lib/*.dylib; do
    name=${f##*/}
    case "$name" in
      libgmp*|libnettle*|libhogweed*|libtasn1*|libgnutls*|libfreetype*|libMoltenVK*) continue ;;
    esac
    if [ -e "$P/lib/$name" ] || [ -L "$P/lib/$name" ]; then
      rm -f "$P/lib/$name"
      removed=$((removed + 1))
    fi
  done
fi
echo "old GStreamer libraries removed: $removed"

"$HERE/relocate-gstreamer.sh" "$WORK/gst" "$P"
rm -rf "$WORK"

{
  echo "repacked from: ${BASE_RELEASE:-$(basename "$OLD")}"
  echo "old archive sha256: $(shasum -a 256 "$OLD" | awk '{print $1}')"
  echo "wine: $("$STAGE/wine/bin/wine" --version 2>/dev/null || echo unknown)"
  echo "gstreamer: $(sed -n 's/^GST_VERSION="\(.*\)"/\1/p' "$HERE/fetch-gstreamer.sh") (official macOS packages, LGPL parts only)"
  echo "repacked on: $(sw_vers -productVersion), $(uname -m)"
} > "$STAGE/build-info.txt"
cat "$STAGE/build-info.txt"
echo "done: $STAGE/wine"
