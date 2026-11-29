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

# build-kosmickrisp.sh OUT_DIR
#
# Builds the Khronos Vulkan loader and Mesa's KosmicKrisp Vulkan driver
# (Vulkan on Metal) as x86_64, so that Wine (x86_64, under Rosetta) can use
# them. The result is self-contained and relocatable:
#
#   OUT_DIR/kosmickrisp/lib/libvulkan.1.dylib                 Vulkan loader
#   OUT_DIR/kosmickrisp/lib/libvulkan_kosmickrisp.dylib       KosmicKrisp
#   OUT_DIR/kosmickrisp/share/vulkan/icd.d/kosmickrisp_icd.json
#       ICD file, "library_path" is relative to the JSON file
#   OUT_DIR/kosmickrisp/share/licenses/...                    license texts
#   OUT_DIR/build-info.txt                                    pins and tools
#   OUT_DIR/logs/*.log                                        build logs
#
# Stages:
#   1. fetch the pinned sources with git and check the commits
#   2. native (arm64) build of Mesa's build-time CL compilers
#      (mesa_clc, vtn_bindgen2, kk_clc) with Homebrew LLVM. These are build
#      tools only, like bison. They are never shipped.
#   3. x86_64: Vulkan-Headers, SPIRV-Headers, SPIRV-Tools (static)
#   4. x86_64: Vulkan-Loader
#   5. x86_64: Mesa with only KosmicKrisp, using the tools of stage 2
#   6. package: relocate, check, sign
#   7. build-info.txt
#
# Needs: Xcode 26 (macOS 26 SDK, Metal 4) and these Homebrew *tools* (the
# same list as FORMULAS in .github/workflows/kosmickrisp.yml):
#   meson ninja cmake bison flex pkgconf python llvm libclc
#   spirv-llvm-translator spirv-tools gh
# (llvm, libclc, spirv-llvm-translator and spirv-tools only for the native
# stage 2; gh only for the release step of the workflow.)
# No Homebrew library ends up in the result.
#
# Run it like build.sh. On Apple Silicon run it through Rosetta:
#   arch -x86_64 /bin/bash build-kosmickrisp.sh OUT_DIR
# The script then starts stage 2 by itself as arm64, with
#   arch -arm64 /bin/bash build-kosmickrisp.sh --native-stage ...
# (only when `sysctl -n hw.optional.arm64` prints 1).

set -eo pipefail  # no -u: macOS bash 3.2 treats empty arrays as unbound

# --- pins (exact) ---------------------------------------------------------------
# Mesa main (27.0.0-devel). Only main has geometry shaders in KosmicKrisp.
MESA_URL="https://gitlab.freedesktop.org/mesa/mesa.git"
MESA_COMMIT="681b4df9a55dd94315f87011ea9a6ec27d3a96bb"
# All Khronos repos: tag vulkan-sdk-1.4.363.0. The tags are lightweight tags,
# so the tag points straight at these commits (GitHub API git/refs/tags).
KHRONOS_TAG="vulkan-sdk-1.4.363.0"
LOADER_URL="https://github.com/KhronosGroup/Vulkan-Loader.git"
LOADER_COMMIT="fa218055ff4948b159f31d43f800c808a13d51df"
HEADERS_URL="https://github.com/KhronosGroup/Vulkan-Headers.git"
HEADERS_COMMIT="6802bb4733b63ed5efd3adb308a6c885ef180ea1"
SPIRV_HEADERS_URL="https://github.com/KhronosGroup/SPIRV-Headers.git"
SPIRV_HEADERS_COMMIT="496543121ce6419f23d6fa5d7194ba66c36212d2"
SPIRV_TOOLS_URL="https://github.com/KhronosGroup/SPIRV-Tools.git"
SPIRV_TOOLS_COMMIT="ef96ed763b43b59b33b31b362f09a02b729fa1c9"
# Mesa patches (../patches/mesa/*.patch, in name order). Known patches are
# checked by SHA-256, so a changed file is noticed. They are also required:
# the build stops if one of them is missing.
KNOWN_PATCH_SHA256="0001-kk-expose-fillModeNonSolid-through-Metal-s-triangle-fill-mode.patch=4b3b326864cd102da23a31aaae63a14fe171503d2e73ce90f4d795b19125cec6"
# Python packages for Mesa's code generators (build tools only): mako,
# pyyaml and packaging. pip installs them from their sdists, pinned by
# SHA-256 (from https://pypi.org/pypi/<name>/<version>/json, packagetype
# "sdist"). Three steps, because there is no build isolation: first the
# build backends (they build themselves), then wheel (needs flit_core), then
# the packages. PyYAML builds without Cython (pure Python, no libyaml).
PY_REQ_BACKENDS="flit_core==3.12.0 --hash=sha256:18f63100d6f94385c6ed57a72073443e1a71a4acb4339491615d0f16d6ff01b2
setuptools==80.9.0 --hash=sha256:f36b47402ecde768dbfafc46e8e4207b4360c654f1f3bb84475f0a28628fb19c"
PY_REQ_WHEEL="wheel==0.45.1 --hash=sha256:661e1abd9198507b1409a20c02106d9670b2576e916d58f520316666abca6729"
PY_REQ_PACKAGES="Mako==1.3.10 --hash=sha256:99579a6f39583fa7e5630a28c3c1f440e4e97a414b80372649c0ce338da2ea28
MarkupSafe==3.0.3 --hash=sha256:722695808f4b6457b320fdc131280796bdceb04ab50fe1795cd540799ebe1698
PyYAML==6.0.3 --hash=sha256:d76623373421df22fb4cf8817020cbb7ef15c725b9d5e45f17e189bfc384190f
packaging==25.0 --hash=sha256:d443872c98d677bf60f6a1f2f8c1cb748e8fe762d2bf9d3148b5599295b0fc4f"
# KosmicKrisp needs Metal 4, so macOS 26 is the minimum anyway.
DEPLOYMENT_TARGET="26.0"

