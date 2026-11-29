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

# build-deps.sh SOURCES_DIR DEPS_PREFIX LOG_DIR
#
# Builds the libraries Wine needs as x86_64, from the sources that come with
# the CrossOver FOSS tarball (SOURCES_DIR = .../sources):
#   gmp, freetype (from the CrossOver tarball),
#   nettle, libtasn1, gnutls and SDL2 (official releases, see below)
# and adds MoltenVK (official universal release). Everything is installed
# into DEPS_PREFIX. No Homebrew libraries are used, only Homebrew tools
# (autoconf, cmake, ...), which may be arm64.

set -eo pipefail  # no -u: macOS bash 3.2 treats empty arrays as unbound

SRC=$(realpath "$1")
DEPS=$2
LOGS=$3
mkdir -p "$DEPS" "$LOGS"
DEPS=$(realpath "$DEPS")
LOGS=$(realpath "$LOGS")
JOBS=$(sysctl -n hw.ncpu)
WORK=$(mktemp -d)

# The nettle copy in the CrossOver tarball lacks its top-level Makefile.in,
# so nettle comes from GNU (signature checked by hand, sha256 pinned here).
NETTLE_URL="https://ftp.gnu.org/gnu/nettle/nettle-3.10.2.tar.gz"
NETTLE_SHA256="fe9ff51cb1f2abb5e65a6b8c10a92da0ab5ab6eaf26e7fc2b675c45f1fb519b5"
# gnutls 3.8.14 no longer bundles libtasn1, so it comes from GNU too.
LIBTASN1_URL="https://ftp.gnu.org/gnu/libtasn1/libtasn1-4.21.0.tar.gz"
LIBTASN1_SHA256="1d8a444a223cc5464240777346e125de51d8e6abf0b8bac742ac84609167dc87"
# The gnutls copy in the CrossOver tarball is made for CodeWeavers' own build
# system (its internal crypto backend is not linked by a normal build), so
# gnutls comes from the official release (signature checked by hand).
GNUTLS_URL="https://www.gnupg.org/ftp/gcrypt/gnutls/v3.8/gnutls-3.8.14.tar.xz"
GNUTLS_SHA256="7e2d258071f5db9620aa7ff34259331d004f7beafa3eb18560cfaf60acfbf02a"
# SDL2 for game controllers (winebus.sys). GPG signature by Sam Lantinga
# (key 1528635D8053A57F77D1E08630A59377A7763BE6) checked by hand.
SDL2_VERSION="2.32.10"
SDL2_URL="https://github.com/libsdl-org/SDL/releases/download/release-$SDL2_VERSION/SDL2-$SDL2_VERSION.tar.gz"
SDL2_SHA256="5f5993c530f084535c65a6879e9b26ad441169b3e25d789d83287040a9ca5165"
MOLTENVK_URL="https://github.com/KhronosGroup/MoltenVK/releases/download/v1.4.2/MoltenVK-macos.tar"
MOLTENVK_SHA256="f95765a6229cb7b915990a2890ce12ebe36a730b021545d3d52ae69ce4c4024e"

export CC="clang -arch x86_64"
export CXX="clang++ -arch x86_64"
export CFLAGS="-O2"
export CXXFLAGS="-O2"
export CPPFLAGS="-I$DEPS/include"
export LDFLAGS="-L$DEPS/lib -Wl,-headerpad_max_install_names"
export PKG_CONFIG_PATH="$DEPS/lib/pkgconfig"
export PKG_CONFIG_LIBDIR="$DEPS/lib/pkgconfig"
HOST="x86_64-apple-darwin"

fail_log() { # name logfile
  echo "error: $1 failed, last lines of $2:" >&2
  tail -n 60 "$2" >&2
  exit 1
}

