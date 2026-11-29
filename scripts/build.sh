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

# build.sh SOURCE_TARBALL STAGE_DIR
#
# Builds Wine from the CrossOver FOSS sources (crossover-sources-*.tar.gz)
# for macOS x86_64 (new WoW64: 64-bit and 32-bit Windows programs) and
# installs a self-contained runtime into STAGE_DIR/wine:
#
#   STAGE_DIR/wine/bin/wine, bin/wineserver, ...
#   STAGE_DIR/wine/lib/*.dylib                 bundled libraries (@rpath):
#                                              gnutls, nettle, gmp, freetype, MoltenVK, SDL2,
#                                              GStreamer + GLib + FFmpeg (video playback)
#   STAGE_DIR/wine/lib/gstreamer-1.0/          GStreamer plugins
#   STAGE_DIR/wine/lib/wine/x86_64-unix/...    Wine unix modules
#   STAGE_DIR/wine/share/wine/{mono,gecko}     Wine Mono and Gecko
#
# Needs: Xcode command line tools and these Homebrew *tools* (arm64 is fine,
# no Homebrew libraries are used):
#   bison flex pkgconf mingw-w64 autoconf automake libtool cmake
# On Apple Silicon run it through Rosetta: arch -x86_64 /bin/bash build.sh ...

set -eo pipefail  # no -u: macOS bash 3.2 treats empty arrays as unbound

SRC_TARBALL=$(realpath "$1")
STAGE=$2
HERE=$(cd "$(dirname "$0")" && pwd)
# Homebrew is only used for build tools. Do not call `brew` here: it refuses
# to run under Rosetta on Apple Silicon. Just find its prefix.
if [ -n "$BREW_PREFIX" ]; then BREW=$BREW_PREFIX
elif [ -x /opt/homebrew/bin/brew ]; then BREW=/opt/homebrew
else BREW=/usr/local
fi
JOBS=$(sysctl -n hw.ncpu)

mkdir -p "$STAGE"
STAGE=$(realpath "$STAGE")
PREFIX="$STAGE/wine"
WORK=$(mktemp -d)
echo "work dir: $WORK"

# --- tools ------------------------------------------------------------------
export PATH="$BREW/opt/bison/bin:$BREW/opt/flex/bin:$BREW/bin:$PATH"
export MACOSX_DEPLOYMENT_TARGET=15.0
export CC="clang -arch x86_64"
export CXX="clang++ -arch x86_64"
echo "uname -m: $(uname -m) (must be x86_64; on Apple Silicon use arch -x86_64)"
[ "$(uname -m)" = "x86_64" ] || { echo "error: run this under x86_64 (arch -x86_64)" >&2; exit 1; }
bison --version | head -1
x86_64-w64-mingw32-gcc --version | head -1
i686-w64-mingw32-gcc --version | head -1

# --- sources ----------------------------------------------------------------
mkdir -p "$WORK/src"
tar -xzf "$SRC_TARBALL" -C "$WORK/src"
WINE_SRC=$(dirname "$(find "$WORK/src" -maxdepth 4 -path '*/wine/configure' | head -1)")
if [ ! -x "$WINE_SRC/configure" ]; then
  echo "error: no wine/configure found in $SRC_TARBALL" >&2
  exit 1
fi
echo "wine sources: $WINE_SRC"

# --- patches (../patches/*.patch, in name order; see patches/README.md) -------
PATCHES=""
for p in "$HERE"/../patches/*.patch; do
  [ -e "$p" ] || continue
  echo "patch: ${p##*/}"
  if ! patch -d "$WINE_SRC" -p1 --forward --batch < "$p"; then
    echo "error: patch ${p##*/} does not apply to these sources" >&2
    exit 1
  fi
  PATCHES="$PATCHES ${p##*/}"
done

# --- libraries: build as x86_64, then copy relocatable into wine/lib ---------
# (before Wine's configure, so Wine links against the relocatable copies and
#  records "@rpath/libfoo.N.dylib")
DEPS="$WORK/deps"
"$HERE/build-deps.sh" "$WINE_SRC/.." "$DEPS" "$STAGE/deps-logs"
"$HERE/relocate-libs.sh" "$DEPS/lib" "$PREFIX/lib"
# configure links a test program with -lSDL2.
ln -sf libSDL2-2.0.0.dylib "$PREFIX/lib/libSDL2.dylib"
mkdir -p "$PREFIX/share/vulkan"
cp -R "$DEPS/share/vulkan/icd.d" "$PREFIX/share/vulkan/"
# GStreamer (official macOS packages, unpacked only) for winegstreamer:
# Media Foundation and DirectShow video playback (game intros, cut scenes).
GST="$WORK/gst"
"$HERE/fetch-gstreamer.sh" "$GST"
"$HERE/relocate-gstreamer.sh" "$GST" "$PREFIX"