HERE=$(cd "$(dirname "$0")" && pwd)
# Homebrew is only used for build tools. Do not call `brew` here: it refuses
# to run under Rosetta on Apple Silicon. Just find its prefix.
if [ -n "$BREW_PREFIX" ]; then BREW=$BREW_PREFIX
elif [ -x /opt/homebrew/bin/brew ]; then BREW=/opt/homebrew
else BREW=/usr/local
fi
JOBS=$(sysctl -n hw.ncpu)

fail_log() { # name logfile
  echo "error: $1 failed, last lines of $2:" >&2
  tail -n 60 "$2" >&2
  exit 1
}

# llvm is keg-only in Homebrew, so it is not in PATH. Use its llvm-config
# directly (do not put it into PATH: then `clang` would be Homebrew's clang).
LLVM_CONFIG=${LLVM_CONFIG:-$BREW/opt/llvm/bin/llvm-config}

# --- stage 2: native build tools (runs as its own process) ----------------------
# build-kosmickrisp.sh --native-stage MESA_SRC NATIVE_PREFIX LOG_DIR VENV
if [ "$1" = "--native-stage" ]; then
  MESA_SRC=$2
  NATIVE=$3
  LOGS=$4
  VENV=$5
  echo "== stage 2: native tools (uname -m: $(uname -m))"
  if [ "$(sysctl -n hw.optional.arm64 2>/dev/null)" = "1" ] && [ "$(uname -m)" != "arm64" ]; then
    echo "error: the native stage must run as arm64 (arch -arm64)" >&2
    exit 1
  fi
  [ -x "$LLVM_CONFIG" ] || { echo "error: no llvm-config at $LLVM_CONFIG (brew install llvm)" >&2; exit 1; }
  llvm_major=$("$LLVM_CONFIG" --version | cut -d. -f1)
  if [ "$llvm_major" -lt 20 ]; then
    echo "error: LLVM 20 or newer is needed, found $("$LLVM_CONFIG" --version)" >&2
    exit 1
  fi
  # Nothing from the x86_64 part may leak into this build.
  unset CC CXX OBJC CFLAGS CXXFLAGS OBJCFLAGS CPPFLAGS LDFLAGS PKG_CONFIG_LIBDIR MACOSX_DEPLOYMENT_TARGET
  export PATH="$VENV/bin:$BREW/bin:$PATH"
  # Homebrew .pc files for LLVMSPIRVLib and SPIRV-Tools (arm64 is fine here).
  export PKG_CONFIG_PATH="$BREW/opt/spirv-llvm-translator/lib/pkgconfig:$BREW/opt/spirv-tools/lib/pkgconfig:$BREW/lib/pkgconfig"
  BUILD="$NATIVE/build"
  mkdir -p "$NATIVE/bin"
  cat > "$NATIVE/native.ini" <<EOF_INI
