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

# relocate-libs.sh DEPS_LIB LIBDIR
#
# Copies every dylib from DEPS_LIB into LIBDIR (real files, named by their
# install name) and makes them relocatable:
#   - install name        -> @rpath/<name>
#   - references into DEPS_LIB -> @rpath/<name>
#   - rpath @loader_path, so they find each other in LIBDIR
#   - ad hoc signature
# Unversioned names (libfoo.dylib) are added as symlinks for the linker.

set -eo pipefail

DEPS_LIB=$(realpath "$1")
LIBDIR=$2
mkdir -p "$LIBDIR"
LIBDIR=$(realpath "$LIBDIR")

for f in "$DEPS_LIB"/*.dylib; do
  [ -e "$f" ] || continue
  real=$(realpath "$f")
  id=$(otool -D "$real" | tail -n +2 | head -1)
  name=${id##*/}
  [ -n "$name" ] || name=${real##*/}
  [ -e "$LIBDIR/$name" ] && continue
  cp "$real" "$LIBDIR/$name"
  chmod u+w "$LIBDIR/$name"
done

for f in "$LIBDIR"/lib*.*.dylib; do
  [ -e "$f" ] || continue
  base=${f##*/}
  short="${base%%.*}.dylib"
  [ -e "$LIBDIR/$short" ] || ln -s "$base" "$LIBDIR/$short"
done

for f in "$LIBDIR"/*.dylib; do
  [ -L "$f" ] && continue
  name=${f##*/}
  install_name_tool -id "@rpath/$name" "$f"
  while read -r ref; do
    case "$ref" in
      "$DEPS_LIB"/*|@rpath/*|/usr/local/*|/opt/homebrew/*)
        [ "$ref" = "@rpath/${ref##*/}" ] || install_name_tool -change "$ref" "@rpath/${ref##*/}" "$f"
        ;;
    esac
  done < <(otool -L "$f" | grep -E '^[[:space:]]' | awk '{print $1}')
  if ! otool -l "$f" | grep -A2 LC_RPATH | grep -q "path @loader_path "; then
    install_name_tool -add_rpath "@loader_path" "$f"
  fi
  codesign -f -s - "$f" 2>/dev/null
  echo "relocated: $name"
done