# --- configure ----------------------------------------------------------------
# -headerpad_max_install_names: leave room to change paths later.
# rpaths (where @rpath/libfoo.dylib is searched):
#   bin/*                       -> @loader_path/../lib  = wine/lib
#   lib/wine/x86_64-unix/*.so   -> @loader_path/../..   = wine/lib
#   + $PREFIX/lib (absolute) only so that build tools like sfnt2fon find the
#     libraries while building; it is removed again after `make install`.
RPATHS="-Wl,-rpath,@loader_path/../lib -Wl,-rpath,@loader_path/../.. -Wl,-rpath,$PREFIX/lib"
export LDFLAGS="-L$PREFIX/lib -Wl,-headerpad_max_install_names $RPATHS"
export CPPFLAGS="-I$DEPS/include"
export CFLAGS="-O2 -Wno-implicit-function-declaration -Wno-deprecated-declarations -Wno-incompatible-pointer-types -Wno-int-conversion"
export PKG_CONFIG_PATH="$DEPS/lib/pkgconfig"
export PKG_CONFIG_LIBDIR="$DEPS/lib/pkgconfig"
# Also give the flags directly, in case pkg-config does not find a package.
export FREETYPE_CFLAGS="-I$DEPS/include/freetype2"
export FREETYPE_LIBS="-L$PREFIX/lib -lfreetype"
export GNUTLS_CFLAGS="-I$DEPS/include"
export GNUTLS_LIBS="-L$PREFIX/lib -lgnutls"
export SDL2_CFLAGS="-I$DEPS/include/SDL2"
export SDL2_LIBS="-L$PREFIX/lib -lSDL2"
export GSTREAMER_CFLAGS="-I$GST/include/gstreamer-1.0 -I$GST/include/glib-2.0 -I$GST/lib/glib-2.0/include -I$GST/include"
export GSTREAMER_LIBS="-L$PREFIX/lib -lgstreamer-1.0 -lgstvideo-1.0 -lgstaudio-1.0 -lgsttag-1.0 -lgstbase-1.0 -lgobject-2.0 -lglib-2.0"

mkdir -p "$WORK/build"
cd "$WORK/build"
# No --with-opengl: Wine would then require EGL (only used on Linux).
# On macOS OpenGL goes through winemac.drv (CGL) without EGL.
"$WINE_SRC/configure" \
  --prefix="$PREFIX" \
  --enable-archs=i386,x86_64 \
  --disable-tests \
  --with-mingw \
  --with-coreaudio \
  --with-freetype \
  --with-gnutls \
  --with-gstreamer \
  --with-opencl \
  --with-sdl \
  --with-vulkan \
  --without-alsa \
  --without-capi \
  --without-dbus \
  --without-gphoto \
  --without-gssapi \
  --without-inotify \
  --without-krb5 \
  --without-netapi \
  --without-oss \
  --without-pcap \
  --without-pcsclite \
  --without-pulse \
  --without-sane \
  --without-udev \
  --without-unwind \
  --without-usb \
  --without-v4l2 \
  --without-wayland \
  --without-x \
  2>&1 | tee "$STAGE/configure.out"

# Stop early if a library we need was not found.
for need in "freetype" "gnutls" "gstreamer" "SDL2" "MoltenVK" ; do
  if grep -qi "$need.*not found" "$STAGE/configure.out"; then
    echo "error: configure did not find $need (see configure.out / config.log)" >&2
    cp config.log "$STAGE/config.log" || true
    exit 1
  fi
done
cp config.log "$STAGE/config.log"