[binaries]
c = '/usr/bin/clang'
cpp = '/usr/bin/clang++'
objc = '/usr/bin/clang'
objcpp = '/usr/bin/clang++'
llvm-config = '$LLVM_CONFIG'
pkg-config = '$BREW/bin/pkg-config'
EOF_INI
  # kk_clc is only defined when KosmicKrisp is in -Dvulkan-drivers (Mesa
  # src/meson.build only enters src/kosmickrisp then), so the native stage
  # configures the driver too, but only builds the three tools (ninja targets).
  # CHECK: shared Homebrew LLVM with Apple clang (the way Mesa's KosmicKrisp
  # docs describe). If mesa_clc fails to find opencl-c.h at run time, add
  # -Dmesa-clc-bundle-headers=enabled.
  meson setup "$BUILD" "$MESA_SRC" \
    --native-file "$NATIVE/native.ini" \
    --wrap-mode=nodownload \
    --prefix="$NATIVE" --libdir=lib \
    -Dbuildtype=release \
    -Dplatforms=macos \
    -Dvulkan-drivers=kosmickrisp \
    -Dgallium-drivers= \
    -Dopengl=false \
    -Dgles1=disabled -Dgles2=disabled -Degl=disabled -Dglx=disabled -Dgbm=disabled \
    -Dzstd=disabled \
    -Dllvm=enabled \
    -Ddraw-use-llvm=false \
    -Dspirv-tools=enabled \
    -Dmesa-clc=enabled \
    -Dprecomp-compiler=enabled \
    -Dinstall-mesa-clc=true \
    -Dinstall-precomp-compiler=true \
    -Dbuild-tests=false \
    > "$LOGS/native-meson-setup.log" 2>&1 || fail_log "native meson setup" "$LOGS/native-meson-setup.log"
  ninja -C "$BUILD" -j"$JOBS" \
    src/compiler/clc/mesa_clc src/compiler/spirv/vtn_bindgen2 src/kosmickrisp/clc/kk_clc \
    > "$LOGS/native-ninja.log" 2>&1 || fail_log "native build" "$LOGS/native-ninja.log"
  for t in src/compiler/clc/mesa_clc src/compiler/spirv/vtn_bindgen2 src/kosmickrisp/clc/kk_clc; do
    [ -x "$BUILD/$t" ] || { echo "error: $t was not built" >&2; exit 1; }
    cp "$BUILD/$t" "$NATIVE/bin/"
  done
  "$NATIVE/bin/mesa_clc" --help > "$LOGS/native-mesa_clc-help.log" 2>&1 || true
  echo "native tools: $(ls "$NATIVE/bin" | tr '\n' ' ')"
  exit 0
fi

# --- main (x86_64) --------------------------------------------------------------
OUT=$1
[ -n "$OUT" ] || { echo "usage: $0 OUT_DIR" >&2; exit 1; }
echo "uname -m: $(uname -m) (must be x86_64; on Apple Silicon use arch -x86_64)"
[ "$(uname -m)" = "x86_64" ] || { echo "error: run this under x86_64 (arch -x86_64)" >&2; exit 1; }
mkdir -p "$OUT"
OUT=$(realpath "$OUT")
PKG="$OUT/kosmickrisp"
LOGS="$OUT/logs"
if [ -e "$PKG" ]; then
  echo "error: $PKG exists already, use an empty OUT_DIR" >&2
  exit 1
fi
mkdir -p "$LOGS"
WORK_RAW=$(mktemp -d)
# One spelling of the work dir everywhere (/var -> /private/var), so the
# check for build paths in stage 6 finds them.
WORK=$(realpath "$WORK_RAW")
echo "work dir: $WORK"
SRC="$WORK/src"
NATIVE="$WORK/native"   # stage 2 tools (arm64)
X86="$WORK/x86"         # x86_64 headers and static libraries
LOADER="$WORK/loader"   # x86_64 Vulkan loader install
KK="$WORK/kk"           # x86_64 Mesa install (DESTDIR)
# Mesa is configured for a neutral prefix and installed with DESTDIR, so no
# build path is compiled into the driver.
KK_PREFIX="/usr/local/windoof-kk"
KKI="$KK$KK_PREFIX"
mkdir -p "$SRC" "$NATIVE" "$X86" "$LOADER" "$KK"

export PATH="$BREW/bin:$PATH"
for tool in git meson ninja cmake pkg-config python3 patch; do
  command -v "$tool" > /dev/null || { echo "error: $tool is missing (see the top of this script)" >&2; exit 1; }
done

# --- stage 1: sources -------------------------------------------------------------
# fetch_pin NAME URL COMMIT: git at exactly COMMIT (no archives: their bytes may change)
# CHECK: the server must allow a fetch by commit SHA (GitHub does; GitLab
# should, with git protocol v2).
fetch_pin() {
  local dir="$SRC/$1" log="$LOGS/fetch-$1.log" got
  echo "== fetch $1 $3"
  mkdir -p "$dir"
  {
    git -C "$dir" -c init.defaultBranch=main init -q &&
    git -C "$dir" fetch --depth 1 "$2" "$3" &&
    git -C "$dir" -c advice.detachedHead=false checkout -q FETCH_HEAD
  } > "$log" 2>&1 || fail_log "fetch $1" "$log"
  got=$(git -C "$dir" rev-parse HEAD)
  if [ "$got" != "$3" ]; then
    echo "error: $1 is at $got, expected $3" >&2
    exit 1
  fi
}
fetch_pin mesa "$MESA_URL" "$MESA_COMMIT"
fetch_pin Vulkan-Headers "$HEADERS_URL" "$HEADERS_COMMIT"
fetch_pin SPIRV-Headers "$SPIRV_HEADERS_URL" "$SPIRV_HEADERS_COMMIT"
fetch_pin SPIRV-Tools "$SPIRV_TOOLS_URL" "$SPIRV_TOOLS_COMMIT"
fetch_pin Vulkan-Loader "$LOADER_URL" "$LOADER_COMMIT"
MESA="$SRC/mesa"

