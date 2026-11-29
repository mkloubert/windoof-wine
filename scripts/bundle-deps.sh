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

# bundle-deps.sh LIBDIR FORMULA...
#
# Copies the dylibs of the given Homebrew formulas, and everything they
# depend on, into LIBDIR. Then it rewrites every install name and every
# reference to "@rpath/<name>" and adds "@loader_path" as rpath, so the
# libraries find each other inside LIBDIR on any Mac. Finally it signs them
# ad hoc.
#
# Wine is later linked against these copies, so Wine records
# "@rpath/libfoo.N.dylib" (not a Homebrew path) for the libraries it loads.

set -eo pipefail  # no -u: macOS bash 3.2 treats empty arrays as unbound

LIBDIR=$1
shift
BREW=$(brew --prefix)
mkdir -p "$LIBDIR"

# A path belongs to Homebrew (and must be bundled) if it starts with one
# of these prefixes.
is_brew_path() {
  case "$1" in
    "$BREW"/*|/usr/local/*|/opt/homebrew/*) return 0 ;;
    *) return 1 ;;
  esac
}

# Resolve "@rpath/libx.dylib" references of Homebrew libraries.
resolve_ref() {
  local ref=$1
  case "$ref" in
    @rpath/*|@loader_path/*)
      local name=${ref##*/}
      local hit
      hit=$(find "$BREW/lib" "$BREW/opt" -name "$name" -print -quit 2>/dev/null || true)
      [ -n "$hit" ] && echo "$hit"
      ;;
    *) echo "$ref" ;;
  esac
}

queue=()
for formula in "$@"; do
  for f in "$BREW/opt/$formula"/lib/*.dylib; do
    [ -e "$f" ] || continue
    queue+=("$(realpath "$f")")
  done
done

# Note: macOS ships bash 3.2 (no associative arrays), so the copied file
# itself marks a library as done.
while [ ${#queue[@]} -gt 0 ]; do
  src=${queue[0]}
  queue=("${queue[@]:1}")
  id=$(otool -D "$src" | tail -n +2 | head -1)
  name=${id##*/}
  [ -n "$name" ] || name=${src##*/}
  [ -e "$LIBDIR/$name" ] && continue

  cp -L "$src" "$LIBDIR/$name"
  chmod u+w "$LIBDIR/$name"
  echo "bundled: $name"

  while read -r ref; do
    is_brew_path "$ref" || [[ "$ref" == @rpath/* ]] || continue
    dep=$(resolve_ref "$ref")
    [ -n "$dep" ] && [ -e "$dep" ] && queue+=("$(realpath "$dep")")
  done < <(otool -L "$src" | tail -n +2 | awk '{print $1}')
done

# Unversioned names (libfoo.dylib) so the linker finds -lfoo.
for f in "$LIBDIR"/lib*.*.dylib; do
  [ -e "$f" ] || continue
  base=${f##*/}
  short="${base%%.*}.dylib"
  [ -e "$LIBDIR/$short" ] || ln -s "$base" "$LIBDIR/$short"
done

# Rewrite install names and references.
for f in "$LIBDIR"/*.dylib; do
  [ -L "$f" ] && continue
  name=${f##*/}
  install_name_tool -id "@rpath/$name" "$f"
  while read -r ref; do
    if is_brew_path "$ref" || [[ "$ref" == @rpath/* ]]; then
      install_name_tool -change "$ref" "@rpath/${ref##*/}" "$f"
    fi
  done < <(otool -L "$f" | tail -n +2 | awk '{print $1}')
  if ! otool -l "$f" | grep -A2 LC_RPATH | grep -q "@loader_path$"; then
    install_name_tool -add_rpath "@loader_path" "$f"
  fi
  codesign -f -s - "$f" 2>/dev/null
done

echo "bundled $(find "$LIBDIR" -name '*.dylib' ! -type l | wc -l | tr -d ' ') libraries into $LIBDIR"