# build_autotools NAME SOURCE_DIR [configure args...]
build_autotools() {
  local name=$1 dir=$2
  shift 2
  echo "== $name"
  rm -rf "${WORK:?}/$name"
  # -p keeps the time stamps: otherwise make thinks configure.ac is newer than
  # the generated files and tries to rerun aclocal/automake.
  cp -Rp "$dir" "$WORK/$name"
  cd "$WORK/$name"
  if [ ! -x configure ]; then
    autoreconf -fi > "$LOGS/$name-autoreconf.log" 2>&1 || fail_log "$name autoreconf" "$LOGS/$name-autoreconf.log"
  fi
  ./configure --host="$HOST" --build="$HOST" --prefix="$DEPS" \
    --enable-shared --disable-static "$@" > "$LOGS/$name-configure.log" 2>&1 ||
    fail_log "$name configure" "$LOGS/$name-configure.log"
  # Never regenerate the autotools files of a release (they are complete).
  local noregen="ACLOCAL=: AUTOCONF=: AUTOHEADER=: AUTOMAKE=: MAKEINFO=:"
  make -j"$JOBS" $noregen > "$LOGS/$name-make.log" 2>&1 || fail_log "$name make" "$LOGS/$name-make.log"
  make install $noregen > "$LOGS/$name-install.log" 2>&1 || fail_log "$name install" "$LOGS/$name-install.log"
}

# gmp: no assembly, so it never uses CPU features Rosetta lacks.
build_autotools gmp "$SRC/gnutls/gmp" --disable-assembly --disable-cxx

curl -fsSL -o "$WORK/nettle.tar.gz" "$NETTLE_URL"
echo "$NETTLE_SHA256  $WORK/nettle.tar.gz" | shasum -a 256 -c -
tar -xzf "$WORK/nettle.tar.gz" -C "$WORK"
build_autotools nettle "$WORK/nettle-3.10.2" \
  --disable-documentation --disable-openssl --disable-assembler \
  --with-include-path="$DEPS/include" --with-lib-path="$DEPS/lib"

curl -fsSL -o "$WORK/libtasn1.tar.gz" "$LIBTASN1_URL"
echo "$LIBTASN1_SHA256  $WORK/libtasn1.tar.gz" | shasum -a 256 -c -
tar -xzf "$WORK/libtasn1.tar.gz" -C "$WORK"
build_autotools libtasn1 "$WORK/libtasn1-4.21.0" --disable-doc --disable-gtk-doc --disable-valgrind-tests

curl -fsSL -o "$WORK/gnutls.tar.xz" "$GNUTLS_URL"
echo "$GNUTLS_SHA256  $WORK/gnutls.tar.xz" | shasum -a 256 -c -
tar -xJf "$WORK/gnutls.tar.xz" -C "$WORK"
build_autotools gnutls "$WORK/gnutls-3.8.14" \
  --disable-doc --disable-manpages --disable-tests --disable-tools \
  --disable-cxx --disable-guile --disable-nls --disable-gtk-doc \
  --without-p11-kit --with-included-unistring \
  --without-idn --without-brotli --without-zstd --without-tpm --without-tpm2 \
  --disable-libdane --without-zlib --disable-gost

# macOS has zlib only as a system library (no zlib.pc). freetype2.pc needs
# "zlib", so describe the system zlib, else pkg-config fails for freetype2.
mkdir -p "$DEPS/lib/pkgconfig"
SDK=$(xcrun --show-sdk-path)
cat > "$DEPS/lib/pkgconfig/zlib.pc" <<EOF_PC
prefix=$SDK/usr
includedir=\${prefix}/include
Name: zlib
Description: macOS system zlib
Version: 1.2.12
Libs: -lz
Cflags: -I\${includedir}
EOF_PC