# Mesa patches. Default fuzz, never --fuzz=0. Stop on any error or *.rej file.
PATCHES=""
APPLIED=""
for p in "$HERE"/../patches/mesa/*.patch; do
  [ -e "$p" ] || continue
  name=${p##*/}
  sum=$(shasum -a 256 "$p" | awk '{print $1}')
  for known in $KNOWN_PATCH_SHA256; do
    if [ "${known%%=*}" = "$name" ] && [ "${known#*=}" != "$sum" ]; then
      echo "error: patch $name has SHA-256 $sum, expected ${known#*=}" >&2
      exit 1
    fi
  done
  echo "patch: $name"
  if ! patch -d "$MESA" -p1 --forward --batch < "$p" > "$LOGS/patch-$name.log" 2>&1; then
    fail_log "patch $name" "$LOGS/patch-$name.log"
  fi
  if [ -n "$(find "$MESA" -name '*.rej' -print -quit)" ]; then
    echo "error: patch $name left *.rej files" >&2
    find "$MESA" -name '*.rej' >&2
    exit 1
  fi
  PATCHES="$PATCHES $name ($sum)"
  APPLIED="$APPLIED $name "
done
for known in $KNOWN_PATCH_SHA256; do
  case "$APPLIED" in
    *" ${known%%=*} "*) ;;
    *) echo "error: required Mesa patch ${known%%=*} is missing in patches/mesa" >&2; exit 1 ;;
  esac
done

# Python venv for Mesa's code generators (mako, pyyaml, packaging).
# The venv python is Homebrew's python (arm64): only a build tool.
VENV="$WORK/venv"
python3 -m venv "$VENV" > "$LOGS/venv.log" 2>&1 || fail_log "python venv" "$LOGS/venv.log"
mkdir -p "$WORK/py"
echo "$PY_REQ_BACKENDS" > "$WORK/py/1-backends.txt"
echo "$PY_REQ_WHEEL" > "$WORK/py/2-wheel.txt"
echo "$PY_REQ_PACKAGES" > "$WORK/py/3-packages.txt"
for req in 1-backends 2-wheel 3-packages; do
  "$VENV/bin/python3" -m pip install --disable-pip-version-check --no-cache-dir \
    --require-hashes --no-binary :all: --no-build-isolation -r "$WORK/py/$req.txt" \
    >> "$LOGS/venv.log" 2>&1 || fail_log "pip install ($req)" "$LOGS/venv.log"
done
"$VENV/bin/python3" -I -c 'import mako, yaml, packaging' >> "$LOGS/venv.log" 2>&1 ||
  fail_log "python packages check" "$LOGS/venv.log"

# --- stage 2: native tools ----------------------------------------------------------
SELF="$HERE/${0##*/}"
if [ "$(sysctl -n hw.optional.arm64 2>/dev/null)" = "1" ]; then
  arch -arm64 /bin/bash "$SELF" --native-stage "$MESA" "$NATIVE" "$LOGS" "$VENV"
else
  /bin/bash "$SELF" --native-stage "$MESA" "$NATIVE" "$LOGS" "$VENV"
fi
for t in mesa_clc vtn_bindgen2 kk_clc; do
  [ -x "$NATIVE/bin/$t" ] || { echo "error: native tool $t is missing" >&2; exit 1; }
done

# --- x86_64 settings --------------------------------------------------------------
export MACOSX_DEPLOYMENT_TARGET="$DEPLOYMENT_TARGET"
export PATH="$VENV/bin:$NATIVE/bin:$BREW/bin:$PATH"
# Only our own x86_64 .pc files. Never Homebrew's.
export PKG_CONFIG_PATH="$X86/lib/pkgconfig"
export PKG_CONFIG_LIBDIR="$X86/lib/pkgconfig"
# CMake is Homebrew's (arm64). CMAKE_OSX_ARCHITECTURES makes x86_64 code.
# CMAKE_APPLE_SILICON_PROCESSOR makes CMAKE_SYSTEM_PROCESSOR x86_64, which the
# loader uses to pick its assembly file.
CMAKE_X86="-DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES=x86_64 -DCMAKE_APPLE_SILICON_PROCESSOR=x86_64 -DCMAKE_OSX_DEPLOYMENT_TARGET=$DEPLOYMENT_TARGET -DCMAKE_C_COMPILER=/usr/bin/clang -DCMAKE_CXX_COMPILER=/usr/bin/clang++ -DCMAKE_INSTALL_LIBDIR=lib"

# CMake must not find Homebrew libraries or headers, but it must still find
# Homebrew's ninja (bin stays visible). The ";" list is one argument.
NINJA=$(command -v ninja || true)
[ -n "$NINJA" ] || { echo "error: ninja is missing (brew install ninja)" >&2; exit 1; }

