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
# Takes a released runtime (windoof-wine-*.tar.xz), adds the GStreamer parts
# that fetch-gstreamer.sh selects now, and writes the result to STAGE_DIR/wine.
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
"$HERE/relocate-gstreamer.sh" "$WORK/gst" "$STAGE/wine"
rm -rf "$WORK"

{
  echo "repacked from: $(basename "$OLD")"
  echo "old archive sha256: $(shasum -a 256 "$OLD" | awk '{print $1}')"
  echo "wine: $("$STAGE/wine/bin/wine" --version 2>/dev/null || echo unknown)"
  echo "gstreamer: $(sed -n 's/^GST_VERSION="\(.*\)"/\1/p' "$HERE/fetch-gstreamer.sh") (official macOS packages, LGPL parts only)"
  echo "repacked on: $(sw_vers -productVersion), $(uname -m)"
} > "$STAGE/build-info.txt"
cat "$STAGE/build-info.txt"
echo "done: $STAGE/wine"