echo "== freetype"
cmake -S "$SRC/freetype" -B "$WORK/freetype-build" \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_OSX_ARCHITECTURES=x86_64 \
  -DCMAKE_INSTALL_PREFIX="$DEPS" \
  -DCMAKE_INSTALL_NAME_DIR="$DEPS/lib" \
  -DCMAKE_SHARED_LINKER_FLAGS="-Wl,-headerpad_max_install_names" \
  -DBUILD_SHARED_LIBS=ON \
  -DFT_DISABLE_HARFBUZZ=ON -DFT_DISABLE_PNG=ON -DFT_DISABLE_BZIP2=ON \
  -DFT_DISABLE_BROTLI=ON -DFT_REQUIRE_ZLIB=ON \
  > "$LOGS/freetype-configure.log" 2>&1 || fail_log "freetype configure" "$LOGS/freetype-configure.log"
cmake --build "$WORK/freetype-build" -j"$JOBS" > "$LOGS/freetype-make.log" 2>&1 ||
  fail_log "freetype build" "$LOGS/freetype-make.log"
cmake --install "$WORK/freetype-build" > "$LOGS/freetype-install.log" 2>&1 ||
  fail_log "freetype install" "$LOGS/freetype-install.log"

echo "== SDL2"
curl -fsSL -o "$WORK/sdl2.tar.gz" "$SDL2_URL"
echo "$SDL2_SHA256  $WORK/sdl2.tar.gz" | shasum -a 256 -c -
tar -xzf "$WORK/sdl2.tar.gz" -C "$WORK"
cmake -S "$WORK/SDL2-$SDL2_VERSION" -B "$WORK/sdl2-build" \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_OSX_ARCHITECTURES=x86_64 \
  -DCMAKE_INSTALL_PREFIX="$DEPS" \
  -DCMAKE_INSTALL_NAME_DIR="$DEPS/lib" \
  -DCMAKE_SHARED_LINKER_FLAGS="-Wl,-headerpad_max_install_names" \
  -DSDL_SHARED=ON -DSDL_STATIC=OFF -DSDL_TEST=OFF \
  > "$LOGS/sdl2-configure.log" 2>&1 || fail_log "SDL2 configure" "$LOGS/sdl2-configure.log"
cmake --build "$WORK/sdl2-build" -j"$JOBS" > "$LOGS/sdl2-make.log" 2>&1 ||
  fail_log "SDL2 build" "$LOGS/sdl2-make.log"
cmake --install "$WORK/sdl2-build" > "$LOGS/sdl2-install.log" 2>&1 ||
  fail_log "SDL2 install" "$LOGS/sdl2-install.log"
[ -f "$DEPS/lib/libSDL2-2.0.0.dylib" ] || { echo "error: libSDL2-2.0.0.dylib was not built" >&2; exit 1; }

echo "== MoltenVK"
curl -fsSL -o "$WORK/moltenvk.tar" "$MOLTENVK_URL"
echo "$MOLTENVK_SHA256  $WORK/moltenvk.tar" | shasum -a 256 -c -
tar -xf "$WORK/moltenvk.tar" -C "$WORK"
# The release is universal (x86_64 + arm64); the runtime only needs x86_64.
MVK="$WORK/MoltenVK/MoltenVK/dynamic/dylib/macOS/libMoltenVK.dylib"
if [ "$(lipo -archs "$MVK" | wc -w | tr -d ' ')" -gt 1 ]; then
  lipo -thin x86_64 "$MVK" -output "$DEPS/lib/libMoltenVK.dylib"
else
  cp "$MVK" "$DEPS/lib/libMoltenVK.dylib"
fi
mkdir -p "$DEPS/share/vulkan/icd.d"
cp "$WORK/MoltenVK/MoltenVK/dynamic/dylib/macOS/MoltenVK_icd.json" "$DEPS/share/vulkan/icd.d/"

# Every library must contain x86_64 code.
for f in "$DEPS"/lib/*.dylib; do
  [ -L "$f" ] && continue
  lipo -archs "$f" | grep -q x86_64 || { echo "error: $f has no x86_64 code" >&2; exit 1; }
done
echo "deps done: $(ls "$DEPS"/lib/*.dylib | wc -l | tr -d ' ') dylib files in $DEPS/lib"