# cmake_build NAME SOURCE PREFIX [cmake args...]
cmake_build() {
  local name=$1 src=$2 prefix=$3
  shift 3
  echo "== $name"
  # shellcheck disable=SC2086 # CMAKE_X86 is a list of words
  cmake -S "$src" -B "$WORK/build-$name" -G Ninja $CMAKE_X86 \
    -DCMAKE_INSTALL_PREFIX="$prefix" \
    -DCMAKE_MAKE_PROGRAM="$NINJA" \
    -DCMAKE_IGNORE_PATH="$BREW/lib;$BREW/include" \
    -DCMAKE_C_FLAGS="-ffile-prefix-map=$WORK/=" \
    -DCMAKE_CXX_FLAGS="-ffile-prefix-map=$WORK/=" \
    -DCMAKE_SHARED_LINKER_FLAGS="-Wl,-headerpad_max_install_names" \
    "$@" > "$LOGS/$name-configure.log" 2>&1 || fail_log "$name configure" "$LOGS/$name-configure.log"
  cmake --build "$WORK/build-$name" -j"$JOBS" > "$LOGS/$name-build.log" 2>&1 ||
    fail_log "$name build" "$LOGS/$name-build.log"
  cmake --install "$WORK/build-$name" > "$LOGS/$name-install.log" 2>&1 ||
    fail_log "$name install" "$LOGS/$name-install.log"
}

# --- stage 3: x86_64 deps ------------------------------------------------------------
cmake_build Vulkan-Headers "$SRC/Vulkan-Headers" "$X86" -DVULKAN_HEADERS_ENABLE_TESTS=OFF
cmake_build SPIRV-Headers "$SRC/SPIRV-Headers" "$X86" -DSPIRV_HEADERS_ENABLE_TESTS=OFF
cmake_build SPIRV-Tools "$SRC/SPIRV-Tools" "$X86" \
  -DSPIRV-Headers_SOURCE_DIR="$SRC/SPIRV-Headers" \
  -DBUILD_SHARED_LIBS=OFF \
  -DSPIRV_TOOLS_BUILD_STATIC=ON \
  -DSPIRV_SKIP_TESTS=ON \
  -DSPIRV_SKIP_EXECUTABLES=ON \
  -DSPIRV_WERROR=OFF \
  -DCMAKE_POSITION_INDEPENDENT_CODE=ON