# Wine's configure keeps only the leaf name of libraries it dlopen()s, e.g.
# SONAME_LIBGNUTLS "libgnutls.30.dylib". macOS does not search a leaf name in
# our wine/lib. For every library we bundle, use "@rpath/<name>" instead:
# dlopen() then uses the rpaths of the calling module (-> wine/lib).
CONFIG_H="$WORK/build/include/config.h"
grep -E '^#define SONAME_[A-Z0-9_]+ "[^"/]+\.dylib"' "$CONFIG_H" | while read -r _ macro value; do
  name=${value//\"/}
  if [ -e "$PREFIX/lib/$name" ]; then
    sed -i '' "s|^#define $macro \"$name\"|#define $macro \"@rpath/$name\"|" "$CONFIG_H"
    echo "soname: $macro -> @rpath/$name"
  fi
done
grep -E '^#define SONAME_' "$CONFIG_H" | tee "$STAGE/sonames.txt"

# --- build and install ----------------------------------------------------------
if ! make -j"$JOBS" > "$STAGE/make.log" 2>&1; then
  echo "error: make failed, last lines:" >&2
  grep -n -iE "error|undefined" "$STAGE/make.log" | tail -n 40 >&2 || true
  tail -n 60 "$STAGE/make.log" >&2
  exit 1
fi
if ! make install > "$STAGE/install.log" 2>&1; then
  echo "error: make install failed:" >&2
  tail -n 60 "$STAGE/install.log" >&2
  exit 1
fi

# --- remove the absolute build rpath from every installed Mach-O file ---------
find "$PREFIX" -type f \( -perm -u+x -o -name '*.so' -o -name '*.dylib' \) -print0 |
  while IFS= read -r -d '' f; do
    file "$f" | grep -q "Mach-O" || continue
    if otool -l "$f" | grep -A2 LC_RPATH | grep -q "path $PREFIX/lib "; then
      install_name_tool -delete_rpath "$PREFIX/lib" "$f"
    fi
  done

# --- Wine Mono and Gecko (so new prefixes do not ask to download them) -------
ADDONS="$WINE_SRC/dlls/appwiz.cpl/addons.c"
MONO_VERSION=$(sed -n 's/^#define MONO_VERSION "\(.*\)"/\1/p' "$ADDONS")
GECKO_VERSION=$(sed -n 's/^#define GECKO_VERSION "\(.*\)"/\1/p' "$ADDONS")
fetch_addon() { # url dest
  if curl -fsSL -o "$WORK/addon.tar.xz" "$1"; then
    mkdir -p "$2"
    tar -xJf "$WORK/addon.tar.xz" -C "$2"
    echo "added: $1"
  else
    echo "warning: could not download $1 (skipped)" >&2
  fi
}
[ -n "$MONO_VERSION" ] && fetch_addon \
  "https://dl.winehq.org/wine/wine-mono/$MONO_VERSION/wine-mono-$MONO_VERSION-x86.tar.xz" "$PREFIX/share/wine/mono"
if [ -n "$GECKO_VERSION" ]; then
  fetch_addon "https://dl.winehq.org/wine/wine-gecko/$GECKO_VERSION/wine-gecko-$GECKO_VERSION-x86.tar.xz" "$PREFIX/share/wine/gecko"
  fetch_addon "https://dl.winehq.org/wine/wine-gecko/$GECKO_VERSION/wine-gecko-$GECKO_VERSION-x86_64.tar.xz" "$PREFIX/share/wine/gecko"
fi

# --- sign every Mach-O file ad hoc ----------------------------------------------
find "$PREFIX" -type f \( -perm -u+x -o -name '*.so' -o -name '*.dylib' \) -print0 |
  while IFS= read -r -d '' f; do
    if file "$f" | grep -q "Mach-O"; then
      codesign -f -s - "$f" 2>/dev/null || true
    fi
  done

# Source version info for the release notes.
{
  echo "source: $(basename "$SRC_TARBALL")"
  echo "source sha256: $(shasum -a 256 "$SRC_TARBALL" | awk '{print $1}')"
  echo "wine: $("$PREFIX/bin/wine" --version 2>/dev/null || echo unknown)"
  echo "mono: ${MONO_VERSION:-none}, gecko: ${GECKO_VERSION:-none}"
  echo "patches:${PATCHES:- none}"
  echo "gstreamer: $(sed -n 's/^GST_VERSION="\(.*\)"/\1/p' "$HERE/fetch-gstreamer.sh") (official macOS packages, LGPL parts only)"
  echo "built on: $(sw_vers -productVersion), $(uname -m), Xcode $(xcodebuild -version | head -1)"
} > "$STAGE/build-info.txt"
cat "$STAGE/build-info.txt"
echo "done: $PREFIX"