# CHECK: Mesa finds SPIRV-Tools through SPIRV-Tools.pc and needs a version
# >= 2024.1 there (the .pc version comes from SPIRV-Tools' CHANGES file).
# SPIRV-Tools always builds a shared copy too. Remove it, so that Mesa can
# only link the static libraries (SPIRV-Tools.pc: -lSPIRV-Tools-opt ...).
rm -f "$X86"/lib/libSPIRV-Tools-shared*.dylib "$X86/lib/pkgconfig/SPIRV-Tools-shared.pc"
[ -f "$X86/lib/libSPIRV-Tools.a" ] || { echo "error: libSPIRV-Tools.a was not built" >&2; exit 1; }
[ -f "$X86/lib/pkgconfig/SPIRV-Tools.pc" ] || { echo "error: SPIRV-Tools.pc is missing" >&2; exit 1; }
for f in "$X86"/lib/*.a; do
  [ "$(lipo -archs "$f")" = "x86_64" ] || { echo "error: $f is not x86_64 only" >&2; exit 1; }
done
# macOS has zlib only as a system library (no zlib.pc). Describe it, so Mesa
# finds it with pkg-config (same as build-deps.sh).
SDK=$(xcrun --show-sdk-path)
cat > "$X86/lib/pkgconfig/zlib.pc" <<EOF_PC
prefix=$SDK/usr
includedir=\${prefix}/include
Name: zlib
Description: macOS system zlib
Version: 1.2.12
Libs: -lz
Cflags: -I\${includedir}
EOF_PC

# --- stage 4: x86_64 Vulkan loader -----------------------------------------------------
# CHECK: if the loader's assembly check fails for x86_64, add -DUSE_GAS=OFF
# (the loader then cannot pass on unknown extension functions).
cmake_build Vulkan-Loader "$SRC/Vulkan-Loader" "$LOADER" \
  -DCMAKE_PREFIX_PATH="$X86" \
  -DVULKAN_HEADERS_INSTALL_DIR="$X86" \
  -DBUILD_TESTS=OFF \
  -DUPDATE_DEPS=OFF \
  -DBUILD_WERROR=OFF \
  -DCMAKE_INSTALL_SYSCONFDIR=/etc \
  -DSYSCONFDIR=/etc
LOADER_LIB="$LOADER/lib/libvulkan.1.dylib"
[ -e "$LOADER_LIB" ] || { echo "error: the loader did not install lib/libvulkan.1.dylib" >&2; exit 1; }

# --- stage 5: x86_64 Mesa (KosmicKrisp only) ----------------------------------------------
echo "== Mesa (x86_64, KosmicKrisp)"
# CHECK: the first real run shows if this cross setup is complete.
# meson runs on Homebrew's python (arm64), so it would detect the build
# machine as aarch64. A cross file states the real target: x86_64 macOS.
# Rosetta runs the x86_64 test programs, so no exe wrapper is needed.
cat > "$WORK/x86_64.ini" <<EOF_INI
[binaries]
c = ['/usr/bin/clang', '-arch', 'x86_64']
cpp = ['/usr/bin/clang++', '-arch', 'x86_64']
objc = ['/usr/bin/clang', '-arch', 'x86_64']
objcpp = ['/usr/bin/clang++', '-arch', 'x86_64']
ar = '/usr/bin/ar'
strip = '/usr/bin/strip'
pkg-config = '$BREW/bin/pkg-config'

[built-in options]
c_args = ['-mmacosx-version-min=$DEPLOYMENT_TARGET', '-ffile-prefix-map=$WORK/=']
cpp_args = ['-mmacosx-version-min=$DEPLOYMENT_TARGET', '-ffile-prefix-map=$WORK/=']
objc_args = ['-mmacosx-version-min=$DEPLOYMENT_TARGET', '-ffile-prefix-map=$WORK/=']
objcpp_args = ['-mmacosx-version-min=$DEPLOYMENT_TARGET', '-ffile-prefix-map=$WORK/=']
c_link_args = ['-mmacosx-version-min=$DEPLOYMENT_TARGET', '-Wl,-headerpad_max_install_names']
cpp_link_args = ['-mmacosx-version-min=$DEPLOYMENT_TARGET', '-Wl,-headerpad_max_install_names']
objc_link_args = ['-mmacosx-version-min=$DEPLOYMENT_TARGET', '-Wl,-headerpad_max_install_names']
objcpp_link_args = ['-mmacosx-version-min=$DEPLOYMENT_TARGET', '-Wl,-headerpad_max_install_names']

[properties]
needs_exe_wrapper = false
pkg_config_libdir = ['$X86/lib/pkgconfig']

[host_machine]
system = 'darwin'
subsystem = 'macos'
kernel = 'xnu'
cpu_family = 'x86_64'
cpu = 'x86_64'
endian = 'little'
EOF_INI
# The build machine (tools that run during the build): the stage 2 tools.
cat > "$WORK/native-x86.ini" <<EOF_INI
[binaries]
c = '/usr/bin/clang'
cpp = '/usr/bin/clang++'
objc = '/usr/bin/clang'
objcpp = '/usr/bin/clang++'
pkg-config = '$BREW/bin/pkg-config'
mesa_clc = '$NATIVE/bin/mesa_clc'
vtn_bindgen2 = '$NATIVE/bin/vtn_bindgen2'
kk_clc = '$NATIVE/bin/kk_clc'
EOF_INI
cp "$WORK/x86_64.ini" "$WORK/native-x86.ini" "$LOGS/"

# Optional features that are turned off on purpose (written to build-info.txt).
# CHECK: if meson setup still fails on an optional feature, add it here.
MESA_DISABLED="-Dllvm=disabled -Dgles1=disabled -Dgles2=disabled -Degl=disabled -Dglx=disabled -Dgbm=disabled -Dglvnd=disabled -Dzstd=disabled -Dvalgrind=disabled -Dlibunwind=disabled -Dlmsensors=disabled -Dandroid-libbacktrace=disabled -Dbuild-tests=false -Dopengl=false -Dxmlconfig=disabled"
MESA_OPTIONS="-Dbuildtype=release -Db_ndebug=true -Dplatforms=macos -Dvulkan-drivers=kosmickrisp -Dgallium-drivers= -Dvulkan-layers= -Dmesa-clc=system -Dprecomp-compiler=system -Dspirv-tools=enabled -Dzlib=enabled"
# Do not hand compiler flags to meson through the env. In a cross build they
# would apply to the build machine. The cross file holds all x86_64 flags.
# shellcheck disable=SC2086 # option lists are lists of words
env -u CC -u CXX -u CFLAGS -u CXXFLAGS -u LDFLAGS -u CPPFLAGS \
  meson setup "$WORK/build-mesa" "$MESA" \
  --cross-file "$WORK/x86_64.ini" \
  --native-file "$WORK/native-x86.ini" \
  --wrap-mode=nodownload \
  --prefix="$KK_PREFIX" --libdir=lib \
  $MESA_OPTIONS $MESA_DISABLED \
  > "$LOGS/mesa-meson-setup.log" 2>&1 || fail_log "Mesa meson setup" "$LOGS/mesa-meson-setup.log"
ninja -C "$WORK/build-mesa" -j"$JOBS" > "$LOGS/mesa-ninja.log" 2>&1 ||
  fail_log "Mesa build" "$LOGS/mesa-ninja.log"
DESTDIR="$KK" meson install -C "$WORK/build-mesa" > "$LOGS/mesa-install.log" 2>&1 ||
  fail_log "Mesa install" "$LOGS/mesa-install.log"
KK_LIB="$KKI/lib/libvulkan_kosmickrisp.dylib"
[ -f "$KK_LIB" ] || { echo "error: libvulkan_kosmickrisp.dylib was not built" >&2; exit 1; }
MESA_ICD=""
if [ -d "$KKI/share/vulkan/icd.d" ]; then
  MESA_ICD=$(find "$KKI/share/vulkan/icd.d" -name 'kosmickrisp_mesa_icd*.json' | head -1 || true)
fi
[ -f "$MESA_ICD" ] || { echo "error: Mesa wrote no KosmicKrisp ICD file" >&2; exit 1; }

# --- stage 6: package -----------------------------------------------------------------------
echo "== package"
mkdir -p "$PKG/lib" "$PKG/share/vulkan/icd.d"
# Real files (no symlinks), named as the component env expects.
cp -L "$LOADER_LIB" "$PKG/lib/libvulkan.1.dylib"
cp -L "$KK_LIB" "$PKG/lib/libvulkan_kosmickrisp.dylib"
chmod u+w "$PKG"/lib/*.dylib
for f in "$PKG"/lib/*.dylib; do
  name=${f##*/}
  install_name_tool -id "@rpath/$name" "$f"
  # Remove every absolute rpath (build paths).
  # "|| true": a file without any LC_RPATH is fine (grep finds nothing).
  { otool -l "$f" | grep -A2 LC_RPATH || true; } | awk '$1=="path"{print $2}' | while read -r rp; do
    case "$rp" in
      @*) ;;
      *) install_name_tool -delete_rpath "$rp" "$f" ;;
    esac
  done
  # Capture first, then test: "grep -q" at the end of a pipeline can make the
  # writer fail with SIGPIPE, and pipefail then reports a wrong result.
  rpaths=$(otool -l "$f" | grep -A2 LC_RPATH || true)
  if ! printf '%s\n' "$rpaths" | grep -c "path @loader_path " > /dev/null; then
    install_name_tool -add_rpath "@loader_path" "$f"
  fi
  echo "relocated: $name"
done
# The driver is loaded by the loader. It must not link the loader itself.
kk_deps=$(otool -L "$PKG/lib/libvulkan_kosmickrisp.dylib" | grep -E '^[[:space:]]' || true)
if printf '%s\n' "$kk_deps" | grep -c 'libvulkan\.' > /dev/null; then
  echo "error: libvulkan_kosmickrisp.dylib links a Vulkan loader" >&2
  exit 1
fi

# ICD JSON: start from Mesa's file (format and api_version), and only set a
# library_path relative to the JSON file: share/vulkan/icd.d -> ../../../lib.
ICD="$PKG/share/vulkan/icd.d/kosmickrisp_icd.json"
"$VENV/bin/python3" -I - "$MESA_ICD" "$ICD" <<'EOF_PY'
import json, sys
with open(sys.argv[1]) as f:
    data = json.load(f)
data["ICD"]["library_path"] = "../../../lib/libvulkan_kosmickrisp.dylib"
with open(sys.argv[2], "w") as f:
    json.dump(data, f, indent=4)
    f.write("\n")
EOF_PY
cat "$ICD"
grep -q '"library_path": "../../../lib/libvulkan_kosmickrisp.dylib"' "$ICD" ||
  { echo "error: the ICD file has the wrong library_path" >&2; exit 1; }
# Wine (CrossOver's win32u) never asks for portability drivers, so the loader
# would hide a driver marked as one from Wine.
if grep -Eq '"is_portability_driver"[[:space:]]*:[[:space:]]*true' "$ICD"; then
  echo "error: the ICD file has \"is_portability_driver\": true; Wine would not see the driver" >&2
  exit 1
fi

# Licenses of what we ship: Mesa (MIT and others), the loader (Apache-2.0),
# SPIRV-Tools (Apache-2.0, linked into the driver).
mkdir -p "$PKG/share/licenses/mesa" "$PKG/share/licenses/vulkan-loader" "$PKG/share/licenses/spirv-tools"
cp "$MESA/docs/license.rst" "$PKG/share/licenses/mesa/"
cp -R "$MESA/licenses" "$PKG/share/licenses/mesa/"
cp "$SRC/Vulkan-Loader/LICENSE.txt" "$PKG/share/licenses/vulkan-loader/"
cp "$SRC/SPIRV-Tools/LICENSE" "$PKG/share/licenses/spirv-tools/"

# Sign ad hoc (after every install_name_tool change), then check every Mach-O.
fail=0
BREW_WARN=""
while IFS= read -r -d '' f; do
  case "$(file "$f")" in *Mach-O*) ;; *) continue ;; esac
  codesign -f -s - "$f" > /dev/null 2>&1 || { echo "FAIL: codesign ${f#"$PKG"/}"; fail=1; }
  archs=$(lipo -archs "$f")
  if [ "$archs" != "x86_64" ]; then
    echo "FAIL: ${f#"$PKG"/} has archs: $archs (must be x86_64 only)"
    fail=1
  fi
  # Only the indented lines are dependencies (see verify.sh).
  bad=$(otool -L "$f" | grep -E '^[[:space:]]' | awk '{print $1}' | grep -vE '^@rpath/|^/usr/lib/|^/System/' || true)
  if [ -n "$bad" ]; then
    echo "FAIL: ${f#"$PKG"/} uses: $bad"
    fail=1
  fi
  badrp=$(otool -l "$f" | grep -A2 LC_RPATH | awk '$1=="path"{print $2}' | grep -vE '^@' || true)
  if [ -n "$badrp" ]; then
    echo "FAIL: ${f#"$PKG"/} has absolute rpath: $badrp"
    fail=1
  fi
  codesign -v "$f" 2> /dev/null || { echo "FAIL: ${f#"$PKG"/} has no valid signature"; fail=1; }
  # No build path may be left in the binary. grep without -q reads all input,
  # so strings never gets SIGPIPE (which pipefail would report as no match).
  hits=$(strings -a "$f" | grep -F -e "$WORK" -e "$WORK_RAW" || true)
  if [ -n "$hits" ]; then
    echo "FAIL: ${f#"$PKG"/} contains build paths:"
    printf '%s\n' "$hits" | sed -n '1,10p'
    fail=1
  fi
  # A Homebrew path in the strings is only a warning: otool -L above already
  # blocks linked Homebrew libraries, and a search path in the text is harmless.
  # Not for BREW=/usr/local, which also shows up legitimately.
  if [ "$BREW" != "/usr/local" ]; then
    brew_hits=$(strings -a "$f" | grep -F "$BREW" || true)
    if [ -n "$brew_hits" ]; then
      echo "WARNING: ${f#"$PKG"/} contains Homebrew paths:"
      printf '%s\n' "$brew_hits" | sed -n '1,10p'
      BREW_WARN="$BREW_WARN ${f#"$PKG"/}"
    fi
  fi
  echo "checked: ${f#"$PKG"/} ($archs)"
done < <(find "$PKG" -type f -print0)
[ $fail -eq 0 ] || { echo "error: the package checks failed" >&2; exit 1; }

# --- stage 7: build-info.txt -------------------------------------------------------------------
cellar_version() { # formula
  local v
  v=$(ls "$BREW/Cellar/$1" 2> /dev/null | tail -1 || true)
  echo "${v:-unknown}"
}
{
  echo "mesa: $(cat "$MESA/VERSION") $MESA_URL $MESA_COMMIT"
  echo "vulkan-loader: $KHRONOS_TAG $LOADER_URL $LOADER_COMMIT"
  echo "vulkan-headers: $KHRONOS_TAG $HEADERS_URL $HEADERS_COMMIT"
  echo "spirv-headers: $KHRONOS_TAG $SPIRV_HEADERS_URL $SPIRV_HEADERS_COMMIT"
  echo "spirv-tools: $KHRONOS_TAG $SPIRV_TOOLS_URL $SPIRV_TOOLS_COMMIT (static)"
  echo "mesa patches:${PATCHES:- none}"
  echo "mesa options: $MESA_OPTIONS"
  echo "mesa disabled features: $MESA_DISABLED"
  echo "deployment target: macOS $DEPLOYMENT_TARGET"
  echo "native tools (stage 2, not shipped): llvm $("$LLVM_CONFIG" --version 2> /dev/null || echo unknown)," \
    "spirv-llvm-translator $(cellar_version spirv-llvm-translator), spirv-tools $(cellar_version spirv-tools)"
  echo "meson: $(meson --version), ninja: $(ninja --version), cmake: $(cmake --version | head -1 | awk '{print $3}')," \
    "pkg-config: $(pkg-config --version)"
  echo "python: $("$VENV/bin/python3" --version 2>&1), packages: $("$VENV/bin/python3" -m pip freeze --disable-pip-version-check 2> /dev/null | tr '\n' ' ')"
  echo "loader sha256: $(shasum -a 256 "$PKG/lib/libvulkan.1.dylib" | awk '{print $1}')"
  echo "driver sha256: $(shasum -a 256 "$PKG/lib/libvulkan_kosmickrisp.dylib" | awk '{print $1}')"
  echo "built on: $(sw_vers -productVersion), $(uname -m), Xcode $(xcodebuild -version | head -1), SDK $(xcrun --show-sdk-version)"
  if [ -n "$BREW_WARN" ]; then
    echo "WARNING: Homebrew paths in the strings of:$BREW_WARN (not linked; see the build log)"
  fi
} > "$OUT/build-info.txt"
cat "$OUT/build-info.txt"
echo "done: $PKG"
